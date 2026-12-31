;;; Related fixture-free suites share one standard runtime section.
;;; Static record definitions retain their original module-level type bindings.
(import
  :std/assert
  :std/format
  :std/iter
  :std/test
  :std/debug/DBG
  :clan/poo/support/base
  :clan/poo/support/debug
  :clan/poo/support/testing
  :clan/poo/object
  :clan/poo/mop
  :clan/poo/number
  :clan/poo/type
  :clan/poo/brace
  :clan/poo/number/finite-field
  :clan/poo/number/polynomial)

(export number-test polynomial-test)

;; Construct once with the original private helper scope and declaration order.
(defvalues (number-test)
  (let () (include "number/cases.ss")))

;; Construct once with the original private helper scope and declaration order.
(defvalues (polynomial-test)
  (let () (include "number/polynomial.ss")))
