;;; -*- Gerbil -*-
;;; A checked Reader workflow reuses access-site mappings across shared inheritance.
(import (only-in :gerbil/runtime/gambit string->uninterned-symbol)
        (prefix-in (only-in :gerbil/runtime/mop slot-ref) runtime.)
        :std/error
        :std/iter
        (only-in :std/list/list map-in-order)
        (runtime: :clan/poo/fun)
        (prefix-in (only-in :clan/poo/fun Observation.) fun.)
        (only-in ../../io module-action)
        ../../mop
        ../../number
        ../../object
        ../../object/prototype-map
        (only-in ../../object/reflection read-slot write-slot!)
        ../../object/slot-layout
        (only-in ../../object/slot-observation
                 %call-with-recorded-slot-reads call-with-slot-read-observer
                 slot-read-key slot-read-receiver)
        (only-in ../../object/state invalidate-state!)
        (only-in ../../type Object TypeError? Fun Bool)
        ../../types/object-contract
        (prefix-in ../../types/object-contract contract.))

(export entry-arguments slot-revision-workflow
        entry-recovery-workflow symbolic-read-workflow batch-shape-workflow
        seed-request-workflow closure-invalidation-workflow
        cycle-diagnostic-workflow layout-admission-workflow
        dependency-service dependency-workflow
        shape-prune-workflow shape-growth-workflow
        value-store-redemand-workflow value-store-observation-workflow value-storage-workflow
        Service ValidService expanded-service checked-total-action checked-kernel-action
        service-workflow removal-workflow reflection-workflow override-workflow
        composition-workflow catalog-workflow admission-workflow symbolic-edit-workflow
        declaration-source-workflow declaration-type-workflow topology-workflow
        replay-workflow entry-workflow main joint-main)

;; A dynamically selected entry retains all arguments and return values, including
;; checked Function payloads and false, without changing their identities.
(def (entry-arguments . arguments) (apply values arguments))

;; One explicit application repair resumes the SAME Reader action. FUN preserves
;; every returned payload in a vector; repair/second-attempt errors propagate.
;; This bounded example neither reloads modules nor loops on arbitrary failures.
(def (entry-recovery-workflow action request repair)
  (def observe (.call fun.Observation. .map (cut apply vector <>)
    (lambda (arguments) (call-with-values (cut action arguments) list))))
  (try (observe request)
    (catch (cause) (repair cause) (observe request))))

