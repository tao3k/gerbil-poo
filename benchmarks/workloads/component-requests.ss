;;; Competing staged services share an authoritative component publication.
(import ../../object
        ../../mop
        ../../brace
        ../../mop/lens-laws
        (prefix-in ../../graph/component/publication publication.)
        (runtime: :clan/poo/graph/construction)
        (prefix-in (only-in ../../graph/construction Builder.) cache.)
        (runtime: :clan/poo/benchmarks/workloads/component-membership)
        (prefix-in (only-in ./component-membership publish) initial.)
        (prefix-in ./component-rounds service.))

(export start stage policies build-group value submit-current!)
;; Both services have independent current approval metadata.
(def (policies) [(.o (allowed #t) (limit 30)) (.o (allowed #t) (limit 30))])
;; Existing complete source equations and lawful fixed lenses close every SCC.
(def build-group service.build-group)
;; Observations resolve the current SCC receipt, never the staged predecessor.
(def value service.value)
;; Begin from an actual approved compact graph, refusing an invalid initial source.
(def (start approvals domain: (domain (publication.approval-domain)))
  (defvalues (initial failure) (initial.publish #f (service.source 3 4) (car approvals) (.cc cache.Builder.)))
  (when failure (raise failure))
  (unless ((service.admit approvals) #f initial) (error "initial joint component approval refused"))
  (publication.publication initial domain: domain))
;; Stage work without executing constructors. Additional admission composes with
;; BOTH current service decisions on the exact candidate; it may model a competing
;; coordinator request for deterministic interleaving controls. Pure callbacks are
;; the production discipline; coordinator effects are explicit test scheduling.
(def (stage owner phase inputs approvals builder extra-admit: (extra-admit (lambda (_ __) #t)))
  (publication.stage owner (service.contributions phase inputs) build-group
    (lambda (old candidate) (and ((service.admit approvals) old candidate) (extra-admit old candidate)))
    guards: [(lens-check (.lens) approvals sources: approvals)] builder: builder))

;; Explicitly restage from the current publication and policy revisions once,
;; then submit. The caller chooses the current topology's phase; this convenience
;; never retries stale contributions or reuses a denied candidate automatically.
(def (submit-current! owner phase inputs approvals builder)
  (publication.submit! owner (stage owner phase inputs approvals builder)))
