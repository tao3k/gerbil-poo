;;; Native Gerbil v0.19.1 Interfaces & Extension Methods for POO Protocols
;;; Provides compiled vtable dispatch and dotted method calls over POO objects,
;;; type descriptors, codecs, lenses, and prisms without breaking dynamic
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

;; Native :std/iter Iterator yielding (slot . value) pairs over any POO object
;; while preserving slot-read observation parity.
(def (in-object (obj : object)) => Iterator
  (in-list (map (lambda (slot) (cons slot (.ref obj slot))) (.all-slots obj))))

(definterface-extension-method PooObject (iter self) => Iterator
  (in-object (interface-instance-object self)))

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

(interface PooPrism
  (preview state) => :t
  (review value) => :t)

(implement PooPrism object
  (preview (lambda (self state) (.call Prism. .preview self state)))
  (review (lambda (self value) (.call Prism. .review self value))))

(definterface-extension-method PooPrism (matching? self state) => :boolean
  (if (Some? (self.preview state)) #t #f))

(definterface-extension-method PooPrism (preview-or self state default)
  (let (hit (self.preview state))
    (if (Some? hit) (Some-value hit) default)))

(definterface-extension-method PooPrism (modify-if self (f : :procedure) state)
  (let (hit (self.preview state))
    (if (Some? hit) (self.review (f (Some-value hit))) state)))

(definterface-extension-method PooPrism (compose-prism self (inner : PooPrism)) => PooPrism
  (PooPrism (prism-of
              (lambda (s)
                (let (mid (self.preview s))
                  (and (Some? mid) (inner.preview (Some-value mid)))))
              (lambda (v)
                (self.review (inner.review v))))))
