;;; Bidirectional bridge between POO Type descriptors and Gerbil v0.19.1 native types:
;;; - ClassType. and InterfaceType. nominal bridges
;;; - StructRecord. staged first-class descriptors over compiled defstruct/defclass carriers
;;; - defrecord, defrecord-template, and defrecord-instance single-source-of-truth macros
;;; - Native Gerbil v0.19.1 interfaces (PooObject, PooType, PooCodec, PooLens) and extensions

(define-type (ClassType. @ Type. class-type)
  .gerbil-type: class-type
  final?: (class-type-final? class-type)
  slots: (class-type-slot-list class-type)
  .element?: (lambda (x) (class-instance? class-type x))
  .validate: (lambda (x) (if (class-instance? class-type x) x (raise-type-error @ x)))
  .diagnose-shape: (lambda (x location (_check-field diagnose-structure))
                     (if (class-instance? class-type x)
                       '()
                       [(.o kind: 'class-type-mismatch path: location expected: class-type)]))
  .diagnose: (lambda (x location)
               (if (class-instance? class-type x)
                 '()
                 [(.o kind: 'class-type-mismatch path: location expected: class-type)])))

(def (ClassType (type-descriptor : :class) (sexp #f))
  (def label (or sexp `(ClassType ,(class-type-id type-descriptor))))
  {(:: @ ClassType.) class-type: type-descriptor sexp: label})

;; Extract the short method name from a v0.19.1 interface-descriptor-methods entry,
;; e.g. `(HashTable::ref Table::template::ref)` -> `ref`.
(def (interface-method-name entry) => :symbol
  (def raw (symbol->string (if (pair? entry) (car entry) entry)))
  (def len (string-length raw))
  (let loop ((i (fx- len 2)))
    (cond
     ((fx< i 0) (string->symbol raw))
     ((and (char=? (string-ref raw i) #\:)
           (char=? (string-ref raw (fx+ i 1)) #\:))
      (string->symbol (substring raw (fx+ i 2) len)))
     (else (loop (fx- i 1))))))

(define-type (InterfaceType. @ Type. interface-descriptor)
  .gerbil-type: interface-descriptor
  wrapper-type: (interface-descriptor-type interface-descriptor)
  methods: (map interface-method-name (interface-descriptor-methods interface-descriptor))
  .element?: (lambda (x) (satisfies? interface-descriptor x))
  .validate: (lambda (x) (if (satisfies? interface-descriptor x) x (raise-type-error @ x)))
  .diagnose-shape: (lambda (x location (_check-field diagnose-structure))
                     (if (satisfies? interface-descriptor x)
                       '()
                       [(.o kind: 'interface-mismatch path: location expected: interface-descriptor)]))
  .diagnose: (lambda (x location)
               (if (satisfies? interface-descriptor x)
                 '()
                 [(.o kind: 'interface-mismatch path: location expected: interface-descriptor)])))

(def (InterfaceType (descriptor :~ interface-descriptor?) (sexp #f))
  (def label (or sexp `(InterfaceType ,(class-type-id (interface-descriptor-type descriptor)))))
  {(:: @ InterfaceType.) interface-descriptor: descriptor sexp: label})

;; Project a POO Type descriptor to its underlying Gerbil v0.19.1 native type descriptor,
;; or #f when the Type is purely structural / custom without a native carrier.
(def (type-gerbil-descriptor type)
  (and (object? type)
       (.slot? type '.gerbil-type)
       (.ref type '.gerbil-type)))

;; Project any POO Type (Record, Class, StructRecord, ObjectContract, Sum, Nullable, ...)
;; into a predicate suitable for Gerbil v0.19.1 `:~` contracts.
(def (type-predicate type) => :procedure
  (validate Type type)
  (cut element? type <>))

;; Project any POO Type into a boundary normalizer/validator procedure.
(def (type-contract-validator type) => :procedure
  (validate Type type)
  (cut validate type <>))

;; Controlled nominal subclass check for native Gerbil class carriers only.
;; Dynamic open prototypes do not claim nominal subclassing.
(def (nominal-class-subtype? source target) => :boolean
  (let ((src (type-gerbil-descriptor source))
        (tgt (type-gerbil-descriptor target)))
    (if (and (class-type? src) (class-type? tgt) (subclass? src tgt)) #t #f)))

;;; Staged First-Class StructRecord Descriptors
;;; Binds a compiled Gerbil v0.19.1 defstruct/defclass carrier to a complete
;;; first-class POO descriptor (validation, diagnostics, JSON/binary codecs,
;;; struct-copy lenses, POO object projection, and finite row-syntax projection).

(defstruct struct-field-spec
  ((name :- :symbol)
   (type :- object)
   (accessor :- :procedure)
   (mutator :- :procedure)
   (default? :- :boolean)
   default-value
   (optional? :- :boolean))
  final: #t)

(def (parse-struct-field-decl (klass : :class) (slot-names : :list) decl) => struct-field-spec
  (unless (and (list? decl) (pair? decl) (pair? (cdr decl)) (symbol? (car decl)))
    (error "StructRecord field declaration must be (name type [options ...])" decl))
  (def name (car decl))
  (def ftype (cadr decl))
  (unless (memq name slot-names)
    (error "StructRecord field is not a slot of class" name (class-type-name klass)))
  (validate Type ftype)
  (def opts (plist->alist (cddr decl)))
  (def default-entry (assq default: opts))
  (def optional? (let (entry (assq optional?: opts)) (and entry (cdr entry) #t)))
  (make-struct-field-spec
    name ftype
    (make-class-slot-accessor klass name)
    (make-class-slot-mutator klass name)
    (and default-entry #t)
    (if default-entry (cdr default-entry) #f)
    (if optional? #t #f)))

(def (rebind-inherited-field-spec (klass : :class) (spec :- struct-field-spec)) => struct-field-spec
  (make-struct-field-spec
    spec.name spec.type
    (make-class-slot-accessor klass spec.name)
    (make-class-slot-mutator klass spec.name)
    spec.default? spec.default-value spec.optional?))

(def (merge-struct-field-specs (klass : :class) (supers : :list) (direct-decls : :list)) => :list
  (def slot-names (class-type-slot-list klass))
  (def inherited
    (append-map
      (lambda (sup)
        (unless (and (object? sup) (.slot? sup 'field-specs))
          (error "StructRecord super must be a StructRecord descriptor" sup))
        (map (cut rebind-inherited-field-spec klass <>) (.@ sup field-specs)))
      supers))
  (def direct (map (cut parse-struct-field-decl klass slot-names <>) direct-decls))
  (def merged
    (let loop ((rest (append inherited direct)) (acc []))
      (match rest
        ([] (reverse acc))
        ([spec . tail]
         (using (spec :- struct-field-spec)
           (if (ormap (lambda (existing)
                        (using (existing :- struct-field-spec)
                          (eq? existing.name spec.name)))
                      acc)
             (loop tail
                   (map (lambda (existing)
                          (using (existing :- struct-field-spec)
                            (if (eq? existing.name spec.name) spec existing)))
                        acc))
             (loop tail (cons spec acc))))))))
  merged)

(def (struct-field-value-ok? (spec :- struct-field-spec) val) => :boolean
  (if (or (and spec.optional? (not val))
          (element? spec.type val))
    #t #f))

(def (struct-field-validate (spec :- struct-field-spec) val)
  (if (and spec.optional? (not val)) #f (validate spec.type val)))

(def (struct-record-slots-object (specs : :list))
  (object<-alist
    (map (lambda (spec)
           (using (spec :- struct-field-spec)
             (cons spec.name
                   (cond
                    ((and spec.default? spec.optional?)
                     (RecordSlot spec.type default: spec.default-value optional: #t))
                    (spec.default?
                     (RecordSlot spec.type default: spec.default-value))
                    (spec.optional?
                     (RecordSlot spec.type optional: #t))
                    (else (RecordSlot spec.type))))))
         specs)))

(def (default-struct-constructor (klass : :class) (specs : :list)) => :procedure
  (def width (length specs))
  (lambda vals
    (unless (fx= (length vals) width)
      (error "StructRecord constructor arity mismatch" (class-type-name klass) width (length vals)))
    (let (inst (new-instance klass))
      (for-each (lambda (spec val)
                  (using (spec :- struct-field-spec)
                    (spec.mutator inst val)))
                specs vals)
      inst)))

(define-type (StructRecord. @ ClassType. class-type field-specs constructor sealed)
  .gerbil-type: class-type
  sealed: (class-type-final? class-type)
  effective-slots: (struct-record-slots-object field-specs)
  slots: effective-slots
  .element?:
  (lambda (x)
    (and (class-instance? class-type x)
         (let loop ((rest field-specs))
           (or (null? rest)
               (using (spec (car rest) :- struct-field-spec)
                 (and (struct-field-value-ok? spec (spec.accessor x))
                      (loop (cdr rest))))))))
  .diagnose-shape:
  (lambda (x location (check-field diagnose-structure))
    (if (not (class-instance? class-type x))
      [(.o kind: 'class-type-mismatch path: location expected: class-type)]
      (append-map
        (lambda (spec)
          (using (spec :- struct-field-spec)
            (let ((val (spec.accessor x))
                  (fpath (append location (list spec.name))))
              (if (and spec.optional? (not val))
                '()
                (check-field spec.type val fpath)))))
        field-specs)))
  .diagnose:
  (lambda (x location)
    (.diagnose-shape x location diagnose-value))
  .validate:
  (lambda (x)
    (unless (class-instance? class-type x)
      (raise-type-error @ x (.diagnose-shape x '())))
    (let loop ((rest field-specs) (changed? #f) (vals []))
      (match rest
        ([]
         (if (not changed?)
           x
           (let (copy (struct-copy x))
             (for-each (lambda (spec val)
                         (using (spec :- struct-field-spec)
                           (spec.mutator copy val)))
                       field-specs (reverse vals))
             copy)))
        ([spec . tail]
         (using (spec :- struct-field-spec)
           (let* ((orig (spec.accessor x))
                  (checked (struct-field-validate spec orig)))
             (loop tail (or changed? (not (eq? checked orig))) (cons checked vals))))))))
  .sexp<-:
  (lambda (x)
    (unless (class-instance? class-type x) (raise-type-error @ x))
    (cons (class-type-name class-type)
          (map (lambda (spec)
                 (using (spec :- struct-field-spec)
                   (let (val (spec.accessor x))
                     (if (and spec.optional? (not val))
                       #f
                       (.call spec.type .sexp<- val)))))
               field-specs)))
  .json<-:
  (lambda (x)
    (unless (class-instance? class-type x) (raise-type-error @ x))
    (walist
      (with-list-builder (emit)
        (for-each
          (lambda (spec)
            (using (spec :- struct-field-spec)
              (let (val (spec.accessor x))
                (unless (or (and spec.optional? (not val))
                            (and spec.default? (equal? val spec.default-value)))
                  (emit (cons (symbol->string spec.name) (.call spec.type .json<- val)))))))
          field-specs))))
  .<-json:
  (lambda (j)
    (unless (hash-table? j) (raise-type-error @ j))
    (apply constructor
           (map (lambda (spec)
                  (using (spec :- struct-field-spec)
                    (let* ((key (symbol->string spec.name))
                           (raw (hash-ref j key absent-value)))
                      (cond
                       ((not (eq? raw absent-value))
                        (struct-field-validate spec (.call spec.type .<-json raw)))
                       (spec.default? spec.default-value)
                       (spec.optional? #f)
                       (else (error "Missing slot in json" spec.name j))))))
                field-specs)))
  .string<-: (compose string<-json .json<-)
  .<-string: (compose .<-json json<-string)
  .marshal:
  (lambda (x port)
    (unless (class-instance? class-type x) (raise-type-error @ x))
    (for-each
      (lambda (spec)
        (using (spec :- struct-field-spec)
          (let (val (spec.accessor x))
            (cond
             ((or spec.optional? spec.default?)
              (if (or (and spec.optional? (not val))
                      (and spec.default? (equal? val spec.default-value)))
                (write-u8 0 port)
                (begin
                  (write-u8 1 port)
                  (.call spec.type .marshal val port))))
             (else (.call spec.type .marshal val port))))))
      field-specs))
  .unmarshal:
  (lambda (port)
    (apply constructor
           (map (lambda (spec)
                  (using (spec :- struct-field-spec)
                    (if (or spec.optional? spec.default?)
                      (match (read-u8 port)
                        (0 (if spec.default? spec.default-value #f))
                        (1 (struct-field-validate spec (.call spec.type .unmarshal port))))
                      (struct-field-validate spec (.call spec.type .unmarshal port)))))
                field-specs)))
  .bytes<-: (u8vector<-<-marshal .marshal)
  .<-bytes: (<-u8vector<-unmarshal .unmarshal)
  .tuple-list<-:
  (lambda (x)
    (unless (class-instance? class-type x) (raise-type-error @ x))
    (map (lambda (spec) (using (spec :- struct-field-spec) (spec.accessor x))) field-specs))
  .<-tuple-list:
  (lambda (vals)
    (unless (and (list? vals) (fx= (length vals) (length field-specs)))
      (raise-type-error @ vals))
    (apply constructor (map struct-field-validate field-specs vals)))
  .tuple<-: (compose list->vector .tuple-list<-)
  .<-tuple: (compose .<-tuple-list vector->list)
  ;; Bidirectional Class-style <-> Typeclass-style projection between native
  ;; Gerbil structs and open POO prototype objects.
  .object<-:
  (lambda (x)
    (unless (class-instance? class-type x) (raise-type-error @ x))
    (object<-alist
      (map (lambda (spec)
             (using (spec :- struct-field-spec)
               (cons spec.name (spec.accessor x))))
           field-specs)))
  .<-object:
  (lambda (obj)
    (unless (object? obj) (raise-type-error @ obj))
    (apply constructor
           (map (lambda (spec)
                  (using (spec :- struct-field-spec)
                    (cond
                     ((.slot? obj spec.name)
                      (struct-field-validate spec (.ref obj spec.name)))
                     (spec.default? spec.default-value)
                     (spec.optional? #f)
                     (else (raise-type-error @ obj [(.o kind: 'missing-field path: (list spec.name))])))))
                field-specs)))
  ;; Pure functional field Lens backed by Gerbil v0.19.1 struct-copy.
  .field-lens:
  (lambda (name)
    (unless (symbol? name) (error "StructRecord field name must be a symbol" name))
    (def found
      (let loop ((rest field-specs))
        (cond
         ((null? rest) #f)
         ((eq? (struct-field-spec-name (car rest)) name) (car rest))
         (else (loop (cdr rest))))))
    (unless found (error "Unknown StructRecord field" name @))
    (using (spec found :- struct-field-spec)
      (lens-of-get-set
        (lambda (s)
          (unless (class-instance? class-type s) (raise-type-error @ s))
          (spec.accessor s))
        (lambda (v s)
          (unless (class-instance? class-type s) (raise-type-error @ s))
          (let ((checked (struct-field-validate spec v))
                (copy (struct-copy s)))
            (spec.mutator copy checked)
            copy)))))
  .row-syntax:
  (lambda ()
    (list 'Record
          (map (lambda (spec)
                 (using (spec :- struct-field-spec)
                   (list spec.name
                         (poo-type->row-syntax spec.type)
                         (if spec.optional? 'optional 'required))))
               field-specs)
          (if sealed 'closed 'open))))

(def (StructRecord (klass : :class) constructor (field-decls : :list)
                   supers: (supers : :list := [])
                   sealed: (sealed-opt 'default)
                   sexp: (sexp #f))
  (def specs (merge-struct-field-specs klass supers field-decls))
  (def ctor (if constructor
              (using (constructor : :procedure) constructor)
              (default-struct-constructor klass specs)))
  (def sealed? (if (eq? sealed-opt 'default) (class-type-final? klass) (and sealed-opt #t)))
  (def label (or sexp `(StructRecord ,(class-type-name klass)
                         ,@(map (lambda (spec)
                                  (using (spec :- struct-field-spec)
                                    (list spec.name (.@ spec.type sexp))))
                                specs))))
  {(:: @ (cons supers StructRecord.))
   class-type: klass
   field-specs: specs
   constructor: ctor
   sealed: sealed?
   sexp: label})

;; Recognize any first-class POO Record. or StructRecord. descriptor.
(def (record-type? x) => :boolean
  (if (and (object? x)
           (let (cpl (compute-precedence-list! x))
             (or (memq Record. cpl) (memq StructRecord. cpl))))
    #t #f))

;; Checked keyword constructor for any StructRecord., applying declared defaults
;; and validating every field before constructing the native Gerbil instance.
(def (make-struct-record (desc : object) . plist)
  (unless (memq StructRecord. (compute-precedence-list! desc))
    (error "StructRecord descriptor required" desc))
  (def specs (.@ desc field-specs))
  (def entries (plist->alist plist))
  (def known (map struct-field-spec-name specs))
  (for-each (lambda (entry)
              (def key (make-symbol (car entry)))
              (unless (memq key known)
                (error "Unknown StructRecord keyword argument" key desc)))
            entries)
  (apply (.@ desc constructor)
         (map (lambda (spec)
                (using (spec :- struct-field-spec)
                  (let (found (assq (make-keyword spec.name) entries))
                    (cond
                     (found (struct-field-validate spec (cdr found)))
                     (spec.default? spec.default-value)
                     (spec.optional? #f)
                     (else (error "Missing required StructRecord field" spec.name desc))))))
              specs)))

;;; Single-Source-of-Truth Compile-Time Record Macros
;;; - defrecord: emits native defstruct/defclass with projected static contracts + Name. StructRecord.
;;; - defrecord-template / defrecord-instance: parametric records on Gerbil v0.19.1 deftemplate/definstance.

(begin-syntax
  ;; Conservative sound projection from POO Type syntax to Gerbil v0.19.1 static
  ;; field contracts. Every inhabitant of the POO Type satisfies the projected
  ;; Gerbil contract; complex or user-defined Types fall back safely to :t.
  (def (poo-type->gerbil-type-syntax stx (tparams '()))
    (cond
     ((and (identifier? stx)
           (ormap (lambda (tp) (bound-identifier=? stx tp)) tparams))
      stx)
     ((identifier? stx)
      (case (syntax-e stx)
        ((Integer UInt UInt256 JsInt) #':integer)
        ((Real Rational) #':real)
        ((Float) #':flonum)
        ((Number) #':number)
        ((String) #':string)
        ((Symbol) #':symbol)
        ((Keyword) #':keyword)
        ((Bool True False) #':boolean)
        ((Bytes Bytes32 Bytes64) #':u8vector)
        ((Null) #':null)
        ((Unit) #':void)
        (else #':t)))
     (else
      (syntax-case stx ()
        ((head arg ...)
         (if (identifier? #'head)
           (case (syntax-e #'head)
             ((UIntN IntN IntegerRange Z/) #':integer)
             ((BytesN) #':u8vector)
             ((Nullable OrFalse)
              (syntax-case stx ()
                ((_ inner)
                 (with-syntax ((t (poo-type->gerbil-type-syntax #'inner tparams)))
                   #'(core.Maybe t)))
                (_ #':t)))
             ((Pair) #':pair)
             ((Tuple) #':vector)
             ((List) #':list)
             ((Function Fun CaseFunction) #':procedure)
             (else #':t))
           #':t))
        (_ #':t)))))

  ;; Parse one defrecord field: (name : PooType [:= default] [default: expr] [optional?: bool] [gerbil-type: T])
  ;; Returns (values name-stx poo-type-stx gerbil-type-stx has-default? default-stx optional?-stx).
  (def (parse-defrecord-field stx (tparams '()))
    (syntax-case stx (:)
      ((name : poo-type . rest)
       (begin
         (unless (identifier? #'name)
           (raise-syntax-error #f "defrecord field name must be an identifier" stx #'name))
         (let loop ((items (syntax->list #'rest))
                    (has-default? #f) (default-stx #'#f)
                    (optional?-stx #'#f) (explicit-gt #f))
           (cond
            ((null? items)
             (let* ((base-gt (or explicit-gt (poo-type->gerbil-type-syntax #'poo-type tparams)))
                    (final-gt (if (syntax-e optional?-stx)
                                (with-syntax ((t base-gt)) #'(core.Maybe t))
                                base-gt)))
               (values #'name #'poo-type final-gt has-default? default-stx optional?-stx)))
            ((null? (cdr items))
             (raise-syntax-error #f "defrecord field option missing value" stx (car items)))
            (else
             (let ((kw (syntax-e (car items)))
                   (val (cadr items))
                   (tail (cddr items)))
               (cond
                ((or (eq? kw ':=) (eq? kw default:))
                 (loop tail #t val optional?-stx explicit-gt))
                ((eq? kw optional?:)
                 (loop tail has-default? default-stx val explicit-gt))
                ((eq? kw gerbil-type:)
                 (loop tail has-default? default-stx optional?-stx val))
                (else
                 (raise-syntax-error #f "Unknown defrecord field option" stx (car items))))))))))
      (_ (raise-syntax-error #f "Invalid defrecord field syntax; expected (name : PooType ...)" stx))))

  (def (parse-defrecord-options opts)
    (let loop ((items (syntax->list opts))
               (sealed-opt 'default) (class? #f) (transparent? #t))
      (cond
       ((null? items) (values sealed-opt class? transparent?))
       ((null? (cdr items))
        (raise-syntax-error #f "defrecord option missing value" opts (car items)))
       (else
        (let ((kw (syntax-e (car items)))
              (val (syntax-e (cadr items)))
              (tail (cddr items)))
          (cond
           ((eq? kw sealed:) (loop tail (and val #t) class? transparent?))
           ((eq? kw class:) (loop tail sealed-opt (and val #t) transparent?))
           ((eq? kw transparent:) (loop tail sealed-opt class? (and val #t)))
           (else (raise-syntax-error #f "Unknown defrecord option" opts (car items)))))))))

  (def (build-field-decl-syntax name poo-type has-default? default-stx optional?-stx)
    (with-syntax ((name name) (poo-type poo-type)
                  (defv default-stx) (opt? optional?-stx))
      (if has-default?
        #'(list 'name poo-type default: defv optional?: opt?)
        #'(list 'name poo-type optional?: opt?)))))

(defsyntax (defrecord stx)
  (syntax-case stx ()
    ((_ header (field-spec ...) opt ...)
     (let*-values (((name parents)
                    (syntax-case #'header ()
                      ((n p ...) (values #'n (syntax->list #'(p ...))))
                      (n (identifier? #'n) (values #'n '()))
                      (_ (raise-syntax-error #f "Invalid defrecord header" stx #'header))))
                   ((sealed-opt class-opt? transparent?) (parse-defrecord-options #'(opt ...))))
       (let* ((use-class? (or class-opt? (> (length parents) 1)))
              (sealed? (if (eq? sealed-opt 'default) (not use-class?) sealed-opt))
              (parsed (map (lambda (f)
                             (let-values (((fn pt gt hd? dv opt?) (parse-defrecord-field f)))
                               (list fn pt gt hd? dv opt?)))
                           (syntax->list #'(field-spec ...))))
              (gerbil-fields (map (lambda (p)
                                    (with-syntax ((fn (list-ref p 0)) (gt (list-ref p 2)))
                                      #'(fn : gt)))
                                  parsed))
              (field-decls (map (lambda (p)
                                  (build-field-decl-syntax
                                    (list-ref p 0) (list-ref p 1)
                                    (list-ref p 3) (list-ref p 4) (list-ref p 5)))
                                parsed))
              (type-desc (stx-identifier name name "::t"))
              (ctor-id (stx-identifier name "make-" name))
              (poo-desc (stx-identifier name name "."))
              (parent-descs (map (lambda (p) (stx-identifier p p ".")) parents))
              (def-header (if (null? parents) name (cons name parents))))
         (with-syntax ((def-header def-header)
                       ((gfield ...) gerbil-fields)
                       ((fdecl ...) field-decls)
                       (type-desc type-desc)
                       (ctor-expr (if use-class? #'#f ctor-id))
                       (poo-desc poo-desc)
                       ((pdesc ...) parent-descs)
                       (trans? transparent?))
           (if use-class?
             (if sealed?
               #'(begin
                   (defclass def-header (gfield ...) transparent: trans? final: #t)
                   (def poo-desc
                     (StructRecord type-desc ctor-expr (list fdecl ...)
                                   supers: (list pdesc ...) sealed: #t)))
               #'(begin
                   (defclass def-header (gfield ...) transparent: trans?)
                   (def poo-desc
                     (StructRecord type-desc ctor-expr (list fdecl ...)
                                   supers: (list pdesc ...) sealed: #f))))
             (if sealed?
               #'(begin
                   (defstruct def-header (gfield ...) transparent: trans? final: #t)
                   (def poo-desc
                     (StructRecord type-desc ctor-expr (list fdecl ...)
                                   supers: (list pdesc ...) sealed: #t)))
               #'(begin
                   (defstruct def-header (gfield ...) transparent: trans?)
                   (def poo-desc
                     (StructRecord type-desc ctor-expr (list fdecl ...)
                                   supers: (list pdesc ...) sealed: #f)))))))))))

(defsyntax (defrecord-template stx)
  (syntax-case stx ()
    ((_ tp-form name (field-spec ...) opt ...)
     (let*-values (((tparams)
                    (syntax-case #'tp-form ()
                      ((head p ...)
                       (and (identifier? #'head) (eq? (syntax-e #'head) '@method))
                       (syntax->list #'(p ...)))
                      ((p ...) (syntax->list #'(p ...)))
                      (_ (raise-syntax-error #f "defrecord-template expects {T ...} or (T ...) type parameters" stx #'tp-form))))
                   ((sealed-opt _class-opt? transparent?) (parse-defrecord-options #'(opt ...))))
       (unless (and (identifier? #'name) (pair? tparams) (andmap identifier? tparams))
         (raise-syntax-error #f "defrecord-template expects type parameter identifiers and template name" stx))
       (let* ((sealed? (if (eq? sealed-opt 'default) #t sealed-opt))
              (parsed (map (lambda (f)
                             (let-values (((fn pt gt hd? dv opt?) (parse-defrecord-field f tparams)))
                               (list fn pt gt hd? dv opt?)))
                           (syntax->list #'(field-spec ...))))
              (gerbil-fields (map (lambda (p)
                                    (with-syntax ((fn (list-ref p 0)) (gt (list-ref p 2)))
                                      #'(fn : gt)))
                                  parsed))
              (field-decls (map (lambda (p)
                                  (build-field-decl-syntax
                                    (list-ref p 0) (list-ref p 1)
                                    (list-ref p 3) (list-ref p 4) (list-ref p 5)))
                                parsed))
              (factory-id (stx-identifier #'name #'name ".")))
         (with-syntax (((tp ...) tparams)
                       (name #'name)
                       (factory-id factory-id)
                       ((gfield ...) gerbil-fields)
                       ((fdecl ...) field-decls)
                       (trans? transparent?))
           (if sealed?
             #'(begin
                 (deftemplate (core.@method tp ...) name
                   (struct () (gfield ...) transparent: trans? final: #t))
                 (def (factory-id (klass : :class) (ctor : :procedure) tp ...)
                   (StructRecord klass ctor (list fdecl ...) sealed: #t)))
             #'(begin
                 (deftemplate (core.@method tp ...) name
                   (struct () (gfield ...) transparent: trans?))
                 (def (factory-id (klass : :class) (ctor : :procedure) tp ...)
                   (StructRecord klass ctor (list fdecl ...) sealed: #f))))))))))

(defsyntax (defrecord-instance stx)
  (syntax-case stx ()
    ((_ inst-name (tmpl-name arg ...))
     (begin
       (unless (and (identifier? #'inst-name) (identifier? #'tmpl-name))
         (raise-syntax-error #f "defrecord-instance expects instance and template identifiers" stx))
       (let* ((pairs (map (lambda (a)
                            (syntax-case a (:)
                              ((gt : pt) (cons #'gt #'pt))
                              (pt (cons (poo-type->gerbil-type-syntax #'pt) #'pt))))
                          (syntax->list #'(arg ...))))
              (gargs (map car pairs))
              (pargs (map cdr pairs))
              (type-desc (stx-identifier #'inst-name #'inst-name "::t"))
              (ctor-id (stx-identifier #'inst-name "make-" #'inst-name))
              (poo-desc (stx-identifier #'inst-name #'inst-name "."))
              (factory-id (stx-identifier #'tmpl-name #'tmpl-name ".")))
         (with-syntax ((inst-name #'inst-name)
                       (tmpl-name #'tmpl-name)
                       ((garg ...) gargs)
                       ((parg ...) pargs)
                       (type-desc type-desc)
                       (ctor-id ctor-id)
                       (poo-desc poo-desc)
                       (factory-id factory-id))
           #'(begin
               (definstance inst-name (tmpl-name garg ...))
               (def poo-desc (factory-id type-desc ctor-id parg ...)))))))))

;;; Native Gerbil v0.19.1 Interfaces & Extension Methods for POO Protocols
;;; Provides compiled interface vtable dispatch and dotted method calls over
;;; POO objects, type descriptors, codecs, and lenses without breaking open
;;; prototype semantics or slot-read observation.

(interface PooObject
  (ref (slot : :symbol)) => :t
  (slot? (slot : :symbol)) => :boolean
  (all-slots) => :list
  (revision) => :fixnum)

(implement PooObject object
  (ref (lambda (self slot) (.ref self slot)))
  (slot? (lambda (self slot) (if (.slot? self slot) #t #f)))
  (all-slots (lambda (self)
               (let (xs (.all-slots self))
                 (using (xs : :list) xs))))
  (revision (lambda (self) (object-revision self))))

(definterface-extension-method PooObject (get-or self (slot : :symbol) default)
  (if (self.slot? slot) (self.ref slot) default))

(definterface-extension-method PooObject (alist self) => :list
  (map (lambda (slot) (cons slot (self.ref slot))) (self.all-slots)))

(definterface-extension-method PooObject (instantiated? self) => :boolean
  (let (raw (interface-instance-object self))
    (if (and (object? raw) (object-instantiated? raw)) #t #f)))

(interface PooType
  (element? value) => :boolean
  (validate value) => :t
  (diagnose value (path : :list)) => :list
  (sexp) => :t)

(implement PooType object
  (element? (lambda (self value) (if (element? self value) #t #f)))
  (validate (lambda (self value) (validate self value)))
  (diagnose (lambda (self value path)
              (let (issues (diagnose-value self value path))
                (using (issues : :list) issues))))
  (sexp (lambda (self) (.ref self 'sexp))))

(definterface-extension-method PooType (predicate self) => :procedure
  (lambda (v) (self.element? v)))

(definterface-extension-method PooType (validator self) => :procedure
  (lambda (v) (self.validate v)))

(definterface-extension-method PooType (gerbil-type self)
  (type-gerbil-descriptor (interface-instance-object self)))

(definterface-extension-method PooType (valid? self value) => :boolean
  (null? (self.diagnose value '())))

(interface (PooCodec PooType)
  (json<- value) => :t
  (<-json j) => :t
  (bytes<- value) => :u8vector
  (<-bytes (b : :u8vector)) => :t)

(implement PooCodec object
  (json<- (lambda (self value) (json<- self value)))
  (<-json (lambda (self j) (<-json self j)))
  (bytes<- (lambda (self value)
             (let (b (.call self .bytes<- value))
               (using (b : :u8vector) b))))
  (<-bytes (lambda (self b) (.call self .<-bytes b))))

(definterface-extension-method PooCodec (string<- self value)
  (string<-json (self.json<- value)))

(definterface-extension-method PooCodec (<-string self (s : :string))
  (self.<-json (json<-string s)))

(definterface-extension-method PooCodec (roundtrip-bytes self value)
  (self.<-bytes (self.bytes<- value)))

(definterface-extension-method PooCodec (valid? self value) => :boolean
  (null? (self.diagnose value '())))

(definterface-extension-method PooCodec (gerbil-type self)
  (type-gerbil-descriptor (interface-instance-object self)))

(interface PooLens
  (get state) => :t
  (set value state) => :t)

(implement PooLens object
  (get (lambda (self state) (.call Lens .get self state)))
  (set (lambda (self value state) (.call Lens .set self value state))))

(definterface-extension-method PooLens (modify self (f : :procedure) state)
  (self.set (f (self.get state)) state))

(definterface-extension-method PooLens (compose-lens self (inner : PooLens)) => PooLens
  (PooLens (lens-of-get-set
             (lambda (s) (inner.get (self.get s)))
             (lambda (v s) (self.set (inner.set v (self.get s)) s)))))
