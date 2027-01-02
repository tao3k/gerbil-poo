;;; Open prototype records (Record.) and compiled nominal records (StructRecord., defrecord*).

;; Explicit Record. prototype extending Class. with typed per-field lenses and
;; canonical finite row-syntax projection.
(define-type (Record. @ Class.)
  .field-lens:
  (lambda (name)
    (unless (symbol? name) (error "Record field name must be a symbol" name))
    (def eff (.@ @ effective-slots))
    (unless (.slot? eff name) (error "Unknown Record field" name @))
    (def slot (.ref eff name))
    (def field-type (and (.slot? slot 'type) (.@ slot type)))
    (lens-of-get-set
      (lambda (obj)
        (unless (object? obj) (raise-type-error @ obj))
        (.ref obj name))
      (lambda (val obj)
        (unless (object? obj) (raise-type-error @ obj))
        (.cc obj name (if field-type (validate field-type val) val)))))
  .row-syntax:
  (lambda ()
    (def eff (.@ @ effective-slots))
    (def fields
      (map (lambda (name)
             (def slot (.ref eff name))
             (def ftype (if (.slot? slot 'type) (poo-type->row-syntax (.@ slot type)) 'Any))
             (def presence (if (and (.slot? slot 'optional) (.@ slot optional)) 'optional 'required))
             (list name ftype presence))
           (.all-slots eff)))
    (list 'Record fields (if (.@ @ sealed) 'closed 'open))))

;; Normalize declared Record options into the existing effective Slot metadata.
(def (RecordSlot type . options)
  (validate Type type)
  (object<-alist
   (acons 'type type
          (map (match <> ([k . v] (cons (make-symbol k) v))) (plist->alist options)))))

;; Record inherits effective Class slots through existing C3 prototype composition.
;; Supports an optional boolean `sealed:` policy while remaining compatible with
;; a field literally named `sealed: [Type ...]`.
(def (Record . args)
  (def supers (if (or (null? args) (keyword? (car args))) [] (pop! args)))
  (def raw-entries (plist->alist args))
  (def sealed-val #f)
  (def sealed-set? #f)
  (def field-specs
    (let loop ((rest raw-entries) (acc []))
      (match rest
        ([] (reverse acc))
        ([[kw . spec] . tail]
         (if (and (eq? kw sealed:) (boolean? spec))
           (begin (set! sealed-val spec) (set! sealed-set? #t) (loop tail acc))
           (loop tail (cons (cons kw spec) acc)))))))
  (def normalized
    (map (match <> ([kw type . options]
                    (cons (make-symbol kw) (apply RecordSlot type options))))
         field-specs))
  (def base
    {(:: @ (cons supers Record.))
     sexp: `(Record ,@(append-map
                        (match <> ([kw type . options]
                                   (list kw (cons (.@ type sexp) options))))
                        field-specs))
     slots: =>.+ (object<-alist normalized)})
  (if sealed-set? (.cc base sealed: sealed-val) base))

;;; Staged First-Class StructRecord Descriptors & Single-Source-of-Truth Macros
;;; Inherits StagedType. (ClassType. + methods.bytes<-marshal + methods.string<-json)
;;; so codecs, diagnostics, and custom MOP extensions compose via POO inheritance.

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
  (let loop ((rest (append inherited direct)) (acc []))
    (match rest
      ([] (reverse acc))
      ([spec . tail]
       (using (spec :- struct-field-spec)
         (if (ormap (lambda (existing)
                      (using (existing :- struct-field-spec) (eq? existing.name spec.name)))
                    acc)
           (loop tail
                 (map (lambda (existing)
                        (using (existing :- struct-field-spec)
                          (if (eq? existing.name spec.name) spec existing)))
                      acc))
           (loop tail (cons spec acc))))))))

(def (build-field-table (specs : :list))
  (def tbl (make-hash-table-eq size: (max 1 (length specs))))
  (for-each (lambda (spec)
              (using (spec :- struct-field-spec)
                (hash-put! tbl spec.name spec)))
            specs)
  tbl)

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
                    (spec.default? (RecordSlot spec.type default: spec.default-value))
                    (spec.optional? (RecordSlot spec.type optional: #t))
                    (else (RecordSlot spec.type))))))
         specs)))

(def (default-struct-constructor (klass : :class) (specs : :list)) => :procedure
  (def width (length specs))
  (lambda vals
    (unless (fx= (length vals) width)
      (error "StructRecord constructor arity mismatch" (class-type-name klass) width (length vals)))
    (let (inst (new-instance klass))
      (for-each (lambda (spec val)
                  (using (spec :- struct-field-spec) (spec.mutator inst val)))
                specs vals)
      inst)))

(define-type (StructRecord. @ StagedType. class-type field-specs constructor sealed)
  sealed: (class-type-final? class-type)
  field-table: (build-field-table field-specs)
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
            (let ((val (spec.accessor x)) (fpath (append location (list spec.name))))
              (if (and spec.optional? (not val)) '() (check-field spec.type val fpath)))))
        field-specs)))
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
                         (using (spec :- struct-field-spec) (spec.mutator copy val)))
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
                     (if (and spec.optional? (not val)) #f (.call spec.type .sexp<- val)))))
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
    (unless (json-object? j) (raise-type-error @ j))
    (apply constructor
           (map (lambda (spec)
                  (using (spec :- struct-field-spec)
                    (let* ((key (symbol->string spec.name))
                           (raw (json-object-ref j key absent-value)))
                      (cond
                       ((not (eq? raw absent-value))
                        (struct-field-validate spec (.call spec.type .<-json raw)))
                       (spec.default? spec.default-value)
                       (spec.optional? #f)
                       (else (error "Missing slot in json" spec.name j))))))
                field-specs)))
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
                (begin (write-u8 1 port) (.call spec.type .marshal val port))))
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
  .object<-:
  (lambda (x)
    (unless (class-instance? class-type x) (raise-type-error @ x))
    (object<-alist
      (map (lambda (spec)
             (using (spec :- struct-field-spec) (cons spec.name (spec.accessor x))))
           field-specs)))
  .<-object:
  (lambda (obj)
    (unless (object? obj) (raise-type-error @ obj))
    (apply constructor
           (map (lambda (spec)
                  (using (spec :- struct-field-spec)
                    (cond
                     ((.slot? obj spec.name) (struct-field-validate spec (.ref obj spec.name)))
                     (spec.default? spec.default-value)
                     (spec.optional? #f)
                     (else (raise-type-error @ obj [(.o kind: 'missing-field path: (list spec.name))])))))
                field-specs)))
  .field-lens:
  (lambda (name)
    (unless (symbol? name) (error "StructRecord field name must be a symbol" name))
    (def found (hash-get field-table name))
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
                   (list spec.name (poo-type->row-syntax spec.type)
                         (if spec.optional? 'optional 'required))))
               field-specs)
          (if sealed 'closed 'open))))

(def (StructRecord (klass : :class) constructor (field-decls : :list)
                   supers: (supers : :list := [])
                   sealed: (sealed-opt 'default)
                   sexp: (sexp #f))
  (def specs (merge-struct-field-specs klass supers field-decls))
  (def ctor (if constructor (using (constructor : :procedure) constructor)
              (default-struct-constructor klass specs)))
  (def sealed? (if (eq? sealed-opt 'default) (class-type-final? klass) (and sealed-opt #t)))
  (def label (or sexp `(StructRecord ,(class-type-name klass)
                         ,@(map (lambda (spec)
                                  (using (spec :- struct-field-spec)
                                    (list spec.name (.@ spec.type sexp))))
                                specs))))
  {(:: @ (cons supers StructRecord.))
   class-type: klass field-specs: specs constructor: ctor sealed: sealed? sexp: label})

(def (record-type? x) => :boolean
  (if (and (object? x)
           (let (cpl (compute-precedence-list! x))
             (or (memq Record. cpl) (memq StructRecord. cpl))))
    #t #f))

(def (make-struct-record (desc : object) . plist)
  (unless (memq StructRecord. (compute-precedence-list! desc))
    (error "StructRecord descriptor required" desc))
  (def specs (.@ desc field-specs))
  (def table (.@ desc field-table))
  (def entries (plist->alist plist))
  (for-each (lambda (entry)
              (def key (make-symbol (car entry)))
              (unless (hash-key? table key)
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

;; Pure functional copy-update over any StructRecord. using native struct-copy
;; and O(1) field-table lookup, validating every updated field.
(def (record-update (desc : object) inst . plist)
  (unless (memq StructRecord. (compute-precedence-list! desc))
    (error "StructRecord descriptor required" desc))
  (unless (class-instance? (.@ desc class-type) inst) (raise-type-error desc inst))
  (def entries (plist->alist plist))
  (if (null? entries)
    inst
    (let* ((table (.@ desc field-table))
           (updates (map (lambda (entry)
                           (def fname (make-symbol (car entry)))
                           (def found (hash-get table fname))
                           (unless found (error "Unknown StructRecord field in record-update" fname desc))
                           (using (spec found :- struct-field-spec)
                             (cons spec (struct-field-validate spec (cdr entry)))))
                         entries))
           (copy (struct-copy inst)))
      (for-each (lambda (pair)
                  (using (spec (car pair) :- struct-field-spec) (spec.mutator copy (cdr pair))))
                updates)
      copy)))

;;; Single-Source-of-Truth Compile-Time Record Macros

(begin-syntax
  (def (parse-defrecord-options opts)
    (let loop ((items (syntax->list opts))
               (sealed-opt 'default) (class? #f) (transparent? #t))
      (cond
       ((null? items) (values sealed-opt class? transparent?))
       ((null? (cdr items)) (raise-syntax-error #f "defrecord option missing value" opts (car items)))
       (else
        (let ((kw (syntax-e (car items))) (val (syntax-e (cadr items))) (tail (cddr items)))
          (cond
           ((eq? kw sealed:) (loop tail (and val #t) class? transparent?))
           ((eq? kw class:) (loop tail sealed-opt (and val #t) transparent?))
           ((eq? kw transparent:) (loop tail sealed-opt class? (and val #t)))
           (else (raise-syntax-error #f "Unknown defrecord option" opts (car items))))))))))

(defsyntax (defrecord stx)
  (syntax-case stx ()
    ((_ header (field-spec ...) opt ...)
     (let*-values (((name parents)
                    (syntax-case #'header ()
                      ((n p ...) (values #'n (syntax->list #'(p ...))))
                      (n (identifier? #'n) (values #'n '()))
                      (_ (raise-syntax-error #f "Invalid defrecord header" stx #'header))))
                   ((sealed-opt class-opt? transparent?) (parse-defrecord-options #'(opt ...)))
                   ((gerbil-fields field-decls) (compile-field-specs (syntax->list #'(field-spec ...)))))
       (let* ((use-class? (or class-opt? (> (length parents) 1)))
              (sealed? (if (eq? sealed-opt 'default) (not use-class?) sealed-opt))
              (def-header (if (null? parents) name (cons name parents))))
         (with-syntax ((def-form (if use-class? #'defclass #'defstruct))
                       (def-header def-header)
                       ((gfield ...) gerbil-fields)
                       ((fdecl ...) field-decls)
                       (type-desc (stx-identifier name name "::t"))
                       (ctor-expr (if use-class? #'#f (stx-identifier name "make-" name)))
                       (poo-desc (stx-identifier name name "."))
                       ((pdesc ...) (map (lambda (p) (stx-identifier p p ".")) parents))
                       (trans? transparent?)
                       ((final-opt ...) (if sealed? #'(final: #t) #'()))
                       (sealed-val sealed?))
           #'(begin
               (def-form def-header (gfield ...) transparent: trans? final-opt ...)
               (def poo-desc
                 (StructRecord type-desc ctor-expr (list fdecl ...)
                               supers: (list pdesc ...) sealed: sealed-val)))))))))

(defsyntax (defrecord-template stx)
  (syntax-case stx ()
    ((_ tp-form name (field-spec ...) opt ...)
     (begin
       (unless (identifier? #'name)
         (raise-syntax-error #f "defrecord-template expects a template name identifier" stx #'name))
       (let*-values (((tparams) (parse-tparams stx #'tp-form "defrecord-template"))
                     ((sealed-opt _class-opt? transparent?) (parse-defrecord-options #'(opt ...)))
                     ((gerbil-fields field-decls) (compile-field-specs (syntax->list #'(field-spec ...)) tparams)))
         (let ((sealed? (if (eq? sealed-opt 'default) #t sealed-opt)))
           (with-syntax (((tp ...) tparams)
                         (name #'name)
                         (factory-id (stx-identifier #'name #'name "."))
                         ((gfield ...) gerbil-fields)
                         ((fdecl ...) field-decls)
                         (trans? transparent?)
                         ((final-opt ...) (if sealed? #'(final: #t) #'()))
                         (sealed-val sealed?))
             #'(begin
                 (deftemplate (core.@method tp ...) name
                   (struct () (gfield ...) transparent: trans? final-opt ...))
                 (def (factory-id (klass : :class) (ctor : :procedure) tp ...)
                   (StructRecord klass ctor (list fdecl ...) sealed: sealed-val))))))))))

(defsyntax (defrecord-instance stx)
  (syntax-case stx ()
    ((_ inst-name (tmpl-name arg ...))
     (begin
       (unless (and (identifier? #'inst-name) (identifier? #'tmpl-name))
         (raise-syntax-error #f "defrecord-instance expects instance and template identifiers" stx))
       (let-values (((gargs pargs) (parse-template-inst-args #'(arg ...))))
         (with-syntax ((inst-name #'inst-name)
                       (tmpl-name #'tmpl-name)
                       ((garg ...) gargs)
                       ((parg ...) pargs)
                       (type-desc (stx-identifier #'inst-name #'inst-name "::t"))
                       (ctor-id (stx-identifier #'inst-name "make-" #'inst-name))
                       (poo-desc (stx-identifier #'inst-name #'inst-name "."))
                       (factory-id (stx-identifier #'tmpl-name #'tmpl-name ".")))
           #'(begin
               (definstance inst-name (tmpl-name garg ...))
               (def poo-desc (factory-id type-desc ctor-id parg ...)))))))))
