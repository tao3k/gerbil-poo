;;; Finite Computation expressions; transforms receive child values only.
(import ../object (only-in ../mop/prototype define-type) ../support/option)

(export Computation. pure need read inspect deny failure map both choose
        make-success success? success-value error? error-kind error-key error-cause)
(defstruct success (value) final: #t)
(defstruct error ((kind :- :symbol) key cause) final: #t)
(def (bind result (next :- :procedure)) (if (success? result) (next (success-value result)) result))
(def (source (thunk :- :procedure)) (try (make-success (thunk)) (catch (cause) (make-error 'source #f cause))))
(define-type (Computation. @ [] reads .evaluate))
(instantiate-object! Computation.)
(def computation-constructor-revision (object-revision Computation.))
(def (%computation-constructor-current?) => :boolean
  (if (= (object-revision Computation.) computation-constructor-revision) #t #f))
;; Materialize immutable computation nodes eagerly so shared graphs/recipes are
;; read-only under concurrent SMP evaluation without lazy slot-cache races.
(def (cook-computation! c)
  (instantiate-object! c)
  (.@ c reads)
  (.@ c .evaluate)
  c)
(def (pure value) (cook-computation! (.cc Computation. reads: [] .evaluate: (lambda (_) (make-success value)))))
(def (failure message) (cook-computation! (.cc Computation. reads: [] .evaluate: (lambda (_) (make-error 'source #f message)))))
(def (need key transform)
  (cook-computation!
    (.cc Computation. reads: (list key)
      .evaluate: (lambda (provider)
        (def found (provider key))
        (if (some? found) (bind (some-value found) (lambda (value) (source (cut transform value))))
          (make-error 'missing key #f))))))
(def (read key observe)
  (cook-computation! (.cc Computation. reads: (list key) .evaluate: (lambda (provider) (source (cut observe (provider key)))))))
(def (inspect key observe)
  (cook-computation! (.cc Computation. reads: (list key) .evaluate: (lambda (provider) (source (cut observe (some? (provider key))))))))
(def (deny key value)
  (cook-computation!
    (.cc Computation. reads: (list key)
      .evaluate: (lambda (provider) (if (some? (provider key)) (make-error 'introduced key #f) (make-success value))))))
(def (map child transform)
  (cook-computation!
    (.cc Computation. reads: (.@ child reads)
      .evaluate: (lambda (provider)
        (bind (.call child .evaluate provider) (lambda (value) (source (cut transform value))))))))
(def (both left right combine)
  (cook-computation!
    (.cc Computation. reads: (append (.@ left reads) (.@ right reads))
      .evaluate: (lambda (provider)
        (bind (.call left .evaluate provider)
          (lambda (l) (bind (.call right .evaluate provider) (lambda (r) (source (cut combine l r))))))))))
(def (choose guard condition yes no)
  (cook-computation!
    (.cc Computation. reads: (append (.@ guard reads) (.@ yes reads) (.@ no reads))
      .evaluate: (lambda (provider)
        (bind (.call guard .evaluate provider)
          (lambda (value) (bind (source (cut condition value))
            (lambda (selected)
              (if (boolean? selected) (.call (if selected yes no) .evaluate provider)
                (make-error 'source #f "non-Boolean condition"))))))))))
