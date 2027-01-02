(define-type (Map. @ [methods.string&bytes&marshal<-json Type.] Key Value)
  .gerbil-type: HashTable::interface
  .validate: (lambda (value) (validate-map @ Key Value value))
  .diagnose: (lambda (value location) (map-shape @ Key Value value location diagnose-value))
  .diagnose-shape: (lambda (value location (check-field diagnose-structure))
                     (map-shape @ Key Value value location check-field))
  .element?: (lambda (x)
               (and (hash-table? x)
                    (not (hash-find (lambda (k v) (not (and (element? Key k) (element? Value v)))) x))))
  .empty: (make-hash-table)
  .json<-: (lambda (m) (hash-key-value-map (lambda (k v) (cons (string<- Key k) (json<- Value v))) m))
  .<-json: (lambda (j) (hash-key-value-map (lambda (k v) (cons (<-string Key k) (<-json Value v))) j)))
(defrules Map (<- ->)
  ((_ Value <- Key) {(:: @ Map.) Key: Key Value: Value
                     sexp: `(Map ,(.@ Value sexp) <- ,(.@ Key sexp))})
  ((_ Key -> Value) (Map Value <- Key)))

;; Project any POO Type descriptor into canonical finite row/type syntax accepted
;; by types/syntax.ss and types/relation.ss without evaluating user callbacks.
(def (poo-type->row-syntax type)
  (validate Type type)
  (cond
   ((.slot? type '.row-syntax) (.call type .row-syntax))
   (else
    (def ancestors (compute-precedence-list! type))
    (cond
     ((memq List. ancestors) (list 'List (poo-type->row-syntax (.@ type type))))
     ((memq Tuple. ancestors) (cons 'Tuple (map poo-type->row-syntax (.@ type type-list))))
     ((memq Pair. ancestors)
      (list 'Pair (poo-type->row-syntax (.@ type left)) (poo-type->row-syntax (.@ type right))))
     ((memq Maybe. ancestors) (list 'Maybe (poo-type->row-syntax (.@ type type))))
     ((memq OrFalse. ancestors) (list 'OrFalse (poo-type->row-syntax (.@ type type))))
     ((memq Map. ancestors)
      (list 'Map (poo-type->row-syntax (.@ type Value)) '<- (poo-type->row-syntax (.@ type Key))))
     ((memq Union. ancestors) (cons 'Union (map poo-type->row-syntax (.@ type types))))
     ((memq Or. ancestors) (cons 'Or (map poo-type->row-syntax (.@ type types))))
     ((memq Sum. ancestors)
      (def variants (.@ type variants))
      (cons 'Sum
            (append-map (lambda (tag)
                          (list (make-keyword tag) (poo-type->row-syntax (.ref variants tag))))
                        (.@ type variant-names))))
     (else (.@ type sexp))))))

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
