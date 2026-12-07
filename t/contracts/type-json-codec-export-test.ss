;;; Verify `:clan/poo/type` directly re-exports JSON/S-exp codec generics
;;; (`<-json`, `json<-`, `sexp<-`, `:sexp`) so contract-driven JSON decoding
;;; and validation need not import `:clan/poo/mop` (and its CLOS subsystem).
(export type-json-codec-export-test)

(import :std/test
        :std/encoding/json
        (only-in :clan/poo/object .o .ref .@ .+)
        (only-in :clan/poo/type
                 Record String Bool List Enum Union Exactly OrFalse
                 validate element? TypeError?
                 :sexp sexp<- json<- <-json)
        (only-in :clan/poo/number Integer Real))

(def ModeType (Union (Exactly "alpha") (Exactly "beta")))

(def InnerContract
  (Record
    mode:  [ModeType default: "alpha"]
    limit: [Integer default: 64]))

(def OuterContract
  (Record
    name:   [String]
    active: [Bool default: #t]
    weight: [Real default: 1.0]
    tags:   [(List String) default: '()]
    note:   [(OrFalse String) default: #f]
    inner:  [InnerContract]))

(def type-json-codec-export-test
  (test-suite "test :clan/poo/type direct JSON/S-exp codec exports without CLOS MOP"
    (test-case "decode, validate, and encode via :clan/poo/type alone"
      (check (<-json String "hello") => "hello")
      (check (json<- String "hello") => "hello")
      (check (validate Bool #t) => #t)
      (check (validate (Enum alpha beta) 'alpha) => 'alpha)
      (check (element? (Enum alpha beta) 'gamma) => #f)
      (check-exception (validate (Enum alpha beta) 'gamma) TypeError?)
      (check (validate Integer (<-json Integer 42)) => 42)
      (check (validate (List String) (<-json (List String) '("a" "b"))) => '("a" "b"))
      (check (validate (OrFalse String) #f) => #f)
      (check (validate (OrFalse String) "ok") => "ok")
      (check (sexp<- String "x") => "x")
      (let* ((in-obj (.o mode: "beta" limit: 128))
             (outer  (.o name: "demo" active: #t weight: 0.85 tags: '("v1") note: #f inner: in-obj))
             (jtxt   (json->string (json<- OuterContract outer)))
             (parsed (string->json jtxt (JSONReadOptions key-as-symbol: #f array-as-vector: #f object-as-hash: #t)))
             (rt     (<-json OuterContract parsed)))
        (check (element? InnerContract in-obj) => #t)
        (check (element? OuterContract outer) => #t)
        (check (element? OuterContract rt) => #t)
        (check (.ref rt 'name) => "demo")
        (check (.ref (.ref rt 'inner) 'mode) => "beta")
        (check (.ref (.ref rt 'inner) 'limit) => 128)))))
