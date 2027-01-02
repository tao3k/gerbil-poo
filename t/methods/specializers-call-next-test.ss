;;; -*- Gerbil -*-
;;; SPDX-FileCopyrightText: 2026 tao3k team and Contributors
;;;
;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later

;;; Unit and adversarial tests for generalized specializers (EQL & Cecil-style
;;; predicate dispatch over sparse MethodIndex), direct-style zero-capture
;;; algebraic CallNext / NextMethod? with tail-equivalence validation,
;;; continuation-mark tracing, optional/keyword/curried-required calling
;;; conventions, arbitrary-depth plain-chain slot compilation, and weak evidence
;;; cache invalidation.

(import :std/test
        (only-in :std/error error-message)
        :clan/poo/object
        (only-in :clan/poo/object/slot-observation %call-with-recorded-slot-reads)
        (only-in :clan/poo/mop/prototype Any)
        :clan/poo/number
        (prefix-in :clan/poo/mop/methods/combination comb.)
        (prefix-in :clan/poo/mop/methods/protocol proto.)
        (prefix-in :clan/poo/mop/methods/conventions conv.)
        (prefix-in :clan/poo/mop/methods/effects eff.)
        (prefix-in :clan/poo/mop/methods/dispatch disp.)
        (prefix-in :clan/poo/mop/methods/specializers spec.)
        (prefix-in :clan/poo/mop/methods/subjective subj.)
        (prefix-in :clan/poo/mop/methods/orthogonal orth.))

(export specializers-call-next-test)

