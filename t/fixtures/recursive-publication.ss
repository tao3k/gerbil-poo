;;; Several entry points share one graph and keep their own effect contexts.
(import ../../object
        (runtime: :clan/poo/recursive/validation)
        (prefix-in (only-in ../../recursive/validation closed-ref) graph.)
        (runtime: :clan/poo/t/fixtures/recursive-topology)
        (prefix-in (only-in ./recursive-topology publish-action) service.))

(export entry-action)

;; Bind a per-entry context and invocation to existing whole-value refinement and
;; exact evidence. FUN Readers still receive the actual checked current root.
(def (entry-action expected targets providers chosen invocation context)
  (lambda (current)
    ((service.publish-action current expected targets providers chosen invocation context)
      (.o report: (graph.closed-ref current 'report)))))

