;;; Option values used by the persistent table interfaces.

(export #t)

(defstruct some (value) transparent: #t final: #t)

(def (option-ref x)
  (match x ((some value) value) (else (error "no value" x))))
(def (option-get/default x (default : :procedure := false))
  (match x ((some value) value) (else (default))))
(def (map/option (f : :procedure) x)
  (match x ((some value) (some (f value))) (else x)))
