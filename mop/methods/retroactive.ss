;;; -*- Gerbil -*-
;;; SPDX-FileCopyrightText: 2026 tao3k team and Contributors
;;;
;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later

;;; Pure Functional Retroactive Generic Extension — Eager vs Lazy Evaluation
;;; (LTUO Ch. 9 §Global Dispatch Tables, §First-Class vs Second-Class Modularity,
;;;  and Hard Exercise: retroactively adding methods to a generic function in a
;;;  pure functional way under eager vs lazy evaluation).
;;;
;;; An `OpenGenericSuite.` is a first-class, immutable POO MOP descriptor of an
;;; entire ecosystem of mutually recursive generic operations, each governed by
;;; any `MethodCombination.`. Extending a suite via `suite-extend` or
;;; `suite-merge` is 100% pure (zero mutation of prior suites or snapshots).
;;;
;;; Two mathematically distinct closure semantics are provided:
;;;   1. `suite-close-eager`: snapshot closure — evaluates and freezes every
;;;      operation's dispatch closure and forces any deferred method factories
;;;      against the current suite snapshot. Already-closed bindings remain
;;;      isolated from later retroactive extensions.
;;;   2. `suite-close-lazy`: open-recursion fixpoint closure — ties the knot
;;;      lazily (call-by-need per operation and per matched lazy method body) so
;;;      mutually recursive operations declared BEFORE a retroactive extension
;;;      automatically dispatch through the outermost extended fixpoint.
;;;
;;; Dynamic Reader-Monad scoping (`current-suite`, `with-suite`,
;;; `with-extended-suite`, `open-invoke`) realizes LTUO Ch. 9's pure local
;;; dispatch table without mutable global state.

(import :std/iter
        :std/interface
        :std/instance
        ../../object
        (only-in ../../object/slot-observation %slot-read-active?)
        (only-in ../prototype define-type Type Type. Any element? validate)
        (prefix-in ./combination comb.)
        (prefix-in ./protocol proto.))

(export (interface-out PooOpenGenericSuite PooClosedGenericSuite)
        poo-open-suite-of poo-closed-suite-of
        RetroMethodSpec retro-method-spec?
        retro-method retro-method-lazy
        retro-method-op retro-method-rank retro-method-qualifier
        retro-method-lazy? retro-method-tag
        OpenGenericSuite OpenGenericSuite. open-suite?
        make-open-suite
        open-suite-name open-suite-operations open-suite-combination
        open-suite-methods open-suite-methods-for
        suite-define-op suite-transform-combination
        suite-extend suite-extend-many suite-merge
        ClosedSuite ClosedSuite. closed-suite?
        suite-close-eager suite-close-lazy closed-suite-extend
        closed-suite-name closed-suite-mode closed-suite-operations
        closed-suite-source
        suite-invoke suite-ref-op suite-applicable-methods
        current-suite call-with-suite open-invoke
        defopen-suite extend-open-suite with-suite with-extended-suite)

;;; 1. Native Gerbil v0.19.1 Interfaces
(interface PooOpenGenericSuite
  (suite-name) => :symbol
  (suite-ops) => :list
  (suite-close-with (mode : :symbol)))

(interface PooClosedGenericSuite
  (closed-name) => :symbol
  (closed-mode) => :symbol
  (closed-ops) => :list
  (closed-call (op : :symbol) . args))

(instance PooOpenGenericSuite (self object)
  ((suite-name) (open-suite-name self))
  ((suite-ops) (open-suite-operations self))
  ((suite-close-with mode)
   (case mode
     ((eager) (suite-close-eager self))
     ((lazy) (suite-close-lazy self))
     (else (error "unknown suite closure mode" mode)))))

(instance PooClosedGenericSuite (self object)
  ((closed-name) (closed-suite-name self))
  ((closed-mode) (closed-suite-mode self))
  ((closed-ops) (closed-suite-operations self))
  ((closed-call op . args) (apply suite-invoke self op args)))

