;;; -*- Gerbil -*-
;;; SPDX-FileCopyrightText: 2026 tao3k team and Contributors
;;;
;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later

;;; Orthogonal Protocols, Retroactive "Orphan" Extensions, Abstract Calling
;;; Conventions (Accepter / Combiner / Invoker), and POO MethodCombination
;;; integration with CLOS generic functions (LTUO Ch. 9 §Inherited Interfaces
;;; vs Orthogonal Protocols, §Generic Functions, §Calling Conventions).

(import :std/iter
        :std/interface
        :std/instance
        (only-in :std/list/list foldr)
        ../../object
        (only-in ../prototype define-type Type Type. Any element? validate)
        (only-in ../clos/objects clos-long-method-combination clos-method-group
                 clos-method-combination-admits-qualifier?)
        (only-in ../clos/dispatch clos-call-method)
        (prefix-in ./combination comb.)
        (prefix-in ./protocol proto.)
        (prefix-in ./dispatch disp.))

(export (interface-out PooOrthogonalProtocol PooCallingConvention)
        poo-protocol-of poo-convention-of
        ProtocolOperation ProtocolOperation. protocol-operation protocol-operation?
        OrthogonalProtocol OrthogonalProtocol. make-protocol protocol?
        protocol-name protocol-operation-names protocol-operation-spec protocol-generic
        protocol-extend protocol-extend-when protocol-register protocol-erase
        ProtocolExtension ProtocolExtension. make-protocol-extension protocol-extension?
        apply-protocol-extension
        compose-protocols
        protocol-call protocol-invoke
        protocol-satisfied? protocol-missing-operations
        CallingConvention CallingConvention. calling-convention?
        UncurriedConvention. CurriedConvention. RestConvention.
        curried-accepter curried-invoker
        call-with-convention adapt-dispatcher
        clos-method-combination<-protocol
        defprotocol extend-protocol defprotocol-extension defcombination)

;;; Native Gerbil v0.19.1 interfaces for Orthogonal Protocols & Calling Conventions.
(interface PooOrthogonalProtocol
  (proto-name) => :symbol
  (proto-operations) => :list
  (proto-invoke (op : :symbol) . args)
  (proto-satisfied? shape-or-alist) => :boolean)

(instance PooOrthogonalProtocol (self object)
  ((proto-name) (protocol-name self))
  ((proto-operations) (protocol-operation-names self))
  ((proto-invoke op . args) (apply protocol-invoke self op args))
  ((proto-satisfied? shape-or-alist) (protocol-satisfied? self shape-or-alist)))

(def (poo-protocol-of (p : object)) => PooOrthogonalProtocol
  (require-protocol p)
  (PooOrthogonalProtocol p))

(interface PooCallingConvention
  (convention-name) => :symbol
  (convention-accept (k : :procedure)) => :procedure
  (convention-invoke (fn : :procedure) (args : :list)))

(instance PooCallingConvention (self object)
  ((convention-name)
   (let (n (.@ self name))
     (using (n :- :symbol) n)))
  ((convention-accept k)
   (let (p ((.@ self .accepter) k))
     (using (p :- :procedure) p)))
  ((convention-invoke fn args)
   ((.@ self .invoker) fn args)))

(def (poo-convention-of (c : object)) => PooCallingConvention
  (unless (calling-convention? c)
    (error "expected CallingConvention" c))
  (PooCallingConvention c))

;;; 1. Protocol Operations (first-class POO descriptors for each generic in a protocol)
(define-type (ProtocolOperation @ Type.)
  .element?: (lambda (value)
               (and (object? value)
                    (.has? value .type) (eq? (.@ value .type) @)
                    (.has? value name) (symbol? (.@ value name))
                    (.has? value inputs) (list? (.@ value inputs))
                    (.has? value output) (element? Type (.@ value output))
                    (.has? value precedence) (procedure? (.@ value precedence))
                    (.has? value combination) (proto.method-combination? (.@ value combination))
                    (.has? value arity) (fixnum? (.@ value arity))
                    (.has? value required?) (boolean? (.@ value required?))
                    (.has? value prepared?) (boolean? (.@ value prepared?)))))

