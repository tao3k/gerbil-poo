;;; Related fixture-free suites share one standard runtime section.
;;; Gerbil retains export discovery, case order and all fixture boundaries.
(import
  (for-syntax :gerbil/expander)
  :std/test
  :std/iter
  :std/assert
  :std/format
  :std/error
  (for-syntax (only-in :std/list/list delete-duplicates/hash))
  :clan/poo/object
  :clan/poo/mop
  :clan/poo/number
  :clan/poo/brace
  (prefix-in :clan/poo/t/fixtures/lifecycle lifecycle.)
  (only-in :clan/poo/benchmarks/workloads/representation-service closure-invalidation-workflow)
  (except-in :clan/poo/support/base ignore-errors)
  :clan/poo/support/debug
  :clan/poo/support/testing
  :clan/poo/type
  :clan/poo/io
  (only-in :clan/poo/object/state make-object-state object-state-revision depend-on-state! invalidate-state!)
  (rename-in (only-in :clan/poo/object with-prefixed-slots def-prefixed-slots) (with-prefixed-slots renamed-fields) (def-prefixed-slots renamed-snapshots))
  (prefix-in :clan/poo/types/parameters parameters.)
  (prefix-in :clan/poo/t/fixtures/parameter-service service.)
  (prefix-in :clan/poo/mop/methods/declaration methods.)
  (prefix-in :clan/poo/mop/methods/combination combination.)
  :clan/poo/object/slot-observation
  :clan/poo/object/slot-layout
  (only-in :clan/poo/mop/meta-prototype bootstrap-protocol)
  (only-in :clan/poo/support/object-syntax deduplicate-slot-identifiers)
  :clan/poo/support/io
  :clan/poo/support/repr)

(export lifecycle-test mop-test object-test parameters-test slot-observation-test support-test)

;; Give lifecycle-test its own compiler function and private fixture scope.
(def (make-lifecycle-test)
  (include "object/lifecycle.ss"))

(def lifecycle-test (make-lifecycle-test))

;; Give mop-test its own compiler function and private fixture scope.
(def (make-mop-test)
  (include "object/mop.ss"))

(def mop-test (make-mop-test))

;; Give object-test its own compiler function and private fixture scope.
(def (make-object-test)
  (include "object/cases.ss"))

(def object-test (make-object-test))

;; Give parameters-test its own compiler function and private fixture scope.
(def (make-parameters-test)
  (include "object/parameters.ss"))

(def parameters-test (make-parameters-test))

;; Give slot-observation-test its own compiler function and private fixture scope.
(def (make-slot-observation-test)
  (include "object/slot-observation.ss"))

(def slot-observation-test (make-slot-observation-test))

;; Give support-test its own compiler function and private fixture scope.
(def (make-support-test)
  (include "object/support.ss"))

(def support-test (make-support-test))
