;;; Standard executable entry for metadata-report; the workload remains an importable module.
(import (prefix-in (only-in :clan/poo/benchmarks/metadata-report main) entry.))

(export main)
;; Bind the original procedure directly, preserving its row, results and errors.
(def main entry.main)
