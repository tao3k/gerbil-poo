;;; -*- Gerbil -*-
;;; SPDX-FileCopyrightText: 2026 tao3k team and Contributors
;;;
;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later

;;; Nested Family Polymorphic Contracts & BETA/Newspeak Equivalence Diagnostics
;;; (LTUO Ch. 9 §Interaction of Nesting and Inheritance and Hard Exercise:
;;;  comparing §IoNaI nested POI inheritance against BETA polymorphic families
;;;  with single inheritance + suffix specs and against Newspeak nested classes
;;;  with flattened mixin inheritance over tree vs diamond DAGs).

(import :std/iter
        :std/interface
        :std/instance
        ../../object
        (only-in ../prototype define-type Type Type. Any element? validate)
        ./families)

(export (interface-out PooFamilyContract)
        poo-family-contract-of
        MemberContract member-contract?
        member-contract
        member-contract-name member-contract-mode
        member-contract-slots
        FamilyContract FamilyContract. family-contract?
        make-family-contract
        family-contract-name family-contract-members
        family-contract-monotonic? family-contract-all-suffix?
        family-contract-tree-only?
        family-contract-violations family-conforms? assert-family-conforms!
        family-matches-beta-suffix?
        family-matches-newspeak-mixins?
        deffamily-contract)

;;; 1. Native Gerbil v0.19.1 Interface for Nested Family Contracts
(interface PooFamilyContract
  (contract-name) => :symbol
  (contract-conforms? (fam : object)) => :boolean
  (contract-violations (fam : object)) => :list)

(instance PooFamilyContract (self object)
  ((contract-name) (family-contract-name self))
  ((contract-conforms? fam) (family-conforms? self fam))
  ((contract-violations fam) (family-contract-violations self fam)))

(def (poo-family-contract-of (contract : object)) => PooFamilyContract
  (require-contract-desc contract)
  (PooFamilyContract contract))

