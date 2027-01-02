;;; Prepared Graph revision pairs use the existing official test lifecycle.
(import :std/test
        (only-in ../t/construction/graph-order-repair-test owned-invalidation-study))

(export owned-invalidation-benchmark-test)
(def owned-invalidation-benchmark-test
  (test-suite "owned inverse continuation"
    (test-case "100K and 1M nodes, same tickets and alternating execution order"
      (owned-invalidation-study))))
