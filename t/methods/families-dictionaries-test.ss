;;; -*- Gerbil -*-
;;; SPDX-FileCopyrightText: 2026 tao3k team and Contributors
;;;
;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later

;;; Unit and adversarial tests for:
;;; 1. Nested prototype families & C4 diamond family composition (LTUO Ch. 9)
;;; 2. First-class method dictionaries (static witness vs dynamic dispatch parity)
;;; 3. Compositional MethodCombination combinator algebra & SubjectiveSpecializerGeneric
;;; 4. Pre-sorted specializer shape-bucket & bitmask subset cache soundness
;;; 5. Direct constant-slot fast path & spine-verified post-body ClosEffectiveMethod cache

(import :std/test
        (only-in :std/error error-message)
        :clan/poo/object
        (only-in :clan/poo/object/slot-observation %call-with-recorded-slot-reads)
        (only-in :clan/poo/mop/prototype Any element?)
        :clan/poo/mop
        :clan/poo/mop/clos/types
        :clan/poo/mop/clos/objects
        :clan/poo/mop/clos/dispatch
        :clan/poo/number
        (only-in :clan/poo/type SkewLens.)
        (prefix-in :clan/poo/mop/methods/combination comb.)
        (prefix-in :clan/poo/mop/methods/protocol proto.)
        (prefix-in :clan/poo/mop/methods/effects eff.)
        (prefix-in :clan/poo/mop/methods/dispatch disp.)
        (prefix-in :clan/poo/mop/methods/specializers spec.)
        (prefix-in :clan/poo/mop/methods/orthogonal orth.)
        (prefix-in :clan/poo/mop/methods/families fam.)
        (prefix-in :clan/poo/mop/methods/dictionaries dict.))

(export families-dictionaries-test)

(extern namespace: clan/poo/object make-constant-slot-thunk constant-slot-thunk?)

