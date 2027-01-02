;;; -*- Gerbil -*-
;;; SPDX-FileCopyrightText: 2026 tao3k team and Contributors
;;;
;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later

;;; Tests for Subjective Dispatch, Direct-Style Algebraic Effect & Delimited-Control
;;; Method Combinations, :std/monad integration, Orthogonal Protocols, Abstract
;;; Calling Conventions, POO MethodCombination -> CLOS adapter, and Adversarial
;;; Epoch/Validator Cache Invalidation.

(import :std/test
        :std/control
        (only-in :std/monad du <- MonadState MaybeMonad state)
        (only-in :std/struct/option Some Some? option-ref)
        :clan/poo/object
        (only-in :clan/poo/object/slot-observation call-with-slot-read-observer)
        :clan/poo/mop
        :clan/poo/mop/clos/types
        :clan/poo/mop/clos/objects
        :clan/poo/mop/clos/dispatch
        :clan/poo/mop/clos/classes
        :clan/poo/mop/clos/lifecycle
        (except-in :clan/poo/type Maybe)
        :clan/poo/number
        (prefix-in :clan/poo/mop/methods/combination comb.)
        (prefix-in :clan/poo/mop/methods/protocol proto.)
        (prefix-in :clan/poo/mop/methods/effects eff.)
        (prefix-in :clan/poo/mop/methods/dispatch disp.)
        (prefix-in :clan/poo/mop/methods/subjective subj.)
        (prefix-in :clan/poo/mop/methods/orthogonal ortho.))

(export subjective-protocol-effects-test)

