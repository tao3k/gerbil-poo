;;; -*- Gerbil -*-
;;; SPDX-FileCopyrightText: 2026 tao3k team and Contributors
;;;
;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later

;;; First-Class Method Dictionaries (Static Witness vs Dynamic Dispatch Parity,
;;; LTUO Ch. 9 §Dynamic vs Static Dispatch), Compositional Method-Combination
;;; Combinators, and Subjective Specializer Generics.

(import :std/iter
        :std/interface
        :std/instance
        ../../object
        (only-in ../../object/slot-observation %slot-read-active?)
        (only-in ../prototype define-type Type Type. Any element? validate)
        (prefix-in ./combination comb.)
        (prefix-in ./protocol proto.)
        (prefix-in ./dispatch disp.)
        (prefix-in ./orthogonal orth.)
        (prefix-in ./specializers spec.))

(export (interface-out PooMethodDictionary)
        poo-dictionary-of
        MethodDictionary MethodDictionary. method-dictionary?
        make-method-dictionary
        dictionary-protocol-name dictionary-operations
        dictionary-has? dictionary-sealed?
        dictionary-lookup dictionary-specialize dictionary-call
        dictionary-extend dictionary-merge dictionary-seal
        protocol->dictionary specializer-generic->dictionary
        current-dictionary call-with-dictionary dict-invoke
        defdictionary with-dictionary
        ;; Compositional MethodCombination combinator algebra
        filter-combination around-combination guard-combination
        fallback-combination map-result-combination
        compose-combination-transformers
        ;; Unified Subjective + Generalized Specializer generic
        SubjectiveSpecializerGeneric SubjectiveSpecializerGeneric.
        subjective-specializer-generic?
        make-subjective-specializer-generic
        subjective-specializer-contribute subjective-specializer-register
        subjective-specializer-erase subjective-specializer-call
        subjective-specializer-invoke)

;;; 1. Native Gerbil v0.19.1 Interface for First-Class Method Dictionaries
(interface PooMethodDictionary
  (dict-protocol-name) => :symbol
  (dict-operations) => :list
  (dict-has? (op : :symbol)) => :boolean
  (dict-lookup (op : :symbol)) => :procedure
  (dict-call (op : :symbol) . args))

(instance PooMethodDictionary (self object)
  ((dict-protocol-name) (dictionary-protocol-name self))
  ((dict-operations) (dictionary-operations self))
  ((dict-has? op) (dictionary-has? self op))
  ((dict-lookup op) (dictionary-lookup self op))
  ((dict-call op . args) (apply dictionary-call self op args)))

(def (poo-dictionary-of (dict : object)) => PooMethodDictionary
  (require-dict-desc dict)
  (PooMethodDictionary dict))

