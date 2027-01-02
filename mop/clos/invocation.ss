;;; -*- Gerbil -*-
;;; SPDX-FileCopyrightText: 2026 tao3k team and Contributors
;;;
;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later

;;; CLOS invocation frames, call-method, and standard/short effective-method execution.

(import (only-in :std/list/list find length=?)
        :clan/poo/object
        (only-in :clan/poo/mop/prototype element?)
        ./types
        ./objects
        ./method-combination
        (only-in :clan/poo/object/read-projection owned-read-method!))

(export require-frame frame-fail
        clos-next-method?
        clos-effective-method-group clos-make-method
        effective-method-member? clos-call-method
        invoke ignore-values primary-value invoke-short
        execute-short-effective-method
        standard-after-execution
        invoke-standard-effective-method
        effective-method-empty?)

(extern namespace: clan/poo/mop/clos/publication
        %published-dispatch
        dispatch-publication-after dispatch-publication-after-execution)
(extern namespace: clan/poo/mop/clos/types
        %enter-clos-body! %revoke-pure-dispatch-cache!)

;;; Frame admission prevents arbitrary lookalike POO objects from exercising a
;;; captured next-method continuation.
(def (require-frame frame)
  (checked ClosInvocationFrame frame 'invalid-invocation-frame))

;;; Invocation failures retain method and qualifier identity while omitting raw
;;; arguments from the raised POO value.
(def (frame-fail (frame : object) (code : :symbol))
  (clos-fail
   code
   generic: (.ref (.ref (.ref frame 'effective-method) 'generic) 'identity)
   qualifier: (.ref frame 'qualifier)
   method: (.ref (.ref frame 'method) 'identity)))

;;; Auxiliary frames never report a next method even if another auxiliary
;;; method follows in specificity order.
(def (clos-next-method? frame) => :boolean
  (require-frame frame)
  (using (frame :- object)
    (if (and (memq (.ref frame 'qualifier) '(around primary long))
             (.ref frame 'next))
      #t #f)))

;;; Long-form bodies receive named immutable method lists through the effective method,
;;; never through a mutable global method-group registry.
(def (clos-effective-method-group effective-method name)
  (unless (element? ClosEffectiveMethod effective-method)
    (clos-fail 'invalid-effective-method))
  (let (entry (assq name (.ref effective-method 'groups)))
    (if entry (cdr entry)
        (clos-fail 'unknown-effective-method-group))))

(def (clos-make-method thunk)
  (make-synthetic-effective-method thunk))

(def (effective-method-member? (effective-method : object) (method : object)) => :boolean
  (if (or (.ref method 'synthetic-effective-method?)
          (find (lambda (entry) (memq method (cdr entry)))
                (.ref effective-method 'groups))
          (find (lambda (qualifier)
                  (memq method (.ref effective-method qualifier)))
                '(around before primary after)))
    #t #f))

;;; =call-method= semantics invoke one explicit method and provide only the
;;; declared next-method list as its continuation chain.
(def (clos-call-method effective-method method next-methods)
  (unless (element? ClosEffectiveMethod effective-method)
    (clos-fail 'invalid-call-method operation: 'invalid-effective-method))
  (unless (element? ClosMethod method)
    (clos-fail 'invalid-call-method operation: 'invalid-method))
  (unless (list? next-methods)
    (clos-fail 'invalid-call-method operation: 'invalid-next-method-list))
  (unless (effective-method-member? effective-method method)
    (clos-fail 'invalid-call-method operation: 'method-not-applicable))
  (for-each
   (lambda (next)
     (unless (element? ClosMethod next)
       (clos-fail 'invalid-next-method operation: 'call-method))
     (unless (effective-method-member? effective-method next)
       (clos-fail 'next-method-not-applicable operation: 'call-method)))
   next-methods)
  (def (run current remaining arguments)
    (invoke current effective-method arguments
            (and (pair? remaining)
                 (lambda (replacement)
                   (run (car remaining) (cdr remaining) replacement)))
            'long))
  (run method next-methods (.ref effective-method 'arguments)))

;;; Invocation allocates one POO lexical frame and calls the already admitted
;;; method procedure; it does not repeat method selection.
(def (invoke (method : object) (effective-method : object) (arguments : :list) next qualifier)
  (def body (.ref method 'body))
  (owned-read-method! body method)
  (let (frame (make-invocation-frame effective-method arguments next qualifier method))
    (%enter-clos-body!)
    (apply body frame arguments)))

;;; Auxiliary return values are discarded without collapsing or inspecting the
;;; number of Scheme values produced.
(def (ignore-values (thunk : :procedure))
  (call-with-values thunk (lambda _ (void))))

;;; Short combinations consume one primary value per method, matching Common
;;; Lisp value-context behavior; zero values adapt to Scheme =#f=.
(def (primary-value (thunk : :procedure))
  (call-with-values thunk
    (lambda results (if (pair? results) (car results) #f))))

(def (invoke-short (method : object) (effective-method : object) (arguments : :list))
  (primary-value
   (lambda ()
     (invoke method effective-method arguments #f (.ref method 'qualifier)))))

(def (execute-short-effective-method (effective-method : object))
  (let* ((generic (.ref effective-method 'generic))
         (arguments (.ref effective-method 'arguments))
         (combination (.ref generic 'method-combination))
         (ordered (if (eq? (.ref combination 'order) 'most-specific-last)
                    (reverse (.ref effective-method 'primary))
                    (.ref effective-method 'primary))))
    (when (null? ordered)
      (clos-fail 'no-primary-method generic: (.ref generic 'identity)))
    (def (run-core args)
      (if (and (.ref combination 'identity-with-one-argument?)
               (null? (cdr ordered)))
        (invoke (car ordered) effective-method args #f
                (.ref (car ordered) 'qualifier))
        (clos-execute-short-operator
         (.ref combination 'operator) ordered
         (lambda (method) (invoke-short method effective-method args)))))
    (def (run-around methods args)
      (if (null? methods)
        (run-core args)
        (invoke (car methods) effective-method args
                (lambda (new-arguments)
                  (run-around (cdr methods) new-arguments))
                'around)))
    (run-around (.ref effective-method 'around) arguments)))

;; A reflected carrier owns its public method spines. Check the live
;; after group at the original read boundary before using published order.
(def (standard-after-execution (generic : object) (after : :list))
  (if (null? after) '()
    (let* ((plan (%published-dispatch generic))
           (published (and plan (dispatch-publication-after plan))))
      (if (and published (length=? published after) (andmap eq? published after))
        (dispatch-publication-after-execution plan)
        (reverse after)))))

;; Before runs most-specific first. After runs least-specific first.
;; Preserve all values from the primary method across the auxiliary calls.
(def (invoke-standard-effective-method (effective-method : object) (owner : object))
  (let ((arguments (.ref effective-method 'arguments))
        (around (.ref effective-method 'around))
        (before (.ref effective-method 'before))
        (primary (.ref effective-method 'primary))
        (after (standard-after-execution owner (.ref effective-method 'after)))
        (generic (.ref effective-method 'generic)))
    (when (null? primary)
      (clos-fail 'no-primary-method generic: (.ref generic 'identity)))
    (def (run-primary methods args)
      (invoke (car methods) effective-method args
              (and (pair? (cdr methods))
                   (lambda (new-arguments)
                     (run-primary (cdr methods) new-arguments)))
              'primary))
    (def (run-auxiliary methods args qualifier)
      (for-each
       (lambda (method)
         (ignore-values
          (lambda () (invoke method effective-method args #f qualifier))))
       methods))
    (def (run-core args)
      (if (and (null? before) (null? after))
        ;; The same invocation and frame guards run. With no auxiliary
        ;; methods, the caller can receive all Scheme values directly.
        (run-primary primary args)
        (begin
          (run-auxiliary before args 'before)
          (call-with-values
           (lambda () (run-primary primary args))
           (lambda results
             (run-auxiliary after args 'after)
             (apply values results))))))
    (def (run-around methods args)
      (if (null? methods)
        (run-core args)
        (invoke (car methods) effective-method args
                (lambda (new-arguments)
                  (run-around (cdr methods) new-arguments))
                'around)))
    (run-around around arguments)))

;;; The public call captures exactly one effective method from the supplied
;;; immutable generic generation.
(def (effective-method-empty? (effective-method : object)) => :boolean
  (if (and (not (.ref effective-method 'executor))
           (null? (.ref effective-method 'around))
           (null? (.ref effective-method 'before))
           (null? (.ref effective-method 'primary))
           (null? (.ref effective-method 'after)))
    #t #f))