(define-type (ProtocolOperation. @ [] name inputs output precedence)
  .type: ProtocolOperation
  arity: (length inputs)
  combination: proto.StandardCombination.
  required?: #t
  prepared?: #t)

(def (protocol-operation? value) => :boolean
  (if (element? ProtocolOperation value) #t #f))

(def (protocol-operation (name : :symbol)
                         (inputs : :list)
                         output
                         (precedence : :procedure)
                         arity: (arity (length inputs))
                         combination: (combination proto.StandardCombination.)
                         required?: (required? #t)
                         prepared?: (prepared? #t))
  (for-each (cut validate Type <>) (cons output inputs))
  (unless (proto.method-combination? combination)
    (error "protocol operation combination must be a MethodCombination" name combination))
  (unless (and (fixnum? arity) (fx>= arity 0))
    (error "protocol operation arity must be a non-negative fixnum" name arity))
  (unless (and (boolean? required?) (boolean? prepared?))
    (error "protocol operation flags must be Booleans" name))
  (.cc ProtocolOperation.
       name: name inputs: (map identity inputs) output: output
       precedence: precedence arity: arity
       combination: combination required?: required? prepared?: prepared?))

(def (build-operation-generic (op : object)) => disp.multimethod
  (def inputs (.@ op inputs))
  (def output (.@ op output))
  (def prec (.@ op precedence))
  (def comb (.@ op combination))
  (def arity (.@ op arity))
  (if (.@ op prepared?)
    (disp.prepared-with-combination inputs output prec comb arity)
    (disp.with-combination inputs output prec comb arity)))

;;; 2. Orthogonal Protocols (sets of independent generic functions decoupled from classes/prototypes)
;; Private immutable operation entry pairing a declared spec with its sparse multimethod.
(defstruct op-entry ((spec :- object) (generic :- disp.multimethod)) final: #t)

(define-type (OrthogonalProtocol @ Type.)
  .element?: (lambda (value)
               (and (object? value)
                    (.has? value .type) (eq? (.@ value .type) @)
                    (.has? value name) (symbol? (.@ value name))
                    (.has? value entries) (list? (.@ value entries))
                    (andmap (lambda (e) (and (pair? e) (symbol? (car e)) (op-entry? (cdr e))))
                            (.@ value entries)))))

(define-type (OrthogonalProtocol. @ [] name entries)
  .type: OrthogonalProtocol)

(def (protocol? value) => :boolean
  (if (element? OrthogonalProtocol value) #t #f))

(def (require-protocol (p : object))
  (unless (protocol? p) (error "expected OrthogonalProtocol" p))
  p)

(def (make-protocol (name : :symbol) (operations : :list))
  (unless (andmap protocol-operation? operations)
    (error "protocol requires ProtocolOperation list" name))
  (def seen (make-hash-table-eq))
  (def entries
    (map (lambda (op)
           (def op-name (.@ op name))
           (when (hash-key? seen op-name)
             (error "duplicate protocol operation name" name op-name))
           (hash-put! seen op-name #t)
           (cons op-name (make-op-entry op (build-operation-generic op))))
         operations))
  (.cc OrthogonalProtocol. name: name entries: entries))

(def (protocol-name (protocol : object)) => :symbol
  (require-protocol protocol)
  (let (n (.@ protocol name))
    (using (n :- :symbol) n)))

(def (protocol-operation-names (protocol : object)) => :list
  (require-protocol protocol)
  (map car (.@ protocol entries)))

(def (lookup-op-entry (protocol : object) (op-name : :symbol)) => op-entry
  (require-protocol protocol)
  (def found (assq op-name (.@ protocol entries)))
  (unless found
    (error "unknown protocol operation" (.@ protocol name) op-name))
  (let (entry (cdr found))
    (using (entry :- op-entry) entry)))

(def (protocol-operation-spec (protocol : object) (op-name : :symbol))
  (op-entry-spec (lookup-op-entry protocol op-name)))

(def (protocol-generic (protocol : object) (op-name : :symbol)) => disp.multimethod
  (op-entry-generic (lookup-op-entry protocol op-name)))

(def (update-protocol-entry (protocol : object) (op-name : :symbol) (next-mm : disp.multimethod))
  (def old-entries (.@ protocol entries))
  (def changed? #f)
  (def next-entries
    (map (lambda (pair)
           (if (eq? (car pair) op-name)
             (let (entry (cdr pair))
               (using (entry :- op-entry)
                 (if (eq? entry.generic next-mm)
                   pair
                   (begin
                     (set! changed? #t)
                     (cons op-name (make-op-entry entry.spec next-mm))))))
             pair))
         old-entries))
  (if changed?
    (.cc OrthogonalProtocol. name: (.@ protocol name) entries: next-entries)
    protocol))

;; Pure retroactive extension: adds a method contribution without mutating
;; either the protocol or any prototype/type in the specializer tuple.
(def (protocol-extend (protocol : object) (op-name : :symbol) (path : :list) contribution)
  (def entry (lookup-op-entry protocol op-name))
  (update-protocol-entry protocol op-name
    (disp.contribute (op-entry-generic entry) path contribution)))

(def (protocol-register (protocol : object) (op-name : :symbol) (path : :list) contribution)
  (def entry (lookup-op-entry protocol op-name))
  (update-protocol-entry protocol op-name
    (disp.register (op-entry-generic entry) path contribution)))

(def (protocol-extend-when (protocol : object) (op-name : :symbol) (path : :list)
                           (predicate : :procedure) contribution)
  (def entry (lookup-op-entry protocol op-name))
  (update-protocol-entry protocol op-name
    (disp.register-when (op-entry-generic entry) path predicate contribution)))

(def (protocol-erase (protocol : object) (op-name : :symbol) (path : :list))
  (def entry (lookup-op-entry protocol op-name))
  (update-protocol-entry protocol op-name
    (disp.erase (op-entry-generic entry) path)))

;;; 3. Standalone "Orphan" Protocol Extensions (LTUO Ch. 9 §Global Dispatch Tables)
;; First-class immutable bundles connecting independent protocols and types
;; without forcing either side to know about the other.
(defstruct extension-clause
  ((op-name :- :symbol)
   (path :- :list)
   (predicate :- (Maybe :procedure))
   contribution
   (replace? :- :boolean))
  final: #t)

(define-type (ProtocolExtension @ Type.)
  .element?: (lambda (value)
               (and (object? value)
                    (.has? value .type) (eq? (.@ value .type) @)
                    (.has? value name) (symbol? (.@ value name))
                    (.has? value clauses) (list? (.@ value clauses))
                    (andmap extension-clause? (.@ value clauses)))))

(define-type (ProtocolExtension. @ [] name clauses)
  .type: ProtocolExtension)

(def (protocol-extension? value) => :boolean
  (if (element? ProtocolExtension value) #t #f))

;; Each spec in CLAUSE-SPECS is:
;;   (op-name path contribution)                    — contribute
;;   (op-name path #:when predicate contribution)   — guarded register-when
;;   (op-name path #:replace contribution)          — replace exact path
(def (parse-extension-clause spec) => extension-clause
  (match spec
    ([(? symbol? op) (? list? path) contrib]
     (make-extension-clause op path #f contrib #f))
    ([(? symbol? op) (? list? path) when: (? procedure? pred) contrib]
     (make-extension-clause op path pred contrib #f))
    ([(? symbol? op) (? list? path) replace: contrib]
     (make-extension-clause op path #f contrib #t))
    (else
     (error "invalid protocol extension clause" spec))))

(def (make-protocol-extension (name : :symbol) (clause-specs : :list))
  (.cc ProtocolExtension.
       name: name
       clauses: (map parse-extension-clause clause-specs)))

(def (apply-protocol-extension (protocol : object) (extension : object))
  (require-protocol protocol)
  (unless (protocol-extension? extension)
    (error "expected ProtocolExtension" extension))
  (foldl (lambda (clause acc)
           (using (clause :- extension-clause)
             (cond
               (clause.predicate
                (protocol-extend-when acc clause.op-name clause.path
                                      clause.predicate clause.contribution))
               (clause.replace?
                (protocol-register acc clause.op-name clause.path clause.contribution))
               (else
                (protocol-extend acc clause.op-name clause.path clause.contribution)))))
         protocol (.@ extension clauses)))

;;; 4. Orthogonal Protocol Composition & Conformance Inspection
(def (compose-protocols (name : :symbol) . protocols)
  (unless (and (pair? protocols) (andmap protocol? protocols))
    (error "compose-protocols requires one or more OrthogonalProtocol values" name))
  (def seen (make-hash-table-eq))
  (def merged [])
  (for (p protocols)
    (for (pair (.@ p entries))
      (def op-name (car pair))
      (when (hash-key? seen op-name)
        (error "conflicting operation name in compose-protocols" name op-name))
      (hash-put! seen op-name #t)
      (set! merged (cons pair merged))))
  (.cc OrthogonalProtocol. name: name entries: (reverse! merged)))

;; Invoke an operation, returning (values result updated-protocol) with
;; immutable candidate/effective cache updates preserved.
(def (protocol-call (protocol : object) (op-name : :symbol) . args)
  (def entry (lookup-op-entry protocol op-name))
  (defvalues (result next-mm) (apply disp.call (op-entry-generic entry) args))
  (values result (update-protocol-entry protocol op-name next-mm)))

;; Direct invocation returning only the result value.
(def (protocol-invoke (protocol : object) (op-name : :symbol) . args)
  (let-values (((result _) (apply protocol-call protocol op-name args)))
    result))

;; Non-invoking conformance inspection: checks every required operation against
;; a dispatch shape (e.g. '((Circle Shape))) or a per-operation alist
;; (e.g. '((area . ((Circle Shape))))), using dispatch.inspect.
(def (per-op-shape-alist? (entries : :list) x) => :boolean
  (if (and (list? x) (pair? x)
           (andmap (lambda (item)
                     (and (pair? item) (symbol? (car item))
                          (let (found (assq (car item) entries))
                            (and found (list? (cdr item))
                                 (or (and (null? (cdr item))
                                          (fx= (.@ (op-entry-spec (cdr found)) arity) 0))
                                     (and (pair? (cdr item)) (list? (cadr item))))))))
                   x))
    #t #f))

(def (protocol-missing-operations (protocol : object) shape-or-alist) => :list
  (require-protocol protocol)
  (def entries (.@ protocol entries))
  (def alist? (per-op-shape-alist? entries shape-or-alist))
  (let loop ((rest entries) (missing []))
    (if (null? rest)
      (reverse! missing)
      (let* ((pair (car rest))
             (op-name (car pair))
             (entry (cdr pair))
             (spec (op-entry-spec entry)))
        (if (not (.@ spec required?))
          (loop (cdr rest) missing)
          (let* ((shape (if alist?
                          (let (found (assq op-name shape-or-alist))
                            (and found (cdr found)))
                          shape-or-alist))
                 (methods (and shape
                               (disp.inspect (op-entry-generic entry) 'shape shape))))
            (if (and methods (pair? methods))
              (loop (cdr rest) missing)
              (loop (cdr rest) (cons op-name missing)))))))))

(def (protocol-satisfied? (protocol : object) shape-or-alist) => :boolean
  (null? (protocol-missing-operations protocol shape-or-alist)))

;;; 5. Abstract Calling Conventions (LTUO Ch. 9 §Calling Conventions: Accepter / Combiner / Invoker)
(define-type (CallingConvention @ Type.)
  .element?: (lambda (value)
               (and (object? value)
                    (.has? value .type) (eq? (.@ value .type) @)
                    (.has? value name) (symbol? (.@ value name))
                    (.has? value .accepter) (procedure? (.@ value .accepter))
                    (.has? value .invoker) (procedure? (.@ value .invoker)))))

(define-type (CallingConvention. @ [] name .accepter .invoker)
  .type: CallingConvention)

(def (calling-convention? value) => :boolean
  (if (element? CallingConvention value) #t #f))

;; Uncurried Scheme convention: gathers all arguments at once into a list.
(define-type (UncurriedConvention. @ CallingConvention.)
  name: 'uncurried
  .accepter: (lambda (k) (lambda args (k args)))
  .invoker: (lambda (fn args) (apply fn args)))

;; Curried fixed-arity convention (LTUO Ch. 9 footnote:
;; (λ (f) (λ (x) (λ (y) ... (f (list x y ...))))) & curried invoker).
(def (curried-accepter (arity : :fixnum)) => :procedure
  (unless (fx>= arity 0) (error "curried arity must be non-negative" arity))
  (lambda (k)
    (let build ((remaining arity) (acc []))
      (if (fx= remaining 0)
        (k (reverse! acc))
        (lambda (arg)
          (build (fx- remaining 1) (cons arg acc)))))))

(def (curried-invoker (arity : :fixnum)) => :procedure
  (unless (fx>= arity 0) (error "curried arity must be non-negative" arity))
  (lambda (fn args)
    (let loop ((f fn) (rest args) (remaining arity))
      (cond
        ((fx= remaining 0)
         (unless (null? rest) (error "curried invoker excess arguments" rest))
         f)
        ((null? rest)
         (error "curried invoker missing arguments" remaining))
        (else
         (loop (f (car rest)) (cdr rest) (fx- remaining 1)))))))

(define-type (CurriedConvention. @ CallingConvention. arity)
  name: 'curried
  .accepter: (curried-accepter arity)
  .invoker: (curried-invoker arity))

;; Fixed positional prefix + explicit rest tail convention.
(define-type (RestConvention. @ CallingConvention. required)
  name: 'rest
  .accepter: (lambda (k)
               (lambda args
                 (when (fx< (length args) required)
                   (error "insufficient required arguments" required (length args)))
                 (k args)))
  .invoker: (lambda (fn args)
              (let split ((n required) (rest args) (head []))
                (if (fx= n 0)
                  (apply fn (append (reverse! head) (list rest)))
                  (split (fx- n 1) (cdr rest) (cons (car rest) head))))))

(def (call-with-convention (convention : object) (fn : :procedure) (args : :list))
  (unless (calling-convention? convention)
    (error "expected CallingConvention" convention))
  ((.@ convention .invoker) fn args))

;; Wrap any list-accepting dispatcher (e.g. (lambda (args) (apply disp.call mm args))
;; or (lambda (args) (apply protocol-invoke p op args))) into the convention's
;; callable surface via its .accepter!
(def (adapt-dispatcher (convention : object) (dispatch-on-list : :procedure)) => :procedure
  (unless (calling-convention? convention)
    (error "expected CallingConvention" convention))
  (let (res ((.@ convention .accepter) dispatch-on-list))
    (unless (procedure? res)
      (error "calling convention .accepter must return a procedure" convention res))
    (using (res :- :procedure) res)))

;;; 6. POO MethodCombination -> CLOS Long Method Combination Adapter
;; Allows any first-class POO MethodCombination. (including QualifiedCombination.,
;; MonadicCombination., layered-standard-combination, simula-qualified-combination,
;; or custom MOP subclasses) to drive a standard CLOS generic function directly.
;; Maps declared QualifierGroups (or standard/simple roles) into distinct ANSI
;; CLOS method groups so equal-specializer methods with different qualifiers
;; never trigger spurious intra-group ambiguity and remain inspectable via
;; clos-effective-method-group.
(def (clos-q->sym q-list)
  (cond
    ((null? q-list) 'primary)
    ((and (pair? q-list) (null? (cdr q-list)) (symbol? (car q-list))) (car q-list))
    (else #f)))

(def (clos-groups-for-protocol (combination : object) (admit : :procedure)) => :list
  (cond
    ((and (.has? combination groups) (list? (.@ combination groups))
          (pair? (.@ combination groups))
          (andmap proto.qualifier-group? (.@ combination groups)))
     (map (lambda (qg)
            (let ((matchers (.@ qg matchers)))
              (clos-method-group (.@ qg name)
                (list (lambda (q-list)
                        (let (sym (clos-q->sym q-list))
                          (and sym
                               (ormap (lambda (m)
                                        (cond
                                          ((eq? m '*) #t)
                                          ((symbol? m) (eq? m sym))
                                          ((procedure? m) (if (m sym) #t #f))
                                          ((list? m) (if (memq sym m) #t #f))
                                          (else #f)))
                                      matchers)
                               #t))))
                order: (.@ qg order)
                required?: (.@ qg required?))))
          (.@ combination groups)))
    ((and (admit (comb.contribution 'primary void))
          (admit (comb.contribution 'around void))
          (admit (comb.contribution 'before void))
          (admit (comb.contribution 'after void)))
     (list (clos-method-group 'around '((around)))
           (clos-method-group 'before '((before)))
           (clos-method-group 'primary '(()))
           (clos-method-group 'after '((after)) order: 'most-specific-last)))
    (else
     (list (clos-method-group 'all
             (list (lambda (q-list)
                     (let (sym (clos-q->sym q-list))
                       (and sym (admit (comb.contribution sym void)) #t))))
             required?: #f)))))

(def (clos-method-combination<-protocol (combination : object)
                                       name: (name #f)
                                       documentation: (doc #f))
  (unless (proto.method-combination? combination)
    (error "expected MethodCombination descriptor" combination))
  (def id (or name (.@ combination name)))
  (def admit (.@ combination .admit?))
  (def prepare (.@ combination .prepare))
  (def clos-groups (clos-groups-for-protocol combination admit))
  (def (builder _generic _arguments groups)
    ;; Note: groups already respect each group's order: (e.g. 'after is
    ;; most-specific-last in CLOS), whereas POO's .prepare expects raw
    ;; most-specific-first contributions and applies group ordering itself.
    (def raw-methods
      (let loop ((gs groups) (cgs clos-groups) (acc []))
        (if (or (null? gs) (null? cgs))
          (apply append (reverse! acc))
          (let* ((ms (cdar gs))
                 (ord (.ref (car cgs) 'order))
                 (ms-msf (if (eq? ord 'most-specific-last) (reverse ms) ms)))
            (loop (cdr gs) (cdr cgs) (cons ms-msf acc))))))
    (lambda (effective-method)
      (def eff-args (.ref effective-method 'arguments))
      (def arg-count (length eff-args))
      (def contributions
        (map (lambda (m)
               (let* ((raw-q (.ref m 'qualifier))
                      (sym (cond
                             ((symbol? raw-q) raw-q)
                             ((null? raw-q) 'primary)
                             ((and (pair? raw-q) (null? (cdr raw-q)) (symbol? (car raw-q)))
                              (car raw-q))
                             (else (error "unsupported CLOS qualifier for POO combination" raw-q)))))
                 (comb.contribution sym
                   (lambda call-args
                     ;; Around/primary/chained bodies receive (next . args)
                     ;; (length = arg-count + 1); side/item bodies receive args directly.
                     (if (and (fx= (length call-args) (fx+ arg-count 1))
                              (procedure? (car call-args)))
                       (let* ((next-thunk (car call-args))
                              (next-synthetic
                               (clos-make-method-adapter next-thunk)))
                         (clos-call-method effective-method m (list next-synthetic)))
                       (clos-call-method effective-method m '()))))))
             raw-methods))
      ((prepare contributions) eff-args)))
  (clos-long-method-combination id clos-groups builder
    documentation: (or doc "POO MethodCombination adapter")))

;; Helper referencing clos-make-method lazily through clos/objects so we avoid
;; importing extra symbols while keeping synthetic method creation valid.
(extern namespace: clan/poo/mop/clos/objects make-synthetic-effective-method)
(def (clos-make-method-adapter (thunk : :procedure))
  (make-synthetic-effective-method thunk))

;;; 7. Racket-Style Declarative Macros for Protocols, Retroactive Extensions & Combinations
;; (defprotocol Render
;;   ((draw (Any Any) -> String precedence: prec combination: comb)
;;    (bounds (Any) -> Any precedence: prec required?: #f)))
(defrules defprotocol (->)
  ((_ name ((op-name (in-type ...) -> out-type precedence: prec opts ...) ...))
   (def name
     (make-protocol 'name
       (list (protocol-operation 'op-name (list in-type ...) out-type prec opts ...) ...)))))

;; (extend-protocol proto
;;   (draw ((disp.prototype 'Circle)) (comb.primary ...))
;;   (draw ((disp.prototype 'Circle)) when: pred (comb.around ...))
;;   (bounds ((disp.prototype 'Circle)) replace: (comb.primary ...)))
(defrules extend-protocol ()
  ((_ proto) proto)
  ((_ proto (op-name (spec ...) when: pred contrib) rest ...)
   (extend-protocol (protocol-extend-when proto 'op-name (list spec ...) pred contrib)
                    rest ...))
  ((_ proto (op-name (spec ...) replace: contrib) rest ...)
   (extend-protocol (protocol-register proto 'op-name (list spec ...) contrib)
                    rest ...))
  ((_ proto (op-name (spec ...) contrib) rest ...)
   (extend-protocol (protocol-extend proto 'op-name (list spec ...) contrib)
                    rest ...)))

;; Standalone "orphan" extension bundle declaration:
;; (defprotocol-extension CircleRender
;;   (draw ((disp.prototype 'Circle)) (comb.primary ...)))
(defsyntax (defprotocol-extension stx)
  (def (expand-clause clause)
    (syntax-case clause ()
      ((op-name (spec ...) when: pred contrib)
       #'(list 'op-name (list spec ...) when: pred contrib))
      ((op-name (spec ...) replace: contrib)
       #'(list 'op-name (list spec ...) replace: contrib))
      ((op-name (spec ...) contrib)
       #'(list 'op-name (list spec ...) contrib))
      (_ (raise-syntax-error #f "invalid protocol extension clause" stx clause))))
  (syntax-case stx ()
    ((_ name clause ...)
     (with-syntax (((expanded ...) (map expand-clause (syntax->list #'(clause ...)))))
       #'(def name (make-protocol-extension 'name (list expanded ...)))))))

;; Declarative user-defined multi-group combination:
;; (defcombination MyComb
;;   ((around '(around))
;;    (primary '(primary) required?: #t)
;;    (after '(after) order: 'most-specific-last))
;;   (lambda (groups) ...))
(defrules defcombination ()
  ((_ name ((group-name matchers opts ...) ...) compose-expr)
   (def name
     (proto.qualified-method-combination 'name
       (list (proto.qualifier-group 'group-name matchers opts ...) ...)
       compose-expr))))
