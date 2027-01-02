;;; -*- Gerbil -*-
;;; SPDX-FileCopyrightText: 2026 tao3k team and Contributors
;;;
;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later

;;; Tests for:
;;; 1. Pure functional retroactive generic extension (eager snapshot vs lazy
;;;    open-recursion fixpoint, lazy method factories, combinator lifting,
;;;    dynamic Reader-Monad suite scoping, and declarative macros).
;;; 2. BETA single-inheritance suffix vs Newspeak flattened-mixin nested family
;;;    semantics (equivalences + diamond/non-monotonic counter-examples) and
;;;    structural `FamilyContract.` verification.
;;; 3. `%make-plain-object` fast-path parity & `:init!` customization fallback,
;;;    7-arg `make-slot-read` provenance preservation, and `NestedFamily.`
;;;    lock-free MRU consistency.

(import :std/test
        (prefix-in (only-in :gerbil/runtime/mop find-method bind-method!) rt.)
        ../../object
        (only-in ../../object/slot-observation make-slot-read slot-read-key slot-read-value)
        (only-in ../../type Type String Symbol)
        (prefix-in ../../mop/methods/protocol proto.)
        (prefix-in ../../mop/methods/combination comb.)
        (prefix-in ../../mop/methods/dictionaries dict.)
        (prefix-in ../../mop/methods/families fam.)
        (prefix-in ../../mop/methods/family-contracts fcon.)
        (prefix-in ../../mop/methods/retroactive retro.))

(export retroactive-and-family-semantics-test)

(def (tagged-expr? tag)
  (lambda (args)
    (and (pair? args) (null? (cdr args))
         (pair? (car args)) (eq? (caar args) tag))))

(def (any-single-arg? args)
  (and (pair? args) (null? (cdr args))))

