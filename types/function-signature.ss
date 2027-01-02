;;; Structural Function admission below the Type bootstrap; validators are injected.
(import (only-in :std/list/list append-map map-in-order delete-duplicates/hash)
        (only-in :std/list/plist alist->plist)
        (only-in ../support/base require-value)
        (only-in ../object .get replay-slot-reads!)
        (only-in ../object/slot-observation %call-with-recorded-slot-reads %record-slot-reads!))

(export covers-signatures? decode-arguments signature-shape? select-signature normalize-arguments encode-arguments wrap-function check-results)

;; Decode Gerbil's keyword escapes without executing defaults or validators.
;; With no declared keyword API, retain positional keyword values verbatim.
(def (decode-arguments (arguments : :list) keyword-mode?)
  (if (not keyword-mode?) (cons arguments [])
    (let loop ((rest arguments) (pos []) (keys []))
      (match rest
        ([] (cons (reverse pos) (reverse keys)))
        ([#!rest . tail] (cons (append (reverse pos) tail) (reverse keys)))
        ([#!key value . tail] (loop tail (cons value pos) keys))
        ([#!key] #f)
        ([(? keyword? key) value . tail]
         (and (not (assq key keys)) (loop tail pos (cons (cons key value) keys))))
        ([(? keyword?) ] #f)
        ([value . tail] (loop tail (cons value pos) keys))))))
;; Match arity and keyword presence only. A rejected shape executes no child check.
(def (row-shape? signature row) => :boolean
  (if (and row
        (let* ((count (length (car row))) (required (length (.get signature inputs)))
               (optional (.get signature optional)) (keys (cdr row)))
          (and (>= count required)
               (or (.get signature rest) (<= count (+ required (length optional))))
               (every (lambda (entry) (assq (car entry) (.get signature keywords))) keys)
               (every (lambda (key) (assq key keys)) (.get signature required-keywords)))))
    #t #f))
;; Share one keyword interpretation across all clauses; overlapping shapes select
;; the first clause, like case-lambda. Type refusal never tries a later clause.
(def (signature-shape? signature (arguments : :list) (keyword-mode? (pair? (.get signature keywords)))) => :boolean
  (if (row-shape? signature (decode-arguments arguments keyword-mode?)) #t #f))
;; Return the original descriptor identity so generators can report the chosen clause.
(def (select-signature (signatures : :list) (arguments : :list))
  (def keyword-mode? (ormap (lambda (signature) (pair? (.get signature keywords))) signatures))
  (def row (decode-arguments arguments keyword-mode?))
  (find (lambda (signature) (row-shape? signature row)) signatures))
;; Standard alist->plist preserves supplied keyword order and exact payloads.
;; Gerbil's #!rest escape prevents keyword-valued positional arguments from being
;; reinterpreted by the target's keyword dispatcher.
(def (encode-arguments (positionals : :list) (keywords : :list) keyword-mode?)
  (if keyword-mode?
    (append (alist->plist keywords) (cons #!rest positionals)) positionals))
;; Omitted defaults stay omitted and execute in the target; only supplied positions
;; acquire checks. Nested Function validators return wrappers through the same map.
(def (normalize-arguments signature (arguments : :list) keyword-mode? (check : :procedure))
  (def row (decode-arguments arguments keyword-mode?))
  (def types (append (.get signature inputs) (.get signature optional)))
  (def positionals
    (let loop ((values (car row)) (types types))
      (if (null? values) []
        (cons (check (if (pair? types) (car types) (.get signature rest)) (car values))
              (loop (cdr values) (if (pair? types) (cdr types) []))))))
  (def keywords (map-in-order (lambda (entry)
    (cons (car entry) (check (cdr (assq (car entry) (.get signature keywords))) (cdr entry)))) (cdr row)))
  (encode-arguments positionals keywords keyword-mode?))
;; Check the exact returned row before transporting any cache successor. Each
;; Type may replace its value with a recursively wrapped Function/container.
(def (check-results descriptor signature (results : :list) (check : :procedure) (refuse : :procedure))
  (def outputs (.get signature outputs))
  (unless (= (length outputs) (length results)) (refuse descriptor results))
  (map-in-order check outputs results))
;; Only a procedure issued by this validator can supply its original target.
;; The weak key owns the provenance lifetime. Raw targets are never interned.
(defstruct function-issuance
  (descriptor (target :- :procedure) (check :- :procedure) (refuse :- :procedure) (policy :- :list) (reads :- :list))
  final: #t)
(def function-issuances
  (make-hash-table-eq weak-keys: #t lock: (make-mutex 'function-issuances)))

;; A signature may expose mutable Scheme list spines. Snapshot the topology
;; independently of the native slot reads, comparing Type leaves by identity.
(def (copy-policy value)
  (if (pair? value) (cons (copy-policy (car value)) (copy-policy (cdr value))) value))
(def (same-policy? left right) => :boolean
  (if (cond ((pair? left)
             (and (pair? right) (same-policy? (car left) (car right))
                  (same-policy? (cdr left) (cdr right))))
            (else (eq? left right)))
    #t #f))
(def (signature-policy (signatures : :list))
  (map (lambda (signature)
         (list signature (copy-policy (.get signature inputs))
               (copy-policy (.get signature optional))
               (copy-policy (.get signature keywords))
               (copy-policy (.get signature required-keywords))
               (.get signature rest) (copy-policy (.get signature outputs))))
       signatures))
(def (function-support-current? reads) => :boolean
  (if (with-catch (lambda (_stale) #f)
        (lambda () (replay-slot-reads! reads void) #t))
    #t #f))

;; Validate arguments before one body invocation, then validate every returned value.
;; Target body/default errors propagate exactly and cannot cause overload fallback.
(def (wrap-function descriptor procedure read-signatures (check : :procedure) (refuse : :procedure))
  (require-value procedure procedure? (lambda () (refuse descriptor procedure)))
  (using (read-signatures : :procedure)
    (def signatures #f)
    (defvalues (policy reads)
      (%call-with-recorded-slot-reads
        (lambda ()
          (set! signatures (read-signatures))
          (signature-policy signatures)) unique-roots?: #t))
    (replay-slot-reads! reads void)
    (%record-slot-reads! reads)
    (def prior (hash-get function-issuances procedure))
    (def same-issuer?
      (and prior (eq? descriptor (function-issuance-descriptor prior))
           (eq? check (function-issuance-check prior))
           (eq? refuse (function-issuance-refuse prior))))
    (if (and same-issuer? (same-policy? policy (function-issuance-policy prior))
             (function-support-current? (function-issuance-reads prior)))
      procedure
      (let* ((target (if same-issuer? (function-issuance-target prior) procedure))
             (wrapped (checking-procedure descriptor target signatures check refuse)))
        (hash-put! function-issuances wrapped
          (make-function-issuance descriptor target check refuse policy reads))
        wrapped))))

(def (checking-procedure descriptor (procedure : :procedure) (signatures : :list) (check : :procedure) (refuse : :procedure)) => :procedure
  (let (keyword-mode? (ormap (lambda (signature) (pair? (.get signature keywords))) signatures))
    (lambda arguments
      (def signature (select-signature signatures arguments))
      (unless signature (refuse descriptor arguments))
      (def normalized (normalize-arguments signature arguments keyword-mode? check))
    (call/values (lambda () (apply procedure normalized))
        (lambda results
          (apply values (check-results descriptor signature results check refuse)))))))

;; Compare first-selected clauses in the actual wire modes. Keyword decoding
;; bounds raw length by n+2k through 2n+2k+1; all arities above the largest fixed
;; prefix share one rest representative. Cross-mode positional sources are chosen
;; by RAW arity, never by the target's decoded arity or a preferred later case.
;; Callbacks receive the target row, source row and independent raw/decoded precision ceilings.
;; The precision ceiling includes every bounded target raw spelling, not only arity.
;; The Type layer may discharge an impossible SUPPLIED row only after first
;; selection; shape-only coverage passes a false witness and retains every row.
(def (covers-signatures? (source : :list) (target : :list) (work : :procedure) (related : :procedure) (wire-related : :procedure) (row-empty? : :procedure)) => :boolean
  ;; One interpretation applies to every clause of each ordered descriptor.
  (def source-mode? (and (ormap (lambda (s) (pair? (.get s keywords))) source) #t))
  ;; The target supplies the decoded shape regions and declared key universe.
  (def target-mode? (and (ormap (lambda (s) (pair? (.get s keywords))) target) #t))
  ;; A shared mode keeps the original selector/normalizer path.
  (def same-mode? (eq? source-mode? target-mode?))
  (let* ((signatures (append source target))
         (maximum (foldl (lambda (s largest)
           (work)
           (def width (+ (length (.get s inputs)) (length (.get s optional))))
           (max largest width (if (and (not source-mode?) target-mode? (memq s target))
             (+ (* 2 width) (* 2 (length (.get s keywords))) 1) 0))) 0 signatures))
         (decoded-maximum (if (and (not source-mode?) target-mode?)
           (foldl (lambda (s largest) (work) (max largest (+ (length (.get s inputs)) (length (.get s optional))))) 0 target)
           maximum))
         (limits (cons maximum decoded-maximum))
         (keys (delete-duplicates/hash
           (append-map (lambda (s) (work) (map car (.get s keywords))) target))))
    ;; Stream raw length representatives; clamping the interval retains every
    ;; possible first source clause and each repeated rest Type exactly once.
    (def (raw-covered? expected (arguments : :list) (count : :fixnum) (keys : :list)) => :boolean
      (def minimum (+ count (* 2 (length keys))))
      (def maximum-raw (if (> count decoded-maximum) (1+ maximum)
        (+ (* 2 count) (* 2 (length keys)) 1)))
      (if (let rows ((raw-count (min minimum (1+ maximum))))
            (work)
            (def raw-arguments (make-list raw-count #f))
            (def actual (select-signature source raw-arguments))
            (def wire (wire-related actual expected arguments source-mode? target-mode? raw-arguments limits))
            (and wire
              (or (eq? wire 'empty)
                  (and actual (related actual expected arguments source-mode? target-mode? raw-arguments limits)))
              (or (= raw-count (min maximum-raw (1+ maximum))) (rows (1+ raw-count)))))
        #t #f))
    ;; Canonical masks describe presence, not the caller's wire order/spelling.
    (def (row-covered? (count : :fixnum) (keys : :list)) => :boolean
      (work)
      (def arguments (encode-arguments (make-list count 'Any)
        (map (lambda (key) (cons key 'Any)) keys) target-mode?))
      (def expected (select-signature target arguments))
      ;; Commit to the original first target clause before consulting its
      ;; supplied-Type witness. A dead clause never exposes a later overload.
      (if (or (not expected) (row-empty? expected arguments target-mode?)
            (if (and (not source-mode?) target-mode?)
              (raw-covered? expected arguments count keys)
              (let (actual (select-signature source arguments))
                (and actual
                  (or same-mode? (wire-related actual expected arguments source-mode? target-mode? arguments limits))
                  (related actual expected arguments source-mode? target-mode? arguments limits)))))
        #t #f))
    ;; Stream key subsets and arity cells under the SAME admission quota.
    (if (let counts ((count 0))
          (and (let subsets ((remaining keys) (supplied []))
                 (work)
                 (if (null? remaining) (row-covered? count (reverse supplied))
                   (and (subsets (cdr remaining) supplied)
                        (subsets (cdr remaining) (cons (car remaining) supplied)))))
               (or (= count (+ decoded-maximum 1)) (counts (+ count 1)))))
      #t #f)))
