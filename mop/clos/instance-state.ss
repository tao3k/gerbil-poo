;;; -*- Gerbil -*-
;;; SPDX-FileCopyrightText: 2026 tao3k team and Contributors
;;;
;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later

;;; POO CLOS instance state and generation migration values.

(import (only-in :std/hash/misc hash-ref/else)
        (only-in :std/list/list filter find foldl)
        :clan/poo/object
        (only-in :clan/poo/mop/prototype element?)
        ./types
        ./objects
        ./classes
        ./funcs)

(export clos-instance?
        make-slot-cell instance-state-value class-generation
        instance-allocated-slot? effective-slot-identity make-instance-state
        class-handler instance-slot-names effective-instance-slot-names
        effective-slot-difference class-slot-difference
        class-effective-slots-at-generation discarded-slot-property-list
        migrated-instance-storage snapshot-instance-storage)

;; : POOObject
(def ClosInstanceState. (.ref ClosInstanceState 'proto))

(def (instance-state-value (class-value : object) (generation-value : :fixnum) (storage-value :~ hash-table?))
  (checked ClosInstanceState
           (.o (:: @ ClosInstanceState.)
               class: class-value generation: generation-value
               storage: storage-value)
           'invalid-instance-state))

(def (class-generation (class-value : object))
  (.ref class-value 'generation))

(def (instance-allocated-slot? (slot : object)) => :boolean
  (if (eq? (.ref slot 'allocation) 'instance) #t #f))

(def (effective-slot-identity (slot : object))
  (.ref slot 'identity))

(def (make-instance-state (class-value : object))
  (let ((storage-value (make-hash-table-eq))
        (generation-value (class-generation class-value)))
    (for-each
     (lambda (slot)
       (when (instance-allocated-slot? slot)
         (hash-put! storage-value
                    (effective-slot-identity slot) (make-slot-cell))))
     (clos-class-effective-slots class-value))
    (instance-state-value class-value generation-value storage-value)))

(def (clos-instance? value) => :boolean
  (if (and (object? value)
           (.slot? value '%clos-state)
           (element? ClosInstanceState (.ref value '%clos-state)))
    #t #f))

(def (class-handler (class-value : object) (handler-slot : :symbol))
  (let (owner
        (find (lambda (candidate) (.ref candidate handler-slot))
              (clos-class-precedence-list class-value)))
    (and owner (.ref owner handler-slot))))

(def (instance-slot-names (class-value : object))
  (map effective-slot-identity
       (filter instance-allocated-slot?
               (clos-class-effective-slots class-value))))

(def (effective-instance-slot-names (slots : :list))
  (map effective-slot-identity (filter instance-allocated-slot? slots)))

(def (effective-slot-difference (old-slots : :list) (new-slots : :list))
  (let* ((old-names (effective-instance-slot-names old-slots))
        (new-names (effective-instance-slot-names new-slots))
        (old-index (clos-identity-index old-names))
        (new-index (clos-identity-index new-names)))
    (values (filter (lambda (name) (not (hash-key? old-index name))) new-names)
            (filter (lambda (name) (not (hash-key? new-index name))) old-names))))

(def (class-slot-difference (old-class : object) (new-class : object))
  (effective-slot-difference (clos-class-effective-slots old-class)
                             (clos-class-effective-slots new-class)))

(def (class-effective-slots-at-generation (class-value : object) (generation-value : :fixnum))
  (if (= generation-value (.ref class-value 'generation))
    (clos-class-effective-slots class-value)
    (or ((.ref class-value 'layout-history) generation-value)
        (clos-fail 'missing-class-layout
                   class: (.ref class-value 'identity)
                   operation: 'update-instance-for-redefined-class))))

(def (discarded-slot-property-list (state : object) (discarded : :list))
  (reverse
   (foldl
    (lambda (slot-name result-rev)
      (let (cell
            (hash-ref/else (.ref state 'storage) slot-name (lambda () #f)))
        (if (and cell (.ref cell 'bound?))
          (cons (.ref cell 'value) (cons slot-name result-rev))
          result-rev)))
    '() discarded)))

(def (migrated-instance-storage (state : object) (new-class : object))
  (let (new-storage (make-hash-table-eq))
    (for-each
     (lambda (slot)
       (when (instance-allocated-slot? slot)
         (let* ((slot-name (effective-slot-identity slot))
                (old-cell
                 (hash-ref/else (.ref state 'storage)
                                   slot-name (lambda () #f))))
           (hash-put! new-storage slot-name (or old-cell (make-slot-cell))))))
     (clos-class-effective-slots new-class))
    new-storage))

;; The previous change-class view must not share mutable SlotCells with the
;; current view. Values themselves retain the ordinary shallow-copy semantics.
(def (snapshot-instance-storage (state : object))
  (let (snapshot (make-hash-table-eq))
    (hash-for-each
     (lambda (slot-name cell)
       (let (copy (make-slot-cell))
         (when (.ref cell 'bound?)
           (.put! copy 'value (.ref cell 'value))
           (.put! copy 'bound? #t))
         (hash-put! snapshot slot-name copy)))
     (.ref state 'storage))
    snapshot))
