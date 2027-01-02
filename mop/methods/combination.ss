;;; Appendix B method combination; executable counterpart of Object.MethodCombination.
(import :std/iter
        (only-in :std/list/list foldr)
        (only-in ../../support/base require-value)
        ../../object
        (only-in ../prototype define-type Type. element?)
        ../../support/option)

(export ForwardContribution ForwardContribution. forward-primary forward-before forward-after forward-around
        forward-contribution? forward-effective inner-chain SimulaBody SimulaBody. simula-body simula-body? simula-effective
        Contribution Contribution. contribution primary before after around item
        standard-contribution? simple-contribution? effective simple-effective
        prepare-standard prepare-simple prepare-simple-items prepare-forwarding prepare-inner prepare-simula compile-simula bind-simula compile-simula-context
        SimplePolicy. sum collect append-policy all-policy any-policy last-policy maximum minimum)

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
      (and evidence
           (using (evidence :- contribution-evidence)
             (and (= evidence.revision (object-revision value)) evidence))))))
;; Construct a checked body and constant qualifier using the current POO prototype.
;; Record evidence only for known symbols under the default constructor/Type;
;; custom prototypes and later mutations use the same current validation protocol.
(def (contribution qualifier body)
  (require-value body procedure? (lambda () (error "method body must be a procedure")))
  (using (body :- :procedure)
    (def value (.cc Contribution. qualifier: qualifier body: body))
    (when (and (= (object-revision Contribution.) contribution-constructor-revision)
               (= (object-revision Contribution) contribution-type-revision)
               (memq qualifier '(primary before after around item)))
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
;; Extract one qualifier group in already-resolved C4/index order. Guards have
;; already filtered candidates; grouping never invokes a method or changes order.
(def (group (contributions : :list) (qualifier : :symbol))
  (foldr (lambda (method rest)
    (if (eq? (.@ method qualifier) qualifier) (cons (.@ method body) rest) rest)) [] contributions))
;; Compose next-method thunks through a right fold. Every next uses the SAME args;
;; exceptions stop the suffix and no ambient receiver is substituted.
(def (call-chain (methods : :list) (exhausted : :procedure) (args : :list))
  ((foldr (lambda (method next) (lambda () (apply method next args)))
          (lambda () (exhausted args)) methods)))
;; Standard effective method: around -> before -> primary -> reversed after.
;; Missing primary invokes on-missing; any raised failure stops subsequent effects.
;; This is value/effect sequencing, not rollback of arbitrary external side effects.
(def (effective (contributions : :list) (args : :list) (on-missing : :procedure))
  (call-chain (group contributions 'around)
    (lambda (current)
      (for-each (cut apply <> current) (group contributions 'before))
      (call/values (lambda () (call-chain (group contributions 'primary) on-missing current))
        (lambda results
          (for-each (cut apply <> current) (reverse (group contributions 'after)))
          (apply values results)))) args))

;; Open simple-reduction protocol matching Lean SimplePolicy: item/accumulator/
;; result may differ. stop is tested only AFTER the first item; empty has no method.
(define-type (SimplePolicy. @ [] stop empty first step finish))
;; Fold methods most-specific-first with exact short-circuiting of the suffix.
;; Around methods enclose the complete reduction. Captured callbacks are Gerbil
;; procedures; stop must return Boolean. Errors propagate without invoking later items.
(def (simple-effective (policy : object) (contributions : :list) (args : :list))
  (def stop (.@ policy stop))
  (def first (.@ policy first))
  (def step (.@ policy step))
  (def finish (.@ policy finish))
  (call-chain (group contributions 'around)
    (lambda (current)
      (def methods (group contributions 'item))
      (finish (if (null? methods) (.@ policy empty)
        (let loop ((acc (first (apply (car methods) current))) (rest (cdr methods)))
          (if (null? rest) acc
            (let (done (stop acc))
              (require-value done boolean? (lambda () (error "simple stop must be Boolean")))
              (if done acc (loop (step (apply (car rest) current) acc) (cdr rest))))))))) args))
;; Sum all items in selected order; empty sum is zero.
(def sum (.cc SimplePolicy. stop: (lambda (_) #f) empty: 0 first: identity
              step: (lambda (value acc) (+ acc value)) finish: identity))
;; Collect in selected order, cons in the loop and reverse once at the boundary.
(def collect (.cc SimplePolicy. stop: (lambda (_) #f) empty: [] first: list step: cons finish: reverse))
;; Persistent concatenation, matching Lean append (not destructive CLOS nconc).
(def append-policy (.cc SimplePolicy. stop: (lambda (_) #f) empty: [] first: identity
                        step: (lambda (value acc) (append acc value)) finish: identity))
;; Require Boolean item values for the two Boolean policies, even when a caller
;; chooses a wider output Type. Truthy arbitrary data must not short-circuit approval.
(def (boolean-value value)
  (require-value value boolean? (lambda () (error "simple Boolean item required"))))
;; Boolean conjunction; false stops later item bodies. Empty group is true.
(def all-policy (.cc SimplePolicy. stop: not empty: #t first: boolean-value
                     step: (lambda (value acc) (and acc (boolean-value value))) finish: identity))
;; Boolean disjunction; true stops later item bodies. Empty group is false.
(def any-policy (.cc SimplePolicy. stop: identity empty: #f first: boolean-value
                     step: (lambda (value acc) (or acc (boolean-value value))) finish: identity))
;; Execute every item and distinguish no result from a legitimate false result.
(def last-policy (.cc SimplePolicy. stop: (lambda (_) #f) empty: #f first: (lambda (value) (some value))
                      step: (lambda (value _) (some value)) finish: identity))
;; Optional maximum; empty has no invented extremum, negative values are preserved.
(def maximum (.cc SimplePolicy. stop: (lambda (_) #f) empty: #f first: (lambda (value) (some value))
                  step: (lambda (value acc) (some (max (some-value acc) value))) finish: identity))
;; Optional minimum with the same explicit empty-result convention.
(def minimum (.cc SimplePolicy. stop: (lambda (_) #f) empty: #f first: (lambda (value) (some value))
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
  ((foldr (lambda (method next)
     (lambda (current)
       (method (lambda (replacement)
         (unless (or (not replacement) (some? replacement)) (error "expected optional forwarded payload"))
         (next (if replacement (validate-payload (some-value replacement)) current))) dispatch current)))
     (lambda (current) (exhausted (list dispatch current))) methods) payload))
;; Standard forwarding order. Around changes reach before/primary/after; primary
;; changes affect only the remaining primary suffix. Raised failures stop effects.
(def (forward-effective (contributions : :list) (args : :list) (on-missing : :procedure) (validate-payload : :procedure))
  (def dispatch (car args))
  (call-forward-chain (group contributions 'around)
    (lambda (current)
      (for-each (cut apply <> current) (group contributions 'before))
      (call/values (lambda () (call-forward-chain (group contributions 'primary) on-missing
                     (car current) (cadr current) validate-payload))
        (lambda results
          (for-each (cut apply <> current) (reverse (group contributions 'after)))
          (apply values results))))
    dispatch (cadr args) validate-payload))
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
(def (prepare-chain (methods : :list) (exhausted : :procedure))
  (foldr (lambda (method next)
    (lambda (args) (apply method (lambda () (next args)) args))) exhausted methods))
;; Prepare the standard qualifier groups and continuation skeleton without running
;; bodies. Current invocation arguments reach every before/primary/after/around.
(def (prepare-standard (contributions : :list) (on-missing : :procedure))
  (def before (group contributions 'before))
  (def primary (prepare-chain (group contributions 'primary) on-missing))
  (def after (reverse (group contributions 'after)))
  (prepare-chain (group contributions 'around)
    (lambda (args)
      (for-each (cut apply <> args) before)
      (call/values (lambda () (primary args))
        (lambda results
          (for-each (cut apply <> args) after)
          (apply values results))))))
;; Prepare the already resolved homogeneous item group (Lean SimpleMethods.items).
;; Methods keep their argument row and selected order; no body or empty result
;; runs here. Callers own item-only admission. General qualifiers use prepare-simple.
;; This shares the exact first/stop/step/finish loop, including Boolean stop checks.
(def (prepare-simple-items (policy : object) (items : :list)) => :procedure
  (def stop (.@ policy stop))
  (def first (.@ policy first))
  (def step (.@ policy step))
  (def finish (.@ policy finish))
  (lambda (args)
    (finish (if (null? items) (.@ policy empty)
      (let loop ((acc (first (apply (car items) args))) (rest (cdr items)))
        (if (null? rest) acc
          (let (done (stop acc))
            (require-value done boolean? (lambda () (error "simple stop must be Boolean")))
            (if done acc (loop (step (apply (car rest) args) acc) (cdr rest))))))))))
;; Resolve extensible qualifiers once, then use the SAME homogeneous item loop.
;; Around wrappers retain next/argument semantics and may skip the whole reduction.
(def (prepare-simple (policy : object) (contributions : :list))
  (def items (prepare-simple-items policy (group contributions 'item)))
  (prepare-chain (group contributions 'around) items))
;; Compile forwarding continuations while keeping dispatch and current payload
;; as invocation parameters. Every explicit replacement retains Type validation.
(def (prepare-forward-chain (methods : :list) (exhausted : :procedure) (validate-payload : :procedure))
  (foldr (lambda (method next)
    (lambda (args)
      (def dispatch (car args))
      (def payload (cadr args))
      (method (lambda (replacement)
        (unless (or (not replacement) (some? replacement)) (error "expected optional forwarded payload"))
        (next (if replacement (list dispatch (validate-payload (some-value replacement))) args)))
        dispatch payload))) exhausted methods))
;; Prepare forwarding groups once; after observes the around-enriched entry row,
;; while primary replacements affect only their remaining primary continuation.
(def (prepare-forwarding (contributions : :list) (on-missing : :procedure) (validate-payload : :procedure))
  (def before (group contributions 'before))
  (def primary (prepare-forward-chain (group contributions 'primary) on-missing validate-payload))
  (def after (reverse (group contributions 'after)))
  (prepare-forward-chain (group contributions 'around)
    (lambda (args)
      (for-each (cut apply <> args) before)
      (call/values (lambda () (primary args))
        (lambda results
          (for-each (cut apply <> args) after)
          (apply values results)))) validate-payload))
;; Reverse C4 only during preparation; superclass-controlled inner still receives
;; fresh arguments and may omit or repeat the descendant continuation.
(def (prepare-inner (methods : :list) (terminal : :procedure)) (prepare-chain (reverse methods) terminal))
;; Extract Simula prefix/suffix callbacks once rather than doing POO slot
;; lookups and reversal on every invocation. Prefix failure still stops suffixes.
(def (prepare-simula (methods : :list)) => :procedure
  (def prefixes (map (cut .@ <> prefix-part) (reverse methods)))
  (def suffixes (map (cut .@ <> suffix-part) methods))
  (lambda (args)
    (for-each (cut apply <> args) prefixes)
    (for-each (cut apply <> args) suffixes)
    (void)))

;; Compile Simula callbacks into a single argument-row execution chain. Both folds
;; run only at preparation: general-first prefixes precede specific-first suffixes.
;; Each step captures its callback once and tail-calls the next step after success;
;; current args and exceptions flow unchanged, with no per-call traversal closure.
(def (compile-simula (methods : :list))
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
(def (compile-simula-context (methods : :list))
  (def suffix (foldr (lambda (body next)
    (def callback (.@ body suffix-part))
    (lambda (view args) (callback (car args) view) (next view args))) (lambda (_ __) (void)) methods))
  (foldl (lambda (body next)
    (def callback (.@ body prefix-part))
    (lambda (view args) (callback (car args) view) (next view args))) suffix methods))
