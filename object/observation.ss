;;; Receiver-bound read issuance, replay and explicit dependency registration.
;;; Included by object.ss in its original namespace; no extra runtime image.
;; MOP read records live on the receiver and are cleared with its receiver-local cache.
;; A retained record may retain its receiver; no global registry retains either.
(def (object-read-table (self : object))
  (or self.%reads
      (let (table (make-hash-table seed: (%graph-table-seed))) (set! self.%reads table) table)))
;; Authenticate issuance and the pinned route before checking receiver freshness.
;; Issuance authenticates the final read class before either internal call.
;; Use the SAME physical fields as the issuer. Symbolic inspection metadata
;; cannot redirect a signed edge or change what a newly loaded consumer reads.
;; Every call reads live fields; public structural inspectors still copy spines.
(extern
  (record-key-field clan/poo/object/slot-observation#slot-read-key)
  (record-instance-field clan/poo/object/slot-observation#slot-read-instance)
  (record-dependencies-field clan/poo/object/slot-observation#slot-read-dependencies)
  (record-value-field clan/poo/object/slot-observation#slot-read-value))
(def object-read-key record-key-field)
(def object-read-dependencies record-dependencies-field)
(def object-read-value record-value-field)
(def (object-read-current? read) => :boolean
  (if (and (object-read-issued? read)
           (begin (require-object-read-route! read)
                  (object-issued-read-current? read)))
    #t #f))
;; Inspect only receiver-owned state after the caller has authenticated the record.
(def (object-issued-read-current? read) => :boolean
  (def self (slot-read-receiver read))
  (def key (object-read-key read))
  (if (and (eq? (slot-read-revision read) (object-revision self))
           (cond
             ((and (pair? key) (eq? (car key) 'bootstrap))
              (let (anchor (bootstrap-anchor self (cadr key)))
                (and anchor (eq? (cdr anchor) (object-read-value read)))))
             ((not (eq? (record-instance-field read) (object-%instance self))) #f)
             ((and (pair? key) (eq? (car key) 'cache-miss))
              (not (hash-key? (object-%instance self) (cadr key))))
             (else
              (and (object-%reads self) (eq? read (hash-get (object-%reads self) key))
                   (or (pair? key)
                       (eq? (object-read-value read)
                            (hash-ref (object-%instance self) key absent-value)))))))
    #t #f))
;; Trusted implementation access to the one existing writer; it remains absent
;; from the read-route public exports. Ordinary consumers receive only checks.
(extern namespace: clan/poo/object/read-route %issue-read %pure-read-sweep? %read-index-size-effect-free?)
(extern namespace: clan/poo/object/read-route %admitted-vector-read-fields!
        %require-read-key! %require-read-route!)
(def issue-object-read %issue-read)
(def object-read-issued? %issued-read?)
(def object-read-issuance %read-issuance)

(def (slot-read-instance-info read)
  (def instance (record-instance-field read))
  (defvalues (identity entries cells) (instance-storage-info instance))
  (values identity entries cells
          (and instance (eq? instance (object-%instance (slot-read-receiver read))))))

(def (slot-read-native-instance-values read)
  (let (table (instance-native-table (record-instance-field read)))
    (and table
         (let (values '())
           (raw-table-for-each
             (lambda (_ value) (set! values (cons (%owned-list-value value) values))) table)
           values))))
;; Record the current receiver revision and instance. Include the read that
;; captured slot preparation among the new record's dependencies.
(def (object-record-read (self : object) key value (dependencies : :list))
  (def preparation (and self.%reads (hash-get self.%reads '(preparation))))
  (def parents
    (if (and preparation (not (and (pair? key) (memq (car key) '(preparation bootstrap)))))
      (cons preparation dependencies) dependencies))
  (issue-object-read self key (object-revision self) self.%instance value parents object-read-current?))

;; Check the receiver's read table and cached values before looking in either.
(def (require-object-read-route! read)
  (def receiver (slot-read-receiver read))
  (%require-read-route! (object-read-key read)
    (object-%reads receiver) (object-%instance receiver) #f))

;; A private replay vector stores six fields per receiver. They are borrowed
;; after route admission and read only during the current sweep.
(def (open-receiver-read-route! read (fields : :vector) (offset : :fixnum))
  (require-object-read-route! read)
  (def receiver (slot-read-receiver read))
  (def instance (object-%instance receiver))
  (def reads (%admitted-vector-read-fields! (object-%reads receiver) instance fields offset))
  (when reads
    (##vector-set! fields (##fx+ offset 4) instance)
    (##vector-set! fields (##fx+ offset 5) (object-revision receiver)))
  (let (route (or reads #t))
    (##vector-set! fields offset route)
    route))

(def (admitted-vector-current? read key reads (fields : :vector) (offset : :fixnum)) => :boolean
  (def missing (##vector-ref fields (##fx+ offset 3)))
  (def (value-at name)
    (let (index (symbolic-table-ref (##vector-ref fields (##fx+ offset 1)) name #f))
      (if index (vector-ref (##vector-ref fields (##fx+ offset 2)) index) missing)))
  (if (and (eq? (slot-read-revision read) (##vector-ref fields (##fx+ offset 5)))
           (eq? (record-instance-field read) (##vector-ref fields (##fx+ offset 4)))
           (if (and (pair? key) (eq? (car key) 'cache-miss))
             (eq? (value-at (cadr key)) missing)
             (and (eq? read (raw-table-ref reads key #f))
                  (or (pair? key)
                      (let (value (value-at key))
                        (eq? (record-value-field read)
                             (if (eq? value missing) absent-value value)))))))
    #t #f))

;; Only the fixed checker below runs in this sweep. The original key and live
;; checks stay in record order; no author work or observation is dispatched.
;; Each invocation owns fresh flags, including the callback-return invocation.
;; The projection's receiver index stores identities/positions, never approval.
(def (require-current-read-sweep! (reads : :list) receivers positions (current! : :procedure) (authenticate? : :boolean))
  (if (or (not positions) (not (%pure-read-sweep?)))
    (for-each current! reads)
    ;; Interface sizing may itself change a record after issuance preflight.
    ;; Only the live stock delegate preserves that effect-free interval.
    (let* ((authenticate? (or authenticate? (not (%read-index-size-effect-free? receivers))))
           (seen (make-vector (hash-length receivers) #f)))
      (let loop ((rest reads) (position 0))
        (unless (null? rest)
          (let (read (car rest))
          (when authenticate?
            (unless (object-read-issued? read) (error "unissued slot dependency")))
          (let (key (object-read-key read))
            ;; Bootstrap uses its constant directly. Leave this receiver's
            ;; table checks for the first ordinary read.
            (%require-read-key! key)
            (unless (and (pair? key) (eq? (car key) 'bootstrap))
              (let (index (vector-ref positions position))
                (unless (vector-ref seen index)
                  (require-object-read-route! read)
                  (vector-set! seen index #t))))
            (unless (object-issued-read-current? read)
              (error "stale slot dependency" (slot-read-key read)))))
          (loop (cdr rest) (fx1+ position)))))))

;; Detect constructor replacement before an internal projection can allocate a receiver.
(def object-construction-current?
  (let* ((object-init (read-runtime.find-method object::t #f ':init!))
         (state-class (read-runtime.object-class (make-object-state)))
         (state-init (read-runtime.find-method state-class #f ':init!)))
    (lambda ()
      (and (eq? object-init (read-runtime.find-method object::t #f ':init!))
           (eq? state-init (read-runtime.find-method state-class #f ':init!))))))
;; Share authenticated finite traversal structure; each call owns fresh source guards.
(extern namespace: clan/poo/object/slot-observation %projection-read-visit-index)
(defvalues (call-with-issued-reads %call-with-current-slot-reads %bind-current-slot-reads
            %call-with-fresh-slot-read-group
            %register-slot-dependencies!)
  (let ()
    ;; The index owns neither roots nor cache receivers. Both keys and values
    ;; are weak so GC can evict projections even while caller roots remain live
    ;; (verified by weak projection eviction tests). Synchronized for SMP safety.
    (def owners (make-table test: eq? weak-keys: #t weak-values: #t))
    (def owners-lock (make-mutex 'read-projection-owners))
    (defstruct projection
      (owner (roots :- (Maybe :list)) (reads :- :list)
       (receivers :- (Table :t :t)) (positions :- (Maybe :vector)))
      final: #t)
    ;; A cold cache owner must not dispatch an injected CLOS initializer during
    ;; authentication. Changed constructor metadata keeps the original DFS path.
    (def construction-current? object-construction-current?)
    (def (require-issued! read)
      (unless (object-read-issued? read) (error "unissued slot dependency")))
    (def (require-live! read)
      (require-object-read-route! read)
      (unless (object-issued-read-current? read)
        (error "stale slot dependency" (slot-read-key read))))
    (def (require-current! read)
      (require-issued! read)
      (require-live! read))
    (def (require-group-read-key! read)
      (require-issued! read)
      (def key (object-read-key read))
      (unless (symbol? key) (%require-read-key! key))
      key)
    (def (bootstrap-key? key) => :boolean
      (and (pair? key) (eq? (car key) 'bootstrap)))
    (def (require-group-read-live! read key fields offset)
      (def reads (and fields
                      (or (##vector-ref fields offset)
                          (open-receiver-read-route! read fields offset))))
      (unless (if (or (not reads) (eq? reads #t))
                (object-issued-read-current? read)
                (admitted-vector-current? read key reads fields offset))
        (error "stale slot dependency" key)))
    ;; Each sweep initializes its own route vector. positions contains only
    ;; dense ordinals assigned by the projection to the authenticated preorder.
    (def (bind-group reads receivers positions static-read?)
      (and positions (%read-index-size-effect-free? receivers)
           (without-observation (cut andmap static-read? reads))
           (let (size (##fx* 6 (hash-length receivers)))
             (lambda ()
               (without-observation
                 (lambda ()
                   (and (%pure-read-sweep?)
                        (let (routes (make-vector size #f))
                          (let loop ((rest reads) (position 0))
                            (if (null? rest) #t
                              (let* ((read (car rest))
                                     (key (require-group-read-key! read)))
                                (if (bootstrap-key? key)
                                  (require-group-read-live! read key #f 0)
                                  (require-group-read-live! read key routes
                                    (##fx* 6 (##vector-ref positions position))))
                                (loop (cdr rest) (##fx+ position 1)))))))))))))
    (def (same-roots? roots (saved :- :list)) => :boolean
      (cond
       ((null? saved) (null? roots))
       ((and (pair? roots) (eq? (car roots) (car saved)))
        (same-roots? (cdr roots) (cdr saved)))
       (else #f)))
    (def (build owner roots (visit-index #f))
      (def indexed? (%pure-read-sweep?))
      (def seen (or (and visit-index (car visit-index)) (make-hash-table-eq)))
      (def receivers (make-hash-table-eq))
      (def ordered '())
      (def (collect read)
        (unless (if visit-index (eq? visit-index (hash-get seen read)) (hash-key? seen read))
          (require-issued! read)
          (hash-put! seen read (or visit-index #t))
          (let (receiver (slot-read-receiver read))
            (if indexed?
              (unless (hash-key? receivers receiver)
                (hash-put! receivers receiver (hash-length receivers)))
              ;; Unsupported conversion keeps the original calls as well as
              ;; validation: do not add indexed lookups that could reify it.
              (hash-put! receivers receiver #t)))
          (set! ordered (cons read ordered))
          (for-each collect (object-read-dependencies read))))
      ;; The cold selector admits a finite root spine before entering this DFS.
      ;; Preserve full issuance preflight and its order for every admitted root.
      ;; Only successful traversal copies roots and publishes a cached value.
      (for-each collect roots)
      ;; One final vector, no parallel index list/reversal. Descending slots
      ;; align this reverse DFS spine with the forward ordered read sequence.
      (let (positions (and indexed? (make-vector (length ordered))))
        (when positions
          (let fill ((rest ordered) (position (fx1- (vector-length positions))))
            (unless (null? rest)
              (vector-set! positions position
                (hash-ref receivers (slot-read-receiver (car rest))))
              (fill (cdr rest) (fx1- position)))))
        (make-projection owner (and owner (map values roots)) (reverse ordered) receivers positions)))
    (def (obtain roots)
      (def owner
        (begin
          (mutex-lock! owners-lock)
          (let (found (table-ref owners roots #f))
            (mutex-unlock! owners-lock)
            found)))
      (def instance (and owner (object-%instance owner)))
      (def cached (if instance (hash-ref instance 'projection absent-value) absent-value))
      (cond
       ((and (not (eq? cached absent-value))
             (same-roots? roots (projection-roots cached)))
        (begin
          ;; Signed dependency sequences are reauthenticated on EVERY hit.
          ;; Their equality proves this exact preorder remains complete; it
          ;; does not prove live revisions, values or external sources current.
          (for-each require-issued! (projection-reads cached))
          cached))
       (else
        ;; A warm signature already proves exact finite membership. On a miss,
        ;; reject improper/cyclic caller spines before allocation or traversal;
        ;; successful validation itself is never stored as a reusable verdict.
        (using (roots : :list)
          (if (construction-current?)
            (let* ((owner (make-object slots:
                            (list (cons 'projection
                              ($self-slot-spec (lambda (self) (build self roots)))))))
                   (next (.ref owner 'projection)))
              ;; Existing slot computation owns success/failure caching.
              ;; Do not install a failed or partially authenticated projection.
              (mutex-lock! owners-lock)
              (table-set! owners roots owner)
              (mutex-unlock! owners-lock)
              next)
            (build #f roots))))))
    (def (apply-projection (selected : projection) (consume : :procedure) (fixed-result? : :boolean))
      (def traversal selected.reads)
      ;; The receiver set is private/read-only. Nested frames and unwind remain
      ;; per call; sharing structure never shares a populated DFS seen table.
      (if fixed-result?
        ;; Selection already authenticated the whole issued traversal. The
        ;; fixed result has no callback before or after this live check.
        (consume traversal require-live! selected.receivers selected.positions)
        (parameterize ((active-read-replays
                        (cons selected.receivers (active-read-replays))))
          (begin0 (consume traversal require-current! selected.receivers selected.positions)
            (without-observation
              (lambda () (require-current-read-sweep! traversal
                selected.receivers selected.positions require-current! #t)))))))
    (def (with-projection roots (consume : :procedure) (retain? : :boolean) (fixed-result? : :boolean))
      ;; Fresh captures do not need a cache owner or weak entry.
      (def selected (without-observation
        (lambda () (if retain? (obtain roots) (using (roots : :list) (build #f roots))))))
      (apply-projection selected consume fixed-result?))
    (values
      ;; Preserve the original private consumer protocol. Positions belong to
      ;; the existing projection and never escape into author/observer callbacks.
      (lambda (roots consume retain? (fixed-result? #f))
        (with-projection roots
          (lambda (reads current! receivers _positions) (consume reads current! receivers))
          retain? fixed-result?))
      (lambda (roots action retain?)
        (unless (procedure? action) (error "expected a slot-read checkpoint procedure"))
        (def fixed? (or (eq? action values) (eq? action void)))
        (without-observation
          (lambda ()
            (with-projection roots
              (lambda (reads current! receivers positions)
                (require-current-read-sweep! reads receivers positions current! (not fixed?))
                (action (length reads))) retain? fixed?))))
      ;; The captured program owns the exact traversal directly, without a
      ;; synthetic POO receiver. Every call still admits the live evidence.
      (lambda (roots)
        (def selected
          (let (visit-index (and (%pure-read-sweep?) (%projection-read-visit-index)))
            (without-observation
              (lambda () (using (roots : :list) (build #f roots visit-index))))))
        (without-observation
          (lambda ()
            (apply-projection selected
              (lambda (reads current! receivers positions)
                (require-current-read-sweep! reads receivers positions current! #f)) #t)))
        (lambda (action)
          (without-observation
            (lambda ()
              (for-each require-issued! (projection-reads selected))
              (apply-projection selected
                (lambda (reads current! receivers positions)
                  (require-current-read-sweep! reads receivers positions current! #t)
                  (action (length reads))) #f)))))
      ;; This private gate only returns eligibility. Visit each signed read
      ;; once in preorder, checking the native route at its receiver's first
      ;; ordinary read. Records and receivers are disjoint identity keys.
      ;; Foreign routes leave qualification to the ordinary caller.
      (lambda (roots allow-read? (visit-capacity 0))
        (without-observation
          (lambda ()
            (and (%pure-read-sweep?)
                 (let (seen (make-table test: eq? size: visit-capacity))
                   (def (receiver-fields receiver)
                     (or (table-ref seen receiver #f)
                         (let (fields (make-vector 6 #f))
                           (table-set! seen receiver fields)
                           fields)))
                   (def (admit read)
                     (or (table-ref seen read #f)
                         (begin
                           (table-set! seen read #t)
                           (let (key (require-group-read-key! read))
                             (require-group-read-live! read key
                               (and (not (bootstrap-key? key))
                                    (receiver-fields (slot-read-receiver read))) 0))
                           (and (allow-read? read)
                                (andmap admit (object-read-dependencies read))))))
                   (andmap admit roots))))))
      ;; The initial admission uses the projection's receiver positions once
      ;; across the whole graph. Edge registration remains inside the native
      ;; write guard and the independent return sweep, including foreign routes.
      ;; The publisher may keep the traversal already built for registration.
      ;; The optional classifier is private and depends only on signed facts.
      (lambda (self roots (static-read? #f))
        (unless (null? roots)
          (with-projection roots
            (lambda (reads current! receivers positions)
              (require-current-read-sweep! reads receivers positions current! #t)
              (for (([source . _] receivers))
                (unless (eq? source self) (depend-on-object! self source)))
              (for-each
                (lambda (read)
                  (let ((key (object-read-key read))
                        (source (slot-read-receiver read)))
                    (when (and (pair? key) (eq? (car key) 'cache-miss) (not (eq? source self)))
                      (depend-on-slot-miss! (object-%state source) (cadr key) self (object-%state self)))))
                reads)
              (if static-read? (bind-group reads receivers positions static-read?) (void)))
            #f #f))))))
(def (with-slot-dependencies (self : object) (action : :procedure))
  (def revision (object-revision self))
  (defvalues (value roots) (%call-with-recorded-slot-reads action))
  (unless (= revision (object-revision self)) (error "object changed during dependency capture"))
  (%register-slot-dependencies! self roots)
  ;; Keep the original occurrences without delivering observer callbacks twice.
  (%record-slot-reads! roots)
  value)

;; Replay authenticated reads under the same guarded source set and final check.
(def (call-with-current-slot-reads roots action)
  (%call-with-current-slot-reads roots action #t))

(def (replay-slot-reads! roots observe)
  (replay-read-list! roots observe #t))

;; The native sweep rechecks a fresh root spine without a retained owner.
(def (%replay-fresh-slot-reads! roots)
  (replay-read-list! roots void #f))

(def (replay-read-list! roots observe (retain? : :boolean))
  (if (and (eq? observe void) (%pure-read-sweep?))
    (begin (%call-with-current-slot-reads roots void retain?) (void))
    (call-with-issued-reads roots
      (lambda (reads current! _receivers)
        (without-observation
          (lambda ()
            (for-each
              (lambda (read)
                (current! read)
                (observe (slot-read-receiver read) (slot-read-key read))) reads)))) #t)))

;; A protected checkpoint authenticates the complete live traversal before
;; calling action once. Its native frame verifies the same support at return.
;; This operation does not deliver semantic slot reads to an outer observer.

;; The Type catalog's warm path delivers ORIGINAL records into its caller's
;; frame. Keep the same selected write protection across work and delivery, not
;; only the initial check. Metadata inspection itself remains unobserved.
(def (reobserve-slot-reads! roots (work : :procedure := void))
  (call-with-issued-reads roots
    (lambda (reads current! _receivers)
      (without-observation (lambda () (for-each current! reads)))
      (for-each
        (lambda (read)
          (work)
          ;; Work may edit the presented record after the initial graph check.
          ;; Keep the same immediate admission used by ordinary replay.
          (without-observation (cut current! read))
          (%deliver-slot-read read (object-read-value read))) reads)) #t))

;; Deliver the saved read or create one for an explicitly assigned value.
(def (object-deliver-value (self : object) (slot : :symbol) value)
  (def table (object-read-table self))
  (def read
    (or (hash-get table slot)
        ;; Explicit instance writes are values, never inferred computed traces.
        (let* ((overrides self.%overrides)
               (override (and overrides (hash-ref overrides slot absent-value))))
          (and overrides
               (not (eq? override absent-value))
               (eq? value override)
               (let (read (object-record-read self slot value '()))
                 (hash-put! table slot read) read)))))
  (unless read (error "unrecorded cached slot" slot))
  (%deliver-slot-read read value))
;; Expose pinned bootstrap values without demanding recursive object construction.
(def (object-read-bootstrap (self : object) (slot : :symbol) (anchor : :pair))
  (def key (list 'bootstrap slot))
  (%slot-read-demand! self key)
  (def table (object-read-table self))
  (def saved (hash-get table key))
  (def read (or (and saved (or (not (%slot-read-active?)) (object-read-issued? saved)) saved)
               (let (read (object-record-read self key (cdr anchor) '()))
                 (hash-put! table key read) read)))
  (%deliver-slot-read read (cdr anchor)))
;; Structural preparation can itself read MOP configuration. Retain its FIRST
;; preparation dependencies even when later name/presence queries are hot.
(def (object-read-query (self : object) key (action : :procedure) cache?: (cache? : :boolean := #t) presence: (slot #f))
  (%slot-read-demand! self key)
  (def revision (object-revision self))
  ;; Check after the precheck, which can edit the receiver. A local indexed
  ;; hit has no nested reads. Use the same issuer and deliver the same record.
  (defvalues (value dependencies)
    (if (and slot (%prepared-slot-present? self slot))
      (values #t '())
      (%call-with-recorded-slot-reads action)))
  (unless (= revision (object-revision self)) (error "object changed during query" key))
  (def table (object-read-table self))
  (def saved (and cache? (hash-get table key)))
  ;; Unobserved queries consume their actual result. Observed queries authenticate
  ;; the saved record and replace a damaged presentation through the same issuer.
  ;; A detached index key keeps the old record reachable for replacement.
  (def read (or (and saved
                    (or (not (%slot-read-active?))
                        (object-read-issued? saved)) saved)
               (let (read (object-record-read self key value dependencies))
                 (when cache? (hash-put! table key read)) read)))
  (%deliver-slot-read read value))
