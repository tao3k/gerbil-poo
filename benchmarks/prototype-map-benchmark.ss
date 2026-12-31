;;; -*- Gerbil -*-
;;; Existing prototype-map studies share the same paired measurement engine.
(import (only-in :gerbil/runtime/gambit string->uninterned-symbol)
        (only-in :gerbil/runtime/hash HashTable)
        (only-in :gerbil/runtime/loader load-module)
        :std/error
        :std/iter
        (only-in :std/list/list delete-duplicates/hash foldr take drop)
        (only-in :clan/poo/benchmarks/workloads/inherited-services precedence-cache-workflow)
        (prefix-in :clan/poo/benchmarks/workloads/representation-service service.)
        (only-in :clan/poo/io module-action)
        :clan/poo/mop
        :clan/poo/number
        :clan/poo/object
        :clan/poo/object/prototype-map
        (only-in :clan/poo/object/reflection reflect-slots read-slot)
        (only-in :clan/poo/object/slot-layout
                 make-slot-cache slot-value-storage make-slot-values make-slot-layout
                 slot-layout-index slot-layout-ref slot-values-layout slot-cache-bind! slot-cache-index)
        (only-in :clan/poo/object/slot-observation
                 %slot-read-active? call-with-slot-read-observer %call-with-recorded-slot-reads
                 without-observation slot-read-receiver)
        (only-in :clan/poo/type TypeError?)
        (only-in :clan/poo/types/object-contract checked-action))

(export +slot-index-phases+ slot-index-workload +slot-value-phases+ slot-values-workload
        +traversal-phases+ traversal-workload +catalog-phases+ catalog-workload
        +declaration-phases+ declaration-workload declaration-preparation-workload
        reference-reflection reference-read-slot
        layout-admission-workload dependency-workload shape-workload)
(extern namespace: clan/poo/benchmarks/workloads/representation-service evict-slot-for-test!)

