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
(def (poo-type->row-syntax (type : object))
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
