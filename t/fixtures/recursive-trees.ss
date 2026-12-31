;;; Automatic mutually recursive descriptors, shared children and checked FUN use.
(import :std/test :std/error :std/iter
        (prefix-in :clan/poo/testing/property/generator core.)
        (prefix-in :clan/poo/testing/property/replay corpus.)
        (prefix-in (only-in ../../support/testing require-property-passed) standard.)
        ../../object
        ../../mop
        ../../type
        ../../number
        ../../testing/type
        (runtime: :clan/poo/recursive/evaluation)
        (prefix-in (only-in ../../recursive/evaluation Generator. bind map-interaction request
                   solve value value-result value?) recursive.))

(export carrier-tree-test observer-tree-tests opaque-tree-tests edge-tree-tests Tree Message Batch tree-tests tree-total source-tree-tests preparation-tree-tests JournalCommand JournalObservation journal-observation tagged-journal-tests)

;; Integer leaves and recursive lists admit a base even at shallow depth. The
;; compiler discovers this knot by descriptor identity instead of unfolding it.
(def Tree (.o self: tree inherit: [Union.]
  (types (list Integer (List tree))) sexp: 'Tree))
;; Messages and batches are mutually recursive; the shared Integer descriptor is
;; discovered once and contributes to both source invalidation and cost rows.
(def Message (.o inherit: [Union.]
  (types (list (Enum idle) (Tuple (Enum send) Integer (List Batch)))) sexp: 'Message))
;; Nullable feedback and tuple/pair carriers exercise guarded recursion together.
(def Batch (.o inherit: [Union.]
  (types (list Bool (Pair Integer (Maybe Message)))) sexp: 'Batch))

;; Evaluation of generated trees also uses the existing explicit request protocol;
;; changing-argument child requests never rely on an unsafe host recursive knot.
(def total-program (.cc recursive.Generator. input: Any output: Integer
  generate: (lambda (tree)
    (if (exact-integer? tree) (recursive.value tree)
      (foldl (lambda (child accumulated)
        (recursive.bind accumulated (lambda (sum)
          (recursive.map-interaction (lambda (value) (+ sum value)) (recursive.request child)))))
        (recursive.value 0) tree)))))
;; The caller supplies an independent source observation depth. Pending does not
;; become zero, a property failure, or a divergence claim.
(def (tree-total tree depth)
  (def result (recursive.solve total-program depth tree))
  (unless (recursive.value? result) (error "tree total did not close"))
  (recursive.value-result result))
;; One existing Reader/FUN action generates, checks and shrinks a deliberately
;; bounded service claim before passing the complete report to its IO consumer.
(def (tree-tests consume)
  (property-action Tree (lambda (tree) (< (abs (tree-total tree 64)) 4)) consume))

;; A shared Record leaf exercises typed carrier derivation and nested Function
;; wrapping through the ordinary FUN action. trigger owns declared revisions;
;; the intentionally false service claim supplies a shrinkable replay witness.
(def (source-tree-tests owner trigger consume)
  (def schema (Record key: [UInt] handler: [(Function [Integer] [Integer])]))
  (def Leaf (.cc schema
    .element?: (lambda (value) (trigger 'admit) (element? schema value))
    .generator: (lambda ()
      (make-generator Leaf
        (lambda (_random size) (trigger 'draw) (make-instance schema key: size handler: abs))
        (lambda (value) (trigger 'shrink)
          (if (zero? (.get value key)) [] (list (.cc value key: 0))))
        (lambda (value) (trigger 'weight) (.get value key)) dependencies: (list owner)))))
  (def descriptor (Tuple (List Leaf) (Pair Leaf (Maybe Leaf))))
  (property-action descriptor (lambda (value)
    (trigger 'property)
    (= ((.@ (car (vector-ref value 1)) handler) -1) 0)) consume
    sampler: (generator descriptor 8 node-budget: 128 search-budget: 20000)))


;; Automatic preparation is part of the property action, so a mixed declaration
;; snapshot is a non-replayable stale report. Shared Record leaves reuse the same
;; factory, Function contracts and dependency ledger across all carrier edges.
(def (preparation-tree-tests owner trigger consume)
  (def schema (Record key: [UInt] handler: [(Function [Integer] [Integer])]))
  (def Left (.cc schema .element?: (cut element? schema <>)
    .generator: (lambda ()
      (trigger 'left Right)
      (make-generator Left (lambda (_random _size) (make-instance schema key: 2 handler: abs))
        (lambda (value) (if (zero? (.get value key)) [] (list (.cc value key: 0))))
        (cut .get <> key) dependencies: (list owner)))))
  (def Right (.cc schema epoch: 0 .element?: (cut element? schema <>)
    .generator: (lambda ()
      (trigger 'right owner)
      (make-generator Right (lambda (_random _size) (make-instance schema key: 2 handler: abs))
        (lambda (value) (if (zero? (.get value key)) [] (list (.cc value key: 0))))
        (cut .get <> key) dependencies: (list owner)))))
  (def Tail (.cc UInt .generator: (lambda ()
    (trigger 'tail owner)
    (make-generator Tail (lambda (_random _size) 2) (lambda (value) (if (zero? value) [] [0])) identity))))
  (property-action (Tuple Left Right (Pair Left Tail))
    (lambda (value) (trigger 'property owner) (= ((.@ (vector-ref value 1) handler) -1) 0)) consume))

;; Repeated UInt payload Types deliberately share one graph node. Labels still
;; distinguish credit from debit; clear carries false rather than absence.
(def JournalCommand (Sum credit: UInt debit: UInt clear: (Exactly #f)))
;; The service boundary retains ordinary Record validation, independent of PBT.
(define-type JournalObservation (Record expected: [Integer] actual: [Integer]))
;; Fold one admitted journal in order. The injected implementation fault ignores
;; debit while the model subtracts it; clear resets both states together.
(def (journal-observation commands faulty?)
  (def result (foldl (lambda (command states)
    (def amount (.get command value))
    (case (.get command tag)
      ((credit) (cons (+ (car states) amount) (+ (cdr states) amount)))
      ((debit) (cons (- (car states) amount) (if faulty? (cdr states) (- (cdr states) amount))))
      ((clear) (cons 0 0)))) (cons 0 0) commands))
  (make-instance JournalObservation expected: (car result) actual: (cdr result)))
;; Compare the same finite model/service observation through the existing Reader
;; property action. The caller owns IO delivery and the standard configuration.
(def (tagged-journal-tests consume faulty?: (faulty? #t))
  (property-action (List JournalCommand) (lambda (commands)
    (def observation (journal-observation commands faulty?))
    (= (.get observation expected) (.get observation actual))) consume))

;; A delayed Pair edge shares a Record leaf through Tuple/List/Maybe carriers.
;; Trigger receives that first-observed Type before any leaf factory is entered;
;; each FUN invocation prepares anew while old reports retain their own epochs.
(def (edge-tree-tests owner trigger consume)
  (def schema (Record key: [UInt] handler: [(Function [Integer] [Integer])]))
  (def Leaf (.cc schema epoch: 0 .element?: (cut element? schema <>)
    .generator: (lambda ()
      (trigger 'factory Leaf)
      (make-generator Leaf (lambda (_random _size) (make-instance schema key: 2 handler: abs))
        (lambda (value) (if (zero? (.get value key)) [] (list (.cc value key: 0))))
        (cut .get <> key) dependencies: (list owner)))))
  (def edge (.o bind-these: #f inherit: [Pair.] sexp: 'ServiceEdge left: Leaf
    right: (begin (trigger 'edge Leaf) (Maybe Leaf))))
  (property-action (Tuple (List edge) edge) (lambda (value)
    (trigger 'property Leaf)
    (= ((.@ (car (vector-ref value 1)) handler) -1) 0)) consume))

;; An opaque Record sampler shares one declared owner across the recursive graph.
;; Optional availability is read after constructor binding and source admission;
;; each new FUN invocation can retry, while prior reports keep their old epochs.
(def (opaque-tree-tests owner trigger consume faulty?: (faulty? #t))
  (def schema (Record key: [UInt] handler: [(Function [Integer] [Integer])]))
  (def Leaf (.cc schema .element?: (cut element? schema <>)
    .generator: (lambda ()
      (trigger 'factory owner)
      (def base (make-generator Leaf (lambda (_random _size) (make-instance schema key: 2 handler: abs))
        (lambda (value) (if (zero? (.get value key)) [] (list (.cc value key: 0))))
        (cut .get <> key) dependencies: (list owner)))
      (.o bind-these: #f inherit: [base]
        .inhabited?: (begin (trigger 'metadata owner) #t)))))
  (def Tail (.cc UInt .generator: (lambda ()
    (trigger 'tail owner)
    (make-generator Tail (lambda (_random _size) 2) (lambda (value) (if (zero? value) [] [0])) identity))))
  (property-action (Tuple Leaf (List Leaf) (Pair Tail Leaf)) (lambda (value)
    (trigger 'property owner)
    (= ((.@ (vector-ref value 0) handler) -1) (if faulty? 0 1))) consume))

;; A shared Record leaf exposes a pure application observer through the ordinary
;; sampler protocol. Malformed replies refuse before later factories or the
;; property; each FUN invocation may prepare explicitly after external correction.
(def (observer-tree-tests owner observe trigger consume faulty?: (faulty? #t))
  (def schema (Record key: [UInt] handler: [(Function [Integer] [Integer])]))
  (def Leaf (.cc schema .element?: (cut element? schema <>)
    .generator: (lambda ()
      (trigger 'factory)
      (.cc (make-generator Leaf (lambda (_random _size) (make-instance schema key: 2 handler: abs))
        (lambda (value) (if (zero? (.get value key)) [] (list (.cc value key: 0))))
        (cut .get <> key) dependencies: [owner]) .current?: observe))))
  (def Tail (.cc UInt .generator: (lambda ()
    (trigger 'tail)
    (make-generator Tail (lambda (_random _size) 2) (lambda (value) (if (zero? value) [] [0])) identity))))
  (property-action (Tuple Leaf (List Leaf) (Pair Tail Leaf)) (lambda (value)
    (trigger 'property)
    (= ((.@ (vector-ref value 0) handler) -1) (if faulty? 0 1))) consume))

;; Shared Record/Function leaves cross Tuple, Pair, Union and List directories.
;; The fault is injected at an inherited checked edge, never by a second runner.
(def carrier-tree-test
  (test-suite "known recursive carrier declarations through FUN"
    (test-case "paused mapped filtered service dependency resumes under caller quota and freshly retries"
      (def owner (.o epoch: 0)) (def forces 0)
      (def schema (Record count: [UInt] handler: [(Function [Integer] [Integer])]))
      ;; Each draw owns a fresh cursor; the preview does not leak into seed replay.
      ;; Pull the preview before asserting so the action owns coroutine failures.
      ;; Resume in the requested caller scope, then use ordinary typed FUN actions.
      (def (prepare depth)
        (from-generator schema
          (core.make-tree-generator (lambda (random size)
            (def source (core.generator-delay (lambda ()
              (core.generator-bind
                (core.make-generator (lambda (_r _s) 3)
                  (lambda (value) (if (= value 3) '(2 1) [])))
                (lambda (value) (if (= value 1)
                  (core.generator-delay (lambda () (set! forces (1+ forces))
                    (core.generator-unit 0)) depth: 1)
                  (core.generator-unit value))))) depth: 4))
            (def root (core.generate (core.generator-map
              (core.generator-filter source (lambda (value) (>= value 0)))
              (lambda (value) (make-instance schema count: value handler: abs))) random size))
            (using (cursor (iter ((core.sample-children root))) :- Iterator)
              (def first (cursor.next!))
              (check-equal? (.get (core.sample-value first) count) 2)
              (core.sample-value (core.generate
                (core.generator-delay (lambda () (core.generator-unit (cursor.next!))) depth: depth)
                random size)))))
          (cut .get <> count) dependencies: [owner]))
      (def configuration (make-instance PropertyConfiguration seed: 23 cases: 1 size: 4 shrink-budget: 8))
      (def refused ((property-action schema (lambda (_) #f) identity sampler: (prepare 1)) configuration))
      (check-eq? (.get refused status) 'exhausted)
      (check-equal? forces 0)
      (check-exception (replay-counterexample refused) Error?)
      (def sampler (prepare 2))
      (def action (property-action schema (lambda (value) (= ((.@ value handler) -1) 0))
        identity sampler: sampler))
      (def report (action configuration))
      (def codec (corpus.make-codec '(paused-service 1) (cut .get <> count)
        (lambda (value) (make-instance schema count: value handler: abs))))
      (check-eq? (.get report status) 'failed)
      (check-equal? (.get (.get report counterexample) count) 0)
      (check-exception ((.@ (.get report counterexample) handler) 'bad) TypeError?)
      (check-eq? (.get (replay-property report) status) 'failed)
      (check (replay-counterexample report) => #f)
      (let (output (open-output-string))
        (write-counterexample report codec output)
        (check (read-counterexample sampler codec (open-input-string (get-output-string output))
          (lambda (_) #f)) => #f))
      (.set! owner epoch 1)
      (check-exception (replay-counterexample report) Error?)
      (standard.require-property-passed ((property-action schema
        (lambda (value) (= ((.@ value handler) -1) 1)) identity sampler: (prepare 2)) configuration)))
    (test-case "delayed dependent service construction retains depth through FUN shrinking and replay"
      (def owner (.o epoch: 0)) (def forces 0)
      (def schema (Record count: [UInt] handler: [(Function [Integer] [Integer])]))
      ;; One prepared sampler owns its finite constructor context and source row;
      ;; a retry prepares another sampler rather than enlarging an old tree.
      (def (prepare depth)
        (from-generator schema
          (core.generator-map
            (core.generator-delay (lambda ()
              (core.generator-bind
                (core.make-generator (lambda (_r _s) 1) core.integer-shrinks)
                (lambda (value) (if (positive? value) (core.generator-unit value)
                  (core.generator-delay (lambda () (set! forces (1+ forces))
                    (core.generator-unit value)) depth: 1))))) depth: depth)
            (lambda (value) (make-instance schema count: value handler: abs)))
          (cut .get <> count) dependencies: [owner]))
      (def configuration (make-instance PropertyConfiguration seed: 17 cases: 1 size: 4 shrink-budget: 8))
      (let* ((sampler (prepare 1))
             (limited ((property-action schema (lambda (_) #f) identity sampler: sampler) configuration)))
        (check-eq? (.get limited status) 'exhausted)
        (check-equal? (list (.get (.get limited counterexample) count) (.get limited attempts) forces) '(1 0 0))
        (check-exception (replay-counterexample limited) Error?))
      (let* ((sampler (prepare 2))
             (action (property-action schema (lambda (value) (= ((.@ value handler) -1) 0)) identity sampler: sampler))
             (report (action configuration))
             (codec (corpus.make-codec '(delayed-service 1) (cut .get <> count)
               (lambda (value) (make-instance schema count: value handler: abs)))))
        (check-eq? (.get report status) 'failed)
        (check-equal? (.get (.get report counterexample) count) 0)
        (check-exception ((.@ (.get report counterexample) handler) 'bad) TypeError?)
        (check-equal? (.get (.get (replay-property report) counterexample) count) 0)
        (check (replay-counterexample report) => #f)
        (let (output (open-output-string))
          (write-counterexample report codec output)
          (check (read-counterexample sampler codec (open-input-string (get-output-string output))
            (lambda (_) #f)) => #f))
        (.set! owner epoch 1)
        (check-exception (replay-property report) Error?)
        (check-exception (replay-counterexample report) Error?)
        (standard.require-property-passed ((property-action schema
          (lambda (value) (= ((.@ value handler) -1) 1)) identity sampler: (prepare 2)) configuration))))
    (test-case "explicit service source refuses returning revision before draw then freshly replays"
      (def owner (.o epoch: 0)) (def armed #f) (def changed #f) (def draws 0) (def faulty? #t)
      (def schema (Record key: [UInt] handler: [(Function [Integer] [Integer])]))
      (def sampler (make-generator schema (lambda (_r _s)
        (set! draws (1+ draws)) (make-instance schema key: 2 handler: abs))
        (lambda (value) (if (zero? (.get value key)) [] [(.cc value key: 0)]))
        (cut .get <> key)))
      (.putslot! sampler 'sources ($self-slot-spec (lambda (_) (set! armed #t) (list owner owner))))
      (def action (property-action schema (lambda (value)
        (= ((.@ value handler) -1) (if faulty? 0 1))) identity sampler: sampler))
      (def configuration (make-instance PropertyConfiguration seed: 37 cases: 1 size: 3 shrink-budget: 60))
      (def refused (core.with-generation-check (lambda ()
        (when (and armed (not changed)) (set! changed #t) (.set! owner epoch 1)))
        (action configuration)))
      (check changed => #t) (check-eq? (.get refused status) 'stale)
      (check-equal? (list draws (.get refused attempts)) '(0 0))
      ;; Publish an explicit fresh dependency declaration; repeated identities
      ;; share one epoch while the ordinary Record keeps Function contracts.
      (.putslot! sampler 'sources ($constant-slot-spec (list owner owner)))
      (def fresh (action configuration))
      (check-eq? (.get fresh status) 'failed) (check (> (.get fresh steps) 0) => #t)
      (check-equal? (.get (.get fresh counterexample) key) 0)
      (check-exception ((.@ (.get fresh counterexample) handler) 'invalid) TypeError?)
      (check (replay-counterexample fresh) => #f)
      (check-eq? (.get (replay-property fresh) status) 'failed)
      (check-exception (replay-property refused) Error?)
      (.set! owner epoch 2) (set! faulty? #f)
      (check-exception (replay-counterexample fresh) Error?)
      (check-eq? (.get (action configuration) status) 'passed))
    (test-case "tagged shared service rejects metadata revision then shrinks replays and retries"
      (def owner (.o epoch: 0)) (def armed #f) (def changed #f) (def factories 0) (def faulty? #t)
      (def schema (Record key: [UInt] handler: [(Function [Integer] [Integer])]))
      (def Leaf (.cc schema .element?: (cut element? schema <>) .generator: (lambda ()
        (set! factories (1+ factories))
        (make-generator Leaf (lambda (_r _s) (make-instance schema key: 2 handler: abs))
          (lambda (value) (if (zero? (.get value key)) [] [(.cc value key: 0)]))
          (cut .get <> key) dependencies: [owner]))))
      (def descriptor (Sum primary: Leaf backup: Leaf))
      (def directory (.get descriptor variants))
      (.putslot! descriptor 'variants ($self-slot-spec (lambda (_) (set! armed #t) directory)))
      (def action (property-action descriptor (lambda (value)
        (= ((.@ (.get value value) handler) -1) (if faulty? 0 1))) identity))
      (def configuration (make-instance PropertyConfiguration seed: 37 cases: 1 size: 3 shrink-budget: 60))
      (def refused (core.with-generation-check (lambda ()
        (when (and armed (not changed))
          (set! changed #t) (.putslot! directory 'primary ($constant-slot-spec Leaf))))
        (action configuration)))
      (check-eq? (.get refused status) 'stale)
      (check-eq? (.get refused replayable?) #f) (check-equal? factories 0)
      ;; Explicit fresh publication owns the revised directory; reports never
      ;; renew themselves merely because the application's declaration is repaired.
      (.putslot! descriptor 'variants ($constant-slot-spec directory))
      (def fresh (action configuration))
      (check-eq? (.get fresh status) 'failed) (check-equal? factories 1)
      (check (element? descriptor (.get fresh counterexample)) => #t)
      (check (> (.get fresh steps) 0) => #t)
      (def payload (.get (.get fresh counterexample) value))
      (check-equal? (.get payload key) 0)
      (check-exception ((.@ payload handler) 'invalid) TypeError?)
      (check (replay-counterexample fresh) => #f)
      (check-eq? (.get (replay-property fresh) status) 'failed)
      (check-exception (replay-property refused) Error?)
      (.set! owner epoch 1) (set! faulty? #f)
      (check-exception (replay-counterexample fresh) Error?)
      (check-eq? (.get (action configuration) status) 'passed))
    (test-case "carrier capture rejects sibling revision then shrinks replays and freshly retries"
      (for (fault '(directory revision))
        (def owner (.o epoch: 0)) (def armed #f) (def changed #f) (def factories 0) (def faulty? #t)
        (def schema (Record key: [UInt] handler: [(Function [Integer] [Integer])]))
        (def Leaf (.cc schema epoch: 0 .element?: (cut element? schema <>) .generator: (lambda ()
          (set! factories (1+ factories))
          (make-generator Leaf (lambda (_r _s) (make-instance schema key: 2 handler: abs))
            (lambda (value) (if (zero? (.get value key)) [] [(.cc value key: 0)]))
            (cut .get <> key) dependencies: (list owner)))))
        (def PairType (Pair Leaf UInt))
        (def Choice (Union Leaf (List Leaf)))
        (def descriptor (Tuple Leaf PairType Choice))
        (def declared (list Leaf PairType Choice))
        (.putslot! descriptor 'type-list ($self-slot-spec (lambda (_) (set! armed #t) declared)))
        (def action (property-action descriptor (lambda (value)
          (= ((.@ (vector-ref value 0) handler) -1) (if faulty? 0 1))) identity))
        (def configuration (make-instance PropertyConfiguration seed: 37 cases: 1 size: 3 shrink-budget: 60))
        (def first (core.with-generation-check (lambda ()
          (when (and armed (not changed))
            (set! changed #t)
            (case fault ((directory) (set-car! (cdr declared) UInt)) ((revision) (.set! Leaf epoch 1)))))
          (action configuration)))
        (check changed => #t)
        (if (eq? fault 'revision)
          (begin (check-eq? (.get first status) 'stale)
            (check-eq? (.get first replayable?) #f) (check-equal? factories 0))
          (begin (check-eq? (.get first status) 'failed) (check-equal? factories 1)
            (check (element? descriptor (.get first counterexample)) => #t)
            (check (pair? (vector-ref (.get first counterexample) 1)) => #t)
            (check (replay-counterexample first) => #f)))
        ;; Publish a fresh declaration epoch explicitly; the private captured
        ;; directory cannot renew an old report when the source is corrected.
        (.putslot! descriptor 'type-list ($constant-slot-spec (list Leaf PairType Choice)))
        (def fresh (action configuration))
        (check-eq? (.get fresh status) 'failed)
        (check (element? descriptor (.get fresh counterexample)) => #t)
        (check (> (.get fresh steps) 0) => #t)
        (check-equal? (.get (vector-ref (.get fresh counterexample) 0) key) 0)
        (check-exception ((.@ (vector-ref (.get fresh counterexample) 0) handler) 'bad) TypeError?)
        (check (replay-counterexample fresh) => #f)
        (check-eq? (.get (replay-property fresh) status) 'failed)
        (check-exception (replay-property first) Error?)
        (.set! owner epoch 1) (set! faulty? #f)
        (check-exception (replay-counterexample fresh) Error?)
        (check-eq? (.get (action configuration) status) 'passed)))))
