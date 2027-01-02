;;; -*- Gerbil -*-
;;; First-class MOP MethodCombination hierarchy, declarative multi-group combinations,
;;; pure monadic method combinations (LTUO Ch. 9 §MC), and revision-verified prepared caching.
(import :std/iter
        :std/interface
        (only-in :std/list/list foldr append-map)
        (only-in :gerbil/runtime/interface interface-instance-object)
        ../../object
        (only-in ../prototype define-type Type. element? validate)
        ../../support/option
        (prefix-in ./combination comb.))

(export (interface-out PooMethodCombination)
        poo-method-combination-of
        MethodCombination MethodCombination. method-combination?
        make-cached-combiner combiner-of
        StandardCombination. standard-method-combination
        SimpleCombination. simple-method-combination
        ForwardingCombination. forwarding-method-combination
        InnerCombination. inner-method-combination
        SimulaCombination. simula-method-combination
        QualifierGroup QualifierGroup. qualifier-group qualifier-group?
        QualifiedCombination. qualified-method-combination
        partition-qualified group-methods chain-methods sequence-methods bracket-methods
        layered-standard-combination simula-qualified-combination
        Monad Monad. monad?
        IdentityMonad. OptionMonad. ResultMonad. StateMonad. ListMonad.
        monad-ok monad-err monad-ok? monad-err? monad-ok-value monad-err-value
        MonadicCombination. monadic-method-combination
        prepare-monadic monadic-effective)

;;; Native Gerbil v0.19.1 interface for first-class method combinations.
(interface PooMethodCombination
  (combination-name) => :symbol
  (admit-contribution? value) => :boolean
  (prepare-effective (contributions : :list)) => :procedure
  (combine-effective (contributions : :list) (args : :list)))

