;;; Finite dependency order and revisions of owned DAG schedules.
(import (only-in :gerbil/runtime/thread with-lock)
        (only-in :gerbil/runtime/interface interface-instance-object)
        (only-in :gerbil/runtime/hash symbol-hash-table?)
        (only-in :gerbil/runtime/table symbolic-table-ref symbolic-table-set!)
        :std/iter
        (only-in :std/list/list delete-duplicates/hash)
        (only-in :std/list/list-builder with-list-builder)
        (only-in :std/struct/rbtree RBTree rbtree-copy rbtree-ref rbtree-put! rbtree-put
                 rbtree-remove rbtree-fold rbtree-foldr rbtree-for-each rbtree-size rbtree->list
                 rbtree-empty?)
        (only-in ../support/base %compare-symbol-identity %graph-table-seed %with-application-table-seeds)
        (only-in ../support/index index roster
                 %index %index-project %index-ref %index-fork %index-write! %index-retire!
                 %index? %index-base %index-changes
                 %make-ordinal-buckets %ordinal-bucket-ref %ordinal-roster
                 %roster %roster-cold-index %roster-width %roster-position %roster-keys %roster-append %roster-retire)
        (only-in ../object/read-route standard-symbol-table-writes?)
        (only-in ../object/slot-observation %call-with-recorded-slot-reads %record-slot-reads!
                 %slot-read-active? slot-read-observers-compatible?)
        (only-in ./computation Computation.)
        ../object
        (only-in ../mop/prototype define-type)
        ../support/option)

(export Declaration. declaration declaration/rows define remove set-base revise reconfigure support schedule reschedule
        schedule-order/rows
        schedule? schedule-source schedule-order schedule-reads schedule-work schedule-supports?
        schedule-owned schedule-owned? schedule-revision apply-schedule-revision
        %reschedule-owned-support %schedule-support-revision %schedule-revision-retirements %schedule-same-program?
        affected-owners schedule-invalidation schedule-invalidate! %apply-schedule-revision-with-invalidation
        %schedule-replacement-invalidate!
        %reverse-bucket-remove %reverse-bucket-add %for-each-reverse-bucket
        %capture-component-source %component-source-view %edit-component-source
        %component-source-current! %with-component-source
        %splice-witness-tree %witness-span %witness-tree-current? %witness-tree-stamp
        %witness-tree-left %witness-tree-right %witness-tree-evidence
        failure? failure-kind failure-key)

(extern namespace: clan/poo/graph/computation %computation-constructor-current?)
(extern namespace: clan/poo/object/read-route %ordinal-index-routes-current? %gc-scratch-routes-current?
  %standard-symbol-table-lookup?)
