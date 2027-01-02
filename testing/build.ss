#!/usr/bin/env -S gxi -:max-heap=2G,debug=q
;;; -*- Gerbil -*-
;;; Optional property-testing library build; excluded from default production builds.
(import (only-in "../support/compile-jobs.ss" make-project-build))

(export main)

;; Preserve the established compiler backend bound in the official entry.
(let (options (getenv "GAMBOPT" #f))
  (setenv "GAMBOPT" (string-append (if options (string-append options ",") "") "max-heap=2G,debug=q")))

(def +gerbil-poo-testing-build-spec+
  '("testing/property/generator"
    "testing/property"
    "testing/property/model"
    "testing/property/replay"
    "testing/property/test"
    "testing/generation-graph"
    "testing/recursive-generation"
    "testing/type"
    "testing/function"))

(def (main . options)
  (make-project-build +gerbil-poo-testing-build-spec+ [prefix: "clan/poo"] options))
