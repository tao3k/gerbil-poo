;;; -*- Gerbil -*-
;;; SPDX-FileCopyrightText: 2026 tao3k team and Contributors
;;;
;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later

;;; Published CLOS dispatch projections, method-position indices, frameless method
;;; entries, and revision-checked dispatch admission receipts.

(import (only-in :std/list/list iota map-in-order)
        :clan/poo/object
        (only-in :clan/poo/mop/prototype element?)
        (only-in :clan/poo/object/prototype-map prototype-map-ref)
        (only-in :clan/poo/object/read-route require-read-route!)
        (only-in :clan/poo/object/slot-observation
          %slot-read-active? %call-with-recorded-slot-reads
          call-with-slot-read-observer slot-read-observers-compatible?)
        (only-in :clan/poo/object/read-projection current-owned-read-open-guard)
        ./types
        ./funcs)

(export (struct-out frameless-entry method-positions dispatch-publication dispatch-admission)
        %frameless-method-body
        %dispatch-publication-current?
        %published-dispatch-observer %invocation-frame-observer
        %published-dispatch %published-method-positions %method-position
        class-publication-distance publication-distance
        build-dispatch-publication %dispatch-generation-field method-generation-fields
        %quiet-dispatch-admission? %stock-dispatch-read?
        %dispatch-admission-current? %capture-dispatch-admission!
        standard-primary-publication? %published-dispatch-admission)

(extern namespace: clan/poo/object
        %prepared-vector-slot-ref %depend-on-object-except-slot!
        %prepared-slot-present? %call-with-fresh-slot-read-group %register-slot-dependencies!)
(extern namespace: clan/poo/object/slot-observation
        %make-owned-list %borrow-owned-list owned-list?
        slot-read-key slot-read-value slot-read-receiver)
(extern namespace: clan/poo/object/read-route %standard-symbol-table-lookup?)
(extern namespace: clan/poo/mop/clos/types %stock-call-validator?)

