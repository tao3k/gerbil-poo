#!/usr/bin/env -S gxi -:max-heap=2G,debug=q
;;; -*- Gerbil -*-
;;; Linked startup programs and the workloads called through the module loader.
(import (only-in :std/make pkg-config-libs)
        (only-in "../../support/compile-jobs.ss" make-project-build))

(export main)

;; Preserve the compiler backend bound in this standard package entry.
(let (options (getenv "GAMBOPT" #f))
  (setenv "GAMBOPT" (string-append (if options (string-append options ",") "") "max-heap=2G,debug=q")))

(def +representation-startup-build-spec+
  (let (links (pkg-config-libs "openssl"))
    `((gxc: "benchmarks/workloads/representation-service" "-cc-options" "-D___SINGLE_HOST_LIMIT=512")
      (gxc: "benchmarks/workloads/generalized-checkout" "-cc-options" "-D___SINGLE_HOST_LIMIT=512")
      (gxc: "benchmarks/workloads/inherited-services" "-cc-options" "-D___SINGLE_HOST_LIMIT=512")
      (gxc: "benchmarks/closure-measure" "-cc-options" "-D___SINGLE_HOST_LIMIT=512")
      (gxc: "benchmarks/representation-startup" "-cc-options" "-D___SINGLE_HOST_LIMIT=512")
      (gxc: "benchmarks/prototype-map-benchmark" "-cc-options" "-D___SINGLE_HOST_LIMIT=512")
      (gxc: "benchmarks/collection-paired-slots" "-cc-options" "-D___SINGLE_HOST_LIMIT=512")
      (gxc: "benchmarks/collection-paired-order" "-cc-options" "-D___SINGLE_HOST_LIMIT=512")
      (gxc: "benchmarks/collection-paired-backends" "-cc-options" "-D___SINGLE_HOST_LIMIT=512")
      (gxc: "benchmarks/collection-paired-benchmark" "-cc-options" "-D___SINGLE_HOST_LIMIT=512")
      (gxc: "benchmarks/generation-benchmark" "-cc-options" "-D___SINGLE_HOST_LIMIT=512")
      (exe: "benchmarks/representation-startup/entry" bin: "representation-main"
       "-cc-options" "-D___SINGLE_HOST_LIMIT=512" "-ld-options" ,links)
      (exe: "benchmarks/representation-startup/main" bin: "representation-startup"
       "-cc-options" "-D___SINGLE_HOST_LIMIT=512" "-ld-options" ,links))))

;; Public executor cleanup is shared with the other standard build entries.
(def (main . options)
  (make-project-build +representation-startup-build-spec+ [prefix: "clan/poo"] options))
