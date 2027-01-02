;;; ConstructionCache: source-bound selective materialization; no resolver on hits.
(import (only-in :std/hash/misc hash-ref/else)
        (only-in :std/struct/rbtree RBTree rbtree-copy rbtree-ref rbtree-put! rbtree-remove!)
        :std/iter ../object (only-in ../mop/prototype define-type) ../support/option
        (only-in ../support/base %compare-symbol-identity %graph-table-seed %with-application-table-seeds)
        (only-in ../mop/lens-laws with-lens-checks)
        (only-in ../object/slot-observation %call-with-recorded-slot-reads
                 %slot-read-active? slot-read-observers-compatible?)
        (prefix-in ./schedule graph.) (prefix-in ./computation computation.))

(export Builder. start refresh cache? cache-source cache-ref cache-evaluated cache-reused
        start-owned revision refresh-revision cache-work
        %revise-with-builder %rebuild-owned-support
        cache-invalidation cache-invalidate! %cache-replacement-invalidate!
        failure? failure-key failure-cause)
(defstruct cache
  (source (lookup :- :procedure) (evaluated :- :list) retained scheduled base patch guards owned-run work)
  final: #t)
(defstruct failure ((key :- :symbol) cause) final: #t)
;; Expose one source-bound lookup; ordinary absence may itself be cached.
(def (cache-ref (c : cache) key) ((cache-lookup c) key))
(def (cache-reused (c : cache)) (force c.retained))
(define-type (Builder. @ [])
  allow: (lambda (_) #t)
  .run: (lambda (key resolve) (unless (allow key) (error "component builder refused" key)) (resolve)))
(instantiate-object! Builder.)
(def default-builder-revision (object-revision Builder.))
(def (%default-builder-current?) => :boolean
  (if (and (= default-builder-revision (object-revision Builder.))
           (object-construction-current?))
    #t #f))
;; Refuse malformed resolver outcomes before storing private results.
(def (checked value)
  (unless (or (not value) (and (some? value)
              (or (computation.success? (some-value value)) (computation.error? (some-value value)))))
    (error "component resolver must return an optional outcome")) value)
(def default-builder
  (let (b (.cc Builder.))
    (instantiate-object! b) (.@ b allow) (.@ b .run) b))
(def missing-value (gensym 'missing-component-value))
(def pending-value (gensym 'pending-component-value))
(extern (schedule-program-action clan/poo/graph/schedule#%schedule-program-action))
(def (make-materialized scheduled (state :- (Table :t :t)) patch (evaluated :- :list) retained guards owned-run work) => cache
  (def spec (graph.schedule-source scheduled))
  (def (lookup-base key)
    (if (and guards (not (symbol? key))) (.call spec .base key)
      (hash-ref/else state key (lambda () (.call spec .base key)))))
  (def lookup
    (if patch
      (lambda (key)
        (let (value (if (symbol? key) (rbtree-ref patch key missing-value) missing-value))
          (if (eq? value missing-value) (lookup-base key) value)))
      lookup-base))
  (make-cache spec lookup evaluated retained scheduled state patch guards owned-run work))
(def (evaluate-one spec (run :- :procedure) (key :- :symbol) code (deps :- :list) (lookup :- :procedure) (direct? #f))
  (try (checked (run key
    (lambda ()
      (if code (some ((if direct? code (.get code .evaluate))
        (lambda (dep)
          (unless (memq dep deps) (error "undeclared component read" key dep))
          (lookup dep)))) (.call spec .base key)))))
    (catch (cause) (raise (make-failure key cause)))))
;; Reuse the existing source guards. Check again on successful return before
;; exposing the candidate. An error keeps its original owner and cause.
(def (with-cache-guards (guards :- :list) (action :- :procedure))
  (let (result (with-lens-checks guards action))
    (with-lens-checks guards (lambda () result))))
;; Reuse clean nodes while the standard table API retains lazy absence semantics.
(def (materialize old scheduled (run :- :procedure) (guards #f) (owned-run #f) (direct? #f)) => cache
  (def spec (graph.schedule-source scheduled))
  (def state (if guards (make-hash-table-symbolic seed: (%graph-table-seed)) (make-hash-table-eq)))
  (def dirty (and old (make-hash-table-eq)))
  (def evaluated [])
  (def reused [])
  (for (key (graph.schedule-order scheduled))
    (def deps ((graph.schedule-reads scheduled) key))
    ;; New support may merge/split SCCs. Only an existing slot with identical
    ;; code/base and clean declared readers can survive; new slots always build.
    (def invalid? (or (not old) (not (graph.schedule-supports? (cache-scheduled old) key))
      (not (graph.%schedule-same-program? (cache-scheduled old) scheduled key))
      (not (eq? (.call spec .base key) (.call (cache-source old) .base key)))
      (ormap (cut hash-ref dirty <>) deps)))
    (when dirty (hash-put! dirty key invalid?))
    (if (not invalid?)
      (begin (hash-put! state key (cache-ref old key)) (set! reused (cons key reused)))
      (let (value
            (if (and direct? (%default-builder-current?) (not (%slot-read-active?))
                     (slot-read-observers-compatible? '()))
              (let (action (schedule-program-action scheduled key))
                (%with-application-table-seeds
                  (lambda () (evaluate-one spec run key action deps (cut hash-ref state <>) #t))))
              (%with-application-table-seeds
                (lambda ()
                  (evaluate-one spec run key (.call spec .code key) deps (cut hash-ref state <>))))))
        (hash-put! state key value) (set! evaluated (cons key evaluated)))))
  (make-materialized scheduled state #f (reverse evaluated) (delay (reverse reused)) guards owned-run #f))
;; Snapshot declared source entries, including false; fallback only for unknown keys.
(def (freeze spec)
  (def programs (make-hash-table-eq))
  (def values (make-hash-table-eq))
  (for (key (.@ spec keys))
    (hash-put! programs key (.call spec .code key))
    (hash-put! values key (.call spec .base key)))
  (.cc spec
    .code: (lambda (key) (hash-ref/else programs key (lambda () (.call spec .code key))))
    .base: (lambda (key) (hash-ref/else values key (lambda () (.call spec .base key))))))
;; Freeze and schedule one cold declaration before materialization.
(def (builder-run builder) => :procedure (lambda (key resolve) (.call builder .run key resolve)))
(def (start spec (builder default-builder)) => cache
  (materialize #f (graph.schedule (freeze spec)) (builder-run builder)))
;; Retain the exact immutable owner or selectively rebuild its changed dependency cone.
(def (refresh (old : cache) spec (builder default-builder))
  (def guards old.guards)
  (def owned-run old.owned-run)
  (cond
   ((eq? spec old.source)
    (def scheduled old.scheduled)
    (def (retain) => cache
      (make-cache spec old.lookup [] (delay (graph.schedule-order scheduled)) scheduled
        old.base old.patch guards owned-run #f))
    (if guards (with-cache-guards guards (lambda () (owned-run (lambda (_) (retain)))))
      (retain)))
   ;; A different source gives no authority to inherit an owned value snapshot.
   (guards (start spec builder))
   (else (materialize old (graph.reschedule old.scheduled (freeze spec)) (builder-run builder)))))

;; The owned lane uses the same materializer and builder contract. Opaque
;; external source/effect dependencies remain subject to the owner's guards.
(def (record-builder builder) => :procedure
  (defvalues (run support) (%call-with-recorded-slot-reads (lambda () (.get builder .run))))
  (lambda (action) (call-with-current-slot-reads support (lambda (_) (action run)))))
(def (start-owned scheduled (builder default-builder) guards: (guards : :list := []))
  (start-owned/internal scheduled builder guards #f))
(def (%start-owned-quotient scheduled builder)
  (start-owned/internal scheduled builder [] #t))
(def (start-owned/internal scheduled builder (guards :- :list) (direct? :- :boolean))
  (unless (graph.schedule-owned? scheduled) (error "owned schedule required"))
  (with-cache-guards guards
    (lambda ()
      (def owned-run (record-builder builder))
      (owned-run (lambda (run) (materialize #f scheduled run (list-copy guards) owned-run direct?))))))
(def (owned-guards (old :- cache))
  (or old.guards (error "owned construction cache required")))
;; Feedback publication supplies a fresh Builder per request. It runs only
;; the affected values, preserving the established reuse contract.
(def (%revise-with-builder (old : cache) codes builder added: (added []) retired: (retired []) before?: (before? #f)
                           invalidation: (invalidation #f) representatives: (representatives #f))
  (def guards (owned-guards old))
  (with-cache-guards guards
    (lambda ()
      (def owned-run (record-builder builder))
      (def ticket (owned-run (lambda (_)
        (if before?
          (graph.%schedule-support-revision old.scheduled codes added retired before?
            representatives: representatives)
          (graph.schedule-revision old.scheduled codes)))))
      (refresh-with-run old ticket guards owned-run invalidation))))
(def (%rebuild-owned-support (old : cache) keys codes builder)
  (def guards (owned-guards old))
  (with-cache-guards guards
    (lambda ()
      (def owned-run (record-builder builder))
      (owned-run (lambda (run)
        (def next (graph.%reschedule-owned-support old.scheduled keys codes))
        (materialize old next run guards owned-run))))))
(def (revision (old : cache) codes (bases []))
  (with-cache-guards (owned-guards old)
    (lambda () ((cache-owned-run old) (lambda (_) (graph.schedule-revision old.scheduled codes bases))))))
(def (refresh-revision (old : cache) ticket)
  (def guards (owned-guards old))
  (def owned-run old.owned-run)
  (with-cache-guards guards (lambda () (refresh-with-run old ticket guards owned-run))))
(def (refresh-with-run (old :- cache) ticket (guards :- :list) (owned-run :- :procedure) (invalidation #f)) => cache
  (defvalues (scheduled affected inverse-work)
    (graph.%apply-schedule-revision-with-invalidation
      old.scheduled ticket #t invalidation))
  (def retired (graph.%schedule-revision-retirements ticket))
  (def spec (graph.schedule-source scheduled))
  (def prior-patch old.patch)
  (def patch (if prior-patch (rbtree-copy prior-patch) (RBTree %compare-symbol-identity)))
  (def base old.base)
  (for (key retired)
    (if (hash-key? base key) (rbtree-put! patch key #f)
      (rbtree-remove! patch key)))
  (def pending (make-hash-table-eq))
  (for (key affected) (hash-put! pending key pending-value))
  (def (resolve key)
    (let (value (hash-ref pending key missing-value))
      (cond
       ((eq? value missing-value) (cache-ref old key))
       ((eq? value pending-value) (error "affected provider not built" key))
       (else value))))
  (owned-run
    (lambda (run)
      (for (key affected)
        (def value (evaluate-one spec run key (.call spec .code key)
                      ((graph.schedule-reads scheduled) key) resolve))
        (hash-put! pending key value)
        (rbtree-put! patch key value))))
  (def width (length affected))
  (def receipt (.o graph: (graph.schedule-work scheduled)
    inverse-buckets: (vector-ref inverse-work 0) inverse-edges: (vector-ref inverse-work 1)
    evaluated-owners: width value-patch-writes: (+ width (length retired))))
  (make-materialized scheduled base patch affected
    (delay (filter (lambda (key) (not (hash-key? pending key))) (graph.schedule-order scheduled)))
    guards owned-run receipt))

;; Reuse the cache's admitted condensation schedule. Never expose its table.
(def (cache-invalidation (current : cache)) (graph.schedule-invalidation current.scheduled))
(def (cache-invalidate! (current : cache) work roots)
  (graph.schedule-invalidate! current.scheduled work roots))
(def (%cache-replacement-invalidate! (current : cache) work roots)
  (graph.%schedule-replacement-invalidate! current.scheduled work roots))
