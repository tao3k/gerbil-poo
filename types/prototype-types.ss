;;; Bounded rank-one prototype polymorphism and finite-candidate inference.
(import :std/error
        (only-in :std/list/list delete-duplicates/hash take drop map-in-order)
        (only-in ../support/base require-value)
        ../object
        ./relation
        (only-in ../mop/prototype Type validate)
        (only-in ./optional-validation call-with-current-catalogs)
        (prefix-in ./parameters positional.)
        (prefix-in ./function-signature signature.))

(export instantiate/checked infer-prototype/checked infer-prototype-calls/checked bound-parameters/checked with-bound-parameters/checked prototype-type specialize-prototype-type instantiate-prototype infer-prototype infer-prototype-calls bound-parameters)

;; An accepted finite assignment retains its own derived queries and normalized
;; layout. Private immutable transport prevents parallel lists from drifting apart.
(defstruct inference-solution (arguments queries expression ground) final: #t)
;; A bound descriptor carries its direct source revision. The private immutable
;; record is transport for ordinary metadata, not an arbitrary Type inclusion proof.
(defstruct type-binding ((descriptor :- object) (revision :- :fixnum)) final: #t)
;; Stamp each compiled Type before compiling the next one or reading parameter
;; getters. Later directory callbacks must not turn a revised Type into a fresh
;; binding baseline. Reuse the ordinary compiler and Gerbil's ordered map.
(def (compile-bindings (names : :list) (expressions : :list) (work : :procedure))
  (map-in-order (lambda (name expression)
    (def descriptor (compile-expression expression work))
    (cons name (make-type-binding descriptor (object-revision descriptor)))) names expressions))

;; Jointly check direct source revisions after ALL getters/consumers. This pure
;; fence invokes no getter or Type callback and charges the existing work quota.
;; Supported changes propagate through the established object revision protocol.
(def (check-binding-revisions (prototype :~ object?) (revision : :integer) (bound : :list) (work : :procedure))
  (unless (= revision (object-revision prototype))
    (refuse-type 'bounds "Bound parameter source changed"))
  (for-each (lambda (binding)
    (work)
    (def snapshot (cdr binding))
    (unless (= (object-revision (type-binding-descriptor snapshot)) (type-binding-revision snapshot))
      (refuse-type 'bounds "Bound type parameter changed" (car binding)))) bound))

;; Check the current parameter fields and direct descriptor revisions under one
;; quota. These snapshots do not certify transitive callback/Type behavior.
(def (check-bindings (prototype :~ object?) bound (variables : :list) (work : :procedure))
  (def revision (object-revision prototype))
  (bounded-type-data bound work)
  (unless (and (list? bound)
               (andmap (lambda (binding) (and (pair? binding) (symbol? (car binding)) (type-binding? (cdr binding)))) bound)
               (= (length bound) (length (delete-duplicates/hash (map car bound))))
               (not (ormap (lambda (binding) (or (eq? (car binding) '.parameters)
                                                (memq (car binding) variables))) bound)))
    (refuse-type 'malformed "Invalid bound parameter snapshot"))
  (for-each (lambda (binding)
    (def snapshot (cdr binding))
    (def descriptor (type-binding-descriptor snapshot))
    (validate Type descriptor)
    (unless (and (eq? (.ref prototype (car binding)) descriptor)
                 (= (object-revision descriptor) (type-binding-revision snapshot)))
      (refuse-type 'bounds "Bound type parameter changed" (car binding)))) bound)
  (check-binding-revisions prototype revision bound work)
  bound)

;; Enclose one consumer with the existing retained-binding admission and a
;; final callback-free revision fence. Parameter getters and constructors may
;; invalidate an earlier check; successful results escape only after ALL effects.
;; Original failures propagate before the success fence, without effect rollback.
;; Newly compiled bindings join that same final fence with their original stamps.
(def (with-checked-bindings (prototype :~ object?) bound (variables : :list) (work : :procedure) (consume : :procedure) (added : :list := []))
  (def revision (object-revision prototype))
  (def checked (check-bindings prototype bound variables work))
  (def result (consume checked))
  (check-binding-revisions prototype revision (if (null? added) checked (append checked added)) work)
  result)

;; Return copied bound names after rechecking the current receiver and Type
;; descriptors. The same check guards residual inference and final publication.
(def (bound-parameters (instance :~ object?) (budget 8192))
  (bound-parameters/checked instance (type-work budget)))

;; Internal publication checks consume the caller's existing request quota.
;; A fresh public inspection still owns its independent validated budget.
(def (bound-parameters/checked (instance :~ object?) (work : :procedure))
  (with-bound-parameters/checked instance work identity))

;; Compose a source consumer with the SAME binding admission. Its successful
;; result escapes only after a joint, callback-free revision/metadata check;
;; original consumer errors propagate without replacement or effect rollback.
(def (with-bound-parameters/checked (instance :~ object?) (work : :procedure) (consume : :procedure))
  (def revision (object-revision instance))
  (def original (.get instance bound-parameters))
  (def captured (capture-type-data original work))
  (def prototype (.get instance prototype))
  (with-checked-bindings prototype captured [] work
    (lambda (checked)
      (def result (consume (map car checked)))
      (unless (and (= revision (object-revision instance)) (equal? original captured))
        (refuse-type 'bounds "Bound parameter metadata changed"))
      result)))

;; Capture an immutable syntax snapshot before any specialization or computed
;; prototype field executes. Variable names are exactly existing .parameters;
;; bounds are pairs (Self Super), denoting Self <: Super as in the appendix.
(def (prototype-type (prototype :~ object?) variables expression bounds (budget 8192))
  (def work (type-work budget))
  (call-with-current-catalogs work
    (cut prepare-prototype-type prototype variables expression bounds work) #t))

;; Revalidate and snapshot public schema metadata for every inference/instance.
;; No mutable descriptor record is trusted as an enduring proof certificate.
(def (prepare-prototype-type (prototype :~ object?) variables expression bounds (work : :procedure) (bound []))
  (call-with-current-catalogs work (lambda ()
    ;; Own every finite syntax spine before parameter getters or Type admission
    ;; can run. Leaf descriptor identities/private binding stamps stay unchanged.
    (let ((variables (capture-type-data variables work)) (expression (capture-type-data expression work))
          (bounds (capture-type-data bounds work)) (bound (capture-type-data bound work)))
      (bounded-type-data variables work)
      (require-value variables list? (lambda () (refuse-type 'malformed "Type variables must be a list")))
      (with-checked-bindings prototype bound variables work
        (lambda (_checked)
          (type-expression `(Tuple ,@variables) variables work)
          (unless (and (andmap symbol? variables)
                       (not (ormap type-constructor? variables))
                       (= (length variables) (length (delete-duplicates/hash variables)))
                       (equal? variables (positional.parameters prototype)))
            (refuse-type 'malformed "Type variables must match unique prototype parameters" variables))
          (type-expression expression variables work)
          (bounded-type-data bounds work)
          (unless (and (list? bounds) (andmap (lambda (bound) (and (list? bound) (= (length bound) 2))) bounds))
            (refuse-type 'malformed "Subtype constraints need two expressions" bounds))
          (for-each (lambda (bound) (for-each (cut type-expression <> variables work) bound)) bounds)
          ;; Lazy fields close over the same owned inputs that admission checked.
          (.o bind-these: #f prototype: prototype variables: variables
              expression: expression bounds: bounds bound-parameters: bound)))))))

;; Compare the admitted schema order at the actual binding read. The existing
;; positional continuation then binds THAT owned snapshot, never a later getter
;; result. All explicit, prefix and inferred construction share this gate/quota.
;; Reordered/added/removed names refuse bounds before any receiver is returned.
(def (bind-type-parameters (scheme :~ object?) (added : :list) (work : :procedure))
  (def expected (.get scheme variables))
  (def prototype (.get scheme prototype))
  (def values (map (lambda (binding) (type-binding-descriptor (cdr binding))) added))
  (with-checked-bindings prototype (.get scheme bound-parameters) expected work
    (lambda (_checked)
      (positional.specialize/checked prototype values
        (lambda (names)
          (bounded-type-data names work)
          (unless (equal? expected names)
            (refuse-type 'bounds "Type parameter order changed before binding")))))
    added))

;; Bind a ground Type prefix through the existing persistent positional protocol.
;; Remaining expressions/bounds stay explicit residual obligations, not approvals.
;; A complete prefix checks all bounds before cloning; partial bounds are checked
;; by later complete instantiation/inference. Every syntax/copy/build shares work.
(def (specialize-prototype-type (schema :~ object?) arguments (budget 8192))
  (def work (type-work budget))
  (call-with-current-catalogs work (lambda ()
    (let (arguments (capture-type-data arguments work))
      (def scheme (prepare-prototype-type (.get schema prototype) (.get schema variables)
        (.get schema expression) (.get schema bounds) work (.get schema bound-parameters)))
      (unless (and (list? arguments) (<= (length arguments) (length (.get scheme variables))))
        (refuse-type 'malformed "Type prefix exceeds prototype parameters"))
      (for-each (cut type-expression <> [] work) arguments)
      (def count (length arguments))
      (when (= count (length (.get scheme variables))) (checked-substitution scheme arguments work))
      (def substitution (map cons (take (.get scheme variables) count) (map copy-type arguments)))
      (def expression (substitute-type (.get scheme expression) substitution work))
      (def bounds (map (lambda (bound) (map (cut substitute-type <> substitution work) bound)) (.get scheme bounds)))
      (def added (compile-bindings (take (.get scheme variables) count) arguments work))
      (def receiver (bind-type-parameters scheme added work))
      (prepare-prototype-type receiver (drop (.get scheme variables) count) expression bounds work
        (append (.get scheme bound-parameters) added)))) #t))

;; Validate ordered substitutions and all declared bounds before touching the
;; prototype. Rejection returns no partially specialized receiver or descriptor.
(def (checked-substitution (scheme :~ object?) arguments (work : :procedure))
  (bounded-type-data arguments work)
  (unless (and (list? arguments) (= (length arguments) (length (.get scheme variables))))
    (refuse-type 'malformed "Type substitution arity mismatch"))
  (for-each (lambda (term) (type-expression term [] work)) arguments)
  (let (substitution (map cons (.get scheme variables) (map copy-type arguments)))
    (let (ground (substitute-type (.get scheme expression) substitution work))
      (type-expression ground [] work)
      (normalize-type ground work))
    (unless (andmap
             (lambda (bound)
               (subtype/checked?
                 (substitute-type (car bound) substitution work)
                 (substitute-type (cadr bound) substitution work) work))
             (.get scheme bounds))
      (refuse-type 'bounds "Type substitution violates subtype constraint" arguments))
    substitution))

;; Use ordinary persistent positional specialization, with existing Type values
;; in parameter slots. The resulting receiver retains inherited/computed formulas;
;; its signature is the substituted existing Function/container descriptor.
(def (instantiate-prototype (scheme :~ object?) arguments (budget 8192))
  (def work (type-work budget))
  (call-with-current-catalogs work (cut instantiate/checked scheme arguments work) #t))

;; Internal assembly shares the inference quota through compilation and binding.
;; Metadata is an explicit caller-owned schema, not an authenticated proof token.
(def (instantiate/checked (scheme :~ object?) arguments (work : :procedure))
  (call-with-current-catalogs work (lambda ()
    (let (arguments (capture-type-data arguments work))
      (def prepared (prepare-prototype-type (.get scheme prototype) (.get scheme variables)
        (.get scheme expression) (.get scheme bounds) work (.get scheme bound-parameters)))
      (def substitution (checked-substitution prepared arguments work))
      (assemble-instance prepared arguments substitution
        (substitute-type (.get prepared expression) substitution work) work)))))

;; Only the private, fully searched solution can take this path. Recheck current
;; prototype parameters and bound descriptor revisions before any construction;
;; candidate syntax/ground/bounds were already admitted with this request's quota.
;; Copy ground/substitution independently so public report mutation cannot revise
;; the instance or share mutable syntax with another reported alternative.
(def (instantiate-solution (scheme :~ object?) (solution : inference-solution) (work : :procedure))
  ;; infer/checked owns this already captured schema. Refresh its live references,
  ;; rather than reparsing and cloning immutable syntax into another schema object.
  (def prototype (.get scheme prototype))
  (def variables (.get scheme variables))
  (check-bindings prototype (.get scheme bound-parameters) variables work)
  (unless (equal? variables (positional.parameters prototype))
    (refuse-type 'malformed "Type variables must match unique prototype parameters" variables))
  (def arguments (inference-solution-arguments solution))
  (def substitution (map cons variables (map copy-type arguments)))
  (assemble-instance scheme arguments substitution
    (copy-type (inference-solution-ground solution)) work))

;; Both explicit instantiation and accepted inference use the same compiler,
;; positional specialization and fresh direct-revision bindings. No new sharing
;; is introduced: intrinsic leaves retain library identity; composite Types stay fresh.
(def (assemble-instance (scheme :~ object?) (arguments : :list) (substitution : :list) expression (work : :procedure))
  (def descriptor (compile-expression expression work))
  (def revision (object-revision descriptor))
  (def added (compile-bindings (.get scheme variables) arguments work))
  (def bindings (append (.get scheme bound-parameters) added))
  (def receiver (bind-type-parameters scheme added work))
  ;; Argument compilation/binding must not invalidate the already compiled result.
  (unless (= revision (object-revision descriptor))
    (refuse-type 'bounds "Compiled result Type changed"))
  (.o bind-these: #f prototype: receiver descriptor: descriptor
      expression: expression substitution: substitution bound-parameters: bindings))

;; Exhaustively check a finite caller-supplied ground candidate universe. Queries
;; are (source target) constraints; either side may contain schema variables.
;; The shared budget counts visited assignments AND structural comparisons. Search
;; never chooses the first of several solutions or generalizes observed values.
;; Only a unique complete search instantiates the prototype; callbacks are not
;; executed during candidate enumeration, and an exhausted search raises.
(def (infer-prototype (scheme :~ object?) candidates queries (budget 8192))
  (def work (type-work budget))
  (call-with-current-catalogs work (cut infer-prototype/checked scheme candidates queries work) #t))

;; Internal declaration composition retains the same quota through publication.
;; The caller supplies the existing work closure, as in subtype/checked?.
(def (infer-prototype/checked (scheme :~ object?) candidates queries (work : :procedure))
  (call-with-current-catalogs work (lambda ()
    (let ((candidates (capture-type-data candidates work)) (queries (capture-type-data queries work)))
      (def captured (prepare-prototype-type (.get scheme prototype) (.get scheme variables)
        (.get scheme expression) (.get scheme bounds) work (.get scheme bound-parameters)))
      (infer/checked captured candidates queries work)))))

;; Admit the complete request-owned query batch without another copy. Both raw
;; and observed paths now capture their inputs before any source getter; Type
;; admission, complete search and report evidence retain those same finite rows.
(def (check-queries queries (variables : :list) (work : :procedure))
  (bounded-type-data queries work)
  (unless (and (list? queries) (andmap (lambda (query) (and (list? query) (= (length query) 2))) queries))
    (refuse-type 'malformed "Inference queries need actual/expected pairs"))
  (for-each (lambda (query) (for-each (cut type-expression <> variables work) query)) queries)
  queries)

;; The same finite solver accepts bounds on BOTH sides of a call constraint.
;; All callers pass one captured schema and one shared quota through construction.
(def (infer/checked (scheme :~ object?) candidates queries (work : :procedure) (derive #f) (queries-checked? #f))
  (let ()
    (bounded-type-data candidates work)
    (require-value candidates list? (lambda () (refuse-type 'malformed "Type candidates must be a list")))
    (type-expression `(Tuple ,@candidates) [] work)
    ;; Call projection already owns its copied constraints. Raw query inference
    ;; uses the same solver only after complete admission and request capture.
    (def captured-queries
      (if queries-checked? queries (check-queries queries (.get scheme variables) work)))
    (let ((solutions []) (domain (delete-duplicates/hash
                    (map-in-order (cut canonical-type <> work) candidates))))
      (let search ((variables (.get scheme variables)) (arguments []))
        (work)
        (if (pair? variables)
          (for-each (lambda (candidate) (search (cdr variables) (cons candidate arguments))) domain)
          (let* ((ordered (reverse arguments))
                 (substitution (map cons (.get scheme variables) ordered))
                 (derived captured-queries) (layout #f) (ground #f))
            (when (try
                    (begin
                      (set! ground (substitute-type (.get scheme expression) substitution work))
                      (type-expression ground [] work)
                      (set! layout (normalize-type ground work)))
                    (when derive (set! derived (derive layout)))
                    (andmap (lambda (bound)
                              (subtype/checked?
                                (substitute-type (car bound) substitution work)
                                (substitute-type (cadr bound) substitution work) work)) (append (.get scheme bounds) derived))
                    (catch (cause)
                      (if (and (type-refusal? cause) (eq? (type-refusal-kind cause) 'bounds)) #f (raise cause))))
              (set! solutions (cons (make-inference-solution ordered derived layout ground) solutions))))))
      (let* ((ordered (reverse solutions))
             (status (cond ((null? ordered) 'no-solution)
                           ((null? (cdr ordered)) 'unique) (else 'ambiguous)))
             (instance (and (eq? status 'unique) (instantiate-solution scheme (car ordered) work))))
        (.o bind-these: #f status: status
            solutions: (map inference-solution-arguments ordered) instance: instance
            alternatives: (map (lambda (solution)
              (.o bind-these: #f arguments: (inference-solution-arguments solution)
                queries: (inference-solution-queries solution) expression: (inference-solution-expression solution))) ordered)
            queries: (if (eq? status 'unique) (inference-solution-queries (car ordered)) captured-queries))))))

;; One observation is (field-path supplied-Type-arguments expected-output-Types).
;; #f outputs means no return obligation; () requires zero user values. Reuse the
;; runtime's first structural clause and keyword escapes, without invoking bodies,
;; defaults or Type validators. check-call has admitted every supplied Type before
;; any projection, so candidate visits only collect constraints. Inputs contribute
;; actual <: formal; expected outputs contribute formal <: expected, including
;; nested Function variance.
(def (call-constraints (scheme :~ object?) (observation : :list) (work : :procedure) (template #f) (candidate? #f))
  (def term (or template (function-expression (.get scheme expression) (car observation) work
                          (if candidate? 'bounds 'unsupported))))
  (def clauses (function-signatures term))
  (def arguments (cadr observation))
  (def selected (signature.select-signature clauses arguments))
  (unless selected (refuse-type 'bounds "No declared case accepts the supplied call shape" observation))
  (def constraints [])
  (signature.normalize-arguments selected arguments
    (ormap (lambda (clause) (pair? (.get clause keywords))) clauses)
    (lambda (formal actual)
      (work)
      ;; Escaped wire tokens may be positional only for a non-keyword candidate;
      ;; they are not ground Types. The preflight already checked every payload.
      (when (or (keyword? actual) (eq? actual #!key) (eq? actual #!rest))
        (refuse-type (if candidate? 'bounds 'unsupported)
          "Signature does not interpret the observed keyword call"))
      (set! constraints (cons (list (copy-type actual) (copy-type formal)) constraints))
      actual))
  (def expected (caddr observation))
  (when expected
    (unless (= (length expected) (length (.get selected outputs)))
      (refuse-type 'bounds "Expected output count differs from the selected case" observation))
    (for-each (lambda (formal actual)
      (work)
      (set! constraints (cons (list (copy-type formal) (copy-type actual)) constraints)))
      (.get selected outputs) expected))
  (reverse constraints))

;; Validate every observation before ANY projection, even for fixed signatures,
;; impossible earlier shapes and an empty universe. Reuse Gerbil keyword decoding; every supplied payload is a ground
;; Type, not a runtime value or a user callback to execute during inference.
(def (check-call observation (work : :procedure))
  (unless (and (list? observation) (= (length observation) 3) (list? (car observation))
               (andmap symbol? (car observation)) (list? (cadr observation))
               (or (not (caddr observation)) (list? (caddr observation))))
    (refuse-type 'malformed "Call observation needs path, arguments and optional outputs" observation))
  (def row (signature.decode-arguments (cadr observation) #t))
  (unless row (refuse-type 'malformed "Malformed observed keyword argument row"))
  (for-each (cut type-expression <> [] work) (append (car row) (map cdr (cdr row))))
  (when (caddr observation) (for-each (cut type-expression <> [] work) (caddr observation))))

;; Jointly infer one shared assignment. Known shapes reuse precollected queries;
;; dependent kinds/row layouts project only AFTER complete candidate substitution
;; and recursive admission. Each accepted alternative retains its own evidence.
;; Bounds failures reject candidates; malformed/unsupported syntax and exhaustion
;; remain whole-request errors. No builder or Type validator runs during search.
(def (infer-prototype-calls (scheme :~ object?) candidates observations (budget 8192))
  (def work (type-work budget))
  (call-with-current-catalogs work (cut infer-prototype-calls/checked scheme candidates observations work) #t))

;; The unified declaration driver supplies one counter for sibling projection,
;; exhaustive inference, binding and the final guarded signature admission.
(def (infer-prototype-calls/checked (scheme :~ object?) candidates observations (work : :procedure))
  (call-with-current-catalogs work (lambda ()
    (let ((candidates (capture-type-data candidates work)) (calls (capture-type-data observations work)))
      (def captured (prepare-prototype-type (.get scheme prototype) (.get scheme variables)
        (.get scheme expression) (.get scheme bounds) work (.get scheme bound-parameters)))
      (unless (list? calls) (refuse-type 'malformed "Call observations must form a list"))
      (for-each (cut check-call <> work) calls)
      (def templates (map-in-order (lambda (call)
        (def term (function-template (.get captured expression) (car call) (.get captured variables) work))
        (and term (call-constraints captured call work term))) calls))
      (def dependent? (ormap not templates))
      (def constraints (if dependent? [] (apply append templates)))
      ;; One candidate layout owns every sibling call. Known templates retain their
      ;; original order among newly projected queries; no per-method solving occurs.
      (def derive (and dependent? (lambda (layout)
        (def ground (.o bind-these: #f expression: layout))
        (apply append (map-in-order (lambda (call known)
          (or known (call-constraints ground call work #f #t))) calls templates)))))
      (def report (infer/checked captured candidates constraints work derive #t))
      (.cc report calls: calls)))))
