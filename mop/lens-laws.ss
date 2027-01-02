;;; Executable finite-domain get-put, put-get and put-put controls for Gerbil lenses.
(import :std/iter
        (only-in :std/list/list append-map)
        ../object ./prototype
        (only-in ../types/class-validation required-slots?))

(export check-lens-laws lens-check lens-check? lens-check-focus run-lens-check with-lens-checks
        lens-law-failure? lens-law-failure-law %watch-lens-sources)

;; Component construction may reuse a focus whose callbacks are already stored.
(def (%prepared-vector-lens? focus) => :boolean
  (if (required-slots? focus stored: (.get procedure?) (.set procedure?)) #t #f))

;; A failed law retains its precise name; it is not a universal proof certificate.
(defstruct lens-law-failure ((law :- :symbol)) final: #t)
;; A finite check uses actual immutable carrier values and structural equality.
;; It establishes only these supplied points, not laws for every Scheme value.
(def (check-lens-laws focus states values) => :boolean
  (unless (and (object? focus) (list? states) (list? values)
               (procedure? (.@ focus .get)) (procedure? (.@ focus .set)))
    (error "native lens and finite law domains required"))
  (using ((focus :- object) (states :- :list) (values :- :list))
    (def get (.@ focus .get)) (def put (.@ focus .set))
    (for (state states)
      (unless (equal? (put (get state) state) state) (raise (make-lens-law-failure 'get-put)))
      (for (value values)
        (unless (equal? (get (put value state)) value) (raise (make-lens-law-failure 'put-get)))
        (for (next values)
          (unless (equal? (put next (put value state)) (put next state))
            (raise (make-lens-law-failure 'put-put))))))
    #t))
;; The constructor captures one immutable lens revision for repeatable checking.
;; Mutable components hidden inside composed-lens closures need explicit sources.
(defstruct law-check ((focus :- object) (values :- :list) (sources :- :list) (versions :- :list)) final: #t)
;; Recognize only finite operational check descriptors made by this module.
(defalias lens-check? law-check?)
;; Inspect the captured lens for focused computation; dependency/version storage
;; stays private and every use must remain inside with-lens-checks.
(defalias lens-check-focus law-check-focus)
;; Register the Gerbil lens plus explicit dependencies; domain points are immutable
;; caller inputs. Empty value domains cannot exercise either put law and refuse.
(def (lens-check focus values sources: (sources [])) => law-check
  (unless (and (object? focus) (list? values) (pair? values) (list? sources) (andmap object? sources))
    (error "lens check needs a nonempty focus domain and source objects"))
  (using ((focus :- object) (values :- :list) (sources :- :list))
    (def all (cons focus (list-copy sources)))
    (for-each instantiate-object! all)
    (make-law-check focus values all (map object-revision all))))
;; Refuse changed metadata and supported writes while checking actual states.
;; Include actual computed replacement values in addition to the captured domain;
;; dynamic coverage still does not prove universal laws or callback termination.
(def (lens-check-current? check) => :boolean
  (if (and (lens-check? check)
           (using (check :- law-check)
             (%object-revisions-current? (law-check-sources check) (law-check-versions check))))
    #t #f))
(def (run-lens-check check states extra-values: (extra-values []))
  (unless (lens-check-current? check)
    (error "stale or invalid lens check"))
  (using (check :- law-check)
    (parameterize ((active-object-constructions (append (law-check-sources check) (active-object-constructions))))
      (check-lens-laws (law-check-focus check) states (append (law-check-values check) extra-values)))))
;; Protect all check dependencies through a complete staged operation, including
;; raw steps and cooking between checks. This prevents a callback changing a lens
;; after admission and before the next check; supported writes refuse pre-mutation.
(def (with-lens-checks checks (action : :procedure))
  (unless (and (list? checks) (andmap lens-check-current? checks))
    (error "stale or invalid lens checks"))
  (using (checks :- :list)
    (parameterize ((active-object-constructions
        (append (append-map law-check-sources checks) (active-object-constructions))))
      (action))))
(def (%watch-lens-sources (checks : :list) (witness : object)) => :boolean
  (for (check checks)
    (for-each (cut depend-on-object! witness <>) (law-check-sources check)))
  (if (andmap lens-check-current? checks) #t #f))
