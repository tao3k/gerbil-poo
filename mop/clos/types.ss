;;; -*- Gerbil -*-
;;; SPDX-FileCopyrightText: 2026 tao3k team and Contributors
;;;
;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later

;;; POO CLOS descriptor family.
;;;
;;; This factor owns values and validation only.  Dispatch and mutation policy
;;; remain in their dedicated factors.

(import :clan/poo/object
        :clan/poo/object/read-projection
        (only-in :clan/poo/types/class-validation required-slots? with-present-slot)
        (only-in :clan/poo/mop/prototype prototype-instance?)
        (only-in :clan/poo/mop/prototype define-type Type. Class. Slot Bool Type element? raise-type-error)
        (only-in ./funcs
                 clos-function-name? clos-function-name-list? clos-qualifier?
                 clos-initarg-name-list? clos-default-initargs?)
        ./descriptors)

(export ClosSpecializer ClosLambdaList ClosMethod ClosMethodBundle
        ClosMethodGroup ClosMethodCombination
        ClosGenericProtocol ClosGenericFunction ClosGenericBinding ClosEffectiveMethod
        ClosInvocationFrame ClosFailure ClosUnboundSlotFailure
        ClosDirectSlotDefinition
        ClosEffectiveSlotDefinition ClosClass ClosInstanceState ClosSlotCell
        ClosMopProfile clos-carrier-policy-guard
        make-class-slot-publication class-slot-publication? class-slot-publication-slots
        class-slot-publication-initargs class-slot-publication-backend)

(extern namespace: clan/poo/object %ref-owned-list %registered-field-reader
  %prepared-vector-slot-ref %prepared-vector-slots-ref object-read-value %register-slot-dependencies!
  object-construction-current? %object-all-constant-slots? %object-direct-constant-slots?)
(extern namespace: clan/poo/object/state %object-mutation-epoch)
(import (only-in :clan/poo/object/slot-observation %slot-read-active?
          slot-read-observers-compatible? %call-with-recorded-slot-reads
          slot-read-key slot-read-receiver))
(extern namespace: clan/poo/object/slot-observation %borrow-owned-list)
(extern namespace: clan/poo/object/read-projection %owned-closed-registration?)

(def (%closed-registered-field-reader candidate)
  (and (%owned-closed-registration?) (%registered-field-reader candidate)))