(extern namespace: clan/poo/object/prototype-map %stock-struct-construction?)
(extern namespace: clan/poo/object/slot-observation %make-owned-list %borrow-owned-list)
(defstruct %schedule
  (source order (reads :- :procedure) adjacency (ranks :- index) (reverse :- index)
   supported work (positions :- :vector) position-changes
   (rank-frontier :- :fixnum) owned roster)
  final: #t)
(defalias schedule? %schedule?)
(defalias schedule-source %schedule-source)
(def (schedule-order (scheduled : %schedule))
  (cond ((not scheduled.owned) (force scheduled.order))
        ((not scheduled.position-changes)
         (vector->list scheduled.positions))
        (else (list-copy (force scheduled.order)))))
(defalias schedule-reads %schedule-reads)
(defalias schedule-work %schedule-work)
(def (schedule-supports? (scheduled : %schedule) key) => :boolean
  (if (and (symbol? key)
           (let (supported scheduled.supported)
             (if supported (hash-key? supported key)
               (%index-ref scheduled.ranks key #f))))
    #t #f))
(defstruct failure ((kind :- :symbol) key) final: #t)
(def (keys! keys (seen #f))
  (unless (and (list? keys) (andmap symbol? keys)) (error "component keys must be symbols"))
  (delete-duplicates/hash keys table: (or seen (make-hash-table seed: (%graph-table-seed))) from-end?: #t))
(def (index-keys (keys :- :list) (index (make-hash-table-eq)))
  (for (key keys) (hash-put! index key #t)) index)
(def (table entries (result (make-hash-table-eq)))
  (for (entry entries)
    (unless (and (pair? entry) (symbol? (car entry))) (error "invalid component binding"))
    (when (hash-key? result (car entry)) (error "duplicate component binding" (car entry)))
    (hash-put! result (car entry) (cdr entry)))
  result)
(define-type (Declaration. @ [] keys .code .base))
(def declaration-constructor-revision (object-revision Declaration.))
(def (declaration keys codes (base []))
  (def names (keys! keys))
  (def programs (table codes))
  (def values (table base))
  (.cc Declaration. keys: names .code: (cut hash-get programs <>) .base: (cut hash-get values <>)))

;; The source owns the roster and row spines. The generated .code method
;; materializes one Computation on demand, with a separately owned public row.
(def declared-rows-slot (gensym 'declared-rows))
(def declared-rows-access (cons 'declared-rows 'access))
(defstruct %row-source ((authorize :- :procedure)) final: #t)
(defstruct %packed-rows
  ((names :- :vector) buckets (offsets :- :u32vector) (targets :- :u32vector) (direction :- :fixnum))
  final: #t)

(def (%decode-ordinal-row (names :- :vector) (offsets :- :u32vector) (targets :- :u32vector) (owner :- :fixnum))
  (def lo (u32vector-ref offsets owner))
  (let decode ((hi (u32vector-ref offsets (fx+ owner 1))) (row []))
    (if (fx= hi lo) row
      (let (at (fx- hi 1))
        (decode at (cons (vector-ref names (u32vector-ref targets at)) row))))))

(def (row-declaration names (code :- :procedure) (bases :- (Table :t :t)) published (load-keys #f))
  (def owner #f)
  (def generation #f)
  (def (authorize token query)
    (and (eq? token declared-rows-access) (eq? query owner)
         (= (object-revision query) generation) published))
  (set! owner (.cc Declaration. keys: names .code: code .base: (cut hash-get bases <>)
    declared-rows-slot (make-%row-source authorize)))
  (when load-keys (.putslot! owner 'keys ($thunk-slot-spec load-keys)))
  (seal-object! owner)
  (set! generation (object-revision owner))
  owner)

(def (packed-row-declaration keys offsets targets evaluate base)
  (unless (and (or (vector? keys) (list? keys)) (u32vector? offsets)
               (u32vector? targets) (procedure? evaluate))
    (error "packed declaration requires an owner roster and u32 offset and target vectors"))
  (def names (if (vector? keys) (vector-copy keys) (list->vector keys)))
  (def count (vector-length names))
  (unless (and (fixnum? (* 2 count)) (<= (* 2 count) 4294967295)
               (= (u32vector-length offsets) (1+ count)))
    (error "packed offsets must delimit one row per component owner"))
  (def buckets (%make-ordinal-buckets names))
  (def positions
    (and (not buckets)
      (let (positions (make-hash-table-symbolic size: count seed: (%graph-table-seed)))
        (for ((key (in-vector names)) (i (in-range count)))
          (unless (symbol? key) (error "symbolic captured owner required" key))
          (when (hash-key? positions key) (error "distinct captured owners required"))
          (hash-put! positions key i))
        positions)))
  (set! offsets (u32vector-copy offsets))
  (set! targets (u32vector-copy targets))
  (def edge-count (u32vector-length targets))
  (def direction 3)
  (def distinct? #t)
  (def marks #f)
  (unless (zero? (u32vector-ref offsets 0)) (error "first packed offset must be zero"))
  (for (node (in-range count))
    (def start (u32vector-ref offsets node))
    (def stop (u32vector-ref offsets (fx+ node 1)))
    (unless (and (fx<= start stop) (fx<= stop edge-count))
      (error "invalid packed offsets" (vector-ref names node) start stop))
    (def width (fx- stop start))
    (when (and distinct? (fx> width 2) (not marks))
      (set! marks (make-u32vector count 0)))
    (let scan ((at start))
      (when (fx< at stop)
        (let (target (u32vector-ref targets at))
          (unless (fx< target count)
            (error "unsupported component ordinal" (vector-ref names node) target))
          (cond ((fx< target node) (set! direction (fxand direction 1)))
                ((fx> target node) (set! direction (fxand direction 2))))
          (when (and distinct? (fx> width 2))
            (let (stamp (fx+ node 1))
              (if (fx= (u32vector-ref marks target) stamp) (set! distinct? #f)
                (u32vector-set! marks target stamp))))
          (scan (fx+ at 1)))))
    (when (and (fx= width 2)
               (fx= (u32vector-ref targets start) (u32vector-ref targets (fx+ start 1))))
      (set! distinct? #f)))
  (unless (= (u32vector-ref offsets count) edge-count)
    (error "packed rows leave unclaimed targets"))
  (def (code key)
    (let (i (and (symbol? key)
                 (if buckets (%ordinal-bucket-ref buckets key) (hash-get positions key))))
      (and i (.cc Computation. reads: (%decode-ordinal-row names offsets targets i)
               .evaluate: (cut evaluate key <>)))))
  ;; Repeated arcs keep the normal row normalization and public raw order.
  (row-declaration #f code (table base)
    (and buckets distinct? (make-%packed-rows names buckets offsets targets direction))
    (lambda () (%make-owned-list (vector->list names)))))

(def (declaration/rows keys rows evaluate (base []) targets: (targets #f))
  (if targets (packed-row-declaration keys rows targets evaluate base)
    (symbolic-row-declaration keys rows evaluate base)))

(def (symbolic-row-declaration keys rows evaluate base)
  (unless (and (list? keys) (vector? rows) (procedure? evaluate))
    (error "one dependency row per component owner and a component evaluator required"))
  (def roster (%make-owned-list keys))
  (def names (%borrow-owned-list roster))
  (unless (= (length names) (vector-length rows))
    (error "one dependency row per component owner required"))
  ;; Gambit's vector-map retains a frame per element. Fill the owned vector
  ;; in source order so admission uses bounded stack at graph scale.
  (def entries (make-vector (vector-length rows)))
  (for ((row (in-vector rows)) (i (in-range (vector-length rows))))
    (vector-set! entries i
      (cond ((not row) #f)
            ((list? row) (list-copy row))
            (else (error "dependency row must be a finite list" row)))))
  (def bases (table base))
  (def positions (delay
    (let (positions (make-hash-table-symbolic size: (vector-length entries) seed: (%graph-table-seed)))
      (for ((key names) (i (in-range (vector-length entries))))
        (unless (and (symbol? key) (not (hash-key? positions key)))
          (error "distinct symbolic component owners required" key))
        (hash-put! positions key i))
      positions)))
  (def (materialize key row)
    (.cc Computation. reads: (list-copy row) .evaluate: (cut evaluate key <>)))
  (row-declaration roster
    (lambda (key)
      (let* ((i (hash-get (force positions) key)) (row (and i (vector-ref entries i))))
        (and row (materialize key row))))
    bases entries))

;; A clone inherits its public methods, but only the issuer can lend rows.
;; Active collection or a changed constructor keeps the ordinary read path.
(def (%declared-row-source spec)
  (let* ((binding (and (object? spec) (object-direct-slot-specification spec declared-rows-slot)))
         (source (and ($constant-slot-spec? binding) ($constant-slot-spec-value binding))))
    (and (%row-source? source)
         (not (%slot-read-active?)) (slot-read-observers-compatible? [])
         (= (object-revision Declaration.) declaration-constructor-revision)
         (%computation-constructor-current?)
         (%stock-struct-construction? object::t 15 object:::init!)
         (%ordinal-index-routes-current?) (%gc-scratch-routes-current?)
         ((%row-source-authorize source) declared-rows-access spec))))
(def (define spec key code)
  (unless (symbol? key) (error "component key must be a symbol"))
  (.cc spec keys: (if (memq key (.@ spec keys)) (.@ spec keys) (append (.@ spec keys) (list key)))
       .code: (lambda (query) (if (eq? key query) code (.call spec .code query)))))
(def (set-base spec key value)
  (unless (symbol? key) (error "component key must be a symbol"))
  (unless (or (not value) (some? value)) (error "base must be an option"))
  (.cc spec .base: (lambda (query) (if (eq? key query) value (.call spec .base query)))))
;; Apply one checked, immutable batch over existing support. Code/base entries
;; have independent namespaces: one node may change both, but duplicate writes
;; within either list refuse. No intermediate graph is scheduled or published.
;; A #f code removes its equation; a #f base is explicit absence, not no-op.
(def (%revise spec codes bases known-index)
  (def programs (table codes))
  (def values (table bases))
  (def supported (or known-index (index-keys (.@ spec keys))))
  (unless (andmap (lambda (entry) (hash-key? supported (car entry))) (append codes bases))
    (error "revision target outside component support"))
  (unless (andmap (lambda (entry) (or (not (cdr entry)) (some? (cdr entry)))) bases)
    (error "revision base must be an optional outcome"))
  (.cc spec
    .code: (lambda (key)
             (let (found (hash-ref programs key missing-reverse-edit))
               (if (eq? found missing-reverse-edit) (.call spec .code key) found)))
    .base: (lambda (key)
             (let (found (hash-ref values key missing-reverse-edit))
               (if (eq? found missing-reverse-edit) (.call spec .base key) found)))))
(def (revise spec codes (bases [])) (%revise spec codes bases #f))
;; Change finite support and code/base in one immutable batch. Removed keys lose
;; both bindings; newly supported keys never inherit latent old definitions.
;; Surviving keys keep exact identities until explicitly edited. Final dangling
;; reads are rejected by SCC/schedule validation before construction/approval.
(def (reconfigure spec keys codes (bases []))
  (unless (and (list? keys) (andmap symbol? keys)
               (= (length keys) (length (delete-duplicates/hash keys
                                          table: (make-hash-table seed: (%graph-table-seed))))))
    (error "distinct final component support required"))
  (def previous (index-keys (.@ spec keys)))
  (def supported (index-keys keys))
  (def kept (lambda (key) (and (hash-key? supported key) (hash-key? previous key))))
  (%revise (.cc spec keys: keys
    .code: (lambda (key) (and (kept key) (.call spec .code key)))
    .base: (lambda (key) (and (kept key) (.call spec .base key)))) codes bases supported))
(def (remove spec key)
  (.cc (set-base spec key #f) .code: (lambda (query) (if (eq? key query) #f (.call spec .code query)))))
(def (support spec keys) (.cc spec keys: (keys! keys)))
(def (work (owners :- :fixnum) (footprints :- :fixnum) (buckets :- :fixnum) (edges :- :fixnum)
           (assignments :- :fixnum) (checks :- :fixnum) (copies :- :fixnum) (materialized :- :fixnum)
           (writes 0) (source-writes 0) (retired-bucket-count 0) (retired-reader-count 0))
  (.o owner-checks: owners footprint-reads: footprints search-buckets: buckets
      search-edges: edges rank-writes: assignments incident-checks: checks
      copied-entries: copies order-materialized: materialized patch-writes: writes
      source-patch-writes: source-writes
      retirement-buckets: retired-bucket-count retirement-readers: retired-reader-count))

(def (read-projection index owned) => :procedure
  ;; Explicitly owned snapshots never expose their authoritative row spines.
  (if owned (lambda (key)
              (let (row (%index-ref index key #f))
                (unless row (raise (make-failure 'unsupported key)))
                (list-copy row)))
    (lambda (key) (%index-ref index key))))
(def (materialize-order (positions :- :vector) changes)
  ;; Merge the sorted sparse assignments into the private cold order.
  ;; Only this explicit projection constructs the complete list.
  (def updates (rbtree->list changes))
  (with-list-builder (add)
    (let loop ((index 0) (rest updates))
      (cond ((= index (vector-length positions))
             (for (entry rest) (add (cdr entry))))
            ((and (pair? rest) (= index (caar rest)))
             (when (cdar rest) (add (cdar rest)))
             (loop (1+ index) (cdr rest)))
            (else (add (vector-ref positions index)) (loop (1+ index) rest))))))
(def (indexed-schedule spec (emit :- :procedure) reads (read-row :- :procedure) adjacency
                       (supported :- (Table :t :t)) receipt owned sparse-inverse? edgeless? roster hub) => %schedule
  (def ranks (if owned (make-hash-table-symbolic size: (hash-length supported) seed: (%graph-table-seed))
                       (make-hash-table-eq)))
  (def readers (if (and owned (not sparse-inverse?))
                 (make-hash-table-symbolic size: (hash-length supported) seed: (%graph-table-seed))
                 (make-hash-table-symbolic seed: (%graph-table-seed))))
  (def positions (make-vector (hash-length supported)))
  (def rank 0)
  (def hub-readers [])
  (emit (lambda (key)
    (vector-set! positions rank key)
    (hash-put! ranks key rank)
    (set! rank (fx+ rank 1))
    (unless sparse-inverse? (hash-put! readers key []))
    (when (and hub (pair? (read-row key)))
      (set! hub-readers (cons key hub-readers)))))
  (cond (hub (hash-put! readers hub hub-readers))
        ((not edgeless?)
         (for (key (in-vector positions))
           (for (dep (read-row key))
             (hash-put! readers dep (cons key (hash-ref readers dep [])))))))
  (make-%schedule spec (delay (vector->list positions))
    (if owned (read-projection adjacency owned) (lambda (key) (hash-ref reads key)))
    adjacency (%index ranks)
    (%index readers) supported receipt positions #f (vector-length positions) owned roster))
(def (source-row spec (key :- :symbol))
  (def code (.call spec .code key))
  (if code (keys! (.@ code reads)) []))
(def (schedule spec) => %schedule
  (schedule-rows spec (list-copy (.@ spec keys)) (cut source-row spec <>)))
(def (emit-dependency-order (keys :- :list) (supported :- (Table :t :t)) (read-row :- :procedure) (add :- :procedure))
  (def states (make-hash-table-eq))
  (def (visit key)
    (unless (hash-key? supported key) (raise (make-failure 'unsupported key)))
    (case (hash-get states key)
      ((done) (void))
      ((active) (raise (make-failure 'cycle key)))
      (else (hash-put! states key 'active)
        (for-each visit (read-row key))
        (hash-put! states key 'done) (add key))))
  (for-each visit keys))

;; Borrow a hash table from symbols to ordered dependency lists. Supply a row
;; for each roster key and keep the table and lists stable during the call.
(def {K V} (schedule-order/rows keys (rows : (Table K V)))
  (def supported (make-hash-table-symbolic seed: (%graph-table-seed)))
  (def names (keys! keys supported))
  (with-list-builder (add)
    (emit-dependency-order names supported (cut hash-ref rows <>) add)))

(def (schedule-rows spec (keys :- :list) row (owned #f) (known-support #f) (footprints #f)
                    (borrow-rows? #f)) => %schedule
  ;; The empty-capture arm supplies no row reader: all authored capture has
  ;; already finished, and every admitted owner gets the implicit empty row.
  (def implicit-empty? (not row))
  (def projection (if implicit-empty? (lambda (_) []) (and borrow-rows? row)))
  (def reads (and (not projection)
    (if owned
      (make-hash-table-symbolic size: (hash-length known-support) seed: (%graph-table-seed))
      (make-hash-table-eq))))
  (def read-row (or projection (cut hash-ref reads <>)))
  (def supported (or known-support (make-hash-table-eq)))
  ;; Private certificate: #f means no edges, a symbol means one provider,
  ;; #t means multiple providers (or an invalid row requiring ordinary DFS).
  (def inverse-root #f)
  (unless implicit-empty?
    (for (key keys)
      (unless known-support (hash-put! supported key #t))
      (def captured (row key))
      (when reads (hash-put! reads key captured))
      (when (and owned (not (eq? inverse-root #t)) (not (null? captured)))
        (set! inverse-root
          (if (and (pair? captured) (null? (cdr captured))
                   (or (not inverse-root) (eq? inverse-root (car captured))))
            (car captured) #t)))))
  (def (emit add)
    (cond
      ((and owned (not inverse-root)) (for-each add keys))
      ((and (symbol? inverse-root) (hash-key? supported inverse-root)
            (null? (read-row inverse-root)))
       (def emitted? #f)
       (for (key keys)
         (cond
           ((eq? key inverse-root)
            (unless emitted? (add key))
            (set! emitted? #t))
           (else
            (when (and (not emitted?) (pair? (read-row key)))
              (add inverse-root)
              (set! emitted? #t))
            (add key)))))
      (else (emit-dependency-order keys supported read-row add))))
  (def adjacency (if projection (%index-project supported projection) (%index reads)))
  (indexed-schedule spec emit reads read-row adjacency supported
    (work (length keys) (if implicit-empty? 0 (or footprints (length keys))) 0 0 0 0 0 (length keys)) owned
    (and owned (not (eq? inverse-root #t))) (and owned (not inverse-root))
    (and (not owned) keys) (and (symbol? inverse-root) inverse-root)))

;; An owned schedule saves each Computation's declared reads. Scheduling uses
;; those lists to order keys; value construction calls the evaluator later.
(extern namespace: clan/poo/object %bind-current-slot-reads %register-slot-dependencies!)
(defstruct %program (value (row :- :list) (with-current :- :procedure)) final: #t)
(defstruct %owned-source (keys (programs :- index) (bases :- index)) final: #t)
(defstruct %revision
  ((parent :- %schedule) (source :- %owned-source) changes (roots :- :list)
   checked footprints (added :- :list) (retired :- :list) retirement-readers)
  final: #t)
(def (%schedule-revision-retirements (ticket : %revision))
  (list-copy ticket.retired))
(def (schedule-owned? value) => :boolean
  (if (and (schedule? value) (%schedule-owned value)) #t #f))
(def (capture-program program (normalize keys!) (author-read? #f))
  (and program
       (let-values (((row support)
                     (%call-with-recorded-slot-reads
                       (lambda ()
                         (def reads (if author-read?
                                      (%with-application-table-seeds (lambda () (.get program reads)))
                                      (.get program reads)))
                         (list-copy (normalize reads))))))
         (def with-current (%bind-current-slot-reads support))
         (%record-slot-reads! support)
         (make-%program program row with-current))))
(def (capture-program-batch (action :- :procedure))
  (defvalues (result support) (%call-with-recorded-slot-reads action unique-roots?: #t))
  ;; A later author getter may invalidate an earlier accepted observation.
  ;; Validate all edited support before issuing the detached structural patch.
  (call-with-current-slot-reads support values)
  result)
(def (program-row program)
  (if program (using (program :- %program) program.row) []))
(def (owned-source-names (source :- %owned-source))
  (let (names source.keys)
    (if (procedure? names) (names) names)))
(def (program-action (captured :- %program)) => :procedure
  (lambda (provider)
    ((%program-with-current captured)
      (lambda (_) (.call captured.value .evaluate provider)))))
;; The closed stock materializer can consume the existing owned row directly.
;; Open observation still uses the public wrapper and its receiver identity.
(def (%schedule-program-action (scheduled : %schedule) key)
  (let (captured (%index-ref (%owned-source-programs scheduled.owned) key #f))
    (and captured (program-action captured))))
(def (owned-declaration (source :- %owned-source) (raw? #f))
  ;; The public source view may enumerate its own defensive copy explicitly.
  ;; Building a revision must not evaluate that slot.
  (seal-object!
    (.o keys: (list-copy (owned-source-names source))
    .code: (lambda (key)
      (let (captured (and (symbol? key) (%index-ref source.programs key #f)))
        (and captured
             (using (captured :- %program)
               (if raw? captured.value
                 (.o reads: (list-copy captured.row)
                     .evaluate: (program-action captured)))))))
    .base: (lambda (key) (and (symbol? key) (%index-ref source.bases key #f))))))
;; Stable source positions address persistent native dependency witnesses.
;; Unchanged children stay shared. Weak reverse links release retired parents.
(defstruct %witness-tree ((stamp :- object) left right evidence) final: #t)
(def (%witness-tree-current? tree) => :boolean
  (or (not tree) (zero? (object-revision (%witness-tree-stamp tree)))))
(def (%witness-span (width :- :fixnum) (minimum :- :fixnum))
  (if (>= width minimum) width (%witness-span (* 2 width) minimum)))
(def (%splice-witness-tree old (width :- :fixnum) (edits :- :list) (attach-leaf! :- :procedure) (register :- :procedure) minimum-width: (minimum width))
  (def pending [])
  (def (node left right evidence)
    (def result (make-%witness-tree (make-object) left right evidence))
    (set! pending (cons result pending))
    result)
  (def (walk old first width rest)
    (cond
     ((or (null? rest) (>= (caar rest) (+ first width))) (values old rest))
     ((= width 1)
      (def evidence (cdar rest))
      (values (and evidence (node #f #f evidence)) (cdr rest)))
     (else
      (def half (quotient width 2))
      (defvalues (left next) (walk (and old (%witness-tree-left old)) first half rest))
      (defvalues (right tail) (walk (and old (%witness-tree-right old)) (+ first half) (- width half) next))
      (values (and (or left right) (node left right #f)) tail))))
  ;; The old tree occupies the leftmost original span. Build new ancestors
  ;; directly with their final children so replaced roots are never registered.
  (def (grow span rest)
    (if (= span width) (walk old 0 width rest)
      (let (half (quotient span 2))
        (defvalues (left next) (grow half rest))
        (defvalues (right tail) (walk #f half half next))
        (values (and (or left right) (node left right #f)) tail))))
  (def (attach! tree)
    (def stamp (%witness-tree-stamp tree))
    (def evidence (%witness-tree-evidence tree))
    (def left (%witness-tree-left tree))
    (def right (%witness-tree-right tree))
    (def current?
      (if evidence (attach-leaf! stamp evidence)
        (begin
          (when left (depend-on-object! stamp (%witness-tree-stamp left)))
          (when right (depend-on-object! stamp (%witness-tree-stamp right)))
          (and (%witness-tree-current? left) (%witness-tree-current? right)))))
    ;; Linking to an already dirty child cannot replay its past invalidation.
    (unless current? (uninstantiate-object! stamp)))
  (defvalues (root rest) (grow (%witness-span width minimum) edits))
  (unless (null? rest) (error "witness positions disagree with owned support"))
  ;; Allocate nodes before registration. The coordinator can then link them
  ;; under its lock in child-to-parent order using only native evidence.
  (when (pair? pending)
    (let (nodes (reverse pending))
      (register (lambda () (for-each attach! nodes)))))
  root)

(defstruct %component-source
  ((storage :- %owned-source) (roster :- roster) (authority :- object)
   code-witnesses base-witnesses (span :- :fixnum))
  final: #t)
(def (component-row! reads)
  (unless (and (list? reads) (andmap symbol? reads)) (error "component reads must be symbols"))
  (if (and (pair? reads) (pair? (cdr reads)))
    (delete-duplicates/hash reads table: (make-hash-table-symbolic seed: (%graph-table-seed)))
    reads))
(def (capture-component-program program (supported? :- :procedure))
  (def captured (capture-program program component-row! #t))
  (for (key (program-row captured))
    (unless (supported? key) (raise (make-failure 'unsupported key))))
  captured)
(def (capture-source-evidence (action :- :procedure))
  (defvalues (result reads) (%call-with-recorded-slot-reads action))
  (%record-slot-reads! reads)
  (values result (and (pair? reads) reads)))
(def (attach-source-evidence! witness reads) => :boolean
  (%register-slot-dependencies! witness reads)
  #t)
(def (%component-source-current! (source : %component-source))
  (unless (and (zero? (object-revision source.authority))
               (%witness-tree-current? source.code-witnesses)
               (%witness-tree-current? source.base-witnesses))
    (error "component source generation is stale")))
(def (%with-component-source (source : %component-source) (action : :procedure))
  (%component-source-current! source)
  (def (protect tree active) (if tree (cons (%witness-tree-stamp tree) active) active))
  (def active (protect source.code-witnesses
                (protect source.base-witnesses (active-object-constructions))))
  (parameterize ((active-object-constructions (cons source.authority active)))
    (begin0 (action) (%component-source-current! source))))
(def (%component-source-view (source : %component-source) raw?: (raw? #f))
  (owned-declaration source.storage raw?))
(def (%with-component-source-rows (source : %component-source) (prepare : :procedure))
  ;; Called within %with-component-source. Only the structural SCC
  ;; preparation borrows these rows; public declarations return copies.
  (def storage source.storage)
  (def programs (%owned-source-programs storage))
  (prepare (owned-source-names storage)
    (lambda (key) (program-row (%index-ref programs key #f)))
    source.roster))
;; The observable key read still runs. Borrow only the current issuer's
;; exact symbolic order and check the table route before replacing writes.
(def (admit-component-roster (names :- :list) (count :- :fixnum) packed)
  (def packed-names (and packed (%packed-rows-names packed)))
  (def reuse?
    (and packed-names (= count (vector-length packed-names))
         (let walk ((keys names) (node 0))
           (or (null? keys)
               (and (eq? (car keys) (vector-ref packed-names node))
                    (walk (cdr keys) (fx+ node 1)))))))
  (def positions (if reuse? (make-hash-table-symbolic seed: (%graph-table-seed))
                   (make-hash-table-symbolic size: count seed: (%graph-table-seed))))
  (if (and reuse? (standard-symbol-table-writes? positions) (%standard-symbol-table-lookup? positions))
    (%ordinal-roster packed-names (%packed-rows-buckets packed))
    (let ()
      (for ((key names) (position (in-range count)))
        (unless (and (symbol? key) (not (hash-key? positions key)))
          (error "distinct symbolic component owners required" key))
        (hash-put! positions key position))
      (%roster names positions))))

(def (%capture-component-source spec (register : :procedure)) => %component-source
  (def publication (%declared-row-source spec))
  (defvalues (names key-reads) (capture-source-evidence (lambda () (list-copy (.get spec keys)))))
  (def count (length names))
  (def packed (and (%packed-rows? publication)
                   (eq? publication (%declared-row-source spec)) publication))
  (def roster (admit-component-roster names count packed))
  (defvalues (accessors accessor-reads)
    (capture-source-evidence (lambda ()
      (def code (.get spec .code))
      (cons code (.get spec .base)))))
  (def code (car accessors))
  (def base (cdr accessors))
  (def programs (make-hash-table-symbolic seed: (%graph-table-seed)))
  (def bases (make-hash-table-symbolic seed: (%graph-table-seed)))
  (def code-edits [])
  (def base-edits [])
  (def supported?
    (let (positions (%roster-cold-index roster names))
      (if positions (cut hash-key? positions <>) (cut %roster-position roster <>))))
  (for ((key names) (position (in-range count)))
    (defvalues (program code-reads)
      (capture-source-evidence (lambda () (capture-component-program (code key) supported?))))
    (defvalues (value base-reads) (capture-source-evidence (lambda () (base key))))
    (unless (or (not value) (some? value)) (error "component base must be an optional outcome" key))
    (when program (hash-put! programs key program))
    (when value (hash-put! bases key value))
    (when code-reads (set! code-edits (cons (cons position code-reads) code-edits)))
    (when base-reads (set! base-edits (cons (cons position base-reads) base-edits))))
  (def stamp (make-object))
  (def authority-reads (append (or key-reads []) (or accessor-reads [])))
  (when (pair? authority-reads) (register (lambda () (attach-source-evidence! stamp authority-reads))))
  (def span (max 1 count))
  (using (source
           (make-%component-source (make-%owned-source names (%index programs) (%index bases))
             roster stamp
             (%splice-witness-tree #f span (reverse code-edits) attach-source-evidence! register)
             (%splice-witness-tree #f span (reverse base-edits) attach-source-evidence! register) span)
           :- %component-source)
    (%component-source-current! source)
    source))
(def (%edit-component-source (prior : %component-source) codes bases (register : :procedure) added: (added []) removed: (removed []))
  (%with-component-source prior
    (lambda ()
      (def previous (%component-source-roster prior))
      (def padded (if (null? added) previous (%roster-append previous added)))
      (def roster (if (null? removed) padded (%roster-retire padded removed)))
      (def supported? (cut %roster-position roster <>))
      (def programs (table codes (make-hash-table-symbolic)))
      (def values (table bases (make-hash-table-symbolic)))
      (def code-keys (map car codes))
      (def base-keys (map car bases))
      (check-edit-targets supported? code-keys base-keys values)
      (def old (%component-source-storage prior))
      (def next-programs (if (and (null? code-keys) (null? removed)) (%owned-source-programs old)
                           (%index-fork (%owned-source-programs old))))
      (def next-bases (if (and (null? base-keys) (null? removed)) (%owned-source-bases old)
                        (%index-fork (%owned-source-bases old))))
      (def code-edits [])
      (def rows
        (for/collect (key code-keys)
          (defvalues (captured reads)
            (capture-source-evidence (lambda () (capture-component-program (hash-ref programs key) supported?))))
          (set! code-edits (cons (cons (supported? key) reads) code-edits))
          (%index-write! next-programs key captured)
          (cons key (program-row captured))))
      (for (key base-keys) (%index-write! next-bases key (hash-ref values key)))
      (def removed-witnesses
        (for/collect (key removed)
          (%index-retire! next-programs key)
          (%index-retire! next-bases key)
          (cons (%roster-position previous key) #f)))
      (def span (%component-source-span prior))
      (def minimum (%roster-width roster))
      (def (splice tree edits)
        (%splice-witness-tree tree span
          (list-sort (lambda (a b) (< (car a) (car b))) edits) attach-source-evidence! register
          minimum-width: minimum))
      (def keys (if (eq? previous roster) (%owned-source-keys old) (cut %roster-keys roster)))
      (def result
        (make-%component-source (make-%owned-source keys next-programs next-bases)
          roster (%component-source-authority prior)
          (splice (%component-source-code-witnesses prior) (append removed-witnesses code-edits))
          (splice (%component-source-base-witnesses prior)
            (append removed-witnesses (map (lambda (key) (cons (supported? key) #f)) base-keys)))
          (%witness-span span minimum)))
      (%component-source-current! result)
      ;; Only this combined result can supply both successor code and rows.
      (vector result rows (append code-keys base-keys) padded))))

;; This source projection is paired with an admitted retirement in the same
;; predecessor partition. The coordinator still owns successor installation.
(def (%retire-component-source (prior : %component-source) (keys : :list) (register : :procedure))
  (%with-component-source prior
    (lambda ()
      (def old prior.storage)
      (def previous prior.roster)
      (def roster (%roster-retire previous keys))
      (def programs (%index-fork (%owned-source-programs old)))
      (def bases (%index-fork (%owned-source-bases old)))
      (def removed
        (map (lambda (key)
               (def position (and (symbol? key) (%roster-position previous key)))
               (unless position (raise (make-failure 'unsupported key)))
               (%index-retire! programs key)
               (%index-retire! bases key)
               (cons position #f)) keys))
      (def edits (list-sort (lambda (a b) (< (car a) (car b))) removed))
      (def span prior.span)
      (def (splice tree)
        (%splice-witness-tree tree span edits attach-source-evidence! register))
      (def result
        (make-%component-source (make-%owned-source (cut %roster-keys roster) programs bases)
          roster prior.authority
          (splice prior.code-witnesses)
          (splice prior.base-witnesses) span))
      (%component-source-current! result)
      result)))

(def (check-edit-targets (supports? :- :procedure) (code-keys :- :list) (base-keys :- :list) bases)
  (def (check key)
    (unless (supports? key) (raise (make-failure 'unsupported key))))
  (for-each check code-keys)
  (for-each
    (lambda (key)
      (check key)
      (let (value (hash-ref bases key))
        (unless (or (not value) (some? value)) (error "revision base must be an optional outcome"))))
    base-keys))
(def (schedule-owned keys codes (bases [])) => %schedule
  (schedule-owned/rows keys codes bases #t))
(def (schedule-owned/rows keys codes bases (implicit-allowed? :- :boolean)) => %schedule
  (def supported (make-hash-table-symbolic seed: (%graph-table-seed)))
  (def names (keys! keys supported))
  (def programs (table codes))
  (def values (table bases (make-hash-table-symbolic seed: (%graph-table-seed))))
  (def code-keys (map car codes))
  (check-edit-targets (cut hash-key? supported <>) code-keys (map car bases) values)
  (capture-program-batch
    (lambda ()
      (for (key code-keys)
        (hash-put! programs key (capture-program (hash-ref programs key))))))
  (def source (make-%owned-source names
    (%index programs) (%index values)))
  (def implicit-empty? (and implicit-allowed? (zero? (hash-length programs))))
  (schedule-rows (owned-declaration source) names
    (and (not implicit-empty?) (lambda (key) (program-row (hash-get programs key))))
    source supported #f #t))
;; A quotient with a changed roster still needs a full schedule certificate.
;; Keep admitted program identities and capture only explicitly changed rows.
(def (%reschedule-owned-support prior keys codes) => %schedule
  (unless (schedule-owned? prior) (error "support change requires an owned schedule"))
  (def names (keys! keys))
  (unless (= (length keys) (length names)) (error "duplicate component support"))
  (def supported (index-keys names (make-hash-table-symbolic size: (length names))))
  (def entries (table codes (make-hash-table-symbolic)))
  (def code-keys (map car codes))
  (check-edit-targets (cut hash-key? supported <>) code-keys [] #f)
  (def old (%schedule-owned prior))
  ;; Distinct, supported edits of this cardinality cover the successor
  ;; roster. No predecessor program can be observed from this new base.
  (def complete? (= (hash-length entries) (hash-length supported)))
  (def program-base (and complete? (make-hash-table-symbolic size: (hash-length supported))))
  (def programs (if complete? (%index program-base) (%index-fork (%owned-source-programs old))))
  (def put-program! (if complete? (cut hash-put! program-base <> <>) (cut %index-write! programs <> <>)))
  (def old-bases (%owned-source-bases old))
  (def survivors (and complete? (make-hash-table-symbolic)))
  (def bases
    (if complete?
      (%index survivors)
      (let (retained (%index-fork old-bases))
        (for (key (owned-source-names old))
          (unless (hash-key? supported key)
            (put-program! key #f)
            (%index-write! retained key #f)))
        retained)))
  (capture-program-batch
    (lambda ()
      (for (key code-keys)
        (put-program! key (capture-program (hash-ref entries key)))
        (when survivors
          (let (base (%index-ref old-bases key #f))
            (when base (hash-put! survivors key base)))))))
  (def owned (make-%owned-source names programs bases))
  (schedule-rows (owned-declaration owned) names
    (lambda (key) (program-row (%index-ref programs key #f)))
    owned supported (length code-keys)))
(def (%schedule-same-program? (old : %schedule) (next : %schedule) key) => :boolean
  (def previous old.owned)
  (def current next.owned)
  (if (if (and previous current)
        (eq? (%index-ref (%owned-source-programs previous) key #f)
             (%index-ref (%owned-source-programs current) key #f))
        (eq? (.call (schedule-source old) .code key) (.call (schedule-source next) .code key)))
    #t #f))
(def (merge-support-roster (old :- :list) (added :- :list) (retired :- (Table :t :t)) (before? :- :procedure))
  (with-list-builder (add)
    (let merge ((retained old) (fresh added))
      (cond ((null? retained) (for-each add fresh))
            ((hash-key? retired (car retained)) (merge (cdr retained) fresh))
            ((and (pair? fresh) (before? (car fresh) (car retained)))
             (add (car fresh)) (merge retained (cdr fresh)))
            (else (add (car retained)) (merge (cdr retained) fresh))))))
;; Source ordering is supplied by the admitted partition's immutable ranks.
;; The successor roster itself is derived only from validated additions and
;; retirements, and is enumerated for public keys or independent approval.
(def (%schedule-support-revision prior codes added retired before? representatives: (representatives #f)) => %revision
  (schedule-revision-for prior codes [] added retired before? representatives))
(def (schedule-revision prior codes (bases [])) => %revision
  (schedule-revision-for prior codes bases [] [] #f #f))
(def (schedule-revision-for prior codes bases added retired before? representatives) => %revision
  (unless (schedule-owned? prior) (error "revision requires an owned schedule"))
  (def old (%schedule-owned prior))
  (def checked-programs (table codes))
  (def checked-bases (table bases))
  (def added-keys (and before? (list-copy (keys! added))))
  (def retired-keys (and before? (list-copy (keys! retired))))
  (def adds (and before? (index-keys added-keys)))
  (def removes (and before? (index-keys retired-keys)))
  (def (active? key)
    (if before?
      (and (not (hash-key? removes key))
           (or (hash-key? adds key) (schedule-supports? prior key)))
      (schedule-supports? prior key)))
  (def retirement-readers 0)
  (when before?
    (unless (and (= (length added) (length added-keys)) (= (length retired) (length retired-keys)))
      (error "duplicate quotient support edit"))
    (for (key added-keys)
      (when (or (schedule-supports? prior key) (not (hash-key? checked-programs key)))
        (raise (make-failure 'unsupported key))))
    (for (key retired-keys)
      (unless (schedule-supports? prior key) (raise (make-failure 'unsupported key)))
      (%for-each-reverse-bucket
        (lambda (consumer)
          (set! retirement-readers (1+ retirement-readers))
          (when (and (active? consumer) (not (hash-key? checked-programs consumer)))
            (raise (make-failure 'unsupported key))))
        (%index-ref (%schedule-reverse prior) key []))))
  ;; No author callback runs before binding and ordering the whole request.
  ;; Do not read the caller's mutable pairs after the first capture starts.
  (def code-keys (map car codes))
  (def base-keys (map car bases))
  (check-edit-targets active? code-keys base-keys checked-bases)
  (def programs (%index-fork (%owned-source-programs old)))
  (def values (%index-fork (%owned-source-bases old)))
  (def changes [])
  (def footprints 0)
  (capture-program-batch
    (lambda ()
      (for (key code-keys)
        (def captured (capture-program (hash-ref checked-programs key)))
        (when captured (set! footprints (1+ footprints)))
        (def row (program-row captured))
        (for (dep row)
          (unless (active? dep) (raise (make-failure 'unsupported dep))))
        (unless (equal? row (or (%index-ref (%schedule-adjacency prior) key #f) []))
          (set! changes (cons (cons key row) changes)))
        (rbtree-put! (%index-changes programs) key captured))))
  (for (key base-keys)
    (rbtree-put! (%index-changes values) key (hash-ref checked-bases key)))
  (def names (%owned-source-keys old))
  (when before?
    (for (key retired-keys)
      (%index-retire! programs key)
      (%index-retire! values key)
      (set! changes (cons (list key) changes)))
    ;; The admitted partition can supply the complete successor roster
    ;; directly without forcing predecessor snapshots.
    (let (roster (delay (if representatives (representatives)
                          (merge-support-roster (owned-source-names old)
                            (list-sort before? (list-copy added-keys)) removes before?))))
      (set! names (lambda () (force roster)))))
  (make-%revision prior (make-%owned-source names programs values)
    (reverse changes) (delete-duplicates/hash (append code-keys base-keys)
                       table: (make-hash-table seed: (%graph-table-seed)))
    (+ (hash-length checked-programs) (hash-length checked-bases)) footprints
    (or added-keys []) (or retired-keys []) retirement-readers))
(def (apply-schedule-revision prior ticket affected?: (affected? #f))
  (%apply-schedule-revision-with-invalidation prior ticket affected? #f))
;; Only the actual revision ticket supplies roots. Reusing the old inverse is
;; exact when support identities are stable and every edited row is a root.
(def (%apply-schedule-revision-with-invalidation prior ticket affected? invalidation)
  (unless (and (%revision? ticket) (eq? prior (%revision-parent ticket)))
    (raise (make-failure 'stale-revision #f)))
  (when invalidation (require-schedule-invalidation! prior invalidation))
  (def source (%revision-source ticket))
  (def spec (owned-declaration source))
  (def changed (%revision-changes ticket))
  (def checked (%revision-checked ticket))
  (def footprints (%revision-footprints ticket))
  (def added (%revision-added ticket))
  (def retired (%revision-retired ticket))
  (def result
    (if (and (null? changed) (null? added) (null? retired))
      (retain-schedule prior spec checked footprints source checked)
      (repair-order prior spec changed footprints checked source
        (+ checked (* 2 (length retired))) added retired (%revision-retirement-readers ticket))))
  (if affected?
    (let-values (((reached counts)
                  (if (and invalidation (null? added) (null? retired))
                    (revision-invalidated-owners prior invalidation (%revision-roots ticket))
                    (let (counts (vector 0 0))
                      (values (affected-owners (%schedule-reverse result) (%revision-roots ticket) counts)
                              counts)))))
      (def ranks (%schedule-ranks result))
      (def ordered (list-sort (lambda (a b) (< (%index-ref ranks a) (%index-ref ranks b)))
                     (hash-keys reached)))
      (values result ordered counts))
    result))
(def (retain-schedule (prior :- %schedule) spec (checked :- :fixnum) (footprints :- :fixnum) (owned #f) (source-writes 0)) => %schedule
  (make-%schedule spec prior.order (schedule-reads prior)
    prior.adjacency prior.ranks prior.reverse
    prior.supported (work checked footprints 0 0 0 0 0 0 0 source-writes)
    prior.positions prior.position-changes prior.rank-frontier
    owned prior.roster))

;; An unknown declaration cannot inherit rows on the basis of two live
;; program lookups. Read the incoming rows once against the admitted snapshot.
;; Owned revisions use the ticket path above to avoid enumerating the roster.
(def (reschedule (prior : %schedule) spec) => %schedule
  (def keys (list-copy (.@ spec keys)))
  (if (not (equal? keys prior.roster))
    (schedule-rows spec keys (cut source-row spec <>))
    (let ((changes []) (footprints 0))
      (for (key keys)
        (def code (.call spec .code key))
        (when code (set! footprints (1+ footprints)))
        (def row (if code (keys! (.@ code reads)) []))
        (unless (equal? row (%index-ref prior.adjacency key))
          (for (dep row)
            (unless (schedule-supports? prior dep) (raise (make-failure 'unsupported dep))))
          (set! changes (cons (cons key row) changes))))
      (if (null? changes)
        (retain-schedule prior spec (length keys) footprints)
        (repair-order prior spec (reverse changes) footprints (length keys))))))

;; A deletion owns only its mask and the path-copied active insertions.
;; The immutable base spine stays borrowed from the prior schedule.
(defstruct reverse-bucket ((base :- :list) edited added (next :- :fixnum)) final: #t)
(def (reverse-bucket-remove row (owner :- :symbol))
  (if (reverse-bucket? row)
    (using (row :- reverse-bucket)
      (let* ((edited row.edited)
             (insertion (rbtree-ref edited owner #f))
             (added row.added))
        (let (remaining
               (if (and insertion (not (cdr insertion))) (rbtree-remove edited owner)
                 (rbtree-put edited owner #f)))
          (if (rbtree-empty? remaining) row.base
            (make-reverse-bucket row.base remaining
              (if insertion (rbtree-remove added (car insertion)) added)
              row.next)))))
    (make-reverse-bucket row (rbtree-put (RBTree %compare-symbol-identity) owner #f) (RBTree -) 0)))
(def (reverse-bucket-add row (owner :- :symbol)) => reverse-bucket
  (if (reverse-bucket? row)
    (using (row :- reverse-bucket)
      ;; The standard forward iterator sees the newest insertion first.
      (let* ((ordinal (- row.next))
             (edited row.edited)
             ;; This edge is absent. An existing edit is its borrowed-row mask.
             (masked? (not (eq? (rbtree-ref edited owner missing-reverse-edit)
                               missing-reverse-edit))))
        (make-reverse-bucket row.base
          (rbtree-put edited owner (cons ordinal masked?))
          (rbtree-put row.added ordinal owner)
          (1+ row.next))))
    ;; Keep the admitted spine separate even when the first edit is an
    ;; insertion. Otherwise the first deletion would borrow that insertion
    ;; as cold data and retain its mask for the lifetime of the bucket.
    (make-reverse-bucket row
      (rbtree-put (RBTree %compare-symbol-identity) owner (cons 0 #f))
      (rbtree-put (RBTree -) 0 owner)
      1)))
(defalias %reverse-bucket-remove reverse-bucket-remove)
(defalias %reverse-bucket-add reverse-bucket-add)
(def (only-masked-owner edited)
  (rbtree-fold (lambda (owner _value _seed) owner) #f edited))
(def (bucket-mask edited)
  (if (= (rbtree-size edited) 1)
    (only-masked-owner edited)
    (let (mask (make-hash-table-symbolic size: (rbtree-size edited)))
      (rbtree-for-each (lambda (owner _value) (hash-put! mask owner #t)) edited)
      mask)))
(def (reverse-bucket-members row)
  (if (reverse-bucket? row)
    (using (row :- reverse-bucket)
      (let ((mask (bucket-mask row.edited))
            (base row.base))
        (rbtree-foldr (lambda (_ordinal owner tail) (cons owner tail))
          (if (symbol? mask)
            (filter (lambda (owner) (not (eq? mask owner))) base)
            (filter (lambda (owner) (not (hash-key? mask owner))) base))
          row.added)))
    row))
(def (%for-each-reverse-bucket (visit :- :procedure) row)
  (if (reverse-bucket? row)
    (using (row :- reverse-bucket)
      (let ((mask (bucket-mask row.edited))
            (base row.base))
        (rbtree-for-each (lambda (_ordinal owner) (visit owner)) row.added)
        (if (symbol? mask)
          (for-each (lambda (owner) (unless (eq? mask owner) (visit owner))) base)
          (for-each (lambda (owner) (unless (hash-key? mask owner) (visit owner))) base))))
    (for-each visit row)))

;; Visit an edited list of readers in order. Prepend only accepted readers
;; to the search queue and count every reader visited.
(def (edited-search-frontier (row :- reverse-bucket) (accept? :- :procedure) (rest :- :list))
  (def reversed [])
  (def edges 0)
  (%for-each-reverse-bucket
    (lambda (owner)
      (set! edges (1+ edges))
      (when (accept? owner)
        (set! reversed (cons owner reversed))))
    row)
  (values (append-reverse! reversed rest) edges))

;;; Pearce/Kelly stable relabel, consumer -> provider orientation.
;;; All mutations belong to an unpublished candidate. Prior indices and values
;;; remain immutable on failure and during reentrant construction callbacks.
(def (repair-order (prior :- %schedule) spec (changes :- :list) (footprints :- :fixnum) (checked :- :fixnum)
                   (owned #f) (source-writes 0) (added []) (retired []) (retirement-readers 0)) => %schedule
  (def reads (%index-fork (%schedule-adjacency prior)))
  (def ranks (%index-fork (%schedule-ranks prior)))
  (def copied-entries 0)
  (def readers (%index-fork (%schedule-reverse prior)))
  (def positions (%schedule-positions prior))
  (def old-positions (%schedule-position-changes prior))
  (def position-changes #f)
  (def frontier (%schedule-rank-frontier prior))
  (def patch-writes 0)
  (def (patch! changes key value)
    (rbtree-put! changes key value)
    (set! patch-writes (1+ patch-writes)))
  (def (index-set! index key value)
    (patch! (%index-changes index) key value))
  (def (index-retire! index key (absent #f))
    (%index-retire! index key absent)
    (set! patch-writes (1+ patch-writes)))
  (def (position-index!)
    (unless position-changes
      (set! position-changes (if old-positions (rbtree-copy old-positions) (RBTree -))))
    position-changes)
  (def additions [])
  (def buckets 0)
  (def edges 0)
  (def assignments 0)
  (def checks 0)
  (def (rank key) (%index-ref ranks key))
  (def (members row)
    (def index (make-hash-table-eq))
    (for (key row) (hash-put! index key #t)) index)
  ;; New representatives start isolated. Appended ranks cannot collide
  ;; with a retained rank, including any previously appended label.
  (for (key added)
    (index-set! reads key [])
    (index-set! readers key [])
    (index-set! ranks key frontier)
    (patch! (position-index!) frontier key)
    (set! frontier (1+ frontier)))
  ;; Remove every deleted edge before admitting additions: a replacement batch
  ;; must not be refused for a transient cycle absent from its final graph.
  (for (entry changes)
    (def key (car entry))
    (def old (%index-ref reads key))
    (def fresh (cdr entry))
    (def old-index (members old))
    (def new-index (members fresh))
    (index-set! reads key (filter (cut hash-key? new-index <>) old))
    (for (dep old)
      (unless (hash-key? new-index dep)
        (index-set! readers dep (reverse-bucket-remove (%index-ref readers dep []) key))))
    (for (dep fresh)
      (unless (hash-key? old-index dep) (set! additions (cons (cons key dep) additions)))))
  ;; Retired rows are in the deletion batch above. All surviving readers
  ;; of a retired provider were checked against the predecessor inverse.
  (for (key retired)
    (def label (rank key))
    (if (< label (vector-length positions))
      (patch! (position-index!) label #f)
      (let (current (position-index!))
        (set! position-changes (rbtree-remove current label))
        (set! patch-writes (1+ patch-writes))))
    (index-retire! ranks key)
    (index-retire! readers key []))
  (def (search adjacency root low high (intersection #f))
    (def seen (make-hash-table-eq))
    ;; The admitted DAG certifies the other bound. Deletions cannot break it,
    ;; and each prior insertion was checked before this search starts.
    (def forward? (eq? adjacency reads))
    (def complete? (if forward? (zero? low) (>= high (1- frontier))))
    ;; Partial intervals keep the former predicate and its query path.
    (def within? (lambda (dep) (<= low (rank dep) high)))
    (if complete?
      (let ()
      (def marks #f)
      (def entered 0)
      (def last-intersection #f)
      (let walk ((frames (list (list root))) (found []))
        (cond
          ((null? frames) (values found (or marks seen) entered last-intersection))
          ((null? (car frames)) (walk (cdr frames) found))
          (else
           (def frame (car frames))
           (def key
             (if (reverse-cursor? frame)
               (let (reader (reverse-cursor-pop! frame))
                 (when reader (set! edges (fx+ edges 1)))
                 (when (reverse-cursor-empty? frame) (set-car! frames []))
                 reader)
               (begin0 (car frame) (set-car! frames (cdr frame)))))
           (def label (and key marks (rank key)))
           (if (or (not key)
                   (if marks (fx= (u8vector-ref marks label) 1) (hash-key? seen key)))
             (walk frames found)
             (let (row (%index-ref adjacency key []))
               (set! entered (fx+ entered 1))
               (when (and intersection (hash-key? intersection key))
                 (set! last-intersection key))
               (cond (marks (u8vector-set! marks label 1))
                     ((and (not forward?) (<= frontier (* 32 entered)))
                      (set! marks (make-u8vector frontier 0))
                      (for (owner found) (u8vector-set! marks (rank owner) 1))
                      (u8vector-set! marks (rank key) 1)
                      (set! seen #f))
                     (else (hash-put! seen key #t)))
               (set! buckets (fx+ buckets 1))
               (if (reverse-bucket? row)
                 (walk (cons (open-reverse-cursor row) frames) (if marks [] (cons key found)))
                 (begin
                   (set! edges (fx+ edges (length row)))
                   (walk (if (null? row) frames (cons row frames)) (if marks [] (cons key found)))))))))))
    (let loop ((pending (list root)) (found []))
      (if (null? pending) (values found seen #f #f)
        (let ((key (car pending)) (rest (cdr pending)))
          (if (hash-key? seen key) (loop rest found)
            (begin
              (hash-put! seen key #t)
              (set! buckets (1+ buckets))
              (let (row (if forward? (%index-ref adjacency key) (%index-ref adjacency key [])))
                (if (and (not complete?) (reverse-bucket? row))
                  (let-values (((next live-edges)
                                (edited-search-frontier row within? rest)))
                    (set! edges (+ edges live-edges))
                    (loop next (cons key found)))
                  (let (members (reverse-bucket-members row))
                    ;; Count boundary edges too; pruning is not free work.
                    (set! edges (+ edges (length members)))
                    (loop (append (if complete? members (filter within? members)) rest)
                      (cons key found))))))))))))
  (for (addition (reverse additions))
    (def consumer (car addition))
    (def provider (cdr addition))
    (unless (< (rank provider) (rank consumer))
      (let ((low (rank consumer)) (high (rank provider)))

      (defvalues (forward f-index _forward-count _forward-cycle) (search reads provider low high))
      (when (hash-key? f-index consumer) (raise (make-failure 'cycle consumer)))

      (defvalues (backward b-index backward-count cycle) (search readers consumer low high f-index))
      (when cycle (raise (make-failure 'cycle cycle)))
      (for (key backward)
        (when (hash-key? f-index key) (raise (make-failure 'cycle key))))
      ;; Capture each old rank before writing any assignment. Sort each
      ;; frontier once and merge the old labels as assignments consume them.
      (def (ranked keys)
        (list-sort! (lambda (a b) (< (car a) (car b)))
          (map (lambda (key) (cons (rank key) key)) keys)))

      (def providers (ranked forward))
      (def dense? (u8vector? b-index))
      (def rebase? (and dense? (>= frontier 32768) (null? added) (null? retired)
                        (not old-positions) (not position-changes)
                        (= frontier (vector-length positions))
                        (>= backward-count (quotient frontier 2))))
      (def new-positions (and rebase? (vector-copy positions)))


      (def consumers (and (not dense?) (ranked backward)))
      (set! backward #f)
      (def old-overlay (and dense? position-changes (rbtree-copy position-changes)))
      (def (old-owner label)
        (def fallback (and (< label (vector-length positions)) (vector-ref positions label)))
        (def overlay (or old-overlay old-positions))
        (if overlay (rbtree-ref overlay label fallback) fallback))
      (def (scan-mark label)
        (let scan ((label label))
          (cond ((fx= label frontier) #f)
                ((fx= (u8vector-ref b-index label) 1) label)
                (else (scan (fx+ label 1))))))
      (def (each-owner visit)
        (for (entry providers) (visit (cdr entry)))
        (if dense?
          (let loop ((label (scan-mark low)))
            (when label (visit (old-owner label)) (loop (scan-mark (fx+ label 1)))))
          (for (entry consumers) (visit (cdr entry)))))

      (def pending-providers providers)
      (def pending-consumers consumers)
      (def pending-mark (and dense? (scan-mark low)))
      (def (next-label!)
        (def next (if dense? pending-mark (and (pair? pending-consumers) (caar pending-consumers))))
        (if (and (pair? pending-providers)
                 (or (not next) (< (caar pending-providers) next)))
          (let (label (caar pending-providers))
            (set! pending-providers (cdr pending-providers))
            label)
          (begin
            (if dense? (set! pending-mark (scan-mark (fx+ next 1)))
              (set! pending-consumers (cdr pending-consumers)))
            next)))
      (each-owner (lambda (key)
        (def label (next-label!))
        (if rebase?
          (vector-set! new-positions label key)
          (begin
            (index-set! ranks key label)
            (patch! (position-index!) label key)))
        (set! assignments (1+ assignments))))
      (when rebase?
        (let (new-ranks (make-hash-table-symbolic size: frontier seed: (%graph-table-seed)))
          (for ((key (in-vector new-positions)) (label (in-range frontier)))
            (when key (hash-put! new-ranks key label)))
          (set! ranks (%index-fork (%index new-ranks)))
          (set! copied-entries (+ copied-entries frontier))))

      ;; Exact incident checks include unchanged consumers. No callback
      ;; runs between assigning ranks and checking their incident edges.
      (def check-label #f)
      (def (check-reader reader)
        (set! checks (fx+ checks 1))
        (unless (fx< check-label (rank reader))
          (raise (make-failure 'rank reader))))
      (each-owner (lambda (key)
        (set! check-label (rank key))
        (let loop ((row (%index-ref reads key)))
          (unless (null? row)
            (set! checks (fx+ checks 1))
            (unless (fx< (rank (car row)) check-label)
              (raise (make-failure 'rank key)))
            (loop (cdr row))))
        (%for-each-reverse-bucket check-reader (%index-ref readers key []))))

      (when rebase?
        (set! positions new-positions)
        (set! old-positions #f)
        (set! position-changes #f))))
    (unless (< (rank provider) (rank consumer)) (raise (make-failure 'rank consumer)))
    (index-set! reads consumer (cons provider (%index-ref reads consumer)))
    (index-set! readers provider (reverse-bucket-add (%index-ref readers provider []) consumer)))
  ;; Preserve the author's exact footprint order, independently of insertion
  ;; order used for validation. Reads were captured before the pure repair.
  (for (entry changes) (index-set! reads (car entry) (cdr entry)))
  (for (key retired) (index-retire! reads key))
  (let (order (if position-changes (delay (materialize-order positions position-changes))
                (if (positive? copied-entries) (delay (vector->list positions)) (%schedule-order prior))))
    (make-%schedule spec order (read-projection reads owned) reads ranks readers
      (and (null? added) (null? retired) (%schedule-supported prior))
      (work checked footprints buckets edges assignments checks copied-entries 0 patch-writes source-writes
        (length retired) retirement-readers)
      positions (or position-changes old-positions) frontier owned (%schedule-roster prior))))

(extern namespace: std/struct/rbtree RBTree-root Tree-left Tree-right Tree-value +empty+)

;; A cursor walks one provider's saved list of readers plus its edits.
;; The traversal owns the cursor and visited table; the schedule owns the rows.
;; Uses a zero-coroutine O(log N) left-spine stack over the added RBTree.
(defstruct reverse-cursor ((stack :- :list) (remaining :- :fixnum) (base :- :list) (masked? :- :procedure)) final: #t)
(def missing-reverse-edit (gensym 'missing-reverse-edit))
(def (push-rbtree-left node (stack :- :list)) => :list
  (let loop ((n node) (acc stack))
    (if (eq? n +empty+) acc
      (loop (Tree-left n) (cons n acc)))))
(def (open-reverse-cursor (row :- reverse-bucket)) => reverse-cursor
  (def edited row.edited)
  (def added row.added)
  (def width (rbtree-size added))
  (def masked?
    (if (fx= (rbtree-size edited) 1)
      (let (excluded (only-masked-owner edited)) (cut eq? excluded <>))
      (lambda (owner) (not (eq? (rbtree-ref edited owner missing-reverse-edit) missing-reverse-edit)))))
  (make-reverse-cursor
    (if (fx> width 0) (push-rbtree-left (RBTree-root added) '()) '())
    width row.base masked?))
(def (reverse-cursor-empty? (cursor :- reverse-cursor)) => :boolean
  (and (fx= cursor.remaining 0) (null? cursor.base)))
(def (reverse-cursor-pop! (cursor :- reverse-cursor))
  (if (fx> cursor.remaining 0)
    (let* ((stack cursor.stack)
           (node (car stack)))
      (set! cursor.remaining (fx- cursor.remaining 1))
      (set! cursor.stack (push-rbtree-left (Tree-right node) (cdr stack)))
      (Tree-value node))
    (let (base cursor.base)
      (set! cursor.base (cdr base))
      (and (not ((reverse-cursor-masked? cursor) (car base))) (car base)))))
(defstruct affected-work (readers marked raw-marked (frames :- :list) (tail :- :pair) receipt) final: #t)
(def (start-affected-work readers (receipt #f)) => affected-work
  (def marked (make-hash-table-symbolic seed: (%graph-table-seed)))
  (def raw-readers (if (%index? readers) readers (interface-instance-object readers)))
  (def raw-marked (interface-instance-object marked))
  (unless (and (or (%index? raw-readers) (symbol-hash-table? raw-readers))
               (symbol-hash-table? raw-marked))
    (error "symbolic inverse index required"))
  (def tail (list []))
  (make-affected-work raw-readers marked raw-marked tail tail receipt))

;; Fuel counts popped occurrences, including already visited owners and
;; masked base entries. Masked entries consume work without entering the
;; logical frontier. A pause retains the cursor and every older root.
(def (advance-affected-work! (work :- affected-work) roots (fuel #f)) => :boolean
  (unless (and (or (not fuel) (and (fixnum? fuel) (fx>= fuel 0)))
               (list? roots) (andmap symbol? roots))
    (error "invalid inverse work extension"))
  (when (pair? roots)
    (let ((old-tail work.tail) (new-tail (list [])))
      (set-car! old-tail (append roots []))
      (set-cdr! old-tail new-tail)
      (set! work.tail new-tail)))
  (def tail work.tail)
  (def readers work.readers)
  (def marked work.raw-marked)
  (def receipt work.receipt)
  (def (pop! frames)
    (let (frame (car frames))
      (if (reverse-cursor? frame)
        (let (name (reverse-cursor-pop! frame))
          (when (reverse-cursor-empty? frame) (set-car! frames []))
          (when receipt
            (using (receipt :- :vector)
              (when name (vector-set! receipt 1 (1+ (vector-ref receipt 1))))
              (when (> (vector-length receipt) 2)
                (vector-set! receipt 2 (1+ (vector-ref receipt 2))))))
          name)
        (begin0 (car frame) (set-car! frames (cdr frame))))))
  (if (let walk ((frames work.frames) (remaining fuel))
        (cond ((eq? frames tail) (set! work.frames tail) #t)
              ((null? (car frames)) (walk (cdr frames) remaining))
              ((and remaining (fx= remaining 0))
               (set! work.frames frames) #f)
              (else
               (let ((name (pop! frames)) (next (and remaining (fx- remaining 1))))
                 (if (or (not name) (symbolic-table-ref marked name #f)) (walk frames next)
                   (let (row (if (%index? readers) (%index-ref readers name [])
                               (symbolic-table-ref readers name [])))
                     (symbolic-table-set! marked name #t)
                     (when receipt
                       (using (receipt :- :vector)
                         (vector-set! receipt 0 (1+ (vector-ref receipt 0)))
                         (unless (reverse-bucket? row)
                           (vector-set! receipt 1 (+ (vector-ref receipt 1) (length row))))))
                     (walk (cons (if (reverse-bucket? row) (open-reverse-cursor row) row) frames) next)))))))
    #t #f))

(def (affected-owners readers roots (receipt #f) (removed []))
  (using (work (start-affected-work readers receipt) :- affected-work)
    (advance-affected-work! work roots)
    (when (pair? removed) (advance-affected-work! work removed))
    work.marked))

;; One work state belongs to one admitted schedule. Its mutex protects only
;; frame updates and capture of the reached set, never a producer callback.
(defstruct %invalidation ((schedule :- %schedule) (work :- affected-work) lock roots) final: #t)
(def (schedule-invalidation (scheduled : %schedule)) => %invalidation
  (def readers scheduled.reverse)
  (make-%invalidation scheduled
    (start-affected-work (if (%index-changes readers) readers (%index-base readers)))
    (make-mutex 'schedule-invalidation) (make-hash-table-symbolic)))
(def (require-schedule-invalidation! (scheduled :- %schedule) invalidation)
  (unless (and (%invalidation? invalidation)
               (eq? (%invalidation-schedule invalidation) scheduled))
    (error "invalidation belongs to another schedule")))
(def (schedule-invalidate! (scheduled : %schedule) invalidation roots)
  (require-schedule-invalidation! scheduled invalidation)
  (unless (and (list? roots) (andmap symbol? roots))
    (error "invalid schedule invalidation roots"))
  (using (invalidation :- %invalidation)
    (with-lock invalidation.lock (lambda ()
      (def state invalidation.work)
      (def reached (affected-work-marked state))
      (def supplied invalidation.roots)
      (advance-affected-work! state
        (filter (lambda (root)
                  (hash-put! supplied root #t)
                  (not (hash-key? reached root))) roots))
      ;; Copy the reached set only. A subsequent restage can extend its work
      ;; without racing with or changing the current candidate's lookup.
      (let (captured (hash-copy reached)) (cut hash-key? captured <>))))))

;; A restage is a complete replacement proposal, not necessarily a root union.
;; Continue only when all previous roots remain present. Dropped roots restart
;; on the SAME old inverse; previously returned membership snapshots stay fixed.
(def (revision-invalidated-owners (scheduled :- %schedule) invalidation (roots :- :list))
  (require-schedule-invalidation! scheduled invalidation)
  (using (invalidation :- %invalidation)
    (with-lock invalidation.lock (lambda ()
      (def supplied invalidation.roots)
      (def next (make-hash-table-symbolic))
      (def retained 0)
      (for (root roots)
        (unless (hash-key? next root)
          (hash-put! next root #t)
          (when (hash-key? supplied root) (set! retained (1+ retained)))))
      (let* ((previous invalidation.work)
             (receipt (or (affected-work-receipt previous) (vector 0 0)))
             (buckets (vector-ref receipt 0))
             (edges (vector-ref receipt 1))
             (state
              (if (= retained (hash-length supplied)) previous
                (let (readers scheduled.reverse)
                  (start-affected-work
                    (if (%index-changes readers) readers (%index-base readers)) receipt))))
             (reached (affected-work-marked state)))
        (affected-work-receipt-set! state receipt)
        (set! invalidation.work state)
        (set! invalidation.roots next)
        (advance-affected-work! state (filter (lambda (root) (not (hash-key? reached root))) roots))
        (values (hash-copy reached)
          (vector (- (vector-ref receipt 0) buckets) (- (vector-ref receipt 1) edges))))))))

;; A complete replacement's predicate must not contain roots of a revoked
;; proposal. Keep the cumulative public extension operation separate.
(def (%schedule-replacement-invalidate! (scheduled : %schedule) invalidation roots)
  (unless (and (list? roots) (andmap symbol? roots))
    (error "invalid schedule invalidation roots"))
  (defvalues (reached _) (revision-invalidated-owners scheduled invalidation roots))
  (cut hash-key? reached <>))
