(defstruct $slot-spec () transparent: #t) ;; = (SlotSpec A k)
(defstruct ($constant-slot-spec $slot-spec) (value) transparent: #t final: #t) ;; constant value
(extern namespace: clan/poo/object/slot-observation %make-owned-list %owned-list-value %borrow-owned-list
        %slot-store-snapshot)
(def (%owned-list-slot-spec vals (copy : :procedure := list-copy)) => $constant-slot-spec
  ($constant-slot-spec (%make-owned-list vals copy)))
(extern namespace: clan/poo/object/slot-observation owned-list? owned-list-copy)
(def (own-assigned-slot-value (self : object) (slot : :symbol) value)
  (let (spec (prototype-map-ref self.%slots slot))
    (if (and ($constant-slot-spec? spec)
             (owned-list? ($constant-slot-spec-value spec))
             (list? value))
      (%make-owned-list value (owned-list-copy ($constant-slot-spec-value spec)))
      value)))
(defstruct ($thunk-slot-spec $slot-spec) ((thunk :- :procedure)) transparent: #t final: #t) ;; thunk
(defstruct ($self-slot-spec $slot-spec) ((fun :- :procedure)) transparent: #t final: #t) ;; fun to be passed self as argument, not super
;; Intentionally non-final: downstream Yuanxu extends $computed-slot-spec for source-located slots.
(defstruct ($computed-slot-spec $slot-spec) ((fun :- :procedure)) transparent: #t) ;; fun to be passed self and superfun as arguments

;; These existing constructors explicitly ignore the prior effective thunk.
;; Never infer this property from a Function body or a successful cached value.
(def (slot-spec-discards-super? spec) => :boolean
  (or ($constant-slot-spec? spec) ($thunk-slot-spec? spec) ($self-slot-spec? spec)))
;; Lists are most-specific first. Standard reverse/foldl builds only the suffix
;; retained after the last super-independent contribution, without recursive
;; construction or a second declaration evaluator. Missing-super stays lazy.
(def (compile-slot-specs (self : object) (slot : :symbol) (specs : :list))
  (if (and (pair? specs) (null? (cdr specs)))
    (let (spec (car specs))
      (apply-slot-spec self spec
        (if (slot-spec-discards-super? spec) #f (cut no-applicable-method self slot))))
    (let (ordered (reverse specs))
      (foldl (lambda (spec superfun) (apply-slot-spec self spec superfun))
        (if (slot-spec-discards-super? (car ordered)) #f (cut no-applicable-method self slot))
        ordered))))
;; Genuine unmodified $constant-slot-spec thunks share one private closure code
;; entry so %slot-ref-slow can verify a live %slot-funs entry in O(1) without
;; ever bypassing live table mutations or custom compute-slot hooks.
;; Route creation through a boxed factory so the compiler never splits the
;; closure code entry by inlining call sites separately.
(def constant-slot-thunk-factory
  (let (cell (box (lambda (val) (lambda _ val))))
    (unbox cell)))

(def (make-constant-slot-thunk val) => :procedure
  (let (fn (constant-slot-thunk-factory val))
    (using (fn :- :procedure) fn)))

(def constant-slot-thunk-code
  (let (sample (constant-slot-thunk-factory (cons 'constant-slot-sentinel '())))
    (and (##closure? sample) (##closure-code sample))))

(def (constant-slot-thunk? fn) => :boolean
  (if (and constant-slot-thunk-code
           (##closure? fn)
           (eq? (##closure-code fn) constant-slot-thunk-code))
    #t #f))

;; Interpret one admitted SlotSpec through its original constructor semantics.
(def (apply-slot-spec self spec superfun)
  (cond
    (($constant-slot-spec? spec)
     (make-constant-slot-thunk ($constant-slot-spec-value spec)))
    (($self-slot-spec? spec)
     (let (fun ($self-slot-spec-fun spec)) (lambda () (fun self))))
    (($thunk-slot-spec? spec)
     ($thunk-slot-spec-thunk spec))
    (($computed-slot-spec? spec)
     (let (fun ($computed-slot-spec-fun spec)) (lambda () (fun self superfun))))
    (else (error "No clause matching" spec))))

(def {O} (%live-object-instance (self : O))
  (instantiate-object! self)
  (object-%instance self))
(defspecializer {T} (%live-object-instance/object (self : object))
  for: %live-object-instance
  => :t
  (instantiate-object! self)
  self.%instance)

;; A caller can check readiness without forcing evaluation or borrowing cells.
(def {O} (object-instantiated? (self : O)) => :boolean
  (if (and (object? self) (object-%instance self)) #t #f))
(defspecializer {T} (object-instantiated?/object (self : object))
  for: object-instantiated?
  => :boolean
  (if self.%instance #t #f))

;; Authenticate the receiver's prepared route without handing out its table.
(def (require-object-instance-route! (self : object) key)
  (%require-read-route! key #f self.%instance #f))

;; Qualify both routes of a warm observed read without delivering evidence.
;; The caller separately qualifies the dynamic observation scope.
(def {O} (object-prepared-read? (self : O) (name : :symbol)) => :boolean
  (if (and (object? self) (not (bootstrap-anchor self name))
           (let ((instance (object-%instance self)) (reads (object-%reads self)))
             (and instance reads
                  (begin (%require-read-route! name reads instance #f)
                         (let (read (hash-get reads name))
                           (and read (object-read-issued? read)
                                (not (eq? absent-value (hash-ref instance name absent-value)))))))))
    #t #f))
(defspecializer {T} (object-prepared-read?/object (self : object) (name : :symbol))
  for: object-prepared-read?
  => :boolean
  (if (and (not (bootstrap-anchor self name))
           (let ((instance self.%instance) (reads self.%reads))
             (and instance reads
                  (begin (%require-read-route! name reads instance #f)
                         (let (read (hash-get reads name))
                           (and read (object-read-issued? read)
                                (not (eq? absent-value (hash-ref instance name absent-value)))))))))
    #t #f))

;; Inspect a prepared value without instantiating the receiver, delivering an
;; observation, or invoking a default procedure. A cached #f remains a value.
;; Callers that need a SlotRead use .ref/cached at the actual demand boundary.
(def (object-cached-value self (name : :symbol) (default #f))
  (let (instance (and (object? self) (object-%instance self)))
    (if instance
      (begin
        (%require-read-route! name #f instance #f)
        (let (value (hash-ref instance name absent-value))
          (if (eq? value absent-value) default (%owned-list-value value))))
      default)))

;; Diagnostic storage identity and native hash dimensions. Neither the
;; instance wrapper nor its mutable backing table is part of this result.
(def (instance-native-table instance)
  (let (table (and (interface-instance? instance) (interface-instance-object instance)))
    (and (raw-table? table) table)))

(def (instance-storage-info instance)
  (let (table (instance-native-table instance))
    (values (and instance (object->serial-number instance))
            (and table (&raw-table-count table))
            (and table (vector-length (&raw-table-table table))))))

(def (object-native-instance-keys self)
  (let (table (instance-native-table (and (object? self) (object-%instance self))))
    (and table
         (let (keys '())
           (raw-table-for-each (lambda (key _) (set! keys (cons key keys))) table)
           keys))))

;; Reflection copies the prepared values into a separate standard table.
;; The receiver still owns its cells and its HashTable adapter.
(def (object-instance self)
  (%slot-store-snapshot (%live-object-instance self)))

;; Active computations are dynamically scoped per thread and unwind on failure.
;; Only cache misses enter this path; successful #f and other values stay cached.
(def active-slot-computations (make-parameter []))
;; Report receiver/slot paths without forcing any value while formatting the error.
(defclass (CyclicSlot Exception) (path) transparent: #t final: #t)
;; Evaluate one uncached slot with finite cycle detection, including lazy delegates.
;; Failures publish no value and parameterize restores the caller's active path.
(def (compute-slot-value (self : object) (slot : :symbol) (thunk : :procedure))
  (def active (active-slot-computations))
  (def key (cons self slot))
  (when (and (pair? active)
             (let loop ((rest active))
               (and (pair? rest)
                    (or (and (eq? (caar rest) self) (eq? (cdar rest) slot))
                        (loop (cdr rest))))))
    ;; Diagnostics own their spine AND receiver/slot pairs. A handler may edit
    ;; them while an outer computation is still active. One standard fold
    ;; preserves chronological order; only the failure path pays for snapshots.
    (raise (CyclicSlot path:
      (for/fold (path []) (entry (cons key active))
        (cons (cons (car entry) (cdr entry)) path)))))
  (parameterize ((active-slot-computations (cons key active))) (thunk)))
