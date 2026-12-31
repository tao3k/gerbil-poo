;;; Related fixture-free suites share one standard runtime section.
;;; Gerbil retains export discovery, case order and all fixture boundaries.
(import
  :std/test
  :std/iter
  (only-in :std/list/list delete-duplicates/hash)
  (only-in :std/values first-value)
  :clan/poo/object
  :clan/poo/support/option
  (prefix-in :clan/poo/graph/computation code.)
  (prefix-in :clan/poo/graph/schedule graph.)
  (prefix-in :clan/poo/graph/construction cache.)
  (prefix-in :clan/poo/benchmarks/workloads/construction-workflow workflow.)
  (prefix-in :clan/poo/benchmarks/workloads/service-bundle bundle.)
  (prefix-in :clan/poo/benchmarks/workloads/shared-contracts shared.)
  (prefix-in :clan/poo/mop/contract-family contracts.)
  (prefix-in :clan/poo/graph/staged-publication staged.)
  (prefix-in :clan/poo/benchmarks/workloads/protected-dispatch protected.)
  (prefix-in :clan/poo/graph/cyclic-publication publication.)
  (prefix-in :clan/poo/mop/methods/extension dispatch.)
  (prefix-in :clan/poo/mop/methods/dispatch multimethod.)
  :clan/poo/mop
  :clan/poo/brace
  :clan/poo/mop/lens-laws
  :clan/poo/mop/focused-closure
  :clan/poo/mop/generalized-closure
  :clan/poo/mop/generalized-declaration
  (prefix-in :clan/poo/benchmarks/workloads/closed-declarations service.)
  (prefix-in :clan/poo/benchmarks/workloads/focused-services family.)
  (prefix-in (only-in :clan/poo/fun Observation.) fun.))

(export construction-cache-test construction-workflow-test focused-closure-test)

;; Construct once with the original private helper scope and declaration order.
(defvalues (construction-cache-test)
  (let () (include "construction-cache/cases.ss")))

;; Construct once with the original private helper scope and declaration order.
(defvalues (construction-workflow-test)
  (let () (include "construction-cache/construction-workflow.ss")))

;; Construct once with the original private helper scope and declaration order.
(defvalues (focused-closure-test)
  (let () (include "construction-cache/focused-closure.ss")))
