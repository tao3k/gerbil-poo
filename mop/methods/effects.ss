;;; -*- Gerbil -*-
;;; SPDX-FileCopyrightText: 2026 tao3k team and Contributors
;;;
;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later

;;; Direct-style Algebraic Effect & Delimited-Control Method Combinations,
;;; zero-capture direct-style `CallNext` / `NextMethod?` with replacement-argument
;;; tail validation, O(1) continuation-mark tracing, and native `:std/monad`
;;; integration (LTUO Ch. 9 §Implementing Multiple Dispatch & Hard Exercises).
;;;
;;; Built natively on Gerbil v0.19.1 `:std/control` (SRFI-226 prompts, O(1)
;;; continuation marks, lock-free one-shot & multishot composable continuations,
;;; and Koka-style zero-capture `tail:` handlers) and `:std/monad`.

(import :std/control
        (prefix-in :std/monad std-monad.)
        (only-in :std/list/list append-map)
        ../../object
        (only-in ../prototype define-type)
        (prefix-in ./combination comb.)
        (prefix-in ./protocol proto.)
        (only-in ./conventions UncurriedConvention. calling-convention?))

(export YieldResult AbortCombination ChooseBranch AskSubject
        CallNext NextMethod?
        call-next next-method?
        EffectCombination. effect-method-combination
        FirstYieldCombination. first-yield-combination
        AllYieldCombination. all-yield-combination
        NondetCombination. nondet-combination
        AbortableStandardCombination. abortable-standard-combination
        DirectCallNextCombination. direct-call-next-combination
        make-tail-replacement-validator
        TraceCombination. trace-combination
        current-method-trace with-method-trace
        with-ask-subject
        poo-monad<-std std-monadic-combination)

;;; Built-in algebraic effects for direct-style method combinations.
;; Emit a candidate result; the enclosing combination handler decides whether
;; to short-circuit immediately (first-answer) or resume to collect all answers.
(define-effect YieldResult)
;; Immediately escape the entire effective method with a replacement result.
(define-effect AbortCombination)
;; Nondeterministically branch over a list of candidate values via multishot k.
(define-effect ChooseBranch)
;; Zero-capture tail-resumptive context read (direct-style Reader/Subject).
(define-effect AskSubject)
;; Zero-capture tail-resumptive direct-style call-next-method & next-method?.
(define-effect CallNext)
(define-effect NextMethod?)

