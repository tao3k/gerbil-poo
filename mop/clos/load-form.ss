;;; -*- Gerbil -*-
;;; SPDX-FileCopyrightText: 2026 tao3k team and Contributors
;;;
;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later

;;; Two-phase functional load forms for POO CLOS objects.
;;;
;;; Common Lisp hands creation and initialization forms to the file compiler,
;;; which substitutes reconstructed objects for literal source objects.  The
;;; Scheme adaptation keeps the same two-phase dependency boundary without a
;;; raw data DSL: a creation form is a thunk, and an initialization form is a
;;; procedure accepting an optional reference resolver.

(import (only-in :std/list/list duplicates)
        (only-in :std/list/list every filter filter-map)
        :clan/poo/object
        ./types
        ./objects
        ./classes
        ./lifecycle
        ./dispatch)

(export clos-make-load-form clos-make-load-form-generic
        clos-make-load-form-saving-slots)

(def +clos-unsupplied-slot-names+ (cons 'clos 'unsupplied-slot-names))

(def (unique-symbol-list? items) => :boolean
  (if (and (list? items)
           (every symbol? items)
           (null? (duplicates items eq?)))
    #t #f))

;;; Local slots are effective instance-allocated slots.  Shared class cells do
;;; not belong to an individual object's default saved state.
(def (local-slot-names (instance : object))
  (map (lambda (slot) (.ref slot 'identity))
       (filter
        (lambda (slot) (eq? (.ref slot 'allocation) 'instance))
        (clos-class-effective-slots (clos-class-of instance)))))

(def (validate-saved-slot-names (instance : object) names)
  (unless (unique-symbol-list? names)
    (clos-fail 'invalid-load-form-slot-names operation: 'make-load-form))
  (for-each
   (lambda (name)
     (unless (clos-slot-exists? instance name)
       (clos-fail 'invalid-load-form-slot
                  slot: name operation: 'make-load-form)))
   names))

;;; Bound values are captured now, just as literals embedded in an ANSI
;;; initialization form are captured when MAKE-LOAD-FORM is called.  Unbound
;;; slots are omitted, so allocation leaves them uninitialized.
(def (saved-bound-slot-values (instance : object) (names : :list))
  (filter-map
   (lambda (name)
     (and (clos-slot-bound? instance name)
          (cons name (clos-slot-value instance name))))
   names))

;;; The creation thunk uses ALLOCATE-INSTANCE and therefore never executes
;;; slot initforms.  The initialization procedure may be called with a resolver
;;; that maps old object references to already-created equivalents, closing
;;; circular object graphs without creation-form cycles.
(def (clos-make-load-form-saving-slots
      instance
      slot-names: (requested-names +clos-unsupplied-slot-names+)
      environment: (_environment #f))
  (unless (clos-instance? instance)
    (clos-fail 'invalid-instance operation: 'make-load-form-saving-slots))
  (using ((instance :- object))
    (let* ((class (clos-class-of instance))
           (names
            (if (eq? requested-names +clos-unsupplied-slot-names+)
              (local-slot-names instance)
              requested-names)))
      (unless (list? names)
        (clos-fail 'invalid-load-form-slot-names
                   operation: 'make-load-form-saving-slots))
      (validate-saved-slot-names instance names)
      (let ((saved (saved-bound-slot-values instance names))
            (loaded #f))
        (def (creation-form)
          (let (created (clos-allocate-instance class))
            (set! loaded created)
            created))
        (def (initialize-form resolver)
          (unless loaded
            (clos-fail 'load-form-not-created
                       operation: 'make-load-form-saving-slots))
          (unless (procedure? resolver)
            (clos-fail 'invalid-load-reference-resolver
                       operation: 'make-load-form-saving-slots))
          (for-each
           (lambda (entry)
             (clos-set-slot-value!
              loaded (car entry) (resolver (cdr entry))))
           saved)
          loaded)
        (values
         creation-form
         (case-lambda
          (() (initialize-form (lambda (value) value)))
          ((resolver) (initialize-form resolver))))))))

(def make-load-form-lambda-list
  (clos-lambda-list 1 1 #f #f '() #f))

;;; The ANSI default for ordinary standard objects is an error.  Programs opt
;;; in by adding a class-specialized method, normally delegating to the saving-
;;; slots helper above.
(def make-load-form-default-method
  (clos-method
   'make-load-form/default
   (list (clos-any-specializer))
   (lambda (_frame _object . _environment)
     (clos-fail 'make-load-form-unavailable operation: 'make-load-form))
   lambda-list: make-load-form-lambda-list))

;;; A class has a proper name only while FIND-CLASS maps that name back to the
;;; same class object.  The returned creation thunk resolves by name at load
;;; time rather than retaining the source class as the result.
;; : ClosSpecializer
(def make-load-form-class-specializer
  (clos-prototype-specializer (.ref ClosClass 'proto)))

(def (proper-class-creation-form (cls : object)) => :procedure
  (let (name (.ref cls 'identity))
    (unless (and (symbol? name)
                 (eq? (clos-find-class name error?: #f) cls))
      (clos-fail 'class-has-no-proper-name
                 class: name operation: 'make-load-form))
    (lambda () (clos-find-class name))))

;; : ClosMethod
(def make-load-form-class-method
  (clos-method
   'make-load-form/class
   (list make-load-form-class-specializer)
   (lambda (_frame class . _environment)
     (proper-class-creation-form class))
   lambda-list: make-load-form-lambda-list))

(def clos-make-load-form-generic
  (clos-add-method
   (clos-add-method
    (clos-generic-function 'make-load-form 1 optional: 1)
    make-load-form-default-method)
   make-load-form-class-method))

(clos-register-generic-function! clos-make-load-form-generic)

(def (clos-make-load-form instance . environment)
  (apply clos-call
         clos-make-load-form-generic (cons instance environment)))
