;;; Related fixture-free suites share one standard runtime section.
;;; Gerbil retains export discovery, case order and all fixture boundaries.
(import
  :std/test
  :std/error
  :std/iter
  :std/interface
  :std/sync/channel
  (only-in :clan/poo/brace @@method)
  :clan/poo/object
  :clan/poo/mop
  :clan/poo/type
  :clan/poo/number
  :clan/poo/table
  :clan/poo/table/rationaldict
  :clan/poo/support/option
  (only-in :clan/poo/trie SimpleTrie SimpleTrieSet TrieSet.)
  (only-in :clan/poo/t/table-testing alist-table)
  (prefix-in :clan/poo/t/fixtures/service-collection service.))

(export set-style-test table-receiver-test table-style-test)

;; Construct once with the original private helper scope and declaration order.
(defvalues (set-style-test)
  (let () (include "table-style/set-style.ss")))

;; Construct once with the original private helper scope and declaration order.
(defvalues (table-receiver-test)
  (let () (include "table-style/table-receiver.ss")))

;; Construct once with the original private helper scope and declaration order.
(defvalues (table-style-test)
  (let () (include "table-style/cases.ss")))