;; Shared C4 prototype hierarchies mirroring LeanPoo Tests/SubjectiveDispatch.lean
(def BaseCtx (.o (tag := 'BaseCtx)))
(def AuditCtx (.o (:: @ BaseCtx) (tag := 'Audit)))
(def EmergencyCtx (.o (:: @ AuditCtx) (tag := 'Emergency)))

(def BaseItem (.o (tag := 'BaseItem)))
(def CriticalItem (.o (:: @ BaseItem) (tag := 'Critical)))

(def (proto-tag o) (.@ o tag))
(def (ctx-prec s) (disp.prototype-precedence s proto-tag))
(def (item-prec args) (list (disp.prototype-precedence (car args) proto-tag)))

(def subjective-protocol-effects-test
  (test-suite "LTUO Ch. 9 subjective dispatch, algebraic effects, orthogonal protocols, and epoch caches"

    (test-case "subjective dispatch: first vs last priority, ReaderT/StateT cache threading, and AskSubject"
      ;; Mirror LeanPoo Tests/SubjectiveDispatch.lean exactly
      (def (make-trace-generic pos)
        (let* ((g0 (subj.make-subjective pos Any (list Any) Any ctx-prec item-prec
                     (lambda (methods _args) (map (lambda (f) (f)) methods))))
               (g1 (subj.subjective-register g0 (disp.prototype 'BaseCtx) (list (disp.prototype 'BaseItem))
                     (lambda () 'base)))
               (g2 (subj.subjective-register g1 (disp.prototype 'Audit) (list disp.any)
                     (lambda () 'subject)))
               (g3 (subj.subjective-register g2 disp.any (list (disp.prototype 'Critical))
                     (lambda () 'item))))
          g3))
      ;; 1. position = 'first: subject has highest lexicographic priority
      (def g-first (make-trace-generic 'first))
      (check (subj.subjective-generic? g-first) => #t)
      (check (subj.subjective-position g-first) => 'first)
      (check (subj.subjective-explicit-arity g-first) => 1)
      (let-values (((res updated)
                    (subj.subjective-run
                      (lambda ()
                        (let* ((initial (subj.scope-call CriticalItem))
                               (asked-outer (perform eff.AskSubject))
                               (nested (subj.with-subject* EmergencyCtx
                                         (cons (perform eff.AskSubject)
                                               (subj.scope-call CriticalItem))))
                               (restored (subj.scope-call CriticalItem)))
                          (list initial asked-outer nested restored)))
                      BaseCtx g-first)))
        (check (car res) => '(base item))
        (check (eq? (cadr res) BaseCtx) => #t)
        (check (eq? (caaddr res) EmergencyCtx) => #t)
        (check (cdaddr res) => '(subject base item))
        (check (cadddr res) => '(base item))
        ;; Both outer & inner subject shapes retained in immutable threaded cache!
        (check (subj.subjective-cache-size updated) => 2))
      ;; 2. position = 'last: explicit argument outranks subject
      (def g-last (make-trace-generic 'last))
      (let-values (((res updated) (subj.subjective-call g-last EmergencyCtx CriticalItem)))
        (check res => '(item base subject))
        (check (subj.subjective-cache-size updated) => 1))
      ;; 3. Exception inside with-subject* cleanly restores enclosing subject
      (let-values (((res _u)
                    (subj.subjective-run
                      (lambda ()
                        (with-catch
                          (lambda (_) (eq? (subj.current-subject) BaseCtx))
                          (lambda ()
                            (subj.with-subject* EmergencyCtx (error "boom")))))
                      BaseCtx g-first)))
        (check res => #t))
      ;; 4. Subjective standard + prepared-subjective-with-combination + PooSubjective interface
      (def sg0 (subj.prepared-subjective-standard 'first Any (list Any) Any ctx-prec item-prec))
      (def sg1 (subj.subjective-contribute sg0 disp.any (list (disp.prototype 'BaseItem))
                 (comb.primary (lambda (_ s it) (list 'base (proto-tag s) (proto-tag it))))))
      (def sg2 (subj.subjective-contribute sg1 (disp.prototype 'Emergency) (list disp.any)
                 (comb.around (lambda (next s it) (cons 'emergency-wrap (next))))))
      (let ((iface (subj.poo-subjective-of sg2)))
        (using (iface :- subj.PooSubjective)
          (check (iface.dispatch-position) => 'first)
          (check (iface.dispatch-explicit-arity) => 1)
          (let-values (((v next-sg) (iface.dispatch-call EmergencyCtx CriticalItem)))
            (check v => '(emergency-wrap base Emergency Critical))
            (check (subj.subjective-effective-cache-size next-sg) => 1)))))

    (test-case "delimited-control & algebraic effect method combinations (:std/control + :std/monad)"
      ;; 1. LTUO Ch. 9 xnote: ONE direct-style method family performing YieldResult,
      ;;    interpreted as First-Yield (short-circuit!) OR All-Yield (collect all!).
      (def side-log [])
      (def m-high (lambda (x) (set! side-log (cons 'high side-log)) (perform eff.YieldResult (+ x 10))))
      (def m-mid  (lambda (x) (set! side-log (cons 'mid side-log))  (perform eff.YieldResult (+ x 20))))
      (def m-low  (lambda (x) (set! side-log (cons 'low side-log))  (perform eff.YieldResult (+ x 30))))
      (def first-comb (eff.first-yield-combination on-empty: (lambda (_) 'none)))
      (def all-comb (eff.all-yield-combination))
      ;; FirstYieldCombination stops immediately after m-high — m-mid and m-low NEVER run!
      (def first-fn ((.@ first-comb .prepare) (list m-high m-mid m-low)))
      (check (first-fn '(5)) => 15)
      (check (reverse side-log) => '(high))
      ;; AllYieldCombination runs the EXACT same methods and collects every yielded value!
      (set! side-log [])
      (def all-fn ((.@ all-comb .prepare) (list m-high m-mid m-low)))
      (check (all-fn '(5)) => '(15 25 35))
      (check (reverse side-log) => '(high mid low))
      ;; Empty fallback on FirstYieldCombination
      (check (((.@ first-comb .prepare) []) '(5)) => 'none)

      ;; 2. AbortableStandardCombination: AbortCombination skips remaining primary & after
      (def abort-log [])
      (def ac (eff.abortable-standard-combination))
      (def ac-parts
        (list (comb.before (lambda (x)
                             (set! abort-log (cons 'before abort-log))
                             (when (< x 0) (perform eff.AbortCombination 'aborted-negative))))
              (comb.primary (lambda (_ x) (set! abort-log (cons 'primary abort-log)) (* x 2)))
              (comb.after (lambda (_x) (set! abort-log (cons 'after abort-log))))))
      (def ac-fn ((.@ ac .prepare) ac-parts))
      (check (ac-fn '(-3)) => 'aborted-negative)
      (check (reverse abort-log) => '(before))
      (set! abort-log [])
      (check (ac-fn '(4)) => 8)
      (check (reverse abort-log) => '(before primary after))

      ;; 3. NondetCombination: multishot ChooseBranch explores all combinations
      (def nc (eff.nondet-combination))
      (def nc-parts
        (list (comb.around (lambda (next x)
                             (let (delta (perform eff.ChooseBranch '(0 10)))
                               (+ delta (next)))))
              (comb.primary (lambda (_ x)
                              (let (factor (perform eff.ChooseBranch '(1 2)))
                                (* x factor))))))
      (check (((.@ nc .prepare) nc-parts) '(3)) => '(3 6 13 16))

      ;; 4. Native Gerbil v0.19.1 :std/monad bridge (MaybeMonad + state with `du`)
      (def maybe-comb (eff.std-monadic-combination MaybeMonad))
      (def maybe-ok-parts
        (list (comb.before (lambda (x) (if (> x 0) (Some 'ok) #f)))
              (comb.primary (lambda (_ x) (Some (* x 3))))))
      (def maybe-fn ((.@ maybe-comb .prepare) maybe-ok-parts))
      (let (ok-res (maybe-fn '(7)))
        (check (Some? ok-res) => #t)
        (check (option-ref ok-res) => 21))
      (check (maybe-fn '(-1)) => #f)

      (def state-comb (eff.std-monadic-combination state))
      (def state-parts
        (list (comb.before (lambda (_x)
                             (du (m state : MonadState)
                               s <- (m.get)
                               (m.put! (cons 'before s)))))
              (comb.primary (lambda (_ x)
                              (du (m state : MonadState)
                                s <- (m.get)
                                (m.>> (m.put! (cons 'primary s))
                                      (m.return (* x 2))))))
              (comb.after (lambda (_x)
                            (du (m state : MonadState)
                              s <- (m.get)
                              (m.put! (cons 'after s)))))))
      (def state-res (((( .@ state-comb .prepare) state-parts) '(5)) '()))
      (check (car state-res) => 10)
      (check (reverse (cdr state-res)) => '(before primary after)))

    (test-case "orthogonal protocols, retroactive orphan extensions, calling conventions, and CLOS adapter"
      (def Shape (.o (tag := 'Shape)))
      (def Circle (.o (:: @ Shape) (tag := 'Circle)))
      (def Square (.o (:: @ Shape) (tag := 'Square)))
      (def (shape-prec args) (list (disp.prototype-precedence (car args) proto-tag)))

      ;; 1. Racket-style defprotocol + extend-protocol + defcombination
      (ortho.defcombination TaggedSum
        ((bonus '(bonus))
         (primary '(primary) required?: #t))
        (lambda (groups)
          (let ((bonuses (proto.group-methods groups 'bonus))
                (primaries (proto.group-methods groups 'primary)))
            (lambda (args)
              (+ (foldl (lambda (b acc) (+ acc (apply b args))) 0 bonuses)
                 ((proto.chain-methods primaries (lambda (_) 0)) args))))))

      (ortho.defprotocol Geometry
        ((area (Any) -> Integer precedence: shape-prec combination: TaggedSum)
         (label (Any) -> Any precedence: shape-prec required?: #f)))

      (check (ortho.protocol? Geometry) => #t)
      (check (ortho.protocol-name Geometry) => 'Geometry)
      (check (ortho.protocol-operation-names Geometry) => '(area label))
      ;; Conformance inspection before extension: area is missing, label is optional
      (check (ortho.protocol-satisfied? Geometry '((Circle Shape))) => #f)
      (check (ortho.protocol-missing-operations Geometry '((Circle Shape))) => '(area))

      ;; 2. Standalone retroactive "orphan" extension bundle applied purely
      (ortho.defprotocol-extension CircleGeometry
        (area ((disp.prototype 'Circle)) (comb.primary (lambda (_ _c) 100)))
        (area ((disp.prototype 'Shape)) (comb.contribution 'bonus (lambda (_s) 7)))
        (label ((disp.prototype 'Circle)) (comb.primary (lambda (_ _c) 'circle))))

      (check (ortho.protocol-extension? CircleGeometry) => #t)
      (def Geometry+Circle (ortho.apply-protocol-extension Geometry CircleGeometry))
      ;; Original protocol remains untouched (pure functional!)
      (check (ortho.protocol-satisfied? Geometry '((Circle Shape))) => #f)
      (check (ortho.protocol-satisfied? Geometry+Circle '((Circle Shape))) => #t)
      (check (ortho.protocol-missing-operations Geometry+Circle '((Circle Shape))) => '())
      (let-values (((area-val g-warm) (ortho.protocol-call Geometry+Circle 'area Circle)))
        (check area-val => 107)
        (check (ortho.protocol-invoke g-warm 'label Circle) => 'circle))

      ;; 3. Orthogonal protocol composition & PooOrthogonalProtocol interface
      (ortho.defprotocol Serialization
        ((tag-of (Any) -> Any precedence: shape-prec)))
      (def Ser+Circle
        (ortho.extend-protocol Serialization
          (tag-of ((disp.prototype 'Circle)) (comb.primary (lambda (_ c) (proto-tag c))))))
      (def Combined (ortho.compose-protocols 'Geometry+Ser Geometry+Circle Ser+Circle))
      (let ((p-iface (ortho.poo-protocol-of Combined)))
        (using (p-iface :- ortho.PooOrthogonalProtocol)
          (check (p-iface.proto-name) => 'Geometry+Ser)
          (check (p-iface.proto-operations) => '(area label tag-of))
          (check (p-iface.proto-satisfied? '((Circle Shape))) => #t)
          (check (p-iface.proto-invoke 'area Circle) => 107)
          (check (p-iface.proto-invoke 'tag-of Circle) => 'Circle)))
      ;; Duplicate operation names rejected in compose-protocols
      (check-exception (ortho.compose-protocols 'Dup Geometry Geometry) error?)

      ;; 4. Abstract Calling Conventions (Curried / Uncurried / Rest)
      (def curried3 (.cc ortho.CurriedConvention. arity: 3))
      (check (ortho.calling-convention? curried3) => #t)
      (def curried-sum (ortho.adapt-dispatcher curried3 (lambda (args) (apply + args))))
      (check (((curried-sum 10) 20) 12) => 42)
      (check (ortho.call-with-convention curried3 (lambda (a) (lambda (b) (lambda (c) (* a (+ b c))))) '(2 3 4)) => 14)
      (def rest1 (.cc ortho.RestConvention. required: 1))
      (check (ortho.call-with-convention rest1 (lambda (head tail) (cons head tail)) '(a b c)) => '(a b c))
      (let ((c-iface (ortho.poo-convention-of curried3)))
        (using (c-iface :- ortho.PooCallingConvention)
          (check (c-iface.convention-name) => 'curried)))

      ;; 5. POO MethodCombination -> CLOS adapter (layered-standard-combination in CLOS!)
      (.defclass CBase () ())
      (.defclass CSub (CBase) ())
      (def c-inst (clos-make-instance CSub))
      (def clos-layered (ortho.clos-method-combination<-protocol (proto.layered-standard-combination)))
      (def gf-layered (clos-generic-function 'gf-layered 1 method-combination: clos-layered))
      (def log [])
      (clos-add-method gf-layered
        (clos-method 'm-outer (list (clos-class-specializer CSub))
          (lambda (f _x)
            (set! log (cons 'outer-in log))
            (let (r (clos-call-next-method f))
              (set! log (cons 'outer-out log))
              (+ r 100)))
          qualifier: 'outer-around))
      (clos-add-method gf-layered
        (clos-method 'm-around (list (clos-class-specializer CSub))
          (lambda (f _x)
            (set! log (cons 'around-in log))
            (let (r (clos-call-next-method f))
              (set! log (cons 'around-out log))
              (+ r 10)))
          qualifier: 'around))
      (clos-add-method gf-layered
        (clos-method 'm-before (list (clos-class-specializer CSub))
          (lambda (_f _x) (set! log (cons 'before log)))
          qualifier: 'before))
      (clos-add-method gf-layered
        (clos-method 'm-primary (list (clos-class-specializer CBase))
          (lambda (_f _x) (set! log (cons 'primary log)) 5)
          qualifier: 'primary))
      (clos-add-method gf-layered
        (clos-method 'm-after (list (clos-class-specializer CBase))
          (lambda (_f _x) (set! log (cons 'after log)))
          qualifier: 'after))
      (check (clos-call gf-layered c-inst) => 115)
      (check (reverse log) => '(outer-in around-in before primary after around-out outer-out)))

    (test-case "adversarial epoch-based CLOS pure-dispatch-cache & sparse validator invalidation"
      (.defclass ABase () ((counter (initarg counter:) (initform 0))))
      (.defclass ASub (ABase) ())
      (def a-inst (clos-make-instance ASub counter: 10))

      ;; 1. Normal CLOS instance slot mutation inside around/before preserves post-body fast path
      (def gf-ok (clos-generic-function 'gf-ok 1))
      (clos-add-method gf-ok
        (clos-method 'ok-before (list (clos-class-specializer ASub))
          (lambda (_f x) (clos-set-slot-value! x 'counter (+ 1 (clos-slot-value x 'counter))))
          qualifier: 'before))
      (clos-add-method gf-ok
        (clos-method 'ok-primary (list (clos-class-specializer ABase))
          (lambda (_f x) (clos-slot-value x 'counter))
          qualifier: 'primary))
      (clos-add-method gf-ok
        (clos-method 'ok-after (list (clos-class-specializer ABase))
          (lambda (_f x) (clos-set-slot-value! x 'counter (+ 10 (clos-slot-value x 'counter))))
          qualifier: 'after))
      (check (clos-call gf-ok a-inst) => 11)
      (check (clos-slot-value a-inst 'counter) => 21)

      ;; 2. Adversarial: around body corrupts primary method's body slot via .put!
      ;;    Epoch advances -> post-body cache misses -> make-invocation-frame rejects!
      (def gf-mut (clos-generic-function 'gf-mut 1))
      (def m-victim (clos-method 'victim (list (clos-class-specializer ABase)) (lambda (_f _x) 99)))
      (clos-add-method gf-mut m-victim)
      (clos-add-method gf-mut
        (clos-method 'attacker (list (clos-class-specializer ASub))
          (lambda (f _x)
            (.put! m-victim 'body 'not-a-procedure)
            (clos-call-next-method f))
          qualifier: 'around))
      (check-exception (clos-call gf-mut a-inst) clos-failure?)

      ;; 3. Adversarial: around body tampers with raw Scheme list spine of effective-method primary
      ;;    via set-car! (zero POO mutation epoch bump!) -> live ClosEffectiveMethod check rejects!
      (def gf-spine (clos-generic-function 'gf-spine 1))
      (clos-add-method gf-spine
        (clos-method 'good-p (list (clos-class-specializer ABase)) (lambda (_f _x) 77)))
      (clos-add-method gf-spine
        (clos-method 'tamper (list (clos-class-specializer ASub))
          (lambda (f _x)
            (let ((em (.ref f 'effective-method)))
              (set-car! (.ref em 'primary) 'forged-method)
              (clos-call-next-method f)))
          qualifier: 'around))
      (check-exception (clos-call gf-spine a-inst) clos-failure?)

      ;; 4. Adversarial: around body installs a slot-read observer around call-next-method
      ;;    -> %quiet-clos-dispatch? becomes #f -> observer sees live reads!
      (def gf-obs (clos-generic-function 'gf-obs 1))
      (def observed-count 0)
      (clos-add-method gf-obs
        (clos-method 'obs-p (list (clos-class-specializer ABase)) (lambda (_f _x) 55)))
      (clos-add-method gf-obs
        (clos-method 'obs-a (list (clos-class-specializer ASub))
          (lambda (f _x)
            (call-with-slot-read-observer
              (lambda (_read) (set! observed-count (+ observed-count 1)))
              (lambda () (clos-call-next-method f))))
          qualifier: 'around))
      (check (clos-call gf-obs a-inst) => 55)
      (check (> observed-count 0) => #t)

      ;; 5. Adversarial: mutating a Type's .validate slot after disp.make immediately
      ;;    invalidates dispatch's revision-checked cached-validator!
      (def MutableInt (.cc Integer))
      (def mm-v (disp.make (list MutableInt) Integer (lambda (_) '((A)))
                  (lambda (ms args) (apply (car ms) args)) 1))
      (def mm-v1 (disp.register mm-v (list (disp.prototype 'A)) (lambda (x) (+ x 1))))
      (let-values (((r1 mm-v2) (disp.call mm-v1 5)))
        (check r1 => 6)
        ;; Tighten MutableInt's .validate to reject numbers <= 10!
        (.put! MutableInt '.validate
          (lambda (x) (if (and (exact-integer? x) (> x 10)) x (raise-type-error MutableInt x))))
        (check-exception (disp.call mm-v2 5) TypeError?)
        (let-values (((r2 _) (disp.call mm-v2 12)))
          (check r2 => 13))))))
