;;; Separate C compilation preserves the original private fixture scope.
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

(export union-inference-test)

;; Construct the same exported suite once; cases and callback scopes are unchanged.
(defvalues (union-inference-test)
  (let () (include "union-inference.ss")))