;; Direct-style call-next:
;;   (call-next)           -> reuse current arguments
;;   (call-next a1 a2 ...) -> pass validated replacement arguments to next method
(def (call-next . replacement-args)
  (perform CallNext (if (null? replacement-args) #f replacement-args)))

;; Direct-style next-method? predicate (zero continuation capture via tail: handler).
(def (next-method?) => :boolean
  (if (perform NextMethod?) #t #f))

;; Install a Koka-style zero-capture tail-resumptive handler for AskSubject.
(def (with-ask-subject subject (thunk : :procedure))
  (with-handler
    ((tail: (AskSubject) subject))
    (thunk)))

;;; 1. General Algebraic Effect Combination (handler-wrapped base MethodCombination.)
(define-type (EffectCombination. @ proto.MethodCombination. base handler)
  name: 'effect
  .cache-type-owner: (.@ base .cache-type-owner)
  .cache-extra-owner: base
  .admit?: (.@ base .admit?)
  .prepare: (lambda (contributions)
              (def inner ((.@ base .prepare) contributions))
              (lambda (args)
                (handler (lambda () (inner args))))))

(def (effect-method-combination (handler : :procedure)
                                base: (base proto.StandardCombination.)
                                name: (name 'effect))
  (unless (proto.method-combination? base)
    (error "effect combination base must be a MethodCombination" base))
  (.cc EffectCombination. name: name base: base handler: handler))

;;; Helper: execute ordered procedures (most-specific-first) with args, allowing
;;; each method to perform YieldResult in direct style.
(def (run-yield-methods (methods : :list) (args : :list))
  (let loop ((rest methods))
    (unless (null? rest)
      (apply (car rest) args)
      (loop (cdr rest)))))

;;; 2. Delimited-Control First-Yield vs All-Yield (LTUO Ch. 9 xnote):
;;; Write ONE direct-style method family performing (perform YieldResult v);
;;; interpret with FirstYieldCombination. to stop at the first answer without
;;; invoking less-specific methods, or with AllYieldCombination. to collect
;;; every yielded answer in C4 specificity order!
(define-type (FirstYieldCombination. @ proto.MethodCombination.)
  name: 'first-yield
  on-empty: (lambda (_) #f)
  .admit?: procedure?
  .prepare: (lambda (methods)
              (if (null? methods)
                on-empty
                (lambda (args)
                  (with-handler
                    (((YieldResult value _k) value)
                     (return: (_) (on-empty args)))
                    (run-yield-methods methods args))))))

(def (first-yield-combination on-empty: (on-empty (lambda (_) #f)))
  (unless (procedure? on-empty) (error "on-empty handler must be a procedure"))
  (.cc FirstYieldCombination. on-empty: on-empty))

(define-type (AllYieldCombination. @ proto.MethodCombination.)
  name: 'all-yield
  .admit?: procedure?
  .prepare: (lambda (methods)
              (if (null? methods)
                (lambda (_) [])
                (lambda (args)
                  (with-handler
                    (((YieldResult value k)
                      (cons value (resume k (void))))
                     (return: (_) []))
                    (run-yield-methods methods args))))))

(def (all-yield-combination) AllYieldCombination.)

;;; 3. Nondeterministic Multishot Method Combination (ChooseBranch via resume-multishot)
(define-type (NondetCombination. @ proto.MethodCombination.)
  name: 'nondet
  base: proto.StandardCombination.
  .cache-type-owner: comb.Contribution
  .admit?: (.@ base .admit?)
  .prepare: (lambda (contributions)
              (def inner ((.@ base .prepare) contributions))
              (lambda (args)
                (with-handler
                  (((ChooseBranch choices k)
                    (unless (list? choices)
                      (error "ChooseBranch expects a list of choices" choices))
                    (append-map (lambda (choice) (resume-multishot k choice)) choices))
                   (return: (v) (list v)))
                  (inner args)))))

(def (nondet-combination base: (base proto.StandardCombination.))
  (unless (proto.method-combination? base)
    (error "nondet combination base must be a MethodCombination" base))
  (.cc NondetCombination. base: base))

;;; 4. Abortable Standard Method Combination (AbortCombination prompt around standard)
(define-type (AbortableStandardCombination. @ proto.MethodCombination.)
  name: 'abortable-standard
  on-missing: (lambda (_) (error "no primary method"))
  .cache-type-owner: comb.Contribution
  .admit?: comb.standard-contribution?
  .prepare: (lambda (contributions)
              (def inner (comb.prepare-standard contributions on-missing))
              (lambda (args)
                (with-handler
                  (((AbortCombination value _k) value))
                  (inner args)))))

(def (abortable-standard-combination
       on-missing: (on-missing (lambda (_) (error "no primary method"))))
  (unless (procedure? on-missing) (error "on-missing handler must be a procedure"))
  (.cc AbortableStandardCombination. on-missing: on-missing))

;;; 5. Zero-Capture Direct-Style CallNext / NextMethod? Combination (LTUO Ch. 9 Hard Exercise)
;;; Because BOTH CallNext and NextMethod? use Koka-style `tail:` handlers in
;;; `:std/control`, Gerbil installs ONLY an O(1) continuation mark with ZERO
;;; prompt allocation and ZERO continuation capture.
;;; - `around` replacement args propagate into `before`, `primary`, and `after`.
;;; - `primary` replacement args propagate ONLY to the remaining `primary` suffix,
;;;   leaving `after` with the arguments that entered the core phase.
;;; - `validate-replacement` receives `(old-args new-args phase remaining-methods)`.
(def (default-replacement-validator (old-args : :list) (new-args : :list) _phase _remaining)
  (unless (fx= (length old-args) (length new-args))
    (error "call-next replacement argument count mismatch" (length old-args) (length new-args)))
  new-args)

;; Tail-equivalence replacement validator (LTUO Ch. 9 Hard Exercise):
;; `applicable-for-phase` takes `(new-args phase)` and returns the applicable
;; method list for `phase` under `new-args`. Accepts `new-args` iff the suffix
;; of `applicable-for-phase` of length `(length remaining)` is `equal?` (or `eq?`
;; elementwise) to `remaining` — allowing replacement args even when an earlier
;; already-executed method would differ, while rejecting any change to the tail!
(def (list-eq-equal? (a : :list) (b : :list)) => :boolean
  (let loop ((xs a) (ys b))
    (cond
      ((null? xs) (null? ys))
      ((null? ys) #f)
      ((eq? (car xs) (car ys)) (loop (cdr xs) (cdr ys)))
      (else #f))))

(def (list-tail-of-length (xs : :list) (n : :fixnum))
  (def len (length xs))
  (and (fx>= len n)
       (let loop ((rest xs) (skip (fx- len n)))
         (if (fx= skip 0) rest (loop (cdr rest) (fx- skip 1))))))

(def (make-tail-replacement-validator (applicable-for-phase : :procedure)
                                      same-method?: (same-method? eq?)) => :procedure
  (lambda ((old-args : :list) (new-args : :list) (phase : :symbol) (remaining : :list))
    (unless (fx= (length old-args) (length new-args))
      (error "call-next replacement argument count mismatch" (length old-args) (length new-args)))
    (let* ((candidate (applicable-for-phase new-args phase))
           (need (length remaining))
           (tail (and (list? candidate) (list-tail-of-length candidate need))))
      (unless (and tail
                   (if (eq? same-method? eq?)
                     (list-eq-equal? tail remaining)
                     (and (fx= (length tail) need)
                          (andmap same-method? tail remaining))))
        (error "replacement arguments changed applicable method tail" phase new-args))
      new-args)))

(def (run-direct-chain (methods : :list)
                       (phase : :symbol)
                       (has-tail-after-empty? : :boolean)
                       (on-exhausted : :procedure)
                       (invoker : :procedure)
                       (validate-repl : :procedure)
                       (args : :list))
  (let loop ((ms methods) (cur-args args))
    (if (null? ms)
      (on-exhausted cur-args)
      (let* ((m (car ms))
             (rest (cdr ms))
             (has-next? (or (pair? rest) has-tail-after-empty?)))
        (with-handler
          ((tail: (NextMethod?) has-next?)
           (tail: (CallNext repl)
                  (let ((next-args
                         (if repl
                           (validate-repl cur-args repl phase rest)
                           cur-args)))
                    (loop rest next-args))))
          (invoker m cur-args))))))

(def (run-direct-sides (methods : :list) (invoker : :procedure) (args : :list)) => :void
  (let loop ((rest methods))
    (unless (null? rest)
      (invoker (car rest) args)
      (loop (cdr rest))))
  (void))

(define-type (DirectCallNextCombination. @ proto.MethodCombination.)
  name: 'direct-call-next
  on-missing: (lambda (_) (error "no primary method"))
  validate-replacement: default-replacement-validator
  convention: UncurriedConvention.
  .cache-type-owner: comb.Contribution
  .admit?: comb.standard-contribution?
  .prepare: (lambda (contributions)
              (defvalues (around before primary after) (comb.partition-standard contributions))
              (def invoker (.@ convention .invoker))
              (def (run-core core-args)
                (unless (null? before) (run-direct-sides before invoker core-args))
                (if (null? after)
                  (run-direct-chain primary 'primary #f on-missing invoker validate-replacement core-args)
                  (call/values
                    (lambda ()
                      (run-direct-chain primary 'primary #f on-missing invoker validate-replacement core-args))
                    (lambda results
                      (run-direct-sides after invoker core-args)
                      (apply values results)))))
              (if (null? around)
                run-core
                (lambda (args)
                  (run-direct-chain around 'around (pair? primary) run-core invoker validate-replacement args)))))

(def (direct-call-next-combination
       on-missing: (on-missing (lambda (_) (error "no primary method")))
       validate-replacement: (validate-replacement default-replacement-validator)
       convention: (convention UncurriedConvention.))
  (unless (procedure? on-missing) (error "on-missing handler must be a procedure"))
  (unless (procedure? validate-replacement) (error "validate-replacement must be a procedure"))
  (unless (calling-convention? convention) (error "expected CallingConvention" convention))
  (.cc DirectCallNextCombination.
       on-missing: on-missing
       validate-replacement: validate-replacement
       convention: convention))

;;; 6. O(1) Continuation-Mark Method Interception & Tracing (LTUO Ch. 9 Traversal/Interception)
(def %method-trace-mark (make-continuation-mark-key 'clan/poo/method-trace))

;; Returns active trace frames from innermost to outermost without global mutable state.
(def (current-method-trace) => :list
  (continuation-mark-set->list (current-continuation-marks) %method-trace-mark))

;; Execute thunk with a trace mark pushed onto the continuation stack.
(def (with-method-trace tag (args : :list) (thunk : :procedure))
  (with-continuation-mark %method-trace-mark (cons tag args) (thunk)))

(define-type (TraceCombination. @ proto.MethodCombination. base tag)
  name: 'trace
  on-enter: #f
  on-exit: #f
  .cache-type-owner: (.@ base .cache-type-owner)
  .cache-extra-owner: base
  .admit?: (.@ base .admit?)
  .prepare: (lambda (contributions)
              (def inner ((.@ base .prepare) contributions))
              (lambda (args)
                (when on-enter (on-enter tag args))
                (let ((res (with-method-trace tag args (lambda () (inner args)))))
                  (when on-exit (on-exit tag args res))
                  res))))

(def (trace-combination tag
                        base: (base proto.StandardCombination.)
                        on-enter: (on-enter #f)
                        on-exit: (on-exit #f))
  (unless (proto.method-combination? base)
    (error "trace combination base must be a MethodCombination" base))
  (when (and on-enter (not (procedure? on-enter)))
    (error "on-enter must be a procedure or #f" on-enter))
  (when (and on-exit (not (procedure? on-exit)))
    (error "on-exit must be a procedure or #f" on-exit))
  (.cc TraceCombination. base: base tag: tag on-enter: on-enter on-exit: on-exit))

;;; 7. Native Gerbil v0.19.1 :std/monad Bridge -> POO Monad. & MonadicCombination.
;; Adapts any :std/monad Monad interface instance (Identity, MaybeMonad, state,
;; list-monad, error, reader, writer, cont, maybeT, stateT, etc.) into a POO
;; Monad. prototype usable with MonadicCombination. and prepare-monadic.
(def (poo-monad<-std std-m)
  (using (m std-m : std-monad.Monad)
    (.cc proto.Monad.
         return: (lambda (a) (m.return a))
         bind: (lambda (ma f) (m.>>= ma f)))))

(def (std-monadic-combination std-m
                              on-missing: (on-missing (lambda (_) (error "no primary method"))))
  (proto.monadic-method-combination (poo-monad<-std std-m) on-missing: on-missing))
