#!/usr/bin/env -S gxi -:max-heap=2G,debug=q
;;; -*- Gerbil -*-
(import (only-in :std/list/list filter)
        (only-in "../../support/compile-jobs.ss" make-project-build)
        (only-in "../../t/build.ss" test-build-spec prefix-test-spec))

(export main)

(let (options (getenv "GAMBOPT" #f))
  (setenv "GAMBOPT" (string-append (if options (string-append options ",") "") "max-heap=2G,debug=q")))

(def studies '("feedback/feedback-graph-test" "feedback/graph-algorithms-test"
               "construction/graph-order-repair-test"))
(def study-specs
  (filter (lambda (spec) (member (cadr spec) studies)) (test-build-spec)))
(unless (= (length study-specs) (length studies))
  (error "missing Graph benchmark build input" studies))

(def +build-spec+
  `(,@(map (cut prefix-test-spec "t" <>) study-specs)
    (gxc: "benchmarks/closure-measure" "-cc-options" "-D___SINGLE_HOST_LIMIT=512")
    (gxc: "benchmarks/cold-handoff-test" "-cc-options" "-D___SINGLE_HOST_LIMIT=512")
    (gxc: "benchmarks/dense-repair-test" "-cc-options" "-D___SINGLE_HOST_LIMIT=512")
    (gxc: "benchmarks/ordered-scc-study" "-cc-options" "-D___SINGLE_HOST_LIMIT=512")
    (gxc: "benchmarks/scc-test" "-cc-options" "-D___SINGLE_HOST_LIMIT=512")))

(def (main . options)
  (make-project-build +build-spec+ [prefix: "clan/poo" parallelize: #f] options))
