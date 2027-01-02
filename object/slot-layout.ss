;;; -*- Gerbil -*-
;;; Shared shapes and receiver-local value vectors for guarded access sites.
(import (only-in :gerbil/runtime/gambit
                 table? table-ref table-set!
                 macro-table-test macro-table-hash macro-table-flags
                 random-integer macro-max-fixnum32)
        (only-in :gerbil/runtime/hash
                 HashTable HashTable::interface SymbolicTable::interface symbol-hash-table::t)
        (only-in :gerbil/runtime/interface
                 interface-instance? interface-instance-object
                 &interface-descriptor-type &interface-descriptor-index interface-subclass?
                 prototype-table? prototype-table-table)
        (prefix-in (only-in :gerbil/runtime/mop
                            object? object-class make-class-slot-accessor
                            class-slot-offset &class-type-slot-table &class-type-interface
                            seal-class!)
                   route.)
        (only-in :gerbil/runtime/table
                 raw-table? symbolic-table-ref symbolic-table-set!)
        (only-in :gerbil/runtime/thread with-lock)
        :std/iter
        (only-in :std/list/list delete-duplicates/hash find foldr length<=n?)
        (only-in ../support/base %compare-symbol-identity %graph-table-seed)
        (only-in ./state %object-state object-state::t object-state? object-state-revision)
        ./slot-observation)

(export (rename-out shape (shape %slot-shape))
        (rename-out layout (layout %slot-layout))
        (rename-out access-cache (access-cache %slot-access-cache))
        shape::t shape?
        layout::t layout?
        access-cache::t access-cache?
        slot-value-storage
        make-slot-values
        slot-values-layout
        make-slot-layout
        slot-layout-shape
        slot-layout-index
        slot-layout-ref
        slot-layout-set!
        slot-layout-put!
        make-slot-cache
        slot-cache-name
        slot-cache-layout
        slot-cache-hit?
        slot-cache-hit?/layout
        slot-cache-offset
        slot-cache-index
        slot-cache-read
        slot-cache-bind!)

;; Carry Gambit's macro definitions in this module's static source as well as
;; its standard make invocation. Linked programs compile the dependency closure
;; independently of the per-module dynamic compiler command (as in io.ss).
(begin-foreign
  (include "~~lib/_gambit#.scm"))

