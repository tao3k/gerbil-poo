;;; Standard executable entry for rationaldict-performance-benchmark; the workload remains an importable module.
(import (prefix-in (only-in :clan/poo/benchmarks/rationaldict-performance-benchmark main) entry.))

(export main)
;; Bind the original procedure directly, preserving its row, results and errors.
(def main entry.main)
