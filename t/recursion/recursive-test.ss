;;; Related fixture-free suites share one standard runtime section.
;;; Gerbil retains export discovery, case order and all fixture boundaries.
(import :std/test
        :std/iter
        (only-in :std/values first-value)
        (only-in :clan/poo/type Any Bool)
        (only-in :clan/poo/benchmarks/recursive-benchmark workload)
        (prefix-in :clan/poo/benchmarks/recursive-cases study.)
        (prefix-in :clan/poo/benchmarks/metadata-paired-suite paired.)
        :clan/poo/object
        (prefix-in :clan/poo/recursive/evaluation recursive.)
        (prefix-in :clan/poo/recursive/cache cached.)
        (prefix-in :clan/poo/recursive/handling handling.)
        (prefix-in :clan/poo/benchmarks/workloads/cyclic-access access.)
        (prefix-in :clan/poo/benchmarks/workloads/recursive-catalog catalog.)
        (prefix-in :clan/poo/graph/cyclic-publication publication.)
        (prefix-in :clan/poo/mop/methods/dispatch dispatch.))

(export recursive-benchmark-test recursive-test)

;; Construct once with the original private helper scope and declaration order.
(defvalues (recursive-benchmark-test)
  (let () (include "recursive/recursive-benchmark.ss")))

;; Construct once with the original private helper scope and declaration order.
(defvalues (recursive-test)
  (let () (include "recursive/cases.ss")))
