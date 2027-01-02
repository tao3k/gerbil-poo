;;; -*- Gerbil -*-
;;; SPDX-FileCopyrightText: 2026 tao3k team and Contributors
;;;
;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later

;;; Orthogonal Protocols, Retroactive "Orphan" Extensions, Convention-Parameterized
;;; Generics (Accepter / Combiner / Invoker), and POO MethodCombination integration
;;; with CLOS generic functions (LTUO Ch. 9 §Inherited Interfaces vs Orthogonal
;;; Protocols, §Generic Functions, §Calling Conventions).

(import :std/iter
        :std/interface
        :std/instance
        ../../object
        (only-in ../../object/slot-observation %slot-read-active?)
        (only-in ../prototype define-type Type Type. Any element? validate)
        (only-in ../clos/objects clos-long-method-combination clos-method-group)
        (only-in ../clos/dispatch clos-call-method)
        (prefix-in ./combination comb.)
        (prefix-in ./protocol proto.)
        (prefix-in ./dispatch disp.)
        ./conventions)

(export (interface-out PooOrthogonalProtocol)
        (import: ./conventions)
        poo-protocol-of
        ProtocolOperation ProtocolOperation. protocol-operation protocol-operation?
        OrthogonalProtocol OrthogonalProtocol. make-protocol protocol?
        protocol-name protocol-operation-names protocol-operation-spec protocol-generic
        protocol-extend protocol-extend-when protocol-register protocol-erase
        ProtocolExtension ProtocolExtension. make-protocol-extension protocol-extension?
        apply-protocol-extension
        compose-protocols
        protocol-call protocol-invoke
        protocol-satisfied? protocol-missing-operations
        GenericWithConvention GenericWithConvention.
        make-generic-with-convention generic-with-convention?
        convention-generic-call convention-generic-invoke
        clos-method-combination<-protocol
        defprotocol extend-protocol defprotocol-extension defcombination)

;;; Native Gerbil v0.19.1 interface for Orthogonal Protocols.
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
  (require-protocol-desc p)
  (PooOrthogonalProtocol p))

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

