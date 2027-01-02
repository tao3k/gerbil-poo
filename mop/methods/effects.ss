;;; -*- Gerbil -*-
;;; SPDX-FileCopyrightText: 2026 tao3k team and Contributors
;;;
;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later

;;; Direct-style Algebraic Effect & Delimited-Control Method Combinations and
;;; native :std/monad integration (LTUO Ch. 9 §Implementing Multiple Dispatch
;;; xnote on Felleisen/Danvy delimited control & Dybvig monadic dispatch).
;;;
;;; Built natively on Gerbil v0.19.1 :std/control (SRFI-226 prompts, O(1)
;;; continuation marks, lock-free one-shot & multishot composable continuations,
;;; and Koka-style zero-capture tail-resumptive handlers) and :std/monad.

(import :std/control
        (prefix-in :std/monad std-monad.)
        (only-in :std/list/list append-map)
        ../../object
        (only-in ../prototype define-type)
        (prefix-in ./combination comb.)
        (prefix-in ./protocol proto.))

(export YieldResult AbortCombination ChooseBranch AskSubject
        EffectCombination. effect-method-combination
        FirstYieldCombination. first-yield-combination
        AllYieldCombination. all-yield-combination
        NondetCombination. nondet-combination
        AbortableStandardCombination. abortable-standard-combination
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

;;; 5. Native Gerbil v0.19.1 :std/monad Bridge -> POO Monad. & MonadicCombination.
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
