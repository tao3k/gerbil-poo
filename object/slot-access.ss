;; The demand precheck and instance lookup may have changed methods. Check
;; the stored closure through the current native table before skipping the
;; child's empty recording frame. The caller still issues its original read.
(def (current-constant-method? (self : object) (slot : :symbol) constant) => :boolean
  (if (and constant (null? (active-slot-computations))
           (let (methods self.%slot-funs)
             (and (%standard-symbol-table-lookup? methods)
                  (eq? constant (symbolic-table-ref (interface-instance-object methods) slot #f)))))
    #t #f))

;; Inspect the LIVE %slot-funs entry for `slot` and return it iff it is a
;; genuine unmodified $constant-slot-spec thunk (verified by private closure
;; code identity). Any replaced thunk or compute-slot wrapper falls through to
;; full cycle-aware and dependency-recorded evaluation.
(def (live-constant-slot-thunk (self : object) (slot : :symbol))
  (and (null? (active-slot-computations))
       (let (methods self.%slot-funs)
         (and (%standard-symbol-table-lookup? methods)
              (let (found (symbolic-table-ref (interface-instance-object methods) slot #f))
                (and (constant-slot-thunk? found) found))))))

(extern namespace: clan/poo/object/slot-observation current-read-scope owned-list::t)
(extern namespace: clan/poo/object/slot-layout %layout-snapshot access-cache-layout %instance-layout-ref
        %slot-cache-hit? %slot-cache-rebind-verified!
        %hashtable-wrapper-class %hashtable-ref-offset
        %symbolic-table-wrapper-class %symbolic-table-ref-offset
        layout-value %publish-slot-value!)

;; Admit runtime names before recording reads, bootstrap lookup or preparation.
;; Read a cached slot or compute it through the original cycle-aware protocol.
(defrule (%slot-ref-fast-object receiver slot)
  (using (obj receiver :- object)
    (if (not obj.%bootstrap)
      (let (instance obj.%instance)
        (if (and instance
                 (##structure? instance)
                 (eq? (##structure-type instance) %hashtable-wrapper-class)
                 (eq? (##unchecked-structure-ref instance %hashtable-ref-offset %hashtable-wrapper-class #f)
                      layout-value))
          (let (backend (##unchecked-structure-ref instance 1 %hashtable-wrapper-class #f))
            (if (and (##structure? backend) (eq? (##structure-type backend) layout::t))
              (using (backend :- %slot-layout)
                (let (dir backend.shape)
                  (if (and (##structure? dir) (eq? (##structure-type dir) shape::t))
                    (using (dir :- %slot-shape)
                      (let ((raw dir.raw-indices)
                            (indices dir.indices))
                        (if (and raw
                                 (##structure? indices)
                                 (eq? (##structure-type indices) %symbolic-table-wrapper-class)
                                 (eq? (##unchecked-structure-ref indices %symbolic-table-ref-offset %symbolic-table-wrapper-class #f)
                                      symbolic-table-ref))
                          (let (index (symbolic-table-ref raw slot #f))
                            (if index
                              (let (value (##vector-ref backend.cells index))
                                (if (eq? value backend.missing) absent-value value))
                              absent-value))
                          (%instance-layout-ref instance slot absent-value))))
                    (%instance-layout-ref instance slot absent-value))))
              (%instance-layout-ref instance slot absent-value)))
          (if instance (%instance-layout-ref instance slot absent-value) absent-value)))
      absent-value)))

(def (%slot-ref-slow self (slot :- :symbol) scope (project :- :procedure))
  (when scope (%slot-read-demand! self slot))
  (def anchor (bootstrap-anchor self slot))
  (if anchor (object-read-bootstrap self slot anchor)
    (let* ((prepared (and (object? self) (object-%instance self)))
           (constant (and (not prepared) (instantiate-for-demand! self #f slot)))
           (instance (or prepared (object-%instance self)))
           (value (%instance-layout-ref instance slot absent-value)))
      (if (eq? value absent-value)
        (let (revision (object-revision self))
          (defvalues (value dependencies)
            (cond
              ((current-constant-method? self slot constant)
               (values (constant) []))
              ((live-constant-slot-thunk self slot)
               => (lambda (thunk) (values (thunk) [])))
              (else
               (%call-with-recorded-slot-reads
                 (lambda ()
                   (let* ((funs (object-%slot-funs self))
                          (thunk
                            (if (%standard-symbol-table-lookup? funs)
                              (let (found (symbolic-table-ref (interface-instance-object funs) slot absent-value))
                                (if (eq? found absent-value)
                                  (lambda () (no-applicable-method self slot))
                                  found))
                              (hash-ref/else funs slot
                                (cut cut no-applicable-method self slot)))))
                     (compute-slot-value self slot thunk)))))))
          (unless (and (fx= revision (object-revision self)) (eq? instance (object-%instance self)))
            (error "object changed during slot computation" slot))
          (def revoke!
            (let (st (object-%state self))
              (and (object-state-misses st)
                   (prepare-slot-population st slot
                     (lambda (owner state)
                       (when (eq? owner self) (error "slot population reaches its source" slot))
                       (check-object-edit owner state))
                     clear-object-cache!))))
          (def read (object-record-read self slot value dependencies))
          ;; Refuse a protected dependent before changing either store.
          ;; Withdraw affected support before invoking either write route.
          (when revoke! (revoke!))
          (%publish-slot-value! instance slot value)
          (hash-put! (object-read-table self) slot read)
          (project (%deliver-slot-read read value)))
        (project (if (and scope (%slot-read-active?)) (object-deliver-value self slot value) value))))))

(defrule (define-slot-ref name spec-name project)
  (begin
    (def {O} (name (self : O) (slot : :symbol))
      (let* ((scope (current-read-scope))
             (fast-value
               (if (and (not scope)
                        (##structure? self)
                        (eq? (##structure-type self) object::t))
                 (%slot-ref-fast-object self slot)
                 absent-value)))
        (if (not (eq? fast-value absent-value))
          (if (and (##structure? fast-value) (eq? (##structure-type fast-value) owned-list::t))
            (project fast-value)
            fast-value)
          (%slot-ref-slow self slot scope project))))
    (defspecializer {T} (spec-name (self : object) (slot : :symbol))
      for: name
      => :t
      (let* ((scope (current-read-scope))
             (fast-value (if (not scope) (%slot-ref-fast-object self slot) absent-value)))
        (if (not (eq? fast-value absent-value))
          (if (and (##structure? fast-value) (eq? (##structure-type fast-value) owned-list::t))
            (project fast-value)
            fast-value)
          (%slot-ref-slow self slot scope project))))))

(define-slot-ref .ref .ref/object %owned-list-value)
;; Internal traversals borrow only while doing their own immediate traversal.
(define-slot-ref %ref-owned-list %ref-owned-list/object %borrow-owned-list)

;; Single-pass unobserved presence+value probe for prepared non-protocol objects.
;; Returns absent-value whenever observation, protocol, bootstrap, or cold state
;; requires the ordinary .slot? + reader fallback.
(defrule (%fast-present-slot-ref-body receiver slot project)
  (using (obj receiver :- object)
    (if (and (not obj.%bootstrap) (not (object-protocol obj)))
      (let ((instance obj.%instance)
            (funs obj.%slot-funs))
        (if (and instance funs
                 (##structure? funs)
                 (eq? (##structure-type funs) %symbolic-table-wrapper-class)
                 (eq? (##unchecked-structure-ref funs %symbolic-table-ref-offset %symbolic-table-wrapper-class #f)
                      symbolic-table-ref)
                 (##structure? instance)
                 (eq? (##structure-type instance) %hashtable-wrapper-class)
                 (eq? (##unchecked-structure-ref instance %hashtable-ref-offset %hashtable-wrapper-class #f)
                      layout-value))
          (let (backend (##unchecked-structure-ref instance 1 %hashtable-wrapper-class #f))
            (if (and (##structure? backend) (eq? (##structure-type backend) layout::t))
              (using (backend :- %slot-layout)
                (let (dir backend.shape)
                  (if (and (##structure? dir) (eq? (##structure-type dir) shape::t))
                    (using (dir :- %slot-shape)
                      (let ((raw dir.raw-indices)
                            (indices dir.indices))
                        (if (and raw
                                 (##structure? indices)
                                 (eq? (##structure-type indices) %symbolic-table-wrapper-class)
                                 (eq? (##unchecked-structure-ref indices %symbolic-table-ref-offset %symbolic-table-wrapper-class #f)
                                      symbolic-table-ref))
                          (let (index (symbolic-table-ref raw slot #f))
                            (if index
                              (let (value (##vector-ref backend.cells index))
                                (if (eq? value backend.missing) absent-value
                                  (if (and (##structure? value) (eq? (##structure-type value) owned-list::t))
                                    (project value) value)))
                              absent-value))
                          absent-value)))
                    absent-value)))
              absent-value))
          absent-value))
      absent-value)))

(defrule (define-fast-present-slot-ref name spec-name project)
  (begin
    (def {O} (name (self : O) (slot : :symbol))
      (if (and (not (current-read-scope))
               (##structure? self)
               (eq? (##structure-type self) object::t))
        (%fast-present-slot-ref-body self slot project)
        absent-value))
    (defspecializer {T} (spec-name (self : object) (slot : :symbol))
      for: name
      => :t
      (if (not (current-read-scope))
        (%fast-present-slot-ref-body self slot project)
        absent-value))))

(define-fast-present-slot-ref %fast-present-slot-ref %fast-present-slot-ref/object %owned-list-value)
(define-fast-present-slot-ref %fast-present-slot-ref/borrow %fast-present-slot-ref/borrow/object %borrow-owned-list)

;; Expose the existing primary vector by identity, without seeding another store.
;; The explicit hash qualification stays symbolic and never allocates a second cache.
(def (%live-object-layout self previous: (previous :? %slot-layout := #f)) => (Maybe %slot-layout)
  (instantiate-object! self previous: previous)
  (using (self :- object)
    (let (l (or self.%layout
                (let (v (slot-values-layout self.%instance))
                  (when v (set! self.%layout v)) v)))
      (and l (using (l :- %slot-layout) l)))))
(def (object-layout self) => (Maybe %slot-layout)
  (%layout-snapshot (%live-object-layout self)))
;; Sites retain offsets, never values. Observed/bootstrap reads use ordinary .ref;
;; live layouts certify preparation and are discarded by supported edits.
;; Failures bind no guard; absent names never become certified indices.
(defrule (%ref-inline-body receiver site)
  (using ((obj receiver :- object) (cache site :- %slot-access-cache))
    (let ((slot cache.name)
          (prepared obj.%layout))
      (if (and (not prepared) (bootstrap-anchor obj slot)) (.ref obj slot)
        (let (l (or prepared (%live-object-layout obj previous: cache.layout)))
          (if (not l) (.ref obj slot)
            (using ((l :- %slot-layout) (st obj.%state :- %object-state))
              (let* ((revision st.revision)
                     (cidx cache.index)
                     (lstate l.state)
                     (live-rev? (or (not lstate)
                                    (and (eq? revision l.revision)
                                         (or (eq? lstate st)
                                             (using (lstate :- %object-state)
                                               (eq? revision lstate.revision))))))
                     (hit (and cidx
                               (eq? obj cache.owner)
                               (eq? revision cache.revision)
                               (eq? l cache.layout)
                               (eq? cache.shape l.shape)
                               live-rev?
                               cidx)))
                (if hit
                  (let (stored (##vector-ref l.cells hit))
                    (if (not (eq? stored absent-value))
                      (if (and (##structure? stored) (eq? (##structure-type stored) owned-list::t))
                        (%owned-list-value stored) stored)
                      ;; Evicted cell shares ordinary cycle-aware demand.
                      (let* ((s l.shape)
                             (value (.ref obj slot)))
                        (unless (%slot-cache-hit? cache obj revision l)
                          (slot-cache-bind! cache obj revision l
                            (if (eq? s l.shape) hit (slot-layout-index l slot))))
                        value)))
                  (let* ((index (slot-cache-index cache l))
                         (stored (if index (##vector-ref l.cells index) absent-value)))
                    (if (not (eq? stored absent-value))
                      (let (value (if (and (##structure? stored)
                                           (eq? (##structure-type stored) owned-list::t))
                                    (%owned-list-value stored) stored))
                        ;; No callback ran; index and layout revision are already verified.
                        (if live-rev?
                          (%slot-cache-rebind-verified! cache obj revision l index)
                          (slot-cache-bind! cache obj revision l index))
                        value)
                      ;; Cold site or evicted cell shares ordinary cycle-aware demand.
                      ;; Only successful demand publishes the final-shape access guard.
                      (let* ((s l.shape)
                             (value (.ref obj slot)))
                        ;; Recheck after callbacks: a shared site may have rebound to another owner.
                        (unless (%slot-cache-hit? cache obj revision l)
                          (slot-cache-bind! cache obj revision l
                            (if (eq? s l.shape) index (slot-layout-index l slot))))
                        value))))))))))))
(def {O} (.ref/inline (self : O) (cache : %slot-access-cache))
  (if (and (current-read-scope) (%slot-read-active?)) (.ref self cache.name)
    (begin
      ;; Checked object admission preserves contract violation on non-object receivers.
      (object-%layout self)
      (%ref-inline-body self cache))))
(defspecializer {T} (.ref/inline/object (self : object) (cache : %slot-access-cache))
  for: .ref/inline
  => :t
  (if (and (current-read-scope) (%slot-read-active?)) (.ref self cache.name)
    (%ref-inline-body self cache)))
;; Read an already stored vector cell through the stock HashTable route.
;; A cold cell or an unsupported table returns absent-value. A stored #f
;; remains a value. This probe does not instantiate, demand, or issue a read.
(extern namespace: clan/poo/object/read-route %prepared-vector-value %prepared-vector-values)
(def {O S} (%prepared-vector-slot-ref (self : O) (slot : S))
  (let (instance (and (object? self) (object-%instance self)))
    (if (and instance (not (object-protocol self))
             (not (bootstrap-anchor self slot)) (symbol? slot))
      (%prepared-vector-value instance slot)
      absent-value)))
(defspecializer {T} (%prepared-vector-slot-ref/object (self : object) (slot : :symbol))
  for: %prepared-vector-slot-ref
  => :t
  (let (instance self.%instance)
    (if (and instance (not (object-protocol self))
             (not (and self.%bootstrap (bootstrap-anchor self slot))))
      (%prepared-vector-value instance slot)
      absent-value)))

;; One uninterrupted inspection of the receiver's existing symbolic vector
;; store. Author hooks and bootstrap reads remain with ordinary demand.
(def {O S1 S2 S3} (%prepared-vector-slots-ref (self : O) (first : S1) (second : S2) (third : S3))
  (let (instance (and (object? self) (object-%instance self)))
    (if (and instance (object-%precedence-list self)
             (not (object-protocol self)) (not (object-%bootstrap self))
             (symbol? first) (symbol? second) (symbol? third))
      (%prepared-vector-values instance first second third)
      (values absent-value absent-value absent-value))))
(defspecializer {T} (%prepared-vector-slots-ref/object (self : object) (first : :symbol) (second : :symbol) (third : :symbol))
  for: %prepared-vector-slots-ref
  => (Values :t :t :t)
  (let (instance self.%instance)
    (if (and instance self.%precedence-list
             (not (object-protocol self)) (not self.%bootstrap))
      (let-values (((a b c) (%prepared-vector-values instance first second third)))
        (values a b c))
      (values absent-value absent-value absent-value))))

(extern namespace: clan/poo/object/slot-observation %first-registered-read?)

;; Use the native capture's first registration of both records. The caller
;; must have qualified the observer scope and supply only stock predicates.
;; A missing or changed record leaves the ordinary path in charge.
(def (%registered-field-reader (self : object))
  (let ((registered? (%first-registered-read?))
        (instance self.%instance)
        (reads self.%reads)
        (methods self.%slot-funs))
    (and registered? instance reads methods self.%precedence-list
         (not self.%bootstrap) (not (object-protocol self))
         (with-catch (lambda (_) #f)
           (lambda ()
             (%require-read-route! 'presence reads instance #f)
             (and (%standard-symbol-table-lookup? methods) #t)))
         (let (revision (object-revision self))
           (def (registered-current? read key expected) => :boolean
             (if (and read (registered? read) (object-read-issued? read)
                      (eq? (slot-read-receiver read) self)
                      (eq? (record-instance-field read) instance)
                      (= (slot-read-revision read) revision)
                      (equal? (record-key-field read) key)
                      (eq? (record-value-field read) expected))
               #t #f))
           (lambda (key)
             (let (presence-key (list 'presence key))
               (if (and (hash-key? methods key)
                        (registered-current? (hash-get reads presence-key) presence-key #t))
                 (let (value (hash-ref instance key absent-value))
                   (if (and (not (eq? value absent-value))
                            (registered-current? (hash-get reads key) key value))
                     value absent-value))
                 absent-value)))))))

;; Get an existing cached slot value from an object
(def (.ref/cached self (slot : :symbol) (default false))
  (%slot-read-demand! self slot)
  (def anchor (bootstrap-anchor self slot))
  (if anchor (object-read-bootstrap self slot anchor)
    (let* ((instance (%live-object-instance self)) (value (hash-ref instance slot absent-value)))
      (if (eq? value absent-value)
        ;; A miss is not field absence. Later cache population makes it stale
        ;; without any mutation revision; each default invocation has its own dependencies.
        (object-read-query self (list 'cache-miss slot) default cache?: #f)
        (%owned-list-value
         (if (%slot-read-active?) (object-deliver-value self slot value) value))))))

(defclass (NoApplicableMethod Exception) (self slot) transparent: #t final: #t)
;; .get reaches this through .ref when there is no slot definition.
;; A refinement's sup reaches it when there is no inherited definition.
;; Both call the receiver's no-applicable-method slot with self and slot.
(def (no-applicable-method self slot)
  (def nam (and (not (eq? slot 'no-applicable-method))
    (try (.@ self no-applicable-method)
      (catch (NoApplicableMethod? cause)
        ;; Only genuine absence of THIS hook means no handler. A broken hook,
        ;; cyclic definition or delegate's own missing slot remains a source error.
        (if (and (eq? (NoApplicableMethod-self cause) self)
                 (eq? (NoApplicableMethod-slot cause) 'no-applicable-method))
          #f (raise cause))))))
  (if nam (nam self slot) (raise (NoApplicableMethod self: self slot: slot))))

;; Structural queries follow the same receiver-local delegate as value reads.
;; A structural cycle must fail before a recursive query can publish a record.
(def active-fallback-queries (make-parameter '()))
(def (call-with-fallback-query (self : object) (action : :procedure))
  (def active (active-fallback-queries))
  (when (memq self active) (error "cyclic fallback reflection"))
  (parameterize ((active-fallback-queries (cons self active)))
    (with-slot-dependencies self action)))

;; Construct a prototype whose no-applicable-method hook delegates missing
;; slots to a lazily obtained object. Presence and name queries use that same delegate.
(def (fallback-to thunk reserved: (reserved '()))
  (unless (procedure? thunk) (error "fallback must be a thunk"))
  (unless (and (list? reserved) (andmap symbol? reserved))
    (error "fallback reserved slots must be symbols"))
  (def hidden '(no-applicable-method .fallback-handler))
  (def (reserved? slot) (memq slot reserved))
  (make-object
    protocol:
    (.o fallback-slot-present?:
        (lambda (self slot)
          (and (not (reserved? slot))
               (call-with-fallback-query self
                 (lambda () (.slot? (.ref self '.fallback-handler) slot)))))
        fallback-slot-names:
        (lambda (self names)
          (call-with-fallback-query self
            (lambda ()
              (append names
                      (filter (lambda (slot)
                                (not (or (memq slot hidden) (reserved? slot) (memq slot names))))
                              (.all-slots (.ref self '.fallback-handler))))))))
    slots:
    (list (cons '.fallback-handler ($thunk-slot-spec thunk))
          (cons 'no-applicable-method
            ($constant-slot-spec
              (lambda (self slot)
                (if (reserved? slot)
                  (raise (NoApplicableMethod self: self slot: slot))
                  (with-slot-dependencies self
                    (lambda () (.ref (.ref self '.fallback-handler) slot))))))))))
