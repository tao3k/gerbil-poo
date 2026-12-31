;;; Standard executable entry for factory-suite; the workload remains an importable module.
(import (prefix-in (only-in :clan/poo/benchmarks/factory-suite main) entry.))

(export main)
;; Bind the original procedure directly, preserving its row, results and errors.
(def main entry.main)
