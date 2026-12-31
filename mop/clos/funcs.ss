;;; -*- Gerbil -*-
;;; SPDX-FileCopyrightText: 2026 tao3k team and Contributors
;;;
;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later

;;; Reusable name checks, list traversal and indexing for CLOS.

(import (only-in :gerbil/runtime/hash list->hash-table-eq)
        (only-in :std/list/plist plist?))

(export clos-qualifier? clos-normalize-qualifier clos-short-qualifier
        clos-setf-name? clos-function-name? clos-function-name-list?
        clos-copy-function-name clos-copy-function-names
        clos-initarg-name? clos-initarg-name-list? clos-default-initargs?
        clos-initarg-list? clos-initarg-names
        clos-initarg-ref clos-initarg-index
        clos-initarg-index-first-of clos-identity-index
        clos-leftmost-index-by clos-first-invalid-initarg
        clos-allow-other-keys-name? clos-allow-other-keys?
        clos-position-lookup
        clos-distances-before?
        clos-natural-permutation?)

;; Qualifier lists must be finite before traversing their elements.
(def (clos-qualifier? value) => :boolean
  (if (or (symbol? value) (and (list? value) (andmap symbol? value))) #t #f))

;; Preserve the actual Slot value; normalize only the comparison key.
;; (primary) is an explicit long-form qualifier, distinct from no qualifier.
(def (clos-normalize-qualifier value)
  (cond
   ((symbol? value) value)
   ((null? value) 'primary)
   ((and (pair? value) (null? (cdr value))
         (symbol? (car value)) (not (eq? (car value) 'primary))) (car value))
   (else value)))

;; A short-combination name denotes one qualifier, even when named primary.
(def (clos-short-qualifier (name : :symbol))
  (if (eq? name 'primary) '(primary) name))

(def (clos-setf-name? name) => :boolean
  (if (and (pair? name) (eq? (car name) 'setf)
           (pair? (cdr name)) (symbol? (cadr name)) (null? (cddr name)))
    #t #f))

(def (clos-function-name? name) => :boolean
  (if (or (symbol? name) (clos-setf-name? name)) #t #f))

;; Names contain only symbols and, for setf, one finite two-cell list.
(def (clos-copy-function-name name)
  (if (clos-setf-name? name) (list-copy name) name))

(def (clos-copy-function-names (names : :list))
  (map clos-copy-function-name names))

(def (clos-function-name-list? names) => :boolean
  (if (and (list? names) (andmap clos-function-name? names)) #t #f))

(def (clos-initarg-name? name) => :boolean
  (if (or (symbol? name) (keyword? name)) #t #f))

(def (clos-initarg-name-list? names) => :boolean
  (if (and (list? names) (andmap clos-initarg-name? names)) #t #f))

(def (clos-default-initargs? entries) => :boolean
  (if (and (list? entries)
           (andmap (lambda (entry)
                     (and (pair? entry) (clos-initarg-name? (car entry))
                          (procedure? (cdr entry))))
                   entries))
    #t #f))

(def (clos-initarg-list? values) => :boolean
  (if (and (plist? values)
           (let loop ((rest values))
             (or (null? rest)
                 (and (clos-initarg-name? (car rest))
                      (loop (cddr rest))))))
    #t #f))

(def (clos-initarg-names (values : :list))
  (let loop ((rest values) (result-rev '()))
    (if (null? rest)
      (reverse result-rev)
      (loop (cddr rest) (cons (car rest) result-rev)))))

;; A presence flag keeps an explicit #f value distinct from absence.
(def (clos-initarg-ref (arguments : :list) name)
  (let loop ((rest arguments))
    (cond ((null? rest) (values #f #f))
          ((eq? (car rest) name) (values #t (cadr rest)))
          (else (loop (cddr rest))))))

;; Retain each key's leftmost position and value, matching CLOS semantics.
(def (clos-initarg-index (arguments : :list))
  ;; The runtime constructor writes duplicate keys from left to right.  Build
  ;; entries in reverse call order so the original leftmost occurrence wins.
  (let loop ((rest arguments) (position 0) (entries '()))
    (if (null? rest)
      (list->hash-table-eq entries)
      (loop (cddr rest) (fx+ position 1)
            (cons (cons (car rest) (cons position (cadr rest))) entries)))))

;; A slot can name several initargs; call order decides which value wins.
(def (clos-initarg-index-first-of (index :~ hash-table?) (names : :list))
  (let (selected #f)
    (for-each
     (lambda (name)
       (let (entry (hash-get index name))
         (when (and entry
                    (or (not selected) (fx< (car entry) (car selected))))
           (set! selected entry))))
     names)
    (if selected (values #t (cdr selected)) (values #f #f))))

(def (clos-identity-index (values : :list))
  (list->hash-table-eq
   (map (lambda (value) (cons value #t)) values)))

;; Index domain objects once while preserving the first declaration selected
;; by the former linear `find` traversal.
(def (clos-leftmost-index-by (key-of : :procedure) (values : :list))
  ;; Reversing makes the runtime constructor's final write for a duplicate key
  ;; the declaration that appeared first in the source list.
  (list->hash-table-eq
   (reverse (map (lambda (value) (cons (key-of value) value)) values))))

;; Admitted class and method orders have distinct identities.
(def (clos-position-lookup (values : :list)) => :procedure
  (def positions (make-table test: eq?))
  (let loop ((remaining values) (position 0))
    (unless (null? remaining)
      (table-set! positions (car remaining) position)
      (loop (cdr remaining) (fx+ position 1))))
  (lambda (value) (table-ref positions value #f)))

;; Both live C4 distances and the published candidate order use this
;; lexicographic comparison and retain declaration order on ties.
(def (clos-distances-before? left right precedence-order) => :boolean
  (using ((left :- :vector) (right :- :vector) (precedence-order :- :list))
    (if (let loop ((remaining precedence-order))
          (and (pair? remaining)
               (let* ((position (car remaining))
                      (l (vector-ref left position))
                      (r (vector-ref right position)))
                 (cond ((< l r) #t)
                       ((> l r) #f)
                       (else (loop (cdr remaining)))))))
      #t #f)))

;; One bounded vector pass proves that values are exactly 0..size-1.
(def (clos-natural-permutation? entries (size : :fixnum)) => :boolean
  (if (and (list? entries) (fx= (length entries) size)
           (let (seen (make-vector size #f))
             (let loop ((rest entries))
               (cond
                ((null? rest) #t)
                (else
                 (let (n (car rest))
                   (if (or (not (fixnum? n))
                           (fx< n 0) (fx>= n size)
                           (vector-ref seen n))
                     #f
                     (begin
                       (vector-set! seen n #t)
                       (loop (cdr rest))))))))))
    #t #f))

;; Preserve the first invalid supplied key for stable diagnostics.
(def (clos-first-invalid-initarg (arguments : :list) (valid-index :~ hash-table?) (exempt? : :procedure))
  (let loop ((rest arguments))
    (cond ((null? rest) #f)
          ((or (exempt? (car rest)) (hash-key? valid-index (car rest)))
           (loop (cddr rest)))
          (else (car rest)))))

(def (clos-allow-other-keys-name? name) => :boolean
  (if (or (eq? name 'allow-other-keys)
          (and (keyword? name)
               (string=? (keyword->string name) "allow-other-keys")))
    #t #f))

;; Callers have already checked the plist. Both spellings name the same
;; control, so an explicit #f at the first occurrence ends the search.
(def (clos-allow-other-keys? (arguments : :list))
  (let loop ((rest arguments))
    (cond ((null? rest) #f)
          ((clos-allow-other-keys-name? (car rest)) (cadr rest))
          (else (loop (cddr rest))))))
