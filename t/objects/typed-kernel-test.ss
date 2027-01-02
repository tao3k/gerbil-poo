;;; -*- Gerbil -*-
;;; Gerbil v0.19 typed-kernel, nullable contract, Record/ClassType/InterfaceType bridge,
;;; and subclassability checks.
(import (only-in :gerbil/runtime/hash HashTable::interface)
        :std/error
        :std/iter
        :std/test
        :clan/poo/number
        :clan/poo/number/polynomial
        :clan/poo/object
        :clan/poo/object/prototype-map
        :clan/poo/object/slot-layout
        :clan/poo/object/state
        (only-in :clan/poo/support/base number-comparer)
        (only-in :clan/poo/support/io marshal-uint16 unmarshal-uint16)
        (only-in :clan/poo/support/json string<-json json<-string)
        :clan/poo/support/option
        :clan/poo/support/rationaldict
        :clan/poo/trie
        :clan/poo/type
        (only-in :clan/poo/object/slot-observation %call-with-recorded-slot-reads)
        (only-in :clan/poo/mop/methods/combination primary)
        (only-in :clan/poo/graph/scc partition partition-groups)
        (only-in :clan/poo/graph/schedule declaration)
        (only-in :clan/poo/graph/computation need both)
        (only-in :clan/poo/mop/prototype MonomorphicObject)
        (only-in :clan/poo/types/relation record-subtype?)
        (only-in :clan/poo/testing/type check-property)
        (only-in :clan/poo/types/object-contract ObjectContract. diagnose refine record->contract))

(export typed-kernel-test)

