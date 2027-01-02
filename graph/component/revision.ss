;;; Joint component membership edits before SCC discovery and whole publication.
(import ../../object ../../mop/prototype
        ../feedback (prefix-in ../construction cache.)
        (prefix-in (only-in ../../fun Observation.) fun.))

(export Fragment. fragment reconfigure revision-action)
;; Service contributions use ordinary POO descriptors; code/base remain separate
;; namespaces, and cross-fragment references are checked only on the final graph.
(define-type (Fragment. @ [] added removed codes bases))
(instantiate-object! Fragment.)
;; Describe one immutable contribution. Membership lists declare actual additions
;; and removals, not an alternate support view or an implicit replacement policy.
;; Materialize all immutable slots eagerly so shared fragments remain read-only
;; under concurrent SMP staging across coordinators.
(def (fragment added removed codes (bases []))
  (let (part (.cc Fragment. added: added removed: removed codes: codes bases: bases))
    (instantiate-object! part)
    (.@ part added) (.@ part removed) (.@ part codes) (.@ part bases)
    part))
(defalias reconfigure reconfigure-components)

;; Stage against the exact approved publication. FUN Reader bind threads that same
;; input through validation and joint revision. A later equal-valued publication
;; is still a different snapshot: stale requests refuse before preparation,
;; builders or approval. The expected object stays live in this lexical closure.
(def (revision-action expected fragments build admit guards: (guards []) builder: (builder (.cc cache.Builder.)))
  (unless (graph-cache? expected) (error "expected published component snapshot required"))
  (.call fun.Observation. .bind identity (lambda (current)
    (unless (eq? current expected) (error "stale component revision snapshot"))
    (feedback-component-revision-action fragments build admit
      guards: guards builder: builder))))