;; Closed groups contain only stock predicates over already registered reads.
;; A probe miss resumes the original sequence with its ordinary effect boundary.
(defrules check-closed-slots (owned-list)
  ((_ read ordinary) #t)
  ((_ read ordinary (name predicate owned-list) remaining ...)
   (let (value (read 'name))
     (if (eq? value absent-value) (ordinary)
       (and (predicate (%borrow-owned-list value))
            (check-closed-slots read ordinary remaining ...)))))
  ((_ read ordinary (name predicate) remaining ...)
   (let (value (read 'name))
     (if (eq? value absent-value) (ordinary)
       (and (predicate value) (check-closed-slots read ordinary remaining ...))))))

(defrules ordinary-closed-slot (owned-list)
  ((_ receiver (name predicate owned-list))
   (required-slots? receiver (name predicate read: %ref-owned-list)))
  ((_ receiver (name predicate))
   (required-slots? receiver (name predicate))))

(defrule (closed-required-slots? candidate field ...)
  (let* ((receiver candidate) (read (%closed-registered-field-reader receiver)))
    (def (ordinary) (and (ordinary-closed-slot receiver field) ... #t))
    (if read (check-closed-slots read ordinary field ...) (ordinary))))

;; Call-local pure-dispatch verification cache. Active during quiet, hook-free
;; CLOS dispatch when all core CLOS type declarations retain their initial stock
;; revisions. Before method-body entry, all validated carriers hit directly.
;; After method-body entry (%enter-clos-body!), hits remain valid ONLY when
;; (%object-mutation-epoch) is unchanged (zero POO mutations anywhere in memory),
;; every cached graph node was verified pure-constant (zero computed slots /
;; protocol hooks), and ClosEffectiveMethod still checks its live list spines
;; against any raw pair mutation. Protocol hooks and long-form builders still
;; permanently revoke the cache via %revoke-pure-dispatch-cache!.
(defstruct pure-dispatch-cache
  ((active? :- :boolean)
   (body-entered? :- :boolean)
   (purity-checked? :- :boolean)
   (all-constant? :- :boolean)
   (epoch :- :fixnum)
   (generic-obj :- (Maybe object)) (generic-rev :- (Maybe :fixnum))
   (effective-obj :- (Maybe object)) (effective-rev :- (Maybe :fixnum))
   methods (methods-count :- :fixnum)
   classes (classes-count :- :fixnum)
   states (states-count :- :fixnum))
  final: #t)

(def %clos-pure-dispatch-cache (make-parameter #f))

(def (%quiet-clos-dispatch?) => :boolean
  (if (and (not (%slot-read-active?))
           (slot-read-observers-compatible? '())
           (not (current-owned-read-open-guard)))
    #t #f))

(def (%start-pure-dispatch-cache) => pure-dispatch-cache
  (make-pure-dispatch-cache #t #f #f #t (%object-mutation-epoch) #f #f #f #f '() 0 '() 0 '() 0))

(def (%enter-clos-body!) => :void
  (let (cache (%clos-pure-dispatch-cache))
    (when cache
      (using (cache :- pure-dispatch-cache)
        (set! cache.body-entered? #t))))
  (void))

(def (%revoke-pure-dispatch-cache!) => :void
  (let (cache (%clos-pure-dispatch-cache))
    (when cache
      (using (cache :- pure-dispatch-cache)
        (set! cache.active? #f))))
  (void))

(def clos-class-validated-slots
  '(identity direct-superclasses direct-slots default-initargs generation
    slot-missing-handler slot-unbound-handler direct-subclasses
    redefinition-update-handler different-class-update-handler
    documentation metaclass))

(def clos-direct-slot-validated-slots
  '(identity allocation initargs initfunction readers writers documentation))

;; SMP-locked weak-keyed revision cache of verified pure-constant CLOS carriers
;; (maps obj -> revision at which obj + its direct descriptor subtree had zero
;; computed slots / protocol hooks). Checked lazily ONLY on post-body hits so
;; 1-method, long-combination, and reflection calls pay zero purity-scan cost.
(def pure-carrier-revisions
  (make-hash-table-eq weak-keys: #t lock: (make-mutex 'pure-carrier-revisions)))

(def (cached-pure-object? (obj : object) (verify : :procedure)) => :boolean
  (let ((rev (object-revision obj)))
    (if (eq? (hash-get pure-carrier-revisions obj) rev)
      #t
      (let (ok (verify obj))
        (when (and ok (eq? (object-revision obj) rev))
          (hash-put! pure-carrier-revisions obj rev))
        (if ok #t #f)))))

(def (pure-class-carrier? (cls : object)) => :boolean
  (cached-pure-object? cls
    (lambda (c)
      (and (%object-direct-constant-slots? c clos-class-validated-slots)
           (let (slots (%borrow-owned-list (%prepared-vector-slot-ref c 'direct-slots)))
             (or (not (list? slots))
                 (andmap (lambda (ds)
                           (and (object? ds)
                                (%object-direct-constant-slots? ds clos-direct-slot-validated-slots)))
                         slots)))))))

(def (pure-method-carrier? (m : object)) => :boolean
  (cached-pure-object? m
    (lambda (meth)
      (and (%object-all-constant-slots? meth)
           (let ((ll (%prepared-vector-slot-ref meth 'lambda-list))
                 (specs (%borrow-owned-list (%prepared-vector-slot-ref meth 'specializers))))
             (and (or (not ll) (and (object? ll) (%object-all-constant-slots? ll)))
                  (list? specs)
                  (andmap (lambda (sp)
                            (and (object? sp) (%object-all-constant-slots? sp)
                                 (let (k (%prepared-vector-slot-ref sp 'kind))
                                   (or (not (eq? k 'class))
                                       (let (tgt (%prepared-vector-slot-ref sp 'target))
                                         (and (object? tgt) (pure-class-carrier? tgt)))))))
                          specs)))))))

(def (pure-generic-carrier? (gf : object)) => :boolean
  (cached-pure-object? gf
    (lambda (g)
      (and (%object-all-constant-slots? g)
           (let ((ll (%prepared-vector-slot-ref g 'lambda-list))
                 (ms (%borrow-owned-list (%prepared-vector-slot-ref g 'methods))))
             (and (object? ll) (%object-all-constant-slots? ll)
                  (list? ms) (andmap pure-method-carrier? ms)))))))

(def (pure-bucket-all? bucket (pred : :procedure)) => :boolean
  (if (hash-table? bucket)
    (not (hash-find (lambda (k _v) (not (pred k))) bucket))
    (let loop ((rest bucket))
      (or (null? rest)
          (and (pred (caar rest)) (loop (cdr rest)))))))

(def (ensure-post-body-purity! (cache :- pure-dispatch-cache)) => :boolean
  (if cache.purity-checked?
    cache.all-constant?
    (let* ((gf cache.generic-obj)
           (ok (and (or (not gf) (pure-generic-carrier? gf))
                    (pure-bucket-all? cache.methods pure-method-carrier?)
                    (pure-bucket-all? cache.classes pure-class-carrier?)
                    (pure-bucket-all? cache.states
                      (lambda (st) (cached-pure-object? st %object-all-constant-slots?))))))
      (set! cache.all-constant? (if ok #t #f))
      (set! cache.purity-checked? #t)
      cache.all-constant?)))

(def (pure-cache-usable? (cache :- pure-dispatch-cache) (allow-post-body? :- :boolean)) => :boolean
  (and cache.active?
       (fx= (%object-mutation-epoch) cache.epoch)
       (%quiet-clos-dispatch?)
       (%stock-clos-validators-current?)
       (or (not cache.body-entered?)
           (and allow-post-body? (ensure-post-body-purity! cache)))))

(def (pure-bucket-hit? bucket candidate rev) => :boolean
  (if (hash-table? bucket)
    (eq? (hash-get bucket candidate) rev)
    (let loop ((rest bucket))
      (and (pair? rest)
           (let (entry (car rest))
             (if (eq? (car entry) candidate)
               (eq? (cdr entry) rev)
               (loop (cdr rest))))))))

(def (pure-bucket-put bucket (count :- :fixnum) candidate rev)
  (cond
    ((hash-table? bucket)
     (hash-put! bucket candidate rev)
     (values bucket count))
    ((fx>= count 8)
     (let (tbl (make-hash-table-eq))
       (let loop ((rest bucket))
         (unless (null? rest)
           (let (entry (car rest))
             (hash-put! tbl (car entry) (cdr entry)))
           (loop (cdr rest))))
       (hash-put! tbl candidate rev)
       (values tbl (fx+ count 1))))
    (else
     (values (cons (cons candidate rev) bucket) (fx+ count 1)))))

(defrule (pure-dispatch-singleton-check? candidate allow-post-body? obj-ref rev-ref obj-set! rev-set! body)
  (let (cache (%clos-pure-dispatch-cache))
    (if (and cache (object? candidate)
             (pure-cache-usable? cache allow-post-body?))
      (let (rev (object-revision candidate))
        (if (and (eq? candidate (obj-ref cache)) (eq? rev (rev-ref cache)))
          #t
          (let (ok body)
            (when (and ok
                       (pure-cache-usable? cache allow-post-body?)
                       (eq? (object-revision candidate) rev))
              (obj-set! cache candidate)
              (rev-set! cache rev))
            ok)))
      body)))

(defrule (pure-dispatch-bucket-check? candidate bucket-ref count-ref bucket-set! count-set! body)
  (let (cache (%clos-pure-dispatch-cache))
    (if (and cache (object? candidate)
             (pure-cache-usable? cache #t))
      (let (rev (object-revision candidate))
        (if (pure-bucket-hit? (bucket-ref cache) candidate rev)
          #t
          (let (ok body)
            (when (and ok
                       (pure-cache-usable? cache #t)
                       (eq? (object-revision candidate) rev))
              (let-values (((next-bucket next-count)
                            (pure-bucket-put (bucket-ref cache) (count-ref cache) candidate rev)))
                (bucket-set! cache next-bucket)
                (count-set! cache next-count)))
            ok)))
      body)))

(def (specializer-kind? value) => :boolean
  (if (memq value '(any class prototype eql)) #t #f))

(def (method-combination? value) => :boolean
  (if (and (object? value)
           (prototype-instance? (.ref ClosMethodCombination 'proto) value))
    #t #f))

(def (generic-protocol? value) => :boolean
  (if (and (object? value)
           (prototype-instance? (.ref ClosGenericProtocol 'proto) value))
    #t #f))

(def (specializers? value) => :boolean
  (if (and (list? value)
           (andmap (cut element? ClosSpecializer <>) value))
    #t #f))

(def (clos-lambda-list-element? candidate)
  (and (prototype-instance? (.ref ClosLambdaList 'proto) candidate)
       (closed-required-slots? candidate
         (required natural?)
         (optional natural?)
         (rest? boolean?)
         (key? boolean?)
         (keys clos-initarg-name-list? owned-list)
         (allow-other-keys? boolean?))))

;;; Lambda-list descriptors retain only the congruence and call-admission
;;; shape; lexical parameter bindings remain in hygienic method expansions.
(define-type (ClosLambdaList @ ClosType.)
  proto: (clos-prototype ClosLambdaList 'clos/lambda-list)
  .element?: clos-lambda-list-element?)

(def (lambda-list-or-false? value)
  (or (not value) (element? ClosLambdaList value)))

(def (methods? value)
  (and (list? value)
       (andmap (cut element? ClosMethod <>) value)))

(def (argument-precedence-order? value)
  (and (list? value) (andmap natural? value)))

(def (clos-specializer-element? candidate)
  (def (target-valid? kind target)
    (case kind
      ((any) (not (target)))
      ((class) (element? ClosClass (target)))
      ((prototype) (object? (target)))
      ((eql) #t)
      (else #f)))
  (def (ordinary)
    (and (required-slots? candidate (kind specializer-kind?) (target any-value?))
         (target-valid? (.ref candidate 'kind) (lambda () (.ref candidate 'target)))))
  (and (prototype-instance? (.ref ClosSpecializer 'proto) candidate)
       (let (read (%closed-registered-field-reader candidate))
         (if read
           (let (kind (read 'kind))
             (cond
              ((eq? kind absent-value) (ordinary))
              ((not (specializer-kind? kind)) #f)
              (else
               (let (target (read 'target))
                 (if (eq? target absent-value) (ordinary)
                   (target-valid? kind (lambda () target)))))))
           (ordinary)))))

;;; Boundary: a specializer records only matching identity; it never owns or
;;; mutates a class, prototype, or argument value.
(define-type (ClosSpecializer @ ClosType.)
  proto: (clos-prototype ClosSpecializer 'clos/specializer)
  .element?: clos-specializer-element?)

(def (clos-method-element? candidate)
  (pure-dispatch-bucket-check? candidate
    pure-dispatch-cache-methods pure-dispatch-cache-methods-count
    pure-dispatch-cache-methods-set! pure-dispatch-cache-methods-count-set!
    (and (prototype-instance? (.ref ClosMethod 'proto) candidate)
         (required-slots? candidate
           (identity clos-function-name?)
           (specializers specializers? read: %ref-owned-list))
         (closed-required-slots? candidate
           (qualifier clos-qualifier? owned-list) (body procedure?))
         (required-slots? candidate (lambda-list lambda-list-or-false?))
         (closed-required-slots? candidate
           (generic-function any-value?) (synthetic-effective-method? boolean?)))))

;;; Invariant: a method is executable only through a generic-owned applicable
;;; effective method; its body is not a standalone public procedure contract.
(define-type (ClosMethod @ ClosType.)
  proto: (clos-prototype ClosMethod 'clos/method)
  .element?: clos-method-element?)

(def (combination-kind? value)
  (if (memq value '(standard short long)) #t #f))

(def (combination-order? value)
  (if (memq value '(most-specific-first most-specific-last)) #t #f))

(def (operator-or-false? value)
  (or (not value) (symbol? value) (procedure? value)))

(def (method-group-matcher? value)
  (or (eq? value '*) (list? value) (pair? value) (procedure? value)))

(def (method-group-matchers? value)
  (and (list? value) (pair? value) (andmap method-group-matcher? value)))

(def (clos-method-group-element? candidate)
  (and (prototype-instance? (.ref ClosMethodGroup 'proto) candidate)
       (required-slots? candidate
         (identity symbol?)
         (matchers method-group-matchers?)
         (order combination-order?)
         (required? boolean?)
         (description string-or-false?))))

;;; A long-form method group owns qualifier selection, order, requirement, and
;;; reflection text without owning executable method bodies.
(define-type (ClosMethodGroup @ ClosType.)
  proto: (clos-prototype ClosMethodGroup 'clos/method-group)
  .element?: clos-method-group-element?)

(def (method-groups? value)
  (and (list? value) (andmap (cut element? ClosMethodGroup <>) value)))

(def (clos-method-combination-element? candidate)
  (and (prototype-instance? (.ref ClosMethodCombination 'proto) candidate)
       (required-slots? candidate
         (identity symbol?)
         (kind combination-kind?)
         (operator operator-or-false?)
         (order combination-order?)
         (identity-with-one-argument? boolean?)
         (groups method-groups?)
         (effective-builder procedure-or-false?)
         (configurer procedure-or-false?)
         (configuration list?)
         (documentation string-or-false?)
         (.admits-qualifier? procedure?))))

;;; A method-combination descriptor is inert POO policy data.  Dispatch owns
;;; invocation, and a long-form builder can only return a checked effective method.
(define-type (ClosMethodCombination @ ClosType.)
  proto: (clos-prototype ClosMethodCombination 'clos/method-combination)
  .element?: clos-method-combination-element?)

(def (clos-generic-protocol-element? candidate)
  (and (prototype-instance? (.ref ClosGenericProtocol 'proto) candidate)
       (required-slots? candidate
         (identity symbol?)
         (no-applicable-method procedure-or-false?)
         (no-next-method procedure-or-false?)
         (compute-applicable-methods procedure-or-false?)
         (compute-effective-method procedure-or-false?))))

;;; Generic protocol hooks are collected behind one named POO object so raw
;;; procedures never become an unowned parallel public dispatch surface.
(define-type (ClosGenericProtocol @ ClosType.)
  proto: (clos-prototype ClosGenericProtocol 'clos/generic-protocol)
  .element?: clos-generic-protocol-element?)

(def (clos-method-bundle-element? candidate)
  (and (prototype-instance? (.ref ClosMethodBundle 'proto) candidate)
       (required-slots? candidate
         (identity symbol?)
         (protocol generic-protocol?)
         (methods methods?)
         (documentation string-or-false?))))

;;; A bundle is the checked composition unit between one generic protocol and
;;; a method family.  It owns no registry and performs no dispatch itself.
(define-type (ClosMethodBundle @ ClosType.)
  proto: (clos-prototype ClosMethodBundle 'clos/method-bundle)
  .element?: clos-method-bundle-element?)

(def (clos-generic-function-element? candidate)
  (pure-dispatch-singleton-check? candidate
    #t
    pure-dispatch-cache-generic-obj pure-dispatch-cache-generic-rev
    pure-dispatch-cache-generic-obj-set! pure-dispatch-cache-generic-rev-set!
    (and (prototype-instance? (.ref ClosGenericFunction 'proto) candidate)
         (closed-required-slots? candidate
           (identity clos-function-name? owned-list) (required natural?) (rest? boolean?)
           (argument-precedence-order argument-precedence-order? owned-list))
         (required-slots? candidate
           (method-combination method-combination?)
           (methods methods? read: %ref-owned-list)
           (generation natural?)
           (lambda-list (cut element? ClosLambdaList <>))
           (protocol generic-protocol?))
         (closed-required-slots? candidate
           (documentation string-or-false?)
           (generic-function-class any-value?)
           (method-class any-value?)
           (declarations list? owned-list)))))

;;; Boundary: a generic value is the stable ANSI generic-function identity;
;;; method-set generation is a mutation counter, not a replacement object.
(define-type (ClosGenericFunction @ ClosType.)
  proto: (clos-prototype ClosGenericFunction 'clos/generic-function)
  .element?: clos-generic-function-element?)

(def (clos-generic-binding-element? candidate)
  (and (prototype-instance? (.ref ClosGenericBinding 'proto) candidate)
       (required-slots? candidate
         (identity clos-function-name?)
         (current (cut element? ClosGenericFunction <>)))))

;;; A binding is the explicit effect owner for top-level defmethod evolution;
;;; each current value remains an immutable generic generation.
(define-type (ClosGenericBinding @ ClosType.)
  proto: (clos-prototype ClosGenericBinding 'clos/generic-binding)
  .element?: clos-generic-binding-element?)

(def (clos-effective-method-element? candidate)
  (pure-dispatch-singleton-check? candidate
    #f
    pure-dispatch-cache-effective-obj pure-dispatch-cache-effective-rev
    pure-dispatch-cache-effective-obj-set! pure-dispatch-cache-effective-rev-set!
    (and (prototype-instance? (.ref ClosEffectiveMethod 'proto) candidate)
         (required-slots? candidate
           (generic (cut element? ClosGenericFunction <>))
           (arguments list?)
           (around methods?)
           (before methods?)
           (primary methods?)
           (after methods?)
           (groups list?)
           (executor procedure-or-false?)))))

;;; Invariant: effective methods retain qualifier-separated methods from exactly
;;; one generic generation and one argument set.
(define-type (ClosEffectiveMethod @ ClosType.)
  proto: effective-method-prototype
  .element?: clos-effective-method-element?)

(def effective-method-prototype
  (clos-prototype ClosEffectiveMethod 'clos/effective-method))

(def (next-method? value)
  (or (not value) (procedure? value)))

(def (clos-invocation-frame-element? candidate)
  (and (prototype-instance? (.ref ClosInvocationFrame 'proto) candidate)
       (required-slots? candidate
         (effective-method (cut element? ClosEffectiveMethod <>))
         (arguments list?)
         (next next-method?)
         (qualifier clos-qualifier?)
         (method (cut element? ClosMethod <>)))))

;;; Boundary: the lexical frame owns next-method continuation access; it is not
;;; a serializable or cross-runtime capability.
(define-type (ClosInvocationFrame @ ClosType.)
  proto: invocation-frame-prototype
  .element?: clos-invocation-frame-element?)

;; Replacing a Type validator revises its policy. The carrier's prototype
;; identity still belongs to the same type and must survive recomputation.
(def invocation-frame-prototype
  (clos-prototype ClosInvocationFrame 'clos/invocation-frame))

;; This certificate belongs to the private declarations above, not to whatever
;; public policy a caller installs later. A replaced/edited policy remains
;; usable through ordinary CLOS, but is not silently certified as our code.
(def carrier-declaration-owners
  (list ClosEffectiveMethod ClosInvocationFrame
        (.ref ClosEffectiveMethod 'proto) (.ref ClosInvocationFrame 'proto)))
(def carrier-declaration-revisions (map object-revision carrier-declaration-owners))

(def (%carrier-declarations-current?)
  (andmap (lambda (owner revision) (eq? (object-revision owner) revision))
    carrier-declaration-owners carrier-declaration-revisions))

;; Reuse only these exact procedures, never an override with the same Type.
(def (%stock-call-validator? type procedure (class? #f))
  (cond
   ((eq? type ClosGenericFunction) (eq? procedure clos-generic-function-element?))
   ((eq? type ClosMethod) (eq? procedure clos-method-element?))
   ((eq? type ClosSpecializer) (eq? procedure clos-specializer-element?))
   ((eq? type ClosLambdaList) (eq? procedure clos-lambda-list-element?))
   ((and class? (eq? type ClosClass)) (eq? procedure clos-class-element?))
   (else #f)))

;; Certify only our two original, hook-free carrier predicates/prototypes for
;; ONE dynamic operation. Revisions reject mutate-and-restore callbacks too.
;; This does not certify contributor methods or arbitrary Type predicates.
(def (clos-carrier-policy-guard effective-proto frame-proto)
  (def owners (list ClosEffectiveMethod ClosInvocationFrame effective-proto frame-proto))
  (def revisions (map object-revision owners))
  (def closed?
    (and (andmap eq? owners carrier-declaration-owners)
         (equal? revisions carrier-declaration-revisions)
         (eq? (.ref ClosEffectiveMethod '.element?) clos-effective-method-element?)
         (eq? (.ref ClosInvocationFrame '.element?) clos-invocation-frame-element?)
         (eq? (.ref ClosEffectiveMethod 'proto) effective-proto)
         (eq? (.ref ClosInvocationFrame 'proto) frame-proto)
         (andmap (lambda (owner)
                   (compute-precedence-list! owner)
                   (not (object-protocol owner))) owners)))
  (lambda ()
    ;; Runtime names queries retain these exact owner revisions in an enclosing
    ;; read frame, without forcing policy fields or minting application records.
    (for-each .all-slots owners)
    (and closed? (equal? revisions (map object-revision owners)))))

(def (clos-direct-slot-definition-element? candidate)
  (and (prototype-instance? (.ref ClosDirectSlotDefinition 'proto) candidate)
       (element? Slot candidate)
       (required-slots? candidate
         (identity symbol?)
         (allocation allocation?)
         (initargs clos-initarg-name-list?)
         (initfunction procedure-or-false?)
         (readers clos-function-name-list?)
         (writers clos-function-name-list?)
         (documentation string-or-false?))))

;;; A direct slot is an inert declaration value.  Captured initforms are
;;; represented as thunks so their lexical environment remains Scheme-owned.
(define-type (ClosDirectSlotDefinition @ Slot)
  proto: (.mix (clos-prototype ClosDirectSlotDefinition
                              'clos/direct-slot-definition)
               (.ref Slot 'proto))
  .element?: clos-direct-slot-definition-element?)

(def (class-reference? value)
  (and (object? value)
       (prototype-instance? (.ref ClosClass 'proto) value)))

(def (class-references? value)
  (and (list? value) (andmap class-reference? value)))

(def (clos-effective-slot-definition-element? candidate)
  (and (prototype-instance? (.ref ClosEffectiveSlotDefinition 'proto) candidate)
       (element? Slot candidate)
       (required-slots? candidate
         (identity symbol?)
         (allocation allocation?)
         (initargs clos-initarg-name-list?)
         (initfunction procedure-or-false?)
         (readers clos-function-name-list?)
         (writers clos-function-name-list?)
         (documentation string-or-false?)
         (defining-classes class-references?)
         (storage-class class-reference?))))

;;; Effective slots are immutable projections over the POO class CPL.
(define-type (ClosEffectiveSlotDefinition @ Slot)
  proto: (.mix (clos-prototype ClosEffectiveSlotDefinition
                              'clos/effective-slot-definition)
               (.ref Slot 'proto))
  .element?: clos-effective-slot-definition-element?)

(def (direct-slot-definitions? value)
  (and (list? value)
       (andmap (cut element? ClosDirectSlotDefinition <>) value)))

;; Only the successful stock direct-slot subcheck moves to publication.
;; The proof owner holds no lookup table; the existing weak POO source
;; edges advance its revision when the validation support changes.
(defstruct direct-slot-proof ((class :- object) (generation :- :integer) slots (owner :- object)) final: #t)
(defstruct class-slot-publication (slots initargs backend (direct-proof :- (Maybe direct-slot-proof))) final: #t)

(def stock-slot-policies
  (and (andmap (lambda (type) (zero? (object-revision type)))
               (list ClosDirectSlotDefinition Slot Bool Type))
       (list (list ClosDirectSlotDefinition '.element? clos-direct-slot-definition-element?)
             (list Slot '.element? (.ref Slot '.element?))
             (list Slot '.slot.check (.ref Slot '.slot.check))
             (list Bool '.element? (.ref Bool '.element?))
             (list Type '.element? (.ref Type '.element?)))))

(def (%quiet-direct-slot-check?)
  (and (not (%slot-read-active?)) (slot-read-observers-compatible? '())))

(def (%capture-direct-slot-proof slots action)
  (if (and (pair? slots) stock-slot-policies (%quiet-direct-slot-check?)
           (object-construction-current?)
           (andmap (lambda (policy) (zero? (object-revision (car policy))))
                   stock-slot-policies)
           (list? slots)
           (andmap (lambda (slot)
                     (and (object-precedence-ready? slot) (not (object-protocol slot))))
                   slots))
    (let-values (((valid roots) (%call-with-recorded-slot-reads action unique-roots?: #t)))
      (values valid
        (and valid
             (with-catch (lambda (_) #f)
               (lambda ()
                 (and (andmap stock-direct-slot-read? roots)
                      (let (owner (make-object))
                        (%register-slot-dependencies! owner roots)
                        owner)))))))
    (values (action) #f)))

(def (stock-direct-slot-read? read)
  (def key (slot-read-key read))
  (def receiver (slot-read-receiver read))
  (def value (object-read-value read))
  (and (not (object-protocol receiver))
       (cond ((memq key '(.element? .slot.check))
              (ormap (lambda (policy)
                       (and (eq? receiver (car policy))
                            (eq? key (cadr policy))
                            (eq? value (caddr policy))))
                     stock-slot-policies))
             ((pair? key)
              (not (eq? (car key) 'bootstrap)))
             ;; List-shaped field data must have an owned spine.
             (else (not (pair? value))))))

(def (published-direct-slots? class-value)
  (and (%quiet-direct-slot-check?)
       (let (revision (object-revision class-value))
         (defvalues (publication slots generation)
           (%prepared-vector-slots-ref class-value '%effective-slot-initargs 'direct-slots 'generation))
         (def proof
           (and (class-slot-publication? publication)
                (class-slot-publication-direct-proof publication)))
         (and (direct-slot-proof? proof)
              (eq? class-value (direct-slot-proof-class proof))
              (eq? (direct-slot-proof-slots proof) slots)
              (eqv? (direct-slot-proof-generation proof) generation)
              (zero? (object-revision (direct-slot-proof-owner proof)))
              (= revision (object-revision class-value))))))

(def (clos-direct-slots-element? candidate)
  (if (%quiet-direct-slot-check?)
    ;; Class owns this list spine. Test emptiness before asking for evidence;
    ;; the inherited standard Class is checked for every Class specializer.
    (with-present-slot (slots candidate 'direct-slots read: %ref-owned-list)
      (or (null? slots)
          (and (pair? slots) (published-direct-slots? candidate))
          (direct-slot-definitions? slots))
      #f)
    (required-slots? candidate (direct-slots direct-slot-definitions?))))

(def (clos-class-element? candidate)
  (pure-dispatch-bucket-check? candidate
    pure-dispatch-cache-classes pure-dispatch-cache-classes-count
    pure-dispatch-cache-classes-set! pure-dispatch-cache-classes-count-set!
    (and (prototype-instance? (.ref ClosClass 'proto) candidate)
         (required-slots? candidate
           (identity symbol?)
           (direct-superclasses class-references?))
         (clos-direct-slots-element? candidate)
         (required-slots? candidate
           (default-initargs clos-default-initargs?)
           (generation natural?)
           (slot-missing-handler procedure-or-false?)
           (slot-unbound-handler procedure-or-false?)
           (direct-subclasses class-references?)
           (redefinition-update-handler procedure-or-false?)
           (different-class-update-handler procedure-or-false?)
           (documentation string-or-false?)
           (metaclass any-value?)))))

;;; Class metaobjects own lazy runtime prototypes and class-allocated storage;
;;; they do not replace gerbil-poo's inheritance or C4 implementation.
(define-type (ClosClass @ ClosType.)
  slot-descriptor-class: ClosEffectiveSlotDefinition
  proto:
  (.o (:: self [Class. (clos-prototype ClosClass 'clos/class)])
      slots: (seal-object!
              (object<-alist
               (map (lambda (slot) (cons (.ref slot 'identity) slot))
                    (.ref self 'effective-slot-definitions))))
      (effective-slots (inherited)
        (let (slots (inherited))
          (.for-each! slots (lambda (_name slot) (seal-object! slot)))
          (seal-object! slots)))
      proto: (.ref self 'instance-prototype)
      (.validate (inherited)
        (lambda (candidate)
          (if (and (object? candidate) (.slot? candidate '%clos-state))
            ;; Canonical cells were normalized on write. Rechecking a mutable
            ;; instance must not wrap FUN fields again or create a second store.
            (with-slot-dependencies candidate
              (lambda ()
                (unless (.call self .element? candidate)
                  (raise-type-error self candidate))
                candidate))
            ((inherited) candidate))))
      (.element? (inherited)
        (lambda (candidate)
          (and (object? candidate)
               (if (.slot? candidate '%clos-state)
                 (let (state (.ref candidate '%clos-state))
                   (and (element? ClosInstanceState state)
                        (let (current-class (.ref state 'class))
                          (and (= (.ref state 'generation) (.ref current-class 'generation))
                               (memq self (.ref current-class 'class-precedence-list))))))
                 (prototype-instance? (.ref self 'instance-prototype) candidate))
               ((inherited) candidate)))))
  .element?: clos-class-element?)

(def (clos-instance-state-element? candidate)
  (pure-dispatch-bucket-check? candidate
    pure-dispatch-cache-states pure-dispatch-cache-states-count
    pure-dispatch-cache-states-set! pure-dispatch-cache-states-count-set!
    (and (prototype-instance? (.ref ClosInstanceState 'proto) candidate)
         (required-slots? candidate
           (class class-reference?)
           (generation natural?)
           (storage hash-table?)))))

;;; An instance state is the explicit identity-preserving mutation boundary.
(define-type (ClosInstanceState @ ClosType.)
  proto: (clos-prototype ClosInstanceState 'clos/instance-state)
  .element?: clos-instance-state-element?)

;; Transitive O(1) sentinel watching all core CLOS type and prototype owners.
;; Any edit to any core CLOS type, its prototype, or any ancestor (e.g. Type./Class.)
;; advances this sentinel's revision and immediately disables the call-local cache.
(def stock-clos-validators-sentinel
  (let ((sentinel (make-object))
        (owners (list ClosGenericFunction ClosMethod ClosSpecializer ClosLambdaList
                      ClosClass ClosInstanceState ClosEffectiveMethod ClosInvocationFrame
                      (.ref ClosGenericFunction 'proto) (.ref ClosMethod 'proto)
                      (.ref ClosSpecializer 'proto) (.ref ClosLambdaList 'proto)
                      (.ref ClosClass 'proto) (.ref ClosInstanceState 'proto)
                      (.ref ClosEffectiveMethod 'proto) (.ref ClosInvocationFrame 'proto))))
    (for-each (lambda (owner) (depend-on-object! sentinel owner)) owners)
    sentinel))

(def (%stock-clos-validators-current?) => :boolean
  (eq? (object-revision stock-clos-validators-sentinel) 0))
