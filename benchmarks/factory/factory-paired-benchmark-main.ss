;;; Standard executable entry for factory-paired-benchmark; the workload remains an importable module.
(import (prefix-in (only-in :clan/poo/benchmarks/factory-paired-benchmark main) entry.))

(export main)
;; Bind the original procedure directly, preserving its row, results and errors.
(def main entry.main)