;;; 2. Orthogonal Protocols (O(1) eq-table backed, revision-checked evidence fast path)
(defstruct op-entry ((spec :- object) (generic :- disp.multimethod)) final: #t)

(defstruct protocol-desc
  ((name :- :symbol)
   (entries :- :list)
   (op-table :- :t))
  final: #t)

(def (build-op-table (entries : :list))
  (def tbl (make-hash-table-eq))
  (for (pair entries)
    (hash-put! tbl (car pair) (cdr pair)))
  tbl)

(define-type (OrthogonalProtocol @ Type.)
  .element?: (lambda (value)
               (and (object? value)
                    (.has? value .type) (eq? (.@ value .type) @)
                    (.has? value name) (symbol? (.@ value name))
                    (.has? value entries) (list? (.@ value entries))
                    (andmap (lambda (e) (and (pair? e) (symbol? (car e)) (op-entry? (cdr e))))
                            (.@ value entries)))))

(define-type (OrthogonalProtocol. @ [] name entries %desc)
  .type: OrthogonalProtocol)

(def (protocol? value) => :boolean
  (if (element? OrthogonalProtocol value) #t #f))

;; Revision-checked SMP-locked weak cache of verified protocol descriptors.
;; Eliminates O(n) `andmap` validation and O(n) `assq` scans on warm calls while
;; preserving full live validation whenever observed or mutated.
(def protocol-type-revision (object-revision OrthogonalProtocol))
(def protocol-evidence-table
  (make-hash-table-eq weak-keys: #t lock: (make-mutex 'orthogonal-protocol-evidence)))

(defstruct protocol-evidence ((revision :- :integer) (desc :- protocol-desc)) final: #t)

(def (wrap-protocol (name : :symbol) (entries : :list))
  (def desc (make-protocol-desc name entries (build-op-table entries)))
  (def obj (.o (:: @ OrthogonalProtocol.) (name := name) (entries := entries) (%desc := desc)))
  (when (= (object-revision OrthogonalProtocol) protocol-type-revision)
    (hash-put! protocol-evidence-table obj
      (make-protocol-evidence (object-revision obj) desc)))
  obj)

(def (require-protocol-desc (p : object)) => protocol-desc
  (let ((ev (and (not (%slot-read-active?))
                 (= (object-revision OrthogonalProtocol) protocol-type-revision)
                 (hash-get protocol-evidence-table p))))
    (if (and (protocol-evidence? ev)
             (using (ev :- protocol-evidence)
               (= ev.revision (object-revision p))))
      (protocol-evidence-desc ev)
      (begin
        (unless (protocol? p) (error "expected OrthogonalProtocol" p))
        (if (and (.has? p %desc) (protocol-desc? (.@ p %desc)))
          (let (d (.@ p %desc))
            (using (d :- protocol-desc) d))
          (let ((nm (.@ p name)) (es (.@ p entries)))
            (using ((nm :- :symbol) (es :- :list))
              (make-protocol-desc nm es (build-op-table es)))))))))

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
  (wrap-protocol name entries))

(def (protocol-name (protocol : object)) => :symbol
  (protocol-desc-name (require-protocol-desc protocol)))

(def (protocol-operation-names (protocol : object)) => :list
  (map car (protocol-desc-entries (require-protocol-desc protocol))))

(def (lookup-op-entry-in (desc :- protocol-desc) (op-name : :symbol)) => op-entry
  (def found (hash-get desc.op-table op-name))
  (unless (op-entry? found)
    (error "unknown protocol operation" desc.name op-name))
  (using (found :- op-entry) found))

(def (lookup-op-entry (protocol : object) (op-name : :symbol)) => op-entry
  (lookup-op-entry-in (require-protocol-desc protocol) op-name))

(def (protocol-operation-spec (protocol : object) (op-name : :symbol))
  (op-entry-spec (lookup-op-entry protocol op-name)))

(def (protocol-generic (protocol : object) (op-name : :symbol)) => disp.multimethod
  (op-entry-generic (lookup-op-entry protocol op-name)))

(def (update-protocol-entry-with (protocol : object) (desc :- protocol-desc)
                                 (op-name : :symbol) (cur-entry :- op-entry)
                                 (next-mm : disp.multimethod))
  ;; Zero-allocation warm fast path: if disp.call returned the exact same
  ;; multimethod handle, return the identical protocol without scanning entries.
  (if (eq? cur-entry.generic next-mm)
    protocol
    (let ((next-entries
           (map (lambda (pair)
                  (if (eq? (car pair) op-name)
                    (cons op-name (make-op-entry cur-entry.spec next-mm))
                    pair))
                desc.entries)))
      (wrap-protocol desc.name next-entries))))

;; Pure retroactive extension: adds a method contribution without mutating
;; either the protocol or any prototype/type in the specializer tuple.
(def (protocol-extend (protocol : object) (op-name : :symbol) (path : :list) contribution)
  (def desc (require-protocol-desc protocol))
  (def entry (lookup-op-entry-in desc op-name))
  (update-protocol-entry-with protocol desc op-name entry
    (disp.contribute (op-entry-generic entry) path contribution)))

(def (protocol-register (protocol : object) (op-name : :symbol) (path : :list) contribution)
  (def desc (require-protocol-desc protocol))
  (def entry (lookup-op-entry-in desc op-name))
  (update-protocol-entry-with protocol desc op-name entry
    (disp.register (op-entry-generic entry) path contribution)))

(def (protocol-extend-when (protocol : object) (op-name : :symbol) (path : :list)
                           (predicate : :procedure) contribution)
  (def desc (require-protocol-desc protocol))
  (def entry (lookup-op-entry-in desc op-name))
  (update-protocol-entry-with protocol desc op-name entry
    (disp.register-when (op-entry-generic entry) path predicate contribution)))

(def (protocol-erase (protocol : object) (op-name : :symbol) (path : :list))
  (def desc (require-protocol-desc protocol))
  (def entry (lookup-op-entry-in desc op-name))
  (update-protocol-entry-with protocol desc op-name entry
    (disp.erase (op-entry-generic entry) path)))

;;; 3. Standalone "Orphan" Protocol Extensions (LTUO Ch. 9 §Global Dispatch Tables)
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
  (require-protocol-desc protocol)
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
    (for (pair (protocol-desc-entries (require-protocol-desc p)))
      (def op-name (car pair))
      (when (hash-key? seen op-name)
        (error "conflicting operation name in compose-protocols" name op-name))
      (hash-put! seen op-name #t)
      (set! merged (cons pair merged))))
  (wrap-protocol name (reverse! merged)))

;; Invoke an operation, returning (values result updated-protocol) with
;; immutable candidate/effective cache updates preserved (zero allocation on warm hits).
(def (protocol-call (protocol : object) (op-name : :symbol) . args)
  (def desc (require-protocol-desc protocol))
  (def entry (lookup-op-entry-in desc op-name))
  (defvalues (result next-mm) (apply disp.call (op-entry-generic entry) args))
  (values result (update-protocol-entry-with protocol desc op-name entry next-mm)))

;; Direct invocation returning only the result value (skips successor wrapping).
(def (protocol-invoke (protocol : object) (op-name : :symbol) . args)
  (def desc (require-protocol-desc protocol))
  (def entry (lookup-op-entry-in desc op-name))
  (let-values (((result _) (apply disp.call (op-entry-generic entry) args)))
    result))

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
  (def entries (protocol-desc-entries (require-protocol-desc protocol)))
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

;;; 5. Convention-Parameterized Generic Functions (Accepter + Combiner + Invoker)
;;; Binds any `CallingConvention.` with any list-dispatching generic (`disp.multimethod`
;;; or `SpecializerGeneric.`) so callers invoke through the convention's `.accepter`.
(define-type (GenericWithConvention @ Type.)
  .element?: (lambda (value)
               (and (object? value)
                    (.has? value .type) (eq? (.@ value .type) @)
                    (.has? value convention) (calling-convention? (.@ value convention))
                    (.has? value dispatch-list) (procedure? (.@ value dispatch-list))
                    (.has? value entry) (procedure? (.@ value entry)))))

(define-type (GenericWithConvention. @ [] convention dispatch-list entry)
  .type: GenericWithConvention)

(def (generic-with-convention? value) => :boolean
  (if (element? GenericWithConvention value) #t #f))

(def (make-generic-with-convention (convention : object) (dispatch-list : :procedure))
  (unless (calling-convention? convention)
    (error "expected CallingConvention" convention))
  (def entry (adapt-dispatcher convention dispatch-list))
  (.o (:: @ GenericWithConvention.)
      (convention := convention)
      (dispatch-list := dispatch-list)
      (entry := entry)))

;; Return the callable entry point shaped by the convention's `.accepter`
;; (e.g. curried `(((fn x) y) ...)` or uncurried `(fn x y key: val)`).
(def (convention-generic-call (gw : object)) => :procedure
  (unless (generic-with-convention? gw)
    (error "expected GenericWithConvention" gw))
  (let (fn (.@ gw entry))
    (using (fn :- :procedure) fn)))

(def (convention-generic-invoke (gw : object) . raw-args)
  (apply (convention-generic-call gw) raw-args))

;;; 6. POO MethodCombination -> CLOS Long Method Combination Adapter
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

(extern namespace: clan/poo/mop/clos/objects make-synthetic-effective-method)
(def (clos-make-method-adapter (thunk : :procedure))
  (make-synthetic-effective-method thunk))

;;; 7. Racket-Style Declarative Macros for Protocols, Retroactive Extensions & Combinations
(defrules defprotocol (->)
  ((_ name ((op-name (in-type ...) -> out-type precedence: prec opts ...) ...))
   (def name
     (make-protocol 'name
       (list (protocol-operation 'op-name (list in-type ...) out-type prec opts ...) ...)))))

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

(defrules defcombination ()
  ((_ name ((group-name matchers opts ...) ...) compose-expr)
   (def name
     (proto.qualified-method-combination 'name
       (list (proto.qualifier-group 'group-name matchers opts ...) ...)
       compose-expr))))
