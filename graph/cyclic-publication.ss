;;; CyclicPublication: finite least closure followed by staged value publication.
;;; Procedure services and checked typed multimethods share one publication.
(import :std/iter ./closure (prefix-in ../mop/contract-family contract-family.) (prefix-in ../mop/generic-family generic-family.) (prefix-in ../mop/methods/extension dispatch-extension.)
        (prefix-in ../mop/declarative-metadata declarative-metadata.))

(export prepare publish finish stage-from version?
        version-contract-family version-contract version-contract-invoker version-family version-admission-source same-service? version-view version-facts version-cache version-source version-service invoke probe
        failure? failure-stage failure-cause)
(defstruct version (plan result view services invokers contracts contract-builder readmit admission-source) final: #t)
(defstruct failure ((stage :- :symbol) cause) final: #t)

(def (version-facts (current : version))
  (closure->list current.result))

(def (version-family (current : version))
  (and (generic-family.family? current.services) current.services))
(def (service-ref services key)
  (if (generic-family.family? services) (generic-family.family-ref services key) (hash-ref services key)))
(def (service-has? services key) => :boolean
  (if (if (generic-family.family? services) (generic-family.family-has? services key) (hash-key? services key))
    #t #f))
(def (version-service (current : version) service) (service-ref current.services service))
(def (version-contract-family current)
  (and current (contract-family.family? (version-contracts current)) (version-contracts current)))
(def (version-contract (current : version) key)
  (if (contract-family.family? current.contracts)
    (contract-family.family-ref current.contracts key) (hash-get current.contracts key)))
(def (version-contract-invoker (current : version) key)
  (if (contract-family.family? current.invokers)
    (contract-family.family-invoker current.invokers key) (hash-get current.invokers key)))
(def (same-service? old (candidate : version) key) => :boolean
  (if (and old (service-has? (version-services old) key) (service-has? candidate.services key)
           (eq? (version-service old key) (version-service candidate key))
           (eq? (version-contract old key) (version-contract candidate key)))
    #t #f))
(def (with-services (current :- version) services) => version
  (make-version current.plan current.result current.view services
    current.invokers current.contracts current.contract-builder current.readmit current.admission-source))
(def (invoke-source (current :- version) service (arguments :- :list))
  (def implementation (version-service current service))
  (cond
    ((version-family current)
     (defvalues (result next) (apply generic-family.invoke (version-family current) service arguments))
     (values result (if (eq? next (version-family current)) current (with-services current next))))
    ((dispatch-extension.certificate? implementation)
     (defvalues (result checked) (apply dispatch-extension.invoke implementation arguments))
     (if (eq? checked implementation) (values result current)
       (let (services (hash-copy current.services))
         (hash-put! services service checked)
         (values result (with-services current services)))))
    (else (values (apply implementation arguments) current))))

(def (contract-execute key (args :- :list) (current :- version)) (invoke-source current key args))
(def (invoke-checked (current :- version) service . arguments)
  (def checked (version-contract-invoker current service))
  (if checked
    (checked arguments current)
    (invoke-source current service arguments)))

(def (probe (current : version) service . arguments)
  (defvalues (result _) (apply invoke-checked current service arguments))
  result)
(def (admit! (admit :- :procedure) (candidate :- version))
  (def accepted (admit candidate))
  (unless (and (boolean? accepted) accepted) (error "publication candidate refused")))

(def (invoke (current : version) service . arguments)
  (defvalues (result candidate) (apply invoke-checked current service arguments))
  ;; Admission observes this exact cache successor. Probes inside admission use
  ;; probe, which checks contracts without recursively admitting another version.
  (when current.readmit
    (try
      (admit! current.readmit candidate)
      (catch (cause) (raise (make-failure 'admission cause)))))
  (values result candidate))

(def (prepare-bindings declarations (valid? :- :procedure) (label :- :symbol) (adapt (lambda (_ value) value)))
  (unless (list? declarations) (error "expected metadata association list" label))
  (def table (make-hash-table-eq))
  (for (entry declarations)
    (match entry
      ([name . value]
       (unless (and (symbol? name) (valid? name value)) (error "invalid metadata binding" label name))
       (when (hash-key? table name) (error "duplicate metadata binding" label name))
       (hash-put! table name (adapt name value)))
      (else (error "invalid metadata declaration" label entry))))
  table)
(def (prepare-contract-bindings declarations services)
  (def invokers (make-hash-table-eq))
  (def contracts
    (prepare-bindings declarations
      (lambda (name value) (and (service-has? services name) (declarative-metadata.contract? value))) 'contracts
      (lambda (name contract)
        (hash-put! invokers name
          (declarative-metadata.wrap contract (lambda (args current) (invoke-source current name args))))
        contract)))
  (values contracts invokers))
(def (prepare-contracts declarations services)
  (if (contract-family.family? declarations)
    (begin
      ;; Revalidate support on every publication, even an entirely retained family.
      (for (key (contract-family.family-keys declarations))
        (unless (service-has? services key) (error "contract without service" key)))
      (values declarations declarations))
    (prepare-contract-bindings declarations services)))
(def (no-contracts _) => :null [])
(def (prepare-services (methods :- :procedure) view)
  (def bindings (methods view))
  (if (generic-family.family? bindings) bindings
    (prepare-bindings bindings
      (lambda (_ value) (or (procedure? value) (dispatch-extension.certificate? value))) 'services)))

;; Callbacks must be pure with respect to already published values. External
;; callback side effects are outside this value-publication/rollback contract.
(defalias version-source version-plan)
(defalias version-cache version-result)
(def (finish old source materialized cook methods admit contracts-builder readmit (admission-source #f) (contract-refresh #f))
  (def phase 'cooking)
  (try
    (def view (cook materialized))
    (set! phase 'services)
    (def services (prepare-services methods view))
    (set! phase 'metadata)
    (def declarations (if contract-refresh (contract-refresh view contract-execute (cut service-has? services <>)) (contracts-builder view)))
    (defvalues (contracts invokers) (prepare-contracts declarations services))
    (def candidate (make-version source materialized view services invokers contracts contracts-builder readmit admission-source))
    (set! phase 'admission)
    (admit! admit candidate)
    (values candidate #f)
    (catch (cause) (values old (make-failure phase cause)))))
(def (stage-from old construct cook methods admit contracts-builder readmit (admission-source #f) (contract-refresh #f))
  (try
    (defvalues (source materialized) (construct))
    (finish old source materialized cook methods admit contracts-builder readmit admission-source contract-refresh)
    (catch (cause) (values old (make-failure 'construction cause)))))
(def (stage old equations cook methods admit retain? contracts-builder readmit)
  (def phase 'construction)
  (try
    (def plan (if (and old retain?) (reconfigure-closure (version-plan old) equations)
                  (compile-closure equations 'cold)))
    (set! phase 'closure)
    (def facts (solve-closure plan))
    (finish old plan facts cook methods admit contracts-builder readmit)
    (catch (cause) (values old (make-failure phase cause)))))

(def (prepare equations cook methods admit (contracts-builder no-contracts) (readmit #f))
  (stage #f equations cook methods admit #f contracts-builder readmit))
(def (publish old equations cook methods admit (retain? #t) (contracts-builder (version-contract-builder old)) (readmit (version-readmit old)))
  (unless (version? old) (error "expected previous cyclic publication version"))
  (stage old equations cook methods admit retain? contracts-builder readmit))
