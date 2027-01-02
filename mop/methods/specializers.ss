;;; -*- Gerbil -*-
;;; SPDX-FileCopyrightText: 2026 tao3k team and Contributors
;;;
;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later

;;; Generalized Specializers, EQL & Cecil-Style Predicate Dispatch over Sparse
;;; Multimethods (LTUO Ch. 9 §Base Classes and Specializers & Hard Exercise).
;;;
;;; Provides a first-class POO `Specializer.` MOP hierarchy:
;;;   EqlSpecializer. (rank 3) > PredicateSpecializer. (rank 2)
;;;     > PrototypeSpecializer. (rank 1) > AnySpecializer. (rank 0)
;;; with conjunctive predicate subsumption (`and-spec`), base-prototype ordering
;;; via C4 precedence lists, sparse `MethodIndex` candidate narrowing, and full
;;; interoperability with any `MethodCombination.` (standard, simple, qualified,
;;; monadic, algebraic effect, or direct-style `CallNext`).

(import :std/iter
        :std/interface
        :std/instance
        (only-in :std/list/list iota)
        ../../object
        (only-in ../../object/slot-observation %slot-read-active?)
        (only-in ../prototype define-type Type Type. Any element? validate)
        (prefix-in ./combination comb.)
        (prefix-in ./protocol proto.)
        (prefix-in ./dispatch disp.))

(export (interface-out PooSpecializer)
        poo-specializer-of
        Specializer Specializer. specializer?
        AnySpecializer. AnySpec any-specializer any-spec
        PrototypeSpecializer. prototype-specializer proto-spec
        PredicateSpecializer. predicate-specializer pred-spec and-spec
        EqlSpecializer. eql-specializer eql-spec
        coerce-specializer
        specializer-kind specializer-rank specializer-base-key
        specializer-matches? specializer-equal?
        compare-specializers specializer-before? specializer-tuple-before?
        SpecializerGeneric SpecializerGeneric. specializer-generic?
        make-specializer-generic
        specializer-register specializer-contribute specializer-erase
        specializer-applicable specializer-call specializer-invoke
        specializer-cache-size specializer-entry-count
        defspecializer-generic extend-specializer-generic)

;;; 1. Native Gerbil v0.19.1 Interface for Generalized Specializers
(interface PooSpecializer
  (spec-kind) => :symbol
  (spec-rank) => :fixnum
  (spec-base-key)
  (spec-matches? value (precedence-list : :list)) => :boolean)

(instance PooSpecializer (self object)
  ((spec-kind) (specializer-kind self))
  ((spec-rank) (specializer-rank self))
  ((spec-base-key) (specializer-base-key self))
  ((spec-matches? value precedence-list)
   (specializer-matches? self value precedence-list)))

(def (poo-specializer-of (spec : object)) => PooSpecializer
  (unless (specializer? spec)
    (error "expected Specializer" spec))
  (PooSpecializer spec))

