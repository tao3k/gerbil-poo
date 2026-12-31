;;; -*- Gerbil -*-
;;; Build scripts share the standard compiler's pending-job cleanup and root srcdir resolution.
(import (only-in :gerbil/compiler execute-pending-compile-jobs!)
        (only-in :std/make make make-clean)
        (only-in :std/source this-source-file))

(export call-with-build-jobs
        project-root-directory
        make-project-build)

;; Project root derived from this support module's own location, without
;; relying on unhygienic `this-source-file` shadowing in `defbuild-script`.
(def project-root-directory
  (path-normalize (path-expand ".." (path-directory (this-source-file)))))

;; Standard make owns normal completion. On refusal, join its existing jobs and
;; retain the original exception, including a distinct cleanup refusal.
(def (call-with-build-jobs (thunk : :procedure))
  (try (thunk)
    (catch (cause)
      (with-catch (lambda (cleanup)
        (unless (eq? cause cleanup) (error "compiler failure and job drain failure" cause cleanup)))
        execute-pending-compile-jobs!)
      (raise cause))))

(def (parse-build-options (opts : :list)) => :list
  (let loop ((rest opts) (options []))
    (match rest
      ([] options)
      (["--release" . rest]   (loop rest (cons* build-release: #t options)))
      (["--optimized" . rest] (loop rest (cons* build-optimized: #t options)))
      (["--debug" . rest]     (loop rest (cons* debug: #t options)))
      (else (error "Unexpected build option" rest)))))

;; Run a root-anchored package build script supporting the standard
;; `meta`, `spec`, `compile`, and `clean` subcommands.
(def (make-project-build (build-spec : :list) (keys : :list := []) (args : :list := []))
  (def (run-build options)
    (call-with-build-jobs
      (lambda ()
        (apply make build-spec srcdir: project-root-directory (append options keys)))))
  (def (run-clean)
    (call-with-build-jobs
      (lambda ()
        (apply make-clean build-spec srcdir: project-root-directory keys))))
  (match args
    (["meta"]           (write '("spec" "compile" "clean")) (newline))
    (["spec"]           (pretty-print build-spec))
    (["compile" . opts] (run-build (parse-build-options opts)))
    (["clean"]          (run-clean))
    ([]                 (run-build []))))