;; Weak values allow unused canonical shapes to disappear; live layouts retain them.
;; Synchronize concurrent intern lookups/writes for SMP thread safety.
(def shapes (make-hash-table test: equal? weak-values: #t))
(def shapes-lock (make-mutex 'slot-shapes))
(def %hashtable-wrapper-class (route.object-class shapes))
(def %hashtable-object-offset (route.class-slot-offset %hashtable-wrapper-class 'object))
(def %hashtable-ref-offset (route.class-slot-offset %hashtable-wrapper-class 'ref))
(def %symbolic-table-wrapper-class (&interface-descriptor-type SymbolicTable::interface))
(def %symbolic-table-ref-offset (route.class-slot-offset %symbolic-table-wrapper-class 'ref))
;; Read the existing Gerbil adapter cache; never create a replacement adapter.
;; A cold/changed adapter uses ordinary admission. Pins describe class/method
;; identities and backend configuration; every call reads the current routes.
(def scalar-shape-routes-current?
  (let* ((wrapper (route.object-class shapes))
         (wrapper-id (##type-id wrapper))
         (sym-wrapper %symbolic-table-wrapper-class)
         (sym-wrapper-id (##type-id sym-wrapper))
         (backend-id (##type-id symbol-hash-table::t))
         (object-offset (route.class-slot-offset wrapper 'object))
         (ref-offset (route.class-slot-offset wrapper 'ref))
         (set-offset (route.class-slot-offset wrapper 'set!))
         (sym-object-offset (route.class-slot-offset sym-wrapper 'object))
         (sym-ref-offset (route.class-slot-offset sym-wrapper 'ref))
         (sym-set-offset (route.class-slot-offset sym-wrapper 'set!))
         (sym-last-offset (max sym-object-offset sym-ref-offset sym-set-offset))
         (cache-backend (##unchecked-structure-ref shapes object-offset wrapper #f))
         (cache-test (macro-table-test cache-backend))
         (cache-hash (macro-table-hash cache-backend))
         (cache-flags (macro-table-flags cache-backend)))
    (lambda ()
      (and (eq? (&interface-descriptor-type HashTable::interface) wrapper)
           (eq? (&interface-descriptor-type SymbolicTable::interface) sym-wrapper)
           (eq? (##type-id wrapper) wrapper-id)
           (eq? (##type-id sym-wrapper) sym-wrapper-id)
           (eq? (##type-id symbol-hash-table::t) backend-id)
           (not (eq? sym-wrapper-id backend-id))
           (not (interface-subclass? symbol-hash-table::t))
           (let ((slots (route.&class-type-slot-table wrapper))
                 (sym-slots (route.&class-type-slot-table sym-wrapper)))
             (and (raw-table? slots)
                  (eq? (symbolic-table-ref slots 'object #f) object-offset)
                  (eq? (symbolic-table-ref slots 'ref #f) ref-offset)
                  (eq? (symbolic-table-ref slots 'set! #f) set-offset)
                  (raw-table? sym-slots)
                  (eq? (symbolic-table-ref sym-slots 'object #f) sym-object-offset)
                  (eq? (symbolic-table-ref sym-slots 'ref #f) sym-ref-offset)
                  (eq? (symbolic-table-ref sym-slots 'set! #f) sym-set-offset)))
           (eq? (##unchecked-structure-ref shapes ref-offset wrapper #f) table-ref)
           (eq? (##unchecked-structure-ref shapes set-offset wrapper #f) table-set!)
           (let (backend (##unchecked-structure-ref shapes object-offset wrapper #f))
             (and (table? backend)
               (eq? (macro-table-test backend) cache-test)
               (eq? (macro-table-hash backend) cache-hash)
               (eqv? (macro-table-flags backend) cache-flags)))
           (let ((table (route.&class-type-interface symbol-hash-table::t))
                 (index (&interface-descriptor-index SymbolicTable::interface)))
             (and (prototype-table? table) (fixnum? index) (fx>= index 0)
               (let (entries (prototype-table-table table))
                 (and (vector? entries) (fx< index (vector-length entries))
                   (let (prototype (vector-ref entries index))
                     (and (route.object? prototype)
                          (eq? (route.object-class prototype) sym-wrapper)
                          (fx> (##structure-length prototype) sym-last-offset)
                          (eq? (##unchecked-structure-ref prototype sym-ref-offset sym-wrapper #f) symbolic-table-ref)
                          (eq? (##unchecked-structure-ref prototype sym-set-offset sym-wrapper #f) symbolic-table-set!)))))))))))
;; A shape owns the immutable name-to-index mapping. Cells always belong to one receiver.
(defstruct shape (indices (names :- :list) raw-indices (width :- :fixnum)) final: #t)
(def (raw-symbol-index indices)
  (and (interface-instance? indices)
       (let (raw (interface-instance-object indices))
         (and (raw-table? raw) raw))))
;; Object-backed cells belong to one revision of the existing invalidation state.
;; Standalone layouts and HashTable copies have no receiver revision.
(defstruct layout
  ((shape :- shape) (cells :- :vector) missing (count :- :fixnum)
   (state :- (Maybe %object-state)) (revision :- (Maybe :fixnum)))
  final: #t)
;; Expose shape identity without exposing its mutable implementation fields.
(defalias slot-layout-shape layout-shape)
;; Intern an already canonical identity order through the one existing weak table.
;; An admitted private membership table can become the index of a new shape.
;; A hit leaves it unpublished. This routine never edits the keys' spine.
(def (intern-ordered-shape (keys : :list) (members #f) (seed #f)) => shape
  ;; Guard against Gambit weak-values table-ref returning internal ___DELETED
  ;; (#<unknown>) if GC reclaims an unreferenced shape during equal? key lookup
  ;; (https://github.com/tao3k/gerbil/issues/27), and serialize concurrent SMP
  ;; access to the global shapes table. On the stock hit path, avoid with-lock's
  ;; exception-handler/closure overhead via direct mutex-lock!/unlock! + table-ref.
  (def stock-ref?
    (eq? (##unchecked-structure-ref shapes %hashtable-ref-offset %hashtable-wrapper-class #f)
         table-ref))
  (def fast-hit
    (and stock-ref?
         (let (backend (##unchecked-structure-ref shapes %hashtable-object-offset %hashtable-wrapper-class #f))
           (and (table? backend)
                (begin
                  (mutex-lock! shapes-lock)
                  (let (cached (table-ref backend keys #f))
                    (mutex-unlock! shapes-lock)
                    (and (shape? cached) cached)))))))
  (or fast-hit
      (with-lock shapes-lock
        (lambda ()
          (let (cached (hash-ref shapes keys #f))
            (if (shape? cached)
              cached
              (let ((indices (or members (if seed (make-hash-table-symbolic seed: seed)
                                            (make-hash-table-symbolic)))))
                (let loop ((rest keys) (index 0))
                  (if (null? rest)
                    (let (fresh (make-shape indices keys (raw-symbol-index indices) index))
                      (hash-put! shapes keys fresh)
                      fresh)
                    (begin
                      (hash-put! indices (car rest) index)
                      (loop (cdr rest) (fx+ index 1))))))))))))
;; Full and revised directories share the same symbolic order.
(def (shape-name<? (left : :symbol) (right : :symbol)) => :boolean
  (fx< (%compare-symbol-identity left right) 0))
;; Fresh unrelated name sets still use the standard complete sort.
(def (intern-shape (names : :list) members) => shape
  (intern-ordered-shape (list-sort shape-name<? names) members))
;; Merge two disjoint canonical identity runs. The existing standard sorter owns
;; the new run; a tail loop and append-reverse share the untouched borrowed tail.
;; No intermediate shape/index is interned, and neither source spine is mutated.
(def (merge-shape-names (left : :list) (right : :list))
  (let loop ((left left) (right right) (prefix []))
    (cond ((null? left) (append-reverse prefix right))
          ((null? right) (append-reverse prefix left))
          ((not (shape-name<? (car right) (car left)))
            (loop (cdr left) right (cons (car left) prefix)))
          (else (loop left (cdr right) (cons (car right) prefix))))))
;; One absent key extends an immutable sorted directory without sorting it again.
;; Standard prefix/copy operations share the untouched suffix; no second index or
;; cached transition is retained. The caller has already certified key absence.
(def (extend-shape (previous :- shape) (key : :symbol) (members #f)) => shape
  (def keys previous.names)
  ;; Standard find stops at the successor; its already-existing index supplies
  ;; the cut. False is not a symbolic key, and zero remains a valid offset.
  (def successor (find (lambda (name) (not (shape-name<? name key))) keys))
  (def at (if successor (hash-ref previous.indices successor) (length keys)))
  (intern-ordered-shape (append (take keys at) (cons key (drop keys at))) members))
;; Check exact identity coverage through the old index. For shapes up to 60
;; slots, an unboxed fixnum bitmask avoids heap allocation and pre-scanning.
;; Larger shapes retain the bounded u8vector scratch buffer.
(def (same-shape-names? (names : :list) (hint :- shape)) => :boolean
  (def indices hint.indices)
  (def width hint.width)
  (def raw
    (let (r hint.raw-indices)
      (and r
           (##structure? indices)
           (eq? (##structure-type indices) %symbolic-table-wrapper-class)
           (eq? (##unchecked-structure-ref indices %symbolic-table-ref-offset %symbolic-table-wrapper-class #f)
                symbolic-table-ref)
           r)))
  (if (fx<= width 60)
    (let loop ((rest names) (seen 0) (remaining width))
      (if (null? rest)
        (fx= remaining 0)
        (let* ((name (car rest))
               (index (and (symbol? name)
                           (if raw (symbolic-table-ref raw name #f) (hash-get indices name)))))
          (if index
            (using (index :- :fixnum)
              (let (bit (fxarithmetic-shift-left 1 index))
                (if (fx= (fxand seen bit) 0)
                  (loop (cdr rest) (fxior seen bit) (fx- remaining 1))
                  (loop (cdr rest) seen remaining))))
            #f))))
    (if (and (fx<= width (length names))
             (let (seen (make-u8vector width 0))
               (let loop ((rest names) (remaining width))
                 (if (null? rest) (fx= remaining 0)
                   (let* ((name (car rest))
                          (index (and (symbol? name)
                                      (if raw (symbolic-table-ref raw name #f) (hash-get indices name)))))
                     (and index
                          (using (index :- :fixnum)
                            (if (fx= (u8vector-ref seen index) 0)
                              (begin (u8vector-set! seen index 1) (loop (cdr rest) (fx- remaining 1)))
                              (loop (cdr rest) remaining)))))))))
      #t #f)))

;; Admit every key before symbolic hashing. The private deduplication table
;; already owns exactly the new identities and can be filled with offsets.
(def (scalar-shape-request? names) => :boolean
  (or (null? names) (and (pair? names) (null? (cdr names)))))
(def (admit-shape-name (name : :symbol)) => :symbol name)
;; Bound quadratic membership and foldr depth; larger requests keep the hash path.
(def small-shape-name-limit 16)
(def (insert-sorted-shape-name (name : :symbol) (sorted : :list)) => :list
  (let loop ((rest sorted))
    (cond
      ((null? rest) (list name))
      ((eq? name (car rest)) rest)
      ((shape-name<? name (car rest)) (cons name rest))
      (else
       (let (tail (loop (cdr rest)))
         (if (eq? tail (cdr rest)) rest (cons (car rest) tail)))))))
(def (sort-admit-shape-names (names : :list)) => :list
  (if (null? names)
    []
    (let (kept (sort-admit-shape-names (cdr names)))
      (insert-sorted-shape-name (admit-shape-name (car names)) kept))))
(def (shape-for-names (names : :list) (hint :? shape)) => shape
  (def scalar? (scalar-shape-request? names))
  (if (and (not hint) (or scalar? (length<=n? names small-shape-name-limit))
           (scalar-shape-routes-current?))
    ;; Retain the native scratch seed BEFORE any key admission, on hits and
    ;; failures too. Only its callback-free allocation/membership is omitted.
    (let* ((seed (or (%graph-table-seed) (random-integer (macro-max-fixnum32))))
           (owned
             (if scalar? (if (null? names) [] (list (admit-shape-name (car names))))
               ;; Preserve right-to-left admission order while building a
               ;; sorted deduplicated canonical spine without closure allocation.
               (sort-admit-shape-names names))))
      (intern-ordered-shape owned #f seed))
    (ordinary-shape-for-names names hint)))
(def (ordinary-shape-for-names (names : :list) (hint :? shape)) => shape
  (def raw-seed (%graph-table-seed))
  (def seed (and raw-seed (scalar-shape-routes-current?) raw-seed))
  (def members (make-hash-table-symbolic seed: seed))
  (def unique (delete-duplicates/hash names table: members
    key: admit-shape-name))
  (if (not hint) (intern-shape unique members)
    (using (hint :- shape)
      (let ((width (length unique)) (prior-width hint.width))
        ;; Bound filtering by the old/new width ratio. Large contractions sort
        ;; the small new request without scanning the obsolete directory.
        (if (or (fx= prior-width 0) (fx> prior-width (fx* 2 width))) (intern-shape unique members)
          (let (added (filter (lambda (name) (not (hash-key? hint.indices name))) unique))
            (cond
              ((null? added)
               (if (fx= width prior-width) hint
                 (intern-ordered-shape
                   (filter (cut hash-key? members <>) hint.names) members)))
              ;; Cardinality and one unknown certify the cheaper single insert.
              ((and (fx= width (fx+ prior-width 1)) (null? (cdr added)))
               (extend-shape hint (car added) members))
              (else
               (intern-ordered-shape
                 (merge-shape-names
                   (filter (cut hash-key? members <>) hint.names)
                   (list-sort shape-name<? added))
                 members)))))))))

;; Build independent cells after certifying the canonical shape. The hint can
;; share metadata only. An explicit initial table seeds values in shape order.
(def (make-slot-layout (names : :list) initial missing previous: (previous :? layout := #f) state: (state :? %object-state := #f)) => layout
  (def hint (and previous (slot-layout-shape previous)))
  (def canonical
    (if (and hint (same-shape-names? names hint)) hint (shape-for-names names hint)))
  ;; Fill the final vector through the same presence boundary as ordinary writes.
  ;; No intermediate value list, list-to-vector copy or second count scan exists.
  ;; A refused seed leaves this unpublished receiver local to this constructor.
  (using (canonical :- shape)
    (def result (make-layout canonical (make-vector canonical.width missing) missing 0
      state (and state (object-state-revision state))))
    (when initial
      (let loop ((rest canonical.names) (index 0))
        (unless (null? rest)
          (write-layout-cell! result index (hash-ref initial (car rest) missing))
          (loop (cdr rest) (fx+ index 1)))))
    result))
;; Explicit backend qualification uses the same evaluator and resource limits.
;; The default owns all computed values in one vector; hash is a measured control.
(def slot-value-storage (make-parameter 'vector))

;; Only the pinned fresh vector route can consume its three seed operations
;; without allocating receiver storage. Each preparation calls this at its
;; own boundary, under the current application/graph seed parameter.
(def (%fresh-vector-seeds-available?) => :boolean
  (and (eq? (slot-value-storage) 'vector) (scalar-shape-routes-current?)))

(def (%advance-fresh-vector-seeds!) => :void
  (unless (%graph-table-seed)
    (random-integer (macro-max-fixnum32))
    (random-integer (macro-max-fixnum32))
    (random-integer (macro-max-fixnum32)))
  (void))
;; Build the sole instance value store before publishing any read credentials.
;; Symbolic shapes describe uncomputed cells, so construction runs no slot body.
(def (make-slot-values (names : :list) initial (entries : :list) missing previous: (previous :? layout := #f) state: (state :? %object-state := #f))
  ;; Source enumeration is extensible through the standard HashTable interface.
  ;; Own request spines/pairs before its first call; opaque values stay shared.
  ;; Without a source there is no callback handoff and no extra capture cost.
  (let ((names (if initial (list-copy names) names))
        (entries (if initial
                   (map (lambda (entry)
                     ;; Leave invalid rows to the original key-preparation
                     ;; primitives, without introducing an earlier refusal.
                     (if (pair? entry) (cons (car entry) (cdr entry)) entry)) entries)
                   entries)))
    (def keys
      (if (and (not initial) (null? entries))
        names
        (append names (if initial (hash-keys initial) []) (map car entries))))
    (def values
      (case (slot-value-storage)
        ((vector) (HashTable (make-slot-layout
          keys #f missing previous: previous state: state)))
        ((hash)
          ;; The qualification backend has the same admission, before any seed writes.
          (for-each (lambda (key) (using (key : :symbol) (void))) keys)
          (make-hash-table-symbolic))
        (else (error "unknown slot value storage" (slot-value-storage)))))
    (when initial (hash-for-each (lambda (key value) (%publish-slot-value! values key value)) initial))
    (for (([key . value] entries)) (%publish-slot-value! values key value))
    values))
;; Unwrap the standard interface once when exposing its existing value layout.
;; There is no value copy, promotion, lineage alias or auxiliary cache.
(def (slot-values-layout table) => (Maybe layout)
  (and (interface-instance? table)
    (let (value (interface-instance-object table)) (and (layout? value) value))))
;; Fast direct lookup on an unmodified shape directory; falls back to hash-get
;; if the shape's HashTable wrapper or ref slot was customized.
(def (%shape-symbol-index (directory :- shape) key)
  (let ((raw directory.raw-indices)
        (indices directory.indices))
    (if (and raw
             (##structure? indices)
             (eq? (##structure-type indices) %symbolic-table-wrapper-class)
             (eq? (##unchecked-structure-ref indices %symbolic-table-ref-offset %symbolic-table-wrapper-class #f)
                  symbolic-table-ref))
      (symbolic-table-ref raw key #f)
      (hash-get indices key))))
(def (%layout-value-fast (self :- layout) key default)
  (let (directory self.shape)
    (if (and (##structure? directory) (eq? (##structure-type directory) shape::t))
      (let (index (%shape-symbol-index directory key))
        (if index
          (let (value (##vector-ref self.cells index))
            (if (eq? value self.missing) default value))
          default))
      (using (directory :- shape)
        (let (index (hash-get directory.indices key))
          (if index
            (let (value (vector-ref self.cells index))
              (if (eq? value self.missing) default value))
            default))))))
;; HashTable dispatch already supplies a layout receiver. Check the symbolic
;; key here and read its existing index and cells without rechecking the receiver.
(def (layout-value (self :- layout) (key : :symbol) default)
  (%layout-value-fast self key default))
;; Direct lookup when `instance` is an unmodified HashTable wrapper over `layout`
;; whose `ref` slot is still `layout-value`. Falls back to `hash-ref` if any
;; method or wrapper was replaced.
(def (%instance-layout-ref instance key default)
  (if (and (##structure? instance)
           (eq? (##structure-type instance) %hashtable-wrapper-class)
           (eq? (##unchecked-structure-ref instance %hashtable-ref-offset %hashtable-wrapper-class #f)
                layout-value))
    (let (backend (##unchecked-structure-ref instance 1 %hashtable-wrapper-class #f))
      (if (and (##structure? backend) (eq? (##structure-type backend) layout::t))
        (%layout-value-fast backend key default)
        (hash-ref instance key default)))
    (hash-ref instance key default)))
;; Unknown successful delegation grows the SAME store, after preparing all new
;; metadata/cells. Existing sites retain an immutable shape stamp and must rebind.
(def (layout-store! (self :- layout) (key : :symbol) value) => :void
  (let (index (slot-layout-index self key))
    (if index (write-layout-cell! self index value)
      (let (canonical (extend-shape self.shape key))
        (using (canonical :- shape)
          (let* ((at (hash-ref canonical.indices key))
                 (old self.cells)
                 (old-len (vector-length old))
                 (missing self.missing)
                 (cells (make-vector (fx+ old-len 1) missing)))
            ;; The admitted key is absent. Canonical order inserts exactly one cell;
            ;; standard bulk copies preserve false, functions and uncomputed cells.
            ;; Finish the private candidate before replacing the authoritative store.
            (using (at :- :fixnum)
              (vector-copy! cells 0 old 0 at)
              (vector-copy! cells (fx+ at 1) old at old-len)
              (vector-set! cells at value))
            (set! self.shape canonical)
            (set! self.cells cells)
            (unless (eq? value missing)
              (set! self.count (fx+ self.count 1))))))))
  (void))
;; Cold owner publication uses the exact native writer after object/slot-access
;; checks the source revision and retracts any registered missing-slot evidence.
;; Keep the explicit hash backend's existing operation for the control path.
(def (%publish-slot-value! table (key : :symbol) value) => :void
  (let (l (slot-values-layout table))
    (if l (layout-store! l key value) (hash-put! table key value)))
  (void))
(def (require-detached-layout! (self :- layout)) => :void
  (when self.state
    (error "write an object slot through .put!"))
  (void))
;; Reuse the compiler's HashTable interface for printers, reflection and clients.
;; Only computed cells participate; deletion/clear never evaluate a slot body.
(bind-method! layout::t 'HashTable::ref layout-value)
(bind-method! layout::t 'HashTable::set!
  (lambda (self key value) (slot-layout-put! self key value)))
(bind-method! layout::t 'HashTable::update!
  (lambda (self key update default)
    (require-detached-layout! self)
    (layout-store! self key (update (layout-value self key default)))))
(bind-method! layout::t 'HashTable::delete!
  (lambda (self key)
    (require-detached-layout! self)
    (let (index (slot-layout-index self key))
      (when index (write-layout-cell! self index (layout-missing self))))))
(bind-method! layout::t 'HashTable::for-each
  (lambda (self proc)
    (for ((key (shape-names (layout-shape self))) (value (layout-cells self)))
      (unless (eq? value (layout-missing self)) (proc key value)))))
(bind-method! layout::t 'HashTable::length
  (lambda (self) (layout-count self)))
(bind-method! layout::t 'HashTable::copy
  (lambda (self)
    (HashTable (make-layout (layout-shape self) (vector-copy (layout-cells self))
                 (layout-missing self) (layout-count self) #f #f))))
(bind-method! layout::t 'HashTable::new
  (lambda (self (size-hint #f)) (HashTable (make-slot-layout [] #f (layout-missing self)))))
(bind-method! layout::t 'HashTable::clear!
  (lambda (self)
    (require-detached-layout! self)
    (vector-fill! (layout-cells self) (layout-missing self))
    (set! (layout-count self) 0)))
(route.seal-class! layout::t)
;; Admit a symbolic name and return its offset for indexed callers and writes.
;; An absent name returns false; zero remains a valid offset.
(def (slot-layout-index (self : layout) (name : :symbol))
  (using (directory self.shape :- shape)
    (%shape-symbol-index directory name)))
;; Only the guarded object access path consumes an index obtained from this shape.
(def (slot-layout-ref (self : layout) (index : :fixnum))
  (vector-ref self.cells index))
;; All indexed/named writes share this boundary. Check the current cell first;
;; only an empty/present transition changes occupancy. False and functions count.
;; The count is metadata, not another value store. Callers certify current indices.
(def (write-layout-cell! (self :- layout) (index : :fixnum) value) => :void
  (def cells self.cells)
  (def old (vector-ref cells index))
  (def missing self.missing)
  (vector-set! cells index value)
  (unless (eq? (eq? old missing) (eq? value missing))
    (set! self.count
      (if (eq? old missing) (fx+ self.count 1) (fx- self.count 1))))
  (void))
(def (slot-layout-set! (self : layout) (index : :fixnum) value) => :void
  (require-detached-layout! self)
  (write-layout-cell! self index value))
;; Named writes use the SAME growth, key admission and occupancy protocol as
;; HashTable::set!, including keys absent from the original static descriptor.
(def (slot-layout-put! (self : layout) (key : :symbol) value) => :void
  (require-detached-layout! self)
  (layout-store! self key value))
;; One value guard retains one receiver/version/layout, independent of offset capacity.
(defstruct access-cache
  ((name :- :symbol) owner (revision :- (Maybe :fixnum))
   (layout :- (Maybe layout)) (shape :- (Maybe shape)) (index :- (Maybe :fixnum))))
;; An explicit two-shape site adds one immutable descriptor/offset, never cells.
;; This fixed record guard is not a general LRU or a second name/hash registry.
(defstruct (two-shape-cache access-cache)
  ((previous-shape :- (Maybe shape)) (previous-index :- (Maybe :fixnum)))
  final: #t)
;; The fixed slot name belongs to the access site, not to the last receiver.
(defalias slot-cache-name access-cache-name)
;; An old receiver layout is a shape hint only; its cells never seed a new owner.
(extern namespace: clan/poo/object/slot-observation %owned-list-value)
;; A diagnostic layout owns its cells and directory. Even reflective edits
;; to its HashTable adapter or indices cannot affect the receiver's layout.
(def (%layout-snapshot (live :? layout)) => (Maybe layout)
  (and live
       (using (live :- layout)
         (using (directory live.shape :- shape)
           (let* ((cloned-indices (hash-copy directory.indices))
                  (cloned-shape (make-shape cloned-indices
                                            (list-copy directory.names)
                                            (raw-symbol-index cloned-indices)
                                            directory.width)))
             (make-layout cloned-shape (vector-map %owned-list-value live.cells)
                          live.missing live.count #f #f))))))
(def (slot-cache-layout (site : access-cache)) => (Maybe layout)
  (%layout-snapshot site.layout))
;; Sites retain only access guards and one or two descriptor offsets. Successful
;; values always belong to the receiver, so sites have no value-seeding policy.
(def (make-slot-cache name shapes: (count 1)) => access-cache
  (using (count :~ (one-of 1 2) :- :fixnum)
    (unless (symbol? name) (error "symbolic cache slot required"))
    (if (fx= count 1) (make-access-cache name #f #f #f #f #f)
      (make-two-shape-cache name #f #f #f #f #f #f #f))))
;; Admit the generation of receiver-owned cells through the existing state.
;; An independent layout has no receiver authority to check.
(def (layout-revision-current? (self :- layout) revision) => :boolean
  (let (state self.state)
    (if (or (not state)
            (using (state :- %object-state)
              (and (eq? revision self.revision)
                   (eq? revision state.revision))))
      #t #f)))
;; A matching caller stamp alone cannot authorize a retired value layout.
;; Offset hints still share immutable shapes without claiming live cells.
(def (%slot-cache-hit? (cache :- access-cache) owner revision (l :- layout))
  (let (idx cache.index)
    (and idx (eq? owner cache.owner) (eq? revision cache.revision)
         (eq? l cache.layout)
         (eq? cache.shape l.shape)
         (layout-revision-current? l revision)
         idx)))
(def {O R L} (slot-cache-hit? (cache : access-cache) (owner : O) (revision : R) (l : L))
  (and l (%slot-cache-hit? cache owner revision l)))
(defspecializer {O R} (slot-cache-hit?/layout (cache : access-cache) (owner : O) (revision : R) (l : layout))
  for: slot-cache-hit?
  => :t
  (%slot-cache-hit? cache owner revision l))
;; Shape identity certifies only an offset, never another receiver's cells.
;; Compare one or two immutable descriptors without resolving a name.
;; False alone denotes a miss; index zero remains a successful offset.
(def (slot-cache-offset (cache : access-cache) (l : layout))
  (let (s l.shape)
    (if (and cache.layout cache.index (eq? s cache.shape))
      cache.index
      (if (and (two-shape-cache? cache)
               (using (cache :- two-shape-cache)
                 (eq? s cache.previous-shape)))
        (two-shape-cache-previous-index cache)
        #f))))
;; Resolve a name only after both bounded descriptor guards miss.
(def (slot-cache-index (cache : access-cache) (l : layout))
  (or (slot-cache-offset cache l)
      (slot-layout-index l cache.name)))
;; Read a materialized cell only while its receiver revision and shape are live.
;; Eviction keeps the offset but requires ordinary demand to refill the cell.
(def (slot-cache-read (cache : access-cache))
  (let ((l cache.layout) (idx cache.index))
    (unless (and l idx (eq? cache.shape (slot-layout-shape l)))
      (error "stale slot cache offset"))
    (using (l :- layout)
      (unless (layout-revision-current? l cache.revision)
        (error "stale slot cache revision"))
      (let (value (slot-layout-ref l idx))
        (when (eq? value l.missing)
          (error "empty slot cache cell"))
        value))))
(def (%slot-cache-rebind-verified! (cache :- access-cache) owner revision (l :- layout) index) => :void
  (def current-shape l.shape)
  (when (and index cache.index (two-shape-cache? cache)
             (not (eq? current-shape cache.shape)))
    (using (cache :- two-shape-cache)
      (set! cache.previous-shape cache.shape)
      (set! cache.previous-index cache.index)))
  (set! cache.owner owner) (set! cache.revision revision)
  (set! cache.layout l) (set! cache.shape current-shape) (set! cache.index index)
  (void))
;; Admit a binding only for the site's name in a live layout revision.
;; Refusal preserves both entries; false clears the primary guard without a hit.
(def (slot-cache-bind! (cache : access-cache) owner revision (l : layout) index)
  (def current-shape l.shape)
  (when (and index (not (layout-revision-current? l revision)))
    (error "stale slot cache revision"))
  (when (and index (not (eqv? index (slot-cache-index cache l))))
    (error "invalid slot cache offset" cache.name index))
  (%slot-cache-rebind-verified! cache owner revision l index))
