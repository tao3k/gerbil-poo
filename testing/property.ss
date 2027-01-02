;;; Independent property execution and replay; only generic generators and stdlib.
(import :std/error :std/iter (only-in :std/list/list delete-duplicates/hash map-in-order length=n?)
        (only-in ./property/generator generator? generate generator-current? sample? sample-value
          sample-children sample-current bind-generators rejected? proposal-sources generation-exhausted?
          stale-generation? boolean-result live? random-at call-with-random-checkpoints random-checkpoint-snapshot
          with-generation-check with-sources))

(export prepare-property-check check-inspection-request failure-status make-specification specification? check-property replay-property replay-counterexample check-counterexample define-property
        call-with-specifications report? report-status report-generator report-property report-specification
        report-seed report-cases report-size report-shrink-budget report-trial report-original
        report-counterexample report-attempts report-steps report-minimal? report-cause report-trial-size report-size-limit report-name report-accepted report-discarded report-labels
        make-policy policy? make-product-specification specification-current? specification-weight report-current? prepare-report-diagnostics report-diagnostics
        inspect-generator inspection? inspection-status inspection-seed inspection-size inspection-count inspection-depth inspection-budget
        inspection-draws inspection-attempts inspection-events inspection-counts
        inspection-truncated? inspection-cause inspection-current?)