;; Downstream Yuanxu extends $computed-slot-spec for source-located slots.
;; Keep $computed-slot-spec non-final and verify subclassing stays valid.
(defstruct (test-located-slot $computed-slot-spec) (location) final: #t)

;; Sealed v0.19 struct used to verify ClassType + Record integration.
(defstruct kernel-point (x y) transparent: #t final: #t)

;; Custom nominal template instances verifying v0.19.1 deftemplate/definstance support.
(definstance PriceDict (RationalDictOf :fixnum))
(definstance IntOpt (SomeOf :fixnum))

;; Single-source-of-truth staged defrecord definitions (sealed struct, single-inheritance
;; struct, multi-inheritance class, and parametric defrecord-template/defrecord-instance).
(defrecord StagedPoint
  ((x : Integer)
   (y : Integer)
   (label : (Nullable String) := #f))
  sealed: #t)

(defrecord OpenBasePoint
  ((x : Integer)
   (y : Integer))
  sealed: #f)

(defrecord (OpenLabeledPoint OpenBasePoint)
  ((label : String := "origin"))
  sealed: #t)

(defrecord LocatedMixin
  ((host : String))
  class: #t sealed: #f)

(defrecord NamedMixin
  ((name : Symbol))
  class: #t sealed: #f)

(defrecord (ServiceEndpoint LocatedMixin NamedMixin)
  ((port : UInt := 8080))
  class: #t sealed: #t)

(defrecord WrappedCallbackRec
  ((fn : (Function [Integer] [Integer])))
  sealed: #t)

(defrecord-template {T} BoxedRec
  ((label : String)
   (value : T)))

(defrecord-instance IntBoxRec (BoxedRec Integer))
(defrecord-instance CountBoxRec (BoxedRec Integer))
(defrecord-instance StrBoxRec (BoxedRec String))

;; Generic compiled helper over the parametric BoxedRec template.
(def {T} (boxed-rec-value (b : (BoxedRec T))) => T b.value)

;; Typed interface helper exercising compiled vtable dispatch + extension methods.
(def (interface-roundtrip-codec (codec : PooCodec) val)
  (list (codec.element? val)
        (codec.valid? val)
        (codec.string<- val)
        (codec.<-string (codec.string<- val))
        (codec.roundtrip-bytes val)))

(def (interface-object-read (obj : PooObject) (slot : :symbol))
  (list (obj.slot? slot)
        (obj.ref slot)
        (obj.get-or 'absent-slot 99)
        (obj.all-slots)
        (obj.revision)
        (obj.instantiated?)))

(def (interface-lens-bump (lens : PooLens) state)
  (lens.modify (lambda (n) (+ n 10)) state))

;; Typed helpers whose compiled call sites select exported v0.19.1 defspecializers.
(def (typed-object-summary (o : object) (k : :symbol))
  (list (object-revision o)
        (object-instantiated? o)
        (.slot? o k)
        (.ref o k)
        (object-instantiated? o)
        (.all-slots o)
        (eq? (force-object o) o)
        (hash-ref (hash<-object o) k)))

(def (dynamic-object-summary o k)
  (list (object-revision o)
        (object-instantiated? o)
        (.slot? o k)
        (.ref o k)
        (object-instantiated? o)
        (.all-slots o)
        (eq? (force-object o) o)
        (hash-ref (hash<-object o) k)))

(def (typed-option-roundtrip (opt : IntOpt))
  (list (option-ref opt) (option-ref (map/option (lambda (n) (fx+ n 1)) opt))))

(def (typed-prototype-map-put (pm : %specifications) (k : :symbol) v)
  (prototype-map-put pm k v))

(def typed-kernel-test
  (test-suite "Gerbil v0.19 typed-kernel contracts, nullables, and type bridge"
    (test-case "nullable layout and state boundaries accept #f and reject foreign values"
      (def base (make-slot-layout '(a b) #f absent-value))
      (def st (make-object-state))
      (def derived (make-slot-layout '(a b c) #f absent-value previous: base state: st))
      (check-equal? (slot-layout-index derived 'a) 0)
      (check-equal? (slot-layout-index derived 'missing) #f)
      (check-exception (make-slot-layout '(a) #f absent-value previous: 42) contract-violation-error?)
      (check-exception (make-slot-layout '(a) #f absent-value state: 'bad) contract-violation-error?)
      (check-exception (make-slot-values '(a) #f '() absent-value previous: "bad") contract-violation-error?)
      (check-exception (make-slot-values '(a) #f '() absent-value state: 99) contract-violation-error?)
      (check-eq? (slot-values-layout (make-hash-table-symbolic)) #f)
      (check (layout? (slot-values-layout (make-slot-values '(a) #f '() absent-value))) => #t))

    (test-case "slot-cache nullable layout and access-cache contracts"
      (def owner (.o a: 10 b: 20))
      (def site (make-slot-cache 'a shapes: 2))
      (check-eq? (slot-cache-layout site) #f)
      (check-eq? (slot-cache-hit? site owner (object-revision owner) #f) #f)
      (check-eq? (slot-cache-hit? site owner (object-revision owner) 'not-a-layout) #f)
      (check-equal? (.ref/inline owner site) 10)
      (check (layout? (slot-cache-layout site)) => #t)
      (check (fixnum? (slot-cache-hit? site owner (object-revision owner) (object-%layout owner))) => #t)
      (check-eq? (slot-cache-hit? site owner (object-revision owner) 'not-a-layout) #f)
      (check-exception (slot-cache-hit? 'not-a-cache owner 0 #f) contract-violation-error?)
      (check-exception (slot-cache-layout 'not-a-cache) contract-violation-error?)
      (check-exception (slot-cache-offset 'not-a-cache (object-%layout owner)) contract-violation-error?))

    (test-case "prototype-map and rationaldict typed boundary contracts"
      (def pm (prototype-map '((a . 1) (b . 2)) policy: 'compact))
      (check-eq? (prototype-map-policy pm) 'compact)
      (check-equal? (prototype-map-ref pm 'a) 1)
      (check-equal? (prototype-map-ref pm 'z 'none) 'none)
      (check-exception (prototype-map-policy 'bad) contract-violation-error?)
      (check-exception (prototype-map-keys 'bad) contract-violation-error?)
      (check-exception (prototype-map-list 'bad) contract-violation-error?)
      (check-exception (prototype-map-remove 'bad 'a) contract-violation-error?)
      (check-exception (prototype-map-filter 'bad (lambda (_k _v) #t)) contract-violation-error?)
      (def rd (list->rationaldict '((1 . one) (2 . two))))
      (check-eq? (rationaldict-empty? rd) #f)
      (check-eq? (rationaldict-ref rd 2) 'two)
      (check-eq? (rationaldict-has-key? rd 3) #f)
      (check-exception (rationaldict-empty? 'bad) contract-violation-error?)
      (check-exception (rationaldict-ref 'bad 1) contract-violation-error?)
      (check-exception (rationaldict-put 'bad 1 'x) contract-violation-error?)
      (check-exception (rationaldict-remove 'bad 1) contract-violation-error?)
      (check-exception (rationaldict-has-key? 'bad 1) contract-violation-error?))

    (test-case "object protocol nullable path, safe invalid-receiver refusal, and $computed-slot-spec subclassability"
      (def plain (.o x: 1))
      (instantiate-object! plain)
      (check-eq? (object-protocol plain) #f)
      (check-exception (object-revision #f) RuntimeException?)
      (def proto (.o))
      (def with-proto (make-object slots: (list (cons 'x ($constant-slot-spec 2))) protocol: proto))
      (instantiate-object! with-proto)
      (check-eq? (object-protocol with-proto) proto)
      ;; Subclassing $computed-slot-spec remains supported for downstream consumers.
      (def loc-spec (make-test-located-slot (lambda (_self _super) 99) "test.ss:1"))
      (check ($computed-slot-spec? loc-spec) => #t)
      (check-equal? (test-located-slot-location loc-spec) "test.ss:1")
      (def loc-obj (make-object slots: (list (cons 'v loc-spec))))
      (check-equal? (.ref loc-obj 'v) 99))

    (test-case "ClassType, InterfaceType, Nullable, Record, and .gerbil-type bidirectional bridge"
      (def PointT (ClassType kernel-point::t))
      (def HashT (InterfaceType HashTable::interface))
      (def MaybeStrT (Nullable String))
      (def pt (make-kernel-point 3 4))
      (def ht (make-hash-table-eq))
      (check (element? Type PointT) => #t)
      (check (element? Type HashT) => #t)
      (check (element? Type MaybeStrT) => #t)
      (check (.@ PointT final?) => #t)
      (check-equal? (.@ PointT slots) '(x y))
      (check-eq? (type-gerbil-descriptor PointT) kernel-point::t)
      (check-eq? (type-gerbil-descriptor HashT) HashTable::interface)
      (check-equal? (type-gerbil-descriptor MaybeStrT) (list 'nullable string::t))
      (check-eq? (type-gerbil-descriptor String) string::t)
      (check-eq? (type-gerbil-descriptor Symbol) symbol::t)
      (check-eq? (type-gerbil-descriptor Keyword) keyword::t)
      (check-eq? (type-gerbil-descriptor Bytes) u8vector::t)
      (check-eq? (type-gerbil-descriptor Bool) boolean::t)
      (check-equal? (type-gerbil-descriptor (List String)) (list 'list string::t))
      (check-eq? (type-gerbil-descriptor (Tuple String Bool)) vector::t)
      (check-eq? (type-gerbil-descriptor (Pair Symbol String)) pair::t)
      (check-eq? (type-gerbil-descriptor (Map Symbol -> String)) HashTable::interface)
      (check-eq? (type-gerbil-descriptor Object) object::t)
      (check-eq? (type-gerbil-descriptor ObjectContract.) object::t)
      (check-eq? (type-gerbil-descriptor Number) number::t)
      (check-eq? (type-gerbil-descriptor Real) real::t)
      (check-eq? (type-gerbil-descriptor Integer) integer::t)
      (check-eq? (type-gerbil-descriptor UInt) integer::t)
      (check-eq? (type-gerbil-descriptor Float) flonum::t)
      (check-eq? (type-gerbil-descriptor Null) null::t)
      (check-eq? (type-gerbil-descriptor Unit) void::t)
      (check-eq? (type-gerbil-descriptor (Sum ok: String err: Symbol)) object::t)
      (check (element? PointT pt) => #t)
      (check (element? PointT '(3 4)) => #f)
      (check-eq? (validate PointT pt) pt)
      (check-exception (validate PointT 'bad) TypeError?)
      (check-equal? (length (diagnose PointT 'bad '(origin))) 1)
      (check (element? HashT ht) => #t)
      (check (element? HashT 42) => #f)
      (check-eq? (validate HashT ht) ht)
      (check-exception (validate HashT 42) TypeError?)
      (check (memq 'ref (.@ HashT methods)) ? pair?)
      (check (element? MaybeStrT #f) => #t)
      (check (element? MaybeStrT "ok") => #t)
      (check (element? MaybeStrT 123) => #f)
      (check-exception (ClassType 'not-a-class) contract-violation-error?)
      (check-exception (InterfaceType 'not-an-interface) contract-violation-error?)
      ;; Open POO Record seamlessly composes ClassType, InterfaceType, and Nullable fields.
      (def NodeRecord
        (Record origin: [PointT]
                index: [HashT]
                label: [MaybeStrT default: #f]))
      (check-eq? (type-gerbil-descriptor NodeRecord) object::t)
      (check (pair? (.@ NodeRecord sexp)) => #t)
      (def valid-node (.o origin: pt index: ht label: #f))
      (check (element? NodeRecord valid-node) => #t)
      (check-eq? (.@ (validate NodeRecord valid-node) origin) pt)
      (check (element? NodeRecord (.o origin: 'bad index: ht label: "x")) => #f)
      (check-exception (Record bad: ['not-a-type]) TypeError?)
      ;; Reverse direction: POO Record / Type -> Gerbil v0.19 `:~` contract predicate.
      (def node? (type-predicate NodeRecord))
      (def check-node (type-contract-validator NodeRecord))
      (check-eq? (using (n valid-node :~ node?) (.@ n origin)) pt)
      (check-exception (using (n (.o origin: 'bad index: ht) :~ node?) n) contract-violation-error?)
      (check-eq? (.@ (check-node valid-node) origin) pt)
      (check-exception (type-predicate 'not-a-type) TypeError?))

    (test-case "v0.19.1 deftemplate/definstance RationalDictOf and SomeOf nominal preservation"
      (def empty-prices (PriceDict (PriceDict::tree number-comparer)))
      (check (PriceDict? empty-prices) => #t)
      (check (rationaldict? empty-prices) => #f)
      (check (RationalDictOf::instance? empty-prices) => #t)
      (check (rationaldict-empty? empty-prices) => #t)
      (check (rationaldict-min-key empty-prices) => #f)
      (check (rationaldict-max-key empty-prices 'none) => 'none)
      (def prices (rationaldict-put (rationaldict-put empty-prices 3/2 150) 1/2 50))
      (check (PriceDict? prices) => #t)
      (check (rationaldict? prices) => #f)
      (check-equal? (rationaldict-ref prices 1/2) 50)
      (check-equal? (rationaldict-min-key prices) 1/2)
      (check-equal? (rationaldict-max-key prices) 3/2)
      (check-equal? (for/collect (entry prices) entry) '((1/2 . 50) (3/2 . 150)))
      (check-equal? (for/collect (entry (rationaldict-iter prices 1)) entry) '((3/2 . 150)))
      (check-equal? (rationaldict=? prices (list->rationaldict '((1/2 . 50) (3/2 . 150)))) #t)
      (check-exception (rationaldict-put prices 2 "not-a-fixnum") contract-violation-error?)
      (def trimmed (rationaldict-remove prices 1/2))
      (check (PriceDict? trimmed) => #t)
      (check-equal? (rationaldict->list trimmed) '((3/2 . 150)))
      (def opt (IntOpt 41))
      (check (IntOpt? opt) => #t)
      (check (Some? opt) => #f)
      (check (option? opt) => #t)
      (check-equal? (typed-option-roundtrip opt) '(41 42))
      (check-equal? (option-get/default opt (lambda () 0)) 41)
      (check-equal? (option-get/default #f (lambda () 0)) 0)
      (check-eq? (map/option (lambda (n) (fx+ n 1)) #f) #f)
      (check-exception (option-ref #f) Error?))

    (test-case "v0.19.1 defspecializer compiled fast paths agree with generic entries"
      (def o1 (.o a: 10 b: 20))
      (def o2 (.o a: 10 b: 20))
      (check-equal? (typed-object-summary o1 'a) (dynamic-object-summary o2 'a))
      (def pm (prototype-map '((a . 1)) policy: 'compact))
      (def pm-typed (typed-prototype-map-put pm 'b 2))
      (def pm-dyn (prototype-map-put pm 'b 2))
      (check-equal? (prototype-map-list pm-typed) (prototype-map-list pm-dyn))
      (check-exception (prototype-map-put pm "not-a-symbol" 3) Error?))

    (test-case "locked caches, continuation-free type predicates, and uint16/JSON codecs"
      ;; Locked caches preserve exact descriptor identity across lookups.
      (check-eq? (UIntN 16) (UIntN 16))
      (check-eq? (IntN 16) (IntN 16))
      (check-eq? (BytesN 16) (BytesN 16))
      ;; Continuation-free Tuple, Or, Union (including #f decoded element), Map, Polynomial.
      (def T2 (Tuple Integer String))
      (check (element? T2 #(1 "ok")) => #t)
      (check (element? T2 #(1 2)) => #f)
      (check (element? T2 #(1)) => #f)
      (def O2 (Or Integer String))
      (check-equal? (.call O2 .discriminant<- 42) 0)
      (check-equal? (.call O2 .discriminant<- "hi") 1)
      (check-equal? (.call O2 .discriminant<- #t) #f)
      (def U2 (Union Bool Integer))
      (check-equal? (.call U2 .<-json #f) #f)
      (check-equal? (.call U2 .<-json 7) 7)
      (check-equal? (.call U2 .json<- #f) #f)
      (check-exception (.call U2 .<-json "nope") Error?)
      (def M1 (Map String -> Integer))
      (check (element? M1 (hash ("a" 1) ("b" 2))) => #t)
      (check (element? M1 (hash ("a" 1) ("b" "bad"))) => #f)
      (check-equal? (vector-index-right positive? #(0 3 0 0)) 1)
      (check-equal? (vector-index-right positive? #(0 0 0)) #f)
      (check-equal? (.call Polynomial. .normalize #(1 2 0 0)) #(1 2))
      (check-equal? (.call Polynomial. .normalize #(0 0)) #())
      ;; Zero-alloc uint16 big-endian codec boundary round-trip.
      (for (n '(0 1 255 256 4660 65535))
        (def bytes (call-with-output-u8vector (lambda (p) (check-equal? (marshal-uint16 n p) 2))))
        (check-equal? (u8vector-length bytes) 2)
        (check-equal? (call-with-input-u8vector bytes unmarshal-uint16) n))
      ;; Hoisted JSON options deterministic key sorting + HashTable object decode.
      (def encoded (string<-json (hash ("z" 1) ("a" 2))))
      (check-equal? encoded "{\"a\":2,\"z\":1}")
      (def decoded (json<-string encoded))
      (check (hash-table? decoded) => #t)
      (check-equal? (hash-ref decoded "a") 2)
      (check-equal? (hash-ref decoded "z") 1))

    (test-case "continuation-free table/trie lookups, structural removal, locked weak caches, and scc backward pass"
      ;; Sentinel-backed .key? and .ref/opt preserve stored #f and reject absent keys.
      (def BoolTrie (SimpleTrie UInt Bool))
      (def t0 (.@ BoolTrie .empty))
      (check (.call BoolTrie .key? t0 0) => #f)
      (check (.call BoolTrie .ref/opt t0 0) => #f)
      (check-equal? (.call BoolTrie .ref t0 99 (lambda () 'missing)) 'missing)
      (def t1 (.call BoolTrie .acons 5 #f (.call BoolTrie .acons 1 #t t0)))
      (check (.call BoolTrie .key? t1 5) => #t)
      (check-equal? (.call BoolTrie .ref/opt t1 5) (some #f))
      (check (.call BoolTrie .key? t1 1) => #t)
      (check-equal? (.call BoolTrie .ref/opt t1 1) (some #t))
      (check (.call BoolTrie .key? t1 7) => #f)
      (check (.call BoolTrie .ref/opt t1 7) => #f)
      (check-equal? (.call BoolTrie .ref t1 1024 (lambda () 'missing)) 'missing)
      ;; Removing an absent key preserves exact structural identity of the trie root.
      (def t1-same (.call BoolTrie .remove t1 7))
      (check-eq? t1-same t1)
      ;; Removing a present key removes only that key.
      (def t2 (.call BoolTrie .remove t1 5))
      (check (.call BoolTrie .key? t2 5) => #f)
      (check-equal? (.call BoolTrie .ref/opt t2 1) (some #t))
      ;; Locked contribution evidence cache + function issuance cache idempotence.
      (def c (primary (lambda (_next x) x)))
      (check-equal? (.@ c qualifier) 'primary)
      (def FnT (Function [Integer] [Integer]))
      (def wrapped (validate FnT (lambda (x) (+ x 1))))
      (check-eq? (validate FnT wrapped) wrapped)
      (check-equal? (wrapped 41) 42)
      ;; Continuation-free sparse-ordinal-backward on both sparse and hub-spilled graphs.
      (def sparse-decl
        (declaration '(a b c d)
          (list (cons 'a (need 'b identity))
                (cons 'b (need 'a identity))
                (cons 'c (need 'b identity))
                (cons 'd (need 'c identity)))))
      (def sparse-part (partition sparse-decl))
      (check-equal? (partition-groups sparse-part) '((a b) (c) (d))))

    (test-case "zero-alloc hash iteration, continuation-free SCC certification, and MonomorphicObject JSON round-trip"
      ;; MonomorphicObject .json<- and .<-json avoid intermediate alist/hash->list allocations.
      (def IntMapObj (MonomorphicObject Integer))
      (def obj (.o a: 10 b: 20))
      (def encoded (.call IntMapObj .json<- obj))
      (check (hash-table? encoded) => #t)
      (check-equal? (hash-ref encoded 'a) 10)
      (check-equal? (hash-ref encoded 'b) 20)
      (def decoded (.call IntMapObj .<-json (hash ("x" 7) ("y" 9))))
      (check-equal? (.@ decoded x) 7)
      (check-equal? (.@ decoded y) 9)
      ;; Sum sexp construction via append-map preserves exact keyword-type order.
      (def TagSum (Sum ok: Integer err: String))
      (check-equal? (.@ TagSum sexp) '(Sum ok: Integer err: String))
      ;; Branching multi-node SCC exercises continuation-free certify-ordinal-return.
      (def branching-decl
        (declaration '(a b c d e)
          (list (cons 'a (both (need 'b identity) (need 'c identity) cons))
                (cons 'b (both (need 'c identity) (need 'a identity) cons))
                (cons 'c (both (need 'a identity) (need 'b identity) cons))
                (cons 'd (need 'a identity))
                (cons 'e (need 'd identity)))))
      (def branching-part (partition branching-decl))
      (check-equal? (partition-groups branching-part) '((a b c) (d) (e))))

    (test-case "Record., StructRecord., defrecord, inheritance, lenses, and Class/Typeclass round-trip"
      ;; Enhanced Record. prototype: sealed policy, literal sealed field compatibility, lenses, row syntax.
      (def OpenRec (Record x: [Integer] y: [Integer]))
      (def SealedRec (Record x: [UInt] y: [UInt] sealed: #t))
      (def LiteralSealedFieldRec (Record sealed: [Bool]))
      (check (record-type? OpenRec) => #t)
      (check (record-type? SealedRec) => #t)
      (check (record-type? StagedPoint.) => #t)
      (check (record-type? String) => #f)
      (check (element? LiteralSealedFieldRec (.o sealed: #t)) => #t)
      (check (element? SealedRec (.o x: 1 y: 2 extra: 3)) => #f)
      (check (element? OpenRec (.o x: 1 y: 2 extra: 3)) => #t)
      (def rx-lens (.call OpenRec .field-lens 'x))
      (def ro (.o x: 3 y: 4))
      (check-equal? (.call rx-lens .get ro) 3)
      (check-equal? (.call rx-lens .get (.call rx-lens .set 9 ro)) 9)
      (check-equal? (.@ ro x) 3)
      (check-exception (.call rx-lens .set "bad" ro) TypeError?)
      ;; Compiled defrecord: native Gerbil v0.19.1 struct contracts, dotted access, match.
      (def p (StagedPoint 3 4 #f))
      (check (StagedPoint? p) => #t)
      (check-equal? (using (q p : StagedPoint) (list q.x q.y q.label)) '(3 4 #f))
      (check-equal? (match p ((StagedPoint x y l) (list x y l))) '(3 4 #f))
      (check-exception (StagedPoint "not-an-int" 4 #f) contract-violation-error?)
      ;; First-class StructRecord. descriptor: element?, zero-copy validate, diagnostics.
      (check (element? Type StagedPoint.) => #t)
      (check-eq? (type-gerbil-descriptor StagedPoint.) StagedPoint::t)
      (check (element? StagedPoint. p) => #t)
      (check-eq? (validate StagedPoint. p) p)
      (check-equal? (diagnose StagedPoint. p '()) '())
      (check-equal? (length (diagnose StagedPoint. 'not-a-point '(root))) 1)
      ;; Function-wrapping validate returns a fresh struct-copy without mutating original.
      (def raw-fn (lambda (n) (+ n 1)))
      (def cb (WrappedCallbackRec raw-fn))
      (def cb-checked (validate WrappedCallbackRec. cb))
      (check (WrappedCallbackRec? cb-checked) => #t)
      (check (eq? (WrappedCallbackRec-fn cb) raw-fn) => #t)
      (check-equal? ((WrappedCallbackRec-fn cb-checked) 41) 42)
      (check-exception ((WrappedCallbackRec-fn cb-checked) "bad") TypeError?)
      ;; JSON, string, binary marshal/unmarshal, sexp, and tuple round-trips with default omission.
      (def p-labeled (make-struct-record StagedPoint. x: 10 y: 20 label: "hi"))
      (def p-default (make-struct-record StagedPoint. x: 10 y: 20))
      (check-equal? p-default (StagedPoint 10 20 #f))
      (check-exception (make-struct-record StagedPoint. x: 10) Error?)
      (check-exception (make-struct-record StagedPoint. x: 10 y: 20 bogus: 1) Error?)
      (check-equal? (.call StagedPoint. .<-string (.call StagedPoint. .string<- p-labeled)) p-labeled)
      (check-equal? (.call StagedPoint. .<-string (.call StagedPoint. .string<- p-default)) p-default)
      (check-equal? (.call StagedPoint. .<-bytes (.call StagedPoint. .bytes<- p-labeled)) p-labeled)
      (check-equal? (.call StagedPoint. .<-bytes (.call StagedPoint. .bytes<- p-default)) p-default)
      (check-equal? (.call StagedPoint. .sexp<- p-labeled) '(StagedPoint 10 20 "hi"))
      (check-equal? (.call StagedPoint. .<-tuple (.call StagedPoint. .tuple<- p-labeled)) p-labeled)
      ;; Class-style <-> Typeclass-style bidirectional projection (.object<- / .<-object).
      (def p-obj (.call StagedPoint. .object<- p-labeled))
      (check (object? p-obj) => #t)
      (check-equal? (.@ p-obj x) 10)
      (check-equal? (.@ p-obj label) "hi")
      (check-equal? (.call StagedPoint. .<-object p-obj) p-labeled)
      (check-equal? (.call StagedPoint. .<-object (.o x: 5 y: 6)) (StagedPoint 5 6 #f))
      (check-exception (.call StagedPoint. .<-object (.o x: 5)) TypeError?)
      ;; Pure functional struct-copy Lens laws (GetPut, PutGet, PutPut).
      (def sx-lens (.call StagedPoint. .field-lens 'x))
      (def p-updated (.call sx-lens .set 77 p-labeled))
      (check-equal? (.call sx-lens .get p-updated) 77)
      (check-equal? (.call sx-lens .get p-labeled) 10)
      (check-equal? (.call sx-lens .set (.call sx-lens .get p-labeled) p-labeled) p-labeled)
      (check-equal? (.call sx-lens .set 99 (.call sx-lens .set 77 p-labeled))
                    (.call sx-lens .set 99 p-labeled))
      (check-exception (.call sx-lens .set "bad" p-labeled) TypeError?)
      ;; Single-inheritance defrecord struct + multi-inheritance defrecord class.
      (def lp (OpenLabeledPoint 1 2 "north"))
      (check (OpenBasePoint? lp) => #t)
      (check (OpenLabeledPoint? lp) => #t)
      (check (element? OpenLabeledPoint. lp) => #t)
      (check-equal? (.call OpenLabeledPoint. .<-bytes (.call OpenLabeledPoint. .bytes<- lp)) lp)
      (check-equal? (.call OpenLabeledPoint. .<-object (.o x: 3 y: 4))
                    (OpenLabeledPoint 3 4 "origin"))
      (def ep (make-struct-record ServiceEndpoint. host: "localhost" name: 'api))
      (check (LocatedMixin? ep) => #t)
      (check (NamedMixin? ep) => #t)
      (check (ServiceEndpoint? ep) => #t)
      (check (element? ServiceEndpoint. ep) => #t)
      (check-equal? (.call ServiceEndpoint. .<-string (.call ServiceEndpoint. .string<- ep)) ep)
      (check-equal? (.call ServiceEndpoint. .<-bytes (.call ServiceEndpoint. .bytes<- ep)) ep)
      ;; Parametric defrecord-template & defrecord-instance nominal isolation + generics.
      (def ib (IntBoxRec "count" 42))
      (def cb2 (CountBoxRec "total" 42))
      (def sb (StrBoxRec "msg" "ok"))
      (check (IntBoxRec? ib) => #t)
      (check (CountBoxRec? ib) => #f)
      (check (BoxedRec::instance? ib) => #t)
      (check (BoxedRec::instance? sb) => #t)
      (check-equal? (boxed-rec-value ib) 42)
      (check-equal? (boxed-rec-value cb2) 42)
      (check-equal? (boxed-rec-value sb) "ok")
      (check-exception (IntBoxRec "count" "bad") contract-violation-error?)
      (check (element? IntBoxRec. ib) => #t)
      (check (element? CountBoxRec. ib) => #f)
      (check-equal? (.call IntBoxRec. .<-bytes (.call IntBoxRec. .bytes<- ib)) ib)
      (check-equal? (.call StrBoxRec. .<-string (.call StrBoxRec. .string<- sb)) sb))

    (test-case "native Gerbil v0.19.1 interfaces, row subtyping, contracts, and StructRecord PBT"
      ;; Native PooObject interface + extension methods + slot-read observation parity.
      (def sample-obj (.o a: 10 b: 20))
      (defvalues (iface-res reads)
        (%call-with-recorded-slot-reads
          (lambda () (interface-object-read sample-obj 'a))))
      (check-equal? iface-res (list #t 10 99 '(a b) 0 #t))
      (check (pair? reads) => #t)
      (def obj-view (PooObject sample-obj))
      (check-equal? (PooObject-alist obj-view) '((a . 10) (b . 20)))
      ;; Native PooType + PooCodec interfaces + extension methods.
      (def p (StagedPoint 5 8 "tag"))
      (def codec-res (interface-roundtrip-codec StagedPoint. p))
      (check-equal? (list-ref codec-res 0) #t)
      (check-equal? (list-ref codec-res 1) #t)
      (check-equal? (list-ref codec-res 3) p)
      (check-equal? (list-ref codec-res 4) p)
      (def pt-type (PooType StagedPoint.))
      (check-eq? (PooType-gerbil-type pt-type) StagedPoint::t)
      (check ((PooType-predicate pt-type) p) => #t)
      (check-eq? ((PooType-validator pt-type) p) p)
      ;; Native PooLens interface + modify + compose-lens.
      (def x-lens (.call StagedPoint. .field-lens 'x))
      (check-equal? (StagedPoint-x (interface-lens-bump x-lens p)) 15)
      (def outer-rec (Record point: [StagedPoint.]))
      (def composed-lens (PooLens-compose-lens (PooLens (.call outer-rec .field-lens 'point)) (PooLens x-lens)))
      (def wrapped-obj (.o point: p))
      (check-equal? (PooLens-get composed-lens wrapped-obj) 5)
      (check-equal? (StagedPoint-x (.@ (PooLens-set composed-lens 33 wrapped-obj) point)) 33)
      ;; Row subtyping across Record. and compiled StructRecord. + nominal subclass checks.
      (def OpenXY (Record x: [Integer] y: [Integer]))
      (def ClosedXY (Record x: [UInt] y: [UInt] sealed: #t))
      (def WideXYZ (Record x: [UInt] y: [UInt] z: [String]))
      (check (record-subtype? ClosedXY OpenXY) => #t)
      (check (record-subtype? WideXYZ OpenXY) => #t)
      (check (record-subtype? OpenXY ClosedXY) => #f)
      (check (record-subtype? OpenLabeledPoint. OpenBasePoint.) => #t)
      (check (record-subtype? OpenBasePoint. OpenLabeledPoint.) => #f)
      (check (nominal-class-subtype? OpenLabeledPoint. OpenBasePoint.) => #t)
      (check (nominal-class-subtype? ServiceEndpoint. LocatedMixin.) => #t)
      (check (nominal-class-subtype? StagedPoint. OpenBasePoint.) => #f)
      ;; record->contract projection into ObjectContract. + refine.
      (def pt-contract
        (refine (record->contract StagedPoint.)
                (lambda (candidate location)
                  (if (>= (.@ candidate x) 0) '()
                    [(.o kind: 'negative-x path: (append location '(x)))]))))
      (check-equal? (diagnose pt-contract (.call StagedPoint. .object<- (StagedPoint 3 4 #f)) '()) '())
      (check-equal? (length (diagnose pt-contract (.call StagedPoint. .object<- (StagedPoint -1 4 #f)) '())) 1)
      ;; Automatic PBT check-property directly on compiled defrecord (StructRecord.).
      (def prop-ok
        (check-property StagedPoint.
          (lambda (pt)
            (and (StagedPoint? pt)
                 (equal? (.call StagedPoint. .<-bytes (.call StagedPoint. .bytes<- pt)) pt)))
          seed: 17 cases: 12 size: 8))
      (check-eq? (.@ prop-ok status) 'passed)
      (def prop-fail
        (check-property OpenBasePoint.
          (lambda (pt) (not (> (OpenBasePoint-x pt) 0)))
          seed: 17 cases: 30 size: 10 shrink-budget: 50))
      (check-eq? (.@ prop-fail status) 'failed)
      (check (OpenBasePoint? (.@ prop-fail counterexample)) => #t)
      (check-equal? (OpenBasePoint-x (.@ prop-fail counterexample)) 1))))