;; One delegated receiver grows around a retained Function cell, retries an exact
;; refusal and rejects old provenance after a supported edit. The final service
;; trace also crosses the existing module/refinement/FUN publication boundary.
(def (shape-growth-workflow)
  (def attempts 0) (def delegations 0) (def refused? #t) (def cause (list 'growth-refused))
  (def delegate (.o callback: identity disabled: #f
    (retry (begin (set! attempts (1+ attempts)) (if refused? (raise cause) #f)))))
  (def owner (fallback-to (lambda () (set! delegations (1+ delegations)) delegate)))
  (def site (make-slot-cache 'callback))
  (def read (checked-field-action Object 'callback (lambda (_ value) value)))
  (unless (eq? (read owner) identity) (error "delegated callback changed"))
  (unless (eq? (.ref/inline owner site) identity) (error "cold callback site changed"))
  (defvalues (_ roots) (%call-with-recorded-slot-reads (cut .ref owner 'callback)))
  (unless (not (.ref owner 'disabled)) (error "false delegated value changed"))
  (unless (eq? (.ref/inline owner site) identity) (error "growth moved the callback"))
  (unless (eq? (with-catch values (cut .ref owner 'retry)) cause) (error "growth refusal changed"))
  (set! refused? #f)
  (unless (not (.ref/inline owner (make-slot-cache 'retry))) (error "growth retry lost false"))
  (replay-slot-reads! roots (lambda (_owner _name) (void)))
  (.put! owner 'callback 1+)
  (def stale (with-catch values (lambda () (replay-slot-reads! roots (lambda (_owner _name) (void))) #f)))
  (unless (and (Error? stale) (equal? (error-message stale) "stale slot dependency"))
    (error "growth accepted old provenance" stale))
  (unless (and (= attempts 2) (= delegations 1) (eq? (read owner) 1+))
    (error "growth rebind/retry oracle"))
  (vector attempts delegations #t (service-workflow 3 layout: #t reshape?: #t)))

;; Shared inherited data remains a live registered dependency of both branches.
(def base (.o capacity: 10 tariff: 3))
;; Each branch contributes a field without copying or evaluating the shared parent.
(def left (.o inherit: [base] fee: 1))
;; A second consumer of the same parent exercises the diamond invalidation path.
(def right (.o inherit: [base] surcharge: 2))
;; Computation uses the final receiver; persistent copies rebind its field reads.
(def Service (.o self: self inherit: [left right]
  (total (+ (* (.get self capacity) (.get self tariff)) (.get self fee) (.get self surcharge)))))
;; Reuse the existing ObjectContract/refine boundary before allowing a consumer effect.
(def ValidService (contract.refine
  (.cc contract.ObjectContract. responsibilities: (.o capacity: Integer tariff: Integer)
       extra-fields: 'delegate constraints: (list Object))
  (lambda (value location)
    (if (and (>= (.get value capacity) 0) (>= (.get value tariff) 0)) []
      [(.o kind: 'negative-parameter path: location)]))))
;; One action owns one access site. FUN's existing bind threads the same admitted
;; receiver into the consumer, preserving normal exception and multiple-value behavior.
;; Every invocation still checks its contract; a layout hit is never admission evidence.
(def (checked-field-action descriptor name consume (layout? #t) (shapes 1))
  (def read (if layout?
    (let (site (make-slot-cache name shapes: shapes)) (cut .ref/inline <> site))
    (cut .ref <> name)))
  (checked-action descriptor
    (.call fun.Observation. .bind
      read
      (lambda (amount) (lambda (candidate) (consume candidate amount))))))

;; Catch and edit a public cycle report while its outer guard is active. The
;; same checked FUN action then repairs, caches false and a Function, and revises
;; a shared parent. A finite attempt bound makes a broken guard fail, never loop.
(def (cycle-diagnostic-workflow)
  (def before (active-slot-computations))
  (def attempts 0) (def repaired? #f)
  (def site (make-slot-cache 'value shapes: 2))
  (def recipe (.cc Service capacity: 2 tariff: 3))
  (def owner (.o self: self inherit: [recipe] callback: identity
    (value (begin
      (set! attempts (1+ attempts))
      (if repaired? #f
        (begin
          (when (> attempts 1) (error "cycle guard bypassed"))
          (let (cause (with-catch identity (cut .ref/inline self site)))
            (unless (CyclicSlot? cause) (error "missing cycle report"))
            (for-each (lambda (entry) (set-car! entry #f) (set-cdr! entry 'edited))
              (CyclicSlot-path cause))
            (unless (CyclicSlot? (with-catch identity (cut .ref/inline self site)))
              (error "cycle diagnostic damaged active guard"))
            (raise cause))))))))
  (def read (checked-field-action ValidService 'value
    (lambda (self value) (vector value (.get self callback)))))
  (unless (CyclicSlot? (with-catch identity (cut read owner)))
    (error "cycle failure was replaced"))
  (unless (eq? before (active-slot-computations)) (error "cycle failure leaked a frame"))
  (set! repaired? #t)
  (defvalues (recovered records) (%call-with-recorded-slot-reads (cut read owner)))
  (def saved (car (filter (lambda (read) (eq? (slot-read-key read) 'value)) records)))
  (unless (and (eq? (vector-ref recovered 0) #f) (eq? (vector-ref recovered 1) identity)
               (eq? (.ref/inline owner site) #f) (= attempts 2))
    (error "cycle repair cache oracle"))
  (def first (.get owner total))
  (.putslot! recipe 'tariff ($constant-slot-spec 4))
  (when (object-read-current? saved) (error "cycle repair retained obsolete provenance"))
  (def fresh (read owner))
  (unless (and (eq? (vector-ref fresh 0) #f) (eq? (vector-ref fresh 1) identity)
               (eq? before (active-slot-computations))) (error "cycle revision oracle"))
  (vector attempts first (.get owner total) #t))

;; Reject malformed layout rows without touching an already warm shared service.
;; Retry retains exact false/Function values and canonical shape identity, then
;; a supported parent revision invalidates the original observed credential.
(def (layout-admission-workflow)
  (def recipe (.cc Service capacity: 2 tariff: 3))
  (def owner (.mix (.mix recipe) (.mix recipe)))
  (def site (make-slot-cache 'total shapes: 2))
  (def read (checked-total-action (lambda (_ total) total)))
  (defvalues (first records) (%call-with-recorded-slot-reads (cut read owner)))
  (def saved (car (filter (lambda (read) (eq? (slot-read-key read) 'total)) records)))
  (def layout (%live-object-layout owner))
  (def cyclic (list 'callback)) (set-cdr! cyclic cyclic)
  (def refused 0)
  (for (bad (list '(17) '(#f) '("callback") '(callback . tail) cyclic))
    (unless (contract-violation-error? (with-catch identity
              (cut make-slot-layout bad #f absent-value previous: layout)))
      (error "layout grammar did not refuse"))
    (set! refused (1+ refused))
    (unless (and (eq? layout (%live-object-layout owner)) (object-read-current? saved)
                 (= (.ref/inline owner site) first)) (error "layout refusal changed live state")))
  (def retry (make-slot-values '(callback disabled) #f
    (list (cons 'callback identity) (cons 'disabled #f)) absent-value))
  (def sibling (make-slot-layout '(disabled callback) #f absent-value))
  (def retry-layout (slot-values-layout retry))
  (unless (and (eq? (hash-ref retry 'callback) identity) (eq? (hash-ref retry 'disabled) #f)
               (or (not retry-layout) (eq? (slot-layout-shape retry-layout) (slot-layout-shape sibling))))
    (error "layout retry lost payload or canonical shape"))
  (.putslot! recipe 'tariff ($constant-slot-spec 4))
  (when (object-read-current? saved) (error "layout workflow retained obsolete evidence"))
  (vector refused first (read owner) #t))

;; Build two diamond services with an external rate directory and an aggregate.
;; The explicit reference declares all possible sources; the observed strategy
;; uses only actual getters. Both retain conservative edges once registered.
(def (dependency-service (observed? #t))
  (def primary (.o rate: 3 callback: identity disabled: #f))
  (def secondary (.o rate: 5 callback: 1+ disabled: #f))
  (def router (.o selected: primary))
  (def calls 0) (def deliveries 0)
  ;; Apply the chosen declaration at the ordinary Slot boundary, not every read.
  (def (observe owner action)
    (if observed? (with-slot-dependencies owner action)
      (begin (for-each (cut depend-on-object! owner <>) [router primary secondary]) (action))))
  ;; Both clients retain the existing Service inheritance and checked consumer.
  (def (client capacity)
    (.o bind-these: #f self: self inherit: [Service] capacity: capacity
      (tariff (observe self (lambda () (set! calls (1+ calls)) (.get (.get router selected) rate))))
      (handler (observe self (lambda () (.get (.get router selected) callback))))
      (disabled (observe self (lambda () (.get (.get router selected) disabled))))))
  (def first (client 2)) (def second (client 4))
  (def read (checked-total-action (lambda (owner total)
    (unless (and (eq? (.get owner handler) (.get (.get router selected) callback))
                 (eq? (.get owner disabled) #f)) (error "dependency payload identity"))
    (set! deliveries (1+ deliveries)) total)))
  (def sum-action (.call fun.Observation. .bind (lambda (_) (read first))
    (lambda (left) (lambda (_) (+ left (read second))))))
  (def aggregate (.o self: self (value (observe self (cut sum-action self)))))
  (unless observed? (for-each (cut depend-on-object! aggregate <>) [first second]))
  (.o bind-these: #f primary: primary secondary: secondary router: router first: first second: second
      aggregate: aggregate calls: (lambda () calls) deliveries: (lambda () deliveries)))

;; Complete external-source revision, selective initial branch handling, late
;; contract refusal and fresh repair through the existing checked FUN chain.
;; Instrumentation asserts each policy's work; client-visible results are equal.
(def (dependency-workflow (observed? #t))
  (def service (dependency-service observed?))
  (def aggregate (.get service aggregate)) (def primary (.get service primary))
  (def secondary (.get service secondary)) (def router (.get service router))
  (def site (make-slot-cache 'value shapes: 2))
  (defvalues (first roots) (%call-with-recorded-slot-reads (cut .ref aggregate 'value)))
  (def credential (car (filter (lambda (read)
    (and (eq? (slot-read-receiver read) aggregate) (eq? (slot-read-key read) 'value))) roots)))
  (def initial-work ((.get service calls)))
  (.set! secondary rate 6)
  (unless (eq? (object-read-current? credential) observed?) (error "unused dependency invalidation"))
  (def unchanged (.ref/inline aggregate site))
  ;; Contract cooking may build additional receivers; test avoided work relative
  ;; to this actual preparation, not a hard-coded number of validation clones.
  (unless (if observed? (= ((.get service calls)) initial-work)
            (> ((.get service calls)) initial-work)) (error "unused branch recomputation"))
  (def revision (object-revision aggregate))
  (.set! primary rate 4)
  (when (object-read-current? credential) (error "external source retained old evidence"))
  (unless (= (object-revision aggregate) (1+ revision)) (error "shared dependency revised more than once"))
  (def changed (.ref/inline aggregate site))
  (.set! primary rate -1)
  (def delivered ((.get service deliveries)))
  (unless (TypeError? (with-catch identity (cut .ref/inline aggregate site)))
    (error "dependency contract refusal changed"))
  (unless (= delivered ((.get service deliveries))) (error "refused dependency reached consumer"))
  (.set! primary rate 4)
  (def repaired (.ref/inline aggregate site))
  (.set! router selected secondary)
  (def switched (.ref/inline aggregate site))
  (vector first unchanged changed repaired switched #t))

;; The service path retains full refinement before total demand or consumer effects.
;; Selected fields share the receiver's ordinary lazy value authority.
(def (checked-total-action consume layout: (layout? #t) shapes: (shapes 1))
  (checked-field-action ValidService 'total consume layout? shapes))
;; Inspect an opaque pinned hook through the same Reader/FUN boundary. This does
;; not demand unrelated service metadata or authorize arbitrary recursive fields.
(def (checked-kernel-action consume) (checked-field-action Object 'compute-slot consume))

;; A real service crosses the compact contribution bound without changing its
;; inheritance/contract protocol. Removing the five auxiliary direct fields later
;; exposes the same inherited computation and returns storage to the compact case.
;; Capacity still passes through checked-total-action before any consumer effect.
(def (expanded-service capacity)
  (let (base (.cc Service capacity: capacity tariff: 3 fee: 1 surcharge: 2))
    (object-slots-set! base (prototype-map (object-slots base) policy: 'compact))
    (.cc base region: 'north approval: #t audit: #f enabled: #t revision: 0)))


;; One finite downstream lifecycle shares a recipe but never evaluated child
;; caches. Explicit symbolic access is appropriate for this one-shot workload;
;; indexed access remains selectable for a directly comparable complete trace.
;; Supported source revisions invalidate every child; refused refinement runs no
;; consumer, and recovery requires a fresh successful demand, not a cached error.
;; Optional shared approval addition/removal exercises shape changes through the
;; SAME checked action, without a second loader, evaluator or validation wrapper.
;; Explicit prototype variants exercise alternating finite shapes through the same
;; C3/refinement/FUN pipeline. Capacity selects offset history only, never approval.
(def (service-workflow width layout: (layout? #f) reshape?: (reshape? #f)
  shapes: (shapes 1) variants: (variants []))
  (using ((width :~ (lambda (n) (and (fixnum? n) (>= n 0)))) (variants :~ list?))
    (let* ((recipe (.cc Service tariff: 3))
           (receivers (if (null? variants)
             (for/collect (n (in-range width)) (.o inherit: [recipe] capacity: n))
             (let (count (length variants))
               (for/collect (n (in-range width))
                 (.o inherit: [recipe (list-ref variants (modulo n count))] capacity: n)))))
           (delivered 0)
           (action (checked-total-action (lambda (_ amount)
             (set! delivered (1+ delivered)) amount) layout: layout? shapes: shapes)))
      ;; Check laziness before the first business demand, without warming it.
      (for-each (lambda (receiver)
        (unless (and (not (object-%instance receiver)) (not (object-%layout receiver)))
          (error "fresh service was prepared eagerly"))) receivers)
      ;; Standard ordered mapping retains every admission and consumer, including
      ;; the empty batch. It does not infer purity or reuse approval across owners.
      (def (stage tariff)
        (when reshape?
          (case tariff
            ((4) (.putslot! recipe 'approval ($constant-slot-spec #f)))
            ((5) (.removeslot! recipe 'approval))))
        (.putslot! recipe 'tariff ($constant-slot-spec tariff))
        (let ((total (apply + (map-in-order action receivers)))
              (expected (+ (* 3 width) (* tariff (/ (* width (1- width)) 2)))))
          (unless (= total expected) (error "service batch oracle" tariff total))
          (unless layout?
            (for-each (lambda (receiver)
              (when (object-%layout receiver) (error "symbolic service prepared a vector"))) receivers))
          total))
      (let* ((first (stage 3)) (revised (stage 4)))
        (.putslot! recipe 'tariff ($constant-slot-spec -1))
        (when (pair? receivers)
          (let* ((before delivered) (cause (with-catch identity (cut action (car receivers)))))
            (unless (and (TypeError? cause) (= before delivered))
              (error "refused service delivered a consumer"))))
        (let (recovered (stage 5))
          (unless (= delivered (* 3 width)) (error "service delivery count" delivered))
          (vector first revised recovered delivered))))))

;; Publish revisions through one shared ancestor. The two branches and their
;; diamond must retire together; an unrelated equal shape stays readable.
(def (slot-revision-workflow revisions shapes)
  (parameterize ((slot-value-storage 'vector))
    (def source (.o value: #f))
    (def left (.o inherit: [source]))
    (def right (.o inherit: [source]))
    (def join (.o inherit: [left right]))
    (def independent (.o value: #f))
    (def unaffected (make-slot-cache 'value shapes: shapes))
    (def receivers [left right join])
    (def sites (map (lambda (_) (make-slot-cache 'value shapes: shapes)) receivers))
    ;; Require the revision failure itself, including when the old offset is 0.
    (def (retired? action)
      (let (cause (with-catch identity action))
        (and (Error? cause) (equal? (error-message cause) "stale slot cache revision"))))
    ;; A false oracle can be shrunk and replayed by the existing property engine.
    (let/cc refuse
      (.ref/inline independent unaffected)
      (for ((owner receivers) (site sites)) (.ref/inline owner site))
      (for (value revisions)
        (def prior (map object-revision receivers))
        (.putslot! source 'value ($constant-slot-spec value))
        (for ((owner receivers) (site sites) (revision prior))
          (def old (access-cache-layout site))
          (def index (slot-layout-index old 'value))
          (unless (and (not (slot-cache-hit? site owner revision old))
                       (eqv? (slot-cache-offset site old) index)
                       (retired? (cut slot-cache-read site))
                       (retired? (cut slot-cache-bind! site owner (object-revision owner) old index))
                       (eq? old (access-cache-layout site)))
            (refuse #f))
          (unless (and (eqv? (.ref/inline owner site) value)
                       (eqv? (slot-cache-read site) value)
                       (eq? (slot-layout-shape old) (slot-layout-shape (access-cache-layout site))))
            (refuse #f)))
        (unless (eq? (slot-cache-read unaffected) #f) (refuse #f)))
      #t)))

;; Duplicate local tariff methods, sparse deletion/reinsertion and restoration
;; exercise the same C3/contract/Reader chain on shared descendants. The removal
;; argument admits an existing whole-specification replacement for paired costs;
;; production callers use .removeslot!, with no alternate cache or slot engine.
(def (removal-workflow width remove: (remove .removeslot!) policy: (policy 'tree))
  (using ((width :~ (lambda (n) (and (fixnum? n) (>= n 0)))) (remove :~ procedure?))
    (let* ((callback (lambda (x) (+ x 1)))
           (auxiliary (for/collect (n (in-range width))
             (cons (string->symbol (string-append "aux-" (number->string n))) ($constant-slot-spec n))))
           (specs (append auxiliary
             (list (cons 'callback ($constant-slot-spec callback)) (cons 'enabled ($constant-slot-spec #f))
               (cons 'tariff ($constant-slot-spec 7))
               (cons 'tariff ($computed-slot-spec (lambda (_ next) (+ 1 (next))))))))
           (recipe (make-object supers: (list Service) slots: (prototype-map specs policy: policy)))
           (receivers (list (.o inherit: [recipe] capacity: 2) (.o inherit: [recipe] capacity: 4)))
           (delivered 0)
           (action (checked-total-action (lambda (_ amount) (set! delivered (1+ delivered)) amount))))
      ;; One shared action owns validation, static demand and consumer effects.
      (def (observe expected)
        (let (total (apply + (map-in-order action receivers)))
          (unless (= total expected) (error "indexed removal service oracle" total expected)) total))
      (def initial (object-slots recipe))
      (observe 54)
      (remove recipe 'tariff) (observe 24)
      (.putslot! recipe 'tariff ($constant-slot-spec 4)) (observe 30)
      (when (pair? auxiliary) (remove recipe (caar auxiliary)))
      (.putslot! recipe 'tariff ($constant-slot-spec -1))
      (let ((before delivered) (cause (with-catch identity (cut action (car receivers)))))
        (unless (and (TypeError? cause) (= before delivered)) (error "refused removal consumer")))
      (remove recipe 'tariff) (observe 24)
      (object-slots-set! recipe initial) (observe 54)
      (unless (and (= delivered 10) (eq? (.get recipe callback) callback) (not (.get recipe enabled)))
        (error "indexed removal payload or delivery oracle"))
      (vector 54 24 30 24 54 delivered))))

;; A schema presenter may edit its own names without changing shared recipes.
;; Borrowed internal enumeration still crosses the same names observation and
;; checked Reader boundary; inspection is a normal alist consumer, not a loader.
(def (reflection-workflow width inspect: (inspect .alist) slots: (slots '()))
  (using ((width :~ (lambda (n) (and (fixnum? n) (>= n 0)))) (inspect :~ procedure?) (slots :~ list?))
    (let* ((callback (lambda (x) (+ x 1)))
           (extra (for/collect (n (in-range width))
             (cons (string->symbol (string-append "visible-" (number->string n))) ($constant-slot-spec n))))
           (recipe (make-object supers: (list Service) slots: (append extra slots
             (list (cons 'callback ($constant-slot-spec callback)) (cons 'enabled ($constant-slot-spec #f)))))))
      (reflection-publication recipe callback inspect))))

;; One existing checked pipeline serves ordinary and composed persistent recipes.
;; Sharing specifications never shares receivers, evidence or successful results.
(def (reflection-publication recipe callback inspect)
    (let* ((receivers (list (.o inherit: [recipe] capacity: 2) (.o inherit: [recipe] capacity: 4)))
           (delivered 0)
           (action (checked-total-action
             (lambda (candidate amount)
               (let (fields (inspect candidate))
                 (unless (and (eq? (cdr (assq 'callback fields)) callback)
                              (not (cdr (assq 'enabled fields)))
                              (= (cdr (assq 'total fields)) amount))
                   (error "reflection payload oracle")))
               (set! delivered (1+ delivered)) amount))))
      ;; Names require structural preparation, never eager business evaluation.
      (let* ((expected (.all-slots recipe)) (client (.all-slots recipe)))
        (unless (eq? (.ref/cached recipe 'total (lambda () 'not-forced)) 'not-forced)
          (error "reflection forced a lazy total"))
        (set-car! client 'client-only)
        (unless (equal? (.all-slots recipe) expected) (error "public names changed the cache")))
      ;; The same validated consumers cover shape changes, refusal and retry.
      (let (first (apply + (map-in-order action receivers)))
        (.putslot! recipe 'approval ($constant-slot-spec #f))
        (.putslot! recipe 'tariff ($constant-slot-spec 4))
        (let (second (apply + (map-in-order action receivers)))
          (.putslot! recipe 'tariff ($constant-slot-spec -1))
          (let ((before delivered) (cause (with-catch identity (cut action (car receivers)))))
            (unless (and (TypeError? cause) (= before delivered)) (error "reflection refused consumer")))
          (.removeslot! recipe 'approval)
          (.putslot! recipe 'tariff ($constant-slot-spec 5))
          (let (third (apply + (map-in-order action receivers)))
            (unless (equal? (vector first second third delivered) '#(24 30 36 6))
              (error "reflection revision oracle"))
            (vector first second third delivered))))))

;; Compose owned immutable specifications with a live shared service. The override
;; is deliberately warmed and assigned an instance-only total: neither cache nor
;; assignment belongs to the newly composed recipe. Both storage policies use the
;; SAME refinement/FUN/IO revision/refusal/retry pipeline above.
(def (composition-workflow width compose: (compose .+) policy: (policy 'tree))
  (using ((width :~ (lambda (n) (and (fixnum? n) (>= n 0))))
          (compose :~ procedure?) (policy :~ (one-of tree compact)))
    (def callback (lambda (x) (+ x 1)))
    (def override (make-object
      slots: (prototype-map (for/collect (n (in-range width))
        (cons (string->symbol (string-append "visible-" (number->string n))) ($constant-slot-spec n))) policy: policy)
      defaults: (prototype-map (list (cons 'callback callback) (cons 'enabled #f)) policy: policy)))
    (.put! override 'total -999)
    (.ref/inline override (make-slot-cache 'callback))
    (reflection-publication (compose Service override) callback .alist)))

;; Capture a finite typed catalog once, then compose fresh receivers from its
;; immutable root or an owned public recapture. Descriptor objects remain shared
;; invalidation sources. The existing checked publication pipeline covers module
;; entry, refinement, FUN binding, live revisions, refusal and corrected retry.
(def (catalog-workflow width recapture?: (recapture? #f) policy: (policy 'tree) inspect: (inspect .alist) shared?: (shared? #f))
  (using ((width :~ (lambda (n) (and (fixnum? n) (>= n 0))))
          (recapture? :~ boolean?) (shared? :~ boolean?) (policy :~ (one-of tree compact)) (inspect :~ procedure?))
    (def callback (lambda (x) (+ x 1)))
    (def input (append
      (list (cons 'callback (.new Slot type: (Fun Integer <- Integer) default: callback))
            (cons 'enabled (.new Slot type: Bool constant: #f)))
      (for/collect (n (in-range width))
        (cons (make-symbol "visible-" n) (.new Slot type: Integer constant: n)))))
    (def template (make-object declarations: (prototype-map input policy: policy)))
    ;; Public edits cannot change membership, payload identity or inherited layout.
    (set-car! (car input) 'client-only)
    (def catalog (object-declarations template))
    (set-car! (car catalog) 'client-only)
    ;; The optional diamond splits overlapping catalogs across independent owners;
    ;; final-self values, first-descriptor priority and shared revision edges remain.
    (def shared-entries (and shared? (object-declarations template)))
    (def shared (if shared?
      (.mix (make-object supers: [template] declarations: (prototype-map (take shared-entries 2) policy: policy))
            (make-object supers: [template] declarations: (prototype-map (reverse shared-entries) policy: policy)))
      template))
    (def recipe (if recapture?
      (make-object supers: (if shared? [Service shared] [Service]) declarations:
        (prototype-map (object-declarations shared) policy: policy))
      (.+ Service shared)))
    (reflection-publication recipe callback inspect)))

;; A shared descriptor may invalidate both service branches during its own check.
;; Reader/FUN publication sees the refusal before consumer effects. Repair uses
;; the existing source protocol; a fresh request and checked write then succeed.
(def (admission-workflow)
  (def slot (.new Slot type: Integer default: 7))
  (def armed? #f)
  (def original (.ref slot '.type))
  (.putslot! slot '.type ($constant-slot-spec
    (.cc original '.slot.check (lambda (metadata name candidate)
      (when armed? (.putslot! slot 'hidden ($constant-slot-spec #t)))
      (.call original .slot.check metadata name candidate)))))
  (def base (make-object declarations: (list (cons 'value slot))))
  (def recipe (.mix Service (.mix base) (.mix base)))
  (def receiver (.cc recipe capacity: 2))
  (def delivered 0)
  (def action (checked-total-action (lambda (candidate amount)
    (read-slot candidate 'value)
    (set! delivered (1+ delivered)) amount)))
  (set! armed? #t)
  (def cause (with-catch identity (cut action receiver)))
  (unless (and (and (Error? cause) (equal? (error-message cause) "object changed during declaration reflection")) (= delivered 0)) (error "stale admission escaped"))
  (set! armed? #f)
  (.putslot! slot 'hidden ($constant-slot-spec #f))
  (def first (action receiver))
  (write-slot! receiver 'value 11)
  (def second (action receiver))
  (vector first second (read-slot receiver 'value) delivered))

;; Explicit self overrides cut construction, not validation or business admission.
;; The opaque encoding is the same lawful computation expressed as computed;
;; its unused inherited chain must remain available because bodies are opaque.
;; Both share the complete existing reflection/refinement/FUN revision workflow.
(def (override-workflow depth opaque?: (opaque? #f))
  (using ((depth :~ (lambda (n) (and (fixnum? n) (>= n 0)))) (opaque? :~ boolean?))
    ;; Final-self reads are the same computation in the explicit/opaque encodings.
    (def (base self) (* (.get self capacity) (.get self tariff)))
    (reflection-workflow 0 slots:
      (append
        (list (cons 'total ($thunk-slot-spec (lambda () (error "shadowed body forced")))))
        (for/collect (_ (in-range depth))
          (cons 'total ($computed-slot-spec (lambda (_self next) (+ 100 (next))))))
        (list (cons 'total (if opaque?
                ($computed-slot-spec (lambda (self _next) (base self))) ($self-slot-spec base)))
              (cons 'total ($computed-slot-spec
                (lambda (self next) (+ (next) (.get self fee) (.get self surcharge))))))))))

;; Three explicit runtime entries share standard initialized dependencies. Reader
;; bind keeps service refinement/revisions ahead of the second plugin's C3/lens
;; preparation and report; an original refusal prevents every later consumer.
;; No business module is imported or discovered merely by constructing an action.
(def (entry-workflow width layout: (layout? #f))
  (def service (module-action "clan/poo/benchmarks/workloads/representation-service"
    'clan/poo/benchmarks/workloads/representation-service#service-workflow))
  (def prepare (module-action "clan/poo/benchmarks/workloads/generalized-checkout"
    'clan/poo/benchmarks/workloads/generalized-checkout#prepare-checkout))
  (def report (module-action "clan/poo/benchmarks/workloads/generalized-checkout"
    'clan/poo/benchmarks/workloads/generalized-checkout#report))
  (def checkout (.call fun.Observation. .bind prepare
    (lambda (snapshot) (lambda (_request) (report (list snapshot))))))
  ((.call fun.Observation. .bind
    (lambda (_request) (service (list width layout: layout? reshape?: #t)))
    (lambda (totals) (.call fun.Observation. .map (cut vector totals <>) checkout))) []))

;; The same dynamically selected binding runs through gxi or the shared-core exe.
;; Standard time retains complete entry business/GC work; startup is charged by
;; the parent paired study, including both modules' first initialization.
(def (joint-main (width "64") (access "symbolic"))
  (using (access :~ (cut member <> '("symbolic" "indexed")))
    (finish-entry width access (time (entry-workflow (string->number width) layout: (equal? access "indexed"))))))

;; One receipt boundary is shared by both entries. Whole-process standard Gambit
;; counters include bootstrap/loading GC, unlike the inner business time form.
;; Columns: CPU, runtime wall, GC CPU, GC wall, collections, raw allocation counter.
;; The Gambit allocation counter can be negative; it is diagnostic, not a byte cost.
;; The parent samples the complete startup with its monotonic clock.
(def (finish-entry width access result)
  (displayln "SERVICE-WORKFLOW-OK " width " " access " " result)
  (let (stats (##process-statistics))
    (unless (= (f64vector-length stats) 20) (error "unsupported process statistics layout"))
    (display "MODULE-PROCESS ")
    (write (vector (+ (f64vector-ref stats 0) (f64vector-ref stats 1)) (f64vector-ref stats 2)
      (+ (f64vector-ref stats 3) (f64vector-ref stats 4)) (f64vector-ref stats 5)
      (f64vector-ref stats 6) (f64vector-ref stats 7)))
    (newline) (force-output)))

;; Both ordinary gxi imports and standard exe builds call this SAME entry point.
;; Timing belongs to the host time form: no loader registry, alternate evaluator
;; or build cache is implemented here. A successful marker requires all stages.
(def (main (width "64") (access "symbolic"))
  (using (access :~ (cut member <> '("symbolic" "indexed")))
    (finish-entry width access (time (service-workflow (string->number width) layout: (equal? access "indexed"))))))

;; Rejected symbolic edits preserve one shared service generation and both inline
;; consumers. A corrected symbolic specification edit invalidates descendants once;
;; the same existing checked FUN action revalidates before delivering new totals.
(def (symbolic-edit-workflow)
  (def source (.o capacity: 2 tariff: 3))
  (def recipe (.mix source Service))
  (def receivers (list (.mix recipe) (.mix recipe)))
  (def delivered 0)
  (def action (checked-total-action (lambda (_ amount) (set! delivered (1+ delivered)) amount)))
  (def first (apply + (map-in-order action receivers)))
  (def revisions (map object-revision (cons source receivers)))
  (for* ((bad (list #f 7 "capacity"))
         (edit (list (lambda () (.put! source bad -1))
                     (lambda () (.removeslot! source bad))
                     (lambda () (.removedefault! source bad)))))
    (def cause (with-catch identity edit))
    (unless (contract-violation-error? cause) (error "symbolic edit did not refuse"))
    (unless (equal? revisions (map object-revision (cons source receivers)))
      (error "rejected key changed service generations")))
  (.removeslot! source 'capacity)
  (vector first (apply + (map-in-order action receivers)) delivered))

;; A caller-owned replay spine can be damaged independently of genuine records.
;; Repair reuses ordinary checked replay, never a cached freshness verdict. The
;; same FUN action admits revised/restored values; obsolete reads remain stale.
(def (replay-workflow)
  (def receiver (.cc Service capacity: 2))
  (def delivered 0)
  (def action (checked-total-action (lambda (_ amount) (set! delivered (1+ delivered)) amount)))
  (def first (action receiver))
  (defvalues (_value roots)
    (%call-with-recorded-slot-reads (cut .ref receiver 'total)))
  (def visits 0)
  ;; Keep the same callback so refusals cannot masquerade as successful delivery.
  (def (observe _owner _key) (set! visits (1+ visits)))
  (def initial (begin (replay-slot-reads! roots observe) visits))
  (def cause (begin (set-cdr! roots roots)
    (with-catch identity (lambda () (replay-slot-reads! roots observe)))))
  (unless (and (contract-violation-error? cause) (= visits initial))
    (error "damaged replay roots delivered"))
  (set-cdr! roots [])
  (replay-slot-reads! roots observe)
  ;; Legitimate source edits keep old credentials stale, including ABA values.
  (def (revise capacity)
    (def failure (begin
      (.putslot! receiver 'capacity ($constant-slot-spec capacity))
      (with-catch identity (lambda () (replay-slot-reads! roots observe)))))
    (unless (and (Error? failure) (equal? (error-message failure) "stale slot dependency"))
      (error "obsolete replay roots accepted"))
    (action receiver))
  (let (second (revise 3))
    (vector first second (revise 2) delivered)))

;; Copied catalogs share live descriptor sources, never evaluated receiver caches.
;; A definition hook cannot edit a later declaration while its clone is active.
;; Repair and supported source revision use the same refined FUN consumer.
(def (declaration-source-workflow)
  (def tariff (.new Slot type: Integer constant: 3))
  (def original (.ref tariff '.type))
  (def attack? #t)
  (def defining (.cc original '.slot.define
    (lambda (metadata name target)
      (when attack? (.putslot! tariff 'constant ($constant-slot-spec 99)))
      (.call original .slot.define metadata name target))))
  (def capacity (.cc (.new Slot type: Integer constant: 2) '.type defining))
  (def recipe (make-object supers: [Service]
    declarations: (list (cons 'capacity capacity) (cons 'tariff tariff))))
  (def receivers (list (.cc recipe fee: 1) (.cc recipe fee: 1)))
  (def delivered 0)
  (def action (checked-total-action (lambda (_ amount) (set! delivered (1+ delivered)) amount)))
  (def failure (with-catch identity (cut action (car receivers))))
  (unless (and (Error? failure) (equal? (error-message failure) "object mutation during computation")
               (= (.ref tariff 'constant) 3) (= delivered 0))
    (error "later declaration escaped construction guard"))
  (set! attack? #f)
  (let* ((initial (map-in-order action receivers)))
    (defvalues (_value reads) (%call-with-recorded-slot-reads (cut .ref (car receivers) 'total)))
    (.putslot! tariff 'constant ($constant-slot-spec 4))
    (unless (every (lambda (read) (not (object-read-current? read))) reads)
      (error "old declared service read survived source edit"))
    (vector initial (map-in-order action receivers) delivered)))

;; A resolved type is a source even when its descriptor lives on another branch.
;; One checked FUN consumer survives refusal, repaired preparation and a supported
;; type-definition revision; old reads cannot authorize the rebuilt service.
(def (declaration-type-workflow)
  (def original (.ref (.new Slot type: Integer constant: 3) '.type))
  (def tariff-type (.cc original))
  (def attack? #t)
  (def capacity-type (.cc original '.slot.define
    (lambda (metadata name target)
      (when attack? (.putslot! tariff-type '.slot.define
        ($constant-slot-spec (lambda (_ key receiver)
          (.putslot! receiver key ($constant-slot-spec 99))))))
      (.call original .slot.define metadata name target))))
  (def older (make-object supers: [Service] declarations:
    [(cons 'capacity (.cc (.new Slot type: Integer constant: 2) '.type capacity-type))]))
  (def newer (make-object supers: [Service] declarations:
    [(cons 'tariff (.cc (.new Slot type: Integer constant: 3) '.type tariff-type))]))
  ;; Reverse C3 consumes older first; the later branch's type must already be bound.
  (def receiver (make-object supers: [newer older]))
  (def delivered 0)
  (def action (checked-total-action (lambda (_ amount) (set! delivered (1+ delivered)) amount)))
  (def cause (with-catch identity (cut action receiver)))
  (unless (and (Error? cause) (equal? (error-message cause) "object mutation during computation")
               (= delivered 0) (eq? (.ref tariff-type '.slot.define) (.ref original '.slot.define)))
    (error "later type escaped family preparation"))
  (set! attack? #f)
  (let (first (action receiver))
    (defvalues (_value reads) (%call-with-recorded-slot-reads (cut .ref receiver 'total)))
    (.putslot! tariff-type '.slot.define ($constant-slot-spec
      (lambda (_ key target) (.putslot! target key ($constant-slot-spec 4)))))
    (unless (and (pair? reads) (every (lambda (read) (not (object-read-current? read))) reads))
      (error "old typed service read survived definition edit"))
    (vector first (action receiver) delivered)))

;; Parent snapshots own only their list cells. The refined FUN action retains its
;; access site across checked parent replacement, restored values and stale reads.
;; Both direct and standard generalized setters use the same topology protocol.
(def (topology-workflow)
  (def source (.cc Service capacity: 2))
  (def replacement (.cc Service capacity: 3))
  (def receiver (.mix source))
  (def delivered 0)
  (def action (checked-total-action (lambda (_ amount) (set! delivered (1+ delivered)) amount)))
  (def first (action receiver))
  (def snapshot (object-supers receiver))
  (def parents (list replacement))
  (set-car! snapshot replacement)
  (set-cdr! snapshot snapshot)
  (unless (and (eq? (car (object-supers receiver)) source) (= (action receiver) first))
    (error "parent snapshot changed the service source"))
  (let-values (((_value reads) (%call-with-recorded-slot-reads (cut .ref receiver 'total))))
    (object-supers-set! receiver parents)
    (set-car! parents source)
    (set-cdr! parents parents)
    (unless (and (eq? (car (object-supers receiver)) replacement) (pair? reads)
                 (every (lambda (read) (not (object-read-current? read))) reads))
      (error "parent replacement retained an old source or read"))
    (let (second (action receiver))
      (set! (object-supers receiver) [source])
      (unless (every (lambda (read) (not (object-read-current? read))) reads)
        (error "restored parents revived obsolete reads"))
      (vector first second (action receiver) delivered))))

;; Complete shared-diamond revisions, shape edits, failed admission and retry use
;; both readers through the existing FUN consumer. Each trace owns fresh receivers;
;; the declared backend changes storage, never evaluation, contracts or approval.
(def (value-storage-workflow width storage)
  (parameterize ((slot-value-storage storage))
    (vector (service-workflow width layout: #f reshape?: #t)
            (service-workflow width layout: (eq? storage 'vector) reshape?: #t))))

;; Compose repeated observations through the existing FUN Reader. Container
;; effects belong to its detached inspection. Owner edits go through .put!.
(def (value-store-observation-workflow storage)
  (parameterize ((slot-value-storage storage))
    (def calls 0)
    (def (make-owner) (.o (value (begin (set! calls (1+ calls)) #f))
      (unused (error "unrelated observation forced"))))
    (def site (and (eq? storage 'vector) (make-slot-cache 'value)))
    (def read (if site (cut .ref/inline <> site) (cut .ref <> 'value)))
    (def cause (list 'update-refused))
    (def observe (.call fun.Observation. .bind read
      (lambda (value)
        (lambda (receiver)
          (def table (object-instance receiver))
          (def before (hash-length table))
          (unless (and (not value) (= before 1)) (error "lazy observation oracle"))
          (hash-put! table 'callable identity)
          (let (inserted (hash-length table))
            ;; A failed outer update retains nested callback effects, not its result.
            (unless (eq? cause (with-catch identity
              (lambda () (hash-update! table 'value (lambda (_)
                (hash-put! table 'marker #f) (raise cause))))))
              (error "update refusal changed"))
            (let (refused (hash-length table))
              (unless (and (not (read receiver))
                           (eq? (hash-ref table 'callable) identity)
                           (not (hash-key? (%live-object-instance receiver) 'callable)))
                (error "failed detached update reached the owner"))
              (hash-remove! table 'callable) (hash-remove! table 'marker)
              (hash-update! table 'value (lambda (_) identity))
              (def revision (object-revision receiver))
              (.put! receiver 'value (hash-ref table 'value))
              (unless (> (object-revision receiver) revision)
                (error "owner write kept an obsolete revision"))
              (unless (eq? (read receiver) identity) (error "retry lost exact function"))
              ;; A valid owner edit grows the shape and keeps the exact Function.
              (.put! receiver 'after-retry #f)
              (unless (eq? (read receiver) identity) (error "shape seed lost retry function"))
              (let (copied (hash-copy table))
                (hash-clear! copied)
                (vector before inserted refused (hash-length table) (hash-length copied)))))))))
    (def first (observe (make-owner)))
    (vector first (observe (make-owner)) calls)))

;; Fault injection for the retained inline offset. Keep the receiver revision
;; so the test exercises re-demand from the original prepared storage.
(extern namespace: clan/poo/object/slot-layout write-layout-cell!)
(def (evict-slot-for-test! table (slot : :symbol)) => :void
  (let (l (slot-values-layout table))
    (if l
      (using (l :- %slot-layout)
        (let (index (slot-layout-index l slot))
          (when index
            (write-layout-cell! l index (runtime.slot-ref l 'missing)))))
      (hash-remove! table slot)))
  (void))

;; A FUN Reader recovers deleted warm cells across two dynamic shape changes,
;; refusal/retry and a shared diamond revision. Ordinary demand owns all values;
;; the inline site must publish only the final successful shape and current owner.
(def (value-store-redemand-workflow storage)
  (parameterize ((slot-value-storage storage))
    (let* ((early (string->uninterned-symbol "redemand-first"))
           (later (string->uninterned-symbol "redemand-second"))
           (target (string->uninterned-symbol "redemand-value"))
           (phase 'base) (calls 0) (cause (list 'redemand-refused))
           (base (.o stamp: 1)) (left (.o inherit: [base])) (right (.o inherit: [base])))
      (for-each object->serial-number (list early later target))
      (let* ((owner (make-object supers: [left right] slots:
                      (list (cons target ($self-slot-spec (lambda (self)
                        (set! calls (1+ calls))
                        (case phase
                          ((grow refuse) (.ref self early))
                          ((again) (.ref self later)))
                        (if (eq? phase 'refuse) (raise cause) identity))))
                        (cons 'no-applicable-method ($constant-slot-spec
                          (lambda (_ key) (if (memq key (list early later)) #f
                                            (error "unexpected redemand key"))))))))
             (site (and (eq? storage 'vector) (make-slot-cache target shapes: 2)))
             (read (if site (cut .ref/inline <> site) (cut .ref <> target)))
             (current? (lambda ()
               (if site (slot-cache-hit? site owner (object-revision owner) (%live-object-layout owner))
                 (hash-key? (%live-object-instance owner) target))))
             (action (.call fun.Observation. .bind read
               (lambda (callback)
                 (lambda (receiver)
                   (unless (eq? callback identity) (error "initial callback changed"))
                   (let (table (%live-object-instance receiver))
                     (set! phase 'grow) (evict-slot-for-test! table target)
                     ;; The retained offset cannot deliver the uncomputed marker.
                     ;; Only the existing FUN demand may refill the empty cell.
                     (when site
                       (let (empty (with-catch identity (cut slot-cache-read site)))
                         (unless (and (Error? empty) (equal? (error-message empty) "empty slot cache cell")
                                      (= calls 1))
                           (error "direct read accepted or demanded an evicted cell"))))
                     (unless (and (eq? (read receiver) callback) (current?))
                       (error "evicted site retained an old shape"))
                     (set! phase 'refuse) (evict-slot-for-test! table target)
                     (unless (and (eq? cause (with-catch identity (cut read receiver)))
                                  (not (hash-key? table target)) (hash-key? table early))
                       (error "refusal lost cause or published target"))
                     (set! phase 'retry)
                     (unless (and (eq? (read receiver) callback) (current?))
                       (error "redemand retry did not bind"))
                     (set! phase 'again) (evict-slot-for-test! table target)
                     (unless (and (eq? (read receiver) callback) (current?))
                       (error "second redemand retained an old shape"))
                     table))))))
        (let ((previous (action owner)) (before (object-revision owner)))
          (set! phase 'base) (.put! base 'stamp 2)
          (unless (and (> (object-revision owner) before)
                       (eq? (read owner) identity) (current?)
                       (not (eq? previous (%live-object-instance owner))))
            (error "shared revision retained an old store"))
          (.put! owner target #f)
          (unless (and (not (read owner)) (current?) (= calls 6))
            (error "explicit false assignment lost during redemand"))
          (vector calls #t #t))))))


;; Complete two-service narrowing shares one source and one checked FUN consumer.
;; Preparation is metadata-only and precedes the same refinement in both arms;
;; only the supplied old shape differs. Removal rejects old issued reads/offsets,
;; failed refinement delivers nothing, and recovery seeds current receiver cells.
(def (shape-prune-workflow width reuse?)
  (using (width :~ (lambda (n) (and (fixnum? n) (>= n 2))))
    (def names (for/collect (n (in-range width))
      (string->symbol (string-append "retired-" (number->string n)))))
    (def shared (object<-alist (append (map (lambda (name) (cons name #f)) names)
      (list (cons 'callback identity) (cons 'disabled #f)))))
    (def recipe (.o inherit: [Service shared] tariff: 3 (unused (error "narrowing forced unused"))))
    (def owners (map (lambda (amount) (.o inherit: [recipe] capacity: amount)) '(2 5)))
    (def site (make-slot-cache 'total shapes: 2))
    (def delivered 0)
    (def checked (checked-action ValidService (lambda (owner)
      (def total (.ref/inline owner site))
      (unless (and (eq? (.ref owner 'callback) identity) (not (.ref owner 'disabled)))
        (error "narrowing lost receiver values"))
      (set! delivered (1+ delivered)) total)))
    (def action (.call fun.Observation. .map checked (lambda (owner)
      (%live-object-layout owner previous: (and reuse? (access-cache-layout site))) owner)))
    ;; One owned action performs the same ordered refinement/delivery for each owner.
    (def (visit) (apply + (map action owners)))
    (def first (visit))
    (def old (%live-object-layout (cadr owners)))
    (unless (slot-cache-hit? site (cadr owners) (object-revision (cadr owners)) old)
      (error "narrowing failed to warm its original guard"))
    (defvalues (_ roots) (%call-with-recorded-slot-reads (cut .all-slots (car owners))))
    (for-each (cut .removeslot! shared <>) (take names (quotient width 2)))
    (unless (not (slot-cache-hit? site (cadr owners) (object-revision (cadr owners)) old))
      (error "narrowing retained an old value guard"))
    (def stale (with-catch values (lambda ()
      (replay-slot-reads! roots (lambda (_owner _name) (void))) #f)))
    (unless (and (Error? stale) (equal? (error-message stale) "stale slot dependency"))
      (error "narrowing accepted old structural reads" stale))
    (.putslot! recipe 'tariff ($constant-slot-spec 4))
    (def narrowed (visit))
    (unless (NoApplicableMethod? (with-catch values (cut .ref (car owners) (car names))))
      (error "narrowing retained a removed field"))
    (.putslot! recipe 'tariff ($constant-slot-spec -1))
    (unless (and (TypeError? (with-catch values (cut action (car owners)))) (= delivered 4))
      (error "narrowing ran a refused consumer"))
    (for-each (lambda (name) (.putslot! shared name ($constant-slot-spec #f)))
      (take names (quotient width 2)))
    (.putslot! recipe 'tariff ($constant-slot-spec 5))
    (def recovered (visit))
    (unless (and (eq? (slot-layout-shape old) (slot-layout-shape (%live-object-layout (cadr owners))))
                 (not (eq? old (%live-object-layout (cadr owners)))))
      (error "narrowing reused old cells or failed to restore its descriptor"))
    (unless (and (= first 27) (= narrowed 34) (= recovered 41) (= delivered 6))
      (error "narrowing service oracle"))
    (vector first narrowed recovered delivered)))


;; Module-selected runtime names share the ordinary FUN action and existing site.
;; Refusal must retain warmed values/credentials; a supported edit retires them,
;; and the same action retries against a fresh invocation without caching errors.
(def (symbolic-read-workflow)
  (def source (.o value: 7 disabled: #f)) (def owner (.mix source))
  (def site (make-slot-cache 'value shapes: 2)) (def delivered 0) (def defaults 0)
  (def action (.call fun.Observation. .bind
    (lambda (receiver) (.ref/inline receiver site))
    (lambda (value) (lambda (_) (set! delivered (1+ delivered)) value))))
  (def first (action owner)) (def read #f)
  (call-with-slot-read-observer (lambda (token)
    (when (and (eq? (slot-read-receiver token) owner) (eq? (slot-read-key token) 'value))
      (set! read token)))
    (lambda () (.ref owner 'value)))
  (def revision (object-revision owner)) (def layout (%live-object-layout owner))
  (for (bad (list 17 #f "value" 'value:))
    (unless (contract-violation-error? (with-catch identity (lambda () (.ref owner bad))))
      (error "invalid runtime Slot name did not refuse"))
    (unless (contract-violation-error? (with-catch identity (lambda ()
      (.ref/cached owner bad (lambda () (set! defaults (1+ defaults)) 99)))))
      (error "invalid cached Slot name reached fallback"))
    (unless (and (object-read-current? read) (= revision (object-revision owner))
                 (slot-cache-hit? site owner revision layout))
      (error "refused runtime name changed warmed service")))
  ;; Both cells exist in the same layout. A sibling offset cannot retarget
  ;; the warmed FUN consumer or retire its recorded read.
  (let* ((sibling (slot-layout-index layout 'disabled))
         (refused (with-catch identity
           (cut slot-cache-bind! site owner revision layout sibling))))
    (unless (and sibling (Error? refused)
                 (equal? (error-message refused) "invalid slot cache offset")
                 (object-read-current? read) (= (action owner) 7))
      (error "sibling offset changed warmed service")))
  ;; Composition retains its inherited declaration snapshot; revise this receiver.
  (.put! owner 'value 11)
  (unless (= (.ref source 'value) 7) (error "local override changed its parent"))
  (when (object-read-current? read) (error "supported edit retained old evidence"))
  (def next (action owner))
  (unless (eq? (.ref owner 'disabled) #f) (error "false payload lost"))
  (vector first next delivered defaults))


;; Publish independent finite service snapshots with batch feature revisions.
;; Both policies prepare once before the SAME contract/consumer. Immutable hints
;; carry only directory order; current callbacks/false values belong to each root.
;; A refused revision leaves the last successful site intact and repairs explicitly.
(def (batch-shape-workflow width reuse?)
  (using (width :~ (in-range-inclusive? 2 4096))
    (def names (for/collect (i (in-range width))
      (string->uninterned-symbol (string-append "feature-" (number->string i)))))
    (def fresh (for/collect (i (in-range width))
      (string->uninterned-symbol (string-append "new-feature-" (number->string i)))))
    (for ((name names) (added fresh))
      (object->serial-number name) (object->serial-number added))
    (def delta (max 1 (quotient width 4)))
    (def mixed (append (drop names delta) (take fresh (min width (* 2 delta)))))
    (def site (make-slot-cache 'total shapes: 2)) (def delivered 0)
    (def selected (module-action "clan/poo/benchmarks/workloads/representation-service"
                               'clan/poo/benchmarks/workloads/representation-service#entry-arguments))
    ;; Reuse the official module action as a live finite metadata provider.
    (def (snapshot manifest rate)
      (def current (lambda (value) (+ rate value)))
      (def data (object<-alist (append (list (cons 'callback current) (cons 'disabled #f))
                                      (map (lambda (name) (cons name #f)) (selected (list manifest))))))
      (values (.o inherit: [Service data] capacity: 2 tariff: rate) current))
    (def consume (checked-action ValidService (lambda (owner)
      (def amount (.ref/inline owner site))
      (set! delivered (1+ delivered)) amount)))
    ;; Preparation is timed/charged on both sides, including each failed revision.
    (def (visit owner callback)
      (%live-object-layout owner previous: (and reuse? (access-cache-layout site)))
      (def amount (consume owner))
      (unless (and (eq? (.ref owner 'callback) callback) (not (.ref owner 'disabled)))
        (error "batch shape reused a previous payload")) amount)
    (def total 0) (def first #f) (def last #f)
    (for ((manifest (list names (append names (take fresh delta)) mixed
                         (list (car names) (car fresh)) names))
          (rate (in-range 3 8)))
      (defvalues (owner callback) (snapshot manifest rate))
      (unless first (set! first owner))
      (set! last owner) (set! total (+ total (visit owner callback))))
    (defvalues (denied callback) (snapshot mixed -1))
    (unless (and (TypeError? (with-catch values (lambda () (visit denied callback))))
                 (= delivered 5)
                 (slot-cache-hit? site last (object-revision last) (%live-object-layout last)))
      (error "refused batch revision published a value guard"))
    (.putslot! denied 'tariff ($constant-slot-spec 8))
    (def repaired (lambda (value) (+ 8 value)))
    (.putslot! denied 'callback ($constant-slot-spec repaired))
    (def result (visit denied repaired))
    (unless (and (= (.ref first 'total) 9) (= total 65) (= result 19) (= delivered 6))
      (error "batch revision service oracle"))
    (vector total result delivered)))

;; A standard seed source may enumerate through application code. Construction
;; owns its finite request before that handoff, retaining exact callback/false
;; values. The existing checked Reader then revises, refuses and repairs one owner.
;; Source failures escape to entry-recovery-workflow; effects are not rolled back.
(def (seed-request-workflow
       (source (lambda (_names _rows) (list->hash-table '((seed . #f))))))
  (def names (list 'declared))
  (def callback (lambda (value) (+ value 3)))
  (def rows (list (cons 'callback callback) (cons 'disabled #f)))
  (def initial (source names rows))
  (def cells (make-slot-values names initial rows absent-value))
  (unless (and (eq? (hash-ref cells 'callback #f) callback)
               (eq? (hash-ref cells 'disabled absent-value) #f))
    (error "seed source retargeted its request"))
  (def owner (.o inherit: [Service (object<-alist (hash->list cells))] capacity: 2 tariff: 3))
  (def delivered 0)
  (def action (checked-field-action ValidService 'total
    (lambda (receiver total)
      (set! delivered (1+ delivered))
      (vector total ((.ref receiver 'callback) 4) (.ref receiver 'disabled)))))
  (let (first (action owner))
    (.putslot! owner 'tariff ($constant-slot-spec 4))
    (let (next (action owner))
      (.putslot! owner 'tariff ($constant-slot-spec -1))
      (unless (and (TypeError? (with-catch values (cut action owner))) (= delivered 2))
        (error "refused seed service reached its consumer"))
      (.putslot! owner 'tariff ($constant-slot-spec 5))
      (let (recovered (action owner))
        (vector first next recovered delivered)))))

;; An explicit mutable tariff needs the author's explicit cache invalidation.
;; Application preflight registers a shared dependent after its source was walked.
;; Reuse exactly the engine's state/check/clear functions; only application
;; dependency registration is added. Refusal leaves cells/guards live, not effects
;; rolled back. One explicit retry closes the new graph before checked FUN delivery.
(def (closure-invalidation-workflow)
  (def rate 3)
  (def source (.o inherit: [Service] capacity: 2 (tariff rate)))
  (def left (.mix source)) (def right (.mix source))
  (def late (.o inherit: [Service] capacity: 2 (tariff rate)))
  (def owners (list left right late)) (def family (cons source owners))
  (def delivered 0) (def token #f) (def first #f) (def attached? #f)
  (def action (checked-total-action
    (lambda (_receiver amount) (set! delivered (1+ delivered)) amount) shapes: 2))
  ;; Preserve all ordinary mutation/replay checks; both sibling orders are valid.
  (def (admit owner state)
    (check-object-edit owner state)
    (when (or (eq? owner left) (eq? owner right))
      (if first
        (unless attached? (depend-on-object! late first) (set! attached? #t))
        (set! first owner))))
  (unless (equal? (map action owners) '(9 9 9)) (error "initial tariff service oracle"))
  (call-with-slot-read-observer
    (lambda (read) (when (and (eq? (slot-read-receiver read) left)
                             (eq? (slot-read-key read) 'total)) (set! token read)))
    (cut .ref left 'total))
  (let (before (map object-revision family))
    (set! rate 4)
    (let (refused (with-catch identity (lambda ()
           (invalidate-state! source (object-%state source) admit clear-object-cache!))))
      (unless (and (Error? refused)
                   (equal? (error-message refused) "dependency graph changed during invalidation")
                   (= delivered 3) (equal? before (map object-revision family))
                   (object-read-current? token))
        (error "changed dependency closure published a partial tariff revision")))
    (invalidate-state! source (object-%state source) admit clear-object-cache!)
    (let (after (map action owners))
      (unless (and (equal? after '(11 11 11)) (= delivered 6)
                   (not (object-read-current? token))
                   (equal? (map 1+ before) (map object-revision family)))
        (error "closed dependency retry missed a shared tariff cache"))
      (vector after delivered #t (map object-revision family)))))

(extern namespace: clan/poo/object %live-object-instance)

(extern namespace: clan/poo/object %live-object-layout)

(extern namespace: clan/poo/object/slot-layout access-cache-layout)