;; Domain admission, measure and revision ownership remain explicit callbacks.
(defstruct domain (accept measure (current :- :procedure)) final: #t)
;; Trial policy is independent of descriptors; coverage uses minimum effective counts.
(defstruct trial-policy
  (name (precondition :- :procedure) (labels :- :procedure)
   (required :- :list) (discard-budget :- :integer))
  final: #t constructor: :init!)
;; Copy requirements at construction so callers cannot mutate an admitted policy.
(defmethod {:init! trial-policy}
  (lambda (self name precondition labels required discard-budget)
    (unless (and (or (not name) (symbol? name) (string? name))
      (procedure? precondition) (procedure? labels) (list? required)
      (every (lambda (entry) (and (pair? entry) (symbol? (car entry))
        (exact-integer? (cdr entry)) (>= (cdr entry) 0))) required)
      (exact-integer? discard-budget) (>= discard-budget 0)) (error "invalid trial policy"))
    (set! (trial-policy-name self) name)
    (set! (trial-policy-precondition self) precondition)
    (set! (trial-policy-labels self) labels)
    (set! (trial-policy-required self) (map (lambda (entry) (cons (car entry) (cdr entry))) required))
    (set! (trial-policy-discard-budget self) discard-budget)))
(seal-class! trial-policy::t)
;; Reports retain exact execution configuration and observed source provenance.
(defstruct report
  ((status :- :symbol) generator (property :- :procedure) (specification :- domain)
   (seed :- :integer) (cases :- :integer) size (trial-size :- (Maybe :integer))
   (size-limit :- :integer) (size-current :- :procedure) (shrink-budget :- :integer)
   (trial :- :integer) original counterexample (attempts :- :integer) (steps :- :integer)
   (minimal? :- :boolean) cause witness (sources :- :list) (classify :- :procedure)
   (policy :- trial-policy) (accepted :- :integer) (discarded :- :integer)
   (labels :- :list) checkpoints)
  final: #t)
;; The public constructor names policy dimensions rather than positional callbacks.
(def (make-policy name: (name #f) precondition: (precondition (lambda (_) #t))
                  labels: (labels (lambda (_) [])) required: (required []) discard-budget: (budget 0)) => trial-policy
  (make-trial-policy name precondition labels required budget))
;; Identity recognition stays with the standard record implementation.
(defalias policy? trial-policy?)
;; Property names are diagnostic identity, never source-currentness authority.
(def (report-name (r : report)) (trial-policy-name r.policy))
;; A discarded trial is explicit, Boolean and separate from descriptor refusal.
(def (eligible? (policy :- trial-policy) value) => :boolean
  (boolean-result ((trial-policy-precondition policy) value) "precondition must return a boolean"))
;; Count one classification at most once per root; diagnostics and checks use
;; separate count tables, so an inspection can never satisfy property coverage.
(def (classify-labels! (classify :- :procedure) value (counts :- (Table :t :t)))
  (def labels (classify value))
  (unless (and (list? labels) (every symbol? labels)) (error "labels must be a list of symbols"))
  (for (label (delete-duplicates/hash labels))
    (hash-put! counts label (1+ (hash-ref counts label 0)))))
;; Shrink candidates never contribute effective-trial coverage.
(def (classify-trial! (policy :- trial-policy) value (counts :- (Table :t :t)))
  (classify-labels! policy.labels value counts))
;; Threshold failure is an inconclusive coverage report, never a false property.
(def (covered? (policy :- trial-policy) (counts :- (Table :t :t))) => :boolean
  (if (every (lambda (entry) (>= (hash-ref counts (car entry) 0) (cdr entry)))
        policy.required)
    #t #f))
;; Specifications have ordinary Gerbil record identity.
(defalias specification? domain?)
;; Identity marks the built-in observer, whose result needs no field callback.
(def (immutable-current) => :boolean #t)
;; Callback construction uses Gerbil's existing procedure contracts.
(def (make-specification (accept : :procedure) (measure : :procedure)
                        current?: (current immutable-current)) => domain
  (using (current : :procedure) (make-domain accept measure current)))
;; Validate measures independently of callback annotations or host numeric coercion.
(def (weight (specification :- domain) value)
  (def result ((domain-measure specification) value))
  (unless (and (exact-integer? result) (>= result 0)) (error "invalid shrink measure" result)) result)
;; Captured observers include every sampled root and every forced shrink branch,
;; including rejected proposals. Unvisited branches retain the selector's own
;; explicit source contract; the kernel cannot inspect arbitrary host closures.
(def (current? (specification :- domain) generator (sources :- :list)) => :boolean
  (if (and (live? specification.current) (generator-current? generator)
           (every live? sources))
    #t #f))
;; Domain rejection is separate from an exception and from a false property.
(def (accepts? (specification :- domain) value) => :boolean
  (boolean-result ((domain-accept specification) value) "domain predicate must return a boolean"))
;; Replay can preflight a domain before invoking an application decoder.
;; Boolean admission stays with the existing source observer protocol.
(def (specification-current? specification) => :boolean
  (unless (specification? specification) (error "property specification required"))
  (live? (domain-current specification)))
;; Every domain action has the same source boundary. The hygienic form keeps
;; callback evaluation once, checks EOF too, and leaves exceptions to the owner.
(def (call-with-current (current :- :procedure) (stop :- :procedure) (action :- :procedure))
  (with-sources []
    (unless (current) (stop 'stale #f))
    ;; Ancestors are checked outside this action's own checker. Nested actions
    ;; inherit it, but its refusal never recursively invokes the same checker.
    (with-generation-check (lambda () (unless (current) (stop 'stale #f)))
      (begin0 (action) (unless (current) (stop 'stale #f))))))
;; One lexical action is invoked exactly once; its exceptions and nonlocal exits
;; retain the existing dynamic unwinding, source checks and refusal continuation.
(defrule (with-current current stop body ...)
  (call-with-current current stop (lambda () body ...)))
;; Domain consumers reuse the same natural measure and source boundary. Do not
;; expose raw record fields or duplicate the product measure in typed adapters.
(def (specification-weight specification value)
  (def (current) (specification-current? specification))
  (def (stop _status _minimal?) (error "stale property specification"))
  (with-current current stop (weight specification value)))
;; Declare fixed domains in order before constructing a named property's generator.
;; The existing action scope protects all previously admitted domains, including
;; nested producer pulls. Only preparation is scoped; no checker enters a tree.
(def (call-with-specifications (builders : :list) (build : :procedure))
  (unless (every procedure? builders) (error "specification constructors required"))
  (def pending (list-copy builders))
  (def observed [])
  ;; Observers are pure; the growing list contains domains, never its own checker.
  (def (current) (every specification-current? observed))
  ;; Construction has not started a run and therefore cannot fabricate a report.
  (def (stop _status _minimal?) (error "stale property preparation"))
  (with-current current stop
    (let (domains (map-in-order (lambda (construct)
        (with-current current stop
          (def domain (construct))
          (unless (specification? domain) (error "property specification required"))
          (set! observed (cons domain observed)) domain)) pending))
      (build domains))))

;; Products share the existing domain/measure/currentness gates; domains are fixed
;; for one check while dependent generator branches retain their own provenance.
(def (make-product-specification specifications current?: (owner immutable-current)) => domain
  (unless (and (procedure? owner) (list? specifications) (every specification? specifications))
    (error "product specifications required"))
  (def domains (list-copy specifications))
  (def width (length domains))
  ;; Own each admitted value spine before any field callback. False denotes
  ;; malformed shape; an empty proper row remains present data for zero fields.
  (def (capture values)
    (and (list? values) (length=n? values width) (list-copy values)))
  ;; All captured domains participate in each stage, including a later field's
  ;; source invalidated by an earlier callback. Refusal skips the next callback.
  (def observers (filter (lambda (check) (not (eq? check immutable-current)))
    (map domain-current domains)))
  ;; Preserve explicit observers in order, including repeated identities.
  (def current
    (if (and (eq? owner immutable-current) (null? observers)) immutable-current
      (lambda () (and (live? owner) (every live? observers)))))
  (def (stop _status _minimal?) (error "stale product specification"))
  (make-specification
    (lambda (values)
      (def row (capture values))
      (and row (andmap (lambda (domain value)
        (with-current current stop (accepts? domain value))) domains row)))
    (lambda (values)
      (def row (capture values))
      (unless row (error "invalid product value row"))
      (apply + (map-in-order (lambda (domain value)
        (with-current current stop (weight domain value))) domains row)))
    current?: current))
;; Delayed assertions cannot reuse a formerly passing report after its sources change.
(def (report-current? r) => :boolean
  (unless (report? r) (error "property report required"))
  (using (r :- report)
    (if (and (live? r.size-current)
             (current? r.specification r.generator r.sources))
      #t #f)))
;; Labels belong to one generated row; preserve a malformed/absent row as data.
(def (argument-bindings (names :- :list) value)
  (def row (if (vector? value) (vector->list value) value))
  (if (and (pair? names) (list? row) (= (length names) (length row))) (map cons names row) value))
;; Capture finite unique symbolic bindings before report/source callbacks. The
;; prepared standard formatter can be reused by typed metadata and :std/test;
;; it owns names only, never report truth, generated payloads or source authority.
(def (prepare-report-diagnostics (names [])) => :procedure
  (unless (and (list? names) (every symbol? names)
    (= (length names) (length (delete-duplicates/hash names)))) (error "invalid property diagnostics"))
  (def owned (list-copy names))
  (lambda (report)
    (unless (report? report) (error "invalid property diagnostics"))
    (def status (report-status report))
    (when (and (eq? status 'passed) (not (report-current? report))) (set! status 'stale))
    (list (cons 'status status) (cons 'property (report-name report))
      (cons 'seed (report-seed report)) (cons 'trial (report-trial report))
      (cons 'trial-size (report-trial-size report)) (cons 'accepted (report-accepted report))
      (cons 'discarded (report-discarded report)) (cons 'labels (report-labels report))
      (cons 'original (argument-bindings owned (report-original report)))
      (cons 'counterexample (argument-bindings owned (report-counterexample report)))
      (cons 'attempts (report-attempts report)) (cons 'steps (report-steps report))
      (cons 'minimal? (report-minimal? report)) (cons 'cause (report-cause report)))))
;; Direct rendering uses the same prepared formatter and preserves the report's
;; original cause; only a passing report performs currentness observation.
;; The empty symbolic directory is immutable. Reuse its prepared formatter,
;; not reports or currentness: every rendering still reads the supplied report
;; and rechecks passing authority, returning fresh diagnostic field pairs.
(def empty-report-formatter (prepare-report-diagnostics))
(def (report-diagnostics report bindings: (names []))
  ((if (null? names) empty-report-formatter (prepare-report-diagnostics names)) report))
;; One invocation owns the latest confirmed witness and consumed proposals.
;; A callback error never installs its in-flight candidate as a false witness.
(defstruct progress (best (attempts :- :fixnum) (steps :- :fixnum)) final: #t)
;; Admission, descent and falsity are short-circuiting judgments. Each callback
;; runs inside the same revision boundary; a refused candidate is still charged.
(def (smaller-failure? (specification :- domain) (property :- :procedure) best value (current :- :procedure) (stop :- :procedure)) => :boolean
  (if (and (with-current current stop (accepts? specification value))
           (< (with-current current stop (weight specification value))
              (with-current current stop (weight specification (sample-value best))))
           (not (with-current current stop
             (boolean-result (property value) "property must return a boolean"))))
    #t #f))
;; Pulling owns proposal accounting: charge a returned value before the trailing
;; source check. EOF and an iterator exception have produced no proposal to charge.
(def (next-proposal children (state :- progress) (current :- :procedure) (stop :- :procedure))
  (using (children :- Iterator)
    (with-current current stop
      (let (child (children.next!))
        (unless (eq? child #!eof)
          (set! state.attempts (1+ state.attempts))) child))))
;; Search the current lazy neighborhood without forcing an unused tail. Confirm
;; only an admitted false candidate; the execution owner handles every exit.
(def (scan (specification :- domain) (property :- :procedure) (state :- progress) (fuel :- :integer)
           (finish :- :procedure) (current :- :procedure) (observe :- :procedure))
  (def best state.best)
  (let/cc smaller
    ;; Iterable.iter is a user callback too. Keep the factory return gate before
    ;; its separate checked conversion, so neither stage can enter stale effects.
    (def returned (with-current current finish ((sample-children best))))
    (using (children (with-current current finish (iter returned)) :- Iterator)
      (for (_ (in-range fuel))
        (def child (next-proposal children state current finish))
        (when (eq? child #!eof) (finish 'failed #t))
        ;; A returned tombstone also owns sources. Admit them before either
        ;; candidate classification or terminal-budget publication.
        (with-current current finish (observe child))
        (when (and (sample? child)
                   (smaller-failure? specification property best (sample-value child) current finish))
          (set! state.best child)
          (set! state.steps (1+ state.steps))
          (smaller #t))))
    (finish 'failed #f)))
;; Restart from a confirmed smaller false node; the same owned progress is visible
;; to exception reporting. Zero fuel invokes neither children nor their iterator.
(def (shrink-failure (specification :- domain) (property :- :procedure) (state :- progress) (budget :- :integer)
                     (finish :- :procedure) (current :- :procedure) (observe :- :procedure))
  (let loop ()
    (unless (current) (finish 'stale #f))
    (def fuel (- budget state.attempts))
    (when (zero? fuel) (finish 'failed #f))
    (scan specification property state fuel finish current observe)
    (loop)))
;; Source-observer failure during error classification must not replace the
;; original callback exception. Such a report is an error, never valid evidence.
;; Typed initialization reuses this same status decision while retaining its cause.
(def (failure-status cause (current : :procedure) (classify : :procedure))
  (if (stale-generation? cause) 'stale
    (with-catch (lambda (_) 'error)
      (lambda ()
        ;; Classification is an owned action too. Its local refusal returns stale
        ;; without replacing the original failure or leaking its checker into a
        ;; report. Nested generators must stop before running obsolete effects.
        (let/cc obsolete
          (def (stop _status _minimal?) (obsolete 'stale))
          (with-current current stop
            (if (generation-exhausted? cause) 'exhausted (classify cause))))))))
;; Both execution owners retain the precise visited leaves, including rejected
;; proposals. Identity deduplication preserves the existing source-check order.
(def (observe-sources tree (seen :- (Table :t :t)) (sources :- :list))
  (foldl (lambda (source sources)
    (if (hash-key? seen source) sources
      (begin (hash-put! seen source #t) (cons source sources)))) sources (proposal-sources tree)))

;; Inspections are diagnostic data, never property evidence or serialized trees.
;; No sample child factory is retained in their public event sequence.
(defstruct inspection
  (generator (specification :- domain) (seed :- :integer) (size :- :integer)
   (count :- :integer) (depth :- :integer) (budget :- :integer) (status :- :symbol)
   (draws :- :integer) (attempts :- :integer) (events :- :list) (counts :- :list)
   (truncated? :- :boolean) cause (sources :- :list))
  final: #t)
;; Delayed consumers can refuse diagnostics whose visited sources have changed.
(def (inspection-current? (insp : inspection)) => :boolean
  (current? insp.specification insp.generator insp.sources))
;; Static diagnostic admission is shared with typed preparation. It observes
;; no generator, descriptor or source, and preserves the existing request error.
(def (check-inspection-request seed count size depth budget labels classify)
  (unless (and (procedure? labels) (procedure? classify)
    (every (lambda (n) (and (exact-integer? n) (>= n 0))) (list seed count size depth budget)))
    (error "invalid generator inspection configuration")))
;; One finite observer handles sampling (depth/budget zero) and depth-first shrink
;; exploration. Paths are [draw-index child-index ...]; tombstones are charged.
;; Depth and exhausted fuel never force children merely to discover an EOF.
(def (inspect-generator generator specification seed: (seed 0) count: (count 10)
                       size: (size 20) depth: (depth 0) proposal-budget: (budget 0)
                       labels: (labels (lambda (_) [])) classify-error: (classify (lambda (_) 'error)))
  (unless (and (generator? generator) (specification? specification))
    (error "invalid generator inspection configuration"))
  (check-inspection-request seed count size depth budget labels classify)
  (def state (make-progress #f 0 0))
  (def sources []) (def seen (make-hash-table-eq))
  (def events []) (def counts (make-hash-table-eq))
  (def draws 0) (def truncated? #f)
  ;; Currentness includes every visited branch, even a refused or pruned child.
  (def (current) (current? specification generator sources))
  ;; Partial diagnostics retain charged work and the original callback exception.
  (def (result status (cause #f))
    (make-inspection generator specification seed size count depth budget status draws (progress-attempts state)
      (reverse events) (hash->list counts) truncated? cause sources))
  ;; Flat events preserve false values distinctly from pruned proposals.
  (def (record! path kind value)
    (set! events (cons (vector path kind value) events)))
  ;; Observation is shared with property execution, rather than a second registry.
  (def (observe tree) (set! sources (observe-sources tree seen sources)))
  ;; Admit terminal child reports only after local catch/finish scopes unwind.
  (with-sources []
    (with-catch (lambda (cause)
        (def status (failure-status cause current classify))
        (unless (memq status '(error exhausted unsupported stale)) (error "invalid error classification" status))
        (result status cause))
      (lambda ()
        (let/cc finish
          ;; The same source boundary also owns post-callback and EOF checks.
          (def (stop status _minimal?) (finish (result status)))
          ;; Admission is a finite classification, independent of traversal policy.
          ;; Refused nodes never invoke measures or descendant factories.
          (def (node-diagnosis tree root? parent-weight)
            (cond
              ((rejected? tree) (values 'pruned #f #f))
              (else
                (def value (sample-value tree))
                (if (not (with-current current stop (accepts? specification value)))
                  (values 'outside-domain value #f)
                  (let (cost (with-current current stop (weight specification value)))
                    (values (cond (root? 'root) ((< cost parent-weight) 'value) (else 'nondecreasing)) value cost))))))
          ;; Child pulls share next-proposal with the real shrinker: returned
          ;; tombstones count, EOF/throws do not, and unused tails remain untouched.
          (def (children! tree path remaining cost)
            ;; Share execution's two-stage ownership: a returned Iterable is not
            ;; yet an admitted Iterator, and conversion can invoke nested actions.
            (def returned (with-current current stop ((sample-children tree))))
            (using (children (with-current current stop (iter returned)) :- Iterator)
              (let next ((index 0))
                (if (= (progress-attempts state) budget) (set! truncated? #t)
                  (let (child (next-proposal children state current stop))
                    (unless (eq? child #!eof)
                      (visit child (append path (list index)) (1- remaining) cost #f)
                      (next (1+ index))))))))
          ;; Record the edge before exploring descendants; only decreasing admitted
          ;; values authorize expansion. No search hides behind a refused node.
          (def (visit tree path remaining parent-weight root?)
            (with-current current stop
              (observe tree)
              (unless (current) (stop 'stale #f))
              (let-values (((kind value cost) (node-diagnosis tree root? parent-weight)))
                (record! path kind value)
                (when (eq? kind 'root) (with-current current stop (classify-labels! labels value counts)))
                (when (memq kind '(root value))
                  (if (or (zero? remaining) (= (progress-attempts state) budget))
                    (set! truncated? #t)
                    (children! tree path remaining cost))))))
          (def random (random-at seed))
          (for (index (in-range count))
            (with-current current stop
              (set! draws (1+ draws))
              (def tree (generate generator random size))
              (observe tree)
              (visit tree (list index) depth #f #t)))
          (with-current current stop (result 'complete)))))))

;; One execution owns its observers. A replay guard is transient: old stamps
;; stay checked throughout rerun but are not accumulated into a closure chain.
(def (execute generator (property :- :procedure) (specification :- domain) (seed :- :integer) (cases :- :integer)
              size (size-limit :- :integer) (budget :- :integer) (classify :- :procedure) (guard :- :procedure)
              (size-current :- :procedure) (policy :- trial-policy))
  (def trial 0) (def original #f) (def state (make-progress #f 0 0)) (def sources [])
  (def trial-size #f)
  (def accepted 0) (def discarded 0) (def counts (make-hash-table-eq))
  (def seen (make-hash-table-eq))
  ;; Capture observer callbacks by identity in an invocation-local registry.
  (def (observe tree)
    (set! sources (observe-sources tree seen sources)))
  ;; One observation boundary protects all callbacks, trials and shrink proposals.
  (def (current) (and (guard) (live? size-current) (current? specification generator sources)))
  ;; Reports are ordinary records, independent of any descriptor/object namespace.
  (def (result status minimal? (cause #f))
    (def witness (progress-best state))
    (make-report status generator property specification seed cases size trial-size size-limit size-current budget trial original
      (and witness (sample-value witness)) (progress-attempts state) (progress-steps state)
      minimal? cause witness sources classify policy accepted discarded (hash->list counts)
      (and (eq? status 'failed) (random-checkpoint-snapshot))))
  ;; Admit terminal child reports only after local catch/finish scopes unwind.
  (with-sources []
    (with-catch
      (lambda (cause)
        (def status (failure-status cause current classify))
        (unless (memq status '(error exhausted unsupported stale)) (error "invalid error classification" status))
        (result status #f cause))
      (lambda ()
        (def random (random-at seed))
        (let/cc finish
          ;; The same checked action form serves trials and shrinking; only this
          ;; owner builds reports and classifies failures.
          (def (stop status minimal?) (finish (result status minimal?)))
          ;; Excluded candidates do not falsify; an invalidated policy stops before
          ;; the property. The outer candidate boundary still guards property return.
          (def (shrink-property value)
            (or (not (with-current current stop (eligible? policy value)))
              (boolean-result (property value) "property must return a boolean")))
          (let/cc complete
            (for (_ (in-range (+ cases (trial-policy-discard-budget policy))))
              (with-current current stop
                (set! trial (1+ trial)) (set! original #f) (progress-best-set! state #f)
                (set! trial-size #f)
                (set! trial-size (if (procedure? size) (size trial) size))
                (unless (and (exact-integer? trial-size) (>= trial-size 0))
                  (error "size policy must return a natural number" trial-size))
                (when (> trial-size size-limit) (error "size policy exceeded its declared limit" trial-size size-limit))
                (unless (current) (stop 'stale #f))
                (progress-best-set! state (generate generator random trial-size))
                (observe (progress-best state))
                (set! original (sample-value (progress-best state))))
              (unless (with-current current stop (accepts? specification original))
                (error "generator produced a value outside its descriptor" original))
              (cond
                ((not (with-current current stop (eligible? policy original)))
                 (set! discarded (1+ discarded))
                 (when (> discarded (trial-policy-discard-budget policy)) (stop 'exhausted #f)))
                (else
                 (set! accepted (1+ accepted))
                 (with-current current stop (classify-trial! policy original counts))
                 (unless (with-current current stop
                           (boolean-result (property original) "property must return a boolean"))
                   (shrink-failure specification shrink-property state budget stop current observe))))
              (progress-best-set! state #f)
              (when (= accepted cases) (complete #t))))
          (unless (= accepted cases) (stop 'exhausted #f))
          (unless (covered? policy counts) (stop 'coverage #f))
          (result 'passed #f))))))

;; Bind and admit static options with Gerbil's ordinary keyword/default rules.
;; Preparation invokes no declaration, source, size, policy or classifier callback.
;; The returned check owns configuration only; each call still starts a fresh run.
(def (prepare-property-check seed: (seed 0) cases: (cases 100) size: (size 20)
                     shrink-budget: (budget 100)
                     size-limit: (size-limit (and (not (procedure? size)) size))
                     size-current?: (size-current (lambda () #t))
                     classify-error: (classify (lambda (_) 'error))
                     policy: (policy (make-policy)) name: (name #f)) => :procedure
  (unless (and (policy? policy) (procedure? classify)
    (procedure? size-current) (or (procedure? size) (and (exact-integer? size) (>= size 0)))
    (every (lambda (n) (and (exact-integer? n) (>= n 0))) (list seed budget size-limit))
    ;; Constants are fully known here; schedules retain their per-trial check.
    ;; No declaration, observer or size callback may run for an impossible bound.
    (or (procedure? size) (<= size size-limit))
    (exact-integer? cases) (> cases 0)) (error "invalid property testing configuration"))
  (def named (if name (make-policy name: name
    precondition: (trial-policy-precondition policy) labels: (trial-policy-labels policy)
    required: (trial-policy-required policy) discard-budget: (trial-policy-discard-budget policy)) policy))
  (lambda (generator (property : :procedure) specification)
    (unless (and (generator? generator) (specification? specification))
      (error "invalid property testing configuration"))
    (call-with-random-checkpoints
      (cut execute generator property specification seed cases size size-limit budget classify (lambda () #t) size-current named))))
;; Direct checks and declaration macros use the same admitted request. There is
;; no option parser, surrogate producer or second execution/PRNG owner.
(def (check-property generator property specification . options)
  ((apply prepare-property-check options) generator property specification))
;; Named declarations return ordinary reports. Dependent bindings expand into
;; the existing bind tree: parent shrinking rebuilds the suffix with its retained
;; seed, and replay keeps that same tree. Fixed specifications are prepared once,
;; in declaration order; they cannot refer to values which have not been drawn.
;; The std/test boundary delegates here rather than owning a second declaration.
(defrules define-property ()
  ((_ name ((argument generation specification) ...) body ...)
   (define-property name name: 'name ((argument generation specification) ...) body ...))
  ;; Explicit diagnostic identity lets std/test use a hygienic local producer
  ;; without capturing references to the user's public property binding.
  ((_ name name: identity ((argument generation specification) ...) body ...)
   (def (name . options)
     (def run (apply prepare-property-check name: identity options))
     (let-values (((domain production)
                    (call-with-specifications (list (lambda () specification) ...)
                      (lambda (domains)
                        (values (make-product-specification domains)
                          (bind-generators ((argument generation) ...) (list argument ...)))))))
       (run production (lambda (arguments)
         (apply (lambda (argument ...) body ...) arguments)) domain))))
  ((_ (name value) generation specification body ...)
   (def (name . options)
     (def run (apply prepare-property-check name: 'name options))
     (let-values (((domain production)
                    (call-with-specifications (list (lambda () specification))
                      (lambda (domains) (values (car domains) generation)))))
       (run production (lambda (value) body ...) domain)))))
;; Seed replay observes the original run's entire visited provenance throughout
;; rerun, while its new report owns only that rerun's observations. An explicit
;; invocation guard joins this transient authority, not the new report's sources;
;; lasting ownership still belongs on the generator/domain or typed source row.
(def (replay-property (r : report) current?: (guard : :procedure := (lambda () #t)))
  (def (current) (and (live? guard) (live? r.size-current)
    (current? r.specification r.generator r.sources)))
  (unless (current) (error "stale property replay"))
  (call-with-random-checkpoints
    (cut execute r.generator r.property r.specification
      r.seed r.cases r.size r.size-limit r.shrink-budget
      r.classify current r.size-current r.policy)
    r.checkpoints))

;; Concrete witnesses are admitted by their captured precondition/domain, not by
;; generation coverage. Each callback shares the existing source boundary.
(def (check-counterexample value (property : :procedure) specification
                          policy: (policy (make-policy)) current?: (guard (lambda () #t)))
  (unless (and (specification? specification) (policy? policy) (procedure? guard))
    (error "invalid counterexample configuration"))
  ;; A callback may revise either the domain or its declared external sources.
  (def (current) (and (live? guard) (specification-current? specification)))
  ;; Concrete replay refuses stale evidence instead of constructing a run report.
  (def (stop _status _minimal) (error "stale property replay"))
  (unless (with-current current stop (eligible? policy value)) (error "invalid property witness"))
  (unless (with-current current stop (accepts? specification value)) (error "invalid property witness"))
  (with-current current stop (boolean-result (property value) "property must return a boolean")))
;; Concrete replay draws nothing and forces no selectors/children. Both accepted
;; witness provenance and earlier visited sources retain their original stamps.
;; Extra invocation authority uses the same checked callback owner, preserving
;; original exceptions rather than adding an outer post-check over a report.
(def (replay-counterexample (r : report) current?: (guard : :procedure := (lambda () #t)))
  (unless (eq? r.status 'failed) (error "failed property report required"))
  (check-counterexample r.counterexample r.property
    r.specification policy: r.policy
    current?: (lambda () (and (live? guard) (report-current? r)))))
