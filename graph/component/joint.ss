;;; Atomic replacement of shared approval metadata and all endpoint heads.
(import (only-in :gerbil/runtime/thread with-lock) (only-in :std/list/list delete-duplicates/hash foldl)
        ../../object ../../mop/prototype ../../mop/lens-laws ../feedback
        (prefix-in ./revision revision.) (prefix-in ../construction cache.))

(export publication current head approval stage stage-at stage-with approve check-approved install! install-sequence! submit!)
;; A private immutable bundle is the ONLY authoritative read/installation unit.
(defstruct %snapshot ((heads :- :list) (approvals :- :list)) final: #t)
;; Callbacks are fixed for the owner's lifetime; all prepare/approve work stays
;; outside the short lock. Mutable metadata must appear in explicit guards.
(defstruct %publication
  ((snapshot :- %snapshot) lock (build :- :procedure) (admit :- :procedure)
   (joint :- :procedure) (guards :- :list))
  final: #t)
;; A request captures one old bundle, policy replacements and endpoint fragments.
(defstruct %request
  ((owner :- %publication) (expected :- %snapshot) (approvals :- :list)
   (revisions :- :list) (guards :- :list) builder)
  final: #t)
;; Only this module constructs a receipt AFTER complete local and joint approval.
;; The exact request retains owner, old/proposed metadata guards and expected head.
(defstruct %approved ((request :- %request) candidate) final: #t)
;; Validate ordered keyed contributions before any constructor or publication.
(def (bindings! entries)
  (unless (and (list? entries) (andmap (lambda (entry) (and (pair? entry) (symbol? (car entry)))) entries)
      (= (length entries) (length (delete-duplicates/hash (map car entries)))))
    (error "distinct named joint publication bindings required")) entries)
;; Resolve only declared bindings; an unknown policy/endpoint never defaults.
(def (lookup (entries :- :list) key)
  (def entry (assq key entries))
  (unless entry (error "unknown joint publication binding" key)) (cdr entry))
;; Read one immutable bundle so several projections cannot mix publication rounds.
(def (current (owner : %publication))
  (with-lock owner.lock (lambda () owner.snapshot)))
;; Inspect a selected graph in an already captured consistent bundle.
(def (head (snapshot : %snapshot) key) (lookup snapshot.heads key))
;; Approval values are Gerbil POO objects, immutable for the bundle's lifetime.
(def (approval (snapshot : %snapshot) key) (lookup snapshot.approvals key))
;; Capture all registered old/proposed Gerbil approval revisions and explicit
;; extra metadata guards. Hidden callback dependencies remain caller premises.
(def (guards-for (approvals :- :list) (guards :- :list))
  (append guards (map (lambda (entry)
    (lens-check (.lens) [(cdr entry)] sources: [(cdr entry)])) approvals)))
;; Initial bundle requires successful per-endpoint AND cross-endpoint approval.
;; build selects an existing whole-group builder; admit observes the proposed
;; bundle's policy lookup, key, old graph and complete candidate graph.
(def (publication heads approvals (build : :procedure) (admit : :procedure) (joint : :procedure) guards: (guards : :list := [])) => %publication
  (bindings! heads) (bindings! approvals)
  (unless (and (pair? heads) (andmap (lambda (entry) (graph-cache? (cdr entry))) heads)
      (andmap (lambda (entry) (object? (cdr entry))) approvals)) (error "joint graphs and approval objects required"))
  (def snapshot (make-%snapshot heads approvals))
  (with-lens-checks (guards-for approvals guards) (lambda ()
    (unless (and (andmap (lambda (entry) (eq? (admit (cut approval snapshot <>) (car entry) #f (cdr entry)) #t)) heads)
                 (eq? (joint #f snapshot) #t)) (error "initial joint publication refused"))))
  (make-%publication snapshot (make-mutex 'joint-publication) build admit joint guards))
;; Stage immutable REPLACEMENTS, never mutate installed policy objects in place.
;; All endpoints participate: omitted revisions are empty edits, reusing clean
;; construction receipts but still obtaining current approval under proposed policy.
(def (stage (owner : %publication) policies revisions guards: (guards : :list := []) builder: (builder (.cc cache.Builder.))) => %request
  (stage-at owner (current owner) policies revisions guards: guards builder: builder))
;; Bind preparation to an EXPLICIT bundle. Reject stale captures before inspecting
;; edits; preparation computed against an old head must not silently target a new one.
(def (stage-at (owner : %publication) expected policies revisions guards: (guards : :list := []) builder: (builder (.cc cache.Builder.))) => %request
  (unless (eq? expected (current owner)) (error "stale joint publication during staging"))
  (bindings! policies) (bindings! revisions)
  (using (expected :- %snapshot)
    (for-each (lambda (entry)
      (lookup expected.approvals (car entry))
      (unless (object? (cdr entry)) (error "native approval replacement required"))) policies)
    (for-each (lambda (entry) (lookup expected.heads (car entry))) revisions)
    (def proposed (map (lambda (entry) (or (assq (car entry) policies) entry)) expected.approvals))
    (make-%request owner expected proposed revisions
      (guards-for (append expected.approvals proposed) (append owner.guards guards)) builder)))
;; Compute both contribution streams from ONE current bundle, then validate that
;; same expected bundle again. Standard call-with-values preserves the two streams;
;; prepare is pure/locally total in production. No automatic retry or rebase occurs.
(def (stage-with (owner : %publication) (prepare : :procedure) guards: (guards : :list := []) builder: (builder (.cc cache.Builder.)))
  (def expected (current owner))
  (call-with-values (lambda () (prepare expected))
    (lambda (policies revisions) (stage-at owner expected policies revisions guards: guards builder: builder))))
;; Close every endpoint using its exact old graph and PROPOSED approval values.
;; Then check joint consistency and return a PRIVATE receipt, without installation.
;; Failure returns #f plus the error; no denied candidate becomes a retry cache.
;; Side effects outside this protocol are not rolled back; production callbacks
;; are pure/locally total. install! independently revalidates this receipt later.
(def (approve (owner : %publication) request)
  (try
    (unless (and (%request? request) (eq? owner (%request-owner request))) (error "foreign joint request"))
    (using (request :- %request)
      (def expected request.expected)
      (unless (eq? (current owner) expected) (error "stale joint publication snapshot"))
      (def candidate
        (with-lens-checks request.guards (lambda ()
          (def policies request.approvals)
          (def heads (map (lambda (entry)
            (def key (car entry))
            (def edits (assq key request.revisions))
            (cons key ((revision.revision-action (cdr entry) (if edits (cdr edits) [])
              ((%publication-build owner) key)
              (lambda (old next) ((%publication-admit owner) (cut lookup policies <>) key old next))
              guards: request.guards builder: request.builder) (cdr entry))))
            (%snapshot-heads expected)))
          (def next (make-%snapshot heads policies))
          (unless (eq? ((%publication-joint owner) expected next) #t) (error "joint endpoint consistency refused"))
          next)))
      (values (make-%approved request candidate) #f))
    (catch (failure) (values #f failure))))
;; Reuse the owner's short critical section for both observation and installation.
;; The action receives the private candidate only after owner/head/guard checks;
;; callers cannot refresh a receipt or run an arbitrary callback inside the lock.
(def (with-approved (owner :- %publication) receipt (action :- :procedure))
  (unless (and (%approved? receipt)
    (eq? owner (%request-owner (%approved-request receipt)))) (error "foreign joint approval receipt"))
  (using (receipt :- %approved)
    (using (request receipt.request :- %request)
      (with-lock owner.lock (lambda ()
        (with-lens-checks request.guards (lambda ()
          (unless (eq? owner.snapshot request.expected)
            (error "stale joint publication at installation"))
          (action receipt.candidate))))))))
;; Check prepared recovery without writing or repeating construction/approval.
;; Success is a point-in-time observation, not a reservation: install! must still
;; recheck the receipt after rejoining. Refusal returns the actual current bundle.
(def (check-approved (owner : %publication) receipt)
  (try
    (values (with-approved owner receipt (lambda (_) owner.snapshot)) #f)
    (catch (failure) (values (current owner) failure))))
;; Install only a private approved receipt after the SAME owner/head/guard check.
;; Approval receipts are not refreshable: metadata drift requires fresh staging.
(def (install! (owner : %publication) receipt)
  (try
    (values (with-approved owner receipt (lambda (candidate)
      (set! owner.snapshot candidate) candidate)) #f)
    (catch (failure) (values (current owner) failure))))
;; Install in explicit input order and retain EVERY (snapshot . failure) outcome.
;; Standard foldl sequences attempts, including after a refusal; no implicit retry,
;; reapproval, rollback or transaction across the entire sequence is introduced.
;; Each install! still owns its short lock, so other publishers may interleave.
(def (install-sequence! (owner : %publication) receipts)
  (unless (list? receipts) (error "proper joint approval receipt sequence required"))
  (reverse (foldl (lambda (receipt outcomes)
    (call-with-values (lambda () (install! owner receipt))
      (lambda (snapshot failure) (cons (cons snapshot failure) outcomes)))) [] receipts)))
;; Standard composition retains the original one-call failure/current contract.
;; Explicit two-phase callers can schedule approval and installation independently
;; without access to constructors for trusted receipts or candidate internals.
(def (submit! (owner : %publication) request)
  (call-with-values (lambda () (approve owner request))
    (lambda (receipt failure)
      (if failure (values (current owner) failure) (install! owner receipt)))))