(def retroactive-and-family-semantics-test
  (test-suite "pure functional retroactive generics, BETA/Newspeak family semantics, and fast paths"

    (test-case "pure functional retroactive extension: eager snapshot isolation vs lazy open-recursion fixpoint"
      (def ListComb (proto.simple-method-combination comb.collect))
      (def SumComb (proto.simple-method-combination comb.sum))

      ;; Base expression suite: handles (lit n) and (add a b) via mutual open recursion.
      (retro.defopen-suite BaseExprSuite
        ((eval proto.StandardCombination.)
         (tags ListComb))
        (eval primary: (tagged-expr? 'lit) (self next expr)
          (cadr expr))
        (eval primary: (tagged-expr? 'add) (self next expr)
          (+ (retro.suite-invoke self 'eval (cadr expr))
             (retro.suite-invoke self 'eval (caddr expr))))
        (tags (tagged-expr? 'lit) (self expr) 'lit)
        (tags (tagged-expr? 'add) (self expr)
          (list 'add
                (retro.suite-invoke self 'tags (cadr expr))
                (retro.suite-invoke self 'tags (caddr expr)))))

      ;; Close base suite both eagerly and lazily before any retroactive extension.
      (def eager-base (retro.suite-close-eager BaseExprSuite))
      (def lazy-base (retro.suite-close-lazy BaseExprSuite))
      (check (retro.open-suite? BaseExprSuite) => #t)
      (check (retro.closed-suite? eager-base) => #t)
      (check (retro.closed-suite-mode eager-base) => 'eager)
      (check (retro.closed-suite-mode lazy-base) => 'lazy)

      ;; Parity without retroactive extension.
      (def base-expr '(add (lit 10) (lit 32)))
      (check (retro.suite-invoke eager-base 'eval base-expr) => 42)
      (check (retro.suite-invoke lazy-base 'eval base-expr) => 42)
      (check (retro.suite-invoke eager-base 'tags base-expr)
             => '((add (lit) (lit))))
      (check (retro.suite-invoke lazy-base 'tags base-expr)
             => '((add (lit) (lit))))

      ;; Pure functional retroactive extension adding (mul a b) and an around
      ;; logging/scaling wrapper WITHOUT mutating BaseExprSuite or eager-base!
      (def ExtendedExprSuite
        (retro.extend-open-suite BaseExprSuite
          (eval primary: (tagged-expr? 'mul) (self next expr)
            (* (retro.suite-invoke self 'eval (cadr expr))
               (retro.suite-invoke self 'eval (caddr expr))))
          (tags (tagged-expr? 'mul) (self expr)
            (list 'mul
                  (retro.suite-invoke self 'tags (cadr expr))
                  (retro.suite-invoke self 'tags (caddr expr))))))

      ;; Original base suite and already-closed eager snapshot remain isolated.
      (check (length (retro.open-suite-methods BaseExprSuite)) => 4)
      (check (length (retro.open-suite-methods ExtendedExprSuite)) => 6)
      (def mixed-expr '(add (lit 2) (mul (lit 4) (lit 5))))
      (check-exception (retro.suite-invoke eager-base 'eval mixed-expr) true)
      (check-exception (retro.suite-invoke lazy-base 'eval mixed-expr) true)

      ;; Extended lazy fixpoint: earlier `add` method AUTOMATICALLY dispatches
      ;; its recursive `(suite-invoke self 'eval ...)` to the retroactively added `mul`!
      (def lazy-ext (retro.suite-close-lazy ExtendedExprSuite))
      (def eager-ext (retro.suite-close-eager ExtendedExprSuite))
      (check (retro.suite-invoke lazy-ext 'eval mixed-expr) => 22)
      (check (retro.suite-invoke eager-ext 'eval mixed-expr) => 22)
      (check (retro.suite-invoke lazy-ext 'tags mixed-expr)
             => '((add (lit) ((mul (lit) (lit))))))

      ;; Pure functional `closed-suite-extend` + `suite-transform-combination` + `suite-merge`.
      (def scaled-suite
        (retro.suite-transform-combination ExtendedExprSuite 'eval
          (lambda (comb) (dict.map-result-combination comb (lambda (v) (* v 10))))))
      (def scaled-closed (retro.suite-close-lazy scaled-suite))
      ;; Note: recursive calls inside `eval` also scale through the fixpoint:
      ;; lit 2 -> 20, lit 4 -> 40, lit 5 -> 50, mul -> (40*50)*10 = 20000, add -> (20+20000)*10 = 200200!
      (check (retro.suite-invoke scaled-closed 'eval mixed-expr) => 200200)

      ;; Direct lazy factory forcing: eager forces unused factories at close time,
      ;; lazy forces ONLY matched factories and memoizes them (at most once).
      (def forced-log '())
      (def FactorySuite
        (retro.make-open-suite 'FactorySuite
          (list (cons 'score SumComb))
          (list
            (retro.retro-method-lazy 'score
              (lambda (args) (eq? (car args) 'a))
              (lambda ()
                (set! forced-log (cons 'a forced-log))
                (lambda (_suite _x) 10)))
            (retro.retro-method-lazy 'score
              (lambda (args) (eq? (car args) 'b))
              (lambda ()
                (set! forced-log (cons 'b forced-log))
                (lambda (_suite _x) 20))))))

      (def lazy-fac (retro.suite-close-lazy FactorySuite))
      (check forced-log => '())
      (check (retro.suite-invoke lazy-fac 'score 'a) => 10)
      (check forced-log => '(a))
      ;; Repeated call hits memoized cell — not forced a second time; 'b never forced!
      (check (retro.suite-invoke lazy-fac 'score 'a) => 10)
      (check forced-log => '(a))

      ;; Eager close forces BOTH factories immediately at close time.
      (set! forced-log '())
      (def eager-fac (retro.suite-close-eager FactorySuite))
      (check (length forced-log) => 2)
      (check (retro.suite-invoke eager-fac 'score 'b) => 20)

      ;; Dynamic Reader-Monad scoping (`with-suite`, `with-extended-suite`, `open-invoke`)
      ;; and native :std/interface dispatch.
      (check
        (retro.with-suite lazy-ext
          (list
            (retro.open-invoke 'eval mixed-expr)
            (retro.with-extended-suite lazy-ext
              ((eval primary: (tagged-expr? 'neg) (self next expr)
                 (- (retro.suite-invoke self 'eval (cadr expr)))))
              (retro.open-invoke 'eval '(add (lit 10) (neg (mul (lit 2) (lit 3))))))
            ;; Outer scope restored cleanly after dynamic extension exits!
            (retro.open-invoke 'eval '(lit 9))))
        => '(22 4 9))

      (def os-iface (retro.poo-open-suite-of ExtendedExprSuite))
      (using (os-iface : retro.PooOpenGenericSuite)
        (check (os-iface.suite-name) => 'BaseExprSuite))
      (def cs-iface (retro.poo-closed-suite-of lazy-ext))
      (using (cs-iface : retro.PooClosedGenericSuite)
        (check (cs-iface.closed-mode) => 'lazy)
        (check (cs-iface.closed-call 'eval mixed-expr) => 22)))

    (test-case "LTUO Ch. 9 BETA single-inheritance suffix vs Newspeak flattened-mixin families and counter-examples"
      ;; 1. Single-inheritance all-suffix monotonic family -> matches BETA!
      (fam.deffamily BetaRoot () suffix?: #t
        (Node (F) (.o kind: 'root weight: 1)))
      (fam.deffamily BetaChild (BetaRoot) suffix?: #t
        (Node (F) (.o weight: 2 tag: 'child)))
      (fam.deffamily BetaLeaf (BetaChild) suffix?: #t
        (Node (F) (.o leaf?: #t)))

      (check (fam.family-suffix? BetaLeaf) => #t)
      (check (fam.family-single-inheritance? BetaLeaf) => #t)
      (check (fam.family-monotonic? BetaLeaf) => #t)
      (check (fam.family-tree-dag? BetaLeaf) => #t)
      (check (fam.family-precedence-names BetaLeaf) => '(BetaLeaf BetaChild BetaRoot))
      (check (fcon.family-matches-beta-suffix? BetaLeaf) => #t)
      (check (fcon.family-matches-newspeak-mixins? BetaLeaf) => #t)
      (def leaf-node (fam.family-instantiate BetaLeaf Node))
      (check (.@ leaf-node kind) => 'root)
      (check (.@ leaf-node weight) => 2)
      (check (.@ leaf-node tag) => 'child)
      (check (.@ leaf-node leaf?) => #t)

      ;; Counter-example A: non-monotonic `replace:` barrier violates BETA monotonicity.
      (fam.deffamily NonMonotonicChild (BetaRoot) suffix?: #t
        (Node replace: (F) (.o kind: 'replaced)))
      (check (fam.family-monotonic? NonMonotonicChild) => #f)
      (check (fcon.family-matches-beta-suffix? NonMonotonicChild) => #f)
      (check (.slot? (fam.family-member NonMonotonicChild 'Node) 'weight) => #f)

      ;; Counter-example B: conflicting unrelated suffix parents rejected by C4!
      (fam.deffamily SuffixA () suffix?: #t (X (F) (.o a: 1)))
      (fam.deffamily SuffixB () suffix?: #t (X (F) (.o b: 2)))
      (check-exception
        (fam.make-family 'ConflictingSuffix (list SuffixA SuffixB) '() suffix?: #t)
        true)

      ;; 2. Tree DAG (multiple parents, NO shared diamond ancestor) -> C4 == Newspeak flattened mixins!
      (fam.deffamily MixBaseL () (Elem (F) (.o left-base: #t)))
      (fam.deffamily MixL (MixBaseL) (Elem (F) (.o left: 1)))
      (fam.deffamily MixBaseR () (Elem (F) (.o right-base: #t)))
      (fam.deffamily MixR (MixBaseR) (Elem (F) (.o right: 2)))
      (fam.deffamily TreeCombined (MixL MixR)
        (Elem (F) (.o combined: #t)))
      (fam.deffamily TreeFlattened (MixL MixR) strategy: 'mixin-flatten
        (Elem (F) (.o combined: #t)))

      (check (fam.family-tree-dag? TreeCombined) => #t)
      (check (fcon.family-matches-newspeak-mixins? TreeCombined) => #t)
      (check (fam.family-precedence-names TreeCombined)
             => '(TreeCombined MixL MixBaseL MixR MixBaseR))
      (check (fam.family-precedence-names TreeFlattened)
             => '(TreeFlattened MixL MixBaseL MixR MixBaseR))
      ;; Not single inheritance, so NOT BETA single-inheritance:
      (check (fam.family-single-inheritance? TreeCombined) => #f)
      (check (fcon.family-matches-beta-suffix? TreeCombined) => #f)

      ;; 3. Counter-example C: Diamond DAG -> C4 != Newspeak flattened mixins!
      ;; Diamond: D -> [B, C], B -> [A], C -> [A].
      ;; C4 optimal order:            (DiamondC4 B C A)
      ;; Newspeak flattened order:    (DiamondFlat B A C) -> base A shadows C!
      (fam.deffamily DiaA () (Val (F) (.o v: 'from-A a?: #t)))
      (fam.deffamily DiaB (DiaA) (Val (F) (.o b?: #t)))
      (fam.deffamily DiaC (DiaA) (Val (F) (.o v: 'from-C c?: #t)))
      (fam.deffamily DiamondC4 (DiaB DiaC) (Val (F) (.o d?: #t)))
      (fam.deffamily DiamondFlat (DiaB DiaC) strategy: 'mixin-flatten (Val (F) (.o d?: #t)))

      (check (fam.family-tree-dag? DiamondC4) => #f)
      (check (fcon.family-matches-newspeak-mixins? DiamondC4) => #f)
      (check (fam.family-precedence-names DiamondC4) => '(DiamondC4 DiaB DiaC DiaA))
      (check (fam.family-precedence-names DiamondFlat) => '(DiamondFlat DiaB DiaA DiaC))
      ;; Behavioral divergence on diamond! C4 gives 'from-C; flattened gives 'from-A!
      (check (.@ (fam.family-member DiamondC4 'Val) v) => 'from-C)
      (check (.@ (fam.family-member DiamondFlat 'Val) v) => 'from-A))

    (test-case "FamilyContract structural verification and NestedFamily MRU consistency"
      (def SumComb (proto.simple-method-combination comb.sum))
      (fam.deffamily GraphBase () suffix?: #t
        (Node (F) (.o label: "n" weight: 1))
        (cost combine: SumComb (F)
          (comb.item (lambda (n) (.@ n weight)))))
      (fam.deffamily WeightedGraph (GraphBase) suffix?: #t
        (Node (F) (.o weight: 5))
        (cost combine: SumComb (F)
          (comb.item (lambda (n) 10))))
      (fam.deffamily BrokenReplaceGraph (GraphBase) suffix?: #t
        (Node replace: (F) (.o label: 999)))

      (fcon.deffamily-contract StrictGraphContract
        (monotonic?: #t all-suffix?: #t tree-only?: #t)
        (Node ((label String) (weight integer?)))
        (cost combined:))

      (check (fcon.family-contract? StrictGraphContract) => #t)
      (check (fcon.family-conforms? StrictGraphContract GraphBase) => #t)
      (check (fcon.family-conforms? StrictGraphContract WeightedGraph) => #t)
      (check (eq? (fcon.assert-family-conforms! StrictGraphContract WeightedGraph)
                  WeightedGraph) => #t)

      ;; BrokenReplaceGraph fails monotonicity AND label String contract AND missing weight!
      (check (fcon.family-conforms? StrictGraphContract BrokenReplaceGraph) => #f)
      (def vs (fcon.family-contract-violations StrictGraphContract BrokenReplaceGraph))
      (check (and (member '(non-monotonic BrokenReplaceGraph) vs) #t) => #t)
      (check (and (member '(slot-violation Node label) vs) #t) => #t)
      (check (and (member '(slot-violation Node weight) vs) #t) => #t)
      (check-exception (fcon.assert-family-conforms! StrictGraphContract BrokenReplaceGraph) true)

      ;; Interface dispatch on FamilyContract
      (def fc-iface (fcon.poo-family-contract-of StrictGraphContract))
      (using (fc-iface : fcon.PooFamilyContract)
        (check (fc-iface.contract-name) => 'StrictGraphContract)
        (check (fc-iface.contract-conforms? WeightedGraph) => #t))

      ;; Lock-free MRU consistency across alternating member lookups on WeightedGraph
      (def n1 (fam.family-member WeightedGraph 'Node))
      (def c1 (fam.family-member WeightedGraph 'cost))
      (def n2 (fam.family-member WeightedGraph 'Node))
      (def n3 (fam.family-member WeightedGraph 'Node))
      (def c2 (fam.family-member WeightedGraph 'cost))
      (check (eq? n1 n2) => #t)
      (check (eq? n2 n3) => #t)
      (check (eq? c1 c2) => #t)
      (check (c2 (fam.family-instantiate WeightedGraph Node)) => 15))

    (test-case "%make-plain-object fast path, :init! fallback, and 7-arg make-slot-read parity"
      ;; Verify plain `.o` constructs valid POO objects with exact inheritance & invalidation.
      (def Base (.o x: 10 y: 20))
      (def Child (.o (:: @ Base x) y: 99 z: (+ x y)))
      (check (.@ Child x) => 10)
      (check (.@ Child y) => 99)
      (check (.@ Child z) => 109)
      ;; Instance override (.put!) stays local to Base; prototype slot edit invalidates Child!
      (.put! Base 'x 50)
      (check (.@ Base x) => 50)
      (check (.@ Child z) => 109)
      (object-slots-set! Base
        (list (cons 'x ($constant-slot-spec 100))
              (cons 'y ($constant-slot-spec 20))))
      (check (.@ Child x) => 100)
      (check (.@ Child z) => 199)

      ;; Verify custom `:init!` on `object::t` disables `%make-plain-object` fast path
      ;; and invokes the customized initializer!
      (def init-calls 0)
      (def orig-init (rt.find-method object::t #f ':init!))
      (dynamic-wind
        (lambda ()
          (rt.bind-method! object::t ':init!
            (lambda (self . args)
              (set! init-calls (+ init-calls 1))
              (apply orig-init self args))
            #t))
        (lambda ()
          (check (object-construction-current?) => #f)
          (def o (.o a: 1 b: 2))
          (check (> init-calls 0) => #t)
          (check (.@ o a) => 1)
          (check (.@ o b) => 2))
        (lambda ()
          (rt.bind-method! object::t ':init! orig-init #t)))
      (check (object-construction-current?) => #t)

      ;; Verify 7-argument `make-slot-read` retains exact field semantics and unissued status.
      (def raw-read (make-slot-read Base 'x (object-revision Base) #f 100 '() (lambda () #t)))
      (check (slot-read-key raw-read) => 'x)
      (check (slot-read-value raw-read) => 100)
      (check (object-read-issued? raw-read) => #f))))
