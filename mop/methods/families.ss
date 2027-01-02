;;; -*- Gerbil -*-
;;; SPDX-FileCopyrightText: 2026 tao3k team and Contributors
;;;
;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later

;;; Nested Prototypes, Polymorphic Class Families, & C4 Diamond Family Composition
;;; (LTUO Ch. 9 §Nested Specifications, §Interaction of Nesting and Inheritance,
;;;  §Nested Prototypes, and Medium/Hard Exercises).
;;;
;;; A `NestedFamily.` is a first-class POO object whose members are nested
;;; prototypes (or method-combination-governed operations) parameterized by the
;;; late-bound outermost family. Extending one or more parent families runs C4
;;; optimal linearization over the outer family DAG first, then composes each
;;; nested member via `poi-mix` (covariant), `replace:` (non-monotonic override,
;;; lifting BETA's monotonicity restriction), or `combine:` (arbitrary
;;; `MethodCombination.`), while preserving diamond sharing and mutually
;;; recursive sibling late binding.

(import (only-in :gerbil/runtime/c3 c4-linearize*)
        :std/iter
        :std/interface
        :std/instance
        (only-in :std/values first-value)
        ../../object
        (only-in ../../object/slot-observation %slot-read-active?)
        (only-in ../prototype define-type Type Type. Any element? validate)
        (only-in ../../type SkewLens. skew-lens-of focus-extension)
        (prefix-in ./protocol proto.))

(export (interface-out PooNestedFamily)
        poo-family-of
        poi-mix/list poi-mix
        FamilyMemberSpec family-member-spec?
        extend-member-spec replace-member-spec combined-member-spec
        NestedFamily NestedFamily. family?
        make-family extend-family-object
        family-name family-parents family-direct-specs
        family-suffix? family-strategy
        family-single-inheritance? family-tree-dag? family-monotonic?
        family-precedence family-precedence-names
        family-mixin-flatten-order
        family-member-names family-has-member?
        family-member family-member-contributions family-member-mode
        family-override-member
        family-member-skew-lens focus-family-extension
        deffamily extend-family family-instantiate)

;;; 1. Native Gerbil v0.19.1 Interface for Nested Prototype Families
(interface PooNestedFamily
  (fam-name) => :symbol
  (fam-member-names) => :list
  (fam-member (member : :symbol))
  (fam-precedence) => :list)

(instance PooNestedFamily (self object)
  ((fam-name) (family-name self))
  ((fam-member-names) (family-member-names self))
  ((fam-member member) (family-member self member))
  ((fam-precedence) (family-precedence self)))

(def (poo-family-of (fam : object)) => PooNestedFamily
  (require-family-desc fam)
  (PooNestedFamily fam))

;;; 2. LTUO Ch. 9 `poi-mix`: C4 Optimal Prototype Composition
;;; Combines a list of prototypes (most-specific first) into a composite POO
;;; prototype whose precedence list is computed by C4 optimal inheritance.
(def (poi-mix/list (protos : :list))
  (cond
    ((null? protos) (.o))
    ((null? (cdr protos))
     (let (p (car protos))
       (unless (object? p)
         (error "poi-mix requires POO object prototypes" p))
       p))
    (else
     (for-each (lambda (p)
                 (unless (object? p)
                   (error "poi-mix requires POO object prototypes" p)))
               protos)
     (make-object supers: protos))))

(def (poi-mix . protos)
  (poi-mix/list protos))