(def (error-message-contains? substr)
  (lambda (e)
    (let (msg (with-catch (lambda (_) "") (lambda () (error-message e))))
      (and (string? msg) (string-contains msg substr) #t))))

(def (tagged-precedence args)
  (map (lambda (x)
         (cond
           ((pair? x) (car x))
           ((number? x) '(Number))
           (else '(Value))))
       args))

(def specializers-call-next-test
  (test-suite "LTUO Ch. 9 generalized specializers, direct CallNext, conventions, and plain-chain assembly"

    (test-case "generalized specializers: eql > predicate > prototype > any, conjunctions, and sparse pruning"
      ;; Native :std/interface PooSpecializer + strict rank hierarchy
      (def s-any (spec.any-spec))
      (def s-animal (spec.proto-spec 'Animal))
      (def s-dog (spec.proto-spec 'Dog))
      (def pos? (lambda (x) (> (cdr x) 0)))
      (def even-val? (lambda (x) (even? (cdr x))))
      (def s-pred-animal (spec.pred-spec 'Animal pos?))
      (def s-pred-dog (spec.pred-spec 'Dog pos?))
      (def s-and-dog (spec.and-spec 'Dog pos? even-val?))
      (def s-and-nested (spec.pred-spec s-pred-dog even-val?))
      (def s-eql-dog (spec.eql-spec (cons '(Dog Animal) 42) base: 'Dog))
      (def s-eql-any (spec.eql-spec (cons '(Dog Animal) 42)))

      (def cpl '(Dog Animal))
      (check (spec.specializer-rank s-eql-any) => 3)
      (check (spec.specializer-rank s-pred-dog) => 2)
      (check (spec.specializer-rank s-dog) => 1)
      (check (spec.specializer-rank s-any) => 0)
      (check (spec.specializer-before? s-eql-any s-and-dog cpl) => #t)
      (check (spec.specializer-before? s-eql-dog s-eql-any cpl) => #t)
      (check (spec.specializer-before? s-and-dog s-pred-dog cpl) => #t)
      (check (spec.specializer-before? s-pred-dog s-pred-animal cpl) => #t)
      (check (spec.specializer-before? s-pred-animal s-dog cpl) => #t)
      (check (spec.specializer-before? s-dog s-animal cpl) => #t)
      (check (spec.specializer-before? s-animal s-any cpl) => #t)
      ;; Nested predicate flattening agrees with and-spec
      (check (spec.specializer-equal? s-and-dog s-and-nested) => #t)
      ;; Native PooSpecializer interface
      (def iface (spec.poo-specializer-of s-and-dog))
      (using (iface : spec.PooSpecializer)
        (check (iface.spec-kind) => 'predicate)
        (check (iface.spec-rank) => 2)
        (check (iface.spec-matches? (cons cpl 4) cpl) => #t)
        (check (iface.spec-matches? (cons cpl 3) cpl) => #f))

      ;; Sparse MethodIndex pruning: Cat predicate MUST NEVER run when dispatching on Dog
      (def cat-pred-calls 0)
      (def cat-pred (lambda (x) (set! cat-pred-calls (+ cat-pred-calls 1)) (> (cdr x) 0)))
      (spec.defspecializer-generic classify (Any) -> Any
        precedence: tagged-precedence
        combination: (proto.simple-method-combination comb.collect))
      (def gf
        (spec.extend-specializer-generic classify
          (((spec.any-spec)) (comb.item (lambda (_) 'any)))
          (('Animal) (comb.item (lambda (_) 'animal)))
          (('Dog) (comb.item (lambda (_) 'dog)))
          (((spec.pred-spec 'Animal pos?)) (comb.item (lambda (_) 'animal-pos)))
          (((spec.pred-spec 'Dog pos?)) (comb.item (lambda (_) 'dog-pos)))
          (((spec.and-spec 'Dog pos? even-val?)) (comb.item (lambda (_) 'dog-pos-even)))
          (((spec.eql-spec (cons cpl 42) base: 'Dog)) (comb.item (lambda (_) 'dog-42)))
          (((spec.pred-spec 'Cat cat-pred)) (comb.item (lambda (_) 'cat-pos)))))

      (defvalues (r42 gf1) (spec.specializer-call gf (cons cpl 42)))
      (check r42 => '(dog-42 dog-pos-even dog-pos animal-pos dog animal any))
      (check cat-pred-calls => 0)
      (check (spec.specializer-invoke gf1 (cons cpl 3)) => '(dog-pos animal-pos dog animal any))
      (check (spec.specializer-invoke gf1 (cons cpl -1)) => '(dog animal any))
      (check cat-pred-calls => 0)

      ;; Distinct eql specializers sharing base key 'any stay independent under register & erase
      (def eql-gf
        (spec.make-specializer-generic (list Integer) Any
          (lambda (_) '((Integer)))
          combination: proto.StandardCombination.))
      (set! eql-gf (spec.specializer-register eql-gf (list (spec.eql-spec 0)) (comb.primary (lambda (_ n) 'zero))))
      (set! eql-gf (spec.specializer-register eql-gf (list (spec.eql-spec 1)) (comb.primary (lambda (_ n) 'one))))
      (set! eql-gf (spec.specializer-register eql-gf (list (spec.any-spec)) (comb.primary (lambda (_ n) 'other))))
      (check (spec.specializer-invoke eql-gf 0) => 'zero)
      (check (spec.specializer-invoke eql-gf 1) => 'one)
      (check (spec.specializer-invoke eql-gf 7) => 'other)
      ;; Replace exact (eql 0) without clobbering (eql 1)
      (set! eql-gf (spec.specializer-register eql-gf (list (spec.eql-spec 0)) (comb.primary (lambda (_ n) 'nil-zero))))
      (check (spec.specializer-invoke eql-gf 0) => 'nil-zero)
      (check (spec.specializer-invoke eql-gf 1) => 'one)
      ;; Erase (eql 0) falls back to any while keeping (eql 1)
      (set! eql-gf (spec.specializer-erase eql-gf (list (spec.eql-spec 0))))
      (check (spec.specializer-invoke eql-gf 0) => 'other)
      (check (spec.specializer-invoke eql-gf 1) => 'one)

      ;; Custom arg-order reverses 2-axis lexicographic priority
      (def gf-lr
        (spec.make-specializer-generic (list Any Any) Any tagged-precedence
          combination: proto.StandardCombination. arg-order: '(0 1)))
      (def gf-rl
        (spec.make-specializer-generic (list Any Any) Any tagged-precedence
          combination: proto.StandardCombination. arg-order: '(1 0)))
      (for-each
        (lambda (setter)
          (setter (list 'Dog 'Any) (comb.primary (lambda (_ a b) 'left-wins)))
          (setter (list 'Any 'Cat) (comb.primary (lambda (_ a b) 'right-wins))))
        (list (lambda (p c) (set! gf-lr (spec.specializer-contribute gf-lr p c)))
              (lambda (p c) (set! gf-rl (spec.specializer-contribute gf-rl p c)))))
      (check (spec.specializer-invoke gf-lr (cons '(Dog Any) 1) (cons '(Cat Any) 1)) => 'left-wins)
      (check (spec.specializer-invoke gf-rl (cons '(Dog Any) 1) (cons '(Cat Any) 1)) => 'right-wins))

    (test-case "direct-style zero-capture algebraic CallNext, NextMethod?, tail validation, and mark tracing"
      ;; 1. Direct-style around/before/primary/after with replacement args scoping
      (def trace '())
      (def direct-comb (eff.direct-call-next-combination))
      (def gf
        (spec.make-specializer-generic (list Any) Any tagged-precedence
          combination: direct-comb))
      (set! gf
        (spec.extend-specializer-generic gf
          (('Dog)
           (comb.around
             (lambda (x)
               (set! trace (cons (list 'around (eff.next-method?) (cdr x)) trace))
               ;; Around replaces argument payload from 5 -> 15; flows to before/primary/after!
               (eff.call-next (cons (car x) (+ (cdr x) 10))))))
          (('Dog)
           (comb.before
             (lambda (x)
               (set! trace (cons (list 'before (cdr x)) trace)))))
          (('Dog)
           (comb.primary
             (lambda (x)
               (set! trace (cons (list 'dog-primary (eff.next-method?) (cdr x)) trace))
               ;; Primary replaces argument payload 15 -> 30; affects next primary ONLY, NOT after!
               (+ 1 (eff.call-next (cons (car x) (* (cdr x) 2)))))))
          (('Animal)
           (comb.primary
             (lambda (x)
               (set! trace (cons (list 'animal-primary (eff.next-method?) (cdr x)) trace))
               (cdr x))))
          (('Dog)
           (comb.after
             (lambda (x)
               (set! trace (cons (list 'after (cdr x)) trace)))))))
      (def res (spec.specializer-invoke gf (cons '(Dog Animal) 5)))
      (check res => 31)
      (check (reverse trace) =>
        '((around #t 5)
          (before 15)
          (dog-primary #t 15)
          (animal-primary #f 30)
          (after 15)))

      ;; 2. LTUO Ch. 9 Hard Exercise: tail-equivalence replacement validator
      ;; Two methods: m-even (only when even?), m-base (always).
      ;; Inside m-even, replacing 4 -> 6 keeps tail [m-base] -> ALLOWED.
      ;; Inside m-even, replacing 4 -> 3 also keeps tail [m-base] (even though m-even
      ;; itself wouldn't match 3!) -> ALLOWED by tail equivalence!
      ;; Inside m-top, replacing 4 -> -1 changes tail from [m-pos, m-base] to [m-base] -> REJECTED!
      (def m-base (comb.primary (lambda (n) (+ n 100))))
      (def m-pos  (comb.primary (lambda (n) (+ 10 (eff.call-next (- n 1))))))
      (def m-top  (comb.primary (lambda (n)
                                  (if (= n 99)
                                    (eff.call-next -1) ;; invalid: drops m-pos from tail!
                                    (eff.call-next 5))))) ;; valid: tail [m-pos, m-base] unchanged!
      (def (tail-applicable new-args phase)
        (def n (car new-args))
        (if (eq? phase 'primary)
          (cond
            ((>= n 50) (list (.@ m-top body) (.@ m-pos body) (.@ m-base body)))
            ((> n 0)   (list (.@ m-pos body) (.@ m-base body)))
            (else      (list (.@ m-base body))))
          '()))
      (def tail-comb
        (eff.direct-call-next-combination
          validate-replacement: (eff.make-tail-replacement-validator tail-applicable)))
      (def tail-fn (proto.combiner-of tail-comb))
      ;; 50 -> m-top replaces with 5 (m-top wouldn't match 5, but tail [m-pos, m-base] matches!)
      ;; -> m-pos replaces 5 with 4 (tail [m-base] matches!) -> m-base(4) = 104 -> +10 = 114
      (check (tail-fn (list m-top m-pos m-base) '(50)) => 114)
      ;; 99 -> m-top tries to replace with -1 (tail becomes [m-base] != [m-pos, m-base]) -> REJECTED!
      (check-exception (tail-fn (list m-top m-pos m-base) '(99))
        (error-message-contains? "changed applicable method tail"))

      ;; 3. O(1) Continuation-mark tracing (no global mutable stack, exception-safe)
      (def observed-marks #f)
      (def traced-comb (eff.trace-combination 'outer-op base: proto.StandardCombination.))
      (def traced-inner (eff.trace-combination 'inner-op base: proto.StandardCombination.))
      (def inner-fn (proto.combiner-of traced-inner))
      (def outer-fn (proto.combiner-of traced-comb))
      (check (eff.current-method-trace) => '())
      (def out-val
        (outer-fn
          (list (comb.primary
                  (lambda (_ x)
                    (inner-fn
                      (list (comb.primary
                              (lambda (_ y)
                                (set! observed-marks (eff.current-method-trace))
                                (+ x y))))
                      (list (* x 2))))))
          '(7)))
      (check out-val => 21)
      (check observed-marks => '((inner-op 14) (outer-op 7)))
      (check (eff.current-method-trace) => '()))

    (test-case "optional/keyword/rest/curried-required calling conventions & GenericWithConvention."
      ;; 1. Uncurried optional + keyword + rest convention
      (def opt-kw
        (conv.make-optional-keyword-convention 1
          optional-defaults: '(10 20)
          keywords: '((color: . black) (bold: . #f))
          rest?: #t))
      (def opt-kw-fn
        (orth.make-generic-with-convention opt-kw
          (lambda (canon)
            (conv.call-with-convention opt-kw
              (lambda (req o1 o2 kws rest)
                (list req o1 o2 (cdr (assq color: kws)) (cdr (assq bold: kws)) rest))
              canon))))
      (check (orth.convention-generic-invoke opt-kw-fn 'box) => '(box 10 20 black #f ()))
      (check (orth.convention-generic-invoke opt-kw-fn 'box 1 color: 'red) => '(box 1 20 red #f ()))
      (check (orth.convention-generic-invoke opt-kw-fn 'box 1 2 bold: #t 'extra1 'extra2)
        => '(box 1 2 black #t (extra1 extra2)))
      (check-exception (orth.convention-generic-invoke opt-kw-fn 'box unknown: 1)
        (error-message-contains? "unknown keyword"))
      (check-exception (orth.convention-generic-invoke opt-kw-fn)
        (error-message-contains? "insufficient required"))

      ;; 2. Curried-required + optional + keyword convention composed with DirectCallNextCombination.
      (def curried-kw
        (conv.make-optional-keyword-convention 2
          optional-defaults: '(1)
          keywords: '((scale: . 1))
          curried-required?: #t))
      (def curried-comb (eff.direct-call-next-combination convention: curried-kw))
      (def curried-combine (proto.combiner-of curried-comb))
      (def methods
        (list (comb.primary
                (lambda (a)
                  (lambda (b)
                    (lambda (opt kws)
                      (+ 100 (eff.call-next a b (+ opt 5) kws))))))
              (comb.primary
                (lambda (a)
                  (lambda (b)
                    (lambda (opt kws)
                      (* (cdr (assq scale: kws)) (+ a b opt))))))))
      (def gw (orth.make-generic-with-convention curried-kw
                (lambda (canon) (curried-combine methods canon))))
      (def entry (orth.convention-generic-call gw))
      ;; (((entry 2) 3) 4 scale: 10) -> opt becomes 9 -> 10*(2+3+9) = 140 -> +100 = 240
      (check (((entry 2) 3) 4 scale: 10) => 240)
      ;; Missing optional uses default 1 -> opt becomes 6 -> 1*(2+3+6) = 11 -> +100 = 111
      (check (((entry 2) 3)) => 111))

    (test-case "arbitrary-depth plain-chain slot compilation & weak evidence invalidation parity"
      ;; 1. 3-level inheritance chain with 10 slots (exceeding 4-slot plain-root cap),
      ;;    mixing constant specs and child $self-slot-spec overrides.
      (def gp (.o (a := 1) (b := 2) (c := 3) (d := 4)))
      (def parent (.o (:: @ gp) (e := 5) (f := 6) (b := 20)))
      (def child (.o (:: @ parent) (g := 7) (h := 8) (i := 9) c: (+ (.@ @ a) (.@ @ b))))
      ;; Trigger first-demand on constant slot `g`, then overridden self-slot `c`, then inherited `d`.
      (check (.ref child 'g) => 7)
      (check (.ref child 'c) => 21)
      (check (.ref child 'b) => 20)
      (check (.ref child 'd) => 4)
      (check (.ref child 'i) => 9)
      ;; Also test first-demand directly on a self-slot that overrides a parent constant slot.
      (def child2 (.o (:: @ parent) (g := 7) (h := 8) (i := 9) b: (+ (.@ @ a) (.@ @ e))))
      (check (.ref child2 'b) => 6)
      (check (.ref child2 'g) => 7)

      ;; 2. OrthogonalProtocol warm identity preservation + observation bypass
      (def prec (lambda (xs) (list (list (car xs) 'Shape))))
      (def p0
        (orth.make-protocol 'Geo
          (list (orth.protocol-operation 'op1 (list Any) Any prec)
                (orth.protocol-operation 'op2 (list Any) Any prec)
                (orth.protocol-operation 'area (list Any) Any prec))))
      (def p1 (orth.protocol-extend p0 'area (list (disp.prototype 'Circle))
                (comb.primary (lambda (_ x) 314))))
      (defvalues (v1 p2) (orth.protocol-call p1 'area 'Circle))
      (check v1 => 314)
      ;; Warm hit MUST preserve exact protocol object identity (zero rewrite)
      (defvalues (v2 p3) (orth.protocol-call p2 'area 'Circle))
      (check v2 => 314)
      (check (eq? p3 p2) => #t)
      ;; Under active slot-read observation, evidence fast path MUST be bypassed
      (defvalues (obs-val reads)
        (%call-with-recorded-slot-reads
          (lambda () (orth.protocol-invoke p2 'area 'Circle))))
      (check obs-val => 314)
      (check (pair? reads) => #t)

      ;; 3. SubjectiveGeneric observation bypass
      (def sg0
        (subj.subjective-contribute
          (subj.prepared-subjective-standard 'first Any (list Any) Any
            (lambda (s) (list s 'Default)) prec)
          (disp.prototype 'Dark) (list (disp.prototype 'Circle))
          (comb.primary (lambda (_ s x) 77))))
      (defvalues (sv1 sg1) (subj.subjective-call sg0 'Dark 'Circle))
      (check sv1 => 77)
      (defvalues (sv2 sreads)
        (%call-with-recorded-slot-reads
          (lambda () (let-values (((r _) (subj.subjective-call sg1 'Dark 'Circle))) r))))
      (check sv2 => 77)
      (check (pair? sreads) => #t))))
