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
      (gxc: "benchmarks/metadata-benchmark" "-cc-options" "-D___SINGLE_HOST_LIMIT=512")
      (gxc: "benchmarks/metadata-paired-benchmark" "-cc-options" "-D___SINGLE_HOST_LIMIT=512")
      (gxc: "benchmarks/metadata-paired-cases" "-cc-options" "-D___SINGLE_HOST_LIMIT=512")
      (gxc: "benchmarks/metadata-paired-suite" "-cc-options" "-D___SINGLE_HOST_LIMIT=512")
      (gxc: "benchmarks/metadata-report" "-cc-options" "-D___SINGLE_HOST_LIMIT=512")
      (gxc: "benchmarks/workloads/construction-workflow" "-cc-options" "-D___SINGLE_HOST_LIMIT=512")
      (gxc: "benchmarks/workloads/cyclic-access" "-cc-options" "-D___SINGLE_HOST_LIMIT=512")
      (gxc: "benchmarks/workloads/protected-dispatch" "-cc-options" "-D___SINGLE_HOST_LIMIT=512")
      (gxc: "benchmarks/workloads/service-bundle" "-cc-options" "-D___SINGLE_HOST_LIMIT=512")
      (gxc: "benchmarks/workloads/service-combination" "-cc-options" "-D___SINGLE_HOST_LIMIT=512")
      (gxc: "benchmarks/workloads/service-metadata" "-cc-options" "-D___SINGLE_HOST_LIMIT=512")
      (gxc: "benchmarks/workloads/shared-contracts" "-cc-options" "-D___SINGLE_HOST_LIMIT=512")
      (exe: "benchmarks/metadata/metadata-benchmark-main" bin: "metadata-benchmark" "-cc-options" "-D___SINGLE_HOST_LIMIT=512" "-ld-options" ,links)
      (exe: "benchmarks/metadata/metadata-paired-benchmark-main" bin: "metadata-paired-benchmark" "-cc-options" "-D___SINGLE_HOST_LIMIT=512" "-ld-options" ,links)
      (exe: "benchmarks/metadata/metadata-paired-suite-main" bin: "metadata-paired-suite" "-cc-options" "-D___SINGLE_HOST_LIMIT=512" "-ld-options" ,links)
      (exe: "benchmarks/metadata/metadata-report-main" bin: "metadata-report" "-cc-options" "-D___SINGLE_HOST_LIMIT=512" "-ld-options" ,links))))
;; Close the standard executor on refusal; no project process registry is used.
(def (main . options)
  (make-project-build +build-spec+ [prefix: "clan/poo" parallelize: #f] options))
