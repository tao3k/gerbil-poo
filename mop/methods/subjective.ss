;;; -*- Gerbil -*-
;;; SPDX-FileCopyrightText: 2026 tao3k team and Contributors
;;;
;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later

;;; Subjective dispatch and context-scoped method combinations (LTUO Ch. 9
;;; §Subjective Dispatch; executable counterpart of LeanPoo Object.Subjective).
;;;
;;; Adds one implicit context/subject dispatch dimension in either 'first
;;; (highest lexicographic priority — contextual layer overrides or wraps
;;; explicit arguments) or 'last (lowest priority — tie-breaker) position.
;;; Neither the subject nor the method index lives in global mutable state:
;;; pure functional scopes thread immutable candidate/effective caches while
;;; restoring surrounding subjects across nested `with-subject` regions.

(import :std/interface
        :std/instance
        (only-in :gerbil/runtime/interface interface-instance-object)
        ../../object
        (only-in ../../object/slot-observation %slot-read-active?)
        (only-in ../prototype define-type Type Type. Any element? validate)
        (only-in ../../type Unit)
        (prefix-in ./combination comb.)
        (prefix-in ./protocol proto.)
        (prefix-in ./dispatch disp.)
        (only-in ./effects with-ask-subject))

(export (interface-out PooSubjective)
        poo-subjective-of
        SubjectiveGeneric SubjectiveGeneric.
        subjective-generic?
        subjective-position subjective-explicit-arity subjective-underlying
        make-subjective
        subjective-standard subjective-simple subjective-forwarding
        subjective-inner subjective-simula subjective-with-combination
        prepared-subjective prepared-subjective-standard
        prepared-subjective-simple prepared-subjective-with-combination
        subjective-path
        subjective-register subjective-contribute
        subjective-register-when subjective-erase
        subjective-call subjective-reference-call
        subjective-inspect subjective-cache-size subjective-effective-cache-size
        subjective-prepare-shape
        current-subject current-subjective-generic
        subjective-run with-subject with-subject* scope-call)

;;; Native Gerbil v0.19.1 interface for subjective generic dispatchers.
(interface PooSubjective
  (dispatch-position) => :symbol
  (dispatch-explicit-arity) => :fixnum
  (dispatch-call subject . explicit-args)
  (dispatch-cache-size) => :fixnum)

(instance PooSubjective (self object)
  ((dispatch-position) (subjective-position self))
  ((dispatch-explicit-arity) (subjective-explicit-arity self))
  ((dispatch-call subject . explicit-args)
   (apply subjective-call self subject explicit-args))
  ((dispatch-cache-size) (subjective-cache-size self)))

(def (poo-subjective-of (generic : object)) => PooSubjective
  (unless (subjective-generic? generic)
    (error "expected SubjectiveGeneric" generic))
  (PooSubjective generic))

