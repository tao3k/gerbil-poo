;; Instantiate atomically with respect to Gerbil exceptions. Mutating callbacks and
;; concurrent reads/writes are outside the sequential protocol, and are rejected
;; for actively evaluated receivers rather than returning a partially built value.
(defrule (instantiate-with-preparation! self (result dependencies) prepare finish)
  (begin
    (unless (object? self) (error "Not an object"))
    (unless (object-%instance self)
      (when (memq self (active-object-constructions)) (error "recursive object construction"))
      (parameterize ((active-object-constructions (cons self (active-object-constructions))))
        (try
          (defvalues (result dependencies)
            (%call-with-recorded-slot-reads
              (lambda ()
                (compute-object-precedence! self)
                prepare)))
          finish
          (catch (cause) (clear-object-cache! self) (raise cause)))))))

(defrule (prepare-slot-values self previous)
  (let* ((funs (object-%slot-funs self))
         (keys
           (if (%standard-symbol-table-for-each? funs)
             (let* ((vec (&raw-table-table (interface-instance-object funs)))
                    (len (vector-length vec)))
               (let loop ((i 0) (acc '()))
                 (if (fx< i len)
                   (let (k (vector-ref vec i))
                     (loop (fx+ i 2) (if (symbol? k) (cons k acc) acc)))
                   acc)))
             (hash-keys funs))))
    (make-slot-values keys (object-%overrides self)
      (if (eq? (object-%protocol self) self) (or (object-%bootstrap self) []) [])
      absent-value previous: previous state: (object-%state self))))

(defrule (publish-preparation! self instance dependencies)
  (begin
    (set! (object-%instance self) instance)
    (hash-put! (object-read-table self) '(preparation)
      (object-record-read self '(preparation) instance dependencies))))

(def (instantiate-object! self previous: (previous #f))
  (instantiate-with-preparation! self (instance dependencies)
    (begin
      (compute-slot-funs! self)
      (prepare-slot-values self previous))
    (publish-preparation! self instance dependencies)))

;; Only first demand carries a compiled method across instance preparation.
;; An ordinary HashTable result needs no pair or extra recording state.
(def (instantiate-for-demand! self previous requested)
  (instantiate-with-preparation! self (prepared dependencies)
    (let* ((constant (compile-slot-funs-for-demand! self requested))
           (instance (prepare-slot-values self previous)))
      (if constant (cons instance constant) instance))
    (let (instance (if (pair? prepared) (car prepared) prepared))
      (publish-preparation! self instance dependencies)
      (and (pair? prepared) (cdr prepared)))))

(defclass (InvalidObject Exception) (slots) transparent: #t final: #t)
(def (invalid-object-summary (self : object))
  (InvalidObject slots: (append (prototype-map-keys self.%slots)
    (prototype-map-keys self.%defaults) (prototype-map-keys self.%declarations))))

;; A hook can see its candidate order internally before it has been admitted.
;; Readiness is conservative during construction and never invokes a hook.
(def (object-precedence-ready? self) => :boolean
  (if (and (object? self) (object-%precedence-list self)
           (not (memq self (active-object-constructions))))
    #t #f))

;; Visit an admitted order without exposing the cached list. The selector
;; sees one prototype at a time, and its first true result ends the search.
(def (object-find-in-precedence self (select : :procedure))
  (and (object-precedence-ready? self)
       (ormap select (object-%precedence-list self))))

;; Public inspection owns its spine; mutating it cannot edit cached C3 membership.
;; Internal construction borrows the private result without per-call snapshot copies.
(def (compute-precedence-list! (self : object) (heads : :list := '()))
  (list-copy (compute-object-precedence! self heads)))
(extern namespace: clan/poo/object/read-route %gc-scratch-routes-current?)
;; Delegate ordering to core C4. Hook continuations receive independent snapshots;
;; compare against the private canonical order and retain only that canonical order.
;; Hook errors and changed/improper orders clear the candidate cache before escape.
(def (compute-object-precedence! (self : object) (heads : :list := '()))
  ;; Default warm queries need neither traversal state nor a second admission.
  ;; Explicit diagnostic heads retain their original preparation and error order.
  (or (and (null? heads) (object-%precedence-list self))
      ;; C4 returns the head itself when there are no parents. Skip the
      ;; temporary active set only when none of its delegates can call out.
      (and (null? heads) (null? (object-%supers self)) (not (object-%protocol self))
           (%gc-scratch-routes-current?)
           (let (order (list self))
             (set! (object-%precedence-list self) order)
             order))
      ;; Single-parent fast path: C4([self], [super]) = (cons self L[super])
      ;; when super already owns its precedence list, no cycle is present,
      ;; and no protocol object exists anywhere in the chain.
      (and (null? heads)
           (let (supers (object-%supers self))
             (and (pair? supers) (null? (cdr supers))
                  (let* ((super (car supers))
                         (super-cpl (and (object? super) (object-%precedence-list super))))
                    (and super-cpl
                         (not (object-%protocol self))
                         (not (memq self super-cpl))
                         (not (ormap object-%protocol super-cpl))
                         (%gc-scratch-routes-current?)
                         (let (order (cons self super-cpl))
                           (set! (object-%precedence-list self) order)
                           order))))))
      (let ()
      (def active (make-hash-table-eq))
      (for-each (lambda (head) (hash-put! active head #t)) heads)
      (let compute ((object self) (heads heads))
        (cond
         ((object-%precedence-list object))
         ((hash-key? active object)
          (error "Circular precedence graph" (member object heads)))
         (else
          (hash-put! active object #t)
          (parameterize ((active-object-constructions (cons object (active-object-constructions))))
            (let (precedence-list
                (first-value
                 (c4-linearize*
                  [object] (list (object-%supers object)) suffix: (lambda (_) #f)
                  get-precedence-list:
                  (lambda (super) (compute super [object . heads]))
                  eq: eq?
                  get-name: invalid-object-summary)))
            (hash-remove! active object)
            (set! (object-%precedence-list object) precedence-list)
            (try
              (let (chosen (invoke-object-hook object 'compute-precedence-list (lambda () (list-copy precedence-list))))
                (unless (and (list? chosen) (= (length chosen) (length precedence-list))
                             (andmap eq? chosen precedence-list))
                  (error "inheritance hook must preserve checked C3 order"))
                precedence-list)
              (catch (cause) (clear-object-cache! object) (raise cause)))))))))))

;; Resolve/register each finite catalog before running ANY definition hook in C3.
;; The one-shot private action retains actual type identities, never a validation
;; verdict. Empty catalogs allocate neither scratch receivers nor pending actions.
(def (prepare-declaration-specifications (self : object))
  (and (positive? (prototype-map-length self.%declarations))
    (let (definitions (with-list-builder (add)
      (prototype-map-for-each self.%declarations
        (lambda (name descriptor)
          (def type (.@ descriptor .type))
          (depend-on-object! self type)
          (add (lambda (scratch) (.call type .slot.define descriptor name scratch)))))))
      (lambda ()
        (let (scratch (make-object))
          (for-each (lambda (define-slot) (define-slot scratch)) definitions)
          (cons (object-%slots scratch) (object-%defaults scratch)))))))
(extern namespace: clan/poo/object/prototype-map specifications-entries)
(extern namespace: clan/poo/object/read-route %fixed-symbol-table-order?
        %standard-symbol-table-for-each? %standard-symbol-table-lookup?)

(def (entries-all-constant? (slots : :t)) => :boolean
  (let (entries (specifications-entries slots))
    (if (vector? entries)
      (let (len (vector-length entries))
        (let loop ((i 0))
          (or (fx= i len)
              (and ($constant-slot-spec? (cdr (vector-ref entries i)))
                   (loop (fx+ i 1))))))
      (let ((ok? #t))
        (prototype-map-for-each slots
          (lambda (_ spec)
            (unless ($constant-slot-spec? spec) (set! ok? #f))))
        ok?))))

;; Pure-constant carrier check: true iff every prototype in the admitted C4
;; chain has no protocol, no defaults, no declarations, and only constant specs.
(def (%object-all-constant-slots? (self : object)) => :boolean
  (if (and (object-precedence-ready? self)
           (not self.%protocol)
           (let loop ((rest self.%precedence-list))
             (or (null? rest)
                 (let (p (car rest))
                   (using (p :- object)
                     (and (not p.%protocol)
                          (fx= (prototype-map-length p.%defaults) 0)
                          (fx= (prototype-map-length p.%declarations) 0)
                          (entries-all-constant? p.%slots)
                          (loop (cdr rest))))))))
    #t #f))

;; Field-scoped constant check: true iff the receiver has no protocol anywhere
;; in its precedence chain and every named slot is backed by an explicit
;; override or a direct constant slot specification (discarding any super).
(def (%object-direct-constant-slots? (self : object) (names : :list)) => :boolean
  (if (and (object-precedence-ready? self)
           (not (object-protocol self))
           (let ((overrides self.%overrides)
                 (slots self.%slots))
             (let ((ov-ok? (and overrides (%standard-symbol-table-lookup? overrides))))
               (let loop ((rest names))
                 (or (null? rest)
                     (let (name (car rest))
                       (and (or (and ov-ok? (hash-key? overrides name))
                                ($constant-slot-spec? (prototype-map-ref slots name)))
                            (loop (cdr rest)))))))))
    #t #f))

(def (simple-slot-entries? (entries :- :vector)) => :boolean
  (let (len (vector-length entries))
    (let loop ((index 0))
      (if (fx= index len) #t
        (let (spec (cdr (vector-ref entries index)))
          (and (or ($constant-slot-spec? spec) ($self-slot-spec? spec))
               (loop (fx+ index 1))))))))

(def (plain-root-slot-entries (self : object))
  (def precedence self.%precedence-list)
  (and (not self.%protocol)
       (pair? precedence) (eq? (car precedence) self)
       (fx= (prototype-map-length self.%defaults) 0)
       (fx= (prototype-map-length self.%declarations) 0)
       (cond
         ((null? (cdr precedence))
          (let (entries (specifications-entries self.%slots))
            (and (vector? entries)
                 (fx<= (vector-length entries) 4)
                 (simple-slot-entries? entries)
                 entries)))
         ((and (pair? (cdr precedence)) (null? (cddr precedence)))
          (let (super (cadr precedence))
            (using (super :- object)
              (and (not super.%protocol)
                   (fx= (prototype-map-length super.%defaults) 0)
                   (fx= (prototype-map-length super.%declarations) 0)
                   (let ((s-entries (specifications-entries super.%slots))
                         (c-entries (specifications-entries self.%slots)))
                     (and (vector? s-entries) (vector? c-entries)
                          (fx<= (fx+ (vector-length s-entries) (vector-length c-entries)) 4)
                          (simple-slot-entries? s-entries)
                          (simple-slot-entries? c-entries)
                          (cons s-entries c-entries)))))))
         (else #f))))

;; Arbitrary-depth plain chain check: returns slot-entry vectors in reverse C4
;; order (least-specific first) iff every prototype in the chain has no protocol,
;; no defaults, no declarations, vector-backed slots, and only super-discarding
;; specs ($constant-slot-spec or $self-slot-spec). Enables single-pass direct
;; compilation without intermediate (list spec) consing or second bucket scan.
(def (plain-chain-entries (self : object))
  (def precedence self.%precedence-list)
  (and (not self.%protocol)
       (pair? precedence) (eq? (car precedence) self)
       (let loop ((rest precedence) (acc '()))
         (if (null? rest)
           acc
           (let (p (car rest))
             (using (p :- object)
               (and (not p.%protocol)
                    (fx= (prototype-map-length p.%defaults) 0)
                    (fx= (prototype-map-length p.%declarations) 0)
                    (let (entries (specifications-entries p.%slots))
                      (and (vector? entries)
                           (simple-slot-entries? entries)
                           (loop (cdr rest) (cons entries acc)))))))))))

(def (plain-entries-count entries) => :fixnum
  (if (pair? entries)
    (fx+ (vector-length (car entries)) (vector-length (cdr entries)))
    (vector-length entries)))

(defrule (compile-slot-funs-with! self (table entries) compile-direct compile-chain)
  ;; support/base.ss binds the private graph seed. Ordinary preparation uses
  ;; Gerbil's default random seed and retains the same symbolic table order.
  (let* ((table (make-hash-table-symbolic seed: (%graph-table-seed)))
         (entries (plain-root-slot-entries self))
         (result
           (cond
             ((and entries (%fixed-symbol-table-order? table (plain-entries-count entries)))
              compile-direct)
             ((and (%standard-symbol-table-for-each? table)
                   (%standard-symbol-table-lookup? table)
                   (not (object-protocol self)))
              (let (chain (plain-chain-entries self))
                (if chain
                  (let (raw (interface-instance-object table))
                    (compile-chain raw chain))
                  (begin (assemble-slot-funs! self table) #f))))
             (else
              (assemble-slot-funs! self table)
              #f))))
    (set! (object-%slot-funs self) table)
    result))

(def (fill-plain-slot-funs! (self : object) raw (entries :- :vector)) => :void
  (let (len (vector-length entries))
    (let loop ((i 0))
      (when (fx< i len)
        (let (entry (vector-ref entries i))
          (symbolic-table-set! raw (car entry) (apply-slot-spec self (cdr entry) #f)))
        (loop (fx+ i 1)))))
  (void))

(def (fill-plain-slot-funs-for-demand! (self : object) raw (entries :- :vector)
                                       (requested : :symbol) constant)
  (let (len (vector-length entries))
    (let loop ((i 0) (constant constant))
      (if (fx= i len) constant
        (let* ((entry (vector-ref entries i))
               (name (car entry))
               (spec (cdr entry))
               (thunk (apply-slot-spec self spec #f)))
          (symbolic-table-set! raw name thunk)
          (loop (fx+ i 1)
                (if (eq? name requested)
                  (and ($constant-slot-spec? spec) thunk)
                  constant)))))))

(def (compute-slot-funs! (self : object)) => :void
  (compile-slot-funs-with! self (table entries)
    (let (raw (interface-instance-object table))
      (if (pair? entries)
        (begin
          (fill-plain-slot-funs! self raw (car entries))
          (fill-plain-slot-funs! self raw (cdr entries)))
        (fill-plain-slot-funs! self raw entries)))
    (lambda (raw chain)
      (let loop ((rest chain))
        (when (pair? rest)
          (fill-plain-slot-funs! self raw (car rest))
          (loop (cdr rest))))
      #f))
  (void))

(def (compile-slot-funs-for-demand! (self : object) (requested : :symbol))
  (compile-slot-funs-with! self (table entries)
    (let (raw (interface-instance-object table))
      (if (pair? entries)
        (let (c1 (fill-plain-slot-funs-for-demand! self raw (car entries) requested #f))
          (fill-plain-slot-funs-for-demand! self raw (cdr entries) requested c1))
        (fill-plain-slot-funs-for-demand! self raw entries requested #f)))
    (lambda (raw chain)
      (let loop ((rest chain) (constant #f))
        (if (null? rest)
          constant
          (loop (cdr rest)
                (fill-plain-slot-funs-for-demand! self raw (car rest) requested constant)))))))

;; Capture the whole C3 family first, then define each source in its original order.
;; Incremental scratch visibility remains local to each catalog; nothing pending
;; escapes or survives a failed build. Direct specifications still override declarations.
(def {K V} (assemble-slot-funs! (self : object) (h : (Table K V)))
  (def rev-prec (reverse self.%precedence-list))
  (def any-declarations?
    (let loop ((rest rev-prec))
      (and (pair? rest)
           (or (fx> (prototype-map-length (object-%declarations (car rest))) 0)
               (loop (cdr rest))))))
  (def standard-no-hook?
    (and (%standard-symbol-table-for-each? h) (%standard-symbol-table-lookup? h)
         (not (object-protocol self))))
  (def raw (and standard-no-hook? (interface-instance-object h)))
  ;; The same consumers handle normalized declarations and persistent maps;
  ;; no private entry pair escapes and no direct-map snapshot is materialized.
  (def (default! slot value)
    (if raw
      (symbolic-table-set! raw slot (list ($constant-slot-spec value)))
      (hash-put! h slot (list ($constant-slot-spec value)))))
  ;; Keep original admission order and diagnostics even for shadowed input.
  (def (contribution! slot spec)
    (def discards? (slot-spec-discards-super? spec))
    (unless (or discards? ($computed-slot-spec? spec)) (apply-slot-spec self spec #f))
    (if raw
      (if discards?
        (symbolic-table-set! raw slot (list spec))
        (let (prev (symbolic-table-ref raw slot '()))
          (symbolic-table-set! raw slot (cons spec prev))))
      (if discards? (hash-put! h slot (list spec))
        (hash-ensure-modify! h slot (lambda () []) (cut cons spec <>)))))
  (if any-declarations?
    (let* ((prepared (map-in-order (lambda (super) (cons super (prepare-declaration-specifications super)))
                                   rev-prec))
           (sources (map-in-order (lambda (entry)
                                    (cons (car entry) (and (cdr entry) ((cdr entry)))))
                                  prepared)))
      (for (([super . declarations] sources))
        (when declarations (prototype-map-for-each (cdr declarations) default!))
        (prototype-map-for-each (object-%defaults super) default!))
      (for (([super . declarations] sources))
        (when declarations (prototype-map-for-each (car declarations) contribution!))
        (prototype-map-for-each (object-%slots super) contribution!)))
    (begin
      (for-each (lambda (super)
                  (prototype-map-for-each (object-%defaults super) default!))
                rev-prec)
      (for-each (lambda (super)
                  (prototype-map-for-each (object-%slots super) contribution!))
                rev-prec)))
  ;; Compile every surviving chain BEFORE invoking any user hook. A hook cannot
  ;; change the payload capture time of another field's SlotSpec.
  ;; When the table uses standard symbolic writes/lookups/enumeration and no
  ;; protocol is installed, compile in-place over the raw bucket vector.
  (if raw
    (let* ((vec (&raw-table-table raw))
           (len (vector-length vec)))
      (let loop ((i 0))
        (when (fx< i len)
          (let (slot (vector-ref vec i))
            (when (symbol? slot)
              (let (compiled (compile-slot-specs self slot (vector-ref vec (fx+ i 1))))
                (unless (procedure? compiled) (error "compute-slot must return a thunk" slot))
                (vector-set! vec (fx+ i 1) compiled))))
          (loop (fx+ i 2)))))
    (let ()
      (for (([slot . specs] (hash->list h)))
        (hash-put! h slot (compile-slot-specs self slot specs)))
      (def entries (hash->list h))
      (def skip-hook-lookup?
        (and (pair? entries) (pair? (cdr entries)) (standard-symbol-table-writes? h)
             (not (object-protocol self))))
      (for (([slot . standard] entries))
        ;; Pinned hook definitions are the terminating base of self-description.
        (def compiled (if (or skip-hook-lookup? (bootstrap-anchor self slot)) standard
          (invoke-object-hook self 'compute-slot (lambda () standard) slot)))
        (unless (procedure? compiled) (error "compute-slot must return a thunk" slot))
        (hash-put! h slot compiled)))))

;; SUPER-SLOTS contains one ordered list of names per prototype, most specific
;; first. Visit the lists least specific first and keep the first occurrence
;; of each name. Effective slot values still follow prototype precedence.
(def (merge-super-slots (super-slots : :list))
  (delete-duplicates/hash (apply append (reverse super-slots))
    table: (make-hash-table-symbolic seed: (%graph-table-seed)) from-end?: #t))
