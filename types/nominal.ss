;;; Native Gerbil v0.19.1 carrier bridges, shared StagedType. MOP base,
;;; JSON object helpers, and shared compile-time syntax helpers for staged types.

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
               (.diagnose-shape x location diagnose-value)))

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
               (.diagnose-shape x location diagnose-value)))

(def (InterfaceType (descriptor :~ interface-descriptor?) (sexp #f))
  (def label (or sexp `(InterfaceType ,(class-type-id (interface-descriptor-type descriptor)))))
  {(:: @ InterfaceType.) interface-descriptor: descriptor sexp: label})

;; Shared MOP prototype for staged Gerbil native carriers (StructRecord., StructSum.,
;; and custom extensions). Inherits .bytes<-/.<-bytes from methods.bytes<-marshal,
;; .string<-/.<-string from methods.string<-json, and .gerbil-type/.diagnose from ClassType..
(define-type (StagedType. @ [methods.bytes<-marshal methods.string<-json ClassType.] class-type)
  .gerbil-type: class-type)

;; Project a POO Type descriptor to its underlying Gerbil v0.19.1 native type descriptor,
;; or #f when the Type is purely structural / custom without a native carrier.
(def (type-gerbil-descriptor type)
  (and (object? type)
       (.slot? type '.gerbil-type)
       (.ref type '.gerbil-type)))

;; Project any POO Type into a predicate suitable for Gerbil v0.19.1 `:~` contracts.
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

;; JSON object helpers accepting both hash-table? (json<-string / Sum.) and
;; WrappedAList? (walist from Class. / StructRecord. .json<-).
(def (json-object? j) => :boolean
  (if (or (hash-table? j) (WrappedAList? j)) #t #f))

(def (json-object-ref j (key : :string) default)
  (cond
   ((hash-table? j) (hash-ref j key default))
   ((WrappedAList? j)
    (let (entry (assoc key (walist->list j)))
      (if entry (cdr entry) default)))
   (else default)))

;;; Shared Compile-Time Syntax Helpers for Staged Record & Sum Macros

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

  ;; Parse `{T ...}` (read as `(@method T ...)`) or `(T ...)` type-parameter lists.
  (def (parse-tparams stx tp-form label)
    (let ((tparams
           (syntax-case tp-form ()
             ((head p ...)
              (and (identifier? #'head) (eq? (syntax-e #'head) '@method))
              (syntax->list #'(p ...)))
             ((p ...) (syntax->list #'(p ...)))
             (_ (raise-syntax-error #f (string-append label " expects {T ...} or (T ...) type parameters") stx tp-form)))))
      (unless (and (pair? tparams) (andmap identifier? tparams))
        (raise-syntax-error #f (string-append label " expects non-empty type parameter identifiers") stx tp-form))
      tparams))

  ;; Parse one staged field: (name : PooType [:= default] [default: expr] [optional?: bool] [gerbil-type: T])
  (def (parse-staged-field stx (tparams '()))
    (syntax-case stx (:)
      ((name : poo-type . rest)
       (begin
         (unless (identifier? #'name)
           (raise-syntax-error #f "staged field name must be an identifier" stx #'name))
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
             (raise-syntax-error #f "staged field option missing value" stx (car items)))
            (else
             (let ((kw (syntax-e (car items))) (val (cadr items)) (tail (cddr items)))
               (cond
                ((or (eq? kw ':=) (eq? kw default:)) (loop tail #t val optional?-stx explicit-gt))
                ((eq? kw optional?:) (loop tail has-default? default-stx val explicit-gt))
                ((eq? kw gerbil-type:) (loop tail has-default? default-stx optional?-stx val))
                (else (raise-syntax-error #f "Unknown staged field option" stx (car items))))))))))
      (_ (raise-syntax-error #f "Invalid staged field syntax; expected (name : PooType ...)" stx))))

  ;; Compile a list of staged field specs into parallel (gerbil-fields field-decls) lists.
  (def (compile-field-specs field-stxs (tparams '()))
    (let loop ((rest field-stxs) (gfs '()) (fds '()))
      (if (null? rest)
        (values (reverse gfs) (reverse fds))
        (let-values (((fn pt gt hd? dv opt?) (parse-staged-field (car rest) tparams)))
          (with-syntax ((fn fn) (pt pt) (gt gt) (dv dv) (opt? opt?))
            (loop (cdr rest)
                  (cons #'(fn : gt) gfs)
                  (cons (if hd?
                          #'(list 'fn pt default: dv optional?: opt?)
                          #'(list 'fn pt optional?: opt?))
                        fds)))))))

  ;; Parse template instantiation args: each arg is `PooType` or `(GerbilType : PooType)`.
  (def (parse-template-inst-args args-stx)
    (let ((pairs (map (lambda (a)
                        (syntax-case a (:)
                          ((gt : pt) (cons #'gt #'pt))
                          (pt (cons (poo-type->gerbil-type-syntax #'pt) #'pt))))
                      (syntax->list args-stx))))
      (values (map car pairs) (map cdr pairs))))

  (def (check-unique-symbols! stx syms message)
    (let loop ((rest syms) (seen '()))
      (unless (null? rest)
        (when (memq (car rest) seen)
          (raise-syntax-error #f message stx (car rest)))
        (loop (cdr rest) (cons (car rest) seen))))))
