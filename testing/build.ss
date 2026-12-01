#!/usr/bin/env -S gxi -:max-heap=2G,debug=q
;;; Optional property-testing library build; excluded from default production builds.
(export main)
(import :std/build-script
        (rename-in (only-in "../build.ss" project-build-source)
          (project-build-source this-source-file))
        (only-in "../support/compile-jobs.ss" call-with-build-jobs))

;; Preserve the established compiler backend bound in the official entry.
(let (options (getenv "GAMBOPT" #f))
  (setenv "GAMBOPT" (string-append (if options (string-append options ",") "") "max-heap=2G,debug=q")))

(def +gerbil-poo-testing-build-spec+
  '("testing/generation-graph"
    "testing/recursive-generation"
    "testing/property/generator"
    "testing/property"
    "testing/property/model"
    "testing/property/replay"
    "testing/property/test"
    "testing/type"
    "testing/function"))

(def build
  (let ()
    (defbuild-script +gerbil-poo-testing-build-spec+ prefix: "clan/poo")
    main))

(def (main . options)
  (call-with-build-jobs (cut apply build options)))
