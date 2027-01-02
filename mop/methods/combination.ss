;;; Appendix B & LTUO Ch. 9 method combination; executable counterpart of Object.MethodCombination.
(import :std/iter
        (only-in :std/list/list foldr)
        (only-in ../../support/base require-value)
        ../../object
        (only-in ../prototype define-type Type. element?)
        ../../support/option)

(export ForwardContribution ForwardContribution. forward-primary forward-before forward-after forward-around
        forward-contribution? forward-effective inner-chain SimulaBody SimulaBody. simula-body simula-body? simula-effective
        Contribution Contribution. contribution primary before after around item
        contribution-qualifier contribution-body qualified-contribution?
        standard-contribution? simple-contribution? simple-contribution-for?
        partition-standard partition-simple run-side-list prepare-chain prepare-standard-core
        effective simple-effective
        prepare-standard prepare-standard/live prepare-simple prepare-simple-items prepare-forwarding prepare-inner prepare-simula compile-simula bind-simula compile-simula-context
        SimplePolicy. sum product progn-policy collect append-policy all-policy any-policy last-policy maximum minimum)

;; Public extensible qualifier descriptor; each body follows its qualifier's calling
;; convention. Primary/around receive a zero-argument next thunk followed by args;
;; before/after/item receive only args. No method body runs during registration.
(define-type (Contribution @ Type.)
  .element?: (lambda (value) (and (object? value) (.has? value .type)
    (eq? (.@ value .type) @) (.has? value qualifier) (.has? value body)
    (procedure? (.@ value body)))))
