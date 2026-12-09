;;; Typeclasses for Functional Programming

(export (except-out #t pure-observation bind-observation map-observation))

(import
  :std/error :std/iter
  (only-in :std/func compose)
  (only-in :std/list/list acons)
  ./support/option
  ./object ./mop/prototype ./brace ./number ./type ./io)

(define-type (Category. @ Type. ;; The Category is identified to the type of its objects/nodes/states/points
  ;; @ : Type ;; objects of the category, points of the space, states of the computation…
  Arrow ;; : Type ;; (homo)morphisms of the category, transformations, state transitions with effects…
  domain ;; : @ <- Arrow ;; start node of an arrow
  codomain ;; : @ <- Arrow ;; end node of an arrow
  compose ;; : Arrow <- Arrow Arrow ;; given arrows A<-B and B<-C, return an arrow A<-C
  ;; logical constraint: associativity law for compose
  identity ;; : Arrow <- @ ;; given a node A, an identity node A<-A
  ;; left- and right- identity laws for compose
  ;; also equality predicate and laws for that?
  ))

(define-type (Functor. @ Type.
  Domain Codomain ;; functor C<-D from D to C
  .ap ;; : Codomain <- Domain
  .map)) ;; : Codomain.Arrow <- Domain.Arrow

(define-type (ParametricFunctor. @ [Functor.] ;; BlindParametric
  .tap ;; : Type <- Type ;; computes the Codomain from the Domain
  .ap ;; : (forall a (Fun (.tap a) <- a)) ;; the code does NOT depend on the input type!
  .map)) ;; : (forall a b (Fun Fun (.tap a) <- (.tap b)) (Fun a <- b))) ;; the code does NOT depend on the input type!

;; Concrete function functors use the same tupled map(transform, value) protocol
;; as Wrapper. and Observation.; bind still returns all values of its callback.
(define-type (Identity @ ParametricFunctor.) ;; also a monad
  .tap: identity
  .ap: identity
  .map: (lambda (transform value) (transform value))
  .unap: identity ;; this functor also has an inverse, itself
  .Log: Unit
  .bind: (lambda (x f) (f x)))

(define-type (methods.io<-wrap @ [] T .wrap .unwrap)
  .marshal: (lambda (v port) (marshal T (.unwrap v) port))
  .unmarshal: (lambda (port) (.wrap (unmarshal T port)))
  .bytes<-: (lambda (v) (bytes<- T (.unwrap v)))
  .<-bytes: (lambda (b) (.wrap (<-bytes T b)))
  .json<-: (lambda (v) (json<- T (.unwrap v)))
  .<-json: (lambda (b) (.wrap (<-json T b))))

(define-type (Wrapper. @ []
       .ap ;; : (Wrap t) <- t
       .unap) ;; : t <- (Wrap t)
  .bind: (lambda (x f) (f (.unap x))) ;; : (Wrap t) <- (Wrap u) ((Wrap t) <- u)
  .map: (lambda (f x) (.ap (f (.unap x))))) ;; : (Wrap t) <- (t <- u) (Wrap u)

(define-type (Wrap. @ [methods.io<-wrap Type.] ;; type of wrapped item
       T ;; : Type. ;; unwrapped
       Wrapper ;; : Functor. ;; @ = (Wrapper T)
       .wrap?) ;; : Bool <- Any
  .element?: (lambda (x) (and (.wrap? x) (.call T .element? (.unwrap x))))
  ;; Keep outer admission before callbacks, normalize once through the underlying
  ;; Type, and re-admit the final carrier. Unchanged payloads retain their wrapper
  ;; identity; changed Functions retain their checked invocation wrapper.
  .validate: (lambda (value)
    (unless (.element? value) (raise-type-error (TV Type @) value))
    (def original (.unwrap value))
    (def checked (validate T original))
    (def result (if (eq? checked original) value (.wrap checked)))
    (unless (.element? result) (raise-type-error (TV Type @) result))
    result)
  .wrap: (.@ Wrapper .ap)
  .unwrap: (.@ Wrapper .unap)
  .bind/wrap: (.@ Wrapper .bind)
  .map/wrap: (.@ Wrapper .map))

;; Identity adds no carrier layer. Underlying T still owns value admission and
;; normalization; inherited methods.io<-wrap already supplies all codec forwarding.
(define-type (IdWrap @ Wrap. T)
  Wrapper: Identity
  .wrap?: (lambda (_) #t))

;; Dependent variant of Functor, taking explicit type parameters at runtime
(define-type (Functor^. @ []
  .tap ;; : Type <- Type
  .ap^ ;; :  (Fun (@ a) <- (forall a <: Type) a)
  .map^)) ;; : (Fun (@ a) <- (forall a <: Type) (forall b <: Type) (Fun a <- b) (@ b))

(define-type (Wrap^. @ [methods.io<-wrap]
       T ;; : Type.
       Wrapper^) ;; : Functor^.
  .wrap: (cut .call Wrapper^ .ap^ T <>) ;; : @ <- T
  .unwrap: (cut .call Wrapper^ .unap^ T <>)) ;; : T <- @

;; Reader/FUN introduction keeps one seed shared by all composed observations.
(def (pure-observation value) => :procedure (lambda (_) value))
;; Reader bind runs the next observation with the same seed; host errors stop it.
(def (bind-observation (action : :procedure) (next : :procedure)) => :procedure
  (lambda (seed) ((next (action seed)) seed)))
;; Reader map is ordinary composition: capture once and allocate NO per-call
;; pure Reader. It still invokes action exactly once before transform; errors stop.
(def (map-observation (transform : :procedure) (action : :procedure)) (compose transform action))
;; FUN protocol for observations; no invented I/O interpreter or global state.
(define-type (Observation. @ ParametricFunctor.)
  .ap: pure-observation .bind: bind-observation .map: map-observation)
