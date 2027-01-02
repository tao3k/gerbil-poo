;;; -*- Gerbil -*-
;;; Descriptor-driven finite testing; pseudo-random sources belong to one run.
(import :std/error
        :std/iter
        (only-in :std/func compose)
        (only-in :std/list/list append-map map-in-order delete-duplicates/hash length=n?)
        (prefix-in (only-in ../fun Observation.) fun.)
        ../mop/prototype
        (only-in ../number Integer UInt IntegerRange. Z/. IntN. UIntN.)
        ../object
        (only-in ../support/base require-value)
        ../support/option
        (only-in ../type Rational String Symbol Keyword Bytes BytesN. Exactly. Enum. List Record OrFalse Or Map.)
        ./generation-graph
        (prefix-in ./property testing.)
        (prefix-in ./property/generator core.)
        (prefix-in (only-in ./property/generator make-generator) testing.)
        (only-in ./property/generator integer-shrinks)
        (prefix-in ./property/model model.)
        (prefix-in ./property/replay replay.)
        ./recursive-generation)

(export snapshot with-source-stamps source-guard retain-source-stamps! write-counterexample read-counterexample PropertyConfiguration inspect-generator report-diagnostics make-generator from-generator generator-core generator product-generator map-generator check-property replay-property replay-counterexample trace-generator valid-trace? repair-trace check-trace trace-property property-action TraceModel TraceGenerator TraceSystem)
;; Recognition-only callable fields deliberately do not wrap shrink callbacks:
;; invalid proposals must reach the existing attempt-budget/domain gate, rather
;; than become premature Function output errors. No arity/termination is inferred.
(define-type Procedure (.cc Type. .element?: procedure?))
;; One existing Record contract owns sampler shape and source-list admission.
(define-type GeneratorRecord
  (Record descriptor: [Type] bound-descriptor: [Type] draw: [Procedure] shrink: [Procedure]
          measure: [Procedure] sources: [(List Object)] generation: [(OrFalse Procedure) default: #f]))
;; Generic policy recognition stays with the independent library's record type.
(define-type PropertyPolicy (.cc Type. .element?: testing.policy?))
;; Standard Record defaults make one bounded configuration usable by FUN actions.
;; Procedure-valued sizes require an explicit size-limit at the runner boundary.
(define-type PropertyConfiguration
  (Record seed: [UInt default: 0] cases: [UInt default: 100]
    size: [(Or UInt Procedure) default: 20] shrink-budget: [UInt default: 100]
    size-limit: [(OrFalse UInt) default: #f] policy: [PropertyPolicy default: (testing.make-policy)]
    depth: [UInt default: 32] node-budget: [UInt default: 256]
    descriptor-budget: [UInt default: 256] search-budget: [UInt default: 8192]))
;; A present owned value must be a generic generator; only #f declines the
;; owned path. This construction boundary returns the exact value and preserves
;; the existing ordinary error before raw binding or source-hook metadata.
(def (checked-generation value)
  (require-value value (lambda (value) (or (not value) (core.generator? value)))
    (lambda () (error "generic generator required"))))
;; Public samplers retain ordinary Record/Class initialization and validation.
;; Additional mutable callback dependencies remain explicit source objects.
(def (make-generator descriptor draw shrink measure dependencies: (dependencies []) generation: (generation #f))
  (def owned (checked-generation generation))
  (make-instance GeneratorRecord descriptor: descriptor bound-descriptor: descriptor draw: draw shrink: shrink
    measure: measure sources: (cons descriptor dependencies)
    ;; A derived sampler that replaces a value callback owns a new protocol.
    ;; Do not keep using the inherited sample tree after that override.
    generation: (and owned (lambda (owner)
      (and (eq? (.get owner draw) draw) (eq? (.get owner shrink) shrink) owned)))))
;; Type metadata and measures stay in POO; sample provenance stays in the generic
;; generator. Value-only shrinking, when needed by a domain, is explicitly supplied.
(def (from-generator descriptor generation measure dependencies: (dependencies [])
                     shrink: (shrink (lambda (_) (error "value-only shrink callback required"))))
  (unless (core.generator? generation) (error "generic generator required"))
  (make-generator descriptor (lambda (random size) (core.sample-value (core.generate generation random size)))
    shrink measure dependencies: dependencies generation: generation))

;; The core model and generation hooks share ordinary Record inheritance. Types
;; describe the domains; the evaluator alone handles their dependent transitions.
(define-type TraceModel
  (Record Command: [Type] State: [Type] Result: [Type] Observation: [Type]
          initial: [Procedure] enabled?: [Procedure] advance: [Procedure] observe: [Procedure]))
;; This extends the SAME model contract, not a parallel state-machine framework.
(define-type TraceGenerator
  (Record [TraceModel] draw: [Procedure] shrink: [Procedure] measure: [Procedure]))
;; Initial actual state is declared by the fixture, including retired cache data.
;; Callers may name/reuse this Record descriptor through their own define-type.
(def (TraceSystem state-type)
  (Record State: [Type constant: state-type] initial: [state-type]
          step: [Procedure] observe: [Procedure]))

;; Shared typed-source operations are module exports for domain extensions;
;; they retain the same first-observation protocol, not a second preparation API.
;; Bind a stamp variable, not an effectful expression. Snapshot discovery may
;; extend it; preparation uses the closed list. The checker reads epochs only,
;; unwinds through the standard dynamic scope and is never retained on values.
(defrule (with-source-stamps stamps body ...)
  (core.with-generation-check (lambda ()
    (unless (current? stamps) (refuse-generation 'stale)))
    (core.with-sources [] body ...)))
;; Capture known owners before getters, then retain each declaration at first
;; observation. The same pure checker protects direct bridges, products, Maps,
;; diagnostics and runs; it is never stored in a sample or shared registry.
(def (snapshot sampler dependencies (expected #f))
  (unless (list? dependencies) (error "finite snapshot sources required"))
  (def declared (list-copy dependencies))
  (def ledger (make-hash-table-eq)) (def stamps [])
  ;; Only identity/revision bookkeeping runs here: hooks belong to action gates.
  (def (retain! source)
    (unless (object? source) (validate Object source))
    (def added (retain-source-stamps! ledger (list (cons source (object-revision source)))))
    ;; One candidate stamp per registration; cons avoids quadratic append work.
    (when (pair? added) (set! stamps (cons (car added) stamps))))
  (for-each retain! (append (if sampler (list sampler) []) (if expected (list expected) []) declared))
  (with-source-stamps stamps
    (when sampler (generator-sources sampler retain! expected))
    (reverse stamps)))
;; One pure epoch fold serves growing discovery ledgers and closed guards.
;; It observes original owner identities and declared epochs without refreshing.
(def (stamps-current? (sources :- :list)) => :boolean
  (if (every (lambda (entry) (= (cdr entry) (object-revision (car entry)))) sources) #t #f))
;; Refuse result admission after any declared source changed, including callbacks.
;; A malformed observer is an error, rather than truthy authority or retirement.
(def (current? (sources :- :list) (sampler #f)) => :boolean
  (if (and (stamps-current? sources)
           (or (not sampler) (not (.has? sampler .current?))
             (and (core.boolean-result (.call sampler .current?) "source observer must return a boolean")
                  (stamps-current? sources))))
    #t #f))
;; Read optional observer metadata once at the existing checked action boundary.
;; Absence alone is opt-out; present values must be callable before any later
;; declaration getter. This returns the original procedure, not a wrapper/cache.
(def (source-observer sampler)
  (and sampler (.has? sampler .current?)
    (require-value (core.with-sources [] (.@ sampler .current?)) procedure?
      (lambda () (error "source observer must be a procedure")))))
;; Admit the finite row at its public boundary, then detach only stamp pairs.
;; Owner identity and declared epochs remain exact; this never refreshes a clock.
(def (copy-source-stamps (sources :- :list))
  (map (lambda (entry) (cons (car entry) (cdr entry))) sources))
;; Copy declared epochs before reading hook metadata. The product may omit a
;; passive guard only when its earlier aggregate epoch check already covers it.
(def (bind-source-guard (sources :- :list) sampler retain?)
  (def owned (copy-source-stamps sources))
  (def hook (source-observer sampler))
  (and (or (not retain?) (retain? hook))
    (lambda () (and (stamps-current? owned)
      (or (not hook) (and (core.live? hook) (stamps-current? owned)))))))
;; Public guards retain their detached epochs and optional hook in all cases.
(def (source-guard (sources : :list) (sampler #f))
  (bind-source-guard sources sampler #f))
;; Bind from one admitted snapshot. Metadata getters and the optional owned
;; factory are separate actions: an obsolete getter cannot invoke its result,
;; and an obsolete false factory result cannot enter the raw fallback.
(def (sampler-generation sampler (sources :- :list))
  (with-source-stamps sources
    (def owned (core.with-sources [] (.get sampler generation)))
    (def candidate (checked-generation (and owned (core.with-sources [] (owned sampler)))))
    (def generation (or candidate
      (let (draw (core.with-sources [] (.@ sampler draw)))
        (core.make-generator draw (cut sampler-children sampler <>)))))
    (def guard (core.with-sources [] (source-guard sources sampler)))
    (core.generator-map generation identity current?: guard)))
;; Public bridges acquire their own first-observation snapshot. Composite
;; preparations call the same binder with their already captured authority.
(def (generator-core sampler)
  (sampler-generation sampler (snapshot sampler [])))
;; Measures are natural numbers; malformed callbacks cannot admit shrink steps.
(def (weight sampler value)
  ;; The shared primitive also protects Map folds and trace command costs. A
  ;; whole-aggregate check alone is too late to suppress later user callbacks.
  (core.with-sources []
    (def n (.call sampler measure value))
    (unless (and (exact-integer? n) (>= n 0)) (error "invalid shrink measure" n))
    n))
;; Replace one coordinate using the product's shared checked action. A revised
;; shrink callback cannot reach packing or a later child's shrink callback.
(def (coordinate-shrinks (children :- :list) (vals :- :list) (pack :- :procedure) (call :- :procedure))
  (let loop ((children children) (vals vals) (before []))
    (if (null? children) []
      (append
        (map-in-order (lambda (smaller)
          ;; A packer may consume its temporary row. Fresh prefix AND suffix
          ;; pairs keep that mutation away from the remaining coordinates.
          (call pack (foldl cons (cons smaller (list-copy (cdr vals))) before)))
          (sampler-children (car children) (car vals) call))
        (loop (cdr children) (cdr vals) (cons (car vals) before))))))
;; Identity sharing retains first-observation stamps. Product and Map factories
;; use the same standard hash policy; rediscovery never refreshes old authority.
(def (retain-source-stamps! (ledger :- (Table :t :t)) (stamps : :list))
  (delete-duplicates/hash stamps table: ledger key: car from-end?: #t))
;; Products share draw/shrink/measure composition for tuples, pairs and call rows.
(def (product-generator descriptor (children : :list) (unpack : :procedure) (pack : :procedure))
  (set! children (list-copy children))
  (unless (object? descriptor) (validate Type descriptor))
  (for (child children) (unless (object? child) (validate GeneratorRecord child)))
  ;; Keep the earliest epoch for each identity. Repeated coordinates and shared
  ;; dependencies need one pure revision read, never a refreshed later snapshot.
  ;; Per-coordinate domain/current hooks remain separate and run as before.
  (def owner-ledger (make-hash-table-eq))
  (def owners (retain-source-stamps! owner-ledger (snapshot #f (cons descriptor children))))
  ;; All known participants precede metadata/factory reads, even if a later child
  ;; has not yet supplied its additional dependencies. This checker is transient.
  (def admission (lambda () (current? owners)))
  (def (check!) (unless (admission) (refuse-generation 'stale)))
  (def observed-hook? #f)
  ;; The aggregate reads all epochs before the first hook. After a hook, retain
  ;; each passive guard so its retirement can still stop the next callback.
  (def (retain-field-guard? hook)
    (when hook (set! observed-hook? #t))
    observed-hook?)
  (core.with-generation-check check!
    (core.with-sources []
      (validate Type descriptor)
      (def domain (testing.make-product-specification
        (map-in-order (lambda (child) (core.with-sources []
          (def captured (snapshot child []))
          (def added (retain-source-stamps! owner-ledger captured))
          (unless (null? added) (set! owners (append owners added)))
          (property-specification child captured retain-field-guard?))) children)
        current?: (lambda () (current? owners))))
      ;; The generic product owns all field/owner stamps, including an empty product.
      ;; One boundary also protects representation callbacks and value-only shrinking.
      (def (current) (testing.specification-current? domain))
      ;; Once all domains exist, their captured Type/dependency/hook judgments
      ;; join the SAME checker before any factory runs; no new scope is layered.
      (set! admission current)
      (def (checked action . arguments)
        (core.with-sources []
          (unless (current) (refuse-generation 'stale))
          (begin0 (apply action arguments) (unless (current) (refuse-generation 'stale)))))
      ;; Raw shrinking shares the finite row contract with generic product
      ;; measurement. Shape and width precede any child or packing callback.
      (def width (length children))
      ;; Capture shape and spine inside the existing action, before returning
      ;; observers can edit decoder staging. Delay shape refusal until that action
      ;; has returned so stale/observer errors retain their established priority.
      (def (unpack-row value)
        (def row (checked (lambda ()
          (let (returned (unpack value))
            (and (list? returned) (length=n? returned width) (list-copy returned))))))
        (unless row (error "invalid product value row"))
        row)
      (.cc (from-generator descriptor
        (core.generator-map (core.generator-sequence (map-in-order generator-core children)) pack current?: current)
        (lambda (value) (testing.specification-weight domain (unpack-row value)))
        shrink: (lambda (value) (coordinate-shrinks children (unpack-row value) pack checked))
        dependencies: (append-map generator-sources children)) .current?: current))))

;; Finite-key Maps reuse their existing validation/wrapping protocol once per
;; materialized node. Key validation must preserve the supplied representation;
;; callers normalize keys explicitly before declaring this finite domain.
(def (map-generator descriptor keys value-sampler domain-limit: (limit 256) dependencies: (dependencies []))
  (unless (object? descriptor) (validate Type descriptor))
  (unless (object? value-sampler) (validate GeneratorRecord value-sampler))
  ;; Freeze request spines before validators/getters can change caller-owned data.
  (unless (list? keys) (error "finite Map keys required"))
  (unless (and (list? dependencies) (every object? dependencies)) (error "Map sources required"))
  (def domain (list-copy keys)) (def declared (list-copy dependencies))
  ;; Pure finite-domain admission precedes computed Types, sampler declarations
  ;; and factories. The shared constructor owns key identity/order once; binding
  ;; later retains the original Map authority and does not prepare keys again.
  (def bind-hash (core.prepare-hash-generator domain domain-limit: limit))
  (def ledger (make-hash-table-eq))
  (def owners (retain-source-stamps! ledger (snapshot #f (append (list descriptor value-sampler) declared))))
  ;; Capture each newly discovered participant immediately, before a later getter.
  (def (capture! stamps)
    (def added (retain-source-stamps! ledger stamps))
    (unless (null? added) (set! owners (append owners added))))
  ;; Keep the transient checker pure: callback observers run only at explicit
  ;; checked actions, never recursively inside their own generation checker.
  (def (check!) (unless (current? owners) (refuse-generation 'stale)))
  (core.with-generation-check check!
    (core.with-sources []
      (validate Type descriptor)
      (unless (memq Map. (compute-precedence-list! descriptor)) (error "Map descriptor required"))
      ;; Preserve ordinary Record errors for missing declarations; valid raw
      ;; declarations acquire first-version authority before Record validation.
      (unless (every (cut .slot? value-sampler <>) '(descriptor bound-descriptor sources))
        (validate GeneratorRecord value-sampler))
      (capture! (snapshot value-sampler []))
      (set! value-sampler (validate GeneratorRecord value-sampler))
      (capture! (snapshot value-sampler []))
      (def hook (source-observer value-sampler))
      ;; This one retained guard sees the growing ledger during preparation and
      ;; the closed ledger afterwards. No factory callback can mutate it later.
      (def (guard)
        (and (current? owners) (or (not hook) (and (core.live? hook) (current? owners)))))
      ;; Admit each preparation action once; original exceptions bypass normal
      ;; post-return admission, while successful actions must retain authority.
      (def (checked action . arguments)
        (core.with-sources []
          (unless (core.live? guard) (refuse-generation 'stale))
          (begin0 (apply action arguments)
            (unless (core.live? guard) (refuse-generation 'stale)))))
      (def key-type (checked (lambda () (.get descriptor Key))))
      (unless (object? key-type) (validate Type key-type))
      (capture! (snapshot #f (list key-type)))
      (checked validate Type key-type)
      (def value-type (checked (lambda () (.get descriptor Value))))
      (unless (object? value-type) (validate Type value-type))
      (capture! (snapshot #f (list value-type)))
      (checked validate Type value-type)
      (unless (eq? value-type (.get value-sampler descriptor)) (error "Map value sampler descriptor mismatch"))
      (def sources (append (list descriptor key-type value-type) declared))
      ;; Generic finite-domain admission precedes application key validators.
      (def generation (checked (lambda ()
        (bind-hash (generator-core value-sampler) current?: guard))))
      (for (key domain)
        (unless (eq? (checked validate key-type key) key)
          (error "finite Map key validation must preserve representation" key)))
      (checked (lambda ()
        (.cc (from-generator descriptor (core.generator-map generation (cut validate descriptor <>))
          (lambda (table) (+ (hash-length table)
            (hash-fold (lambda (_key value total) (+ total (weight value-sampler value))) 0 table)))
          dependencies: (append sources (generator-sources value-sampler))) .current?: guard))))))
;; Standard data Types reuse the independent algebra, including its lazy shrink tree.
;; Content weight permits same-length coordinate shrinking; required byte lengths
;; remain explicit rather than silently falling back to a different Type.
(def (data-generator descriptor (length #f))
  (def bytes? (or length (eq? descriptor Bytes)))
  ;; One standard representation pair serves every text carrier. Mapping the
  ;; character-list tree once retains provenance without a second wrapper chain.
  (defvalues (pack unpack)
    (cond (bytes? (values list->u8vector u8vector->list))
      ((eq? descriptor Symbol)
       (values (compose string->symbol list->string) (compose string->list symbol->string)))
      ((eq? descriptor Keyword)
       (values (compose string->keyword list->string) (compose string->list keyword->string)))
      (else (values list->string string->list))))
  (def code (if bytes? identity char->integer))
  (def lower (or length 0))
  (def generation (core.generator-map
    (core.generator-list (if bytes? (core.generator-byte) (core.generator-character))
      min-length: lower max-length: (or length 128)) pack))
  (from-generator descriptor generation
    (lambda (value) (foldl (lambda (item total) (+ total 1 (code item))) 0 (unpack value)))
    shrink: (lambda (value) (map pack (core.data-list-shrinks (unpack value)
      (if bytes? integer-shrinks core.character-shrinks) lower)))))

;; Empty finite numeric declarations share the existing uninhabited-leaf policy.
;; Their absence is not a generator exception or a reason to use another Type.
(def (empty-generator descriptor)
  (.cc (make-generator descriptor (lambda (_random _size) (refuse-generation 'empty))
    (lambda (_) []) (lambda (_) 0)) .inhabited?: #f))
;; Capture effective bounds under the enclosing graph's checked source scope.
;; Omitted endpoints are admitted only for IntegerRange; fixed/modular carriers
;; must expose exact finite endpoints. Custom predicates must faithfully admit
;; their declared interval or supply their own .generator override.
(def (integer-range-generator descriptor (finite? :- :boolean) (ancestors :- :list := []))
  (when (memq IntN. ancestors)
    (let (bits (core.with-sources [] (.get descriptor .length-in-bits)))
      (unless (and (exact-integer? bits) (> bits 0))
        (error "positive integer bit width required" bits))))
  (when (memq UIntN. ancestors)
    (let (bits (core.with-sources [] (.get descriptor .length-in-bits)))
      (unless (and (exact-integer? bits) (>= bits 0))
        (error "non-negative integer bit width required" bits))))
  (def lower (core.with-sources [] (.get descriptor .most-negative)))
  (def upper (core.with-sources [] (.get descriptor .most-positive)))
  (unless (and (or (exact-integer? lower) (and (not finite?) (not lower)))
               (or (exact-integer? upper) (and (not finite?) (not upper))))
    (error "exact integer carrier bounds required"))
  (if (and lower upper (> lower upper)) (empty-generator descriptor)
    (let (anchor (core.integer-range-anchor lower upper))
      (from-generator descriptor (core.generator-integer-range lower upper)
        (lambda (value) (abs (- value anchor)))
        shrink: (cut core.integer-range-shrinks anchor <>)))))

;; Custom scalar callbacks retain explicit obligations; standard exact/enumerated
;; Types are finite leaves and never require recursive data predicates.
(def (scalar-generator descriptor)
  (cond
    ((.has? descriptor .generator)
     (let (sampler (.call descriptor .generator))
       (unless (object? sampler)
         (error "generator descriptor mismatch")) sampler))
    ((eq? descriptor Bool)
     (make-generator descriptor (lambda (random _) (= (random 2) 1))
       (lambda (x) (if x [#f] [])) (lambda (x) (if x 1 0))))
    ((or (eq? descriptor Integer) (eq? descriptor UInt))
     (make-generator descriptor
       (lambda (random size) (if (eq? descriptor UInt) (random (+ size 1)) (- (random (+ (* 2 size) 1)) size)))
       integer-shrinks abs))
    ;; Rational's default drawing profile is exact and bounded. Value-only
    ;; policies also admit finite inexact rationals by their exact numeric value;
    ;; Float/Real representation coverage still requires an explicit sampler.
    ((eq? descriptor Rational)
     (from-generator descriptor (core.generator-rational) core.rational-weight
       shrink: core.rational-shrinks))
    ((or (eq? descriptor String) (eq? descriptor Symbol) (eq? descriptor Keyword) (eq? descriptor Bytes))
     (data-generator descriptor))
    (else
      (def ancestors (compute-precedence-list! descriptor))
      (cond
        ((memq BytesN. ancestors) (data-generator descriptor (.get descriptor n)))
        ((memq Exactly. ancestors)
         (make-generator descriptor (lambda (_random _size) (.get descriptor value)) (lambda (_) []) (lambda (_) 0)))
        ((memq Enum. ancestors)
         (def values (.get descriptor vals))
         ;; Empty Enum is an uninhabited leaf, so a viable Union can bypass it.
         ;; Nonempty domains reuse Enum's first-index metadata for strict descent;
         ;; equal duplicate payloads may be proposed but never falsely decrease.
         (if (null? values)
           (empty-generator descriptor)
           (let ((rank (.@ descriptor .uint<-)) (value (.@ descriptor .<-uint)))
             (from-generator descriptor (core.generator-elements values) rank
               shrink: (lambda (item) (map value (integer-shrinks (rank item))))))))
        ((or (memq IntegerRange. ancestors) (memq Z/. ancestors))
         (integer-range-generator descriptor (and (memq Z/. ancestors) #t) ancestors))
        (else (error "descriptor requires an explicit .generator" descriptor))))))

;; Recursive carrier graphs share one bounded compiler, including mutually
;; recursive/shared Types and deterministic invocation-local scalar draws.
(def (generator descriptor (depth 32) node-budget: (nodes 256)
                descriptor-budget: (descriptors 256) search-budget: (search 8192))
  (validate Type descriptor)
  (recursive-generator descriptor depth nodes descriptors search make-generator scalar-generator generator-core sampler-children))

;; Recognition uses the sampler's bounded grammar when present, avoiding an unbounded
;; recursive Type predicate on cyclic carriers or unguarded descriptor aliases.
(def (accepts-value? sampler value) => :boolean
  (if (if (.has? sampler .accept?) (.call sampler .accept? value)
        (element? (.get sampler descriptor) value))
    #t #f))

;; Compile the typed domain boundary once. The independent kernel receives only
;; admission/cost/current callbacks, never a Type, Record or object-revision API.
(def (property-specification sampler (sources :- :list) (retain? #f))
  (with-source-stamps sources
    (def measure (core.with-sources [] (.@ sampler measure)))
    (def guard (core.with-sources [] (bind-source-guard sources sampler retain?)))
    (def accept (cut accepts-value? sampler <>))
    (if guard (testing.make-specification accept measure current?: guard)
      (testing.make-specification accept measure))))
;; One ordered binding path serves runs and diagnostics, without rereading
;; declaration snapshots or retaining a transient checker during execution.
(def (prepare-sampler sampler (sources :- :list))
  (let* ((generation (sampler-generation sampler sources))
         (specification (property-specification sampler sources)))
    (values generation specification)))
;; Typed diagnostics reuse the existing sampler bridge and captured Type sources.
;; Static requests are admitted before metadata; preparation errors remain
;; ordinary Type errors. Execution refusals retain the
;; generic inspection status/cause. No property, assertion or coverage is run.
(def (inspect-generator sampler seed: (seed 0) count: (count 10) size: (size 20)
                       depth: (depth 0) proposal-budget: (budget 0) labels: (labels (lambda (_) [])))
  (testing.check-inspection-request seed count size depth budget labels generation-status)
  (def sources (snapshot sampler []))
  (let-values (((generation specification) (prepare-sampler sampler sources)))
    (testing.inspect-generator generation specification
      seed: seed count: count size: size depth: depth proposal-budget: budget
      labels: labels classify-error: generation-status)))

;; Interpret only POO's own generation refusal categories. All other exceptions
;; keep their original cause and the kernel owns ordinary failure/error reporting.
(def (generation-status cause) => :symbol
  (cond ((and (generation-refusal? cause) (eq? (generation-refusal-kind cause) 'stale)) 'stale)
        ((and (generation-refusal? cause) (eq? (generation-refusal-kind cause) 'unguarded)) 'unsupported)
        ((generation-refusal? cause) 'exhausted) (else 'error)))
;; One shared finite-shrink action captures topology before returning observers.
;; Invalid shape is remembered as false and reported only AFTER the existing gate,
;; preserving stale/observer-cause priority. Empty lists and false payloads are data.
;; Products supply their checked pack/source action; bridges and recursive leaves
;; use the inherited source scope. No generic Iterator is made eager here.
(def (sampler-children sampler value (call #f))
  ;; Product lookup keeps its established position before checked invocation:
  ;; a computed method that retires an owner cannot run its returned procedure.
  (def shrink (and call (.@ sampler shrink)))
  ;; Registration-free shallow capture runs once before any returning observer;
  ;; payloads keep identity, and no invalid prefix can reach a packer.
  (def (capture)
    (def returned (if call (shrink value) (.call sampler shrink value)))
    (and (list? returned) (list-copy returned)))
  (def captured (if call (call capture) (core.with-sources [] (capture))))
  (or captured (error "shrinker must return a finite proper list")))
;; This layer owns Type compilation and the POO report projection. Trial execution,
;; PRNG ownership, bounded shrinking and both replay algorithms have one generic owner.
(def (check-property descriptor property . options)
  (apply run-property descriptor property [] #f options))

;; One report owner serves direct checks and Reader preparation. Initial stamps
;; retain Reader authority; a present Option carries even a false metadata cause,
;; without replaying the failing getter or constructing a surrogate sampler.
(def (run-property descriptor property initial failure seed: (seed 0) cases: (cases 100)
                     size: (size 20) shrink-budget: (shrink-budget 100) sampler: (supplied #f)
                     size-limit: (size-limit (and (not (procedure? size)) size))
                     policy: (policy (testing.make-policy)) name: (name #f)
                     dependencies: (dependencies []) depth: (depth 32) node-budget: (nodes 256)
                     descriptor-budget: (descriptors 256) search-budget: (search 8192))
  ;; Preserve the established immediate argument refusals. Remaining generic
  ;; configuration errors belong to this typed runner's non-replayable report.
  (unless (and (procedure? property) (every (lambda (n) (and (exact-integer? n) (>= n 0)))
    (list seed shrink-budget)) (or (procedure? size) (and (exact-integer? size) (>= size 0)))
    (exact-integer? cases) (> cases 0)
    (list? dependencies) (every object? dependencies)) (error "invalid property testing configuration"))
  (unless (object? descriptor) (validate Type descriptor))
  ;; Freeze declared identities before any automatic generator callback.
  (def declared (list-copy dependencies))
  (def sampler supplied) (def sources initial)
  ;; Initialization can fail before a complete snapshot exists; those reports
  ;; remain explicitly non-replayable. Successful executions retain opaque provenance.
  (def (report status original counterexample attempts steps minimal? cause execution (metadata? #t))
    (.o bind-these: #f status: status descriptor: descriptor property: property sampler: sampler
      seed: seed cases: cases size: size size-limit: size-limit shrink-budget: shrink-budget sources: sources
      name: (if execution (testing.report-name execution) name)
      accepted: (if execution (testing.report-accepted execution) 0)
      discarded: (if execution (testing.report-discarded execution) 0)
      labels: (if execution (testing.report-labels execution) [])
      trial: (if execution (testing.report-trial execution) 0)
      trial-size: (and execution (testing.report-trial-size execution)) original: original counterexample: counterexample
      attempts: attempts steps: steps minimal?: minimal? cause: cause dependencies: declared
      replayable?: (and execution #t) execution: execution
      depth: depth node-budget: nodes descriptor-budget: descriptors search-budget: search
      limits: (and metadata? sampler (.has? sampler limits) (.get sampler limits))))
  ;; Static generic refusal has no run/source authority to classify. Return the
  ;; same typed preparation error receipt without polling sampler metadata.
  (def prep-failure #f)
  (def run (with-catch (lambda (cause)
                         (set! prep-failure (report 'error #f #f 0 0 #f cause #f #f))
                         #f)
    (lambda () (testing.prepare-property-check seed: seed cases: cases size: size
      size-limit: size-limit shrink-budget: shrink-budget policy: policy name: name
      classify-error: generation-status))))
  (or prep-failure
      (with-catch
        ;; Classification observers may fail too; the shared core preserves the
        ;; first cause and refuses success without swallowing application consumer IO.
        (lambda (cause) (report (testing.failure-status cause
          (lambda () (current? sources sampler)) generation-status)
          #f #f 0 0 #f cause #f))
        (lambda ()
          (when (some? failure) (raise (some-value failure)))
          (set! sources (append initial
            (snapshot #f (append (if supplied (list supplied) []) declared) descriptor)))
          (let-values (((generation specification)
                        (with-source-stamps sources
                          (set! sampler (or supplied (generator descriptor depth node-budget: nodes
                            descriptor-budget: descriptors search-budget: search)))
                          (set! sources (snapshot sampler declared descriptor))
                          (prepare-sampler sampler sources))))
            (let (execution (run generation property specification))
              (report (testing.report-status execution) (testing.report-original execution)
                (testing.report-counterexample execution) (testing.report-attempts execution)
                (testing.report-steps execution) (testing.report-minimal? execution)
                (testing.report-cause execution) execution)))))))

;; Project generic replay back to the same POO metadata, retaining the exact
;; originally captured sources rather than taking a permissive fresh snapshot.
(def (replayed-report report execution (sources :- :list) sampler)
  (.cc report sources: sources sampler: sampler name: (testing.report-name execution) accepted: (testing.report-accepted execution)
    discarded: (testing.report-discarded execution) labels: (testing.report-labels execution)
    status: (testing.report-status execution) trial: (testing.report-trial execution)
    trial-size: (testing.report-trial-size execution)
    original: (testing.report-original execution) counterexample: (testing.report-counterexample execution)
    attempts: (testing.report-attempts execution) steps: (testing.report-steps execution)
    minimal?: (testing.report-minimal? execution) cause: (testing.report-cause execution) execution: execution))
;; Standard test integration consumes the same generic report when preparation
;; succeeded. Early Type/generator refusals retain their own cause and phase.
(def (report-diagnostics report bindings: (names []))
  ;; Snapshot presentation names before computed report metadata; the kernel owns
  ;; their admission and rendering once, including preparation-only refusals.
  (def render (testing.prepare-report-diagnostics names))
  (def execution (.get report execution))
  (if execution (render execution)
    (list (cons 'status (.get report status)) (cons 'property (.get report name))
      (cons 'phase 'preparation) (cons 'seed (.get report seed))
      (cons 'trial (.get report trial)) (cons 'cause (.get report cause)))))
;; Capture report metadata under one transient authority. The declared source
;; row owns its pairs before later getters; the optional sampler observer binds
;; once. Consumers receive the core execution, unchanged epochs, sampler and live
;; predicate through ordinary higher-order/multiple-value Scheme composition.
;; The metadata scope ends before the runner: it must own error/stale receipts,
;; rather than have its original cause replaced by an enclosing post-check.
(def (call-with-replay-execution report (admit :- :procedure) (use :- :procedure))
  (def epoch (object-revision report))
  (def sources []) (def hook #f) (def sampler-stamp #f)
  ;; Report revision is invocation-only; it is not added to returned source rows.
  ;; Repeated replay therefore neither renews epochs nor grows a report chain.
  ;; Observe every invocation-only epoch before AND after the optional hook.
  ;; This includes a derived sampler absent from the report's persistent row.
  (def (epochs-current?)
    (and (= epoch (object-revision report)) (stamps-current? sources)
      (or (not sampler-stamp) (= (cdr sampler-stamp) (object-revision (car sampler-stamp))))))
  ;; Reuse the same predicate throughout runner/codec stages, without recapturing
  ;; epochs or retaining another observer wrapper in the published report.
  (def (current)
    (and (epochs-current?) (or (not hook) (and (core.live? hook) (epochs-current?)))))
  ;; Metadata refusals keep the public replay error and raw getter exceptions.
  (def (check!) (unless (current) (error "stale property replay")))
  (let-values (((execution sampler)
    (core.with-generation-check check!
      (core.with-sources []
        (core.with-sources [] (admit))
        (core.with-sources []
          (using (declared (.get report sources) : :list)
            (set! sources (copy-source-stamps declared))))
        ;; A derived sampler absent from the declared row still owns its metadata
        ;; during this call. Capture before returning checks, without publishing
        ;; another persistent source or duplicating an already declared owner.
        (def sampler (core.with-sources []
          (let (value (.get report sampler))
            (when (and value (not (assq value sources)))
              (set! sampler-stamp (cons value (object-revision value)))) value)))
        (set! hook (core.with-sources [] (source-observer sampler)))
        (core.with-sources [] (values (.get report execution) sampler))))))
    (use execution sources sampler current)))
;; Seed replay retains the captured typed owners on the new report. Only the
;; generic runner observes the supplied predicate and classifies callback failure.
(def (replay-property (report : object))
  (call-with-replay-execution report
    (lambda () (unless (.get report replayable?) (error "property report has no replayable generator")))
    (lambda (execution sources sampler current)
      (replayed-report report (testing.replay-property execution current?: current) sources sampler))))

;; Pure argument contracts precede all computed report metadata. The same owner
;; reaches confirmation, encoding and delivery via the existing codec protocol.
(def (write-counterexample (report : object) (codec :~ replay.codec?) (port :~ output-port? :- :port))
  (call-with-replay-execution report
    (lambda () (unless (.get report replayable?) (error "property report has no replayable generator")))
    (lambda (execution _sources _sampler current)
      (replay.write-counterexample execution codec port current?: current))))
;; Reuse the sampler's bounded domain without drawing or opening a new runner.
;; Application codecs reconstruct ordinary validated Record/Function carriers.
(def (read-counterexample (sampler : object) (codec :~ replay.codec?) (port :~ input-port? :- :port)
                          (property : :procedure) policy: (policy :~ testing.policy? := (testing.make-policy)))
  (def sources (snapshot sampler []))
  (replay.read-counterexample codec port (property-specification sampler sources) property policy: policy))

;; Read configuration through the standard dynamic slot interface. Each getter
;; is an action boundary; size is evaluated once and defaults remain lazy.
;; The caller owns the source scope, so no configuration wrapper is retained.
(def (configuration-options configuration)
  ;; Dynamic names use .ref/.slot?, not the literal-name .get/.has? syntax.
  (def (field name) (core.with-sources [] (.ref configuration name)))
  ;; Optional fields preserve the existing bare-object Reader configuration.
  (def (option name fallback)
    (if (core.with-sources [] (.slot? configuration name)) (field name) fallback))
  (let* ((policy (if (core.with-sources [] (.slot? configuration 'policy))
                   (field 'policy) (testing.make-policy)))
         (seed (field 'seed)) (cases (field 'cases)) (size (field 'size))
         (shrinks (field 'shrink-budget)) (limit (option 'size-limit #f))
         (depth (option 'depth 32)) (nodes (option 'node-budget 256))
         (descriptors (option 'descriptor-budget 256)) (search (option 'search-budget 8192)))
    (list policy: policy seed: seed cases: cases size: size shrink-budget: shrinks
      size-limit: (or limit (and (not (procedure? size)) size))
      depth: depth node-budget: nodes descriptor-budget: descriptors search-budget: search)))

;; Reader/FUN captures known participants before configuration getters. The
;; recipe freezes identities, not epochs: explicit fresh invocations may retry.
;; Preparation scopes end before trial execution and application-owned consumer IO.
(def (property-action descriptor property consume sampler: (sampler #f) dependencies: (dependencies []))
  (unless (and (list? dependencies) (every object? dependencies))
    (error "finite property dependency objects required"))
  (def declared (list-copy dependencies))
  (.call fun.Observation. .bind
    (lambda (configuration)
      (def owners (cons configuration declared))
      (def sources (snapshot #f (append (if sampler (list sampler) []) owners) descriptor))
      (def failure #f)
      ;; Stable declaration errors become the usual non-replayable report once
      ;; configuration is available. Retirement still stops later getters.
      (with-catch (lambda (cause)
                    (unless (current? sources) (raise cause))
                    (set! failure (some cause)))
        (lambda () (set! sources
          (with-source-stamps sources (snapshot sampler owners descriptor)))))
      (def options (with-source-stamps sources (configuration-options configuration)))
      (apply run-property descriptor property sources failure
        (append (list sampler: sampler dependencies: (map car sources)) options)))
    (lambda (report) (lambda (_configuration) (consume report)))))


;; Concrete replay reuses revision/domain admission but consumes no PRNG draws.
;; A passing/error/stale report cannot impersonate a valid false witness. Source
;; currentness is checked again after successful execution; callback errors escape.
(def (replay-counterexample (report : object))
  (call-with-replay-execution report
    (lambda () (unless (eq? (.get report status) 'failed) (error "failed property report required")))
    (lambda (execution _sources _sampler current)
      (testing.replay-counterexample execution current?: current))))


;; Trace preparation observes each declaration before requesting the next one.
;; The same private scope serves generation, repair and differential execution;
;; a later computed field must never refresh an earlier Type's revision stamp.
;; Explicit request owners join this same ledger before the first field callback;
;; the default form adds no owners, registry or extra dynamic guard layer.
(defrules with-trace-model ()
 ((_ model contract (sources retain! checked) body ...)
  (with-trace-model model contract [] (sources retain! checked) body ...))
 ((_ model contract initial-owners (sources retain! checked) body ...)
  (let (schema contract)
    (unless (object? model) (validate schema model))
    (def sources (make-parameter (snapshot #f (cons model (cons schema initial-owners)))))
    ;; Append stamps without replacing an earlier observation of the same owner.
    (def (retain! owners) (sources (append (sources) (snapshot #f owners))))
    ;; Dynamic admission also reaches nested generator/iterator operations.
    (def (check!) (unless (current? (sources)) (refuse-generation 'stale)))
    ;; One existing action boundary preserves values and exact callback causes.
    (def (checked action . arguments) (core.with-sources [] (apply action arguments)))
    ;; Record validation can force computed metadata, so capture raw fields first,
    ;; then retain any normalized owners returned by the ordinary Record protocol.
    (def (capture! owner)
      (retain! (list owner))
      (for (name '(Command State Result Observation))
        (unless (.slot? owner name) (checked validate schema owner))
        (let (descriptor (checked .ref owner name))
          (unless (object? descriptor) (checked validate Type descriptor))
          (retain! (list descriptor)))))
    (core.with-generation-check check!
      (capture! model)
      (set! model (checked validate schema model))
      (capture! model)
      (checked (lambda () body ...))))))

;; Shared callback lifting keeps validation/transition stages separate under the
;; active declaration scope, including pure admission and dependency repair.
(def (trace-callback (action :- :procedure)) => :procedure
  (lambda arguments (core.with-sources [] (apply action arguments))))

;; Type preparation is a domain layer over the ordinary Gerbil model protocol.
;; Capture declarations once. A scoped observation can bracket each callback with
;; the same wrapper; pure generation/repair keep identity and the same evaluator.
(def (prepare-model model (normalize identity) (wrap trace-callback))
  (def state (wrap (cut validate (.get model State) <>)))
  (def result (wrap (cut validate (.get model Result) <>)))
  (def initial (wrap (.@ model initial)))
  (def advance (wrap (.@ model advance)))
  (model.make-model
    (lambda () (state (initial)))
    (wrap (.@ model enabled?))
    (lambda (previous command)
      (defvalues (next reply) (advance previous command))
      (values (state next) (result reply)))
    (wrap (.@ model observe))
    (wrap (cut element? (.get model Command) <>)) (wrap normalize)))
;; Prefix admission and dependency repair share the generic fold; neither owns a
;; second traversal or invokes an actual backend during model validation.
(def (valid-trace? model commands)
  ;; Own only the outer spine before any computed declaration. False retains
  ;; malformed ingress as refusal even if a later getter repairs the caller row.
  (def owned (and (proper-list? commands) (list-copy commands)))
  (with-trace-model model TraceModel (sources retain! checked)
    (model.valid-trace? (prepare-model model) owned)))
;; Capture precedes metadata, but malformed input still reaches the existing
;; repair contract after POO Type validation. Payloads remain caller-owned.
;; The domain normalizer preserves nested Function wrapping while retiring dependents.
(def (repair-trace model commands)
  (def owned (and (proper-list? commands) (list-copy commands)))
  (with-trace-model model TraceModel (sources retain! checked)
    (model.repair-trace (prepare-model model (cut validate (.get model Command) <>)) owned)))

;; Build an ordinary List sampler; the existing runner owns random sources,
;; report stamps, proposal budgets and strict decrease/falsity admission.
;; Only the bounded command spine is specialized, not the generation framework.
;; Pure configuration contracts precede computed model metadata and snapshots.
(def (trace-generator command-type model
                      steps: (steps :~ (in-range-inclusive? 0 65536) :- :fixnum := 64)
                      dependencies: (dependencies : :list := []))
  (def source model)
  ;; Capture owner identities before metadata can mutate the caller's spine;
  ;; the same model scope registers their first epochs before reading fields.
  (def declared (list-copy dependencies))
  (with-trace-model model TraceGenerator declared (sources retain! checked)
    (unless (eq? command-type (.get model Command)) (error "trace command descriptor mismatch"))
    ;; Compile the captured callbacks once. Guarded invocations still acquire
    ;; fresh model state; admission does not revalidate metadata per proposal.
    (def admission (checked prepare-model model))
    (def prepared (checked prepare-model model (cut validate command-type <>)))
    (def result #f)
    ;; The Type's existing .generator extension makes this sampler usable by
    ;; ordinary check-property/property-action without a parallel dispatch path.
    (def descriptor (.cc (List command-type)
      .generator: (lambda () (or result (error "trace generator not initialized")))))
    ;; One draw adapter serves the public value callback and owned lazy tree.
    (def (draw-command state random size)
      (match (.call model draw state random size)
        (#f (values #f #f)) ((some command) (values #t command))
        (else (error "trace draw requires Option"))))
    ;; Generic sequence trees defer repair and parameter work until demanded.
    (def generation (model.trace-generator prepared draw-command
      (lambda (command) (.call model shrink command)) steps))
    (def sampler (make-generator descriptor
      (lambda (random size) (model.draw-trace prepared draw-command steps random size))
      (lambda (commands)
        (model.shrink-trace prepared
          commands (.@ model shrink)))
      (lambda (commands)
        (+ (length commands) (apply + (map (lambda (command) (weight model command)) commands))))
      dependencies: (append (list source TraceGenerator command-type (.get model State)
        (.get model Result) (.get model Observation)) declared)
      generation: generation))
    ;; The bounded trace predicate is compiled against this model/declaration.
    ;; Capture now, outside the lazy slot expression, just as Map/products do;
    ;; later model or List metadata cannot silently retarget that predicate.
    (def own (source-guard (snapshot sampler []) sampler))
    (def stamps (sources))
    (def guard (lambda () (and (current? stamps) (own))))
    (set! result (.cc sampler .current?: guard .accept?: (lambda (commands)
      (and (list? commands) (<= (length commands) steps) (model.valid-trace? admission commands)))
      limits: (.o bind-these: #f steps: steps)))
    result))

;; Validate observed replies and snapshots at ONE comparison boundary. A declared
;; equality relation must return Boolean; an exception is an error, never a pass.
(def (trace-equal? descriptor (same? :- :procedure) expected actual (call :- :procedure))
  (def left (call validate descriptor expected)) (def right (call validate descriptor actual))
  (call same? left right))

;; Preflight the whole normalized command list before opening a fresh scoped
;; fixture. Compare initial state, then each reply/state exactly once; stop on
;; first divergence. Reports contain observations, never actual fixture owners.
(def (check-trace model (commands : :list) (with-system : :procedure)
                  same?: (same? : :procedure := equal?))
  ;; Record normalization consumes the admitted row, never a metadata-edited alias.
  (def owned (list-copy commands))
  (with-trace-model model TraceModel (sources retain! checked)
    ;; Prepare method wrappers once; the shared scope owns their declarations.
    (def (wrap action) (lambda arguments (apply checked action arguments)))
    (def normalized (checked validate (List (.get model Command)) owned))
    (def reference (checked prepare-model model identity wrap))
    ;; Generic lifetime admission precedes every raw fixture getter. This hook
    ;; is preparation only; its caller's existing source scope also covers run.
    (def (prepare-system system)
      (retain! (list system))
      (def state-type (checked (lambda () (.get system State))))
      (unless (object? state-type) (checked validate Type state-type))
      (retain! (list state-type))
      (def schema (checked TraceSystem state-type))
      (retain! (list schema))
      (set! system (checked validate schema system))
      (retain! (list system))
      (def step (checked (lambda () (.@ system step))))
      (def observe (checked (lambda () (.@ system observe))))
      (model.make-system (checked (lambda () (.get system initial)))
        (lambda (state command)
          (let-values (((next result) (checked step state command)))
            (values (checked validate state-type next) result))) (wrap observe)))
    ;; Fixture ownership spans admitted preparation AND execution, then restores
    ;; model authority before application cleanup. No metadata is read here.
    (def (with-fixture use)
      (checked with-system (lambda (system)
        (parameterize ((sources (sources))) (use system)))))
    (def execution (model.check-trace reference normalized with-fixture
      prepare-system: prepare-system
      same?: (wrap (lambda (phase left right)
        (trace-equal? (if (eq? phase 'result) (.get model Result) (.get model Observation)) same? left right checked)))))
    (.o bind-these: #f matched?: (model.trace-report-matched? execution) phase: (model.trace-report-phase execution)
      index: (model.trace-report-index execution)
      command: (and (model.trace-report-has-command? execution) (some (model.trace-report-command execution)))
      expected: (model.trace-report-expected execution) actual: (model.trace-report-actual execution))))

;; This is only the Boolean projection expected by check-property. Fresh-fixture
;; lifetime and exact step diagnostics remain in the existing callback/IO layer.
;; Bind only a valid callable request; constructing a property cannot postpone
;; a static fixture/equality error until after an unrelated generator has drawn.
(def (trace-property model (with-system : :procedure)
                     same?: (same? : :procedure := equal?)) => :procedure
  (lambda (commands) (.get (check-trace model commands with-system same?: same?) matched?)))
