;; : (Object A) <- (IndexedList ? ((Pair s (A s)) <- s:Symbol)) \
;;     supers: ? (ConsTreeOf (Object ?)) defaults: ? (Table ? Symbol)
(def (object<-alist a supers: (supers '()) defaults: (defaults '()))
  (using (a : :list)
    (make-object slots: (for/collect (([k . v] a)) (cons k ($constant-slot-spec v)))
                 supers: supers defaults: defaults)))

(def {K V} (object<-hash (h : (Table K V)) supers: (supers '()) defaults: (defaults '()))
  (object<-alist (hash->list/sort h symbol<?) supers: supers defaults: defaults))

(extern namespace: clan/poo/object/prototype-map %stock-struct-construction? %bulk-generated-prototype-map)
(def (object<-fun f keys: (keys '()) supers: (supers '()) defaults: (defaults '()))
  (using ((f : :procedure) (keys : :list))
    (def rows (map (lambda (key) (cons key ($thunk-slot-spec (cut f key)))) keys))
    ;; Custom constructors still receive the original generated list.
    (def slots
      (or (and (pair? rows) (null? supers) (null? defaults)
               (%stock-struct-construction? object::t 15 object:::init!)
               (%bulk-generated-prototype-map rows))
          rows))
    (make-object slots: slots
                 supers: supers defaults: defaults)))

(def (.mix slots: (slots '()) defaults: (defaults '()) . supers)
  (make-object supers: supers slots: slots defaults: defaults))
(def (.extend self defaults: (defaults '()) . slots)
  (make-object slots: slots supers: [self] defaults: defaults))
;; Merge direct specifications together with their direct protocol/declarations.
;; Declaration compilation registers copied metadata sources before any cache exists.
;; Immutable direct maps retain their policy and sharing; receiver caches and
;; explicit instance assignments are never inherited from the override object.
(def (.+ base (override : object))
  (make-object slots: override.%slots
               supers: (append override.%supers [base]) defaults: override.%defaults
               protocol: override.%protocol declarations: override.%declarations))

;; Structural presence admits its Symbol before bootstrap, observation or MOP
;; preparation, just like ordinary reads. Absence is a successful false result.
(def {O} (.slot? (self : O) (slot : :symbol)) => :boolean
  (let (anchor (bootstrap-anchor self slot))
    (if anchor
      (begin (object-read-bootstrap self slot anchor) #t)
      (if (object-read-query self (list 'presence slot)
            (cut object-slot-present? self slot) presence: slot)
        #t #f))))
(defspecializer {T} (.slot?/object (self : object) (slot : :symbol))
  for: .slot?
  => :boolean
  (let (anchor (and self.%bootstrap (bootstrap-anchor self slot)))
    (if anchor
      (begin (object-read-bootstrap self slot anchor) #t)
      (if (object-read-query self (list 'presence slot)
            (cut object-slot-present? self slot) presence: slot)
        #t #f))))

(extern namespace: clan/poo/object/read-route %standard-symbol-table-lookup?)

;; A positive prepared lookup calls neither a getter nor a reflection hook.
;; The caller owns key admission, observation and any fallback on a miss.
(def {O S} (%prepared-slot-present? (self : O) (slot : S)) => :boolean
  (if (and (object? self)
           (object-%instance self)
           (not (object-%bootstrap self))
           (let (table (object-%slot-funs self))
             (and table (%standard-symbol-table-lookup? table) (hash-key? table slot))))
    #t #f))
(defspecializer {T} (%prepared-slot-present?/object (self : object) (slot : :symbol))
  for: %prepared-slot-present?
  => :boolean
  (if (and self.%instance
           (not self.%bootstrap)
           (let (table self.%slot-funs)
             (and table (%standard-symbol-table-lookup? table) (hash-key? table slot))))
    #t #f))
;; Private query continuation: its public owner already admitted the name.
;; Recheck bootstrap after observer prechecks, which may edit the protocol.
;; Reflection hooks are direct declarations on the selected protocol. A
;; reflective probe on that protocol could enter its own metalevel hooks.
(def {O} (object-slot-present? (self : O) (slot : :symbol)) => :boolean
  (if (if (bootstrap-anchor self slot) #t
        (begin
          (instantiate-object! self)
          (or (hash-key? (object-%slot-funs self) slot)
              (let (protocol (object-protocol self))
                (and protocol (prototype-map-ref (object-%slots protocol) 'fallback-slot-present?)
                     (.call protocol fallback-slot-present? self slot))))))
    #t #f))
(defspecializer {T} (object-slot-present?/object (self : object) (slot : :symbol))
  for: object-slot-present?
  => :boolean
  (if (if (and self.%bootstrap (bootstrap-anchor self slot)) #t
        (begin
          (instantiate-object! self)
          (or (hash-key? self.%slot-funs slot)
              (let (protocol (object-protocol self))
                (and protocol (prototype-map-ref (object-%slots protocol) 'fallback-slot-present?)
                     (.call protocol fallback-slot-present? self slot))))))
    #t #f))

(defrules .has? ()
  ((_ x) #t)
  ((_ x slot) (.slot? x 'slot))
  ((_ x slot1 slot2 slot3 ...) (and (.has? x slot1) (.has? x slot2 slot3 ...))))

;; Public structural reflection owns its finite list spine. Symbols are shared;
;; callers can edit their result without changing the cached directory or shapes.
(def {O} (.all-slots (self : O)) => :list
  (map values (object-slot-names self)))
(defspecializer {T} (.all-slots/object (self : object))
  for: .all-slots
  => :list
  (map values (object-slot-names self)))
;; Private borrowed directory for enumerators that never expose its spine. The
;; same query still delivers the original preparation/observation dependencies.
(def {O} (object-slot-names (self : O))
  (object-read-query self '(names) (lambda ()
    (instantiate-object! self)
    (def names
      (or (object-%all-slots self)
        (let (esl (merge-super-slots
                 (map (lambda (super) (append (prototype-map-keys (object-%slots super))
                   (prototype-map-keys (object-%defaults super)) (prototype-map-keys (object-%declarations super))))
                      (object-%precedence-list self))))
        (def defined (filter (lambda (slot) (hash-key? (object-%slot-funs self) slot)) esl))
        (set! (object-%all-slots self) defined)
          defined)))
    (def protocol (object-protocol self))
    (if (and protocol (prototype-map-ref (object-%slots protocol) 'fallback-slot-names))
      (.call protocol fallback-slot-names self names)
      names))))
(defspecializer {T} (object-slot-names/object (self : object))
  for: object-slot-names
  => :t
  (object-read-query self '(names) (lambda ()
    (instantiate-object! self)
    (def names
      (or self.%all-slots
        (let (esl (merge-super-slots
                 (map (lambda (super) (append (prototype-map-keys (object-%slots super))
                   (prototype-map-keys (object-%defaults super)) (prototype-map-keys (object-%declarations super))))
                      self.%precedence-list)))
        (def defined (filter (lambda (slot) (hash-key? self.%slot-funs slot)) esl))
        (set! self.%all-slots defined)
          defined)))
    (def protocol (object-protocol self))
    (if (and protocol (prototype-map-ref (object-%slots protocol) 'fallback-slot-names))
      (.call protocol fallback-slot-names self names)
      names))))

;; : Unit <- (Object A) (Fun _ <- s:Symbol (A s))
(def (.for-each! self (fun : :procedure))
  (for-each (lambda (slot) (fun slot (.ref self slot))) (object-slot-names self)))

;; : (Listof Symbol) <- (Object _)
(def (.all-slots/sort object) (list-sort symbol<? (.all-slots object)))

;; : (Listof (Pair s:Symbol (A s))) <- (Object A)
(def (.alist self)
  (map (λ (slot) (cons slot (.ref self slot))) (object-slot-names self)))

;; : (Listof (Pair s:Symbol (A s))) <- (Object A)
(def (.alist/sort self)
  (map (λ (slot) (cons slot (.ref self slot))) (.all-slots/sort self)))

;; Force the lazy computation of all slots in an object
;; : (Object A) <- (Object A)
(def {O} (force-object (self : O))
  (for-each (cut .ref self <>) (object-slot-names self)) self)
(defspecializer {T} (force-object/object (self : object))
  for: force-object
  => object
  (for-each (cut .ref self <>) (object-slot-names self)) self)

;; : (Table (A s) <- s:Symbol) <- (Object A)
(def {O} (hash<-object (self : O))
  (object-instance (force-object self)))
(defspecializer {T} (hash<-object/object (self : object))
  for: hash<-object
  => :t
  (object-instance (force-object self)))

;; For (? test :: proc => pattern),
;;   test = (o?/slots ks)
;;   proc = (.refs/slots ks)
;; : Bool <- (Object _) <- (Listof Symbol)
(def (o?/slots (slots : :list)) => :procedure
  (lambda (o) (and (object? o) (andmap (cut .slot? o <>) slots))))
;; : (IndexedList ss A) <- (Object A) <- ss:(Listof Symbol)
(def (.refs/slots (slots : :list)) => :procedure
  (lambda (o) (map (cut .ref o <>) slots)))