;;; 3. Nested Member Specification Descriptors
;;; mode: 'extend (covariant poi-mix), 'replace (non-monotonic barrier),
;;;       or 'combine (MethodCombination. over outer C4 family order).
(defstruct FamilyMemberSpec
  ((name :- :symbol)
   (mode :- :symbol)
   (builder :- :procedure)
   (combination :- (Maybe object)))
  final: #t)

(def family-member-spec? FamilyMemberSpec?)

(def (extend-member-spec (name : :symbol) (builder : :procedure)) => FamilyMemberSpec
  (make-FamilyMemberSpec name 'extend builder #f))

(def (replace-member-spec (name : :symbol) (builder : :procedure)) => FamilyMemberSpec
  (make-FamilyMemberSpec name 'replace builder #f))

(def (combined-member-spec (name : :symbol) (combination : object) (builder : :procedure)) => FamilyMemberSpec
  (unless (proto.method-combination? combination)
    (error "combined family member requires a MethodCombination" name combination))
  (make-FamilyMemberSpec name 'combine builder combination))

;;; 4. First-Class POO NestedFamily MOP Descriptor
(defstruct family-desc
  ((name :- :symbol)
   (parents :- :list)
   (specs :- :list)          ;; ordered list of FamilyMemberSpec
   (spec-table :- :t)        ;; eq-table: member-name -> FamilyMemberSpec
   (suffix? :- :boolean)     ;; BETA-style suffix constraint for C4 linearization
   (strategy :- :symbol)     ;; 'c4 (default) or 'mixin-flatten (Newspeak-style)
   (precedence :- :list)     ;; linearized list of NestedFamily objects (most-specific first)
   (member-names :- :list)   ;; ordered unique union of member names across precedence
   (resolved :- :t)          ;; SMP-locked eq-table memoizing resolved member values
   (resolved-lock :- :t)
   (last-member :- :t))      ;; lock-free single-slot MRU (cons member-name value) or #f
  final: #t)

(define-type (NestedFamily @ Type.)
  .element?: (lambda (value)
               (and (object? value)
                    (.has? value .type) (eq? (.@ value .type) @)
                    (.has? value name) (symbol? (.@ value name))
                    (.has? value %desc) (family-desc? (.@ value %desc)))))

(define-type (NestedFamily. @ [] name parents %desc)
  .type: NestedFamily)

(def (family? value) => :boolean
  (if (element? NestedFamily value) #t #f))

;; SMP-locked weak revision evidence cache for O(1) warm family-member lookup.
(def family-type-revision (object-revision NestedFamily))
(def family-evidence-table
  (make-hash-table-eq weak-keys: #t lock: (make-mutex 'nested-family-evidence)))

(defstruct family-evidence ((revision :- :integer) (desc :- family-desc)) final: #t)

(def (require-family-desc (fam : object)) => family-desc
  (let ((ev (and (not (%slot-read-active?))
                 (= (object-revision NestedFamily) family-type-revision)
                 (hash-get family-evidence-table fam))))
    (if (and (family-evidence? ev)
             (using (ev :- family-evidence)
               (= ev.revision (object-revision fam))))
      (family-evidence-desc ev)
      (begin
        (unless (family? fam)
          (error "expected NestedFamily" fam))
        (let (d (.@ fam %desc))
          (using (d :- family-desc) d))))))

(def (build-spec-table (specs : :list) (fam-name : :symbol))
  (def tbl (make-hash-table-eq))
  (for (sp specs)
    (using (sp :- FamilyMemberSpec)
      (when (hash-key? tbl sp.name)
        (error "duplicate nested member specification in family" fam-name sp.name))
      (hash-put! tbl sp.name sp)))
  tbl)

(def (compute-family-c4 (self : object) (parents : :list) (self-suffix? : :boolean)) => :list
  (if (null? parents)
    (list self)
    (let (cpl
          (first-value
            (c4-linearize*
              (list self) (list parents)
              suffix: (lambda (f)
                        (if (eq? f self)
                          self-suffix?
                          (family-desc-suffix? (require-family-desc f))))
              get-precedence-list: (lambda (p) (family-desc-precedence (require-family-desc p)))
              eq: eq?
              get-name: (lambda (f)
                          (if (eq? f self)
                            'self-family
                            (family-desc-name (require-family-desc f)))))))
      (using (cpl :- :list) cpl))))

;; Newspeak-style flattened-mixin linearization: pre-order traversal of parent
;; lists with leftmost-wins deduplication. On a tree DAG this agrees exactly
;; with C4; on a diamond DAG D -> [B, C], B -> [A], C -> [A] it yields
;; [D, B, A, C] rather than C4's [D, B, C, A].
(def (compute-family-mixin-flatten (self : object) (parents : :list)) => :list
  (def seen (make-hash-table-eq))
  (def out (list self))
  (hash-put! seen self #t)
  (for (p parents)
    (for (anc (family-desc-precedence (require-family-desc p)))
      (unless (hash-key? seen anc)
        (hash-put! seen anc #t)
        (set! out (cons anc out)))))
  (reverse! out))

(def (family-mixin-flatten-order (fam : object)) => :list
  (def desc (require-family-desc fam))
  (def seen (make-hash-table-eq))
  (def out '())
  (let visit ((node fam))
    (unless (hash-key? seen node)
      (hash-put! seen node #t)
      (set! out (cons node out))
      (for (p (family-desc-parents (require-family-desc node)))
        (visit p))))
  (reverse! out))

(def (collect-member-names (c4-order : :list) (self : object) (self-specs : :list)) => :list
  (def seen (make-hash-table-eq))
  (def out '())
  (for (fam c4-order)
    (def specs (if (eq? fam self) self-specs (family-desc-specs (require-family-desc fam))))
    (for (sp specs)
      (using (sp :- FamilyMemberSpec)
        (unless (hash-key? seen sp.name)
          (hash-put! seen sp.name #t)
          (set! out (cons sp.name out))))))
  (reverse! out))

(def (make-family (name : :symbol) (parents : :list) (specs : :list)
                  suffix?: (suffix? #f)
                  strategy: (strategy 'c4))
  (unless (boolean? suffix?)
    (error "family suffix? must be a boolean" name suffix?))
  (unless (memq strategy '(c4 mixin-flatten))
    (error "unsupported family linearization strategy" name strategy))
  (for-each (lambda (p)
              (unless (family? p)
                (error "family parent must be a NestedFamily" name p)))
            parents)
  (for-each (lambda (sp)
              (unless (FamilyMemberSpec? sp)
                (error "family member must be a FamilyMemberSpec" name sp)))
            specs)
  (def spec-tbl (build-spec-table specs name))
  (def parent-list (map identity parents))
  (def spec-list (map identity specs))
  (def desc
    (make-family-desc name parent-list spec-list spec-tbl suffix? strategy '() '()
                      (make-hash-table-eq) (make-mutex 'family-resolved) #f))
  (def obj
    (.o (:: @ NestedFamily.)
        (name := name)
        (parents := parent-list)
        (%desc := desc)))
  ;; Compute outer linearization over the complete family DAG BEFORE any
  ;; inner member filtering (LTUO Ch. 9 §Interaction of Nesting and Inheritance).
  (def cpl
    (case strategy
      ((c4) (compute-family-c4 obj parent-list suffix?))
      ((mixin-flatten) (compute-family-mixin-flatten obj parent-list))))
  (def mnames (collect-member-names cpl obj spec-list))
  (using (desc :- family-desc)
    (set! desc.precedence cpl)
    (set! desc.member-names mnames))
  (when (= (object-revision NestedFamily) family-type-revision)
    (hash-put! family-evidence-table obj (make-family-evidence (object-revision obj) desc)))
  obj)

(def (extend-family-object (name : :symbol) (parents : :list) (specs : :list)
                           suffix?: (suffix? #f)
                           strategy: (strategy 'c4))
  (make-family name parents specs suffix?: suffix? strategy: strategy))

(def (family-name (fam : object)) => :symbol
  (family-desc-name (require-family-desc fam)))

(def (family-parents (fam : object)) => :list
  (list-copy (family-desc-parents (require-family-desc fam))))

(def (family-direct-specs (fam : object)) => :list
  (list-copy (family-desc-specs (require-family-desc fam))))

(def (family-suffix? (fam : object)) => :boolean
  (family-desc-suffix? (require-family-desc fam)))

(def (family-strategy (fam : object)) => :symbol
  (family-desc-strategy (require-family-desc fam)))

;; True iff every ancestor in the family DAG has at most one direct parent.
(def (family-single-inheritance? (fam : object)) => :boolean
  (let loop ((rest (family-desc-precedence (require-family-desc fam))))
    (or (null? rest)
        (and (<= (length (family-desc-parents (require-family-desc (car rest)))) 1)
             (loop (cdr rest))))))

;; True iff the family inheritance DAG is a tree (no shared ancestor reached
;; along two distinct paths, i.e., no diamonds).
(def (family-tree-dag? (fam : object)) => :boolean
  (def visited (make-hash-table-eq))
  (let walk ((node fam))
    (if (hash-key? visited node)
      #f
      (begin
        (hash-put! visited node #t)
        (let loop ((ps (family-desc-parents (require-family-desc node))))
          (or (null? ps)
              (and (walk (car ps))
                   (loop (cdr ps)))))))))

;; True iff no member specification anywhere in the precedence chain uses a
;; non-monotonic 'replace barrier (BETA monotonicity property).
(def (family-monotonic? (fam : object)) => :boolean
  (let loop ((rest (family-desc-precedence (require-family-desc fam))))
    (or (null? rest)
        (and (let sloop ((specs (family-desc-specs (require-family-desc (car rest)))))
               (or (null? specs)
                   (and (not (eq? (FamilyMemberSpec-mode (car specs)) 'replace))
                        (sloop (cdr specs)))))
             (loop (cdr rest))))))

(def (family-precedence (fam : object)) => :list
  (list-copy (family-desc-precedence (require-family-desc fam))))

(def (family-precedence-names (fam : object)) => :list
  (map family-name (family-desc-precedence (require-family-desc fam))))

(def (family-member-names (fam : object)) => :list
  (list-copy (family-desc-member-names (require-family-desc fam))))

(def (family-has-member? (fam : object) (member : :symbol)) => :boolean
  (if (memq member (family-desc-member-names (require-family-desc fam))) #t #f))

;;; 5. Late-Bound Nested Member Resolution (C4 Covariant, Replace, & Combined)
;; Collect specs for `member` along outer C4 order, stopping at any 'replace barrier.
(def (collect-member-specs (desc :- family-desc) (member : :symbol)) => :list
  (let loop ((rest desc.precedence) (acc '()))
    (if (null? rest)
      (reverse! acc)
      (let* ((anc-desc (require-family-desc (car rest)))
             (sp (hash-get (family-desc-spec-table anc-desc) member)))
        (if (not sp)
          (loop (cdr rest) acc)
          (using (sp :- FamilyMemberSpec)
            (let (next-acc (cons sp acc))
              (if (eq? sp.mode 'replace)
                (reverse! next-acc)
                (loop (cdr rest) next-acc)))))))))

(def active-family-members (make-parameter '()))

(def (family-member-mode (fam : object) (member : :symbol)) => :symbol
  (def desc (require-family-desc fam))
  (def specs (collect-member-specs desc member))
  (when (null? specs)
    (error "unknown nested family member" (family-desc-name desc) member))
  (FamilyMemberSpec-mode (car specs)))

;; Returns the ordered list of evaluated per-ancestor contributions (most-specific
;; first) for `member` bound to outermost `fam`.
(def (family-member-contributions (fam : object) (member : :symbol)) => :list
  (def desc (require-family-desc fam))
  (def specs (collect-member-specs desc member))
  (when (null? specs)
    (error "unknown nested family member" (family-desc-name desc) member))
  (map (lambda (sp)
         (using (sp :- FamilyMemberSpec)
           (sp.builder fam)))
       specs))

(def (resolve-family-member (fam : object) (desc :- family-desc) (member : :symbol))
  (def specs (collect-member-specs desc member))
  (when (null? specs)
    (error "unknown nested family member" desc.name member))
  (def key (cons fam member))
  (when (ormap (lambda (k) (and (eq? (car k) fam) (eq? (cdr k) member)))
               (active-family-members))
    (error "cyclic direct nested family member resolution" desc.name member))
  (parameterize ((active-family-members (cons key (active-family-members))))
    (let* ((head (car specs))
           (head-mode (FamilyMemberSpec-mode head)))
      (cond
        ((eq? head-mode 'combine)
         (let* ((comb (FamilyMemberSpec-combination head))
                (combiner (proto.combiner-of comb))
                (contribs
                  (map (lambda (sp)
                         (using (sp :- FamilyMemberSpec)
                           (unless (eq? sp.mode 'combine)
                             (error "cannot mix combined and prototype specs for nested member"
                                    desc.name member sp.mode))
                           (sp.builder fam)))
                       specs)))
           (lambda args (combiner contribs args))))
        (else
         (let ((protos
                 (map (lambda (sp)
                        (using (sp :- FamilyMemberSpec)
                          (when (eq? sp.mode 'combine)
                            (error "cannot mix prototype and combined specs for nested member"
                                   desc.name member))
                          (let (val (sp.builder fam))
                            (unless (object? val)
                              (error "nested prototype member builder must return a POO object"
                                     desc.name member val))
                            val)))
                      specs)))
           (poi-mix/list protos)))))))

(def (family-member (fam : object) (member : :symbol))
  (def desc (require-family-desc fam))
  (using (desc :- family-desc)
    ;; Lock-free single-slot MRU hit: resolved member bindings are immutable,
    ;; so an atomic pair read matches without acquiring resolved-lock.
    (let (last desc.last-member)
      (if (and (pair? last) (eq? (car last) member))
        (cdr last)
        (let ()
          (mutex-lock! desc.resolved-lock)
          (def cached (hash-get desc.resolved member))
          (mutex-unlock! desc.resolved-lock)
          (if cached
            (begin
              (set! desc.last-member (cons member cached))
              cached)
            (let (val (resolve-family-member fam desc member))
              (mutex-lock! desc.resolved-lock)
              (def existing (hash-get desc.resolved member))
              (def final-val (or existing val))
              (unless existing
                (hash-put! desc.resolved member final-val))
              (mutex-unlock! desc.resolved-lock)
              (set! desc.last-member (cons member final-val))
              final-val)))))))

;;; 6. Optics & SkewLens Integration (LTUO Ch. 9 §Optics for Specifications and Prototypes)
;; Construct a derived family that overrides a single nested member with a
;; transformed prototype (covariant extension or replacement).
(def (family-override-member (fam : object) (member : :symbol) (builder : :procedure)
                             mode: (mode 'extend)
                             name: (name #f))
  (require-family-desc fam)
  (def derived-name (or name (string->symbol (string-append (symbol->string (family-name fam))
                                                            "/" (symbol->string member)))))
  (def spec (case mode
              ((extend) (extend-member-spec member builder))
              ((replace) (replace-member-spec member builder))
              (else (error "unsupported family override mode" mode))))
  (make-family derived-name (list fam) (list spec)))

;; LTUO Ch. 9 SkewLens focusing on a nested member of a NestedFamily:
;;   .view   : NestedFamily -> member prototype
;;   .update : (member-proto -> member-proto') -> NestedFamily -> NestedFamily'
(def (family-member-skew-lens (member : :symbol) mode: (mode 'replace))
  (skew-lens-of
    (lambda (fam) (family-member fam member))
    (lambda (inner-transform)
      (lambda (fam)
        (family-override-member fam member
          (lambda (outer-fam)
            ;; Apply inner-transform to the inherited member prototype bound to outer-fam
            (let ((base (family-member fam member)))
              (inner-transform base)))
          mode: mode)))))

;; Refocus an inner modular extension (inner-self -> inner-super -> inner-proto)
;; onto an outer NestedFamily via SkewLens `focus-extension`.
(def (focus-family-extension (member : :symbol) (inner-ext : :procedure) mode: (mode 'replace)) => :procedure
  (focus-extension (family-member-skew-lens member mode: mode) inner-ext))

;;; 7. Racket-Style Declarative Macros
(defsyntax (expand-family-clause stx)
  (syntax-case stx ()
    ((_ (mname replace: (fam-id) body ...))
     #'(replace-member-spec 'mname (lambda (fam-id) body ...)))
    ((_ (mname combine: comb-expr (fam-id) body ...))
     #'(combined-member-spec 'mname comb-expr (lambda (fam-id) body ...)))
    ((_ (mname (fam-id) body ...))
     #'(extend-member-spec 'mname (lambda (fam-id) body ...)))
    ((_ other)
     (raise-syntax-error #f "invalid nested family member clause" stx #'other))))

(defrules deffamily ()
  ((_ name (parent ...) suffix?: sflag strategy: strat clause ...)
   (def name
     (make-family 'name (list parent ...)
       (list (expand-family-clause clause) ...)
       suffix?: sflag strategy: strat)))
  ((_ name (parent ...) suffix?: sflag clause ...)
   (def name
     (make-family 'name (list parent ...)
       (list (expand-family-clause clause) ...)
       suffix?: sflag)))
  ((_ name (parent ...) strategy: strat clause ...)
   (def name
     (make-family 'name (list parent ...)
       (list (expand-family-clause clause) ...)
       strategy: strat)))
  ((_ name (parent ...) clause ...)
   (def name
     (make-family 'name (list parent ...)
       (list (expand-family-clause clause) ...)))))

(defrules extend-family ()
  ((_ name (parent ...) suffix?: sflag strategy: strat clause ...)
   (make-family 'name (list parent ...)
     (list (expand-family-clause clause) ...)
     suffix?: sflag strategy: strat))
  ((_ name (parent ...) suffix?: sflag clause ...)
   (make-family 'name (list parent ...)
     (list (expand-family-clause clause) ...)
     suffix?: sflag))
  ((_ name (parent ...) strategy: strat clause ...)
   (make-family 'name (list parent ...)
     (list (expand-family-clause clause) ...)
     strategy: strat))
  ((_ name (parent ...) clause ...)
   (make-family 'name (list parent ...)
     (list (expand-family-clause clause) ...))))

(defrules family-instantiate ()
  ((_ fam member-name slot-spec ...)
   (.o (:: @ (family-member fam 'member-name)) slot-spec ...)))