(def (poo-open-suite-of (suite : object)) => PooOpenGenericSuite
  (require-open-suite-desc suite)
  (PooOpenGenericSuite suite))

(def (poo-closed-suite-of (closed : object)) => PooClosedGenericSuite
  (require-closed-suite-desc closed)
  (PooClosedGenericSuite closed))

;;; 2. Retroactive Method Specifications
;;; `specializer` is a predicate `(lambda (args) -> boolean)` over the call's
;;; argument list (or a single-arg predicate lifted automatically when wrapped).
;;; `handler` is `(lambda (suite . args) ...)` for item/before/after/plain,
;;; or `(lambda (suite next . args) ...)` for primary/around qualifiers.
;;; When `lazy-body?` is #t, `handler` is a 0-arg thunk returning that handler,
;;; forced at closure time under eager evaluation or only upon first match
;;; under lazy evaluation.
(defstruct RetroMethodSpec
  ((op :- :symbol)
   (specializer :- :procedure)
   (rank :- :fixnum)
   (qualifier :- :symbol)
   (handler :- :procedure)
   (lazy-body? :- :boolean)
   (tag :- :t))
  final: #t)

(def retro-method-spec? RetroMethodSpec?)
(def (retro-method-op (sp : RetroMethodSpec)) => :symbol (RetroMethodSpec-op sp))
(def (retro-method-rank (sp : RetroMethodSpec)) => :fixnum (RetroMethodSpec-rank sp))
(def (retro-method-qualifier (sp : RetroMethodSpec)) => :symbol (RetroMethodSpec-qualifier sp))
(def (retro-method-lazy? (sp : RetroMethodSpec)) => :boolean (RetroMethodSpec-lazy-body? sp))
(def (retro-method-tag (sp : RetroMethodSpec)) (RetroMethodSpec-tag sp))

(def (retro-method (op : :symbol) (specializer : :procedure) (handler : :procedure)
                   rank: (rank 0)
                   qualifier: (qualifier 'item)
                   tag: (tag #f)) => RetroMethodSpec
  (unless (fixnum? rank)
    (error "retroactive method rank must be a fixnum" op rank))
  (unless (symbol? qualifier)
    (error "retroactive method qualifier must be a symbol" op qualifier))
  (make-RetroMethodSpec op specializer rank qualifier handler #f tag))

(def (retro-method-lazy (op : :symbol) (specializer : :procedure) (handler-thunk : :procedure)
                        rank: (rank 0)
                        qualifier: (qualifier 'item)
                        tag: (tag #f)) => RetroMethodSpec
  (unless (fixnum? rank)
    (error "retroactive method rank must be a fixnum" op rank))
  (unless (symbol? qualifier)
    (error "retroactive method qualifier must be a symbol" op qualifier))
  (make-RetroMethodSpec op specializer rank qualifier handler-thunk #t tag))

;;; 3. Pure Functional OpenGenericSuite MOP Descriptor
(defstruct open-suite-desc
  ((name :- :symbol)
   (ops :- :list)       ;; immutable alist: ((op-sym . MethodCombination.) ...)
   (methods :- :list))  ;; immutable list of RetroMethodSpec (newest first)
  final: #t)

(define-type (OpenGenericSuite @ Type.)
  .element?: (lambda (value)
               (and (object? value)
                    (.has? value .type) (eq? (.@ value .type) @)
                    (.has? value name) (symbol? (.@ value name))
                    (.has? value %desc) (open-suite-desc? (.@ value %desc)))))

(define-type (OpenGenericSuite. @ [] name %desc)
  .type: OpenGenericSuite)

(def (open-suite? value) => :boolean
  (if (element? OpenGenericSuite value) #t #f))

(def open-suite-type-revision (object-revision OpenGenericSuite))
(def open-suite-evidence-table
  (make-hash-table-eq weak-keys: #t lock: (make-mutex 'open-suite-evidence)))
(defstruct open-suite-evidence ((revision :- :integer) (desc :- open-suite-desc)) final: #t)

(def (require-open-suite-desc (suite : object)) => open-suite-desc
  (let ((ev (and (not (%slot-read-active?))
                 (= (object-revision OpenGenericSuite) open-suite-type-revision)
                 (hash-get open-suite-evidence-table suite))))
    (if (and (open-suite-evidence? ev)
             (using (ev :- open-suite-evidence)
               (= ev.revision (object-revision suite))))
      (open-suite-evidence-desc ev)
      (begin
        (unless (open-suite? suite)
          (error "expected OpenGenericSuite" suite))
        (let (d (.@ suite %desc))
          (using (d :- open-suite-desc) d))))))

(def (wrap-open-suite (desc :- open-suite-desc))
  (def obj
    (.o (:: @ OpenGenericSuite.)
        (name := desc.name)
        (%desc := desc)))
  (when (= (object-revision OpenGenericSuite) open-suite-type-revision)
    (hash-put! open-suite-evidence-table obj
      (make-open-suite-evidence (object-revision obj) desc)))
  obj)

(def (validate-ops-alist (ops : :list) (suite-name : :symbol)) => :list
  (def seen (make-hash-table-eq))
  (map (lambda (entry)
         (unless (and (pair? entry) (symbol? (car entry))
                      (proto.method-combination? (cdr entry)))
           (error "open-suite operation must be (symbol . MethodCombination)" suite-name entry))
         (when (hash-key? seen (car entry))
           (error "duplicate operation in open-suite" suite-name (car entry)))
         (hash-put! seen (car entry) #t)
         (cons (car entry) (cdr entry)))
       ops))

(def (validate-method-specs (methods : :list) (ops : :list) (suite-name : :symbol)) => :list
  (map (lambda (sp)
         (unless (RetroMethodSpec? sp)
           (error "open-suite method must be a RetroMethodSpec" suite-name sp))
         (unless (assq (RetroMethodSpec-op sp) ops)
           (error "method targets undeclared operation in open-suite"
                  suite-name (RetroMethodSpec-op sp)))
         sp)
       methods))

(def (make-open-suite (name : :symbol) (ops : :list) (methods : :list := '()))
  (def clean-ops (validate-ops-alist ops name))
  ;; Store newest-first internally so ties favor later retroactive extensions.
  (def clean-methods (reverse (validate-method-specs methods clean-ops name)))
  (wrap-open-suite (make-open-suite-desc name clean-ops clean-methods)))

(def (open-suite-name (suite : object)) => :symbol
  (open-suite-desc-name (require-open-suite-desc suite)))

(def (open-suite-operations (suite : object)) => :list
  (map car (open-suite-desc-ops (require-open-suite-desc suite))))

(def (open-suite-combination (suite : object) (op : :symbol))
  (def entry (assq op (open-suite-desc-ops (require-open-suite-desc suite))))
  (unless entry
    (error "unknown operation in open-suite" (open-suite-name suite) op))
  (cdr entry))

(def (open-suite-methods (suite : object)) => :list
  (reverse (open-suite-desc-methods (require-open-suite-desc suite))))

(def (open-suite-methods-for (suite : object) (op : :symbol)) => :list
  (filter (lambda (sp) (eq? (RetroMethodSpec-op sp) op))
          (open-suite-methods suite)))

;; Pure functional operation registration (returns a new suite, base unchanged).
(def (suite-define-op (suite : object) (op : :symbol) (combination : object)
                      name: (name #f))
  (def desc (require-open-suite-desc suite))
  (unless (proto.method-combination? combination)
    (error "suite-define-op requires a MethodCombination" op combination))
  (using (desc :- open-suite-desc)
    (def new-ops
      (if (assq op desc.ops)
        (map (lambda (e) (if (eq? (car e) op) (cons op combination) e)) desc.ops)
        (append desc.ops (list (cons op combination)))))
    (wrap-open-suite (make-open-suite-desc (or name desc.name) new-ops desc.methods))))

;; Pure functional combination transformation (lifts any MethodCombination combinator).
(def (suite-transform-combination (suite : object) (op : :symbol) (transformer : :procedure)
                                  name: (name #f))
  (def current (open-suite-combination suite op))
  (def next (transformer current))
  (unless (proto.method-combination? next)
    (error "combination transformer must return a MethodCombination" op next))
  (suite-define-op suite op next name: name))

;; Pure functional retroactive method addition (O(1) cons, zero mutation of base).
(def (suite-extend (suite : object) (spec : RetroMethodSpec) name: (name #f))
  (def desc (require-open-suite-desc suite))
  (using (desc :- open-suite-desc)
    (unless (assq (RetroMethodSpec-op spec) desc.ops)
      (error "cannot retroactively extend undeclared operation"
             desc.name (RetroMethodSpec-op spec)))
    (wrap-open-suite
      (make-open-suite-desc (or name desc.name) desc.ops (cons spec desc.methods)))))

(def (suite-extend-many (suite : object) (specs : :list) name: (name #f))
  (def desc (require-open-suite-desc suite))
  (using (desc :- open-suite-desc)
    (def next-methods
      (let loop ((rest specs) (acc desc.methods))
        (if (null? rest)
          acc
          (let (sp (car rest))
            (unless (RetroMethodSpec? sp)
              (error "suite-extend-many requires RetroMethodSpec items" desc.name sp))
            (unless (assq (RetroMethodSpec-op sp) desc.ops)
              (error "cannot retroactively extend undeclared operation"
                     desc.name (RetroMethodSpec-op sp)))
            (loop (cdr rest) (cons sp acc))))))
    (wrap-open-suite (make-open-suite-desc (or name desc.name) desc.ops next-methods))))

;; Pure functional ecosystem merge: merges operations (extension combination wins
;; on overlap) and appends extension methods on top of base methods.
(def (suite-merge (base : object) (extension : object) name: (name #f))
  (def bdesc (require-open-suite-desc base))
  (def edesc (require-open-suite-desc extension))
  (using ((bdesc :- open-suite-desc) (edesc :- open-suite-desc))
    (def merged-ops
      (let* ((updated (map (lambda (be)
                             (let (ee (assq (car be) edesc.ops))
                               (if ee ee be)))
                           bdesc.ops))
             (added (filter (lambda (ee) (not (assq (car ee) bdesc.ops)))
                            edesc.ops)))
        (append updated added)))
    ;; edesc.methods is newest-first; putting it in front of bdesc.methods gives
    ;; extension methods recency precedence on equal rank.
    (def merged-methods (append edesc.methods bdesc.methods))
    (wrap-open-suite
      (make-open-suite-desc (or name edesc.name) merged-ops merged-methods))))

;;; 4. Stable Specificity Sorting & Contribution Wrapping
;; Sort matching methods descending by rank; on equal rank preserve newest-first
;; (most recent retroactive extension wins ties).
(def (insert-spec-by-rank (sp :- RetroMethodSpec) (sorted :- :list)) => :list
  (if (null? sorted)
    (list sp)
    (let (head (car sorted))
      (using (head :- RetroMethodSpec)
        (if (fx>= sp.rank head.rank)
          (cons sp sorted)
          (cons head (insert-spec-by-rank sp (cdr sorted))))))))

(def (sort-op-specs (methods-newest-first : :list) (op : :symbol)) => :list
  ;; Fold right-to-left over newest-first list? Wait: inserting oldest-first
  ;; with `>=` puts newer equal-rank specs ahead of older ones.
  (let loop ((rest (reverse methods-newest-first)) (acc '()))
    (if (null? rest)
      acc
      (let (sp (car rest))
        (using (sp :- RetroMethodSpec)
          (if (eq? sp.op op)
            (loop (cdr rest) (insert-spec-by-rank sp acc))
            (loop (cdr rest) acc)))))))

(def (wrap-retro-contribution (qualifier : :symbol) (handler : :procedure) (self-suite : object))
  (case qualifier
    ((plain)
     (lambda args (apply handler self-suite args)))
    ((primary around)
     (comb.contribution qualifier
       (lambda (next . args) (apply handler self-suite next args))))
    (else
     (comb.contribution qualifier
       (lambda args (apply handler self-suite args))))))

;;; 5. ClosedSuite MOP Descriptor — Eager Snapshot vs Lazy Open-Recursion Fixpoint
(defstruct compiled-op-entry
  ((op :- :symbol)
   (specs :- :list)       ;; sorted RetroMethodSpec list for this op
   (invoker :- :procedure)
   (thunk :- (Maybe :procedure))) ;; non-#f only for unforced lazy op
  final: #t)

(defstruct closed-suite-desc
  ((name :- :symbol)
   (mode :- :symbol)      ;; 'eager or 'lazy
   (source :- object)     ;; originating OpenGenericSuite.
   (op-names :- :list)
   (op-table :- :t)       ;; eq-table: op -> compiled-op-entry (or lazy promise box)
   (op-lock :- :t)
   (last-op :- :t))       ;; lock-free single-slot MRU (cons op-sym invoker) or #f
  final: #t)

(define-type (ClosedSuite @ Type.)
  .element?: (lambda (value)
               (and (object? value)
                    (.has? value .type) (eq? (.@ value .type) @)
                    (.has? value name) (symbol? (.@ value name))
                    (.has? value mode) (memq (.@ value mode) '(eager lazy))
                    (.has? value %desc) (closed-suite-desc? (.@ value %desc)))))

(define-type (ClosedSuite. @ [] name mode %desc)
  .type: ClosedSuite)

(def (closed-suite? value) => :boolean
  (if (element? ClosedSuite value) #t #f))

(def closed-suite-type-revision (object-revision ClosedSuite))
(def closed-suite-evidence-table
  (make-hash-table-eq weak-keys: #t lock: (make-mutex 'closed-suite-evidence)))
(defstruct closed-suite-evidence ((revision :- :integer) (desc :- closed-suite-desc)) final: #t)

(def (require-closed-suite-desc (closed : object)) => closed-suite-desc
  (let ((ev (and (not (%slot-read-active?))
                 (= (object-revision ClosedSuite) closed-suite-type-revision)
                 (hash-get closed-suite-evidence-table closed))))
    (if (and (closed-suite-evidence? ev)
             (using (ev :- closed-suite-evidence)
               (= ev.revision (object-revision closed))))
      (closed-suite-evidence-desc ev)
      (begin
        (unless (closed-suite? closed)
          (error "expected ClosedSuite" closed))
        (let (d (.@ closed %desc))
          (using (d :- closed-suite-desc) d))))))

;; Shared bitmask MRU invoker: preserves eq? matched-contribution list identity
;; across repeated matching subsets so MethodCombination.'s lock-free MRU cache
;; hits without re-preparing effective combiners (and without ever forcing
;; unmatched lazy method factories).
(def (make-bitmask-dispatch-invoker (combiner : :procedure) (entries : :list) (lazy-cells? : :boolean)) => :procedure
  (def len (length entries))
  (if (fx<= len 58)
    (let ((last-subset #f))
      (lambda (args)
        (let ((mask
                (let loop ((rest entries) (bit 1) (m 0))
                  (if (null? rest)
                    m
                    (loop (cdr rest)
                          (fxarithmetic-shift-left bit 1)
                          (if ((caar rest) args) (fxior m bit) m))))))
          (let (cached last-subset)
            (if (and (pair? cached) (fx= (car cached) mask))
              (combiner (cdr cached) args)
              (let ((matched
                      (let loop ((rest entries) (bit 1) (acc '()))
                        (if (null? rest)
                          (reverse! acc)
                          (if (not (fx= (fxand mask bit) 0))
                            (let (val (if lazy-cells? ((cdar rest)) (cdar rest)))
                              (loop (cdr rest) (fxarithmetic-shift-left bit 1) (cons val acc)))
                            (loop (cdr rest) (fxarithmetic-shift-left bit 1) acc))))))
                (set! last-subset (cons mask matched))
                (combiner matched args)))))))
    (lambda (args)
      (let ((matched
              (let loop ((rest entries) (acc '()))
                (if (null? rest)
                  (reverse! acc)
                  (let (entry (car rest))
                    (if ((car entry) args)
                      (let (val (if lazy-cells? ((cdr entry)) (cdr entry)))
                        (loop (cdr rest) (cons val acc)))
                      (loop (cdr rest) acc)))))))
        (combiner matched args)))))

(def (compile-eager-op (op : :symbol) (combination : object) (sorted-specs : :list) (self-closed : object)) => compiled-op-entry
  (def combiner (proto.combiner-of combination))
  ;; Eager semantics: force any lazy-body? factory thunks AT CLOSURE TIME and
  ;; pre-bind every contribution to this exact fixed snapshot `self-closed`.
  (def compiled-pairs
    (map (lambda (sp)
           (using (sp :- RetroMethodSpec)
             (let* ((fn (if sp.lazy-body? (sp.handler) sp.handler))
                    (contrib (begin
                               (unless (procedure? fn)
                                 (error "lazy method factory must return a procedure" op fn))
                               (wrap-retro-contribution sp.qualifier fn self-closed))))
               (cons sp.specializer contrib))))
         sorted-specs))
  (make-compiled-op-entry op sorted-specs
    (make-bitmask-dispatch-invoker combiner compiled-pairs #f) #f))

(def (compile-lazy-op (op : :symbol) (combination : object) (sorted-specs : :list) (self-closed : object)) => compiled-op-entry
  (def combiner (proto.combiner-of combination))
  ;; Lazy semantics: each method's factory thunk (when lazy-body? is #t) is
  ;; forced AT MOST ONCE and ONLY when its specializer actually matches a call;
  ;; every method invokes recursive operations through the late-bound fixpoint
  ;; `self-closed`.
  (def lazy-cells
    (map (lambda (sp)
           (using (sp :- RetroMethodSpec)
             (let ((cached-contrib #f)
                   (cell-lock (make-mutex 'lazy-retro-method)))
               (cons sp.specializer
                     (lambda ()
                       (or cached-contrib
                           (begin
                             (mutex-lock! cell-lock)
                             (let (existing cached-contrib)
                               (if existing
                                 (begin (mutex-unlock! cell-lock) existing)
                                 (let* ((fn (if sp.lazy-body? (sp.handler) sp.handler))
                                        (contrib
                                          (begin
                                            (unless (procedure? fn)
                                              (mutex-unlock! cell-lock)
                                              (error "lazy method factory must return a procedure" op fn))
                                            (wrap-retro-contribution sp.qualifier fn self-closed))))
                                   (set! cached-contrib contrib)
                                   (mutex-unlock! cell-lock)
                                   contrib))))))))))
         sorted-specs))
  (make-compiled-op-entry op sorted-specs
    (make-bitmask-dispatch-invoker combiner lazy-cells #t) #f))

(def (make-closed-suite (suite : object) (mode : :symbol))
  (def sdesc (require-open-suite-desc suite))
  (using (sdesc :- open-suite-desc)
    (def op-tbl (make-hash-table-eq))
    (def op-names (map car sdesc.ops))
    (def cdesc
      (make-closed-suite-desc sdesc.name mode suite op-names op-tbl
                              (make-mutex 'closed-suite-ops) #f))
    (def obj
      (.o (:: @ ClosedSuite.)
          (name := sdesc.name)
          (mode := mode)
          (%desc := cdesc)))
    (case mode
      ((eager)
       (for (entry sdesc.ops)
         (let* ((op (car entry))
                (comb (cdr entry))
                (sorted (sort-op-specs sdesc.methods op)))
           (hash-put! op-tbl op (compile-eager-op op comb sorted obj)))))
      ((lazy)
       ;; Defer compiling each operation's dispatch table until first demand!
       (for (entry sdesc.ops)
         (let ((op (car entry))
               (comb (cdr entry)))
           (hash-put! op-tbl op
             (make-compiled-op-entry op '()
               (lambda (_) (error "uninitialized lazy op" op))
               (lambda ()
                 (let (sorted (sort-op-specs sdesc.methods op))
                   (compile-lazy-op op comb sorted obj))))))))
      (else
       (error "unsupported closed-suite mode" mode)))
    (when (= (object-revision ClosedSuite) closed-suite-type-revision)
      (hash-put! closed-suite-evidence-table obj
        (make-closed-suite-evidence (object-revision obj) cdesc)))
    obj))

(def (suite-close-eager (suite : object))
  (make-closed-suite suite 'eager))

(def (suite-close-lazy (suite : object))
  (make-closed-suite suite 'lazy))

;; Pure functional extension of a ClosedSuite: extends its immutable source spec
;; and produces a fresh ClosedSuite in the same mode (original stays untouched).
(def (closed-suite-extend (closed : object) (spec : RetroMethodSpec) name: (name #f))
  (def cdesc (require-closed-suite-desc closed))
  (using (cdesc :- closed-suite-desc)
    (def next-open (suite-extend cdesc.source spec name: name))
    (make-closed-suite next-open cdesc.mode)))

(def (closed-suite-name (closed : object)) => :symbol
  (closed-suite-desc-name (require-closed-suite-desc closed)))

(def (closed-suite-mode (closed : object)) => :symbol
  (closed-suite-desc-mode (require-closed-suite-desc closed)))

(def (closed-suite-operations (closed : object)) => :list
  (list-copy (closed-suite-desc-op-names (require-closed-suite-desc closed))))

(def (closed-suite-source (closed : object))
  (closed-suite-desc-source (require-closed-suite-desc closed)))

(def (force-op-entry (cdesc :- closed-suite-desc) (op : :symbol)) => compiled-op-entry
  (def raw (hash-get cdesc.op-table op))
  (unless raw
    (error "unknown operation in closed suite" cdesc.name op))
  (using (raw :- compiled-op-entry)
    (if (not raw.thunk)
      raw
      (begin
        (mutex-lock! cdesc.op-lock)
        (let (current (hash-get cdesc.op-table op))
          (using (current :- compiled-op-entry)
            (if (not current.thunk)
              (begin (mutex-unlock! cdesc.op-lock) current)
              (let ((thunk current.thunk))
                (using (thunk :- :procedure)
                  (let (built (thunk))
                    (using (built :- compiled-op-entry)
                      (hash-put! cdesc.op-table op built)
                      (mutex-unlock! cdesc.op-lock)
                      built)))))))))))

(def (suite-invoke (closed : object) (op : :symbol) . args)
  (def cdesc (require-closed-suite-desc closed))
  (using (cdesc :- closed-suite-desc)
    ;; Lock-free single-slot MRU fast path for monomorphic operation dispatch.
    (let (last cdesc.last-op)
      (if (and (pair? last) (eq? (car last) op))
        ((cdr last) args)
        (let* ((entry (force-op-entry cdesc op))
               (invoker (compiled-op-entry-invoker entry)))
          (set! cdesc.last-op (cons op invoker))
          (invoker args))))))

(def (suite-ref-op (closed : object) (op : :symbol)) => :procedure
  (def cdesc (require-closed-suite-desc closed))
  (def invoker (compiled-op-entry-invoker (force-op-entry cdesc op)))
  (lambda args (invoker args)))

(def (suite-applicable-methods (closed : object) (op : :symbol) (args : :list)) => :list
  (def cdesc (require-closed-suite-desc closed))
  (def entry (force-op-entry cdesc op))
  (filter (lambda (sp) ((RetroMethodSpec-specializer sp) args))
          (compiled-op-entry-specs entry)))

;;; 6. Dynamic / Reader-Monad Environment Scoping (LTUO Ch. 9 §Global Dispatch Tables)
(def current-suite (make-parameter #f))

(def (call-with-suite (suite : object) (thunk : :procedure))
  (require-closed-suite-desc suite)
  (parameterize ((current-suite suite))
    (thunk)))

(def (open-invoke (op : :symbol) . args)
  (def active (current-suite))
  (unless active
    (error "no active ClosedSuite in current-suite" op))
  (apply suite-invoke active op args))

;;; 7. Racket-Style Declarative Macros
(defsyntax (expand-retro-method-clause stx)
  (syntax-case stx ()
    ((_ (op-name primary: rank: r spec-expr (suite-id next-id . formals) body ...))
     #'(retro-method 'op-name spec-expr
         (lambda (suite-id next-id . formals) body ...)
         rank: r qualifier: 'primary))
    ((_ (op-name primary: spec-expr (suite-id next-id . formals) body ...))
     #'(retro-method 'op-name spec-expr
         (lambda (suite-id next-id . formals) body ...)
         qualifier: 'primary))
    ((_ (op-name around: rank: r spec-expr (suite-id next-id . formals) body ...))
     #'(retro-method 'op-name spec-expr
         (lambda (suite-id next-id . formals) body ...)
         rank: r qualifier: 'around))
    ((_ (op-name around: spec-expr (suite-id next-id . formals) body ...))
     #'(retro-method 'op-name spec-expr
         (lambda (suite-id next-id . formals) body ...)
         qualifier: 'around))
    ((_ (op-name before: rank: r spec-expr (suite-id . formals) body ...))
     #'(retro-method 'op-name spec-expr
         (lambda (suite-id . formals) body ...)
         rank: r qualifier: 'before))
    ((_ (op-name before: spec-expr (suite-id . formals) body ...))
     #'(retro-method 'op-name spec-expr
         (lambda (suite-id . formals) body ...)
         qualifier: 'before))
    ((_ (op-name after: rank: r spec-expr (suite-id . formals) body ...))
     #'(retro-method 'op-name spec-expr
         (lambda (suite-id . formals) body ...)
         rank: r qualifier: 'after))
    ((_ (op-name after: spec-expr (suite-id . formals) body ...))
     #'(retro-method 'op-name spec-expr
         (lambda (suite-id . formals) body ...)
         qualifier: 'after))
    ((_ (op-name lazy: rank: r spec-expr (suite-id . formals) body ...))
     #'(retro-method-lazy 'op-name spec-expr
         (lambda () (lambda (suite-id . formals) body ...))
         rank: r qualifier: 'item))
    ((_ (op-name lazy: spec-expr (suite-id . formals) body ...))
     #'(retro-method-lazy 'op-name spec-expr
         (lambda () (lambda (suite-id . formals) body ...))
         qualifier: 'item))
    ((_ (op-name rank: r spec-expr (suite-id . formals) body ...))
     #'(retro-method 'op-name spec-expr
         (lambda (suite-id . formals) body ...)
         rank: r qualifier: 'item))
    ((_ (op-name spec-expr (suite-id . formals) body ...))
     #'(retro-method 'op-name spec-expr
         (lambda (suite-id . formals) body ...)
         qualifier: 'item))
    ((_ other)
     (raise-syntax-error #f "invalid retroactive method clause" stx #'other))))

(defrules defopen-suite ()
  ((_ name ((op-name comb-expr) ...) clause ...)
   (def name
     (make-open-suite 'name
       (list (cons 'op-name comb-expr) ...)
       (list (expand-retro-method-clause clause) ...)))))

(defrules extend-open-suite ()
  ((_ base-suite clause ...)
   (suite-extend-many base-suite
     (list (expand-retro-method-clause clause) ...))))

(defrules with-suite ()
  ((_ suite-expr body ...)
   (call-with-suite suite-expr (lambda () body ...))))

(defrules with-extended-suite ()
  ((_ base-closed (clause ...) body ...)
   (let* ((base base-closed)
          (next-open (suite-extend-many (closed-suite-source base)
                       (list (expand-retro-method-clause clause) ...)))
          (next-closed (if (eq? (closed-suite-mode base) 'eager)
                         (suite-close-eager next-open)
                         (suite-close-lazy next-open))))
     (call-with-suite next-closed (lambda () body ...)))))