;; Eligible .defmethod expansions and the built-in lifecycle primaries issue
;; this opaque entry. An edited body cannot use the previous entry.
(defstruct frameless-entry ((body :- :procedure) (invoke :- :procedure)) final: #t)

(def (%frameless-method-body (method : object) body)
  (let* ((spec (prototype-map-ref (object-%slots method) '%frameless-entry))
         (entry (and ($constant-slot-spec? spec) ($constant-slot-spec-value spec))))
    (and (frameless-entry? entry) (eq? body (frameless-entry-body entry))
         (frameless-entry-invoke entry))))

;; A position only addresses an already applicable row. Index membership
;; never authorizes a method or replaces its original reads.
(defstruct method-positions ((lookup :- :procedure) (size :- :fixnum)) final: #t)

;; The generation owns this projection in the same edit as the method roster.
;; POO's reverse index advances the private revision if any input changes.
(defstruct dispatch-publication
  ((generic :- object) (owner :- object) (methods :- :list) (precedence :- :list)
   (positions :- method-positions) order after after-execution admission)
  final: #t)

(def (%dispatch-publication-current? (plan : dispatch-publication)) => :boolean
  (= (object-revision plan.owner) 1))

(def %published-dispatch-observer (make-parameter #f))
(def %invocation-frame-observer (make-parameter #f))

(def (%published-dispatch (generic : object))
  (let (obs (%published-dispatch-observer))
    (when obs (obs generic)))
  (def overrides (object-%overrides generic))
  (def plan
    (and overrides (%standard-symbol-table-lookup? overrides)
         (hash-get overrides '%method-positions)))
  (and (dispatch-publication? plan)
       (using (plan :- dispatch-publication)
         (and (eq? generic plan.generic)
              (%dispatch-publication-current? plan)
              plan))))

(def (%published-method-positions (generic : object)) => (Maybe method-positions)
  (let (value (%prepared-vector-slot-ref generic '%method-positions))
    (cond ((method-positions? value) value)
          ((and (dispatch-publication? value)
                (using (value :- dispatch-publication)
                  (eq? generic value.generic)))
           (using (pos (dispatch-publication-positions value) :- method-positions) pos))
          (else #f))))

(def (%method-position (index : method-positions) method)
  (index.lookup method))

;; The Class publisher assigns an owned CPL to this generation. Updating
;; the direct-subclass roster leaves that assignment intact. Foreign or
;; computed projections keep whole-owner invalidation.
(def (class-publication-distance (owner : object) (target : object))
  (def overrides (object-%overrides target))
  (def cpl (and overrides (%standard-symbol-table-lookup? overrides)
                (hash-get overrides 'class-precedence-list)))
  (if (owned-list? cpl)
    (begin
      (%depend-on-object-except-slot! owner target 'direct-subclasses)
      (- (length (%borrow-owned-list cpl))))
    (begin
      (depend-on-object! owner target)
      #f)))

;; A deeper target comes before its ancestors. Incomparable C4 targets can
;; have a different relative order on different receivers. Dispatch certifies
;; the projection against this call's actual rank vectors before using it.
(def (publication-distance (owner : object) specializer)
  (def kind (and (object? specializer)
                   (begin (depend-on-object! owner specializer)
                          (%prepared-vector-slot-ref specializer 'kind))))
  (case kind
    ((eql) -inf.0)
    ((any) +inf.0)
    ((class)
     (let (target (%prepared-vector-slot-ref specializer 'target))
       (and (object? target) (class-publication-distance owner target))))
    ((prototype)
     (let (target (%prepared-vector-slot-ref specializer 'target))
       (and (object? target)
            (begin
              (depend-on-object! owner target)
              (let (cpl (object-%precedence-list target))
                (and (list? cpl) (- (length cpl))))))))
    (else #f)))

(def (build-dispatch-publication (generic : object) (methods : :list) (precedence : :list) (index : method-positions))
  (def owner (make-object))
  (depend-on-object! owner generic)
  (def rows
    (map-in-order
      (lambda (method)
        (depend-on-object! owner method)
        (let* ((specializers (%borrow-owned-list
                               (%prepared-vector-slot-ref method 'specializers)))
               (ranks (and (list? specializers)
                           (map (cut publication-distance owner <>) specializers))))
          (and ranks (= (length ranks) (length precedence))
               (andmap number? ranks) (cons method (list->vector ranks)))))
      methods))
  (def order
    (and (andmap pair? rows)
         (map car (list-sort
                   (lambda (a b) (clos-distances-before? (cdr a) (cdr b) precedence))
                   rows))))
  (def after
    (and order
         (filter (lambda (method)
                   (eq? (clos-normalize-qualifier
                         (%borrow-owned-list (%prepared-vector-slot-ref method 'qualifier)))
                        'after))
                 order)))
  ;; The atomic edit invalidates its generic root and advances this owner
  ;; once, including when a method is also an edit root.
  (and (= (object-revision owner) 0)
       (make-dispatch-publication generic owner methods (list-copy precedence)
                                  index order after (and after (reverse after)) #f)))

(def (%dispatch-generation-field (generic : object) (methods : :list) precedence)
  (def size (length methods))
  (def index (and (positive? size)
                  (make-method-positions (clos-position-lookup methods) size)))
  ;; A position can address a whole roster only if each method occurs once.
  ;; A directly edited roster still uses ordinary dispatch on duplicates.
  (cons '%method-positions
        (if (and index (list? precedence)
                 (clos-natural-permutation? precedence (length precedence))
                 (andmap (lambda (method position)
                           (eqv? position (%method-position index method)))
                         methods (iota size)))
          (or (build-dispatch-publication generic methods precedence index) index)
          index)))

(def (method-generation-fields (generic : object) (methods : :list) (generation : :fixnum) precedence)
  (list (cons 'methods (%make-owned-list methods))
        (cons 'generation generation)
        (%dispatch-generation-field generic methods precedence)))

;; Admission belongs to the committed plan. Its owner uses whole-object
;; edges even where the order projection uses filtered Class edges.
(defstruct dispatch-admission
  ((publication :- dispatch-publication) (owner :- object)
   (generation :- :integer) (roots :- :list) (replay :- :procedure))
  final: #t)

(def (%quiet-dispatch-admission?) => :boolean
  (if (and (not (%slot-read-active?)) (slot-read-observers-compatible? '())
           (not (current-owned-read-open-guard)))
    #t #f))

(def (%stock-dispatch-read? read (class? #f)) => :boolean
  (let ((key (slot-read-key read)) (value (slot-read-value read)))
    (cond
     ((eq? key '.element?)
      (if (%stock-call-validator? (slot-read-receiver read) value class?) #t #f))
     ((equal? key '(bootstrap .element?)) #f)
     ((symbol? key) (if (pair? value) #f #t))
     (else #t))))

(def (%dispatch-admission-current? (generic : object) receipt) => :boolean
  (if (and (dispatch-admission? receipt)
           (%quiet-dispatch-admission?)
           (let (publication (%published-dispatch generic))
             (and (eq? publication (dispatch-admission-publication receipt))
                  (eq? receipt (dispatch-publication-admission publication))
                  (zero? (object-revision (dispatch-admission-owner receipt)))
                  (eqv? (dispatch-admission-generation receipt)
                        (%prepared-vector-slot-ref generic 'generation))
                  (with-catch (lambda (_) #f)
                    (dispatch-admission-replay receipt)))))
    #t #f))

;; Capture only over prepared cells. The read precheck runs before slot
;; preparation or invocation of a Type predicate. Cold, foreign and
;; callback-backed fields stay with the ordinary admission.
(def (%capture-dispatch-admission! (generic : object) (publication : dispatch-publication))
  (and (%quiet-dispatch-admission?)
       (eq? publication (%published-dispatch generic))
       (object-construction-current?)
       (let (generation (%prepared-vector-slot-ref generic 'generation))
         (and (exact-integer? generation)
              (with-catch (lambda (_) #f)
                (lambda ()
                  (def ancestry '())
                  (def (check-ancestry! value)
                    (when (object? value)
                      (unless (object-precedence-ready? value)
                        (error "unprepared Generic admission ancestry"))
                      (set! ancestry (cons (cons value (object-revision value)) ancestry))))
                  (def (check-read! receiver key)
                    (def store (object-%instance receiver))
                    (def reads (object-%reads receiver))
                    (unless (and store reads (object-precedence-ready? receiver)
                                 (not (object-protocol receiver)))
                      (error "unprepared Generic admission receiver"))
                    (require-read-route! key reads store #t)
                    (cond
                     ((symbol? key)
                      (def value (%prepared-vector-slot-ref receiver key))
                      (unless (and (not (eq? value absent-value)) (not (pair? value))
                                   (case key
                                     ((.element?) (%stock-call-validator? receiver value #t))
                                     ((direct-slots) (null? (%borrow-owned-list value)))
                                     (else #t)))
                        (error "unqualified Generic admission slot" key))
                      ;; prototype-instance? consults ancestry without a Slot
                      ;; observation. Include these receivers in the same owner.
                      (check-ancestry! value)
                      (when (owned-list? value)
                        (let (items (%borrow-owned-list value))
                          (when (list? items) (for-each check-ancestry! items)))))
                     ((and (eq? (car key) 'presence)
                           (%prepared-slot-present? receiver (cadr key))))
                     (else (error "unqualified Generic admission query" key))))
                  (defvalues (admitted? roots)
                    (call-with-slot-read-observer void
                      (lambda ()
                        (%call-with-recorded-slot-reads
                          (lambda () (element? ClosGenericFunction generic))
                          unique-roots?: #t))
                      before: check-read!))
                  (and admitted? (pair? roots)
                       (%call-with-fresh-slot-read-group roots (cut %stock-dispatch-read? <> #t))
                       (let* ((owner (make-object))
                              (replay (%register-slot-dependencies! owner roots
                                        (cut %stock-dispatch-read? <> #t))))
                         (for-each (lambda (source) (depend-on-object! owner (car source))) ancestry)
                         (and replay
                              (eq? publication (%published-dispatch generic))
                              (eqv? generation (%prepared-vector-slot-ref generic 'generation))
                              (zero? (object-revision owner))
                              (andmap (lambda (source)
                                        (= (cdr source) (object-revision (car source)))) ancestry)
                              (let (receipt (make-dispatch-admission publication owner generation roots replay))
                                (set! (dispatch-publication-admission publication) receipt)
                                receipt))))))))))

;; Use prepared metadata for protocol selection. A cold hook is unknown;
;; let its normal read take place at the original dispatch boundary.
(def (standard-primary-publication? (generic : object) (publication : dispatch-publication) entry) => :boolean
  (let ((methods publication.methods)
        (protocol (%prepared-vector-slot-ref generic 'protocol))
        (combination (%prepared-vector-slot-ref generic 'method-combination)))
    (if (and (pair? methods) (null? (cdr methods))
             (eq? (%prepared-vector-slot-ref combination 'kind) 'standard)
             (eq? (%prepared-vector-slot-ref protocol 'compute-applicable-methods) #f)
             (eq? (%prepared-vector-slot-ref protocol 'compute-effective-method) #f)
             (let* ((method (car methods))
                    (body (%prepared-vector-slot-ref method 'body)))
               (and (eq? (%prepared-vector-slot-ref method 'qualifier) 'primary)
                    (eq? (%frameless-method-body method body) entry))))
      #t #f)))

(def (%published-dispatch-admission generic (entry #f))
  (and (object? generic)
       (%quiet-dispatch-admission?)
       (let (publication (%published-dispatch generic))
         (and publication
              (or (not entry) (standard-primary-publication? generic publication entry))
              (let (receipt (dispatch-publication-admission publication))
                (if (%dispatch-admission-current? generic receipt)
                  receipt
                  (%capture-dispatch-admission! generic publication)))))))
