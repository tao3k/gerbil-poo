;;; Separate C compilation preserves the original private fixture scope.
(import
  :std/test
  :std/error
  :clan/poo/object
  :clan/poo/mop
  :clan/poo/type
  :clan/poo/types/relation
  :clan/poo/types/prototype-types
  (only-in :clan/poo/types/optional-validation type-value-catalog)
  (only-in :clan/poo/types/object-contract ObjectContract. refine)
  (only-in :clan/poo/object/slot-observation call-with-slot-read-observer slot-read-receiver slot-read-key)
  :clan/poo/mop/methods/declaration
  (prefix-in :clan/poo/t/fixtures/signature-service signature.)
  (prefix-in :clan/poo/benchmarks/workloads/polymorphic-services service.)
  :clan/poo/number)

(export descriptor-inference-test)

;; Construct the same exported suite once; cases and callback scopes are unchanged.
(defvalues (descriptor-inference-test)
  (let () (include "cases.ss")))