(implement PooMethodCombination object
  (combination-name (lambda (self)
                      (def name (.@ self name))
                      (unless (symbol? name) (error "method combination name must be a symbol" name))
                      (using (name :- :symbol) name)))
  (admit-contribution? (lambda (self value)
                         (if ((.@ self .admit?) value) #t #f)))
  (prepare-effective (lambda (self contributions)
                       (def compiled ((.@ self .prepare) contributions))
                       (unless (procedure? compiled) (error "prepared effective method must be a procedure"))
                       (using (compiled :- :procedure) compiled)))
  (combine-effective (lambda (self contributions args)
                       ((.@ self .combine) contributions args))))

(definterface-extension-method PooMethodCombination (as-combiner self) => :procedure
  (combiner-of (interface-instance-object self)))

(def (poo-method-combination-of (descriptor : object)) => PooMethodCombination
  (unless (method-combination? descriptor)
    (error "expected MethodCombination descriptor" descriptor))
  (PooMethodCombination descriptor))

;;; Revision-verified weak-keyed prepared combiner cache.
;;; Any spine mutation (set-car!/set-cdr!), element revision change, Type edit,
;;; combination edit, or policy/monad edit invalidates the entry immediately.
(def (extra-revisions-current? extra-owner extra-rev) => :boolean
  (cond
    ((not extra-owner) #t)
    ((object? extra-owner) (fx= (object-revision extra-owner) extra-rev))
    ((vector? extra-owner)
     (let ((len (vector-length extra-owner)))
       (let loop ((i 0))
         (or (fx= i len)
             (and (fx= (object-revision (vector-ref extra-owner i))
                       (vector-ref extra-rev i))
                  (loop (fx+ i 1)))))))
    (else #t)))

(def (snapshot-extra extra-owner)
  (cond
    ((object? extra-owner) (values extra-owner (object-revision extra-owner)))
    ((and (list? extra-owner) (pair? extra-owner) (andmap object? extra-owner))
     (let* ((objs (list->vector extra-owner))
            (len (vector-length objs))
            (revs (make-vector len 0)))
       (let loop ((i 0))
         (when (fx< i len)
           (vector-set! revs i (object-revision (vector-ref objs i)))
           (loop (fx+ i 1))))
       (values objs revs)))
    (else (values #f 0))))

(defstruct prepared-combiner-entry
  ((elems :- :vector)
   (revs :- :vector)
   (type-obj :- (Maybe object))
   (type-rev :- :fixnum)
   (comb-obj :- (Maybe object))
   (comb-rev :- :fixnum)
   extra-obj
   extra-rev
   (compiled :- :procedure))
  final: #t)

(def (snapshot-parts (parts : :list))
  (def elems (list->vector parts))
  (def len (vector-length elems))
  (def revs (make-vector len #f))
  (let loop ((i 0))
    (when (fx< i len)
      (let (el (vector-ref elems i))
        (when (object? el)
          (vector-set! revs i (object-revision el))))
      (loop (fx+ i 1))))
  (values elems revs))

(def (parts-snapshot-current? (parts : :list) (elems :- :vector) (revs :- :vector)) => :boolean
  (def len (vector-length elems))
  (let loop ((rest parts) (i 0))
    (if (fx= i len)
      (null? rest)
      (and (pair? rest)
           (let ((el (car rest))
                 (saved (vector-ref elems i)))
             (and (eq? el saved)
                  (let (rev (vector-ref revs i))
                    (or (not rev)
                        (and (object? el) (fx= (object-revision el) rev))))
                  (loop (cdr rest) (fx+ i 1))))))))

(def (entry-valid? (entry :- prepared-combiner-entry) (parts : :list)) => :boolean
  (and (or (not entry.comb-obj) (fx= (object-revision entry.comb-obj) entry.comb-rev))
       (or (not entry.type-obj) (fx= (object-revision entry.type-obj) entry.type-rev))
       (extra-revisions-current? entry.extra-obj entry.extra-rev)
       (parts-snapshot-current? parts entry.elems entry.revs)))

(def (make-cached-combiner (comb : object)
                           type-owner: (type-owner #f)
                           extra-owner: (extra-owner #f)
                           prepare-live: (prepare-live #f)) => :procedure
  (def cache (make-hash-table-eq weak-keys: #t))
  (def cache-lock (make-mutex 'prepared-combiner-cache))
  (def empty-entry #f)
  ;; Lock-free atomic single-pointer MRU slot (cons parts entry) for monomorphic
  ;; .defgeneric hot paths; falls back to mutex-protected weak cache on miss.
  (def last-hit #f)
  (def (compile-and-store parts)
    (def admit (.@ comb .admit?))
    (unless (and (procedure? admit) (list? parts) (andmap admit parts))
      (error "invalid method contribution group"))
    (defvalues (elems revs) (snapshot-parts parts))
    (def comb-rev (object-revision comb))
    (def type-rev (if (object? type-owner) (object-revision type-owner) 0))
    (defvalues (snap-extra-obj snap-extra-rev) (snapshot-extra extra-owner))
    (def compiled (if prepare-live
                    (prepare-live parts elems revs)
                    ((.@ comb .prepare) parts)))
    (unless (procedure? compiled)
      (error "method combination .prepare must return a procedure"))
    (using (compiled :- :procedure)
      (def entry
        (make-prepared-combiner-entry
          elems revs
          (and (object? type-owner) type-owner) type-rev
          comb comb-rev
          snap-extra-obj snap-extra-rev
          compiled))
      (when (entry-valid? entry parts)
        (if (null? parts)
          (begin
            (mutex-lock! cache-lock)
            (set! empty-entry entry)
            (mutex-unlock! cache-lock))
          (begin
            (mutex-lock! cache-lock)
            (hash-put! cache parts entry)
            (mutex-unlock! cache-lock)
            (set! last-hit (cons parts entry)))))
      compiled))
  (lambda (parts (args : :list))
    (cond
      ((pair? parts)
       (let (lh last-hit)
         (if (and lh (eq? (car lh) parts) (entry-valid? (cdr lh) parts))
           ((prepared-combiner-entry-compiled (cdr lh)) args)
           (let ()
             (mutex-lock! cache-lock)
             (def cached (hash-get cache parts))
             (mutex-unlock! cache-lock)
             (if (and (prepared-combiner-entry? cached) (entry-valid? cached parts))
               (begin
                 (set! last-hit (cons parts cached))
                 ((prepared-combiner-entry-compiled cached) args))
               ((compile-and-store parts) args))))))
      ((null? parts)
       (let (cached empty-entry)
         (if (and (prepared-combiner-entry? cached) (entry-valid? cached '()))
           ((prepared-combiner-entry-compiled cached) args)
           ((compile-and-store '()) args))))
      (else
       (error "invalid method contribution group")))))

;;; First-class POO MethodCombination Type and base prototype.
(define-type (MethodCombination @ Type.)
  .element?: (lambda (value)
               (and (object? value) (.has? value .type) (eq? (.@ value .type) @)
                    (.has? value name) (symbol? (.@ value name))
                    (.has? value .admit?) (procedure? (.@ value .admit?))
                    (.has? value .prepare) (procedure? (.@ value .prepare)))))

(def (method-combination? value) => :boolean
  (if (element? MethodCombination value) #t #f))

(define-type (MethodCombination. @ [] name .admit? .prepare)
  .type: MethodCombination
  .cache-type-owner: #f
  .cache-extra-owner: #f
  .combine: (lambda (contributions args)
              ((.prepare contributions) args))
  .as-combiner: (make-cached-combiner @
                  type-owner: .cache-type-owner
                  extra-owner: .cache-extra-owner))

(def (combiner-of (comb : object)) => :procedure
  (unless (method-combination? comb)
    (error "expected MethodCombination descriptor" comb))
  (def fn (.@ comb .as-combiner))
  (unless (procedure? fn)
    (error "method combination .as-combiner must be a procedure"))
  (using (fn :- :procedure) fn))

;;; 1. Standard Method Combination (around / before / primary / after)
(define-type (StandardCombination. @ MethodCombination.)
  name: 'standard
  on-missing: (lambda (_) (error "no primary method"))
  .cache-type-owner: comb.Contribution
  .admit?: comb.standard-contribution?
  .prepare: (lambda (contributions) (comb.prepare-standard contributions on-missing))
  .combine: (lambda (contributions args) (comb.effective contributions args on-missing))
  .as-combiner: (make-cached-combiner @
                  type-owner: comb.Contribution
                  prepare-live: (lambda (parts elems revs)
                                  (comb.prepare-standard/live parts on-missing elems revs))))

(def (standard-method-combination
       on-missing: (on-missing (lambda (_) (error "no primary method"))))
  (unless (procedure? on-missing) (error "on-missing handler must be a procedure"))
  (.cc StandardCombination. on-missing: on-missing))

;;; 2. Simple Method Combination (LTUO Ch. 9 & CLOS short-form: order, qualifier, identity-with-one-argument?)
(define-type (SimpleCombination. @ MethodCombination. policy)
  name: 'simple
  order: #f
  qualifier: #f
  identity-with-one-argument?: #f
  .cache-type-owner: comb.Contribution
  .cache-extra-owner: policy
  .effective-qualifier: (or qualifier (if (.has? policy qualifier) (.@ policy qualifier) 'item))
  .admit?: (if (eq? .effective-qualifier 'item)
             comb.simple-contribution?
             (lambda (v) (comb.simple-contribution-for? .effective-qualifier v)))
  .prepare: (lambda (contributions)
              (comb.prepare-simple policy contributions
                order: order
                qualifier: .effective-qualifier
                identity-with-one-argument?: identity-with-one-argument?)))

(def (simple-method-combination (policy : object)
                                order: (order #f)
                                qualifier: (qualifier #f)
                                identity-with-one-argument?: (id-one? #f)
                                name: (name #f))
  (when order
    (unless (memq order '(most-specific-first most-specific-last))
      (error "simple combination order must be most-specific-first or most-specific-last" order)))
  (when qualifier
    (unless (symbol? qualifier) (error "simple combination qualifier must be a symbol" qualifier)))
  (unless (boolean? id-one?)
    (error "identity-with-one-argument? must be Boolean" id-one?))
  (.cc SimpleCombination.
       name: (or name qualifier 'simple)
       policy: policy
       order: order
       qualifier: qualifier
       identity-with-one-argument?: id-one?))

;;; 3. Forwarding Standard Method Combination
(define-type (ForwardingCombination. @ MethodCombination. payload-type)
  name: 'forwarding
  on-missing: (lambda (_) (error "no forwarding primary method"))
  .cache-type-owner: comb.ForwardContribution
  .cache-extra-owner: payload-type
  .admit?: comb.forward-contribution?
  .prepare: (lambda (contributions)
              (comb.prepare-forwarding contributions on-missing (cut validate payload-type <>)))
  .combine: (lambda (contributions args)
              (comb.forward-effective contributions args on-missing (cut validate payload-type <>))))

(def (forwarding-method-combination (payload-type : object)
                                    on-missing: (on-missing (lambda (_) (error "no forwarding primary method"))))
  (unless (procedure? on-missing) (error "on-missing handler must be a procedure"))
  (.cc ForwardingCombination. payload-type: payload-type on-missing: on-missing))

;;; 4. BETA Inner Method Combination (superclass-controlled least-specific-first)
(define-type (InnerCombination. @ MethodCombination. terminal)
  name: 'inner
  .admit?: procedure?
  .prepare: (lambda (methods) (comb.prepare-inner methods terminal))
  .combine: (lambda (methods args) (comb.inner-chain methods args terminal)))

(def (inner-method-combination (terminal : :procedure))
  (.cc InnerCombination. terminal: terminal))

;;; 5. Simula Automatic Concatenation Method Combination (prefix general-first, suffix specific-first)
(define-type (SimulaCombination. @ MethodCombination.)
  name: 'simula
  .cache-type-owner: comb.SimulaBody
  .admit?: comb.simula-body?
  .prepare: comb.compile-simula
  .combine: comb.simula-effective)

(def (simula-method-combination) SimulaCombination.)

;;; 6. Declarative User-Defined Multi-Group Method Combinations (LTUO Ch. 9 §User-defined MC)
(define-type (QualifierGroup @ Type.)
  .element?: (lambda (value)
               (and (object? value) (.has? value .type) (eq? (.@ value .type) @)
                    (.has? value name) (symbol? (.@ value name))
                    (.has? value matchers) (list? (.@ value matchers))
                    (.has? value order) (memq (.@ value order) '(most-specific-first most-specific-last))
                    (.has? value required?) (boolean? (.@ value required?)))))

(define-type (QualifierGroup. @ [] name matchers)
  .type: QualifierGroup
  order: 'most-specific-first
  required?: #f)

(def (qualifier-group? value) => :boolean
  (if (element? QualifierGroup value) #t #f))

(def (qualifier-matcher-valid? matcher) => :boolean
  (or (eq? matcher '*)
      (symbol? matcher)
      (procedure? matcher)
      (and (list? matcher) (andmap symbol? matcher))))

(def (qualifier-group (name : :symbol) (matchers : :list)
                      order: (order 'most-specific-first)
                      required?: (required? #f))
  (unless (and (pair? matchers) (andmap qualifier-matcher-valid? matchers))
    (error "qualifier group requires valid non-empty matchers" name matchers))
  (unless (memq order '(most-specific-first most-specific-last))
    (error "qualifier group order must be most-specific-first or most-specific-last" order))
  (unless (boolean? required?)
    (error "qualifier group required? must be Boolean" required?))
  (.cc QualifierGroup. name: name matchers: matchers order: order required?: required?))

(def (qualifier-matches-spec? matcher (q : :symbol)) => :boolean
  (cond
    ((eq? matcher '*) #t)
    ((symbol? matcher) (eq? matcher q))
    ((procedure? matcher) (if (matcher q) #t #f))
    ((list? matcher) (if (memq q matcher) #t #f))
    (else #f)))

(def (qualifier-group-matches? (group : object) (q : :symbol)) => :boolean
  (if (ormap (lambda (m) (qualifier-matches-spec? m q)) (.@ group matchers)) #t #f))

;; Single-pass O(M + G) vector-bucketed first-match partitioning of contributions.
(def (partition-qualified (groups : :list) (contributions : :list)) => :list
  (def gvec (list->vector groups))
  (def glen (vector-length gvec))
  (def buckets (make-vector glen []))
  (for (contrib contributions)
    (def q (comb.contribution-qualifier contrib))
    (let find-group ((i 0))
      (cond
        ((fx= i glen)
         (error "unmatched method qualifier" q))
        ((qualifier-group-matches? (vector-ref gvec i) q)
         (vector-set! buckets i (cons (.@ contrib body) (vector-ref buckets i))))
        (else
         (find-group (fx+ i 1))))))
  (let build ((i 0) (acc []))
    (if (fx= i glen)
      (reverse! acc)
      (let* ((group (vector-ref gvec i))
             (raw (vector-ref buckets i))
             (ordered (if (eq? (.@ group order) 'most-specific-last) raw (reverse! raw))))
        (when (and (.@ group required?) (null? ordered))
          (error "required qualifier group is empty" (.@ group name)))
        (build (fx+ i 1) (cons (cons (.@ group name) ordered) acc))))))

(def (group-methods (groups-alist : :list) (name : :symbol)) => :list
  (def entry (assq name groups-alist))
  (if entry (cdr entry) (error "unknown method qualifier group" name)))

(def (chain-methods (methods : :list) (exhausted : :procedure)) => :procedure
  (comb.prepare-chain methods exhausted))

(def (sequence-methods (methods : :list)) => :procedure
  (if (null? methods)
    (lambda (_) (void))
    (lambda (args) (comb.run-side-list methods args))))

(def (bracket-methods (before : :list) (core : :procedure) (after : :list)) => :procedure
  (comb.prepare-standard-core before core after))

(define-type (QualifiedCombination. @ MethodCombination. name groups compose)
  .cache-type-owner: comb.Contribution
  .cache-extra-owner: groups
  .admit?: (lambda (value)
             (and (comb.qualified-contribution? value)
                  (let (q (comb.contribution-qualifier value))
                    (if (ormap (lambda (g) (qualifier-group-matches? g q)) groups) #t #f))))
  .prepare: (lambda (contributions)
              (def partitioned (partition-qualified groups contributions))
              (def compiled (compose partitioned))
              (unless (procedure? compiled)
                (error "qualified combination compose must return a procedure"))
              compiled))

(def (qualified-method-combination (name : :symbol) (groups : :list) (compose : :procedure))
  (unless (and (pair? groups) (andmap qualifier-group? groups))
    (error "qualified combination requires non-empty QualifierGroup list" name))
  (def seen (make-hash-table-eq))
  (for (g groups)
    (def gname (.@ g name))
    (when (hash-key? seen gname)
      (error "duplicate qualifier group name" gname))
    (hash-put! seen gname #t))
  (.cc QualifiedCombination. name: name groups: groups compose: compose))

;;; Ready-to-use LTUO Ch. 9 User-Defined Combinations:
;;; (a) Layered-Around Standard Combination (LTUO Ch. 9 ASDF-1 example: outer-around -> around -> before -> primary -> after)
(def (layered-standard-combination
       on-missing: (on-missing (lambda (_) (error "no primary method"))))
  (qualified-method-combination 'layered-standard
    (list (qualifier-group 'outer-around '(outer-around))
          (qualifier-group 'around '(around))
          (qualifier-group 'before '(before))
          (qualifier-group 'primary '(primary))
          (qualifier-group 'after '(after) order: 'most-specific-last))
    (lambda (groups)
      (def core (bracket-methods (group-methods groups 'before)
                                 (chain-methods (group-methods groups 'primary) on-missing)
                                 (group-methods groups 'after)))
      (chain-methods (group-methods groups 'outer-around)
        (chain-methods (group-methods groups 'around) core)))))

;;; (b) Simula-in-CLOS Qualified Combination (LTUO Ch. 9 §Inner as Method Combination:
;;;     inverted before [least-specific-first] -> primary [inner order] -> after [most-specific-first])
(def (simula-qualified-combination
       terminal: (terminal (lambda (_) (void))))
  (qualified-method-combination 'simula-qualified
    (list (qualifier-group 'around '(around) order: 'most-specific-last)
          (qualifier-group 'before '(before) order: 'most-specific-last)
          (qualifier-group 'primary '(primary) order: 'most-specific-last)
          (qualifier-group 'after '(after) order: 'most-specific-first))
    (lambda (groups)
      (def core (bracket-methods (group-methods groups 'before)
                                 (chain-methods (group-methods groups 'primary) terminal)
                                 (group-methods groups 'after)))
      (chain-methods (group-methods groups 'around) core))))

;;; 7. Pure Functional Monadic Method Combinations (LTUO Ch. 9 §User-defined MC & LeanPoo [Monad M])
(define-type (Monad @ Type.)
  .element?: (lambda (value)
               (and (object? value) (.has? value .type) (eq? (.@ value .type) @)
                    (.has? value return) (procedure? (.@ value return))
                    (.has? value bind) (procedure? (.@ value bind)))))

(def (monad? value) => :boolean
  (if (element? Monad value) #t #f))

(define-type (Monad. @ [] return bind)
  .type: Monad)

(defstruct monad-ok-box (value) transparent: #t final: #t)
(defstruct monad-err-box (value) transparent: #t final: #t)
(def (monad-ok v) (make-monad-ok-box v))
(def (monad-err e) (make-monad-err-box e))
(def (monad-ok? x) => :boolean (monad-ok-box? x))
(def (monad-err? x) => :boolean (monad-err-box? x))
(def (monad-ok-value x) (monad-ok-box-value x))
(def (monad-err-value x) (monad-err-box-value x))

(define-type (IdentityMonad. @ Monad.)
  return: identity
  bind: (lambda (m f) (f m)))

(define-type (OptionMonad. @ Monad.)
  return: (lambda (v) (some v))
  bind: (lambda (m f) (if (some? m) (f (some-value m)) #f))
  zero: (lambda () #f))

(define-type (ResultMonad. @ Monad.)
  return: monad-ok
  bind: (lambda (m f) (if (monad-ok-box? m) (f (monad-ok-box-value m)) m)))

(define-type (StateMonad. @ Monad.)
  return: (lambda (a) (lambda (s) (values a s)))
  bind: (lambda (m f)
          (lambda (s)
            (let-values (((a s1) (m s)))
              ((f a) s1)))))

(define-type (ListMonad. @ Monad.)
  return: list
  bind: (lambda (m f) (append-map f m))
  zero: (lambda () []))

;; Sequence monadic side methods left-to-right via bind.
(def (prepare-monadic-sides (bind : :procedure) (return : :procedure) (methods : :list)) => :procedure
  (if (null? methods)
    (lambda (_) (return (void)))
    (foldr (lambda (method rest)
             (lambda (args)
               (bind (apply method args) (lambda (_) (rest args)))))
           (lambda (_) (return (void)))
           methods)))

;; Prepare standard qualified combination inside any POO Monad (matches LeanPoo MethodCombination.effective [Monad M]).
;; Empty before/after layers specialize away cleanly using the monad's return/bind laws.
(def (prepare-monadic (monad : object) (contributions : :list)
                      (on-missing : :procedure := (lambda (_) (error "no primary method")))) => :procedure
  (unless (monad? monad) (error "expected Monad descriptor" monad))
  (def return (.@ monad return))
  (def bind (.@ monad bind))
  (defvalues (around before primary after) (comb.partition-standard contributions))
  (def primary-chain (comb.prepare-chain primary on-missing))
  (def core
    (cond
      ((and (null? before) (null? after)) primary-chain)
      ((null? after)
       (let (run-before (prepare-monadic-sides bind return before))
         (lambda (args)
           (bind (run-before args) (lambda (_) (primary-chain args))))))
      ((null? before)
       (let (run-after (prepare-monadic-sides bind return after))
         (lambda (args)
           (bind (primary-chain args)
                 (lambda (result)
                   (bind (run-after args) (lambda (_) (return result))))))))
      (else
       (let ((run-before (prepare-monadic-sides bind return before))
             (run-after (prepare-monadic-sides bind return after)))
         (lambda (args)
           (bind (run-before args)
                 (lambda (_)
                   (bind (primary-chain args)
                         (lambda (result)
                           (bind (run-after args) (lambda (_) (return result))))))))))))
  (comb.prepare-chain around core))

(def (monadic-effective (monad : object) (contributions : :list) (args : :list)
                        (on-missing : :procedure := (lambda (_) (error "no primary method"))))
  ((prepare-monadic monad contributions on-missing) args))

(define-type (MonadicCombination. @ MethodCombination. monad)
  name: 'monadic
  on-missing: (lambda (_) (error "no primary method"))
  .cache-type-owner: comb.Contribution
  .cache-extra-owner: monad
  .admit?: comb.standard-contribution?
  .prepare: (lambda (contributions) (prepare-monadic monad contributions on-missing)))

(def (monadic-method-combination (monad : object)
                                 on-missing: (on-missing (lambda (_) (error "no primary method"))))
  (unless (monad? monad) (error "expected Monad descriptor" monad))
  (unless (procedure? on-missing) (error "on-missing handler must be a procedure"))
  (.cc MonadicCombination. monad: monad on-missing: on-missing))
