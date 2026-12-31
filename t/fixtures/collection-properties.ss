;;; Runnable model-driven collection properties; use the ordinary std/test runner.
(import :std/test
        :std/error
        :std/iter
        (only-in :std/list/list take delete-duplicates/hash)
        (only-in ./property-products make-prepared-children)
        (prefix-in (only-in ../../fun Observation.) fun.)
        (prefix-in :clan/poo/testing/property/generator core.)
        (prefix-in :clan/poo/testing/property property.)
        (prefix-in :clan/poo/testing/property/replay replay.)
        ../../object
        ../../mop
        ../../type
        ../../number
        ../../testing/type
        ../../support/option
        (only-in ../../testing/generation-graph generation-refusal?)
        ./collection-testing)

(export collection-request-action service-factory-action service-value-generator service-batch-action map-service-action map-service-tests handoff rolling-upgrade optimistic-aba collection-properties-test)

;; Each example declares its domain prefix and the fault it must discover.
;; The same trace protocol supplies random tails, dependency repair and replay.
(define-type Scenario
  (Record name: [String] commands: [(List Command)]
          fault: [(Enum atomic stale)] phase: [(Enum state result)]))
;; Two staged owners cannot swap independently through a unique index. Removal,
;; re-staging and inverse refusal preserve the complete primary/index correlation.
(def handoff (make-instance Scenario name: "unique-owner handoff"
  fault: 'atomic phase: 'state commands:
  (list #(put 1 10 installed) #(put 2 20 installed)
    #(stage 0 1 20) #(stage 1 2 10)
    #(install 0 index-conflict) #(install 1 index-conflict)
    #(remove 2) #(install 0 installed) #(install 1 conflict)
    #(stage 2 2 10) #(install 2 installed) #(undo 0 index-conflict)
    #(remove 2) #(undo 0 restored) #(undo 2 conflict)
    #(install 2 index-conflict) #(remove 1) #(install 2 installed) #(undo 2 restored))))
;; Receipts survive as logical data across two source revisions, but may be used
;; only under their captured epoch. New receipts recover while old ones refuse.
(def rolling-upgrade (make-instance Scenario name: "rolling service revisions"
  fault: 'stale phase: 'result commands:
  (list #(put 1 10 installed) #(stage 0 1 11) #(stage 1 2 20)
    #(expire) #(read-old) #(refresh) #(install 0 stale-delta) #(install 1 stale-delta)
    #(stage 2 1 11) #(stage 3 2 20) #(install 2 installed)
    #(expire) #(read-old) #(refresh) #(undo 2 stale-delta) #(install 3 stale-delta)
    #(stage 4 1 12) #(stage 5 2 20) #(install 4 installed) #(install 5 installed)
    #(stage 6 3 20) #(install 6 index-conflict) #(remove 2)
    #(install 6 installed) #(undo 6 restored) #(undo 4 restored))))
;; Delta admission compares old values within an epoch: A/B/A permits retry.
;; An unchanged value after source revision still cannot authorize an old receipt.
;; This distinguishes the actual contract from a stronger history/serializability claim.
(def optimistic-aba (make-instance Scenario name: "value ABA versus source epochs"
  fault: 'stale phase: 'result commands:
  (list #(put 1 11 installed) #(stage 0 1 22) #(put 1 33 installed)
    #(install 0 conflict) #(put 1 11 installed) #(install 0 installed) #(undo 0 restored)
    #(stage 1 1 22) #(expire) #(read-old) #(refresh)
    #(install 1 stale-delta) #(undo 0 stale-delta)
    #(stage 2 1 22) #(install 2 installed) #(undo 2 restored))))

;; A fresh real backend belongs to every trial, shrink probe and replay invocation.
;; This ordinary partial application composes with the existing trace/FUN boundary.
(def (property-for selected backend (fault 'none))
  (trace-property selected (cut with-collection-system <> backend: backend fault: fault)))
;; One reusable sampler tests both backends and several independent seeded runs.
;; Every run includes the domain prefix and then explores a state-dependent suffix.
(def (check-scenario scenario)
  (def commands (.get scenario commands))
  (def selected (collection-model commands))
  (def sampler (trace-generator Command selected steps: 64 dependencies: (list scenario)))
  ;; The generator's admitted prefix becomes an explicit per-run coverage contract.
  (def required (map (lambda (tag) (cons tag 4))
    (delete-duplicates/hash (map (cut vector-ref <> 0) commands))))
  (def policy (property.make-policy name: (.get scenario name)
    labels: (lambda (trace) (map (cut vector-ref <> 0) trace)) required: required))
  (for* ((backend '(rationaldict trie)) (seed '(7 41 83)))
    (def action (property-action (.get sampler descriptor) (property-for selected backend)
      identity sampler: sampler))
    (def report (action (.o bind-these: #f seed: seed cases: 4 size: 48 shrink-budget: 96 policy: policy)))
    (check-equal? (list (.get scenario name) backend seed (.get report status) (.get report cause))
      (list (.get scenario name) backend seed 'passed #f))
    (check-equal? (.get report accepted) 4)
    (for (entry required) (check (cdr (assq (car entry) (.get report labels))) => 4))
    (check-equal? (take (.get report original) (length commands)) commands))
  ;; A faulty implementation must yield a smaller VALID false witness. Error or
  ;; stale reports are never accepted as evidence that the fault was discovered.
  (for (backend '(rationaldict trie))
    (def property (property-for selected backend (.get scenario fault)))
    (def report (check-property (.get sampler descriptor) property sampler: sampler
      seed: 41 cases: 1 size: (length commands) shrink-budget: 96))
    (check-equal? (list (.get report status) (.get report cause)) '(failed #f))
    (check (.call sampler .accept? (.get report counterexample)) => #t)
    (check (< (length (.get report counterexample)) (length (.get report original))) => #t)
    (check (replay-counterexample report) => #f)
    ;; The codec stores only command data/logical IDs; fresh fixtures stay scoped.
    (def codec (replay.make-codec (list 'collection 1 (.get scenario name) backend (.get scenario fault)) values values))
    (def port (open-output-string))
    (replay.write-counterexample (.get report execution) codec port)
    (check (replay.read-counterexample codec (open-input-string (get-output-string port))
      (property.make-specification (cut .call sampler .accept? <>) length) property) => #f)
    (check-equal? (.get (replay-property report) counterexample) (.get report counterexample))
    (def diagnostic (check-trace selected (.get report counterexample)
      (cut with-collection-system <> backend: backend fault: (.get scenario fault))))
    (check-equal? (.get diagnostic phase) (.get scenario phase))))

;; Export a regular *-test suite so downstream projects can run this example
;; through gerbil test after the standard qualification build, without a new runner.
(def collection-properties-test
  (test-suite "complex model-driven collection properties"
    (test-case "inherited report owners survive collection repair three replays and fresh FUN retry"
      (def owner (make-instance (Record epoch: [UInt]) epoch: 0))
      (def commands (.get handoff commands)) (def selected (collection-model commands))
      (def sampler (trace-generator Command selected steps: (length commands)))
      (def configuration (make-instance PropertyConfiguration seed: 41 cases: 1
        size: (length commands) shrink-budget: 96))
      (def calls 0) (def encoded 0) (def delivered 0)
      (def property (property-for selected 'rationaldict 'atomic))
      ;; This is the real indexed fixture/oracle, not a replacement false result.
      (def (observe trace) (set! calls (1+ calls)) (property trace))
      ;; FUN delivery remains once per explicit action, never an effect of replay.
      (def (deliver report) (set! delivered (1+ delivered)) report)
      (def failed ((property-action (.get sampler descriptor) observe deliver sampler: sampler) configuration))
      (check-eq? (.get failed status) 'failed)
      (check (< (length (.get failed counterexample)) (length (.get failed original))) => #t)
      (def execution (.get failed execution))
      ;; A derived report can declare an additional service owner. Capture its
      ;; epoch now; reading execution is allowed to retire it but not use it later.
      (def (view retire?)
        (def sources (append (snapshot #f (list owner)) (.get failed sources)))
        (.o bind-these: #f inherit: [failed] sources: sources
          execution: (begin
            (when retire? (.set! owner epoch (1+ (.get owner epoch)))) execution)))
      (for (operation '(seed concrete export))
        (def report (view #t)) (def output (open-output-string))
        (def codec (replay.make-codec 'collection-report
          (lambda (value) (set! encoded (1+ encoded)) value) values))
        (set! calls 0) (set! encoded 0)
        (check-exception (case operation
          ((seed) (replay-property report)) ((concrete) (replay-counterexample report))
          ((export) (write-counterexample report codec output))) Error?)
        (check-equal? (list calls encoded (string-length (get-output-string output))) '(0 0 0)))
      (def current-view (view #f)) (def again (replay-property current-view))
      (check-eq? (.get again status) 'failed)
      (check-equal? (length (.get again sources)) (length (.get current-view sources)))
      (check (.call sampler .accept? (.get again counterexample)) => #t)
      ;; Editing the caller's old source pair cannot renew or corrupt the newly
      ;; published report. Its source count remains fixed through repeated replay.
      (set-cdr! (car (.get current-view sources)) (1+ (.get owner epoch)))
      (check (replay-counterexample again) => #f)
      (set! again (replay-property again))
      (check-eq? (.get again status) 'failed)
      (check-equal? (length (.get again sources)) (length (.get current-view sources)))
      (def epoch (.get owner epoch))
      (def codec (replay.make-codec (list 'collection-report 1 epoch) values values
        current?: (lambda () (= epoch (.get owner epoch)))))
      (def output (open-output-string)) (write-counterexample again codec output)
      (check (read-counterexample sampler codec (open-input-string (get-output-string output)) observe) => #f)
      (.set! owner epoch (1+ epoch))
      (set! calls 0)
      (check-exception (replay-property again) Error?)
      (check-exception (replay-counterexample again) Error?)
      (def input (open-input-string (get-output-string output)))
      (check-exception (read-counterexample sampler codec input observe) Error?)
      (check-equal? (list calls (input-port-char-position input)) '(0 0))
      (def fresh (trace-generator Command selected steps: (length commands) dependencies: (list owner)))
      (def corrected ((property-action (.get fresh descriptor) (property-for selected 'rationaldict 'none)
        deliver sampler: fresh) configuration))
      (check-eq? (.get corrected status) 'passed)
      (check-equal? delivered 2))
    (test-case "scoped Iterable preparation retains dependency repair FUN replay and fresh retry"
      (def owner (make-instance (Record epoch: [UInt]) epoch: 0))
      (def commands (.get handoff commands))
      (def selected (collection-model commands))
      (def configuration (make-instance PropertyConfiguration seed: 41 cases: 1
        size: (length commands) shrink-budget: 96))
      (def forbidden 0) (def delivered 0) (def preparations 0)
      (def nested (core.make-generator (lambda (_r _s) (set! forbidden (1+ forbidden)) 0) (lambda (_) [])))
      ;; Keep the real model's retained trace tree. Only standard Iterable setup
      ;; is supplied by this downstream service; repair, deltas and replay stay shared.
      (def (prepare-action retire? fault)
        (def base (trace-generator Command selected steps: (length commands) dependencies: (list owner)))
        (def generation (generator-core base))
        (def wrapped (core.make-tree-generator (lambda (random size)
          (def tree (core.generate generation random size))
          (core.make-sample (core.sample-value tree) (lambda ()
            (make-prepared-children (lambda ()
              (set! preparations (1+ preparations))
              (when retire?
                (.set! owner epoch (1+ (.get owner epoch)))
                (core.generate nested (core.random-at 7) 0))
              (iter ((core.sample-children tree)))))) sources: (core.sample-sources tree)))))
        (property-action (.get base descriptor) (property-for selected 'rationaldict fault)
          (lambda (report) (set! delivered (1+ delivered)) report)
          sampler: (.cc base generation: (lambda (_) wrapped))))
      (def obsolete ((prepare-action #t 'atomic) configuration))
      (check-eq? (.get obsolete status) 'stale)
      (check-equal? (list forbidden delivered preparations (.get obsolete attempts) (.get obsolete steps))
        '(0 1 1 0 0))
      (check-exception (replay-counterexample obsolete) Error?)
      (check-exception (replay-property obsolete) Error?)
      ;; Fresh preparation finds the actual unique-index atomicity fault, with
      ;; state-dependent repair retaining producers needed by surviving consumers.
      (def failed ((prepare-action #f 'atomic) configuration))
      (check-eq? (.get failed status) 'failed)
      (check (< (length (.get failed counterexample)) (length (.get failed original))) => #t)
      (check (.call (trace-generator Command selected) .accept? (.get failed counterexample)) => #t)
      (check (replay-counterexample failed) => #f)
      (check-eq? (.get (replay-property failed) status) 'failed)
      (def epoch (.get owner epoch))
      (def codec (replay.make-codec (list 'indexed-iterator 1 epoch) values values
        current?: (lambda () (= (.get owner epoch) epoch))))
      (def output (open-output-string))
      (replay.write-counterexample (.get failed execution) codec output)
      (check (replay.read-counterexample codec (open-input-string (get-output-string output))
        (property.make-specification (lambda (trace) (.call (trace-generator Command selected) .accept? trace)) length)
        (property-for selected 'rationaldict 'atomic)) => #f)
      (.set! owner epoch (1+ (.get owner epoch)))
      (check-exception (replay-property failed) Error?)
      (check-exception (replay.read-counterexample codec (open-input-string (get-output-string output))
        (property.make-specification list? length) (lambda (_) (error "must not replay retired owner"))) Error?)
      (def corrected ((prepare-action #f 'none) configuration))
      (check-eq? (.get corrected status) 'passed)
      (check-equal? (list forbidden delivered) '(0 3)))
    (test-case "finite service functions reject first bad tuples then shrink replay and freshly retry"
      (def owner (make-instance (Record epoch: [UInt]) epoch: 0))
      (def cell (Record amount: [UInt] first: [UInt] second: [UInt]
        handler: [(Function [UInt] [Integer])]))
      (def wire (Tuple UInt UInt)) (def broken? #t) (def draws 0)
      ;; The normal Record constructor alone wraps the finite procedure. Store
      ;; scalar wire fields rather than serializing an opaque callback closure.
      (def (service function)
        (def first (car (core.function-apply function '(-1))))
        (def second (car (core.function-apply function '(1))))
        (make-instance cell amount: first first: first second: second
          handler: (core.function-procedure function)))
      ;; Every fresh action owns its result producer and the original owner epoch.
      ;; An invalid first tuple must not execute the next row's false exception.
      (def (fresh)
        (service-factory-action cell owner (lambda (_field)
          (def row 0)
          (def result (core.make-generator (lambda (_r _s)
            (set! draws (1+ draws)) (set! row (1+ row))
            (if broken? (if (= row 1) 7 (raise #f)) '(3)))
            (lambda (tuple) (map list (core.integer-shrinks (car tuple))))))
          (core.generator-map (core.generator-function '((-1) (1)) result) service)) identity))
      ;; A finite Tuple restores the same two input rows under explicit source
      ;; authority; standard Function wrapping and multiple-value delivery remain.
      (def (codec)
        (def guard (source-guard (snapshot #f (list owner cell wire))))
        (replay.make-codec '(finite-service 1)
          (lambda (record) (validate wire (vector (.get record first) (.get record second))))
          (lambda (datum)
            (def row (validate wire datum))
            ;; The retained first call must survive an observer rewriting its
            ;; caller-owned row. The ordinary procedure still owns fresh rest rows.
            (def request (list -1))
            (def function (core.function-from-table
              (map cons '((-1) (1)) (map list (vector->list row)))
              current?: (lambda () (set-car! request 1) (guard))))
            (check-equal? (core.function-apply function request) (list (vector-ref row 0)))
            (check (not (= (vector-ref row 0) (vector-ref row 1))) => #t)
            (service function)) current?: guard))
      (def configuration (make-instance PropertyConfiguration seed: 17 cases: 1 shrink-budget: 40))
      (def refused ((fresh) configuration))
      (check-eq? (.get refused status) 'error)
      (check-equal? (Error-message (.get refused cause)) "finite function results must be value tuples")
      (check-equal? draws 1)
      (set! broken? #f) (.set! owner epoch 1)
      (let* ((report ((fresh) configuration)) (ready (codec)) (output (open-output-string)))
        (check-eq? (.get report status) 'failed)
        (check (> (.get report steps) 0) => #t)
        (check-exception ((.@ (.get report counterexample) handler) 'bad) TypeError?)
        (check (replay-counterexample report) => #f)
        (check-eq? (.get (replay-property report) status) 'failed)
        (write-counterexample report ready output)
        (check (read-counterexample (.get report sampler) ready
          (open-input-string (get-output-string output)) (.get report property)) => #f)
        (.set! owner epoch 2)
        (check-exception (replay-property report) Error?)
        (check-exception (read-counterexample (.get report sampler) ready
          (open-input-string (get-output-string output)) (.get report property)) Error?))
      (check-eq? (.get ((fresh) configuration) status) 'failed))
    (test-case "service handles require logical portable IDs through FUN shrink replay and fresh retry"
      (def owner (make-instance (Record epoch: [UInt]) epoch: 0))
      (def cell (Record token: [Symbol] amount: [UInt] handler: [(Function [Integer] [Integer])]))
      (def wire (Tuple UInt (Enum service)))
      (def token (gensym 'service)) (def decoded #f)
      ;; Each factory captures its handle once. Record installs the Function
      ;; contract and the existing service action owns FUN, shrinking and sources.
      (def (fresh)
        (let (captured token)
          (service-factory-action cell owner (lambda (_field)
            (core.generator-map (core.make-generator (lambda (_r _s) 3) core.integer-shrinks)
              (lambda (amount) (make-instance cell token: captured amount: amount handler: abs)))) identity)))
      ;; An explicit finite logical ID reconstructs a handle under this codec's
      ;; captured owner epoch. No pointer is serialized or silently interned.
      (def (codec)
        (let (captured token)
          (replay.make-codec '(service-handles 1)
            (lambda (record) (validate wire (vector (.get record amount) 'service)))
            (lambda (datum)
              (def row (validate wire datum))
              (set! decoded (make-instance cell token: captured amount: (vector-ref row 0) handler: abs)) decoded)
            current?: (source-guard (snapshot #f (list owner cell wire))))))
      (def configuration (make-instance PropertyConfiguration seed: 42 cases: 1 shrink-budget: 40))
      (def report ((fresh) configuration))
      (check-eq? (.get report status) 'failed)
      (check (> (.get report steps) 0) => #t)
      (check-eq? (.get (.get report counterexample) token) token)
      (def output (open-output-string))
      (check-exception (write-counterexample report
        (replay.make-codec '(service-handles 1)
          (lambda (record) (vector (.get record amount) (.get record token))) values) output) Error?)
      (check-equal? (get-output-string output) "")
      (def ready (codec))
      (write-counterexample report ready output)
      (check (read-counterexample (.get report sampler) ready
        (open-input-string (get-output-string output)) (.get report property)) => #f)
      (check-eq? (.get decoded token) token)
      (check-exception ((.@ decoded handler) 'bad) TypeError?)
      (check (replay-counterexample report) => #f)
      (set! token (gensym 'replacement)) (.set! owner epoch 1)
      (check-exception (replay-property report) Error?)
      (check-exception (read-counterexample (.get report sampler) ready
        (open-input-string (get-output-string output)) (.get report property)) Error?)
      (let* ((retry ((fresh) configuration)) (retry-codec (codec)) (retry-output (open-output-string)))
        (write-counterexample retry retry-codec retry-output)
        (check (read-counterexample (.get retry sampler) retry-codec
          (open-input-string (get-output-string retry-output)) (.get retry property)) => #f)
        (check-eq? (.get decoded token) token)))
    (test-case "finite service directory admission precedes FUN binding and fresh retry"
      (def owner (make-instance (Record epoch: [UInt]) epoch: 0))
      (def cell (Record amount: [UInt] handler: [(Function [Integer] [Integer])]))
      (def descriptor (Map Symbol -> cell))
      (def reads 0) (def factories 0) (def delivered 0)
      (.putslot! descriptor 'Key ($self-slot-spec (lambda (_self) (set! reads (1+ reads)) Symbol)))
      (def field (service-value-generator cell owner void))
      (.putslot! field 'generation ($self-slot-spec (lambda (_self)
        (set! factories (1+ factories)) #f)))
      (check-exception (map-generator descriptor '(left right) field domain-limit: 1) Error?)
      (check-equal? (list reads factories delivered) '(0 0 0))
      (def configuration (make-instance PropertyConfiguration seed: 42 cases: 1 size: 3 shrink-budget: 40))
      ;; Repair is an explicit fresh preparation. The normal Record boundary
      ;; alone wraps Functions; FUN owns delivery and the retained tree shrinks.
      (def (fresh)
        (map-service-action descriptor cell owner void
          (lambda (report) (set! delivered (1+ delivered)) report) sampler: field))
      (def action (fresh))
      (def report (action configuration))
      (check-eq? (.get report status) 'failed)
      (check (> (.get report steps) 0) => #t)
      (check-exception ((.@ (hash-ref (.get report counterexample) 'left) handler) 'bad) TypeError?)
      (check (replay-counterexample report) => #f)
      (check-eq? (.get (replay-property report) status) 'failed)
      (.set! owner epoch 1)
      (check-exception (replay-counterexample report) Error?)
      (check-eq? (.get ((fresh) configuration) status) 'failed)
      (check-equal? delivered 2))
    (test-case "malformed deferred services refuse then freshly retry shrink and replay"
      (def owner (make-instance (Record epoch: [UInt]) epoch: 0))
      (def cell (Record amount: [UInt] handler: [(Function [Integer] [Integer])]))
      (def ready? #f) (def handler abs) (def factories 0) (def produced 0)
      ;; Each fresh recipe captures the current handler. Record alone installs
      ;; its Function contract; the retained integer tree owns real shrinking.
      (def (generation callback)
        (core.generator-map (core.make-generator (lambda (_r _s) 3) core.integer-shrinks)
          (lambda (amount) (set! produced (1+ produced))
            (make-instance cell amount: amount handler: callback))))
      ;; Only #f means fallback. A malformed present result cannot start a run.
      (def (factory _field)
        (set! factories (1+ factories)) (if ready? (generation handler) #t))
      (def action (service-factory-action cell owner factory identity))
      (def configuration (make-instance PropertyConfiguration seed: 42 cases: 1 shrink-budget: 40))
      (def refused (action configuration))
      (check-eq? (.get refused status) 'error)
      (check-equal? (Error-message (.get refused cause)) "generic generator required")
      (check-eq? (.get refused replayable?) #f)
      (check-equal? (list factories produced) '(1 0))
      (check-exception (replay-counterexample refused) Error?)
      (set! ready? #t) (.set! owner epoch 1)
      (def failed (action configuration))
      (check-eq? (.get failed status) 'failed)
      (check-equal? (.get (.get failed counterexample) amount) 0)
      (check (> (.get failed steps) 0) => #t)
      (check-exception ((.@ (.get failed counterexample) handler) 'invalid) TypeError?)
      (check (replay-counterexample failed) => #f)
      (check-eq? (.get (replay-property failed) status) 'failed)
      (def codec (replay.make-codec '(owned-service 1)
        (lambda (value) (.get value amount))
        (lambda (amount) (make-instance cell amount: amount handler: abs))))
      (def output (open-output-string))
      (write-counterexample failed codec output)
      (check (read-counterexample (.get failed sampler) codec
        (open-input-string (get-output-string output)) (.get failed property)) => #f)
      (set! handler (lambda (_) 0)) (.set! owner epoch 2)
      (check-exception (replay-property failed) Error?)
      (check-eq? (.get (action configuration) status) 'passed))
    (test-case "owned prefixes and state-derived producer identities"
      (def command (vector 'stage 2 1 10))
      (def selected (collection-model (list command)))
      (vector-set! command 1 99)
      (def initial (.call selected initial))
      (def first (some-value (.call selected draw initial (lambda (_) 0) 8)))
      (check-equal? first #(stage 2 1 10))
      (defvalues (next _reply) (.call selected advance initial first))
      ;; Choose the new-stage alternative repeatedly. Tick-derived IDs would
      ;; collide with retained receipt 2 on the second draw of this short prefix.
      (for/fold (state next) (_ (in-range 3))
        (let (command (some-value (.call selected draw state
                       (lambda (bound) (if (= bound 2) 1 0)) 8)))
          (check-equal? (vector-ref command 0) 'stage)
          (check (.call selected enabled? state command) => #t)
          (let-values (((updated _reply) (.call selected advance state command))) updated)))
      (check-exception (collection-model '(#(install 9 installed)))
        (lambda (cause) (and (Error? cause) (equal? (Error-message cause) "invalid collection prefix"))))
      (check-exception (collection-model '(#(stage 0 1 "bad value"))) TypeError?))
    (test-case "Reader service revisions reject preparation then retry with wrapped witnesses"
      (let* ((owner (make-instance (Record epoch: [UInt]) epoch: 0))
             (cell (Record amount: [UInt] handler: [(Function [Integer] [Integer])]))
             (config (make-instance PropertyConfiguration seed: 42 cases: 1 size: 3 shrink-budget: 40))
             (produced 0) (delivered 0))
        ;; The same Record producer and generic shrink tree serve both recipes.
        (def (recipe handler)
          (lambda (_field)
            (core.generator-map (core.generator-integer 0 3)
              (lambda (amount) (set! produced (1+ produced))
                (make-instance cell amount: amount handler: handler)))))
        ;; This consumer is application IO, outside preparation's transient scope.
        (def (deliver report) (set! delivered (1+ delivered)) report)
        (let (action (service-factory-action cell owner (recipe abs) deliver))
          (.putslot! config 'policy ($self-slot-spec (lambda (_self)
            (.set! owner epoch (1+ (.get owner epoch))) (property.make-policy))))
          (check-exception (action config) generation-refusal?)
          (check-equal? (list produced delivered) '(0 0))
          (.putslot! config 'policy ($constant-slot-spec (property.make-policy)))
          (let (report (action config))
            (check-eq? (.get report status) 'failed)
            (check-equal? delivered 1)
            (check-equal? (.get (.get report counterexample) amount) 0)
            (check-exception ((.@ (.get report counterexample) handler) 'bad) TypeError?)
            (check (replay-counterexample report) => #f)
            (check-eq? (.get (replay-property report) status) 'failed)
            (.set! config seed 17)
            (let (before produced)
              (check-exception (replay-property report) Error?)
              (check-equal? produced before))))
        (let (report ((service-factory-action cell owner (recipe (lambda (_) 0)) deliver) config))
          (check-eq? (.get report status) 'passed)
          (check-equal? delivered 2))))
    (test-case "Map service observer admission closes before FUN generation shrinking replay and repair"
      (def owner (make-instance (Record epoch: [UInt]) epoch: 0))
      (def cell (Record amount: [UInt] handler: [(Function [Integer] [Integer])]))
      (def descriptor (Map Symbol -> cell))
      (def inherited (service-value-generator cell owner void))
      (def configuration (make-instance PropertyConfiguration seed: 42 cases: 1 size: 3 shrink-budget: 40))
      (def keys 0) (def delivered 0)
      (.putslot! descriptor 'Key ($self-slot-spec (lambda (_) (set! keys (1+ keys)) Symbol)))
      (.putslot! inherited '.current? ($constant-slot-spec #f))
      ;; Use prototype inheritance; the retry explicitly overrides its hook.
      (def field (.mix inherited))
      ;; Consumer IO has no opportunity to run after declaration refusal.
      (def (deliver report) (set! delivered (1+ delivered)) report)
      (check-exception (map-service-action descriptor cell owner void deliver sampler: field) Error?)
      (check-equal? (list keys delivered) '(0 0))
      (.putslot! field '.current? ($constant-slot-spec (lambda () #t)))
      (def action (map-service-action descriptor cell owner void deliver sampler: field))
      (def report (action configuration))
      (check-eq? (.get report status) 'failed)
      (check-equal? (hash-length (.get report counterexample)) 2)
      (for (key '(left right))
        (def value (hash-ref (.get report counterexample) key))
        (check-equal? (.get value amount) 0)
        (check-exception ((.@ value handler) 'invalid) TypeError?))
      (check (replay-counterexample report) => #f)
      (check-eq? (.get (replay-property report) status) 'failed)
      (.set! owner epoch 1)
      (check-exception (replay-property report) Error?)
      (check-eq? (.get (action configuration) status) 'stale)
      (def fresh ((map-service-action descriptor cell owner void deliver sampler: field) configuration))
      (check-eq? (.get fresh status) 'failed)
      (check (replay-counterexample fresh) => #f)
      (check-equal? delivered 3))
    (test-case "dependent Record services retain owned epochs through FUN shrink replay and retry"
      (def owner (make-instance (Record epoch: [UInt]) epoch: 0))
      (def cell (Record amount: [UInt] handler: [(Function [Integer] [Integer])]))
      (def stamps (snapshot #f (list owner)))
      (def captured (source-guard stamps))
      (def number-domain (property.make-specification exact-integer? abs))
      (def cell-domain (property.make-specification (cut element? cell <>) (lambda (_) 0)))
      ;; One declaration composes the count and its wrapped service. There is no
      ;; second shrink loop or replay recipe in the application.
      (property.define-property service-request
        ((amount (core.make-generator (lambda (_r _s) 4) core.integer-shrinks current?: captured) number-domain)
         (service (core.generator-unit (validate cell (make-instance cell amount: amount handler: abs))) cell-domain))
        (and (= amount (.get service amount)) (= ((.@ service handler) -1) 0)))
      (def (run seed) (service-request seed: seed cases: 1 size: 4 shrink-budget: 40))
      (def action (.call fun.Observation. .map identity run))
      (def report (action 42))
      (check-eq? (property.report-status report) 'failed)
      (check-equal? (car (property.report-counterexample report)) 0)
      (check-exception ((.@ (cadr (property.report-counterexample report)) handler) 'bad) TypeError?)
      (check (property.replay-counterexample report) => #f)
      (check-eq? (property.report-status (property.replay-property report)) 'failed)
      (.set! owner epoch 1)
      ;; Editing the caller's old snapshot cannot renew the bound observer.
      (set-cdr! (car stamps) (object-revision owner))
      (check-exception (property.replay-property report) Error?)
      (check-eq? (property.report-status (action 42)) 'stale)
      (set! captured (source-guard (snapshot #f (list owner))))
      (def retry (action 42))
      (check-eq? (property.report-status retry) 'failed)
      (check (property.replay-counterexample retry) => #f))
    (test-case "named service declarations compose Record Function FUN shrinking and fresh repair"
      (let* ((owner (make-instance (Record epoch: [UInt]) epoch: 0))
             (cell (Record amount: [UInt] handler: [(Function [Integer] [Integer])]))
             (field (service-value-generator cell owner void))
             (configuration (make-instance PropertyConfiguration seed: 42 cases: 1 size: 3 shrink-budget: 40))
             (generation #f) (retire? #t) (factories 0) (produced 0) (delivered 0))
        ;; This application factory may probe, but cannot pull after retiring a
        ;; specification already admitted by the named declaration.
        (def (make-production owned)
          (set! factories (1+ factories))
          (when retire? (.set! owner epoch (1+ (.get owner epoch))))
          (let (production (core.generator-map owned (lambda (value)
                            (set! produced (1+ produced)) value)))
            (core.generate production (core.random-at 17) 3) production))
        ;; Each invocation binds fresh typed provenance. The specification's
        ;; observer closes over owned, never the application's mutable variable.
        (property.define-property (service value)
          (make-production generation)
          (let (owned (generator-core field))
            (set! generation owned)
            (property.make-specification (cut element? cell <>) (cut .get <> amount)
              current?: (lambda () (core.generator-current? owned))))
          (= ((.@ value handler) -1) 0))
        ;; Reader mapping uses the existing FUN abstraction; application-owned
        ;; configuration reads precede the named declaration's preparation scope.
        (def (run config)
          (service seed: (.get config seed) cases: (.get config cases)
            size: (.get config size) shrink-budget: (.get config shrink-budget)))
        ;; Consumer IO runs once per returned report and never after failed preparation.
        (def (deliver report) (set! delivered (1+ delivered)) report)
        (let (action (.call fun.Observation. .map deliver run))
          (check-exception (action configuration) Error?)
          (check-equal? (list factories produced delivered) '(1 0 0))
          (set! retire? #f)
          (let (report (action configuration))
            (check-eq? (property.report-status report) 'failed)
            (check-eq? (property.report-name report) 'service)
            (check-equal? (.get (property.report-counterexample report) amount) 0)
            (check-exception ((.@ (property.report-counterexample report) handler) 'bad) TypeError?)
            (let (before factories)
              (check (property.replay-counterexample report) => #f)
              (check-eq? (property.report-status (property.replay-property report)) 'failed)
              (check-equal? factories before))
            (let ((codec (replay.make-codec '(named-service 1)
                     (lambda (value) (.get value amount))
                     (lambda (amount) (make-instance cell amount: amount handler: abs))))
                  (output (open-output-string)))
              (replay.write-counterexample report codec output)
              (check (replay.read-counterexample codec (open-input-string (get-output-string output))
                (property.report-specification report) (property.report-property report)) => #f))
            (.set! owner epoch (1+ (.get owner epoch)))
            (check-exception (property.replay-property report) Error?)
            (.putslot! field 'draw ($constant-slot-spec
              (lambda (_random _size) (make-instance cell amount: 2 handler: (lambda (_) 0)))))
            (check-eq? (property.report-status (action configuration)) 'passed)
            (check-exception (property.replay-property report) Error?))
          (check-equal? delivered 2))))
    (test-case "lazy indexed requests retain dependencies Function wrapping replay and fresh FUN repair"
      (let* ((reference (collection-model lifecycle)) (delivered 0)
             (configuration (make-instance PropertyConfiguration seed: 42 cases: 1
               size: (length lifecycle) shrink-budget: 160)))
        ;; Every returned report uses the existing Reader consumer exactly once.
        (def (deliver report) (set! delivered (1+ delivered)) report)
        (let* ((action (collection-request-action reference 'trie 'inverse deliver))
               (report (action configuration)) (request (.get report counterexample))
               (commands (.get request commands)))
          (check-eq? (.get report status) 'failed)
          (check (valid-trace? reference commands) => #t)
          (check (< (length commands) (length lifecycle)) => #t)
          (check (any (lambda (command) (eq? (vector-ref command 0) 'undo)) commands) => #t)
          (check-exception ((.@ request dispatch) '(bad-command)) TypeError?)
          (check (replay-counterexample report) => #f)
          (check-equal? (.get (.get (replay-property report) counterexample) commands) commands)
          (let* ((Request (.get report descriptor)) (dispatch (.get request dispatch))
                 (codec (replay.make-codec '(indexed-request 1)
                   (lambda (value) (.get value commands))
                   (lambda (saved) (make-instance Request commands: saved dispatch: dispatch))))
                 (output (open-output-string)))
            (write-counterexample report codec output)
            (check (read-counterexample (.get report sampler) codec
              (open-input-string (get-output-string output)) (.get report property)) => #f))
          (.set! reference epoch 1)
          (check-exception (replay-property report) Error?)
          (check-eq? (.get (action configuration) status) 'stale)
          (check-eq? (.get ((collection-request-action reference 'trie 'none deliver) configuration) status) 'passed)
          (check-exception (replay-property report) Error?)
          (check-equal? delivered 3))))
    (test-case "interleaved ownership transfer and inverse index conflicts" (check-scenario handoff))
    (test-case "multi-round upgrades with retained stale receipts" (check-scenario rolling-upgrade))
    (test-case "ABA retry differs from cross-epoch receipt reuse" (check-scenario optimistic-aba))))

;; A fixed two-service batch retains both keys and nested Function wrappers. Its
;; value trees use the shared product algebra; Map owns only the declared measure.
;; weigh observes caller-owned revisions, and FUN delivers the complete report.
(def (map-service-tests owner weigh consume)
  (def cell (Record amount: [UInt] handler: [(Function [Integer] [Integer])]))
  (map-service-action (Map (Enum left right) -> cell) cell owner weigh consume))

;; Accept an already declared service directory, so metadata preparation and
;; publication share the same request authority. The Map factory alone owns key
;; admission; its original guard travels with this deterministic two-entry tree.
;; An explicit value sampler uses the same factory and declaration admission.
(def (map-service-action descriptor cell owner weigh consume sampler: (supplied #f))
  (def values (or supplied (service-value-generator cell owner weigh)))
  (def maps (map-generator descriptor '(left right) values dependencies: (list owner)))
  (def guard (.@ maps .current?))
  (def generation (core.generator-map
    (core.generator-sequence (list (generator-core values) (generator-core values)))
    (lambda (row) (list->hash-table (map cons '(left right) row) seed: 0))
    current?: guard))
  (def sampler (.cc (from-generator descriptor generation (cut .call maps measure <>)
    dependencies: (list owner maps)) .current?: guard))
  (property-action descriptor (lambda (table) (= ((.@ (hash-ref table 'left) handler) -1) 0))
    consume sampler: sampler))

;; One standard Record producer serves both service collection workflows. It
;; constructs Function wrappers at the existing field boundary exactly once.
(def (service-value-generator cell owner weigh)
  (make-generator cell
    (lambda (_random _size) (make-instance cell amount: 2 handler: abs))
    (lambda (value) (if (zero? (.get value amount)) [] (list (.cc value amount: 0))))
    (lambda (value) (weigh value) (.get value amount)) dependencies: (list owner)))

;; Shared field samplers compose as an ordinary product, so source declaration
;; preparation precedes every draw/pack and the same guard owns FUN and replay.
(def (service-batch-action cell field consume)
  (def descriptor (Tuple cell cell))
  (def sampler (product-generator descriptor (list field field) vector->list list->vector))
  (property-action descriptor (lambda (batch)
    (= ((.@ (vector-ref batch 0) handler) -1) 0)) consume sampler: sampler))

;; A downstream recipe may supply an owned generic tree or decline with #f.
;; The standard typed action owns binding, probing, reports and explicit retries;
;; the recipe must use the core protocol for guarded nested producer pulls.
(def (service-factory-action cell owner factory consume)
  (def field (service-value-generator cell owner void))
  (.putslot! field 'generation ($constant-slot-spec factory))
  (property-action cell (lambda (value) (= ((.@ value handler) -1) 0)) consume sampler: field))

;; Compose one owned trace tree with a constant checked dispatcher. The existing
;; product retains the dispatcher node as command neighborhoods shrink; Record
;; alone owns Function wrapping and FUN owns report delivery.
(def (collection-request-action reference backend fault consume)
  (def traces (trace-generator Command reference))
  (def Commands (.get traces descriptor))
  ;; Function follows the project convention: outputs precede inputs.
  (def Dispatch (Function (list Bool) (list Commands)))
  (def dispatch (trace-property reference
    (lambda (use) (with-collection-system use backend: backend fault: fault))))
  (def handler (from-generator Dispatch (core.generator-unit dispatch) (lambda (_) 0)
    dependencies: (list reference)))
  (def Request (Record commands: [Commands] dispatch: [Dispatch]))
  (def sampler (product-generator Request (list traces handler)
    (lambda (request) (list (.get request commands) (.get request dispatch)))
    (lambda (values) (make-instance Request commands: (car values) dispatch: (cadr values)))))
  (property-action Request (lambda (request) ((.@ request dispatch) (.get request commands)))
    consume sampler: sampler))