;; Private carrier backing a subjective generic while exposing a POO MOP shell.
(defstruct subjective-descriptor
  ((position :- :symbol)
   (explicit-arity :- :fixnum)
   (underlying :- disp.multimethod))
  final: #t)

(def (valid-subjective-position? pos) => :boolean
  (if (or (eq? pos 'first) (eq? pos 'last)) #t #f))

(define-type (SubjectiveGeneric @ Type.)
  .element?: (lambda (value)
               (and (object? value)
                    (.has? value .type) (eq? (.@ value .type) @)
                    (.has? value descriptor)
                    (subjective-descriptor? (.@ value descriptor)))))

(define-type (SubjectiveGeneric. @ [] descriptor)
  .type: SubjectiveGeneric
  position: (subjective-descriptor-position descriptor)
  explicit-arity: (subjective-descriptor-explicit-arity descriptor)
  underlying: (subjective-descriptor-underlying descriptor))

(def (subjective-generic? value) => :boolean
  (if (element? SubjectiveGeneric value) #t #f))

;; Revision-checked SMP-locked weak cache eliminating repeated POO `element?`
;; validation on warm `subjective-call` invocations while preserving full live
;; checks whenever observed or mutated.
(def subjective-type-revision (object-revision SubjectiveGeneric))
(def subjective-evidence-table
  (make-hash-table-eq weak-keys: #t lock: (make-mutex 'subjective-generic-evidence)))

(defstruct subjective-evidence ((revision :- :integer) (desc :- subjective-descriptor)) final: #t)

(def (require-subjective (generic : object)) => subjective-descriptor
  (let ((ev (and (not (%slot-read-active?))
                 (= (object-revision SubjectiveGeneric) subjective-type-revision)
                 (hash-get subjective-evidence-table generic))))
    (if (and (subjective-evidence? ev)
             (using (ev :- subjective-evidence)
               (= ev.revision (object-revision generic))))
      (subjective-evidence-desc ev)
      (begin
        (unless (subjective-generic? generic)
          (error "expected SubjectiveGeneric" generic))
        (let (desc (.@ generic descriptor))
          (using (desc :- subjective-descriptor) desc))))))

(def (wrap-subjective (position : :symbol) (explicit-arity : :fixnum) (mm : disp.multimethod))
  (def desc (make-subjective-descriptor position explicit-arity mm))
  (def obj (.o (:: @ SubjectiveGeneric.) (descriptor := desc)))
  (when (= (object-revision SubjectiveGeneric) subjective-type-revision)
    (hash-put! subjective-evidence-table obj
      (make-subjective-evidence (object-revision obj) desc)))
  obj)

(def (subjective-position (generic : object)) => :symbol
  (subjective-descriptor-position (require-subjective generic)))

(def (subjective-explicit-arity (generic : object)) => :fixnum
  (subjective-descriptor-explicit-arity (require-subjective generic)))

(def (subjective-underlying (generic : object)) => disp.multimethod
  (subjective-descriptor-underlying (require-subjective generic)))

;; Compose subject precedence with explicit argument precedence according to
;; lexicographic priority ('first = highest precedence; 'last = lowest).
(def (make-subjective-precedence (position : :symbol)
                                 (subject-precedence : :procedure)
                                 (argument-precedence : :procedure)) => :procedure
  (if (eq? position 'first)
    (lambda (args)
      (cons (subject-precedence (car args))
            (argument-precedence (cdr args))))
    (lambda (args)
      (append (argument-precedence (cdr args))
              (list (subject-precedence (car args)))))))

;; Place the subject specializer in the exact lexicographic axis declared by
;; the subjective generic ('first or 'last).
(def (subjective-path (generic : object) subject-spec . explicit-specs) => :list
  (def desc (require-subjective generic))
  (if (eq? (subjective-descriptor-position desc) 'first)
    (cons subject-spec explicit-specs)
    (append explicit-specs (list subject-spec))))

(def (make-subjective (position : :symbol)
                      subject-type
                      (explicit-inputs : :list)
                      output
                      (subject-precedence : :procedure)
                      (argument-precedence : :procedure)
                      combine
                      explicit-arity: (explicit-arity (length explicit-inputs))
                      method-type: (method-type procedure?))
  (unless (valid-subjective-position? position)
    (error "subjective position must be 'first or 'last" position))
  (unless (and (fixnum? explicit-arity) (fx>= explicit-arity 0))
    (error "explicit arity must be a non-negative fixnum" explicit-arity))
  (def prec (make-subjective-precedence position subject-precedence argument-precedence))
  (def mm (disp.make (cons subject-type explicit-inputs) output prec
                     combine (fx+ explicit-arity 1) method-type))
  (wrap-subjective position explicit-arity mm))

(def (subjective-standard (position : :symbol)
                          subject-type
                          (explicit-inputs : :list)
                          output
                          (subject-precedence : :procedure)
                          (argument-precedence : :procedure)
                          on-missing: (on-missing #f)
                          explicit-arity: (explicit-arity (length explicit-inputs)))
  (unless (valid-subjective-position? position)
    (error "subjective position must be 'first or 'last" position))
  (def prec (make-subjective-precedence position subject-precedence argument-precedence))
  (def mm (if on-missing
            (disp.standard (cons subject-type explicit-inputs) output prec
                           on-missing (fx+ explicit-arity 1))
            (disp.standard (cons subject-type explicit-inputs) output prec
                           (lambda (_) (error "no applicable subjective method"))
                           (fx+ explicit-arity 1))))
  (wrap-subjective position explicit-arity mm))

(def (subjective-simple (position : :symbol)
                        subject-type
                        (explicit-inputs : :list)
                        output
                        (subject-precedence : :procedure)
                        (argument-precedence : :procedure)
                        (policy : object)
                        explicit-arity: (explicit-arity (length explicit-inputs)))
  (unless (valid-subjective-position? position)
    (error "subjective position must be 'first or 'last" position))
  (def prec (make-subjective-precedence position subject-precedence argument-precedence))
  (def mm (disp.simple (cons subject-type explicit-inputs) output prec
                       policy (fx+ explicit-arity 1)))
  (wrap-subjective position explicit-arity mm))

(def (subjective-forwarding (position : :symbol)
                            subject-type
                            dispatch-type
                            payload-type
                            output
                            (subject-precedence : :procedure)
                            (dispatch-precedence : :procedure)
                            on-missing: (on-missing (lambda (_) (error "no applicable subjective method"))))
  (unless (valid-subjective-position? position)
    (error "subjective position must be 'first or 'last" position))
  (def prec (if (eq? position 'first)
              (lambda (args)
                (cons (subject-precedence (car args))
                      (dispatch-precedence (cadr args))))
              (lambda (args)
                (append (dispatch-precedence (cadr args))
                        (list (subject-precedence (car args)))))))
  ;; Forward a (subject dispatch payload) triple where only payload may be
  ;; replaced through call-next-method while subject & dispatch remain fixed.
  (def comb (proto.forwarding-method-combination payload-type on-missing: on-missing))
  (def mm (disp.make (list subject-type dispatch-type payload-type) output prec
                     (lambda (methods args)
                       ;; Adapt 3-element (subject dispatch payload) to (pair payload)
                       ;; for forward-effective, preserving fixed (subject . dispatch).
                       (let* ((dispatch-pair (cons (car args) (cadr args)))
                              (payload (caddr args)))
                         (comb.forward-effective methods (list dispatch-pair payload)
                           on-missing (cut validate payload-type <>))))
                     2 comb.forward-contribution?))
  (wrap-subjective position 1 mm))

(def (subjective-inner (position : :symbol)
                       subject-type
                       (explicit-inputs : :list)
                       output
                       (subject-precedence : :procedure)
                       (argument-precedence : :procedure)
                       (terminal : :procedure)
                       explicit-arity: (explicit-arity (length explicit-inputs)))
  (unless (valid-subjective-position? position)
    (error "subjective position must be 'first or 'last" position))
  (def prec (make-subjective-precedence position subject-precedence argument-precedence))
  (def mm (disp.inner (cons subject-type explicit-inputs) output prec
                      terminal (fx+ explicit-arity 1)))
  (wrap-subjective position explicit-arity mm))

(def (subjective-simula (position : :symbol)
                        subject-type
                        (explicit-inputs : :list)
                        (subject-precedence : :procedure)
                        (argument-precedence : :procedure)
                        explicit-arity: (explicit-arity (length explicit-inputs)))
  (unless (valid-subjective-position? position)
    (error "subjective position must be 'first or 'last" position))
  (def prec (make-subjective-precedence position subject-precedence argument-precedence))
  (def mm (disp.simula (cons subject-type explicit-inputs) prec
                       (fx+ explicit-arity 1)))
  (wrap-subjective position explicit-arity mm))

(def (subjective-with-combination (position : :symbol)
                                  subject-type
                                  (explicit-inputs : :list)
                                  output
                                  (subject-precedence : :procedure)
                                  (argument-precedence : :procedure)
                                  (combination : object)
                                  explicit-arity: (explicit-arity (length explicit-inputs)))
  (unless (valid-subjective-position? position)
    (error "subjective position must be 'first or 'last" position))
  (def prec (make-subjective-precedence position subject-precedence argument-precedence))
  (def mm (disp.with-combination (cons subject-type explicit-inputs) output prec
                                 combination (fx+ explicit-arity 1)))
  (wrap-subjective position explicit-arity mm))

(def (prepared-subjective (generic : object) (prepare : :procedure))
  (def desc (require-subjective generic))
  (wrap-subjective (subjective-descriptor-position desc)
                   (subjective-descriptor-explicit-arity desc)
                   (disp.prepared (subjective-descriptor-underlying desc) prepare)))

(def (prepared-subjective-standard (position : :symbol)
                                   subject-type
                                   (explicit-inputs : :list)
                                   output
                                   (subject-precedence : :procedure)
                                   (argument-precedence : :procedure)
                                   on-missing: (on-missing (lambda (_) (error "no applicable subjective method")))
                                   explicit-arity: (explicit-arity (length explicit-inputs)))
  (unless (valid-subjective-position? position)
    (error "subjective position must be 'first or 'last" position))
  (def prec (make-subjective-precedence position subject-precedence argument-precedence))
  (def mm (disp.prepared-standard (cons subject-type explicit-inputs) output prec
                                  on-missing (fx+ explicit-arity 1)))
  (wrap-subjective position explicit-arity mm))

(def (prepared-subjective-simple (position : :symbol)
                                 subject-type
                                 (explicit-inputs : :list)
                                 output
                                 (subject-precedence : :procedure)
                                 (argument-precedence : :procedure)
                                 (policy : object)
                                 explicit-arity: (explicit-arity (length explicit-inputs)))
  (unless (valid-subjective-position? position)
    (error "subjective position must be 'first or 'last" position))
  (def prec (make-subjective-precedence position subject-precedence argument-precedence))
  (def mm (disp.prepared-simple (cons subject-type explicit-inputs) output prec
                                policy (fx+ explicit-arity 1)))
  (wrap-subjective position explicit-arity mm))

(def (prepared-subjective-with-combination (position : :symbol)
                                           subject-type
                                           (explicit-inputs : :list)
                                           output
                                           (subject-precedence : :procedure)
                                           (argument-precedence : :procedure)
                                           (combination : object)
                                           explicit-arity: (explicit-arity (length explicit-inputs)))
  (unless (valid-subjective-position? position)
    (error "subjective position must be 'first or 'last" position))
  (def prec (make-subjective-precedence position subject-precedence argument-precedence))
  (def mm (disp.prepared-with-combination (cons subject-type explicit-inputs) output prec
                                          combination (fx+ explicit-arity 1)))
  (wrap-subjective position explicit-arity mm))

;; Immutable registration operations returning updated SubjectiveGeneric wrappers.
(def (subjective-register (generic : object) subject-spec (explicit-specs : :list) method)
  (def desc (require-subjective generic))
  (def path (apply subjective-path generic subject-spec explicit-specs))
  (wrap-subjective (subjective-descriptor-position desc)
                   (subjective-descriptor-explicit-arity desc)
                   (disp.register (subjective-descriptor-underlying desc) path method)))

(def (subjective-contribute (generic : object) subject-spec (explicit-specs : :list) method)
  (def desc (require-subjective generic))
  (def path (apply subjective-path generic subject-spec explicit-specs))
  (wrap-subjective (subjective-descriptor-position desc)
                   (subjective-descriptor-explicit-arity desc)
                   (disp.contribute (subjective-descriptor-underlying desc) path method)))

(def (subjective-register-when (generic : object) subject-spec (explicit-specs : :list)
                               (predicate : :procedure) method)
  (def desc (require-subjective generic))
  (def path (apply subjective-path generic subject-spec explicit-specs))
  (wrap-subjective (subjective-descriptor-position desc)
                   (subjective-descriptor-explicit-arity desc)
                   (disp.register-when (subjective-descriptor-underlying desc) path predicate method)))

(def (subjective-erase (generic : object) subject-spec (explicit-specs : :list))
  (def desc (require-subjective generic))
  (def path (apply subjective-path generic subject-spec explicit-specs))
  (wrap-subjective (subjective-descriptor-position desc)
                   (subjective-descriptor-explicit-arity desc)
                   (disp.erase (subjective-descriptor-underlying desc) path)))

(def (subjective-prepare-shape (generic : object) (subject-order : :list) (explicit-orders : :list))
  (def desc (require-subjective generic))
  (def shape (if (eq? (subjective-descriptor-position desc) 'first)
               (cons subject-order explicit-orders)
               (append explicit-orders (list subject-order))))
  (wrap-subjective (subjective-descriptor-position desc)
                   (subjective-descriptor-explicit-arity desc)
                   (disp.prepare-shape (subjective-descriptor-underlying desc) shape)))

(def (subjective-call (generic : object) subject . explicit-args)
  (def desc (require-subjective generic))
  (defvalues (result next-mm)
    (apply disp.call (subjective-descriptor-underlying desc) subject explicit-args))
  (values result
          (if (eq? next-mm (subjective-descriptor-underlying desc))
            generic
            (wrap-subjective (subjective-descriptor-position desc)
                             (subjective-descriptor-explicit-arity desc)
                             next-mm))))

(def (subjective-reference-call (generic : object) subject . explicit-args)
  (def desc (require-subjective generic))
  (apply disp.reference-call (subjective-descriptor-underlying desc) subject explicit-args))

(def (subjective-inspect (generic : object) (kind : :symbol) value)
  (def desc (require-subjective generic))
  (disp.inspect (subjective-descriptor-underlying desc) kind value))

(def (subjective-cache-size (generic : object)) => :fixnum
  (disp.cache-size (subjective-underlying generic)))

(def (subjective-effective-cache-size (generic : object)) => :fixnum
  (disp.effective-cache-size (subjective-underlying generic)))

;;; ReaderT / StateT Scoped Subjective Dispatch (1-to-1 with LeanPoo.Object.Subjective):
;;; - `current-subject` holds the dynamically scoped implicit subject (Reader).
;;; - `current-scope-cell` threads the immutable SubjectiveGeneric cache across
;;;   calls inside one `subjective-run` invocation (State), so nested `with-subject`
;;;   restores the enclosing subject on exit while preserving cache entries for
;;;   both outer and inner subjects.
(def current-subject (make-parameter #f))
(def current-scope-cell (make-parameter #f))

(def (current-subjective-generic)
  (def cell (current-scope-cell))
  (unless (box? cell)
    (error "no active subjective-run scope"))
  (unbox cell))

(def (subjective-run (thunk : :procedure) initial-subject (generic : object))
  (require-subjective generic)
  (def cell (box generic))
  (parameterize ((current-subject initial-subject)
                 (current-scope-cell cell))
    (with-ask-subject initial-subject
      (lambda ()
        (let (result (thunk))
          (values result (unbox cell)))))))

(def (with-subject subject (thunk : :procedure))
  (unless (box? (current-scope-cell))
    (error "with-subject requires an enclosing subjective-run scope"))
  (parameterize ((current-subject subject))
    (with-ask-subject subject thunk)))

;; Racket-style dynamic subject block: (with-subject* ctx body ...)
(defrule (with-subject* subject body ...)
  (with-subject subject (lambda () body ...)))

(def (scope-call . explicit-args)
  (def cell (current-scope-cell))
  (unless (box? cell)
    (error "scope-call requires an enclosing subjective-run scope"))
  (defvalues (result next-generic)
    (apply subjective-call (unbox cell) (current-subject) explicit-args))
  (set-box! cell next-generic)
  result)