;; Contribution prototype; registration validates the admitted qualifier set.
(define-type (Contribution. @ [] qualifier body) .type: Contribution)
;; Evidence stores only a revision and symbol, never its weak key or body closure.
(defstruct contribution-evidence ((revision :- :integer) (qualifier :- :symbol)) final: #t)
;; Default constructor/Type revisions identify the known constant-slot protocol.
(def contribution-constructor-revision (object-revision Contribution.))
;; Type protocol edits disable evidence reuse and retain current Type validation.
(def contribution-type-revision (object-revision Contribution))
;; Weak keys let discarded contribution graphs and callback cycles be collected.
(def contribution-evidence-table
  (make-hash-table-eq weak-keys: #t lock: (make-mutex 'contribution-evidence-table)))
;; Reuse only constructor evidence with an unchanged Type and receiver revision.
;; Grouping and bodies are still evaluated by the ordinary current interpreter.
(def (registered-contribution value) => (Maybe contribution-evidence)
  (and (= (object-revision Contribution) contribution-type-revision)
    (let (evidence (hash-get contribution-evidence-table value))
      (and (contribution-evidence? evidence)
           (using (evidence :- contribution-evidence)
             (and (= evidence.revision (object-revision value)) evidence))))))
;; Construct a checked body and constant qualifier using the current POO prototype.
;; Record evidence for symbolic qualifiers under the default constructor/Type;
;; custom prototypes and later mutations use the same current validation protocol.
(def (contribution qualifier body)
  (require-value body procedure? (lambda () (error "method body must be a procedure")))
  (using (body :- :procedure)
    (def value (.cc Contribution. qualifier: qualifier body: body))
    (when (and (= (object-revision Contribution.) contribution-constructor-revision)
               (= (object-revision Contribution) contribution-type-revision)
               (symbol? qualifier))
      (hash-put! contribution-evidence-table value
        (make-contribution-evidence (object-revision value) qualifier)))
    value))
;; Primary method: next retains this invocation's original complete argument row.
(def (primary body) (contribution 'primary body))
;; Before side method: no next; execution follows most-specific-first order.
(def (before body) (contribution 'before body))
;; After side method: no next; execution reverses the selected precedence order.
(def (after body) (contribution 'after body))
;; Around method wraps the whole effective computation and may skip/call next.
(def (around body) (contribution 'around body))
;; Simple method item: no next, one item result for the selected reduction policy.
(def (item body) (contribution 'item body))
;; Fast qualifier/body accessors using inline-cached slot access (zero mutex lock).
(def (contribution-qualifier method)
  (.@ method qualifier))
(def (contribution-body method) => :procedure
  (def body (.@ method body))
  (unless (procedure? body) (error "method body must be a procedure"))
  (using (body :- :procedure) body))
;; Admit any Contribution carrying a symbolic qualifier (for user-defined combinations).
(def (qualified-contribution? value) => :boolean
  (def evidence (registered-contribution value))
  (if evidence #t
    (if (and (element? Contribution value) (symbol? (.@ value qualifier))) #t #f)))
;; Standard registration admits only the four Appendix B standard qualifiers.
(def (standard-contribution? value) => :boolean
  (def evidence (registered-contribution value))
  (if evidence
    (using (evidence :- contribution-evidence)
      (if (memq (contribution-evidence-qualifier evidence) '(primary before after around)) #t #f))
    (if (and (element? Contribution value) (memq (.@ value qualifier) '(primary before after around))) #t #f)))
;; Simple registration admits items and around wrappers; side/primary groups differ.
(def (simple-contribution? value) => :boolean
  (def evidence (registered-contribution value))
  (if evidence
    (using (evidence :- contribution-evidence)
      (if (memq (contribution-evidence-qualifier evidence) '(item around)) #t #f))
    (if (and (element? Contribution value) (memq (.@ value qualifier) '(item around))) #t #f)))
;; Parameterized simple admission supporting named LTUO/CLOS qualifiers (e.g. '+, 'list, 'item).
(def (simple-contribution-for? (qualifier : :symbol) value) => :boolean
  (def evidence (registered-contribution value))
  (if evidence
    (using (evidence :- contribution-evidence)
      (let (q (contribution-evidence-qualifier evidence))
        (or (eq? q qualifier) (eq? q 'around))))
    (if (and (element? Contribution value)
             (let (q (.@ value qualifier))
               (or (eq? q qualifier) (eq? q 'around))))
      #t #f)))

;; Single-pass partition for standard/forwarding qualifiers in resolved C4 order.
;; Returns (values around before primary after-reversed), eliminating 3 extra list
;; scans and the separate reversal of after methods.
(def (partition-standard (contributions : :list))
  (let loop ((rest contributions) (around []) (before []) (primary []) (after []))
    (if (null? rest)
      (values (reverse! around) (reverse! before) (reverse! primary) after)
      (let* ((method (car rest))
             (q (contribution-qualifier method)))
        (case q
          ((around)  (loop (cdr rest) (cons (.@ method body) around) before primary after))
          ((before)  (loop (cdr rest) around (cons (.@ method body) before) primary after))
          ((primary) (loop (cdr rest) around before (cons (.@ method body) primary) after))
          ((after)   (loop (cdr rest) around before primary (cons (.@ method body) after)))
          (else      (loop (cdr rest) around before primary after)))))))

;; Single-pass partition for simple combinations (around + item/named qualifier).
(def (partition-simple (contributions : :list) (qualifier : :symbol := 'item))
  (let loop ((rest contributions) (around []) (items []))
    (if (null? rest)
      (values (reverse! around) (reverse! items))
      (let* ((method (car rest))
             (q (contribution-qualifier method)))
        (cond
          ((eq? q qualifier) (loop (cdr rest) around (cons (.@ method body) items)))
          ((eq? q 'around)   (loop (cdr rest) (cons (.@ method body) around) items))
          (else              (loop (cdr rest) around items)))))))

;; Zero-closure side-method loop: applies each callback to the shared argument row.
(def (run-side-list (methods : :list) (args : :list)) => :void
  (let loop ((rest methods))
    (unless (null? rest)
      (apply (car rest) args)
      (loop (cdr rest))))
  (void))

;; Compose next-method thunks through a right fold. Every next uses the SAME args;
;; exceptions stop the suffix and no ambient receiver is substituted.
(def (call-chain (methods : :list) (exhausted : :procedure) (args : :list))
  (if (null? methods)
    (exhausted args)
    ((foldr (lambda (method next) (lambda () (apply method next args)))
            (lambda () (exhausted args)) methods))))

;; Single-qualifier extraction used as live re-read fallback when a running
;; around/before/primary method mutates a contribution object mid-invocation.
(def (group-qualifier (contributions : :list) (qualifier : :symbol))
  (let loop ((rest contributions) (acc []))
    (if (null? rest)
      (reverse! acc)
      (let ((method (car rest)))
        (if (eq? (.@ method qualifier) qualifier)
          (loop (cdr rest) (cons (.@ method body) acc))
          (loop (cdr rest) acc))))))

;; Snapshot and verify object revisions of a contribution list (zero mutex).
(def (snapshot-revisions (contributions : :list))
  (let loop ((rest contributions) (acc []))
    (if (null? rest)
      (reverse! acc)
      (let ((m (car rest)))
        (loop (cdr rest) (cons (if (object? m) (object-revision m) #f) acc))))))

(def (revisions-unchanged? (contributions : :list) (revs : :list)) => :boolean
  (let loop ((cs contributions) (rs revs))
    (cond
      ((null? cs) (null? rs))
      ((null? rs) #f)
      (else
       (let ((m (car cs)) (r (car rs)))
         (and (or (not r) (and (object? m) (fx= (object-revision m) r)))
              (loop (cdr cs) (cdr rs))))))))

;; Standard effective method: around -> before -> primary -> reversed after.
;; Uses a single qualifier pass on the unmutated fast path and re-groups live
;; phases if an around/before/primary body edits a contribution mid-invocation.
;; Missing primary invokes on-missing; any raised failure stops subsequent effects.
(def (effective (contributions : :list) (args : :list) (on-missing : :procedure))
  (defvalues (around before primary after) (partition-standard contributions))
  (if (and (null? around) (null? before))
    (if (null? after)
      (call-chain primary on-missing args)
      (let ((revs (snapshot-revisions contributions)))
        (call/values (lambda () (call-chain primary on-missing args))
          (lambda results
            (def live-after (if (revisions-unchanged? contributions revs)
                              after
                              (reverse! (group-qualifier contributions 'after))))
            (run-side-list live-after args)
            (apply values results)))))
    (let ((revs (snapshot-revisions contributions)))
      (call-chain around
        (lambda (current)
          (def live-before (if (or (null? around) (revisions-unchanged? contributions revs))
                             before
                             (group-qualifier contributions 'before)))
          (unless (null? live-before) (run-side-list live-before current))
          (def mutated-pre? (not (revisions-unchanged? contributions revs)))
          (def live-primary (if mutated-pre? (group-qualifier contributions 'primary) primary))
          (if (and (null? after) (not mutated-pre?))
            (let ((pre-primary-revs (snapshot-revisions contributions)))
              (call/values (lambda () (call-chain live-primary on-missing current))
                (lambda results
                  (unless (revisions-unchanged? contributions pre-primary-revs)
                    (let ((late-after (reverse! (group-qualifier contributions 'after))))
                      (unless (null? late-after) (run-side-list late-after current))))
                  (apply values results))))
            (call/values (lambda () (call-chain live-primary on-missing current))
              (lambda results
                (def live-after (if (revisions-unchanged? contributions revs)
                                  after
                                  (reverse! (group-qualifier contributions 'after))))
                (unless (null? live-after) (run-side-list live-after current))
                (apply values results)))))
        args))))

;; Shared sentinel for policies that never short-circuit; lets prepare-simple-items
;; eliminate per-item stop checks and boolean admission overhead on the hot path.
(def (%never-stop _) #f)

;; Open simple-reduction protocol matching Lean SimplePolicy: item/accumulator/
;; result may differ. stop is tested only AFTER the first item; empty has no method.
;; Optional order ('most-specific-first | 'most-specific-last), qualifier (default 'item),
;; and identity-with-one-argument? match LTUO Ch. 9 & CLOS short-form semantics.
(define-type (SimplePolicy. @ [] stop empty first step finish)
  order: 'most-specific-first
  qualifier: 'item
  identity-with-one-argument?: #f)

(def (policy-order (policy : object) (override #f)) => :symbol
  (def ord (or override (if (.has? policy order) (.@ policy order) 'most-specific-first)))
  (unless (memq ord '(most-specific-first most-specific-last))
    (error "simple policy order must be most-specific-first or most-specific-last" ord))
  (using (ord :- :symbol) ord))

(def (policy-qualifier (policy : object) (override #f)) => :symbol
  (def q (or override (if (.has? policy qualifier) (.@ policy qualifier) 'item)))
  (unless (symbol? q) (error "simple policy qualifier must be a symbol" q))
  (using (q :- :symbol) q))

(def (policy-identity-one? (policy : object) (override #f)) => :boolean
  (def flag (if (boolean? override) override
              (and (.has? policy identity-with-one-argument?)
                   (.@ policy identity-with-one-argument?))))
  (if flag #t #f))

;; Fold methods in policy order with exact short-circuiting of the suffix.
;; Around methods enclose the complete reduction. If an around body mutates a
;; contribution mid-invocation, item methods are re-grouped live.
(def (simple-effective (policy : object) (contributions : :list) (args : :list))
  (def stop (.@ policy stop))
  (def first (.@ policy first))
  (def step (.@ policy step))
  (def finish (.@ policy finish))
  (def ord (policy-order policy #f))
  (def qual (policy-qualifier policy #f))
  (def id-one? (policy-identity-one? policy #f))
  (defvalues (around raw-items) (partition-simple contributions qual))
  (def (run-items items current)
    (def methods (if (eq? ord 'most-specific-last) (reverse items) items))
    (cond
      ((null? methods) (finish (.@ policy empty)))
      ((and id-one? (null? (cdr methods)))
       (apply (car methods) current))
      ((eq? stop %never-stop)
       (finish
         (let loop ((acc (first (apply (car methods) current))) (rest (cdr methods)))
           (if (null? rest) acc
             (loop (step (apply (car rest) current) acc) (cdr rest))))))
      (else
       (finish
         (let loop ((acc (first (apply (car methods) current))) (rest (cdr methods)))
           (if (null? rest) acc
             (let (done (stop acc))
               (unless (boolean? done) (error "simple stop must be Boolean"))
               (if done acc (loop (step (apply (car rest) current) acc) (cdr rest))))))))))
  (if (null? around)
    (run-items raw-items args)
    (let ((revs (snapshot-revisions contributions)))
      (call-chain around
        (lambda (current)
          (def live-items (if (revisions-unchanged? contributions revs)
                            raw-items
                            (group-qualifier contributions qual)))
          (run-items live-items current))
        args))))

;; Sum all items in selected order; empty sum is zero.
(def sum (.cc SimplePolicy. stop: %never-stop empty: 0 first: identity
              step: (lambda (value acc) (+ acc value)) finish: identity))
;; Multiply all items in selected order (LTUO Ch. 9 *); empty product is one.
(def product (.cc SimplePolicy. stop: %never-stop empty: 1 first: identity
                  step: (lambda (value acc) (* acc value)) finish: identity))
;; Sequential execution returning the last item's value, or #f when empty (LTUO Ch. 9 progn).
(def progn-policy (.cc SimplePolicy. stop: %never-stop empty: #f first: identity
                       step: (lambda (value _) value) finish: identity))
;; Collect in selected order, cons in the loop and reverse once at the boundary.
(def collect (.cc SimplePolicy. stop: %never-stop empty: [] first: list step: cons finish: reverse))
;; Persistent O(n) chunk concatenation, matching Lean append (not destructive CLOS nconc).
;; Accumulates chunks in reverse and flattens right-to-left once so each prefix chunk is copied once.
(def (flatten-reversed-chunks (chunks : :list))
  (if (null? chunks) []
    (let loop ((rest (cdr chunks)) (acc (car chunks)))
      (if (null? rest) acc
        (loop (cdr rest) (append (car rest) acc))))))
(def append-policy (.cc SimplePolicy. stop: %never-stop empty: [] first: list
                        step: cons finish: flatten-reversed-chunks))
;; Require Boolean item values for the two Boolean policies, even when a caller
;; chooses a wider output Type. Truthy arbitrary data must not short-circuit approval.
(def (boolean-value value)
  (unless (boolean? value) (error "simple Boolean item required"))
  value)
;; Boolean conjunction; false stops later item bodies. Empty group is true.
(def all-policy (.cc SimplePolicy. stop: not empty: #t first: boolean-value
                     step: (lambda (value acc) (and acc (boolean-value value))) finish: identity))
;; Boolean disjunction; true stops later item bodies. Empty group is false.
(def any-policy (.cc SimplePolicy. stop: identity empty: #f first: boolean-value
                     step: (lambda (value acc) (or acc (boolean-value value))) finish: identity))
;; Execute every item and distinguish no result from a legitimate false result.
(def last-policy (.cc SimplePolicy. stop: %never-stop empty: #f first: (lambda (value) (some value))
                      step: (lambda (value _) (some value)) finish: identity))
;; Optional maximum; empty has no invented extremum, negative values are preserved.
(def maximum (.cc SimplePolicy. stop: %never-stop empty: #f first: (lambda (value) (some value))
                  step: (lambda (value acc) (some (max (some-value acc) value))) finish: identity))
;; Optional minimum with the same explicit empty-result convention.
(def minimum (.cc SimplePolicy. stop: %never-stop empty: #f first: (lambda (value) (some value))
                  step: (lambda (value acc) (some (min (some-value acc) value))) finish: identity))

;; Forwarding has a distinct carrier: next accepts #f (retain payload) or
;; (some payload), including (some #f). Dispatch arguments cannot be replaced.
(define-type (ForwardContribution @ Type.)
  .element?: (lambda (value) (and (object? value) (.has? value .type)
    (eq? (.@ value .type) @) (.has? value qualifier) (.has? value body)
    (procedure? (.@ value body)))))
;; Extensible forwarding descriptor using the same qualifier grouping protocol.
(define-type (ForwardContribution. @ [] qualifier body) .type: ForwardContribution)
;; Validate and construct a forwarding body; no body executes at registration.
(def (forward-contribution (qualifier : :symbol) body)
  (require-value body procedure? (lambda () (error "forward method must be a procedure")))
  (using (body :- :procedure)
    (.cc ForwardContribution. qualifier: qualifier body: body)))
;; Forward primary receives (next dispatch payload); next preserves dispatch.
(def (forward-primary body) (forward-contribution 'primary body))
;; Forward before observes the inner combination's current dispatch/payload pair.
(def (forward-before body) (forward-contribution 'before body))
;; Forward after observes that same pair, not a primary's replacement payload.
(def (forward-after body) (forward-contribution 'after body))
;; Forward around may replace payload for the complete inner combination.
(def (forward-around body) (forward-contribution 'around body))
;; Admit only correctly typed standard forwarding qualifiers without invoking them.
(def (forward-contribution? value) => :boolean
  (if (and (element? ForwardContribution value)
           (memq (.@ value qualifier) '(primary before after around)))
    #t #f))
;; Fold forwarding continuations over one fixed dispatch value. Every replacement
;; is validated before the next body, retaining #f and some #f as distinct cases.
;; A replacement cannot trigger another candidate lookup or change dispatch axes.
(def (call-forward-chain (methods : :list) (exhausted : :procedure) dispatch payload (validate-payload : :procedure))
  (if (null? methods)
    (exhausted (list dispatch payload))
    ((foldr (lambda (method next)
       (lambda (current)
         (method (lambda (replacement)
           (unless (or (not replacement) (some? replacement)) (error "expected optional forwarded payload"))
           (next (if replacement (validate-payload (some-value replacement)) current))) dispatch current)))
       (lambda (current) (exhausted (list dispatch current))) methods) payload)))
;; Standard forwarding order. Around changes reach before/primary/after; primary
;; changes affect only the remaining primary suffix. Raised failures stop effects.
(def (forward-effective (contributions : :list) (args : :list) (on-missing : :procedure) (validate-payload : :procedure))
  (def dispatch (car args))
  (defvalues (around before primary after) (partition-standard contributions))
  (if (and (null? around) (null? before) (null? after))
    (call-forward-chain primary on-missing dispatch (cadr args) validate-payload)
    (let ((revs (snapshot-revisions contributions)))
      (call-forward-chain around
        (lambda (current)
          (def live-before (if (or (null? around) (revisions-unchanged? contributions revs))
                             before
                             (group-qualifier contributions 'before)))
          (unless (null? live-before) (run-side-list live-before current))
          (def live-primary (if (revisions-unchanged? contributions revs)
                              primary
                              (group-qualifier contributions 'primary)))
          (call/values (lambda () (call-forward-chain live-primary on-missing
                         (car current) (cadr current) validate-payload))
            (lambda results
              (def live-after (if (revisions-unchanged? contributions revs)
                                after
                                (reverse! (group-qualifier contributions 'after))))
              (unless (null? live-after) (run-side-list live-after current))
              (apply values results))))
        dispatch (cadr args) validate-payload))))
;; BETA control: reverse resolved C4 methods, then reuse original-args next thunks.
;; A superclass omitting inner stops descendants; missing descendants use terminal.
(def (inner-chain (methods : :list) (args : :list) (terminal : :procedure)) (call-chain (reverse methods) terminal args))
;; Simula body Type keeps prefix/suffix callbacks as extensible POO data.
(define-type (SimulaBody @ Type.)
  .element?: (lambda (value) (and (object? value) (.has? value .type)
    (eq? (.@ value .type) @) (.has? value prefix-part) (.has? value suffix-part)
    (procedure? (.@ value prefix-part)) (procedure? (.@ value suffix-part)))))
;; Prefix/suffix representation corresponds directly to Lean SimulaBody fields.
(define-type (SimulaBody. @ [] prefix-part suffix-part) .type: SimulaBody)
;; Construct a validated body; prefix/suffix receive only the original arguments.
(def (simula-body prefix suffix)
  (require-value prefix procedure? (lambda () (error "Simula parts must be procedures")))
  (require-value suffix procedure? (lambda () (error "Simula parts must be procedures")))
  (using ((prefix :- :procedure) (suffix :- :procedure))
    (.cc SimulaBody. prefix-part: prefix suffix-part: suffix)))
;; Carrier admission for Simula generics; validation does not execute either part.
(def (simula-body? body) => :boolean (if (element? SimulaBody body) #t #f))
;; Automatic inner: general-first prefixes, specific-first suffixes. Any exception
;; stops the suffix; this is sequencing, not unwind-protect or effect rollback.
(def (simula-effective (methods : :list) (args : :list)) => :void
  (for-each (lambda (body) (apply (.@ body prefix-part) args)) (reverse methods))
  (for-each (lambda (body) (apply (.@ body suffix-part) args)) methods)
  (void))

;; Compile the next-method skeleton once. Invocation supplies fresh arguments;
;; each next thunk still permits zero, one or repeated calls with that SAME row.
(def (prepare-chain (methods : :list) (exhausted : :procedure)) => :procedure
  (if (null? methods)
    exhausted
    (foldr (lambda (method next)
      (lambda (args) (apply method (lambda () (next args)) args))) exhausted methods)))

;; Specialize away empty before/after layers so primary-only and before-only
;; chains pay zero call/values and zero side-loop overhead while preserving exact
;; multiple-value return semantics.
(def (prepare-standard-core (before : :list) (primary : :procedure) (after : :list)) => :procedure
  (cond
    ((and (null? before) (null? after)) primary)
    ((null? after)
     (lambda (args)
       (run-side-list before args)
       (primary args)))
    ((null? before)
     (lambda (args)
       (call/values (lambda () (primary args))
         (lambda results
           (run-side-list after args)
           (apply values results)))))
    (else
     (lambda (args)
       (run-side-list before args)
       (call/values (lambda () (primary args))
         (lambda results
           (run-side-list after args)
           (apply values results)))))))

;; Prepare the standard qualifier groups and continuation skeleton without running
;; bodies. Current invocation arguments reach every before/primary/after/around.
(def (prepare-standard (contributions : :list) (on-missing : :procedure)) => :procedure
  (defvalues (around before primary after) (partition-standard contributions))
  (def core (prepare-standard-core before (prepare-chain primary on-missing) after))
  (prepare-chain around core))

;; Prepare standard combination with optional live mid-invocation revision checks
;; (used by live .defgeneric combiners so a before/around body editing a contribution
;; is observed immediately without penalizing the unmutated fast path).
(def (prepare-standard/live (contributions : :list) (on-missing : :procedure)
                            (elems :- :vector) (revs :- :vector)) => :procedure
  (defvalues (around before primary after) (partition-standard contributions))
  (def (unchanged?)
    (def len (vector-length elems))
    (let loop ((i 0))
      (or (fx= i len)
          (let ((r (vector-ref revs i)))
            (and (or (not r) (fx= (object-revision (vector-ref elems i)) r))
                 (loop (fx+ i 1)))))))
  (def primary-chain (prepare-chain primary on-missing))
  (cond
    ((and (null? around) (null? before) (null? after)) primary-chain)
    ((and (null? around) (null? after))
     (lambda (args)
       (run-side-list before args)
       (if (unchanged?)
         (primary-chain args)
         (call-chain (group-qualifier contributions 'primary) on-missing args))))
    (else
     (def core
       (if (null? before)
         (lambda (args)
           (def live-primary (if (or (null? around) (unchanged?))
                               primary-chain
                               (prepare-chain (group-qualifier contributions 'primary) on-missing)))
           (call/values (lambda () (live-primary args))
             (lambda results
               (def live-after (if (unchanged?) after (reverse! (group-qualifier contributions 'after))))
               (unless (null? live-after) (run-side-list live-after args))
               (apply values results))))
         (lambda (args)
           (def live-before (if (or (null? around) (unchanged?))
                              before
                              (group-qualifier contributions 'before)))
           (unless (null? live-before) (run-side-list live-before args))
           (def mutated-pre? (not (unchanged?)))
           (def live-primary (if mutated-pre?
                               (prepare-chain (group-qualifier contributions 'primary) on-missing)
                               primary-chain))
           (if (and (null? after) (not mutated-pre?))
             (live-primary args)
             (call/values (lambda () (live-primary args))
               (lambda results
                 (def live-after (if (unchanged?) after (reverse! (group-qualifier contributions 'after))))
                 (unless (null? live-after) (run-side-list live-after args))
                 (apply values results)))))))
     (prepare-chain around core))))

;; Prepare the already resolved homogeneous item group (Lean SimpleMethods.items).
;; Methods keep their argument row and selected order; no body or empty result
;; runs here. Callers own item-only admission. General qualifiers use prepare-simple.
;; Specializes never-stop, identity-finish, empty, and single-item paths while
;; preserving exact first/stop/step/finish semantics and lazy empty evaluation.
(def (prepare-simple-items (policy : object) (items : :list)
                           order: (order #f)
                           identity-with-one-argument?: (id-one? #f)) => :procedure
  (def stop (.@ policy stop))
  (def first (.@ policy first))
  (def step (.@ policy step))
  (def finish (.@ policy finish))
  (def ord (policy-order policy order))
  (def one-arg-id? (policy-identity-one? policy id-one?))
  (def ordered (if (eq? ord 'most-specific-last) (reverse items) items))
  (cond
    ((null? ordered)
     (if (eq? finish identity)
       (lambda (_) (.@ policy empty))
       (lambda (_) (finish (.@ policy empty)))))
    ((and one-arg-id? (null? (cdr ordered)))
     (let (sole (car ordered))
       (lambda (args) (apply sole args))))
    ((null? (cdr ordered))
     (let (sole (car ordered))
       (cond
         ((and (eq? first identity) (eq? finish identity))
          (lambda (args) (apply sole args)))
         ((eq? finish identity)
          (lambda (args) (first (apply sole args))))
         (else
          (lambda (args) (finish (first (apply sole args))))))))
    ((eq? stop %never-stop)
     (let ((head (car ordered)) (tail (cdr ordered)))
       (if (eq? finish identity)
         (lambda (args)
           (let loop ((acc (first (apply head args))) (rest tail))
             (if (null? rest) acc
               (loop (step (apply (car rest) args) acc) (cdr rest)))))
         (lambda (args)
           (finish
             (let loop ((acc (first (apply head args))) (rest tail))
               (if (null? rest) acc
                 (loop (step (apply (car rest) args) acc) (cdr rest)))))))))
    (else
     (let ((head (car ordered)) (tail (cdr ordered)))
       (if (eq? finish identity)
         (lambda (args)
           (let loop ((acc (first (apply head args))) (rest tail))
             (if (null? rest) acc
               (let (done (stop acc))
                 (unless (boolean? done) (error "simple stop must be Boolean"))
                 (if done acc (loop (step (apply (car rest) args) acc) (cdr rest)))))))
         (lambda (args)
           (finish
             (let loop ((acc (first (apply head args))) (rest tail))
               (if (null? rest) acc
                 (let (done (stop acc))
                   (unless (boolean? done) (error "simple stop must be Boolean"))
                   (if done acc (loop (step (apply (car rest) args) acc) (cdr rest)))))))))))))

;; Resolve extensible qualifiers once, then use the SAME homogeneous item loop.
;; Around wrappers retain next/argument semantics and may skip the whole reduction.
(def (prepare-simple (policy : object) (contributions : :list)
                     order: (order #f)
                     qualifier: (qualifier #f)
                     identity-with-one-argument?: (id-one? #f)) => :procedure
  (def qual (policy-qualifier policy qualifier))
  (defvalues (around raw-items) (partition-simple contributions qual))
  (def items (prepare-simple-items policy raw-items
               order: order identity-with-one-argument?: id-one?))
  (prepare-chain around items))

;; Compile forwarding continuations while keeping dispatch and current payload
;; as invocation parameters. Every explicit replacement retains Type validation.
(def (prepare-forward-chain (methods : :list) (exhausted : :procedure) (validate-payload : :procedure)) => :procedure
  (if (null? methods)
    exhausted
    (foldr (lambda (method next)
      (lambda (args)
        (def dispatch (car args))
        (def payload (cadr args))
        (method (lambda (replacement)
          (unless (or (not replacement) (some? replacement)) (error "expected optional forwarded payload"))
          (next (if replacement (list dispatch (validate-payload (some-value replacement))) args)))
          dispatch payload))) exhausted methods)))

;; Prepare forwarding groups once; after observes the around-enriched entry row,
;; while primary replacements affect only their remaining primary continuation.
(def (prepare-forwarding (contributions : :list) (on-missing : :procedure) (validate-payload : :procedure)) => :procedure
  (defvalues (around before primary after) (partition-standard contributions))
  (def core (prepare-standard-core before (prepare-forward-chain primary on-missing validate-payload) after))
  (prepare-forward-chain around core validate-payload))

;; Reverse C4 only during preparation; superclass-controlled inner still receives
;; fresh arguments and may omit or repeat the descendant continuation.
(def (prepare-inner (methods : :list) (terminal : :procedure)) => :procedure
  (prepare-chain (reverse methods) terminal))

;; Extract Simula prefix/suffix callbacks once rather than doing POO slot
;; lookups and reversal on every invocation. Prefix failure still stops suffixes.
(def (prepare-simula (methods : :list)) => :procedure
  (def prefixes (map (cut .@ <> prefix-part) (reverse methods)))
  (def suffixes (map (cut .@ <> suffix-part) methods))
  (lambda (args)
    (run-side-list prefixes args)
    (run-side-list suffixes args)
    (void)))

;; Compile Simula callbacks into a single argument-row execution chain. Both folds
;; run only at preparation: general-first prefixes precede specific-first suffixes.
;; Each step captures its callback once and tail-calls the next step after success;
;; current args and exceptions flow unchanged, with no per-call traversal closure.
(def (compile-simula (methods : :list)) => :procedure
  (def suffix (foldr (lambda (body next)
    (def callback (.@ body suffix-part))
    (lambda (args) (apply callback args) (next args))) (lambda (_) (void)) methods))
  (foldl (lambda (body next)
    (def callback (.@ body prefix-part))
    (lambda (args) (apply callback args) (next args))) suffix methods))

;; Specialize a two-argument Simula program at one already validated immutable
;; context. Prefixes/suffixes receive (current-unit, bound-view) directly; no
;; extra argument row or traversal closure is allocated at invocation. The caller
;; still validates units through its ordinary generic signature on EVERY call.
;; Binding executes no callback and caches no result; failure order is unchanged.
(def (bind-simula (methods : :list) view) => :procedure
  (def compiled (compile-simula-context methods))
  (cut compiled view <>))

;; Compile context-parameterized code ONCE, before any per-view binding. Context
;; stays explicit in the existing invoker state; every step directly calls its
;; two-argument callback with fresh units and that validated current context.
;; No Type/body/guard is evaluated during compilation and no result is memoized.
(def (compile-simula-context (methods : :list)) => :procedure
  (def suffix (foldr (lambda (body next)
    (def callback (.@ body suffix-part))
    (lambda (view args) (callback (car args) view) (next view args))) (lambda (_ __) (void)) methods))
  (foldl (lambda (body next)
    (def callback (.@ body prefix-part))
    (lambda (view args) (callback (car args) view) (next view args))) suffix methods))
