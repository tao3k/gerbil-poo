;;; Small control-plane primitives owned by gerbil-poo.

(import
  (only-in :std/error deferror-class defraise/context contract-violation-error?)
  (only-in :std/func rcompose))

(export #t)

(defalias λ lambda)
(defrule (lambda-match clauses ...) (match <> clauses ...))
(defalias λ-match lambda-match)
(defrule (ignore-errors body ...) (with-catch false (lambda () body ...)))
(defrule (awhen (id test) body ...) (let (id test) (when id body ...)))
(defrule (until test body ...) (let loop () (unless test body ... (loop))))
(defrule (hash (key value) ...) (list->hash-table [(cons key value) ...]))

(defsyntax (nest stx)
  (syntax-case stx ()
    ((_ outer ... inner)
     (foldr (lambda (outer-form inner-form)
              (with-syntax (((o ...) outer-form) (i inner-form))
                #'(o ... i)))
            #'inner
            #'(outer ...)))))

(defsyntax (left-to-right stx)
  (syntax-case stx ()
    ((_ fun arg ...)
     (with-syntax (((tmp ...) (gentemps #'(arg ...))))
       #'(let* ((tmp arg) ...) (fun tmp ...))))))

(deferror-class Undefined ())
(defraise/context (raise-undefined where irritants)
  (Undefined "undefined" irritants: irritants))
(def (undefined . args) (raise-undefined undefined args))

(deferror-class Invalid ())
(defraise/context (raise-invalid where irritants)
  (Invalid "invalid" irritants: irritants))
(def (invalid . args) (raise-invalid invalid args))

(def (looking-for value test: (test : :procedure := equal?) key: (key : :procedure := identity)) => :procedure
  (λ (x) (test value (key x))))
(def (comparing-key test: (test : :procedure := equal?) key: (key : :procedure := identity)) => :procedure
  (λ (x y) (test (key x) (key y))))

;; Gerbil draws a random hash seed when given #f. The checked component build
;; binds 0 for its private preparation tables, so those allocations do not
;; advance the application's random source. Callback boundaries restore #f.
(defvalues (%graph-table-seed %with-graph-table-seeds %with-application-table-seeds)
  (let (seed (make-parameter #f))
    (values (lambda () (seed))
      (lambda (action) (parameterize ((seed 0)) (action)))
      (lambda (action) (if (seed) (parameterize ((seed #f)) (action)) (action))))))

;; A stored symbol hash is stable even when a caller changes the string
;; supplied to an uninterned symbol. Resolve collisions by exact identity.
(def (%compare-symbol-identity (left : :symbol) (right : :symbol)) => :fixnum
  (if (eq? left right) 0
    (let ((hl (symbol-hash left))
          (hr (symbol-hash right)))
      (cond
        ((fx< hl hr) -1)
        ((fx> hl hr) 1)
        (else
         (let ((sl (object->serial-number left))
               (sr (object->serial-number right)))
           (if (< sl sr) -1 (if (> sl sr) 1 0))))))))

(defrules let-id-rule ()
  ((_ ((id val) ...) body ...)
   (let-syntax ((id (identifier-rules () ((_ . a) (val . a)) (_ val))) ...)
     body ...))
  ((_ (id val) body ...)
   (let-id-rule ((id val)) body ...)))

(defrule (defonce (id) body)
  (def id (let ((promise (delay body))) (lambda () (force promise)))))

(defrules modify! ()
  ((_ x f) (set! x (f x)))
  ((_ x f1 fs ...) (set! x ((rcompose f1 fs ...) x)))
  ((_ x) (void)))

(def (number-comparer (x : :real) (y : :real)) => :fixnum
  (if (and (fixnum? x) (fixnum? y))
    (if (fx< x y) -1 (if (fx> x y) 1 0))
    (if (= x y) 0 (if (< x y) -1 1))))

;; Preserve the caller's POO refusal policy while using Gerbil's core guard.
;; The predicate runs once outside translation; only the local using failure is
;; translated. User predicate/body errors retain their original exception object.
(def (require-value value (predicate : :procedure) (refuse : :procedure))
  (let (accepted (predicate value))
    (try
      (using (value :~ (lambda (_) accepted)) value)
      (catch (cause)
        (if (contract-violation-error? cause) (refuse) (raise cause))))))
