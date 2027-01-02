;;; Continuing cross-service revisions, independent of supervision policy.
(import ../../object
        ../../mop
        ../../brace
        (prefix-in ./joint-topology service.)
        (prefix-in ./joint-receipts receipts.)
        (prefix-in ./joint-workers workers.)
        (runtime: :clan/poo/graph/construction)
        (prefix-in (only-in ../../graph/construction Builder.) cache.))

(export coordinate-revisions observation observation? make-observation
        observation-receipt observation-snapshot observation-failure)
;; Never reconstruct the independent shared dependency while revising SCCs.
(def builder
  (let (b (.cc cache.Builder. allow: (lambda (key) (not (eq? key 'stable)))))
    (instantiate-object! b) (.@ b allow) (.@ b .run) b))
;; Preserve receipt identity, whole snapshots and explicit refusal reasons.
(defstruct observation (receipt snapshot failure) final: #t)
;; Every coordinator owns its own installation scope and counter/receive channel.
;; It retains a late worker across concurrent next-round construction and retry.
;; A ready checkpoint accepts 'install; any other reply is an explicit failure
;; raised inside this coordinator, exercising its ordinary scoped cleanup path.
(def (coordinate-revisions owner exchange)
  (workers.call-with-installations owner (lambda (start receive)
    (let loop ((old-go #f) (old-receipt #f))
      (def command (exchange '(next)))
      (def changes (map (lambda (key) (cons key (.cc service.Change. phase: (car command)))) '(a b)))
      (def bad (car (receipts.approve-revisions owner [changes] (cadr command) builder)))
      (def bad-go (start bad))
      (exchange (list 'approved bad))
      (bad-go) (def refused (receive))
      (def fresh-policy (exchange (list 'refused refused)))
      ;; Both coordinators explicitly capture CURRENT sources again after refusal.
      (def fresh (receipts.approve-revisions owner [changes changes] fresh-policy builder))
      (def primary-go (start (car fresh))) (def later-go (start (cadr fresh)))
      (def release (exchange (list 'ready (car fresh))))
      (unless (eq? release 'install) (raise release))
      (when old-go (old-go)) (primary-go)
      (def results (if old-go [(receive) (receive)] [(receive)]))
      (def decision (exchange (list 'published (car fresh) old-receipt results)))
      (if (eq? decision 'finish)
        (begin (later-go) (exchange (list 'drained (receive))) (void))
        (loop later-go (cadr fresh))))) report: make-observation))
