;;; -*- Gerbil -*-
;;; Tests for first-class MOP MethodCombination protocol, LTUO Ch. 9 simple/user-defined/monadic
;;; combinations, native PooMethodCombination interface, sparse dispatch integration,
;;; and revision-verified prepared combiner cache soundness.
(import :std/test
        :std/iter
        (only-in :std/values first-value)
        :clan/poo/object
        :clan/poo/object/declaration
        :clan/poo/support/option
        :clan/poo/mop
        :clan/poo/mop/methods/declaration
        (only-in :clan/poo/type Any)
        (only-in :clan/poo/number Integer)
        (prefix-in :clan/poo/mop/methods/combination comb.)
        (prefix-in :clan/poo/mop/methods/protocol proto.)
        (prefix-in :clan/poo/mop/methods/dispatch dispatch.)
        (prefix-in :clan/poo/mop/methods/extension extension.))

(export method-protocol-test)

(def method-protocol-test
  (test-suite "LTUO Ch. 9 method combination protocol and prepared caches"

    (test-case "native PooMethodCombination interface dispatches uniformly across prototypes"
      (def std (proto.standard-method-combination))
      (def simp (proto.simple-method-combination comb.product qualifier: '* order: 'most-specific-last))
      (def layered (proto.layered-standard-combination))
      (def monadic (proto.monadic-method-combination proto.OptionMonad.))
      (for (desc (list std simp layered monadic))
        (check (proto.method-combination? desc) => #t)
        (def iface (proto.poo-method-combination-of desc))
        (check (proto.PooMethodCombination? iface) => #t)
        (check (symbol? (proto.&PooMethodCombination-combination-name iface)) => #t))
      (def std-if (proto.poo-method-combination-of std))
      (def p1 (comb.primary (lambda (next x) (+ x (next)))))
      (def p2 (comb.primary (lambda (_ x) (* x 2))))
      (check (proto.&PooMethodCombination-combination-name std-if) => 'standard)
      (check (proto.&PooMethodCombination-admit-contribution? std-if p1) => #t)
      (check (proto.&PooMethodCombination-admit-contribution? std-if (comb.item identity)) => #f)
      (check-equal? ((proto.&PooMethodCombination-prepare-effective std-if (list p1 p2)) '(7)) 21)
      (check-equal? (proto.&PooMethodCombination-combine-effective std-if (list p1 p2) '(7)) 21)
      (check-exception (proto.poo-method-combination-of (.o name: 'not-a-comb)) true))

    (test-case "extended simple policies: product, progn, linear append, order, named qualifier, one-arg identity"
      ;; product (*)
      (def factors (list (comb.item (lambda (x) (+ x 1)))
                         (comb.item (lambda (x) (+ x 2)))
                         (comb.item (lambda (x) (+ x 3)))))
      (check-equal? ((comb.prepare-simple comb.product '()) '(5)) 1)
      (check-equal? ((comb.prepare-simple comb.product factors) '(2)) 60)
      (check-equal? (comb.simple-effective comb.product factors '(2)) 60)

      ;; progn-policy (raw last value, #f on empty, executes all in order)
      (def trace '())
      (def steps (list (comb.item (lambda (x) (set! trace (cons (list 'first x) trace)) (+ x 1)))
                       (comb.item (lambda (x) (set! trace (cons (list 'second x) trace)) #f))
                       (comb.item (lambda (x) (set! trace (cons (list 'third x) trace)) (* x 10)))))
      (check-equal? ((comb.prepare-simple comb.progn-policy '()) '(4)) #f)
      (check-equal? ((comb.prepare-simple comb.progn-policy steps) '(4)) 40)
      (check-equal? (reverse trace) '((first 4) (second 4) (third 4)))

      ;; O(n) linear append-policy: empty, singleton, multi-chunk, 64 chunks
      (check-equal? ((comb.prepare-simple comb.append-policy '()) '()) '())
      (check-equal? ((comb.prepare-simple comb.append-policy
                       (list (comb.item (lambda (x) (list x (+ x 1)))))) '(9))
                    '(9 10))
      (def chunks64 (for/collect (i (in-range 64)) (comb.item (lambda () (list i (* i 2))))))
      (def flattened ((comb.prepare-simple comb.append-policy chunks64) '()))
      (check-equal? (length flattened) 128)
      (check-equal? (take flattened 6) '(0 0 1 2 2 4))
      (check-equal? (drop flattened 124) '(62 124 63 126))

      ;; most-specific-last ordering
      (def ordered-items (list (comb.item (lambda () 'specific))
                               (comb.item (lambda () 'middle))
                               (comb.item (lambda () 'general))))
      (check-equal? ((comb.prepare-simple comb.collect ordered-items order: 'most-specific-first) '())
                    '(specific middle general))
      (check-equal? ((comb.prepare-simple comb.collect ordered-items order: 'most-specific-last) '())
                    '(general middle specific))
      (def msl-comb (proto.simple-method-combination comb.collect order: 'most-specific-last))
      (check-equal? ((proto.combiner-of msl-comb) ordered-items '()) '(general middle specific))

      ;; Named qualifier (+ / list) admits matching qualifier & around, refuses 'item
      (def plus-comb (proto.simple-method-combination comb.sum qualifier: '+))
      (def plus-parts (list (comb.around (lambda (next x) (* 10 (next))))
                            (comb.contribution '+ (lambda (x) x))
                            (comb.contribution '+ (lambda (x) (+ x 5)))))
      (check ((.@ plus-comb .admit?) (comb.contribution '+ identity)) => #t)
      (check ((.@ plus-comb .admit?) (comb.around (lambda (next x) (next)))) => #t)
      (check ((.@ plus-comb .admit?) (comb.item identity)) => #f)
      (check-equal? ((proto.combiner-of plus-comb) plus-parts '(3)) 110)
      (check-exception ((proto.combiner-of plus-comb) (list (comb.item identity)) '(3)) true)

      ;; identity-with-one-argument?: #t preserves multiple values on singleton item
      (def id-comb (proto.simple-method-combination comb.collect identity-with-one-argument?: #t))
      (def multi-item (list (comb.item (lambda (x) (values x (* x 2) (* x 3))))))
      (check-equal? (call/values (lambda () ((proto.combiner-of id-comb) multi-item '(4))) list)
                    '(4 8 12))
      (check-equal? ((proto.combiner-of id-comb)
                      (list (comb.item (lambda (x) x)) (comb.item (lambda (x) (+ x 1)))) '(4))
                    '(4 5)))

    (test-case "declarative user-defined multi-group combinations: layered-standard, simula-qualified, custom"
      ;; Layered-around standard combination (LTUO Ch. 9 ASDF-1 example)
      (def log '())
      (def (emit tag) (set! log (cons tag log)))
      (def layered (proto.layered-standard-combination))
      (def layered-parts
        (list (comb.contribution 'outer-around
                (lambda (next x) (emit 'outer-enter) (def r (next)) (emit 'outer-exit) (+ r 100)))
              (comb.around
                (lambda (next x) (emit 'around-enter) (def r (next)) (emit 'around-exit) (+ r 10)))
              (comb.before (lambda (_) (emit 'before-specific)))
              (comb.before (lambda (_) (emit 'before-general)))
              (comb.primary (lambda (next x) (emit 'primary-specific) (+ x (next))))
              (comb.primary (lambda (_ x) (emit 'primary-general) (* x 2)))
              (comb.after (lambda (_) (emit 'after-specific)))
              (comb.after (lambda (_) (emit 'after-general)))))
      (check-equal? ((proto.combiner-of layered) layered-parts '(5)) 125)
      (check-equal? (reverse log)
                    '(outer-enter around-enter
                      before-specific before-general
                      primary-specific primary-general
                      after-general after-specific
                      around-exit outer-exit))

      ;; Simula-in-CLOS qualified combination (LTUO Ch. 9 §Inner as Method Combination)
      (set! log '())
      (def simq (proto.simula-qualified-combination terminal: (lambda (args) (emit 'innermost) (car args))))
      (def simq-parts
        (list (comb.around (lambda (next x) (emit 'around-specific) (next)))
              (comb.around (lambda (next x) (emit 'around-general) (next)))
              (comb.before (lambda (_) (emit 'prefix-specific)))
              (comb.before (lambda (_) (emit 'prefix-general)))
              (comb.primary (lambda (next x) (emit 'body-specific) (+ 1 (next))))
              (comb.primary (lambda (next x) (emit 'body-general) (+ 10 (next))))
              (comb.after (lambda (_) (emit 'suffix-specific)))
              (comb.after (lambda (_) (emit 'suffix-general)))))
      (check-equal? ((proto.combiner-of simq) simq-parts '(7)) 18)
      (check-equal? (reverse log)
                    '(around-general around-specific
                      prefix-general prefix-specific
                      body-general body-specific innermost
                      suffix-specific suffix-general))

      ;; Custom user-defined combination with symbol-list, predicate, wildcard, required?, and .defgeneric
      (def audit-comb
        (proto.qualified-method-combination 'audit-pipeline
          (list (proto.qualifier-group 'guards '((guard validate)) order: 'most-specific-first)
                (proto.qualifier-group 'core '(primary) required?: #t)
                (proto.qualifier-group 'sinks (list (lambda (q) (eq? q 'audit)) '*) order: 'most-specific-last))
          (lambda (groups)
            (def guards (proto.group-methods groups 'guards))
            (def core (proto.chain-methods (proto.group-methods groups 'core) (lambda (_) (error "missing"))))
            (def sinks (proto.group-methods groups 'sinks))
            (proto.bracket-methods guards core sinks))))
      (set! log '())
      (def custom-parts
        (list (comb.contribution 'guard (lambda (x) (emit (list 'guard x))))
              (comb.contribution 'validate (lambda (x) (emit (list 'validate x))))
              (comb.primary (lambda (_ x) (emit (list 'core x)) (* x 3)))
              (comb.contribution 'audit (lambda (x) (emit (list 'audit-spec x))))
              (comb.contribution 'telemetry (lambda (x) (emit (list 'telemetry-gen x))))))
      ;; Pass MethodCombination. object directly to .defgeneric combination:!
      (.defgeneric (run-audit self x) slot: .audit combination: audit-comb)
      (def parent-svc (object<-declaration-forms MethodDeclaration. (.o)
                        (list (qualified-fragment '.audit (cddr custom-parts) audit-comb))))
      (def child-svc (object<-declaration-forms MethodDeclaration. (.o)
                       (list (qualified-fragment '.audit (take custom-parts 2) audit-comb))
                       supers: [parent-svc]))
      (check-equal? (run-audit child-svc 6) 18)
      (check-equal? (reverse log)
                    '((guard 6) (validate 6) (core 6) (telemetry-gen 6) (audit-spec 6)))
      ;; Required group empty raises cleanly
      (check-exception ((proto.combiner-of audit-comb) (list (comb.contribution 'guard void)) '(1)) true)
      ;; Duplicate group name rejected at construction
      (check-exception
        (proto.qualified-method-combination 'dup
          (list (proto.qualifier-group 'a '(a)) (proto.qualifier-group 'a '(b)))
          (lambda (_) identity))
        true))

    (test-case "pure functional monadic method combinations: Identity, Option, Result, State, List"
      ;; 1. OptionMonad: short-circuit on before failure & primary failure, preserve (some #f)
      (def opt-comb (proto.monadic-method-combination proto.OptionMonad.))
      (def ran '())
      (def opt-before-fail
        (list (comb.before (lambda (_) (set! ran (cons 'b1 ran)) (some (void))))
              (comb.before (lambda (_) (set! ran (cons 'b2 ran)) #f))
              (comb.primary (lambda (_ x) (set! ran (cons 'p ran)) (some x)))
              (comb.after (lambda (_) (set! ran (cons 'a ran)) (some (void))))))
      (check-equal? ((proto.combiner-of opt-comb) opt-before-fail '(10)) #f)
      (check-equal? (reverse ran) '(b1 b2))

      (set! ran '())
      (def opt-primary-fail
        (list (comb.before (lambda (_) (set! ran (cons 'b ran)) (some (void))))
              (comb.primary (lambda (_ x) (set! ran (cons 'p ran)) #f))
              (comb.after (lambda (_) (set! ran (cons 'a ran)) (some (void))))))
      (check-equal? ((proto.combiner-of opt-comb) opt-primary-fail '(10)) #f)
      (check-equal? (reverse ran) '(b p))

      (set! ran '())
      (def opt-some-false
        (list (comb.before (lambda (_) (set! ran (cons 'b ran)) (some (void))))
              (comb.primary (lambda (_ __) (set! ran (cons 'p ran)) (some #f)))
              (comb.after (lambda (_) (set! ran (cons 'a ran)) (some (void))))))
      (def opt-res ((proto.combiner-of opt-comb) opt-some-false '(10)))
      (check (some? opt-res) => #t)
      (check (some-value opt-res) => #f)
      (check-equal? (reverse ran) '(b p a))

      ;; 2. ResultMonad: propagate exact error value, skip after on error
      (def res-comb (proto.monadic-method-combination proto.ResultMonad.))
      (set! ran '())
      (def res-err-parts
        (list (comb.before (lambda (_) (set! ran (cons 'b ran)) (proto.monad-ok (void))))
              (comb.primary (lambda (_ x) (set! ran (cons 'p ran)) (proto.monad-err (list 'denied x))))
              (comb.after (lambda (_) (set! ran (cons 'a ran)) (proto.monad-ok (void))))))
      (def err-out ((proto.combiner-of res-comb) res-err-parts '(42)))
      (check (proto.monad-err? err-out) => #t)
      (check-equal? (proto.monad-err-value err-out) '(denied 42))
      (check-equal? (reverse ran) '(b p))

      (def res-ok-parts
        (list (comb.before (lambda (_) (proto.monad-ok (void))))
              (comb.primary (lambda (_ x) (proto.monad-ok (+ x 1))))
              (comb.after (lambda (_) (proto.monad-ok (void))))))
      (def ok-out ((proto.combiner-of res-comb) res-ok-parts '(41)))
      (check (proto.monad-ok? ok-out) => #t)
      (check-equal? (proto.monad-ok-value ok-out) 42)

      ;; 3. StateMonad: pure state threading around -> before(MSF) -> primary -> after(MSL) -> around
      (def st-comb (proto.monadic-method-combination proto.StateMonad.))
      (def (push-state tag)
        (lambda (s) (values (void) (append s (list tag)))))
      (def st-parts
        (list (comb.around
                (lambda (next x)
                  (lambda (s0)
                    (let-values (((r s1) ((next) (append s0 '(around-enter)))))
                      (values (+ r 100) (append s1 '(around-exit)))))))
              (comb.before (lambda (_) (push-state 'before-spec)))
              (comb.before (lambda (_) (push-state 'before-gen)))
              (comb.primary (lambda (_ x) (lambda (s) (values (* x 2) (append s '(primary))))))
              (comb.after (lambda (_) (push-state 'after-spec)))
              (comb.after (lambda (_) (push-state 'after-gen)))))
      (defvalues (st-val st-log) (((proto.combiner-of st-comb) st-parts '(7)) '(init)))
      (check-equal? st-val 114)
      (check-equal? st-log '(init around-enter before-spec before-gen primary after-gen after-spec around-exit))

      ;; 4. ListMonad: nondeterministic branching
      (def list-comb (proto.monadic-method-combination proto.ListMonad.))
      (def list-parts
        (list (comb.primary (lambda (_ x) (list x (- x))))
              (comb.after (lambda (_) (list 'a 'b)))))
      (check-equal? ((proto.combiner-of list-comb) list-parts '(3)) '(3 3 -3 -3))

      ;; 5. IdentityMonad parity
      (def id-comb (proto.monadic-method-combination proto.IdentityMonad.))
      (def id-parts (list (comb.primary (lambda (next x) (+ x (next))))
                          (comb.primary (lambda (_ x) (* x 3)))))
      (check-equal? ((proto.combiner-of id-comb) id-parts '(5)) 20))

    (test-case "sparse multimethod dispatch.with-combination and prepared-with-combination"
      ;; Product combination with most-specific-last and named qualifier '*
      (def prod-comb (proto.simple-method-combination comb.product qualifier: '* order: 'most-specific-last))
      (def mm0 (dispatch.prepared-with-combination (list Integer) Integer
                 (lambda (_) '((Child Parent))) prod-comb))
      (def mm1 (dispatch.contribute
                 (dispatch.contribute
                   (dispatch.contribute mm0
                     (list (dispatch.prototype 'Parent)) (comb.contribution '* (lambda (x) (+ x 1))))
                   (list (dispatch.prototype 'Child)) (comb.contribution '* (lambda (x) (+ x 2))))
                 (list (dispatch.prototype 'Child)) (comb.around (lambda (next x) (+ 100 (next))))))
      (defvalues (r1 warm) (dispatch.call mm1 3))
      (check-equal? r1 120) ; 100 + (3+1)*(3+2) = 120
      (check-equal? (dispatch.effective-cache-size warm) 1)
      (defvalues (r2 warm2) (dispatch.call warm 4))
      (check-equal? r2 130) ; 100 + (4+1)*(4+2) = 130
      (check (eq? warm warm2) => #t) ; MRU cache hit retains exact owner
      ;; Negative watch certification works seamlessly
      (def cert (extension.check warm (list (extension.shape '((Forbidden))))))
      (check (extension.certificate? cert) => #t)
      ;; Invalid qualifier refused at registration
      (check-exception (dispatch.contribute mm1 (list (dispatch.prototype 'Child)) (comb.item identity)) true)

      ;; Monadic OptionMonad multimethod with guarded branch
      (def opt-mm0 (dispatch.prepared-with-combination (list Integer) Any
                     (lambda (_) '((Child Parent)))
                     (proto.monadic-method-combination proto.OptionMonad.)))
      (def opt-mm1 (dispatch.register-when
                     (dispatch.contribute opt-mm0
                       (list (dispatch.prototype 'Parent))
                       (comb.primary (lambda (_ x) (some (* x 2)))))
                     (list (dispatch.prototype 'Child))
                     (lambda (x) (< x 0))
                     (comb.before (lambda (_) #f))))
      (check (some-value (first-value (dispatch.call opt-mm1 5))) => 10)
      (check (first-value (dispatch.call opt-mm1 -5)) => #f))

    (test-case "revision-verified prepared combiner cache invalidates on every mutation class"
      ;; 1. Contribution object body/qualifier mutation
      (def c1 (comb.primary (lambda (_ x) (+ x 1))))
      (def c2 (comb.before (lambda (_) (void))))
      (def parts (list c2 c1))
      (check-equal? (standard-combination parts '(5)) 6)
      (check-equal? (standard-combination parts '(5)) 6) ; cache hit
      (.set! c1 body (lambda (_ x) (+ x 100)))
      (check-equal? (standard-combination parts '(5)) 105) ; invalidated by revision bump

      ;; 2. In-place spine mutation (set-car!) caught immediately
      (def bad-parts (list c1))
      (check-equal? (standard-combination bad-parts '(5)) 105) ; populates cache
      (set-car! bad-parts 'not-a-contribution)
      (check-exception (standard-combination bad-parts '(5)) true) ; spine eq? mismatch -> refused!

      ;; 3. SimplePolicy. mutation invalidates simple-combination cache immediately
      (def custom-policy (.cc comb.SimplePolicy. stop: (lambda (_) #f) empty: 0
                              first: identity step: (lambda (v acc) (+ acc v)) finish: identity))
      (def items (list (comb.item (lambda (x) x)) (comb.item (lambda (x) (+ x 1)))))
      (def comb-fn (simple-combination custom-policy))
      (check-equal? (comb-fn items '(4)) 9)
      (check-equal? (comb-fn items '(4)) 9) ; warm cache hit
      (.set! custom-policy step (lambda (v acc) (* acc v)))
      (check-equal? (comb-fn items '(4)) 20) ; invalidated by policy revision bump!

      ;; 4. QualifierGroup. order mutation invalidates QualifiedCombination cache immediately
      (def grp (proto.qualifier-group 'vals '(val) order: 'most-specific-first))
      (def qcomb (proto.qualified-method-combination 'mutable-order
                   (list grp)
                   (lambda (groups)
                     (def ms (proto.group-methods groups 'vals))
                     (lambda (args) (map (lambda (m) (apply m args)) ms)))))
      (def qfn (proto.combiner-of qcomb))
      (def qparts (list (comb.contribution 'val (lambda () 'first))
                        (comb.contribution 'val (lambda () 'second))))
      (check-equal? (qfn qparts '()) '(first second))
      (check-equal? (qfn qparts '()) '(first second)) ; cache hit
      (.set! grp order 'most-specific-last)
      (check-equal? (qfn qparts '()) '(second first)) ; invalidated by group revision bump!

      ;; 5. Mid-invocation mutation inside before on cached standard-combination
      (def live-p (comb.primary (lambda (_ x) (+ x 1))))
      (def trigger #f)
      (def live-b (comb.before (lambda (_)
                                 (when trigger
                                   (.set! live-p body (lambda (_ x) (+ x 50)))))))
      (def live-parts (list live-b live-p))
      (check-equal? (standard-combination live-parts '(5)) 6) ; warms cache
      (set! trigger #t)
      (check-equal? (standard-combination live-parts '(5)) 55) ; live revision guard fires mid-call!
      (set! trigger #f)
      (check-equal? (standard-combination live-parts '(5)) 55)))) ; subsequent call reflects updated body