;;; 2. First-Class POO Specializer MOP Hierarchy
;; Private sealed payload for zero-overhead matching and specificity comparison.
(defstruct spec-data
  ((kind :- :symbol)
   (rank :- :fixnum)
   base-key
   target
   base-spec
   (predicates :- :list)
   (depth :- :fixnum)
   eql-value
   eql-test)
  final: #t)

(define-type (Specializer @ Type.)
  .element?: (lambda (value)
               (and (object? value)
                    (.has? value .type) (eq? (.@ value .type) @)
                    (.has? value %spec) (spec-data? (.@ value %spec))
                    (.has? value kind) (symbol? (.@ value kind))
                    (.has? value rank) (fixnum? (.@ value rank)))))

(def (specializer? value) => :boolean
  (if (element? Specializer value) #t #f))

;; Revision-checked weak cache avoiding repeated POO validation on hot calls.
(def spec-type-revision (object-revision Specializer))
(def spec-evidence-table
  (make-hash-table-eq weak-keys: #t lock: (make-mutex 'specializer-evidence)))

(defstruct spec-evidence ((revision :- :integer) (data :- spec-data)) final: #t)

(def (record-spec-evidence! (obj : object) (data : spec-data))
  (when (= (object-revision Specializer) spec-type-revision)
    (hash-put! spec-evidence-table obj
      (make-spec-evidence (object-revision obj) data)))
  obj)

(def (extract-spec-data (spec : object)) => spec-data
  (let ((ev (and (not (%slot-read-active?))
                 (= (object-revision Specializer) spec-type-revision)
                 (hash-get spec-evidence-table spec))))
    (if (and (spec-evidence? ev)
             (using (ev :- spec-evidence)
               (= ev.revision (object-revision spec))))
      (spec-evidence-data ev)
      (begin
        (unless (specializer? spec)
          (error "expected Specializer" spec))
        (let (d (.@ spec %spec))
          (using (d :- spec-data) d))))))

(define-type (Specializer. @ [] %spec kind rank base-key)
  .type: Specializer)

(define-type (AnySpecializer. @ Specializer.)
  kind: 'any
  rank: 0
  base-key: disp.any)

(def AnySpec
  (let* ((data (make-spec-data 'any 0 disp.any #f #f '() 0 #f #f))
         (obj (.o (:: @ AnySpecializer.) (%spec := data))))
    (record-spec-evidence! obj data)))

(def (any-specializer) AnySpec)
(def any-spec any-specializer)

(define-type (PrototypeSpecializer. @ Specializer. target)
  kind: 'prototype
  rank: 1)

(def (prototype-specializer (target : :symbol))
  (let* ((key (disp.prototype target))
         (data (make-spec-data 'prototype 1 key target #f '() 0 #f #f))
         (obj (.o (:: @ PrototypeSpecializer.)
                  (%spec := data) (target := target) (base-key := key))))
    (record-spec-evidence! obj data)))

(def proto-spec prototype-specializer)

(define-type (PredicateSpecializer. @ Specializer. base predicates depth)
  kind: 'predicate
  rank: 2)

;; Cecil-style predicate specializer: conjunction of a base specializer and one
;; or more boolean predicate filters. Flattens nested PredicateSpecializers so
;; conjunctive specificity (subsumption & depth) composes cleanly.
(def (predicate-specializer (pred : :procedure) base: (base AnySpec))
  (def base-obj (coerce-specializer base))
  (def bd (extract-spec-data base-obj))
  (using (bd :- spec-data)
    (cond
      ((eq? bd.kind 'eql)
       (error "cannot refine an eql specializer with a predicate" base-obj))
      ((eq? bd.kind 'predicate)
       (let* ((preds (append bd.predicates (list pred)))
              (depth (length preds))
              (root-base bd.base-spec)
              (data (make-spec-data 'predicate 2 bd.base-key bd.target root-base preds depth #f #f))
              (obj (.o (:: @ PredicateSpecializer.)
                       (%spec := data) (base := root-base) (base-key := bd.base-key)
                       (predicates := preds) (depth := depth))))
         (record-spec-evidence! obj data)))
      (else
       (let* ((preds (list pred))
              (data (make-spec-data 'predicate 2 bd.base-key bd.target base-obj preds 1 #f #f))
              (obj (.o (:: @ PredicateSpecializer.)
                       (%spec := data) (base := base-obj) (base-key := bd.base-key)
                       (predicates := preds) (depth := 1))))
         (record-spec-evidence! obj data))))))

(def (pred-spec base-or-pred . more)
  (cond
    ((and (procedure? base-or-pred) (null? more))
     (predicate-specializer base-or-pred))
    ((and (pair? more) (andmap procedure? more))
     (foldl (lambda (p acc) (predicate-specializer p base: acc))
            (coerce-specializer base-or-pred)
            more))
    (else
     (error "pred-spec expects (pred) or (base pred ...)" base-or-pred more))))

(def (and-spec base . predicates)
  (unless (and (pair? predicates) (andmap procedure? predicates))
    (error "and-spec requires a base specializer and one or more predicates" base predicates))
  (foldl (lambda (p acc) (predicate-specializer p base: acc))
         (coerce-specializer base)
         predicates))

(define-type (EqlSpecializer. @ Specializer. value test base)
  kind: 'eql
  rank: 3)

(def (eql-specializer value test: (test equal?) base: (base AnySpec))
  (unless (procedure? test)
    (error "eql-specializer test must be a procedure" test))
  (def base-obj (coerce-specializer base))
  (def bd (extract-spec-data base-obj))
  (using (bd :- spec-data)
    (let* ((data (make-spec-data 'eql 3 bd.base-key bd.target base-obj '() 0 value test))
           (obj (.o (:: @ EqlSpecializer.)
                    (%spec := data) (value := value) (test := test)
                    (base := base-obj) (base-key := bd.base-key))))
      (record-spec-evidence! obj data))))

(def eql-spec eql-specializer)

(def (coerce-specializer spec)
  (cond
    ((specializer? spec) spec)
    ((or (not spec) (eq? spec 'any) (eq? spec disp.any)) AnySpec)
    ((symbol? spec) (prototype-specializer spec))
    ((disp.specializer? spec)
     (let (name (disp.specializer-name spec))
       (if name (prototype-specializer name) AnySpec)))
    (else (error "invalid specializer designator" spec))))

;;; 3. Accessors, Matching & Exact Specificity Ordering
(def (specializer-kind (spec : object)) => :symbol
  (spec-data-kind (extract-spec-data spec)))

(def (specializer-rank (spec : object)) => :fixnum
  (spec-data-rank (extract-spec-data spec)))

(def (specializer-base-key (spec : object))
  (spec-data-base-key (extract-spec-data spec)))

(def (spec-data-matches? (d :- spec-data) value (precedence-list : :list)) => :boolean
  (if (case d.kind
        ((any) #t)
        ((prototype) (memq d.target precedence-list))
        ((predicate)
         (and (spec-data-matches? (extract-spec-data d.base-spec) value precedence-list)
              (let loop ((ps d.predicates))
                (or (null? ps)
                    (and ((car ps) value)
                         (loop (cdr ps)))))))
        ((eql)
         (and (d.eql-test d.eql-value value)
              (spec-data-matches? (extract-spec-data d.base-spec) value precedence-list)))
        (else #f))
    #t #f))

(def (specializer-matches? (spec : object) value (precedence-list : :list)) => :boolean
  (spec-data-matches? (extract-spec-data spec) value precedence-list))

(def (list-eq-same? (a : :list) (b : :list)) => :boolean
  (if (let loop ((xs a) (ys b))
        (cond
          ((null? xs) (null? ys))
          ((null? ys) #f)
          ((eq? (car xs) (car ys)) (loop (cdr xs) (cdr ys)))
          (else #f)))
    #t #f))

(def (specializer-equal? (a : object) (b : object)) => :boolean
  (if (or (eq? a b)
          (let ((da (extract-spec-data a))
                (db (extract-spec-data b)))
            (using ((da :- spec-data) (db :- spec-data))
              (and (eq? da.kind db.kind)
                   (case da.kind
                     ((any) #t)
                     ((prototype) (eq? da.target db.target))
                     ((predicate)
                      (and (specializer-equal? da.base-spec db.base-spec)
                           (list-eq-same? da.predicates db.predicates)))
                     ((eql)
                      (and (eq? da.eql-test db.eql-test)
                           (da.eql-test da.eql-value db.eql-value)
                           (specializer-equal? da.base-spec db.base-spec)))
                     (else #f))))))
    #t #f))

(def (precedence-index (target : :symbol) (precedence-list : :list)) => :fixnum
  (let loop ((rest precedence-list) (i 0))
    (cond
      ((null? rest) (fx+ i 1000000))
      ((eq? (car rest) target) (using (i :- :fixnum) i))
      (else (loop (cdr rest) (fx+ i 1))))))

(def (list-eq-subset? (small : :list) (big : :list)) => :boolean
  (if (let loop ((rest small))
        (or (null? rest)
            (and (memq (car rest) big)
                 (loop (cdr rest)))))
    #t #f))

;; Compare two specializers with respect to one argument's C4 precedence list:
;; returns -1 if a is strictly more specific, 1 if b is strictly more specific, 0 on tie.
(def (compare-spec-data (da :- spec-data) (db :- spec-data) (precedence-list : :list)) => :fixnum
  (cond
    ((fx> da.rank db.rank) -1)
    ((fx< da.rank db.rank) 1)
    (else
     (case da.kind
       ((any) 0)
       ((prototype)
        (if (eq? da.target db.target)
          0
          (let ((ia (precedence-index da.target precedence-list))
                (ib (precedence-index db.target precedence-list)))
            (cond ((fx< ia ib) -1)
                  ((fx> ia ib) 1)
                  (else 0)))))
       ((predicate)
        (let (base-cmp (compare-spec-data (extract-spec-data da.base-spec)
                                          (extract-spec-data db.base-spec)
                                          precedence-list))
          (if (not (fx= base-cmp 0))
            base-cmp
            (cond
              ((and (fx> da.depth db.depth) (list-eq-subset? db.predicates da.predicates)) -1)
              ((and (fx> db.depth da.depth) (list-eq-subset? da.predicates db.predicates)) 1)
              ((fx> da.depth db.depth) -1)
              ((fx< da.depth db.depth) 1)
              (else 0)))))
       ((eql)
        (compare-spec-data (extract-spec-data da.base-spec)
                           (extract-spec-data db.base-spec)
                           precedence-list))
       (else 0)))))

(def (compare-specializers (a : object) (b : object) (precedence-list : :list)) => :fixnum
  (if (eq? a b)
    0
    (compare-spec-data (extract-spec-data a) (extract-spec-data b) precedence-list)))

(def (specializer-before? (a : object) (b : object) (precedence-list : :list)) => :boolean
  (fx< (compare-specializers a b precedence-list) 0))

;; Total deterministic ordering over specializer tuples along arg-order axes,
;; breaking complete ties by registration sequence id.
(def (specializer-tuple-before? (specs-a :- :vector) (specs-b :- :vector)
                                (shape-vec :- :vector) (arg-order : :list)
                                (id-a : :fixnum := 0) (id-b : :fixnum := 0)) => :boolean
  (if (let loop ((axes arg-order))
        (if (null? axes)
          (fx< id-a id-b)
          (let* ((axis (car axes))
                 (cmp (compare-spec-data (vector-ref specs-a axis)
                                         (vector-ref specs-b axis)
                                         (vector-ref shape-vec axis))))
            (cond
              ((fx< cmp 0) #t)
              ((fx> cmp 0) #f)
              (else (loop (cdr axes)))))))
    #t #f))

;;; 4. Sparse-Indexed SpecializerGeneric (composing MethodIndex + MethodCombination.)
(defstruct spec-entry
  ((id :- :fixnum)
   (spec-objs :- :list)
   (specs :- :vector)        ;; vector of spec-data for zero-dispatch matching/sorting
   (base-path :- :list)      ;; list of disp.specializer keys for sparse MethodIndex
   (has-guards? :- :boolean) ;; #t iff any axis is predicate or eql
   contribution)
  final: #t)

(defstruct specializer-generic-desc
  ((arity :- :fixnum)
   (inputs :- :list)
   output
   (output-rev :- :fixnum)
   (output-any? :- :boolean)
   (output-fn :- :procedure)
   (precedence :- :procedure)
   (combination :- object)
   (combiner :- :procedure)
   (admit? :- :procedure)
   (arg-order :- :list)
   (next-id :- :fixnum)
   (entries :- :list)
   (underlying :- disp.multimethod))
  final: #t)

(define-type (SpecializerGeneric @ Type.)
  .element?: (lambda (value)
               (and (object? value)
                    (.has? value .type) (eq? (.@ value .type) @)
                    (.has? value %desc) (specializer-generic-desc? (.@ value %desc)))))

(define-type (SpecializerGeneric. @ [] %desc)
  .type: SpecializerGeneric)

(def (specializer-generic? value) => :boolean
  (if (element? SpecializerGeneric value) #t #f))

(def sg-type-revision (object-revision SpecializerGeneric))
(def sg-evidence-table
  (make-hash-table-eq weak-keys: #t lock: (make-mutex 'specializer-generic-evidence)))

(defstruct sg-evidence ((revision :- :integer) (desc :- specializer-generic-desc)) final: #t)

(def (wrap-specializer-generic (desc : specializer-generic-desc))
  (def obj (.o (:: @ SpecializerGeneric.) (%desc := desc)))
  (when (= (object-revision SpecializerGeneric) sg-type-revision)
    (hash-put! sg-evidence-table obj (make-sg-evidence (object-revision obj) desc)))
  obj)

(def (require-specializer-generic (generic : object)) => specializer-generic-desc
  (let ((ev (and (not (%slot-read-active?))
                 (= (object-revision SpecializerGeneric) sg-type-revision)
                 (hash-get sg-evidence-table generic))))
    (if (and (sg-evidence? ev)
             (using (ev :- sg-evidence)
               (= ev.revision (object-revision generic))))
      (sg-evidence-desc ev)
      (begin
        (unless (specializer-generic? generic)
          (error "expected SpecializerGeneric" generic))
        (let (d (.@ generic %desc))
          (using (d :- specializer-generic-desc) d))))))

(def (valid-arg-order? (order : :list) (arity : :fixnum)) => :boolean
  (if (and (fx= (length order) arity)
           (let ((seen (make-vector arity #f)))
             (let loop ((rest order))
               (or (null? rest)
                   (let (idx (car rest))
                     (and (fixnum? idx) (fx>= idx 0) (fx< idx arity)
                          (not (vector-ref seen idx))
                          (begin
                            (vector-set! seen idx #t)
                            (loop (cdr rest)))))))))
    #t #f))

(def (make-specializer-generic (inputs : :list)
                               output
                               (precedence : :procedure)
                               combination: (combination proto.StandardCombination.)
                               arity: (arity (length inputs))
                               arg-order: (arg-order #f))
  (for-each (cut validate Type <>) (cons output inputs))
  (unless (proto.method-combination? combination)
    (error "specializer generic requires a MethodCombination" combination))
  (unless (and (fixnum? arity) (fx>= arity 0))
    (error "specializer generic arity must be a non-negative fixnum" arity))
  (def order (or arg-order (iota arity)))
  (unless (valid-arg-order? order arity)
    (error "invalid arg-order permutation" order arity))
  (def out-fn (let (v (.ref output '.validate))
                (unless (procedure? v) (error "Type .validate must be a procedure" output))
                (using (v :- :procedure) v)))
  (def admit (.@ combination .admit?))
  (def combiner (proto.combiner-of combination))
  ;; Underlying sparse MethodIndex validates inputs and caches candidate buckets
  ;; per shape; candidate filtering, generalized ranking, combination & output
  ;; validation happen over the narrowed candidate bucket.
  (def underlying
    (disp.make inputs Any precedence
      (lambda (entries _args) entries)
      arity spec-entry?))
  (wrap-specializer-generic
    (make-specializer-generic-desc
      arity (map identity inputs) output
      (object-revision output) (eq? output Any) out-fn
      precedence combination combiner admit
      (map identity order) 0 '() underlying)))

(def (build-spec-entry (desc :- specializer-generic-desc) (raw-specs : :list) contribution) => spec-entry
  (unless (fx= (length raw-specs) desc.arity)
    (error "specializer path arity mismatch" desc.arity (length raw-specs)))
  (unless (desc.admit? contribution)
    (error "contribution rejected by method combination" (.@ desc.combination name) contribution))
  (def spec-objs (map coerce-specializer raw-specs))
  (def spec-datas (map extract-spec-data spec-objs))
  (def has-guards? (ormap (lambda (d) (fx>= (spec-data-rank d) 2)) spec-datas))
  (def base-path (map spec-data-base-key spec-datas))
  (make-spec-entry desc.next-id spec-objs (list->vector spec-datas) base-path
                   (if has-guards? #t #f) contribution))

(def (spec-objs-equal? (a : :list) (b : :list)) => :boolean
  (if (let loop ((xs a) (ys b))
        (cond
          ((null? xs) (null? ys))
          ((null? ys) #f)
          ((specializer-equal? (car xs) (car ys)) (loop (cdr xs) (cdr ys)))
          (else #f)))
    #t #f))

(def (base-path-equal? (a : :list) (b : :list)) => :boolean
  (if (let loop ((xs a) (ys b))
        (cond
          ((null? xs) (null? ys))
          ((null? ys) #f)
          ((eq? (disp.specializer-name (car xs)) (disp.specializer-name (car ys)))
           (loop (cdr xs) (cdr ys)))
          (else #f)))
    #t #f))

(def (rebuild-base-bucket (mm : disp.multimethod) (base-path : :list) (all-entries : :list)) => disp.multimethod
  (def same-bucket (filter (lambda (e) (base-path-equal? (spec-entry-base-path e) base-path))
                           all-entries))
  (def cleared (disp.erase mm base-path))
  (let (res (foldl (lambda (e acc) (disp.contribute acc base-path e)) cleared same-bucket))
    (using (res :- disp.multimethod) res)))

(def (specializer-contribute (generic : object) (raw-specs : :list) contribution)
  (def desc (require-specializer-generic generic))
  (using (desc :- specializer-generic-desc)
    (def entry (build-spec-entry desc raw-specs contribution))
    (def next-entries (append desc.entries (list entry)))
    (def next-mm (disp.contribute desc.underlying (spec-entry-base-path entry) entry))
    (wrap-specializer-generic
      (make-specializer-generic-desc
        desc.arity desc.inputs desc.output desc.output-rev desc.output-any? desc.output-fn
        desc.precedence desc.combination desc.combiner desc.admit? desc.arg-order
        (fx+ desc.next-id 1) next-entries next-mm))))

;; Replace any existing entries with the exact same specializer tuple while
;; leaving distinct specializers sharing the same base key intact.
(def (specializer-register (generic : object) (raw-specs : :list) contribution)
  (def desc (require-specializer-generic generic))
  (using (desc :- specializer-generic-desc)
    (def entry (build-spec-entry desc raw-specs contribution))
    (def kept (filter (lambda (e)
                        (not (spec-objs-equal? (spec-entry-spec-objs e)
                                               (spec-entry-spec-objs entry))))
                      desc.entries))
    (def next-entries (append kept (list entry)))
    (def next-mm (rebuild-base-bucket desc.underlying (spec-entry-base-path entry) next-entries))
    (wrap-specializer-generic
      (make-specializer-generic-desc
        desc.arity desc.inputs desc.output desc.output-rev desc.output-any? desc.output-fn
        desc.precedence desc.combination desc.combiner desc.admit? desc.arg-order
        (fx+ desc.next-id 1) next-entries next-mm))))

(def (specializer-erase (generic : object) (raw-specs : :list))
  (def desc (require-specializer-generic generic))
  (using (desc :- specializer-generic-desc)
    (unless (fx= (length raw-specs) desc.arity)
      (error "specializer path arity mismatch" desc.arity (length raw-specs)))
    (def target-objs (map coerce-specializer raw-specs))
    (def base-path (map (lambda (s) (spec-data-base-key (extract-spec-data s))) target-objs))
    (def next-entries (filter (lambda (e) (not (spec-objs-equal? (spec-entry-spec-objs e) target-objs)))
                              desc.entries))
    (def next-mm (rebuild-base-bucket desc.underlying base-path next-entries))
    (wrap-specializer-generic
      (make-specializer-generic-desc
        desc.arity desc.inputs desc.output desc.output-rev desc.output-any? desc.output-fn
        desc.precedence desc.combination desc.combiner desc.admit? desc.arg-order
        desc.next-id next-entries next-mm))))

(def (spec-entry-matches? (entry :- spec-entry) (args-vec :- :vector) (shape-vec :- :vector)) => :boolean
  (if (or (not entry.has-guards?)
          (let* ((specs entry.specs)
                 (len (vector-length specs)))
            (let loop ((i 0))
              (or (fx= i len)
                  (and (spec-data-matches? (vector-ref specs i)
                                           (vector-ref args-vec i)
                                           (vector-ref shape-vec i))
                       (loop (fx+ i 1)))))))
    #t #f))

(def (rank-applicable-entries (candidates : :list) (args : :list)
                              (shape : :list) (arg-order : :list)) => :list
  (if (null? candidates)
    '()
    (let* ((args-vec (list->vector args))
           (shape-vec (list->vector shape))
           (matched (filter (lambda (e) (spec-entry-matches? e args-vec shape-vec))
                            candidates)))
      (if (or (null? matched) (null? (cdr matched)))
        matched
        (let (sorted (list-sort
                       (lambda (a b)
                         (using ((a :- spec-entry) (b :- spec-entry))
                           (specializer-tuple-before? a.specs b.specs shape-vec arg-order a.id b.id)))
                       matched))
          (using (sorted :- :list) sorted))))))

(def (specializer-applicable (generic : object) . args) => :list
  (def desc (require-specializer-generic generic))
  (using (desc :- specializer-generic-desc)
    (def candidates (disp.inspect desc.underlying 'call args))
    (def shape (desc.precedence args))
    (map spec-entry-contribution
         (rank-applicable-entries candidates args shape desc.arg-order))))

(def (validate-specializer-output (desc :- specializer-generic-desc) result)
  (if (and (not (%slot-read-active?))
           (fx= (object-revision desc.output) desc.output-rev))
    (if desc.output-any? result (desc.output-fn result))
    (validate desc.output result)))

(def (specializer-call (generic : object) . args)
  (def desc (require-specializer-generic generic))
  (using (desc :- specializer-generic-desc)
    (defvalues (candidates next-mm) (apply disp.call desc.underlying args))
    (def shape (desc.precedence args))
    (def ordered (rank-applicable-entries candidates args shape desc.arg-order))
    (def contribs (map spec-entry-contribution ordered))
    (def result (validate-specializer-output desc (desc.combiner contribs args)))
    (values result
            (if (eq? next-mm desc.underlying)
              generic
              (wrap-specializer-generic
                (make-specializer-generic-desc
                  desc.arity desc.inputs desc.output desc.output-rev desc.output-any? desc.output-fn
                  desc.precedence desc.combination desc.combiner desc.admit? desc.arg-order
                  desc.next-id desc.entries next-mm))))))

(def (specializer-invoke (generic : object) . args)
  (let-values (((result _) (apply specializer-call generic args)))
    result))

(def (specializer-cache-size (generic : object)) => :fixnum
  (let (n (disp.cache-size (specializer-generic-desc-underlying (require-specializer-generic generic))))
    (using (n :- :fixnum) n)))

(def (specializer-entry-count (generic : object)) => :fixnum
  (length (specializer-generic-desc-entries (require-specializer-generic generic))))

;;; 5. Racket-Style Declarative Macros
(defrules defspecializer-generic (->)
  ((_ name (in-type ...) -> out-type precedence: prec opts ...)
   (def name
     (make-specializer-generic (list in-type ...) out-type prec opts ...))))

(defrules extend-specializer-generic ()
  ((_ gf) gf)
  ((_ gf ((spec ...) replace: contrib) rest ...)
   (extend-specializer-generic
     (specializer-register gf (list spec ...) contrib) rest ...))
  ((_ gf ((spec ...) contrib) rest ...)
   (extend-specializer-generic
     (specializer-contribute gf (list spec ...) contrib) rest ...)))