;; These controls compare current safe public snapshot composition with direct
;; ordered traversal/root sharing, including single-field and complete workflows.
(def +traversal-phases+ '(map-traverse map-keys map-compose map-compose-single map-compose-workflow c3-hot c3-workflow))
;; Rebuild the same selected policy through public owned snapshots. The fresh
;; receiver has the SAME parents/protocol/declarations and no inherited cache.
(def (snapshot-compose base override)
  (make-object
    slots: (prototype-map (object-slots override) policy: (prototype-map-policy (object-%slots override)))
    defaults: (prototype-map (object-defaults override) policy: (prototype-map-policy (object-%defaults override)))
    supers: [(object-supers override)... base]
    protocol: (object-%protocol override) declarations: (object-%declarations override)))
;; Every result and callback order is checked inside timing; whole workflows also
;; charge template construction, warming, refinement, publication and retry.
(def (traversal-workload size scenario)
  (def entries (append (for/collect (n (in-range size)) (cons (make-symbol "field-" n) n))
    (list (cons 'target #f) (cons 'target identity))))
  (def source (prototype-map entries policy: 'compact))
  (def expected (map car entries))
  (def single? (eq? scenario 'map-compose-single))
  (def shared-parent (.o parent-marker: #f))
  ;; A retained explicit diagnostic context uses the original prepared path.
  ;; Both strategies return owned public snapshots; this is not private borrowing.
  (def diagnostic-heads (list (.o diagnostic: #t)))
  (def warm-order (compute-precedence-list! shared-parent))
  (def override (make-object slots: (prototype-map
    (map (lambda (entry) (cons (car entry) ($constant-slot-spec (cdr entry))))
      (if single? (list (cons 'target identity)) entries)) policy: 'compact)
    defaults: (prototype-map (if single? [] (list (cons 'enabled #f) (cons 'callback identity))) policy: 'compact)))
  (.put! override 'total -999)
  (def enter (module-action "clan/poo/benchmarks/workloads/representation-service"
    'clan/poo/benchmarks/workloads/representation-service#composition-workflow))
  ;; An admitted map callback sees ordered values, never a mutable private pair.
  (def (walk direct?)
    (def seen '())
    ;; Charge the consumer's own output equally on both traversal paths.
    (def (consume key value) (set! seen (cons (cons key value) seen)))
    (if direct? (prototype-map-for-each source consume)
      (for (entry (prototype-map-list source)) (consume (car entry) (cdr entry))))
    (unless (equal? (reverse seen) entries) (error "prototype traversal oracle")))
  ;; Composition starts from identical warmed templates, then observes every field.
  (def (compose-and-read compose)
    (def receiver (compose service.Service override))
    (def fields (.alist receiver))
    (unless (and (= (.get receiver total) 33) (eq? (cdr (assq 'target fields)) identity)
                 (or single? (and (not (cdr (assq 'enabled fields)))
                                  (eq? (cdr (assq 'callback fields)) identity))))
      (error "prototype composition oracle")))
  ;; One standard action factory retains every public boundary on each side.
  (def (action direct?)
    (def combine (if direct? .+ snapshot-compose))
    ;; Explicit heads keep one standard active-table insertion, charged on baseline.
    ;; Default cache hits skip traversal preparation; no hook or result is bypassed.
    (def (inspect owner)
      (if direct? (compute-precedence-list! owner)
        (compute-precedence-list! owner diagnostic-heads)))
    ;; Both sides replace warmed topology through the SAME checked setter. The
    ;; reference pays its owned parent snapshot; the engine can borrow privately.
    ;; Parent admission, invalidation and result ownership stay inside timing.
    (def (compose base override)
      (object-supers-set! override [shared-parent])
      (let (result (combine base override))
        (unless (eq? (car (object-supers result)) shared-parent)
          (error "composed parent identity oracle"))
        result))
    (lambda ()
      (case scenario
        ((c3-hot)
          (unless (equal? (inspect shared-parent) warm-order) (error "warm C3 oracle")))
        ((c3-workflow)
          (unless (equal? (precedence-cache-workflow inspect) '((10 10 10) (20 20 20)))
            (error "C3 publication oracle")))
        ((map-traverse) (walk direct?))
        ((map-keys)
          (unless (equal? (if direct? (prototype-map-keys source) (map car (prototype-map-list source))) expected)
            (error "prototype keys oracle")))
        ((map-compose map-compose-single) (compose-and-read compose))
        ((map-compose-workflow)
          (unless (equal? (enter (list size compose: compose policy: 'compact)) '#(24 30 36 6))
            (error "prototype publication oracle"))))
      #t))
  (values (action #f) (action #t)))

;; Empty control, full capture, cloning, public reflection and the checked module
;; workflow are separate phases. Neither side aliases public mutable pairs.
(def +catalog-phases+ '(catalog-empty catalog-single catalog-cold catalog-clone catalog-reflect catalog-workflow))
;; Reference recaptures an owned snapshot; candidate shares immutable catalog roots.
;; Initial descriptor capture, all demanded values and full publication stay charged
;; in cold/workflow phases. This compares supported current strategies, not an
;; unsafe old alias or a claim about historical compiler performance.
(def (catalog-workload width scenario)
  (def size (if (eq? scenario 'catalog-single) 1 width))
  ;; Shared descriptor construction uses explicit finite types, not Any fallback.
  (def (template)
    (make-object declarations: (prototype-map
      (for/collect (n (in-range size))
        (cons (make-symbol "field-" n) (.new Slot type: Integer constant: n))) policy: 'compact)))
  (def warm (template))
  (def enter (module-action "clan/poo/benchmarks/workloads/representation-service"
    'clan/poo/benchmarks/workloads/representation-service#catalog-workflow))
  ;; Both fresh receivers use identical metadata, policy and normal lazy admission.
  (def (copy source direct?)
    (make-object slots: (object-%slots source) defaults: (object-%defaults source)
      supers: (object-supers source) protocol: (object-%protocol source)
      declarations: (if direct? (object-%declarations source)
        (prototype-map (object-declarations source) policy: 'compact))))
  ;; Demand every declared value and compare complete public names in source order.
  (def (observe owner)
    (unless (and (equal? (map car (reflect-slots owner))
                         (for/collect (n (in-range size)) (make-symbol "field-" n)))
                 (= (for/fold (sum 0) (n (in-range size))
                      (+ sum (read-slot owner (make-symbol "field-" n))))
                    (quotient (* size (1- size)) 2)))
      (error "catalog observation oracle")))
  ;; Each timed action contains its oracle and preserves the exact original error.
  (def (action direct?)
    (lambda ()
      (case scenario
        ((catalog-empty)
          (unless (and (zero? (prototype-map-length (object-%declarations (make-object))))
                       (null? (reflect-slots (make-object)))) (error "empty catalog oracle")))
        ((catalog-single catalog-cold) (observe (copy (template) direct?)))
        ((catalog-clone) (observe (copy warm direct?)))
        ((catalog-reflect)
          (let (view (reflect-slots warm))
            (set-car! (car view) 'client-only)
            (observe warm)))
        ((catalog-workflow)
          (unless (equal? (enter (list size recapture?: (not direct?) policy: 'compact)) '#(24 30 36 6))
            (error "catalog publication oracle"))))
      #t))
  (values (action #f) (action #t)))

;; An independent safe scan oracle retains owned snapshots and the original
;; ordered visibility fold. Include the new owner-membership observation/fence
;; on BOTH sides, so timing does not compare different dependency guarantees.
(def (reference-reflection owner)
  (def revision (object-revision owner))
  (instantiate-object! owner)
  (when (%slot-read-active?) (.all-slots owner))
  (unless (= revision (object-revision owner)) (error "object changed during declaration reflection"))
  (let (result (foldr (lambda (entry rest)
    (if (.@ (cdr entry) hidden) rest (cons entry rest))) []
    (delete-duplicates/hash
      (apply append (map object-declarations (object-%precedence-list owner)))
      key: car table: (make-hash-table-symbolic) from-end?: #t)))
    (unless (= revision (object-revision owner)) (error "object changed during declaration reflection"))
    result))
;; Reuse the actual Slot validation protocol after the independent scan; every
;; call still checks its concrete value and propagates the original exception.
(def (reference-read-slot owner name)
  (def revision (object-revision owner))
  (def descriptor (cdr (or (assq name (reference-reflection owner))
    (error "slot is hidden or undeclared" name))))
  (def value (.ref owner name))
  (unless (.call (.@ descriptor .type) .slot.check descriptor name (object<-alist [(cons name value)]))
    (error "declared slot value rejected" name))
  (unless (= revision (object-revision owner)) (error "object changed during declaration reflection"))
  value)
;; Cold and single cases pay metadata construction/index preparation. Hot/missing
;; and observed controls retain their own explicit setup. Full module workflows
;; include every initial descriptor, refinement, consumer and revision/refusal/retry.
(def +declaration-phases+ '(declaration-directory declaration-directory-shared declaration-visibility declaration-visibility-mixed declaration-private-filter
  declaration-construction declaration-empty declaration-single declaration-cold declaration-hot-single
  declaration-hot declaration-missing declaration-observed declaration-workflow declaration-workflow-shared))
;; Compare indexed public access with safe scan selection on the same admitted
;; receiver and through identical Slot checks. Reflection outputs remain owned.
(def (declaration-workload width scenario)
  (def size (if (memq scenario '(declaration-single declaration-hot-single)) 1 width))
  (def name (make-symbol "field-" (1- size)))
  ;; Each cold receiver owns its descriptor graph; warm paths share only setup.
  (def (fresh)
    (make-object declarations: (for/collect (n (in-range size))
      (cons (make-symbol "field-" n) (.new Slot type: Integer constant: n)))))
  (def owner (and (memq scenario '(declaration-hot-single declaration-hot declaration-missing declaration-observed)) (fresh)))
  (when owner (read-slot owner name) (reference-read-slot owner name))
  (def enter (module-action "clan/poo/benchmarks/workloads/representation-service"
    'clan/poo/benchmarks/workloads/representation-service#catalog-workflow))
  ;; The full publication's inspector demands every typed declared field before
  ;; returning ordinary values to the existing shared FUN/refinement pipeline.
  (def (inspect read)
    (lambda (candidate)
      (for (entry (reflect-slots candidate)) (read candidate (car entry)))
      (.alist candidate)))
  ;; Observed timing charges the owner query on both sides, preserving ordered
  ;; descriptor deliveries. It does not cache a prior successful Type check.
  (def (action read reflect)
    (lambda ()
      (case scenario
        ((declaration-empty)
          (unless (equal? (reflect (make-object)) []) (error "empty reflection oracle")))
        ((declaration-construction)
          ;; Both sides construct and instantiate the same fresh descriptor graph.
          ;; This A/A phase exposes shared preparation/GC noise, not query savings.
          (let (candidate (fresh))
            (instantiate-object! candidate)
            (unless (= (prototype-map-length (object-%declarations candidate)) size)
              (error "declaration construction oracle"))))
        ((declaration-single declaration-cold)
          (unless (= (read (fresh) name) (1- size)) (error "cold declaration oracle")))
        ((declaration-hot-single declaration-hot)
          (unless (= (read owner name) (1- size)) (error "hot declaration oracle")))
        ((declaration-missing)
          (unless (Error? (with-catch identity (cut read owner 'missing))) (error "missing declaration oracle")))
        ((declaration-observed)
          (let (events [])
            (unless (and (= (call-with-slot-read-observer
              (lambda (event) (set! events (cons event events))) (cut read owner name)) (1- size))
              (pair? events)) (error "observed declaration oracle"))))
        ((declaration-workflow declaration-workflow-shared)
          (unless (equal? (enter (list size policy: 'compact shared?: (eq? scenario 'declaration-workflow-shared) inspect: (inspect read))) '#(24 30 36 6))
            (error "declaration publication oracle"))))
      #t))
  (values (action reference-read-slot reference-reflection) (action read-slot reflect-slots)))

;; Original directory preparation, isolated for a matched construction diagnostic.
;; Private input maps are identical on both sides, including empty C3 catalogs.
(def (materialized-directory sources)
  (prototype-map (delete-duplicates/hash
    (apply append (map prototype-map-list sources))
    key: car table: (make-hash-table-eq) from-end?: #t) policy: 'compact))
;; Original visibility preparation preserves callback order and always rebuilds.
;; This is a benchmark counterfactual, not another production cache/registry.
(def (materialized-visibility source)
  (prototype-map (foldr (lambda (entry rest)
    (if (.@ (cdr entry) hidden) rest (cons entry rest))) []
    (prototype-map-list source)) policy: (prototype-map-policy source)))
;; Previous all-pass-sharing filter, retained only as an attribution control.
;; It exports private input first; both sides retain the same final-root shortcut.
(def (snapshot-visibility source (keep? : :procedure))
  (def retained 0)
  (def entries (foldr (lambda (entry rest)
    (if (keep? (car entry) (cdr entry))
      (begin (set! retained (1+ retained)) (cons entry rest)) rest)) [] (prototype-map-list source)))
  (if (= retained (prototype-map-length source)) source
    (prototype-map entries policy: (prototype-map-policy source))))
;; Separate directory/index building from current visibility reads. Both sides
;; pay the same result oracle. Main cold/workflow phases still charge everything.
(def (declaration-preparation-workload size scenario)
  (def mixed? (eq? scenario 'declaration-visibility-mixed))
  (def entries (for/collect (n (in-range size))
    (cons (make-symbol "field-" n) (.new Slot type: Integer constant: n hidden: (and mixed? (zero? (modulo n 4)))))))
  (def source (prototype-map entries policy: 'compact))
  (def shared? (eq? scenario 'declaration-directory-shared))
  (def sources (if shared?
    (list (prototype-map (take entries (quotient size 2)) policy: 'compact)
          source (prototype-map (reverse entries) policy: 'tree))
    (list (prototype-map []) source (prototype-map []))))
  ;; Warm descriptor values only for this isolated component diagnostic.
  (for (entry entries) (.@ (cdr entry) hidden))
  (def expected (if mixed? (- size (quotient (+ size 3) 4)) size))
  ;; Directory controls compare identical ordered roots, including shared overlaps;
  ;; both pay deduplication/result capture, with only the input export differing.
  ;; Visibility controls measure old filtered-map construction versus all-pass reuse.
  (def (action direct?)
    (lambda ()
      (let (result (if (memq scenario '(declaration-directory declaration-directory-shared))
        (if direct? (prototype-map-merge-first sources policy: 'compact) (materialized-directory sources))
        (if direct? (prototype-map-filter source (lambda (_name descriptor) (not (.@ descriptor hidden))))
          (if (eq? scenario 'declaration-private-filter) (snapshot-visibility source (lambda (_name descriptor) (not (.@ descriptor hidden))))
            (materialized-visibility source)))))
        (unless (= (prototype-map-length result) expected) (error "declaration preparation oracle"))
        #t)))
  (values (action #f) (action #t)))

;; Compare value stores separately from certified offset resolution.
(def +slot-index-phases+
  '(slot-index-cold slot-index-shared slot-index-mixed slot-index-update slot-index-offset))

;; Both stores receive identical sparse rows and queries. Fresh symbolic
;; identities keep the cold shape new even after the same printed names recur.
(def (slot-index-workload width phase)
  (def missing (list 'uncomputed))
  (def absent (list 'absent))
  (def occupied (max 2 (quotient width 4)))
  ;; Distinct symbols of the same spelling must still compare by identity.
  (def sibling (string->uninterned-symbol "0"))
  (def (names)
    (for/collect (i (in-range width))
      (string->uninterned-symbol (number->string i))))
  ;; The exact false and Function payloads distinguish absence from presence.
  (def (rows keys)
    (cons (cons (car keys) #f)
      (map (cut cons <> identity) (cdr (take keys occupied)))))
  ;; Keep construction and seed writes under the existing storage policy.
  (def (prepare storage keys seed (previous #f))
    (parameterize ((slot-value-storage storage))
      (make-slot-values keys #f seed missing previous: previous)))
  ;; Compare the full mixed trace, including uncomputed and undeclared names.
  (def (verify table keys)
    (unless (= (hash-length table) occupied) (error "Slot index occupancy"))
    (for ((key keys) (i (in-range width)))
      (unless (eq? (hash-ref table key absent)
                   (cond ((zero? i) #f) ((< i occupied) identity) (else absent)))
        (error "Slot index value" i)))
    (unless (eq? (hash-ref table sibling absent) absent)
      (error "Slot index merged distinct symbols")) #t)
  ;; Warm fixtures are private to each side. Update charges eviction, growth,
  ;; refill and snapshot checks on a fresh store under both policies.
  (def (storage-action storage)
    (if (eq? phase 'slot-index-cold)
      (lambda () (let (keys (names)) (verify (prepare storage keys (rows keys)) keys)))
      (let* ((keys (names)) (seed (rows keys))
             (warm (prepare storage keys seed))
             (hint (slot-values-layout warm)))
        (case phase
          ((slot-index-shared) (lambda () (verify (prepare storage keys seed hint) keys)))
          ((slot-index-mixed) (cut verify warm keys))
          ((slot-index-update)
           (lambda ()
             (let* ((store (prepare storage keys seed hint)) (snapshot (hash-copy store))
                    (first (car keys)))
               (hash-remove! store first)
               (unless (eq? (hash-ref store first absent) absent) (error "Slot index eviction"))
               (hash-put! store sibling identity)
               (hash-put! store first #f)
               (unless (and (= (hash-length store) (1+ occupied))
                            (eq? (hash-ref store sibling absent) identity)
                            (eq? (hash-ref store first absent) #f))
                 (error "Slot index refill"))
               (verify snapshot keys))))))))
  ;; Fix the hash order and allocate serials in reverse. Only the first two
  ;; keys collide, so the expected order swaps that pair and keeps the rest.
  ;; Neither lookup defines the oracle.
  (def (offset-action guarded?)
    (def keys
      (for/collect (i (in-range width))
        (string->uninterned-symbol (number->string i) (if (= i 1) 0 i))))
    (def miss (string->uninterned-symbol "0" 0))
    (for-each object->serial-number (reverse keys))
    (let* ((layout (make-slot-layout keys #f missing))
           (ordered (cons (cadr keys) (cons (car keys) (cddr keys))))
           (names (append ordered (list miss)))
           (targets (if guarded? (map make-slot-cache names) names))
           (resolve (if guarded? (cut slot-cache-index <> layout)
                      (cut slot-layout-index layout <>))))
      (when guarded?
        (for ((site targets) (i (in-range width)))
          (slot-cache-bind! site layout 0 layout i)))
      (lambda ()
        (for ((target targets) (i (in-range (1+ width))))
          (unless (eqv? (resolve target) (and (< i width) i))
            (error "Slot offset resolution" i))) #t)))
  (if (eq? phase 'slot-index-offset)
    (values (offset-action #f) (offset-action #t))
    (values (storage-action 'hash) (storage-action 'vector))))

;; All representation workloads share the existing measurement engine.
(def +slot-value-phases+ '(slot-values-prepare slot-values-newshape slot-values-cold slot-values-hot slot-values-workflow slot-values-retry slot-values-count slot-values-observation slot-values-seed slot-values-redemand slot-values-grow slot-values-guard))
;; Both sides run the same evaluator, contracts, revisions and result oracle.
;; Cold phases charge construction; setup and both same-side controls are retained.
(def (slot-values-workload size scenario)
  (def (action storage)
    (parameterize ((slot-value-storage storage))
      (def owner (force-object (.o value: #f callback: identity)))
      (def site (and (eq? storage 'vector) (make-slot-cache 'value)))
      (def read (if site (cut .ref/inline <> site) (cut .ref <> 'value)))
      ;; Sparse declarations charge shape preparation once; repeated cardinality
      ;; observes computed cells only, without forcing the remaining declarations.
      (def sparse (and (eq? scenario 'slot-values-count)
        (make-slot-values (for/collect ((i (in-range size)))
          (string->symbol (string-append "sparse-" (number->string i)))) #f (list (cons 'present #f)) (list 'uncomputed))))
      ;; Both representations receive the same finite sparse seed. Setup owns
      ;; source preparation; each measured operation constructs an independent store.
      (def seed (and (memq scenario '(slot-values-seed slot-values-grow)) (make-hash-table-symbolic)))
      (when seed (hash-put! seed 'value #f) (hash-put! seed 'callback identity))
      (def seed-names (and seed (append '(value callback)
        (for/collect ((i (in-range size))) (string->symbol (number->string i))))))
      (def denied? #t)
      (def failing (.o (value (if denied? (raise 'value-store-refused) #f))))
      (lambda ()
        (parameterize ((slot-value-storage storage))
          (case scenario
            ((slot-values-redemand)
             (unless (equal? (service.value-store-redemand-workflow storage) '#(6 #t #t))
               (error "redemand workflow oracle")))
            ((slot-values-guard)
             ;; Evict only the value; unchanged shape/owner guards stay valid.
             ;; Both sides charge deletion, ordinary demand and the same oracle.
             (read owner)
             (evict-slot-for-test! (%live-object-instance owner) 'value)
             (unless (not (read owner)) (error "guard redemand oracle")))
            ((slot-values-grow)
             ;; Each action owns fresh preparation and one absent-key insertion.
             ;; Existing cells include false and a function; the seed stays separate.
             (let (fresh (if (eq? storage 'vector)
                          (HashTable (make-slot-layout seed-names seed (list 'uncomputed)))
                          (hash-copy seed)))
               (hash-put! fresh 'added #f)
               (unless (and (= 3 (hash-length fresh)) (not (hash-ref fresh 'added))
                            (not (hash-ref fresh 'value)) (eq? (hash-ref fresh 'callback) identity)
                            (= 2 (hash-length seed))) (error "growth oracle"))))
            ((slot-values-seed)
             (let (fresh (if (eq? storage 'vector)
                          (HashTable (make-slot-layout seed-names seed (list 'uncomputed)))
                          (hash-copy seed)))
               (unless (and (= 2 (hash-length fresh)) (not (hash-ref fresh 'value))
                            (eq? (hash-ref fresh 'callback) identity)) (error "seed oracle"))
               (hash-clear! fresh)
               (unless (= 2 (hash-length seed)) (error "seed source was aliased"))))
            ((slot-values-count)
             (unless (= (for/fold (total 0) ((_ (in-range (* size 16))))
                          (+ total (hash-length sparse))) (* size 16))
               (error "sparse cardinality oracle")))
            ((slot-values-observation)
             (unless (equal? (service.value-store-observation-workflow storage)
                       '#(#(1 2 3 1 0) #(1 2 3 1 0) 2))
               (error "observation workflow oracle")))
            ((slot-values-prepare)
             (let (fresh (.o value: #f callback: identity))
               (instantiate-object! fresh) (unless (= 0 (hash-length (object-instance fresh))) (error "value prepare oracle"))))
            ((slot-values-newshape)
             (let* ((key (string->uninterned-symbol "fresh"))
                    (fresh (make-object slots: (list (cons key ($constant-slot-spec #f)))))
                    (access (and (eq? storage 'vector) (make-slot-cache key))))
               (unless (not (if access (.ref/inline fresh access) (.ref fresh key)))
                 (error "fresh shape oracle"))))
            ((slot-values-hot) (unless (not (read owner)) (error "value hot oracle")))
            ((slot-values-cold)
             (let ((fresh (.o value: #f callback: identity))
                   (access (and (eq? storage 'vector) (make-slot-cache 'value))))
               (unless (and (not (if access (.ref/inline fresh access) (.ref fresh 'value)))
                            (eq? (.ref fresh 'callback) identity)) (error "value cold oracle"))))
            ((slot-values-retry)
             (set! denied? #t) (uninstantiate-object! failing)
             (unless (eq? (with-catch identity (cut read failing)) 'value-store-refused)
               (error "value refusal oracle"))
             (set! denied? #f)
             (unless (not (read failing)) (error "value retry oracle")))
            (else (service.value-storage-workflow size storage)))
          #t))))
  (values (action 'hash) (action 'vector)))

;; Both complete workflows admit malformed rows, retain warm state, retry with
;; false/Function seeds and revise a shared parent. Only the existing value store
;; differs; construction and failed preparation stay inside both timed actions.
(def (layout-admission-workload size)
  (def (action storage)
    (lambda ()
      (for (_ (in-range size))
        (unless (equal? (parameterize ((slot-value-storage storage))
                         (service.layout-admission-workflow)) '#(5 9 11 #t))
          (error "layout admission workflow oracle"))) #t))
  (values (action 'hash) (action 'vector)))

;; Compare explicit conservative declarations with actual observed getters in
;; one compiler context and one existing value backend. New/cold/hot costs stay
;; separate; complete workflows retain equal client results and original refusal.
(def (dependency-workload size scenario)
  (if (memq scenario '(slot-dependencies-capture slot-dependencies-check slot-dependencies-register))
    (dependency-boundary-workload size scenario)
    (let ()
      ;; Preparation is charged by the existing paired runner, including warm sites.
      (def (action observed?)
        (def service (and (eq? scenario 'slot-dependencies-hot) (service.dependency-service observed?)))
        (def owner (and service (.get service aggregate)))
        (def site (and service (make-slot-cache 'value)))
        (when owner (unless (= (.ref/inline owner site) 24) (error "dependency warm oracle")))
        (lambda ()
          (for (_ (in-range size))
            (case scenario
              ((slot-dependencies-new)
                (let (fresh (service.dependency-service observed?))
                  (unless (= ((.get fresh calls)) 0) (error "dependency construction demanded a field"))))
              ((slot-dependencies-hot)
                (for (_ (in-range 64))
                  (unless (= (.ref/inline owner site) 24) (error "dependency hot oracle"))))
              ((slot-dependencies-workflow)
                (unless (equal? (service.dependency-workflow observed?) '#(24 24 30 30 42 #t))
                  (error "dependency complete workflow oracle")))
              (else (error "unknown dependency phase" scenario)))) #t))
      (values (action #f) (action #t)))))

;; Attribute capture, repeated live validation and weak registration separately.
;; These are diagnostic pairs, not alternative admission policies. The complete
;; workflow above retains every validation and charges its whole construction.
(def (dependency-boundary-workload size scenario)
  ;; Both sides own fresh equivalent services, graph records and target owners.
  (def (action candidate?)
    (def service (service.dependency-service #f))
    (def receiver (.get service aggregate))
    (unless (= (.get receiver value) 24) (error "dependency boundary warm oracle"))
    (defvalues (_value roots) (%call-with-recorded-slot-reads (cut .ref receiver 'value)))
    ;; Existing replay owns graph enumeration; the study adds no DFS or issuer.
    (defvalues (_replayed reads) (%call-with-recorded-slot-reads (cut reobserve-slot-reads! roots)))
    (def sources (filter (lambda (source) (not (eq? source receiver))) (map slot-read-receiver reads)))
    (def unique (delete-duplicates/hash sources table: (make-hash-table-eq)))
    (def target (.o marker: #f))
    (unless (and (pair? reads) (pair? unique) (< (length unique) (length sources)))
      (error "dependency diagnostic lacks repeated source reads"))
    (displayln "SLOT-DEPENDENCY-COUNTS " scenario " reads=" (length reads)
      " source-occurrences=" (length sources) " receivers=" (length unique))
    (lambda ()
      (for (_ (in-range size))
        (case scenario
          ((slot-dependencies-capture)
            (let (value (if candidate?
                         (let-values (((value _) (%call-with-recorded-slot-reads (cut .ref receiver 'value)))) value)
                         (without-observation (cut .ref receiver 'value))))
              (unless (= value 24) (error "dependency capture oracle"))))
          ((slot-dependencies-check)
            ;; Charge the second pass rather than silently deleting it. Repeated
            ;; keys/epochs still require their own live checks in the real path.
            (for (_ (in-range (if candidate? 2 1)))
              (unless (andmap object-read-current? reads) (error "dependency check oracle"))))
          ((slot-dependencies-register)
            (for-each (cut depend-on-object! target <>) (if candidate? unique sources))))) #t))
  (values (action #f) (action #t)))


;; Shape construction belongs beside the existing representation workloads.
(def (shape-workload size scenario)
  (if (memq scenario '(slot-shape-batch slot-shape-batch-workflow))
    (batch-shape-workload size scenario)
    (let ()
      (def names (for/collect (n (in-range size)) (string->symbol (string-append "extra-" (number->string n)))))
      (def entries (map (lambda (name) (cons name #f)) names))
      (def initial (list->hash-table entries))
      (def old (make-slot-layout names initial absent-value))
      (def added (string->uninterned-symbol "extra-growth"))
      (def (action reuse?)
        (lambda ()
          (if (eq? scenario 'slot-shape-retire)
            (service.shape-prune-workflow size reuse?)
          (if (memq scenario '(slot-shape-prepare slot-shape-grow slot-shape-prune))
            (let (layout (make-slot-layout
              (if (eq? scenario 'slot-shape-prune)
                (append (reverse (drop names (quotient size 2))) (drop names (quotient size 2)))
                (append (reverse names) (if (eq? scenario 'slot-shape-grow) (list added) []) names))
              initial absent-value previous: (and reuse? old)))
              (unless (eq? (slot-layout-ref layout (slot-layout-index layout (list-ref names (if (eq? scenario 'slot-shape-prune) (quotient size 2) 0)))) #f)
                (error "shape preparation oracle"))
              (when (eq? scenario 'slot-shape-grow)
                (unless (eq? (slot-layout-ref layout (slot-layout-index layout added)) absent-value)
                  (error "shape extension forced an uncomputed cell"))))
            (begin
              (load-module "clan/poo/benchmarks/workloads/representation-service")
              (let* ((recipe (.o inherit: [service.Service (object<-alist entries)] tariff: 3))
                     (owners (for/collect (n (in-range 4)) (.o inherit: [recipe] capacity: n)))
                     (site (make-slot-cache 'total)) (delivered 0)
                     (consume (checked-action service.ValidService
                       (lambda (owner)
                         (unless reuse? (%live-object-layout owner))
                         (let (total (.ref/inline owner site))
                           (set! delivered (1+ delivered)) total)))))
                ;; Exactly one checked boundary owns refinement. Only its admitted
                ;; receiver is prepared/read; original sources get no duplicate layout.
                (def (visit tariff)
                  (.putslot! recipe 'tariff ($constant-slot-spec tariff))
                  (let (total (for/fold (sum 0) (owner owners) (+ sum (consume owner))))
                    (unless (= total (+ 12 (* 6 tariff))) (error "shape workflow oracle"))))
                (visit 3)
                (when (eq? scenario 'slot-shape-change) (.putslot! recipe 'approval ($constant-slot-spec #f)))
                (visit 4)
                (.putslot! recipe 'tariff ($constant-slot-spec -1))
                (unless (and (TypeError? (with-catch identity (cut consume (car owners)))) (= delivered 8))
                  (error "shape refused consumer oracle"))
                (when (eq? scenario 'slot-shape-change) (.removeslot! recipe 'approval))
                (visit 5)
                (unless (= delivered 12) (error "shape delivery oracle"))))))
          #t))
      (values (action #f) (action #t))
    )))

;; Compare the same admitted metadata with full sorting and bounded order reuse.
;; Each complete action includes construction, current values, refusal and retry.
(def (batch-shape-workload size scenario)
  (if (eq? scenario 'slot-shape-batch-workflow)
    (let ()
      ;; Validate the full client result on both arms, after all preparation costs.
      (def (action reuse?)
        (lambda ()
          (unless (equal? (service.batch-shape-workflow size reuse?) '#(65 19 6))
            (error "batch workflow oracle")) #t))
      (values (action #f) (action #t)))
    (let ()
      (def names (for/collect (i (in-range size))
        (string->uninterned-symbol (string-append "batch-" (number->string i)))))
      (def added (for/collect (i (in-range size))
        (string->uninterned-symbol (string-append "new-batch-" (number->string i)))))
      (for ((name names) (new added))
        (object->serial-number name) (object->serial-number new))
      (def delta (max 1 (quotient size 4)))
      (def target (append (drop names delta) (take added (min size (* 2 delta)))))
      (def seed (make-hash-table-symbolic))
      (hash-put! seed (car target) #f) (hash-put! seed (cadr target) identity)
      ;; Setup remains part of the paired runner's preparation receipt.
      (def old (make-slot-layout names #f absent-value))
      (def (action reuse?)
        (lambda ()
          (def fresh (make-slot-layout target seed absent-value previous: (and reuse? old)))
          (unless (and (not (slot-layout-ref fresh (slot-layout-index fresh (car target))))
                       (eq? (slot-layout-ref fresh (slot-layout-index fresh (cadr target))) identity))
            (error "batch preparation oracle")) #t))
      (values (action #f) (action #t)))))

(extern namespace: clan/poo/object %live-object-instance)

(extern namespace: clan/poo/object %live-object-layout)
