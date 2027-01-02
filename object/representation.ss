;; TODO: formalize (Object A S D) and the type conditions under which an object is instantiatable?
(defstruct object ;; = (Object A)
  ((%supers :- :list) ;; : private finite direct parent list
   (%slots :- %specifications) ;; : persistent ordered direct specifications
   (%defaults :- %specifications) ;; : persistent ordered defaults
   %reads ;; receiver-local read records; no global receiver retention
   (%layout :- (Maybe %slot-layout)) ;; : optional inline-access alias to the primary value vector
   %instance ;; : standard HashTable interface over the sole receiver-local value store
   (%precedence-list :- (Maybe :list)) ;; : (Listof (Object ?)) ; linearization of the supers DAG
   %slot-funs ;; : (Table (Fun (A_ k)) <- k:Symbol) ; functions to compute slots
   (%all-slots :- (Maybe :list))
   (%state :- %object-state) ;; mutation revision, sealed flag and weak dependency edges
   (%protocol :- (Maybe object)) ;; optional ordinary POO object supplying inheritance hooks
   %overrides ;; explicit INSTANCE assignments, never inherited specifications
   (%declarations :- %specifications)
   %declaration-index ;; lazy effective/visible catalog; cleared with every source revision
   %bootstrap) ;; explicit constant hook anchors; only the self-hosted root uses them : (Listof Symbol) ; definition order for all slot keys
  final: #t constructor: :init!)
(extern namespace: clan/poo/object/prototype-map empty-tree)
(def (normalize-supers supers) => :list
  (cond
    ((null? supers) '())
    ((and (pair? supers) (object? (car supers)) (null? (cdr supers)))
     (list (car supers)))
    (else (flatten supers))))

(defmethod {:init! object}
  (lambda (self ;; : (Object A)
      supers: (supers '()) ;; : (Listof Objects) ;; Actually, can be a pair-tree of Object's and nulls.
      slots: (slots '()) ;; : (Listof (Pair Symbol (SlotSpec ? ?)))
      defaults: (defaults '())
      protocol: (protocol #f) declarations: (declarations '()) bootstrap: (bootstrap #f)) ;; : (Listof (Pair Symbol ?))
    (using (self :- object)
      (set! self.%supers (normalize-supers supers))
      (set! self.%slots (if (null? slots) empty-tree (prototype-map slots)))
      (set! self.%defaults (if (null? defaults) empty-tree (prototype-map defaults)))
      (set! self.%instance #f)
      (set! self.%reads #f)
      (set! self.%layout #f)
      (set! self.%precedence-list #f)
      (set! self.%slot-funs #f)
      (set! self.%all-slots #f)
      (set! self.%state (make-object-state))
      (set! self.%protocol protocol)
      (set! self.%overrides #f)
      (set! self.%declarations (if (null? declarations) empty-tree (prototype-map declarations)))
      (set! self.%declaration-index #f)
      (set! self.%bootstrap bootstrap)
      ;; The finite direct catalog is a source at construction, including clones.
      ;; Register all descriptors before any C3/definition hook can evaluate one.
      (unless (fx= (prototype-map-length self.%declarations) 0)
        (prototype-map-for-each self.%declarations
          (lambda (_name descriptor) (depend-on-object! self descriptor))))
      (let loop ((rest self.%supers))
        (when (pair? rest)
          (let (parent (car rest))
            (unless (object? parent) (error "object dependency required"))
            (using (parent :- object)
              (depend-on-state! parent.%state self self.%state)))
          (loop (cdr rest))))
      (when protocol (depend-on-object! self protocol)))))

;; Positional plain-object fast path for `.o` forms with no protocol, declarations,
;; or bootstrap hooks. Falls back to `make-object` whenever runtime `:init!`
;; metadata on `object::t` or `object-state::t` has been customized.
(def (%make-plain-object supers (slots :- %specifications) (defaults :- %specifications)) => object
  (if (object-construction-current?)
    (let* ((norm-supers (normalize-supers supers))
           (state (##structure object-state::t 0 #f #f #f))
           (self (##structure object::t
                              norm-supers slots defaults
                              #f #f #f #f #f #f
                              state #f #f empty-tree #f #f)))
      (using ((state :- %object-state) (self :- object))
        (let loop ((rest norm-supers))
          (when (pair? rest)
            (let (parent (car rest))
              (unless (object? parent) (error "object dependency required"))
              (using (parent :- object)
                (depend-on-state! parent.%state self state)))
            (loop (cdr rest))))
        self))
    (let (obj (read-runtime.make-class-instance object::t
                supers: supers slots: slots defaults: defaults))
      (using (obj :- object) obj))))

;; Public topology reflection owns its spine; parent objects retain their identity.
;; Internal construction/lookup borrows %supers, avoiding public snapshot copies.
(def (object-supers (self : object)) (list-copy self.%supers))
;; Reflection preserves contribution order without exposing the persistent storage.
(def (object-slots (self : object)) => :list (prototype-map-list self.%slots))
;; Reflection returns an owned list while the persistent map remains shareable.
(def (object-defaults (self : object)) => :list (prototype-map-list self.%defaults))
;; Own the reflected catalog pairs while sharing descriptor objects as registered
;; sources. Catalog membership changes require a freshly constructed receiver.
(def (object-declarations (self : object)) => :list (prototype-map-list self.%declarations))
;; Expose only explicit instance assignments as constant specifications. Recursive
;; validation can retain them on a fresh receiver without copying computed caches;
;; ordinary prototype inheritance still does not inherit these assignments.
(def (object-override-specifications (self : object))
  (let (overrides self.%overrides)
    (if overrides
      (map (lambda (entry) (cons (car entry) ($constant-slot-spec (cdr entry))))
           (hash->list/sort overrides symbol<?)) '())))

;; Inspect one direct contribution without constructing the receiver or copying its catalog.
(def (object-direct-slot-specification (self : object) name (default #f))
  (prototype-map-ref self.%slots name default))

(def (object-direct-slot-declared? (self : object) name) => :boolean
  (not (eq? (prototype-map-ref self.%declarations name absent-value) absent-value)))

(def (object-slot-assigned? (self : object) (name : :symbol)) => :boolean
  (let (overrides self.%overrides)
    (if (and overrides (hash-key? overrides name)) #t #f)))

(def (object-direct-protocol? (self : object)) => :boolean
  (if self.%protocol #t #f))

;; Track dependencies on prototypes, protocol objects and declaration descriptors.
(def {S} (depend-on-object! (self : object) (source : S)) => :void
  (unless (object? source) (error "object dependency required"))
  (using (source :- object)
    (depend-on-state! source.%state self self.%state))
  (void))
(defspecializer {T} (depend-on-object!/object (self : object) (source : object))
  for: depend-on-object!
  => :void
  (depend-on-state! source.%state self self.%state)
  (void))
;; The caller must have captured a materialized assignment independent of
;; this slot. Ordinary reads and unclassified edits keep whole-owner edges.
(def (%depend-on-object-except-slot! (self :- object) (source :- object) slot)
  (depend-on-state! source.%state self self.%state slot))
;; Read-only revision identity for source-bound external caches.
(def {O} (object-revision (self : O)) => :fixnum
  (using (state (object-%state self) :- %object-state)
    state.revision))
(defspecializer {T} (object-revision/object (self : object))
  for: object-revision
  => :fixnum
  (using (state self.%state :- %object-state)
    state.revision))
;; SOURCES is an ordered list of POO objects. REVISIONS is the list captured
;; by (map object-revision sources) when a Lens or fragment was prepared.
;; Both lists must end together and every live revision must match its snapshot.
;; Compare revision fields without demanding slots or running callbacks.
(def (%object-revisions-current? (sources : :list) (revisions : :list)) => :boolean
  (if (let loop ((sources sources) (revisions revisions))
        (cond
          ((null? sources) (null? revisions))
          ((null? revisions) #f)
          (else (and (eq? (car revisions) (object-revision (car sources)))
                     (loop (cdr sources) (cdr revisions))))))
    #t #f))
;; Active construction is separate from slot computation: no partial method table
;; or instance is published when an inherited hook tries to read its own receiver.
(def active-object-constructions (make-parameter []))
;; Private, dynamically scoped receiver sets, built only from authenticated reads.
;; Nested replays retain outer ownership; no process-global read-only switch.
(def active-read-replays (make-parameter '()))
;; Clear all derived state together. Explicit instance assignments remain separate.
(def (clear-object-cache! (self : object)) => :void
  (set! self.%declaration-index #f)
  (set! self.%reads #f)
  (set! self.%instance #f)
  (set! self.%layout #f)
  (set! self.%precedence-list #f)
  (set! self.%slot-funs #f)
  (set! self.%all-slots #f)
  (void))
;; Refuse mutation during evaluation anywhere in the affected dependency closure.
(def (check-object-edit (self : object) state)
  (let ((constructions (active-object-constructions))
        (computations (active-slot-computations)))
    (when (or (and (pair? constructions) (memq self constructions))
              (and (pair? computations)
                   (let loop ((rest computations))
                     (and (pair? rest)
                          (or (eq? self (caar rest)) (loop (cdr rest)))))))
      (error "object mutation during computation")))
  (let (replays (active-read-replays))
    (when (and (pair? replays)
               (let loop ((rest replays))
                 (and (pair? rest)
                      (or (hash-key? (car rest) self) (loop (cdr rest))))))
      (error "object mutation during read replay"))))
;; Explicit invalidation preserves specifications and reaches shared descendants once.
(def (uninstantiate-object! (self : object))
  (invalidate-state! self self.%state check-object-edit clear-object-cache!))
;; Sealed sources reject all supported writes; invalidation alone remains allowed.
(def (before-object-edit! (self : object) (edited-slot #f))
  (using (state self.%state :- %object-state)
    (when state.sealed? (error "sealed prototype"))
    (invalidate-state! self state check-object-edit clear-object-cache! edited-slot)))
;; Seal the current receiver's specifications and explicit instance assignments.
;; Ancestors can still change through the invalidation protocol unless sealed too.
(def (seal-object! (self : object)) => object
  (using (state self.%state :- %object-state)
    (check-object-edit self state)
    (set! state.sealed? #t)
    self))
;; Replace direct specifications, invalidating every retained dependent cache.
(def (object-slots-set! (self : object) slots)
  (def next (prototype-map slots))
  (before-object-edit! self)
  (set! self.%slots next))
;; Replace direct defaults through the same invalidation discipline.
(def (object-defaults-set! (self : object) defaults)
  (def next (prototype-map defaults))
  (before-object-edit! self)
  (set! self.%defaults next))
;; Install a new protocol; old dependency edges conservatively remain valid.
(def (object-protocol-set! (self : object) protocol)
  (unless (or (not protocol) (object? protocol)) (error "protocol object required"))
  (before-object-edit! self)
  (when protocol (depend-on-object! self protocol))
  (set! self.%protocol protocol))
;; Replace parent topology only after C3 admission and cycle checks. Low-level
;; generated struct setters are internal escape hatches, not this public protocol.
(def (replace-object-supers! (self : object) supers)
  (def parents (flatten supers))
  (for-each (lambda (parent)
    (unless (object? parent) (error "prototype parent required"))
    (when (memq self (compute-object-precedence! parent)) (error "cyclic prototype revision"))) parents)
  (compute-object-precedence! (make-object supers: parents))
  (before-object-edit! self)
  (for-each (cut depend-on-object! self <>) parents)
  (set! self.%supers parents))
;; Standard generalized set! reaches the same checked topology/invalidation boundary.
(defalias object-supers-set! replace-object-supers!)
;; Resolve the most-specific explicit protocol after checked C3 linearization.
;; Core ormap returns the exact first protocol and never visits the suffix.
;; Select ONE protocol object: a missing hook there does not search other branches.
(def (object-protocol (self : object))
  (ormap object-%protocol self.%precedence-list))
;; The explicit metalevel base exposes only its pinned hook values. Ordinary
;; objects and arbitrary cycles retain the normal construction/slot guards.
(def (bootstrap-anchor self name)
  (and (object? self)
       (using (self :- object)
         (and (eq? self.%protocol self) self.%bootstrap
              (assq name self.%bootstrap)))))
;; Invoke one optional inherited hook. The continuation is the existing engine,
;; not a second evaluator; hook errors propagate and never install partial caches.
(def (invoke-object-hook (self : object) (name : :symbol) (next : :procedure) . args)
  (def protocol (object-protocol self))
  (cond
    ((bootstrap-anchor self name) => (lambda (entry) (apply (cdr entry) self next args)))
    ((and protocol (.slot? protocol name)) (apply (.ref protocol name) self next args))
    (else (next))))