;;; 2. First-Class POO MethodDictionary MOP Descriptor
(defstruct dict-desc
  ((protocol-name :- :symbol)
   (entries :- :list)    ;; alist of (op-name . procedure)
   (table :- :t)         ;; O(1) eq hash table: op-name -> procedure
   (sealed? :- :boolean))
  final: #t)

(def (build-dict-table (entries : :list) (proto-name : :symbol))
  (def tbl (make-hash-table-eq))
  (for (pair entries)
    (unless (and (pair? pair) (symbol? (car pair)) (procedure? (cdr pair)))
      (error "dictionary entry must be (symbol . procedure)" proto-name pair))
    (when (hash-key? tbl (car pair))
      (error "duplicate operation in method dictionary" proto-name (car pair)))
    (hash-put! tbl (car pair) (cdr pair)))
  tbl)

(define-type (MethodDictionary @ Type.)
  .element?: (lambda (value)
               (and (object? value)
                    (.has? value .type) (eq? (.@ value .type) @)
                    (.has? value protocol-name) (symbol? (.@ value protocol-name))
                    (.has? value %desc) (dict-desc? (.@ value %desc)))))

(define-type (MethodDictionary. @ [] protocol-name %desc)
  .type: MethodDictionary)

(def (method-dictionary? value) => :boolean
  (if (element? MethodDictionary value) #t #f))

;; SMP-locked weak revision evidence cache for zero-overhead warm dictionary calls.
(def dict-type-revision (object-revision MethodDictionary))
(def dict-evidence-table
  (make-hash-table-eq weak-keys: #t lock: (make-mutex 'method-dictionary-evidence)))

(defstruct dict-evidence ((revision :- :integer) (desc :- dict-desc)) final: #t)

(def (wrap-dictionary (desc : dict-desc))
  (def obj
    (.o (:: @ MethodDictionary.)
        (protocol-name := (dict-desc-protocol-name desc))
        (%desc := desc)))
  (when (= (object-revision MethodDictionary) dict-type-revision)
    (hash-put! dict-evidence-table obj (make-dict-evidence (object-revision obj) desc)))
  obj)

(def (require-dict-desc (dict : object)) => dict-desc
  (let ((ev (and (not (%slot-read-active?))
                 (= (object-revision MethodDictionary) dict-type-revision)
                 (hash-get dict-evidence-table dict))))
    (if (and (dict-evidence? ev)
             (using (ev :- dict-evidence)
               (= ev.revision (object-revision dict))))
      (dict-evidence-desc ev)
      (begin
        (unless (method-dictionary? dict)
          (error "expected MethodDictionary" dict))
        (let (d (.@ dict %desc))
          (using (d :- dict-desc) d))))))

(def (make-method-dictionary (protocol-name : :symbol) (entries : :list)
                             sealed?: (sealed? #f))
  (unless (boolean? sealed?)
    (error "sealed? must be a boolean" sealed?))
  (def copied (map (lambda (p) (cons (car p) (cdr p))) entries))
  (def tbl (build-dict-table copied protocol-name))
  (wrap-dictionary (make-dict-desc protocol-name copied tbl sealed?)))

(def (dictionary-protocol-name (dict : object)) => :symbol
  (dict-desc-protocol-name (require-dict-desc dict)))

(def (dictionary-operations (dict : object)) => :list
  (map car (dict-desc-entries (require-dict-desc dict))))

(def (dictionary-sealed? (dict : object)) => :boolean
  (dict-desc-sealed? (require-dict-desc dict)))

(def (dictionary-has? (dict : object) (op : :symbol)) => :boolean
  (if (hash-key? (dict-desc-table (require-dict-desc dict)) op) #t #f))

;; Direct O(1) dictionary lookup (LTUO Ch. 9 §Method Dictionaries: static witness)
(def (dictionary-lookup (dict : object) (op : :symbol)) => :procedure
  (def desc (require-dict-desc dict))
  (using (desc :- dict-desc)
    (def found (hash-get desc.table op))
    (unless (procedure? found)
      (error "unknown operation in method dictionary" desc.protocol-name op))
    (using (found :- :procedure) found)))

;; Static Ilk sealing extraction: returns the specialized direct Scheme closure
;; so callers can eliminate all dispatch overhead when the runtime ilk is fixed.
(def (dictionary-specialize (dict : object) (op : :symbol)) => :procedure
  (dictionary-lookup dict op))

(def (dictionary-call (dict : object) (op : :symbol) . args)
  (apply (dictionary-lookup dict op) args))

(def (dictionary-extend (dict : object) (op : :symbol) (proc : :procedure))
  (def desc (require-dict-desc dict))
  (using (desc :- dict-desc)
    (when desc.sealed?
      (error "cannot extend a sealed MethodDictionary" desc.protocol-name op))
    (def next-entries
      (if (hash-key? desc.table op)
        (map (lambda (p) (if (eq? (car p) op) (cons op proc) p)) desc.entries)
        (append desc.entries (list (cons op proc)))))
    (make-method-dictionary desc.protocol-name next-entries sealed?: #f)))

(def (dictionary-seal (dict : object))
  (def desc (require-dict-desc dict))
  (using (desc :- dict-desc)
    (if desc.sealed?
      dict
      (wrap-dictionary (make-dict-desc desc.protocol-name desc.entries desc.table #t)))))

(def (dictionary-merge (protocol-name : :symbol) . dicts)
  (unless (and (pair? dicts) (andmap method-dictionary? dicts))
    (error "dictionary-merge requires one or more MethodDictionary values" protocol-name))
  (def merged
    (apply append (map (lambda (d) (dict-desc-entries (require-dict-desc d))) dicts)))
  (make-method-dictionary protocol-name merged sealed?: #f))

;;; 3. Static Witness Extraction: OrthogonalProtocol / SpecializerGeneric -> MethodDictionary
(def (make-typed-witness (inputs : :list) output (effective : :procedure)) => :procedure
  (def arity (length inputs))
  (def inputs-any? (andmap (lambda (t) (eq? t Any)) inputs))
  (def input-revs (map object-revision inputs))
  (def input-fns
    (map (lambda (t)
           (if (eq? t Any)
             identity
             (let (v (.ref t '.validate))
               (unless (procedure? v) (error "Type .validate must be a procedure" t))
               (using (v :- :procedure) v))))
         inputs))
  (def out-any? (eq? output Any))
  (def out-rev (object-revision output))
  (def out-fn
    (if out-any?
      identity
      (let (v (.ref output '.validate))
        (unless (procedure? v) (error "Type .validate must be a procedure" output))
        (using (v :- :procedure) v))))
  (def (check-inputs args)
    (unless (fx= (length args) arity)
      (error "static dictionary arity mismatch" arity (length args)))
    (if (not (%slot-read-active?))
      (if inputs-any?
        args
        (let loop ((xs args) (ts inputs) (revs input-revs) (fns input-fns))
          (unless (null? xs)
            (if (fx= (object-revision (car ts)) (car revs))
              ((car fns) (car xs))
              (validate (car ts) (car xs)))
            (loop (cdr xs) (cdr ts) (cdr revs) (cdr fns)))))
      (for-each validate inputs args)))
  (def (check-output val)
    (if (and (not (%slot-read-active?)) (fx= (object-revision output) out-rev))
      (if out-any? val (out-fn val))
      (validate output val)))
  (lambda args
    (check-inputs args)
    (check-output (effective args))))

(def (shape-alist-for-ops? (op-names : :list) x) => :boolean
  (if (and (list? x) (pair? x)
           (andmap (lambda (item)
                     (and (pair? item) (symbol? (car item)) (memq (car item) op-names)
                          (list? (cdr item))))
                   x))
    #t #f))

;; Extract a closed, static witness `MethodDictionary.` from an `OrthogonalProtocol.`
;; at a fixed static shape (or per-op shape alist). Pre-compiles every operation's
;; effective method once so calls bypass dynamic shape computation & lookup.
(def (protocol->dictionary (protocol : object) shape-or-alist
                           sealed?: (sealed? #t)
                           allow-partial?: (allow-partial? #f))
  (def pname (orth.protocol-name protocol))
  (def op-names (orth.protocol-operation-names protocol))
  (def alist? (shape-alist-for-ops? op-names shape-or-alist))
  (def entries '())
  (for (op-name op-names)
    (def spec (orth.protocol-operation-spec protocol op-name))
    (def mm (orth.protocol-generic protocol op-name))
    (def op-shape (if alist?
                    (let (found (assq op-name shape-or-alist))
                      (and found (cdr found)))
                    shape-or-alist))
    (def methods (and op-shape (disp.inspect mm 'shape op-shape)))
    (cond
      ((and methods (pair? methods))
       (let* ((comb (.@ spec combination))
              (effective ((.@ comb .prepare) methods))
              (witness (make-typed-witness (.@ spec inputs) (.@ spec output) effective)))
         (set! entries (cons (cons op-name witness) entries))))
      ((and (.@ spec required?) (not allow-partial?))
       (error "protocol operation has no applicable method for static shape"
              pname op-name op-shape))))
  (make-method-dictionary pname (reverse! entries) sealed?: sealed?))

;; Extract a single-operation static witness dictionary from a `SpecializerGeneric.`
;; at a known static shape: pre-resolves & pre-compiles unguarded specializers into
;; a direct closure, or narrows guarded specializers cleanly.
(def (specializer-generic->dictionary (op-name : :symbol) (sg : object) (shape : :list)
                                      protocol-name: (protocol-name op-name)
                                      sealed?: (sealed? #t))
  (unless (spec.specializer-generic? sg)
    (error "expected SpecializerGeneric" sg))
  (def witness (spec.specializer-compile-for-shape sg shape))
  (make-method-dictionary protocol-name (list (cons op-name witness)) sealed?: sealed?))

;;; 4. Implicit Dynamic Witness Scoping (Typeclass / Given Dictionary Passing)
(def current-dictionary (make-parameter #f))

(def (call-with-dictionary (dict : object) (thunk : :procedure))
  (require-dict-desc dict)
  (parameterize ((current-dictionary dict))
    (thunk)))

(def (dict-invoke (op : :symbol) . args)
  (def dict (current-dictionary))
  (unless dict
    (error "dict-invoke called outside with-dictionary scope" op))
  (apply dictionary-call dict op args))

(defrules defdictionary ()
  ((_ name ((op-name proc-expr) ...) opts ...)
   (def name
     (make-method-dictionary 'name (list (cons 'op-name proc-expr) ...) opts ...))))

(defrules with-dictionary ()
  ((_ dict-expr body ...)
   (call-with-dictionary dict-expr (lambda () body ...))))

;;; 5. Compositional Method-Combination Combinator Algebra (LTUO Ch. 9 §MC)
;;; All combinators accept and return first-class `MethodCombination.` POO
;;; descriptors with full revision-checked `.as-combiner` caching.

;; Filter incoming contributions before delegating to `comb`.
(def (filter-combination (comb : object) (predicate : :procedure)
                         name: (name 'filtered)
                         admit?: (admit? #f))
  (unless (proto.method-combination? comb)
    (error "filter-combination requires a MethodCombination" comb))
  (when (and admit? (not (procedure? admit?)))
    (error "filter-combination admit? must be a procedure" admit?))
  (def base-admit (or admit? (.@ comb .admit?)))
  (def base-prepare (.@ comb .prepare))
  (.cc proto.MethodCombination.
       name: name
       .cache-type-owner: comb.Contribution
       .cache-extra-owner: comb
       .admit?: base-admit
       .prepare: (lambda (contributions)
                   (base-prepare (filter predicate contributions)))))

;; Wrap `comb`'s prepared effective method: (wrapper eff args).
(def (around-combination (comb : object) (wrapper : :procedure)
                         name: (name 'around-wrapped))
  (unless (proto.method-combination? comb)
    (error "around-combination requires a MethodCombination" comb))
  (def base-prepare (.@ comb .prepare))
  (.cc proto.MethodCombination.
       name: name
       .cache-type-owner: comb.Contribution
       .cache-extra-owner: comb
       .admit?: (.@ comb .admit?)
       .prepare: (lambda (contributions)
                   (def eff (base-prepare contributions))
                   (lambda (args) (wrapper eff args)))))

;; Guard arguments before invoking `comb`'s prepared effective method.
(def (guard-combination (comb : object) (arg-pred : :procedure) (on-reject : :procedure)
                        name: (name 'guarded))
  (unless (proto.method-combination? comb)
    (error "guard-combination requires a MethodCombination" comb))
  (around-combination comb
    (lambda (eff args)
      (if (arg-pred args) (eff args) (on-reject args)))
    name: name))

;; Functorial result mapping over any MethodCombination.
(def (map-result-combination (comb : object) (f : :procedure)
                             name: (name 'mapped))
  (unless (proto.method-combination? comb)
    (error "map-result-combination requires a MethodCombination" comb))
  (around-combination comb
    (lambda (eff args) (f (eff args)))
    name: name))

;; Disjoint/priority fallback between two MethodCombinations:
;; uses `primary-comb` whenever at least one contribution is admitted by it,
;; otherwise delegates cleanly to `fallback-comb`.
(def (fallback-combination (primary-comb : object) (fallback-comb : object)
                           name: (name 'fallback))
  (unless (and (proto.method-combination? primary-comb)
               (proto.method-combination? fallback-comb))
    (error "fallback-combination requires two MethodCombinations" primary-comb fallback-comb))
  (def p-admit (.@ primary-comb .admit?))
  (def f-admit (.@ fallback-comb .admit?))
  (def p-prepare (.@ primary-comb .prepare))
  (def f-prepare (.@ fallback-comb .prepare))
  (.cc proto.MethodCombination.
       name: name
       .cache-type-owner: comb.Contribution
       .cache-extra-owner: (list primary-comb fallback-comb)
       .admit?: (lambda (v) (if (or (p-admit v) (f-admit v)) #t #f))
       .prepare: (lambda (contributions)
                   (def primary-part (filter p-admit contributions))
                   (if (pair? primary-part)
                     (p-prepare primary-part)
                     (f-prepare (filter f-admit contributions))))))

;; Compose a pipeline of combination transformers (comb -> comb') left-to-right.
(def (compose-combination-transformers (base-comb : object) . transformers)
  (unless (proto.method-combination? base-comb)
    (error "compose-combination-transformers requires a base MethodCombination" base-comb))
  (foldl (lambda (tr acc)
           (unless (procedure? tr)
             (error "combination transformer must be a procedure" tr))
           (def next (tr acc))
           (unless (proto.method-combination? next)
             (error "combination transformer must return a MethodCombination" next))
           next)
         base-comb transformers))

;;; 6. Unified Subjective + Generalized Specializer Generic
;;; Combines subjective context dispatch (subject precedence at axis 0, with
;;; 'first or 'last priority) with EQL & Cecil-style Predicate specializers
;;; across BOTH the execution subject and the receiver arguments.
(define-type (SubjectiveSpecializerGeneric @ Type.)
  .element?: (lambda (value)
               (and (object? value)
                    (.has? value .type) (eq? (.@ value .type) @)
                    (.has? value priority) (memq (.@ value priority) '(first last))
                    (.has? value underlying) (spec.specializer-generic? (.@ value underlying)))))

(define-type (SubjectiveSpecializerGeneric. @ [] priority underlying)
  .type: SubjectiveSpecializerGeneric)

(def (subjective-specializer-generic? value) => :boolean
  (if (element? SubjectiveSpecializerGeneric value) #t #f))

(def (make-subjective-specializer-generic (priority : :symbol)
                                          subject-type
                                          (inputs : :list)
                                          output
                                          (subject-precedence : :procedure)
                                          (args-precedence : :procedure)
                                          combination: (combination proto.StandardCombination.))
  (unless (memq priority '(first last))
    (error "subjective specializer priority must be 'first or 'last" priority))
  (def arity (length inputs))
  (def all-inputs (cons subject-type inputs))
  (def arg-order
    (if (eq? priority 'first)
      (let loop ((i 0) (acc '()))
        (if (fx> i arity) (reverse! acc) (loop (fx+ i 1) (cons i acc))))
      (append (let loop ((i 1) (acc '()))
                (if (fx> i arity) (reverse! acc) (loop (fx+ i 1) (cons i acc))))
              (list 0))))
  (def combined-prec
    (lambda (full-args)
      (cons (subject-precedence (car full-args))
            (args-precedence (cdr full-args)))))
  (def sg
    (spec.make-specializer-generic all-inputs output combined-prec
      combination: combination
      arity: (fx+ arity 1)
      arg-order: arg-order))
  (.o (:: @ SubjectiveSpecializerGeneric.)
      (priority := priority)
      (underlying := sg)))

(def (subjective-specializer-contribute (ssg : object) subject-spec (arg-specs : :list) contribution)
  (unless (subjective-specializer-generic? ssg)
    (error "expected SubjectiveSpecializerGeneric" ssg))
  (.o (:: @ SubjectiveSpecializerGeneric.)
      (priority := (.@ ssg priority))
      (underlying := (spec.specializer-contribute (.@ ssg underlying)
                       (cons subject-spec arg-specs) contribution))))

(def (subjective-specializer-register (ssg : object) subject-spec (arg-specs : :list) contribution)
  (unless (subjective-specializer-generic? ssg)
    (error "expected SubjectiveSpecializerGeneric" ssg))
  (.o (:: @ SubjectiveSpecializerGeneric.)
      (priority := (.@ ssg priority))
      (underlying := (spec.specializer-register (.@ ssg underlying)
                       (cons subject-spec arg-specs) contribution))))

(def (subjective-specializer-erase (ssg : object) subject-spec (arg-specs : :list))
  (unless (subjective-specializer-generic? ssg)
    (error "expected SubjectiveSpecializerGeneric" ssg))
  (.o (:: @ SubjectiveSpecializerGeneric.)
      (priority := (.@ ssg priority))
      (underlying := (spec.specializer-erase (.@ ssg underlying)
                       (cons subject-spec arg-specs)))))

(def (subjective-specializer-call (ssg : object) subject . args)
  (unless (subjective-specializer-generic? ssg)
    (error "expected SubjectiveSpecializerGeneric" ssg))
  (def cur (.@ ssg underlying))
  (defvalues (result next-sg) (apply spec.specializer-call cur subject args))
  (values result
          (if (eq? next-sg cur)
            ssg
            (.o (:: @ SubjectiveSpecializerGeneric.)
                (priority := (.@ ssg priority))
                (underlying := next-sg)))))

(def (subjective-specializer-invoke (ssg : object) subject . args)
  (let-values (((result _) (apply subjective-specializer-call ssg subject args)))
    result))