;;; 2. Member & Family Contract Descriptors
;;; `mode` is 'prototype (member resolves to a POO object), 'combined (member
;;; resolves to a MethodCombination-governed procedure), or 'any.
;;; `slots` is an optional list of `(slot-symbol . pred-or-Type-or-#f)` checked
;;; on prototype members (presence + optional element?/predicate check).
(defstruct MemberContract
  ((name :- :symbol)
   (mode :- :symbol)
   (slots :- :list))
  final: #t)

(def member-contract? MemberContract?)
(def (member-contract-name (mc : MemberContract)) => :symbol (MemberContract-name mc))
(def (member-contract-mode (mc : MemberContract)) => :symbol (MemberContract-mode mc))
(def (member-contract-slots (mc : MemberContract)) => :list (list-copy (MemberContract-slots mc)))

(def (member-contract (name : :symbol)
                      mode: (mode 'prototype)
                      slots: (slots '())) => MemberContract
  (unless (memq mode '(prototype combined any))
    (error "invalid MemberContract mode" name mode))
  (for-each (lambda (s)
              (unless (or (symbol? s)
                          (and (pair? s) (symbol? (car s))
                               (or (not (cdr s))
                                   (procedure? (cdr s))
                                   (element? Type (cdr s)))))
                (error "invalid slot requirement in MemberContract" name s)))
            slots)
  (make-MemberContract
    name mode
    (map (lambda (s) (if (symbol? s) (cons s #f) (cons (car s) (cdr s)))) slots)))

(defstruct family-contract-desc
  ((name :- :symbol)
   (members :- :list)         ;; list of MemberContract
   (monotonic? :- :boolean)   ;; require BETA-style monotonicity (no 'replace barriers)
   (all-suffix? :- :boolean)  ;; require every ancestor in DAG to have suffix?: #t
   (tree-only? :- :boolean))  ;; require tree-shaped DAG (no shared diamond ancestors)
  final: #t)

(define-type (FamilyContract @ Type.)
  .element?: (lambda (value)
               (and (object? value)
                    (.has? value .type) (eq? (.@ value .type) @)
                    (.has? value name) (symbol? (.@ value name))
                    (.has? value %desc) (family-contract-desc? (.@ value %desc)))))

(define-type (FamilyContract. @ [] name %desc)
  .type: FamilyContract)

(def (family-contract? value) => :boolean
  (if (element? FamilyContract value) #t #f))

(def (require-contract-desc (contract : object)) => family-contract-desc
  (unless (family-contract? contract)
    (error "expected FamilyContract" contract))
  (let (d (.@ contract %desc))
    (using (d :- family-contract-desc) d)))

(def (make-family-contract (name : :symbol) (members : :list)
                           monotonic?: (monotonic? #f)
                           all-suffix?: (all-suffix? #f)
                           tree-only?: (tree-only? #f))
  (unless (boolean? monotonic?) (error "monotonic? must be boolean" name monotonic?))
  (unless (boolean? all-suffix?) (error "all-suffix? must be boolean" name all-suffix?))
  (unless (boolean? tree-only?) (error "tree-only? must be boolean" name tree-only?))
  (for-each (lambda (mc)
              (unless (MemberContract? mc)
                (error "FamilyContract requires MemberContract items" name mc)))
            members)
  (def desc (make-family-contract-desc name (map identity members)
                                       monotonic? all-suffix? tree-only?))
  (.o (:: @ FamilyContract.)
      (name := name)
      (%desc := desc)))

(def (family-contract-name (contract : object)) => :symbol
  (family-contract-desc-name (require-contract-desc contract)))

(def (family-contract-members (contract : object)) => :list
  (list-copy (family-contract-desc-members (require-contract-desc contract))))

(def (family-contract-monotonic? (contract : object)) => :boolean
  (family-contract-desc-monotonic? (require-contract-desc contract)))

(def (family-contract-all-suffix? (contract : object)) => :boolean
  (family-contract-desc-all-suffix? (require-contract-desc contract)))

(def (family-contract-tree-only? (contract : object)) => :boolean
  (family-contract-desc-tree-only? (require-contract-desc contract)))

;;; 3. Structural Contract Checking over Nested Families
(def (slot-requirement-satisfied? (proto : object) (slot : :symbol) check) => :boolean
  (and (.slot? proto slot)
       (cond
         ((not check) #t)
         ((procedure? check) (if (check (.ref proto slot)) #t #f))
         (else (if (element? check (.ref proto slot)) #t #f)))))

(def (family-contract-violations (contract : object) (fam : object)) => :list
  (def cdesc (require-contract-desc contract))
  (unless (family? fam)
    (error "family-contract-violations requires a NestedFamily" fam))
  (using (cdesc :- family-contract-desc)
    (def violations '())
    (def (add! v) (set! violations (cons v violations)))
    (when (and cdesc.monotonic? (not (family-monotonic? fam)))
      (add! (list 'non-monotonic (family-name fam))))
    (when (and cdesc.all-suffix?
               (not (andmap family-suffix? (family-precedence fam))))
      (add! (list 'non-suffix-ancestor (family-name fam))))
    (when (and cdesc.tree-only? (not (family-tree-dag? fam)))
      (add! (list 'non-tree-diamond (family-name fam))))
    (for (mc cdesc.members)
      (using (mc :- MemberContract)
        (if (not (family-has-member? fam mc.name))
          (add! (list 'missing-member mc.name))
          (let ((actual-mode (family-member-mode fam mc.name))
                (resolved (family-member fam mc.name)))
            (case mc.mode
              ((prototype)
               (if (or (eq? actual-mode 'combine) (not (object? resolved)))
                 (add! (list 'mode-mismatch mc.name 'expected: 'prototype 'got: actual-mode))
                 (for (req mc.slots)
                   (let ((slot (car req)) (check (cdr req)))
                     (unless (slot-requirement-satisfied? resolved slot check)
                       (add! (list 'slot-violation mc.name slot)))))))
              ((combined)
               (unless (and (eq? actual-mode 'combine) (procedure? resolved))
                 (add! (list 'mode-mismatch mc.name 'expected: 'combined 'got: actual-mode))))
              ((any) (void)))))))
    (reverse! violations)))

(def (family-conforms? (contract : object) (fam : object)) => :boolean
  (null? (family-contract-violations contract fam)))

(def (assert-family-conforms! (contract : object) (fam : object))
  (def vs (family-contract-violations contract fam))
  (unless (null? vs)
    (error "NestedFamily violates FamilyContract"
           (family-contract-name contract) (family-name fam) vs))
  fam)

;;; 4. LTUO Ch. 9 Hard Exercise Equivalence Verifiers
;; BETA polymorphic families with single inheritance + all-suffix POIs:
;; True iff the family uses C4, every ancestor has <= 1 parent (single
;; inheritance), every ancestor has suffix?: #t, no 'replace barrier breaks
;; BETA monotonicity, and outer precedence equals the single-inheritance chain.
(def (family-matches-beta-suffix? (fam : object)) => :boolean
  (let ((cpl (family-precedence fam)))
    (and (eq? (family-strategy fam) 'c4)
         (family-single-inheritance? fam)
         (family-monotonic? fam)
         (andmap family-suffix? cpl)
         ;; Verify outer order equals walking the unique parent chain.
         (let loop ((node fam) (rest cpl))
           (and (pair? rest) (eq? node (car rest))
                (let (ps (family-parents node))
                  (if (null? ps)
                    (null? (cdr rest))
                    (loop (car ps) (cdr rest)))))))))

;; Newspeak nested classes with flattened mixin inheritance over tree DAGs:
;; True iff the family DAG is a tree (no shared diamond ancestor) AND its outer
;; precedence order is identical (eq? element-by-element) to Newspeak's
;; pre-order flattened-mixin order. On any diamond DAG this returns #f,
;; exhibiting the exact divergence between C4 and flattened mixins.
(def (family-matches-newspeak-mixins? (fam : object)) => :boolean
  (and (family-tree-dag? fam)
       (let ((actual (family-precedence fam))
             (flat (family-mixin-flatten-order fam)))
         (and (= (length actual) (length flat))
              (andmap eq? actual flat)))))

;;; 5. Racket-Style Declarative Macro
(defsyntax (expand-member-contract-clause stx)
  (syntax-case stx ()
    ((_ (mname combined:))
     #'(member-contract 'mname mode: 'combined))
    ((_ (mname any:))
     #'(member-contract 'mname mode: 'any))
    ((_ (mname (slot-req ...)))
     #'(member-contract 'mname mode: 'prototype
         slots: (list (expand-slot-req slot-req) ...)))
    ((_ (mname))
     #'(member-contract 'mname mode: 'prototype))
    ((_ other)
     (raise-syntax-error #f "invalid member contract clause" stx #'other))))

(defsyntax (expand-slot-req stx)
  (syntax-case stx ()
    ((_ (slot-name check-expr))
     #'(cons 'slot-name check-expr))
    ((_ slot-name)
     #'(quote slot-name))))

(defrules deffamily-contract ()
  ((_ name (opt ...) clause ...)
   (def name
     (make-family-contract 'name
       (list (expand-member-contract-clause clause) ...)
       opt ...))))
