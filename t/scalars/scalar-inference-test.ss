;;; Related fixture-free suites share one standard runtime section.
;;; Gerbil retains export discovery, case order and all fixture boundaries.
(import
  (only-in :gerbil/runtime/gambit string->uninterned-symbol)
  :std/test
  :std/error
  (only-in :std/number/misc uint-below?)
  :clan/poo/object
  :clan/poo/mop
  :clan/poo/types/relation
  :clan/poo/types/prototype-types
  :clan/poo/mop/methods/declaration
  (prefix-in :clan/poo/benchmarks/workloads/polymorphic-services service.)
  (prefix-in :clan/poo/t/fixtures/numeric-services numeric.)
  (only-in :clan/poo/types/function-signature encode-arguments)
  :clan/poo/type)

(export range-inference-test scalar-inference-test union-inference-test)
(import (only-in "scalar-inference/union.ss" union-inference-test))

;; Construct once with the original private helper scope and declaration order.
(defvalues (range-inference-test)
  (let () (include "scalar-inference/range-inference.ss")))

;; Construct once with the original private helper scope and declaration order.
(defvalues (scalar-inference-test)
  (let () (include "scalar-inference/cases.ss")))