(def (error-message-contains? substr)
  (lambda (e)
    (let (msg (with-catch (lambda (_) "") (lambda () (error-message e))))
      (and (string? msg) (string-contains msg substr) #t))))

(def (tagged-prec args)
  (map (lambda (x) (if (pair? x) (car x) '(Value))) args))

(def families-dictionaries-test
  (test-suite "LTUO Ch. 9 nested families, method dictionaries, combination combinators, and cache soundness"

    (test-case "nested prototype families: mutually related members, C4 diamond composition, replace barrier, & SkewLens"
      ;; 1. Base family with two mutually related nested prototypes (Node & Edge)
      (fam.deffamily Graph ()
        (Node (f)
          (.o (kind := 'node)
              (label := 'unnamed)
              (connect := (lambda (self target)
                            (fam.family-instantiate f Edge
                              (from := self) (to := target))))))
        (Edge (f)
          (.o (kind := 'edge)
              (from := #f)
              (to := #f)
              (describe := (lambda (self)
                             (list (.@ self kind)
                                   (.@ (.@ self from) label)
                                   (.@ (.@ self to) label))))))
        ;; Method-combination-governed nested operation
        (summarize combine: (proto.simple-method-combination comb.collect) (f)
          (comb.item (lambda (x) (list 'graph x)))))

      ;; 2. Two independent extensions forming a diamond (Weighted omits Node, Labeled extends both)
      (fam.deffamily WeightedGraph (Graph)
        (Edge (f)
          (.o (weight := 10)
              (heavy? := (lambda (self) (> (.@ self weight) 5)))))
        (summarize combine: (proto.simple-method-combination comb.collect) (f)
          (comb.item (lambda (x) (list 'weighted x)))))

      (fam.deffamily LabeledGraph (Graph)
        (Node (f)
          (.o (color := 'blue)))
        (Edge (f)
          (.o (style := 'solid)
              (weight := 3)))
        (summarize combine: (proto.simple-method-combination comb.collect) (f)
          (comb.item (lambda (x) (list 'labeled x)))))

      ;; 3. Diamond family combining both branches via outer C4 optimal linearization
      (fam.deffamily RichGraph (WeightedGraph LabeledGraph)
        (Node (f)
          (.o (priority := 1)))
        (summarize combine: (proto.simple-method-combination comb.collect) (f)
          (comb.item (lambda (x) (list 'rich x)))))

      ;; Outer C4 order includes WeightedGraph once and Graph once at bottom
      (check (fam.family-precedence-names RichGraph) => '(RichGraph WeightedGraph LabeledGraph Graph))
      (check (fam.family-has-member? RichGraph 'Node) => #t)
      (check (fam.family-has-member? RichGraph 'Edge) => #t)
      (check (fam.family-has-member? RichGraph 'Missing) => #f)

      ;; Native :std/interface PooNestedFamily
      (def fam-iface (fam.poo-family-of RichGraph))
      (using (fam-iface : fam.PooNestedFamily)
        (check (fam-iface.fam-name) => 'RichGraph)
        (check (fam-iface.fam-member-names) => '(Node summarize Edge)))

      ;; Mutual late binding: Graph's Node.connect constructs RichGraph's diamond-merged Edge!
      (def n1 (fam.family-instantiate RichGraph Node (label := 'A)))
      (def n2 (fam.family-instantiate RichGraph Node (label := 'B)))
      (def e1 ((.@ n1 connect) n1 n2))
      (check (.@ n1 kind) => 'node)
      (check (.@ n1 color) => 'blue)
      (check (.@ n1 priority) => 1)
      (check (.@ e1 kind) => 'edge)
      (check (.@ e1 weight) => 10)   ;; WeightedGraph precedes LabeledGraph in C4
      (check (.@ e1 style) => 'solid) ;; Combined from LabeledGraph
      (check ((.@ e1 heavy?) e1) => #t)
      (check ((.@ e1 describe) e1) => '(edge A B))

      ;; Diamond sharing: Graph's Edge contribution appears exactly ONCE (3 contributors, not 4)
      (check (length (fam.family-member-contributions RichGraph 'Edge)) => 3)
      ;; Combined nested operation executes in outer C4 order without duplicating Graph
      (check ((fam.family-member RichGraph 'summarize) 'v)
        => '((rich v) (weighted v) (labeled v) (graph v)))

      ;; 4. Non-monotonic `replace:` barrier lifts BETA monotonicity constraint
      (fam.deffamily HyperGraph (RichGraph)
        (Edge replace: (f)
          (.o (kind := 'hyper-edge) (arity := 3))))
      (fam.deffamily TimedHyperGraph (HyperGraph)
        (Edge (f)
          (.o (timestamp := 42))))
      (def he (fam.family-instantiate TimedHyperGraph Edge))
      (check (.@ he kind) => 'hyper-edge)
      (check (.@ he arity) => 3)
      (check (.@ he timestamp) => 42)
      ;; Base Graph/WeightedGraph/LabeledGraph slots are cut off by replace barrier
      (check (.slot? he 'weight) => #f)
      (check (.slot? he 'style) => #f)

      ;; 5. SkewLens refocusing onto a nested member
      (def edge-lens (fam.family-member-skew-lens 'Edge))
      (def lifted-fam
        ((.call SkewLens. .update edge-lens
           (lambda (old-edge)
             (fam.poi-mix (.o (tag := 'refocused)) old-edge)))
         RichGraph))
      (def refocused-edge (.call SkewLens. .view edge-lens lifted-fam))
      (check (.@ refocused-edge tag) => 'refocused)
      (check (.@ refocused-edge weight) => 10)
      (check (.@ refocused-edge style) => 'solid)

      ;; 6. Adversarial: direct member cycle detection & mode-mixing refusal
      (fam.deffamily CyclicFam ()
        (A (f) (fam.family-member f 'B))
        (B (f) (fam.family-member f 'A)))
      (check-exception (fam.family-member CyclicFam 'A)
        (error-message-contains? "cyclic"))
      (fam.deffamily BadMix (Graph)
        (summarize (f) (.o (x := 1))))
      (check-exception (fam.family-member BadMix 'summarize)
        (error-message-contains? "cannot mix")))

    (test-case "first-class MethodDictionary: static witness parity, sealing, scoping, & observation bypass"
      ;; 1. Build dynamic OrthogonalProtocol with 2 operations
      (orth.defprotocol Geometry
        ((area (Any) -> Integer precedence: tagged-prec)
         (tag  (Any) -> Any     precedence: tagged-prec
               combination: (proto.simple-method-combination comb.collect))))
      (def geo
        (orth.extend-protocol Geometry
          (area ((disp.prototype 'Shape)) (comb.primary (lambda (_ s) 0)))
          (area ((disp.prototype 'Rect))  (comb.primary (lambda (_ s) (* (cadr s) (cddr s)))))
          (area ((disp.prototype 'Rect))  (comb.around  (lambda (next s) (+ 1 (next)))))
          (tag  ((disp.prototype 'Shape)) (comb.item (lambda (_) 'shape)))
          (tag  ((disp.prototype 'Rect))  (comb.item (lambda (_) 'rect)))))

      ;; 2. Extract closed static witness dictionary for shape '((Rect Shape))
      (def rect-shape '((Rect Shape)))
      (def rect-dict (dict.protocol->dictionary geo rect-shape))
      (check (dict.method-dictionary? rect-dict) => #t)
      (check (dict.dictionary-sealed? rect-dict) => #t)
      (check (dict.dictionary-protocol-name rect-dict) => 'Geometry)
      (check (dict.dictionary-operations rect-dict) => '(area tag))
      (check (dict.dictionary-has? rect-dict 'area) => #t)
      (check (dict.dictionary-has? rect-dict 'unknown) => #f)

      ;; Exact static vs dynamic dispatch parity
      (def r1 (cons '(Rect Shape) (cons 4 5)))
      (check (dict.dictionary-call rect-dict 'area r1) => (orth.protocol-invoke geo 'area r1))
      (check (dict.dictionary-call rect-dict 'area r1) => 21)
      (check (dict.dictionary-call rect-dict 'tag r1) => (orth.protocol-invoke geo 'tag r1))
      (check (dict.dictionary-call rect-dict 'tag r1) => '(rect shape))

      ;; Native :std/interface PooMethodDictionary & static ilk specialization
      (def d-iface (dict.poo-dictionary-of rect-dict))
      (using (d-iface : dict.PooMethodDictionary)
        (check (d-iface.dict-protocol-name) => 'Geometry)
        (check (d-iface.dict-call 'area r1) => 21))
      (def direct-area (dict.dictionary-specialize rect-dict 'area))
      (check (direct-area r1) => 21)

      ;; Implicit with-dictionary / dict-invoke dynamic scoping
      (check-exception (dict.dict-invoke 'area r1)
        (error-message-contains? "outside with-dictionary"))
      (def shape-dict (dict.protocol->dictionary geo '((Shape))))
      (check (dict.with-dictionary rect-dict
               (list (dict.dict-invoke 'area r1)
                     (dict.with-dictionary shape-dict
                       (dict.dict-invoke 'area r1))
                     (dict.dict-invoke 'area r1)))
        => '(21 0 21))

      ;; Sealing refusal, unsealed extend, and disjoint merge
      (check-exception (dict.dictionary-extend rect-dict 'area (lambda (_) 99))
        (error-message-contains? "sealed"))
      (dict.defdictionary MathOps
        ((inc (lambda (x) (+ x 1)))))
      (def m2 (dict.dictionary-extend MathOps 'dbl (lambda (x) (* x 2))))
      (def m3 (dict.dictionary-merge 'Combined m2
                (dict.make-method-dictionary 'Extra (list (cons 'neg -)))))
      (check (dict.dictionary-call m3 'inc 4) => 5)
      (check (dict.dictionary-call m3 'dbl 4) => 8)
      (check (dict.dictionary-call m3 'neg 4) => -4)
      ;; Duplicate op merge fails cleanly
      (check-exception (dict.dictionary-merge 'Bad m2 MathOps)
        (error-message-contains? "duplicate"))

      ;; Static witness extraction from SpecializerGeneric (unguarded & guarded)
      (def sg-g
        (spec.extend-specializer-generic
          (spec.make-specializer-generic (list Integer) Integer
            (lambda (_) '((Int Num))))
          (((spec.pred-spec 'Int (lambda (x) (> x 0))))
           (comb.primary (lambda (_ x) (* x 10))))
          (((spec.proto-spec 'Int))
           (comb.primary (lambda (_ x) (- x))))))
      (def sg-dict (dict.specializer-generic->dictionary 'scale sg-g '((Int Num))))
      (check (dict.dictionary-call sg-dict 'scale 3) => (spec.specializer-invoke sg-g 3))
      (check (dict.dictionary-call sg-dict 'scale -4) => (spec.specializer-invoke sg-g -4))

      ;; Observation bypass: slot-read recording observes dictionary POO descriptor
      (defvalues (obs-v obs-reads)
        (%call-with-recorded-slot-reads
          (lambda () (dict.dictionary-call rect-dict 'area r1))))
      (check obs-v => 21)
      (check (pair? obs-reads) => #t))

    (test-case "MethodCombination combinator algebra & SubjectiveSpecializerGeneric"
      ;; 1. filter-combination + map-result-combination + guard-combination + around-combination
      (def sum-comb (proto.simple-method-combination comb.sum))
      (def no-zero-comb
        (dict.compose-combination-transformers sum-comb
          (lambda (c) (dict.filter-combination c (lambda (m) (not (eq? (.@ m qualifier) 'skip)))
                        admit?: comb.qualified-contribution?))
          (lambda (c) (dict.map-result-combination c (lambda (n) (* n 2))))
          (lambda (c) (dict.guard-combination c (lambda (args) (> (car args) 0))
                        (lambda (_) -1)))))
      (def run-no-zero (proto.combiner-of no-zero-comb))
      (def contribs
        (list (comb.item (lambda (x) (+ x 1)))
              (comb.contribution 'skip (lambda (x) 999))
              (comb.item (lambda (x) (+ x 2)))))
      ;; (3+1) + (3+2) = 9, *2 = 18; 'skip filtered out
      (check (run-no-zero contribs '(3)) => 18)
      ;; guard rejects non-positive input
      (check (run-no-zero contribs '(0)) => -1)

      ;; 2. fallback-combination: primary standard combination falls back to simple sum
      (def fb-comb (dict.fallback-combination proto.StandardCombination. sum-comb))
      (def run-fb (proto.combiner-of fb-comb))
      (check (run-fb (list (comb.primary (lambda (_ x) (+ x 100)))
                           (comb.item (lambda (x) x))) '(5))
        => 105)
      (check (run-fb (list (comb.item (lambda (x) x))
                           (comb.item (lambda (x) (* x 2)))) '(5))
        => 15)

      ;; 3. SubjectiveSpecializerGeneric: predicate + EQL on BOTH subject and receiver
      (def s-prec (lambda (s) (if (pair? s) (car s) (list s 'Default))))
      (def ssg-first
        (dict.make-subjective-specializer-generic 'first Any (list Any) Any
          s-prec tagged-prec
          combination: proto.StandardCombination.))
      (def ssg-last
        (dict.make-subjective-specializer-generic 'last Any (list Any) Any
          s-prec tagged-prec
          combination: proto.StandardCombination.))
      (def hi-contrast? (lambda (s) (and (pair? s) (eq? (cdr s) 'hi))))
      (def big-btn? (lambda (b) (and (pair? b) (> (cdr b) 10))))
      (for-each
        (lambda (setter)
          (setter (spec.pred-spec 'Dark hi-contrast?) (list 'Widget)
                  (comb.primary (lambda (_ s b) 'subject-pred-wins)))
          (setter 'Default (list (spec.pred-spec 'Button big-btn?))
                  (comb.primary (lambda (_ s b) 'receiver-pred-wins))))
        (list (lambda (ss as c) (set! ssg-first (dict.subjective-specializer-contribute ssg-first ss as c)))
              (lambda (ss as c) (set! ssg-last  (dict.subjective-specializer-contribute ssg-last  ss as c)))))
      (def dark-hi (cons '(Dark Default) 'hi))
      (def big-btn (cons '(Button Widget) 20))
      (defvalues (r-first ssg-first-1) (dict.subjective-specializer-call ssg-first dark-hi big-btn))
      (defvalues (r-first-2 ssg-first-2) (dict.subjective-specializer-call ssg-first-1 dark-hi big-btn))
      (check r-first => 'subject-pred-wins)
      (check r-first-2 => 'subject-pred-wins)
      (check (eq? ssg-first-2 ssg-first-1) => #t) ;; warm identity preserved
      (check (dict.subjective-specializer-invoke ssg-last dark-hi big-btn)
        => 'receiver-pred-wins))

    (test-case "specializer shape/bitmask cache, direct constant-slot, & post-body ClosEffectiveMethod soundness"
      ;; 1. SpecializerGeneric warm shape cache + bitmask subset switching (all-match, subset-A, subset-B, empty)
      (def sg0
        (spec.extend-specializer-generic
          (spec.make-specializer-generic (list Integer) Any
            (lambda (_) '((Int Num)))
            combination: (proto.simple-method-combination comb.collect))
          (((spec.pred-spec 'Int (lambda (x) (> x 0)))) (comb.item (lambda (_) 'pos)))
          (((spec.pred-spec 'Int even?)) (comb.item (lambda (_) 'even)))
          (((spec.eql-spec 10 base: 'Int)) (comb.item (lambda (_) 'ten)))))
      (check (spec.specializer-cache-size sg0) => 0)
      (defvalues (v10 sg1) (spec.specializer-call sg0 10))
      (check v10 => '(ten pos even))
      (check (spec.specializer-cache-size sg1) => 1)
      ;; Repeated warm calls hit cache with exact eq? generic identity and exact bitmask subsets
      (defvalues (v4 sg2) (spec.specializer-call sg1 4))
      (check (eq? sg2 sg1) => #t)
      (check v4 => '(pos even))
      (defvalues (v3 sg3) (spec.specializer-call sg2 3))
      (check (eq? sg3 sg1) => #t)
      (check v3 => '(pos))
      (defvalues (vm2 sg4) (spec.specializer-call sg3 -2))
      (check (eq? sg4 sg1) => #t)
      (check vm2 => '(even))
      (defvalues (vm3 sg5) (spec.specializer-call sg4 -3))
      (check (eq? sg5 sg1) => #t)
      (check vm3 => '())
      ;; Original immutable sg0 remains uncached
      (check (spec.specializer-cache-size sg0) => 0)

      ;; 2. Live closure-code-verified constant-slot thunk fast path on cold slots #2..#N
      (check (constant-slot-thunk? (make-constant-slot-thunk #f)) => #t)
      (check (constant-slot-thunk? (make-constant-slot-thunk 42)) => #t)
      (check (constant-slot-thunk? (lambda () 42)) => #f)
      (def obj-dup (make-object
                     slots: (list (cons 'a ($constant-slot-spec 1))
                                  (cons 'b ($constant-slot-spec 2))
                                  (cons 'a ($constant-slot-spec 99))
                                  (cons 'c ($constant-slot-spec 3)))))
      ;; Force slot b first, then cold slots a and c (testing last-entry wins on duplicate direct key)
      (check (.ref obj-dup 'b) => 2)
      (check (.ref obj-dup 'a) => 99)
      (check (.ref obj-dup 'c) => 3)
      ;; Observation still captures every cold constant-slot read cleanly
      (def obj-obs (.o (x := 10) (y := 20) (z := 30)))
      (defvalues (sum-obs obs-reads)
        (%call-with-recorded-slot-reads
          (lambda () (+ (.ref obj-obs 'x) (.ref obj-obs 'y) (.ref obj-obs 'z)))))
      (check sum-obs => 60)
      (check (>= (length obs-reads) 3) => #t)

      ;; 3. Post-body spine-verified ClosEffectiveMethod cache:
      ;;    (a) Valid 4-method execution (around + before + primary + after) succeeds
      (def c-box (clos-class 'Box))
      (def gf4 (clos-generic-function 'run-box 1))
      (def trace-log '())
      (clos-add-method gf4
        (clos-method 'm-ar (list (clos-class-specializer c-box))
          (lambda (frame x)
            (set! trace-log (cons 'ar-in trace-log))
            (def r (clos-call-next-method frame))
            (set! trace-log (cons 'ar-out trace-log))
            (+ r 1))
          qualifier: 'around))
      (clos-add-method gf4
        (clos-method 'm-bf (list (clos-class-specializer c-box))
          (lambda (frame x) (set! trace-log (cons 'bf trace-log)))
          qualifier: 'before))
      (clos-add-method gf4
        (clos-method 'm-pr (list (clos-class-specializer c-box))
          (lambda (frame x) (set! trace-log (cons 'pr trace-log)) 41)
          qualifier: 'primary))
      (clos-add-method gf4
        (clos-method 'm-af (list (clos-class-specializer c-box))
          (lambda (frame x) (set! trace-log (cons 'af trace-log)))
          qualifier: 'after))
      (def box-inst (clos-make-instance c-box))
      (check (clos-call gf4 box-inst) => 42)
      (check (reverse trace-log) => '(ar-in bf pr af ar-out))

      ;;    (b) Adversarial raw pair tampering of effective-method `primary` spine
      ;;        inside an `around` method MUST be caught by post-body spine check!
      (def gf-tamper (clos-generic-function 'tamper-box 1))
      (clos-add-method gf-tamper
        (clos-method 'm-tamper-ar (list (clos-class-specializer c-box))
          (lambda (frame x)
            (def em (.ref frame 'effective-method))
            (set-car! (.ref em 'primary) 'not-a-method)
            (clos-call-next-method frame))
          qualifier: 'around))
      (clos-add-method gf-tamper
        (clos-method 'm-tamper-pr (list (clos-class-specializer c-box))
          (lambda (frame x) 'ok)
          qualifier: 'primary))
      (check-exception (clos-call gf-tamper box-inst)
        (lambda (e) #t))

      ;;    (c) Adversarial cyclic `set-cdr!` tampering of `arguments` spine inside `around`
      ;;        MUST terminate and be rejected (never infinite-loop)!
      (def gf-cycle (clos-generic-function 'cycle-box 1))
      (clos-add-method gf-cycle
        (clos-method 'm-cycle-ar (list (clos-class-specializer c-box))
          (lambda (frame x)
            (def em (.ref frame 'effective-method))
            (def args (.ref em 'arguments))
            (set-cdr! args args)
            (clos-call-next-method frame))
          qualifier: 'around))
      (clos-add-method gf-cycle
        (clos-method 'm-cycle-pr (list (clos-class-specializer c-box))
          (lambda (frame x) 'ok)
          qualifier: 'primary))
      (check-exception (clos-call gf-cycle box-inst)
        (lambda (e) #t)))))
