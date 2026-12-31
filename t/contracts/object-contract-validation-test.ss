;;; Related fixture-free suites share one standard runtime section.
;;; Gerbil retains export discovery, case order and all fixture boundaries.
(import
  :std/test
  :std/iter
  (only-in :std/values first-value)
  :clan/poo/object
  :clan/poo/mop
  :clan/poo/number
  :clan/poo/types/object-contract
  (prefix-in :clan/poo/t/fixtures/function-publication workflow.)
  (prefix-in :clan/poo/benchmarks/workloads/object-contracts service.)
  (prefix-in :clan/poo/benchmarks/workloads/contract-publication publication.)
  (prefix-in :clan/poo/mop/declarative-metadata metadata.)
  (only-in :clan/poo/type Maybe Maybe. OrFalse OrFalse. TypeValuePair List Tuple String
           Any Bool Fun Type. element? validate TypeError?)
  (prefix-in :clan/poo/t/fixtures/optional-publication pipeline.)
  (prefix-in :clan/poo/graph/closure closure.)
  (prefix-in :clan/poo/mop/methods/dispatch multimethod.)
  (prefix-in :clan/poo/mop/methods/extension dispatch-extension.)
  (prefix-in :clan/poo/graph/cyclic-publication cyclic-publication.)
  (prefix-in :clan/poo/benchmarks/workloads/protected-dispatch protected-dispatch.))

(export object-contract-validation-test optional-validation-test protected-dispatch-test)

;; Construct once with the original private helper scope and declaration order.
(defvalues (object-contract-validation-test)
  (let () (include "object-contract-validation/cases.ss")))

;; Construct once with the original private helper scope and declaration order.
(defvalues (optional-validation-test)
  (let () (include "object-contract-validation/optional-validation.ss")))

;; Construct once with the original private helper scope and declaration order.
(defvalues (protected-dispatch-test)
  (let () (include "object-contract-validation/protected-dispatch.ss")))
