;;; Controlled cyclic component equations on one comparable wider raw carrier.
(import (only-in ../../support/base %with-application-table-seeds) ../../object ../../mop/prototype ../../mop/lens-laws ../../mop/generalized-declaration ../../mop/generalized-closure
        (prefix-in (only-in ../../fun Observation.) fun.))

(export feedback-closure-action publish-feedback feedback-equation-failure? feedback-equation-failure-name
        feedback-revision-action publish-feedback-revision
        feedback-approval-failure? feedback-approval-failure-kind)
;; A whole assembled fixed point may hide cancelling overlapping contributions.
;; Preserve the declared name of a component whose independent equation refuses.
(defstruct feedback-equation-failure (name) final: #t)
;; Validate complete component equations against the SAME cooked final self and
;; original base, never re-elaborating singleton declaration streams. Lens checks
;; include actual replacements; whole raw equality cannot certify arbitrary laws.
(def (check-feedback-equations prepared base closed)
  (def raw (closed-raw closed))
  (def self (lambda () (closed-interface closed)))
  (for-each (lambda (name part)
    (def focus (.@ part focus))
    (def get (.@ focus .get)) (def put (.@ focus .set))
    (def produced ((.@ part .compile) self (lambda () base)))
    (check-lens-laws focus [base raw] [(get base) (get raw) (get produced)])
    (unless (equal? produced (put (get raw) base))
      (raise (make-feedback-equation-failure name))))
    (fragment-names prepared) (fragment-descriptors prepared)))
;; Gerbil FUN Reader closes one whole feedback state using the existing bounded
;; raw search, then checks EVERY component residual before exposing its receipt.
;; Each fragment denotes a complete component equation; intentional same-focus
;; incremental method contributions belong INSIDE one component or its cooking.
;; Pure callbacks/immutable raw data and explicit registered sources are premises.
(def (feedback-closure-action prepared base budget checks: (checks [])) => :procedure
  (lambda (seed)
    (with-fragment-sources prepared (lambda ()
      (def automatic (%with-application-table-seeds (lambda () (map (lambda (part)
        (def focus (.@ part focus))
        (lens-check focus [((.@ focus .get) base)])) (fragment-descriptors prepared)))))
      (def all (append automatic checks))
      (with-lens-checks all (lambda ()
        ((.call fun.Observation. .map (lambda (closed)
          (%with-application-table-seeds (lambda () (check-feedback-equations prepared base closed)))
          closed)
          (closure-action prepared base budget checks: all)) seed)))))))
;; Only a completely closed and residual-checked receipt replaces publication.
;; Budget/lens/source errors keep their original types; residual errors name the
;; component. Cooking may have run in the staged local search; effects do not roll back.
(def (publish-feedback old prepared base seed budget checks: (checks []))
  (try (values ((feedback-closure-action prepared base budget checks: checks) seed) #f)
    (catch (failure) (values old failure))))

;; Approval refusal carries no speculative raw/cooked candidate. Non-Boolean
;; results are distinct from an actual Boolean refusal; neither authorizes publication.
(defstruct feedback-approval-failure ((kind :- :symbol)) final: #t)
;; Reader input is the old receipt (or #f initially). Its immutable raw is only a
;; search seed: every revised fixed point/residual and joint approval runs afresh.
;; Register approval dependencies in the preparation or supplied lens-check sources.
;; All such sources remain guarded until approval has consumed the exact candidate.
(def (feedback-revision-action prepared base budget admit checks: (checks [])) => :procedure
  (unless (procedure? admit) (error "joint feedback admission procedure required"))
  (lambda (old)
    (unless (or (not old) (closed-fragments? old)) (error "old feedback receipt or #f required"))
    (with-fragment-sources prepared (lambda () (with-lens-checks checks (lambda ()
      ((.call fun.Observation. .map (lambda (candidate)
        (def accepted (admit old candidate))
        (unless (eq? accepted #t)
          (raise (make-feedback-approval-failure (if (boolean? accepted) 'refused 'non-boolean))))
        candidate)
        (feedback-closure-action prepared base budget checks: checks))
        (if old (closed-raw old) base))))))))
;; Publish the exact new receipt only after closure, every component residual and
;; current joint approval. Any failure retains the exact old receipt and exception.
;; Supported source writes refuse before mutation; external I/O is not rolled back.
(def (publish-feedback-revision old prepared base budget admit checks: (checks []))
  (try (values ((feedback-revision-action prepared base budget admit checks: checks) old) #f)
    (catch (failure) (values old failure))))
