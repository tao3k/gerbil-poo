;;; Related fixture-free suites share one standard runtime section.
;;; Gerbil retains export discovery, case order and all fixture boundaries.
(import
  :std/test
  :std/error
  :std/iter
  :std/list/list-builder
  (only-in :std/list/list delete-duplicates/hash)
  :clan/poo/object
  :clan/poo/mop
  (only-in :clan/poo/type Any Bool Object Function CaseFunction validate TypeError?)
  :clan/poo/types/relation
  :clan/poo/types/prototype-types
  :clan/poo/mop/methods/declaration
  (prefix-in :clan/poo/benchmarks/workloads/polymorphic-services service.)
  (prefix-in :clan/poo/t/fixtures/signature-service fixture.)
  (prefix-in :clan/poo/types/function-signature signature.))

(export function-coverage-test function-options-test keyword-coverage-test keyword-prefix-test keyword-rest-test keyword-values-test)

;; Construct once with the original private helper scope and declaration order.
(defvalues (function-coverage-test)
  (let () (include "function-coverage/cases.ss")))

;; Construct once with the original private helper scope and declaration order.
(defvalues (function-options-test)
  (let () (include "function-coverage/function-options.ss")))

;; Construct once with the original private helper scope and declaration order.
(defvalues (keyword-coverage-test)
  (let () (include "function-coverage/keyword-coverage.ss")))

;; Construct once with the original private helper scope and declaration order.
(defvalues (keyword-prefix-test)
  (let () (include "function-coverage/keyword-prefix.ss")))

;; Construct once with the original private helper scope and declaration order.
(defvalues (keyword-rest-test)
  (let () (include "function-coverage/keyword-rest.ss")))

;; Construct once with the original private helper scope and declaration order.
(defvalues (keyword-values-test)
  (let () (include "function-coverage/keyword-values.ss")))
