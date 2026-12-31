#!/usr/bin/env -S gxi -:max-heap=1G,debug=q
;;; -*- Gerbil -*-
;;; Standard executable and library declarations for this benchmark.
(import (only-in :std/make pkg-config-libs)
        (only-in "../../support/compile-jobs.ss" make-project-build))

(export main)

;; Preserve the compiler backend bound in this standard package entry.
(let (options (getenv "GAMBOPT" #f))
  (setenv "GAMBOPT" (string-append (if options (string-append options ",") "") "max-heap=2G,debug=q")))
;; Reuse pkg-config once; std/make owns object reuse, linking and cleanup.
;; Link consumers synchronously through make: concurrent executable requests
;; otherwise regenerate the same dependency C files before their jobs finish.
;; Library and test compilation retain the standard concurrent backend budget.
(def +build-spec+
  (let ((links (pkg-config-libs "openssl")))
    `((gxc: "benchmarks/closure-benchmark-support" "-cc-options" "-D___SINGLE_HOST_LIMIT=512")
      (gxc: "benchmarks/closure-measure" "-cc-options" "-D___SINGLE_HOST_LIMIT=512")
      (gxc: "benchmarks/generalized-benchmark" "-cc-options" "-D___SINGLE_HOST_LIMIT=512")
      (gxc: "benchmarks/generalized-cases" "-cc-options" "-D___SINGLE_HOST_LIMIT=512")
      (gxc: "benchmarks/generalized-observation-reference" "-cc-options" "-D___SINGLE_HOST_LIMIT=512")
      (gxc: "benchmarks/generalized-suite" "-cc-options" "-D___SINGLE_HOST_LIMIT=512")
      (gxc: "benchmarks/metadata-paired-cases" "-cc-options" "-D___SINGLE_HOST_LIMIT=512")
      (gxc: "benchmarks/metadata-paired-suite" "-cc-options" "-D___SINGLE_HOST_LIMIT=512")
      (gxc: "benchmarks/workloads/generalized-checkout" "-cc-options" "-D___SINGLE_HOST_LIMIT=512")
      (exe: "benchmarks/generalized/generalized-benchmark-main" bin: "generalized-benchmark" "-cc-options" "-D___SINGLE_HOST_LIMIT=512" "-ld-options" ,links)
      (exe: "benchmarks/generalized/generalized-suite-main" bin: "generalized-suite" "-cc-options" "-D___SINGLE_HOST_LIMIT=512" "-ld-options" ,links))))
;; Close the standard executor on refusal; no project process registry is used.
(def (main . options)
  (make-project-build +build-spec+ [prefix: "clan/poo" parallelize: #f] options))
