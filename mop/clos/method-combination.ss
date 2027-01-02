;;; -*- Gerbil -*-
;;; SPDX-FileCopyrightText: 2026 tao3k team and Contributors
;;;
;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later

;;; Qualifier grouping and operator policy for POO method combinations.
;;;
;;; This leaf is pure with the exception of typed admission failures.  Method
;;; invocation and effective-method ownership remain in dispatch.ss.

(import (only-in :std/list/list find filter-map)
        :clan/poo/object
        ./types
        ./objects
        (only-in ./funcs clos-normalize-qualifier))

(export clos-methods-with-qualifier
        clos-partition-standard-methods
        clos-partition-short-methods
        clos-partition-long-methods
        clos-execute-short-operator)

;;; Qualifier partitioning happens after one shared specificity sort, so every
;;; group observes the same class/eql precedence decision.
(def (clos-methods-with-qualifier (ranked : :list) qualifier)
  (def expected (clos-normalize-qualifier qualifier))
  (filter-map (lambda (entry)
                (let (method (car entry))
                  (and (equal? (clos-normalize-qualifier (.ref method 'qualifier)) expected)
                       method)))
              ranked))

;;; Single-pass standard qualifier partitioning for quiet (observer-free) dispatch.
;;; Preserves exact specificity order for every group in one traversal.
(def (clos-partition-standard-methods (ranked : :list))
  (let loop ((rest ranked) (around '()) (before '()) (primary '()) (after '()))
    (if (null? rest)
      (values (reverse! around) (reverse! before) (reverse! primary) (reverse! after))
      (let* ((method (caar rest))
             (q (clos-normalize-qualifier (.ref method 'qualifier))))
        (case q
          ((around)  (loop (cdr rest) (cons method around) before primary after))
          ((before)  (loop (cdr rest) around (cons method before) primary after))
          ((primary) (loop (cdr rest) around before (cons method primary) after))
          ((after)   (loop (cdr rest) around before primary (cons method after)))
          (else      (loop (cdr rest) around before primary after)))))))

;;; Single-pass short-combination qualifier partitioning for quiet dispatch.
;;; Separates 'around and the normalized short qualifier in one traversal.
(def (clos-partition-short-methods (ranked : :list) short-qualifier)
  (def expected (clos-normalize-qualifier short-qualifier))
  (let loop ((rest ranked) (around '()) (primary '()))
    (if (null? rest)
      (values (reverse! around) (reverse! primary))
      (let* ((method (caar rest))
             (q (clos-normalize-qualifier (.ref method 'qualifier))))
        (cond
          ((eq? q 'around) (loop (cdr rest) (cons method around) primary))
          ((equal? q expected) (loop (cdr rest) around (cons method primary)))
          (else (loop (cdr rest) around primary)))))))

;;; A proper pattern matches length exactly.  A dotted tail =*= accepts any
;;; number of remaining qualifiers, while an element =*= matches one position.
(def (qualifier-pattern-matches? pattern (qualifiers :- :list)) => :boolean
  (cond
   ((eq? pattern '*) #t)
   ((null? pattern) (null? qualifiers))
   ((and (pair? pattern)
         (pair? qualifiers)
         (or (eq? (car pattern) '*)
             (equal? (car pattern) (car qualifiers))))
    (qualifier-pattern-matches? (cdr pattern) (cdr qualifiers)))
   (else #f)))

;;; Predicate matchers receive the complete qualifier list.  Pattern matchers
;;; remain declarative and cannot execute user code.
(def (method-group-matches? (group : object) (method : object)) => :boolean
  (let (qualifiers (method-qualifier-list (.ref method 'qualifier)))
    (if (ormap (lambda (matcher)
                 (if (procedure? matcher)
                   (matcher qualifiers)
                   (qualifier-pattern-matches? matcher qualifiers)))
               (.ref group 'matchers))
      #t #f)))

;;; Equal specializer precedence with distinct qualifiers has no ANSI ordering
;;; inside one long-form group and is rejected before body execution.
(def (ambiguous-ranked-group? (entries : :list)) => :boolean
  (if (let loop ((rest entries))
        (and (pair? rest) (pair? (cdr rest))
             (or (and (equal? (cdar rest) (cdr (cadr rest)))
                      (not (equal? (.ref (caar rest) 'qualifier)
                                   (.ref (car (cadr rest)) 'qualifier))))
                 (loop (cdr rest)))))
    #t #f))

;;; Each applicable method joins only the first matching group.  O(M + G)
;;; vector-backed bucketing avoids rebuilding the group list per method while
;;; preserving exact match order, ambiguity detection, and required-group checks.
(def (clos-partition-long-methods (generic : object) (ranked : :list))
  (let* ((combination (.ref generic 'method-combination))
         (groups (.ref combination 'groups))
         (gvec (list->vector groups))
         (glen (vector-length gvec))
         (buckets (make-vector glen '())))
    (for-each
     (lambda (entry)
       (let ((method (car entry)))
         (let find-group ((i 0))
           (cond
             ((fx= i glen)
              (clos-fail 'invalid-method-qualifier
                         generic: (.ref generic 'identity)
                         qualifier: (.ref method 'qualifier)
                         method: (.ref method 'identity)))
             ((method-group-matches? (vector-ref gvec i) method)
              (vector-set! buckets i (cons entry (vector-ref buckets i))))
             (else
              (find-group (fx+ i 1)))))))
     ranked)
    (let build ((i 0) (acc '()))
      (if (fx= i glen)
        (reverse! acc)
        (let* ((group (vector-ref gvec i))
               (raw (vector-ref buckets i))
               (ranked-values
                (if (eq? (.ref group 'order) 'most-specific-last)
                  raw
                  (reverse! raw))))
          (when (ambiguous-ranked-group? ranked-values)
            (clos-fail 'ambiguous-method-group-order
                       generic: (.ref generic 'identity)))
          (when (and (.ref group 'required?) (null? ranked-values))
            (clos-fail 'required-method-group-empty
                       generic: (.ref generic 'identity)))
          (build (fx+ i 1) (cons (cons (.ref group 'identity) (map car ranked-values)) acc)))))))

;;; Control operators own evaluation order and therefore receive a deferred
;;; one-method invocation procedure.
(def (execute-short-and (methods : :list) (invoke-one : :procedure))
  (foldl (lambda (method value)
           (and value (invoke-one method)))
         #t methods))

(def (execute-short-or (methods : :list) (invoke-one : :procedure))
  (foldl (lambda (method value)
           (or value (invoke-one method)))
         #f methods))

(def (execute-short-progn (methods : :list) (invoke-one : :procedure))
  (foldl (lambda (method _value) (invoke-one method)) #f methods))

;;; Eager operators are selected through one closed lookup boundary.  A custom
;;; procedure bypasses symbolic lookup but keeps the same ordered value list.
(def (short-eager-operator operator)
  (if (procedure? operator)
    operator
    (case operator
      ((+) +)
      ((append) append)
      ((list) list)
      ((max) max)
      ((min) min)
      ((nconc) append!)
      (else (clos-fail 'unsupported-method-combination-operator)))))

;;; Named drivers prevent operator classification from nesting inside the
;;; public execution boundary.
(def (short-control-driver (operator : :symbol))
  (case operator
    ((and) execute-short-and)
    ((or) execute-short-or)
    ((progn) execute-short-progn)
    (else #f)))

(def (clos-execute-short-operator operator (methods : :list) (invoke-one : :procedure))
  (let (driver (and (symbol? operator) (short-control-driver operator)))
    (if driver
      (driver methods invoke-one)
      (apply (short-eager-operator operator) (map invoke-one methods)))))
