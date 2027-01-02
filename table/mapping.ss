;;; Checked key-preserving maps reuse persistent folds and declared Trie traversal.

 ;; Own a finite binding request before metadata or user delegates can run.
;; Copy only the list spine and Pair shells; admitted leaves remain shared.
;; Malformed entries stay unchanged for the ordinary typed admission failure.
(def (capture-table-bindings (entries :- :list))
  (map (lambda (row) (if (pair? row) (cons (car row) (cdr row)) row)) entries))

;; Own only a finite multi-result spine before admitting any root. Backend
;; buffers may be reused by recognizers; persistent roots and opaque leaves keep
;; their exact identities. Existing callers retain validation and publication.
(def (capture-table-roots (roots : :list))
  (map identity roots))

;; Snapshot before descriptor discovery, then retain backend duplicate precedence
;; and complete-result admission. No constructor normalizes Function leaves.
(def (construct-table descriptor (entries : :list) (singleton? :- :boolean))
  (def rows (capture-table-bindings entries))
  (with-table-sources (table-sources descriptor) (lambda ()
    (def binding (Pair (.@ descriptor Key) (.@ descriptor Value)))
    (for-each (lambda (row)
      (unless (element? binding row) (raise-type-error binding row 'table-construction))) rows)
    (require-table descriptor
      (if (and singleton? (.has? descriptor .singleton/key))
        (.call descriptor .singleton/key (caar rows) (cdar rows))
        (.call descriptor .<-list/key rows))))))

;; Consume a finite standard Iterable once into its declared backend key space.
;; Each yielded Pair shell is captured before child recognition; admitted Function
;; leaves are never cooked again. Repeated keys keep the last yielded value.
;; A seed is admitted before any pull, but no intermediate business root escapes.
(def (table-from-iter descriptor sequence (seeds :- :list))
  (def sources (table-sources descriptor))
  (with-table-sources sources (lambda ()
    (for-each (cut require-table descriptor <>) seeds)
    (def registry (table-key-table descriptor (.@ descriptor Value)))
    (def binding (Pair (.@ descriptor Key) (.@ descriptor Value)))
    (with-table-sources (table-sources registry) (lambda ()
      (def updates (for/fold (root (.@ registry .empty)) (entry sequence)
        (using (row (some-value (require-table-entry binding (some entry))) :- :pair)
          (.call registry .acons (car row) (cdr row) root))))
      (require-table registry updates)
      (require-table descriptor
        (if (null? seeds)
          ;; Bulk construction sees unique final bindings, independent of the
          ;; constructor's own list-duplicate precedence or empty-seed refinement.
          (.call descriptor .<-list (.call registry .list<- updates))
          (let* ((before (car seeds))
                 (changes (with-list-builder (emit)
                   (.call registry .for-each (lambda (key value)
                     (def old (map/option identity (.call descriptor .ref/opt before key)))
                     (def next (some value))
                     (unless (table-option=? old next)
                       (emit (make-table-change key old next)))) updates))))
            ;; One ordinary final-state installer handles correlated indexes,
            ;; whole-root refusal and original old-value conflict semantics.
            (.call descriptor .apply-delta before
              (make-table-delta (.@ descriptor Key) (.@ descriptor Value)
                sources (map object-revision sources) changes))))))))))

;; One raw traversal kernel serves recognition and admitted predicate queries.
;; let/cc stops the backend at the first decision without materializing a list.
;; Recognition calls this directly to avoid recursive public-query admission.
(def (table-entry-match descriptor (predicate : :procedure) input (reverse? :- :boolean) (wanted :- :boolean))
  (let/cc return
    ((.ref descriptor (if reverse? '.for-each/reverse '.for-each))
      (lambda (key value)
        (def decision (predicate key value))
        (unless (boolean? decision) (raise-type-error Bool decision))
        (when (eq? decision wanted) (return (some (cons key value))))) input)
    #f))

;; Structural emptiness is also used while constructing temporary Trie nodes or
;; retracting the last grouped bucket. Callers own shape/metadata protection; no
;; business-root admission or empty construction occurs at this private boundary.
(def (table-empty-key? descriptor input) => :boolean
  (def result (if (.has? descriptor .empty/key?)
    (.call descriptor .empty/key? input)
    (not (table-entry-match descriptor true input #f #t))))
  (using (result : :boolean)
    (if result #t #f)))

;; Published emptiness observes a complete admitted source, not the identity of
;; a separately constructed empty root. Preserve backend errors and Boolean results.
(def (empty-table? descriptor input) => :boolean
  (if (with-table-sources (table-sources descriptor) (lambda ()
        (require-table descriptor input)
        (table-empty-key? descriptor input)))
    #t #f))

;; Admit the complete root before any user predicate, even when a prefix decides.
;; The existing origin scope stays active across the short-circuit return.
;; Predicate/backend failures retain their cause; no root or owner is changed.
(def (find-table-entry descriptor predicate input (reverse? :- :boolean) (wanted :- :boolean))
  (with-table-sources (table-sources descriptor) (lambda ()
    (require-table descriptor input)
    (table-entry-match descriptor predicate input reverse? wanted))))

;; Visit the original snapshot once in backend order. Optional callbacks return
;; #f or (some value); required callbacks return Value, including stored false.
;; Only admitted leaves are accepted, never normalized or silently coerced.
(def (map-table-bindings descriptor (transform : :procedure) input (optional? :- :boolean))
  (def sources (table-sources descriptor))
  (with-table-sources sources (lambda ()
    (require-table descriptor input)
    (def changed? #f)
    ;; Snapshot the callback-owned Option shell before recognizing its payload.
    ;; A later callback may reuse/mutate that shell without rewriting prior rows.
    (def (project key value)
      (def response (transform key value))
      (def next (require-table-option (.@ descriptor Value)
        (if optional? (map/option identity response) (some response))))
      (unless (table-option=? (some value) next) (set! changed? #t))
      next)
    ;; The declared specialized traversal retains its original left-to-right
    ;; callbacks. Otherwise capture changed bindings through the standard list
    ;; builder, then let the existing batch installer prepare ALL correlated
    ;; indexes against the final primary root (including unique-value swaps).
    (def result (if (.has? descriptor .map/key/opt)
      (.call descriptor .map/key/opt project input)
      (let (changes (with-list-builder (emit)
        (.call descriptor .for-each (lambda (key value)
          (def next (project key value))
          (unless (table-option=? (some value) next)
            (emit (make-table-change key (some value) next)))) input)))
        (if (null? changes) input
          (.call descriptor .apply-delta input
            (make-table-delta (.@ descriptor Key) (.@ descriptor Value)
              sources (map object-revision sources) changes))))))
    ;; No-op identity does not mean zero work: a specialized backend may already
    ;; have built temporary nodes. Complete custom recognition still runs.
    (require-table descriptor (if changed? result input)))))

;; Capture caller-owned shells before child predicates run; checked Function leaves
;; retain identity. Required and optional projections share this admission boundary.
(def (require-table-entry binding response)
  (require-table-option binding
    (map/option (lambda (row) (if (pair? row) (cons (car row) (cdr row)) row)) response)))

;; Capture one admitted choice and remove its exact old binding through the
;; ordinary optimistic installer. The observation remains private until complete
;; remainder admission; required empty extraction uses the existing Option error.
;; Backend choice/order and persistent-update fidelity remain declared premises.
(def (decons-table descriptor input (required? :- :boolean))
  (def sources (table-sources descriptor))
  (with-table-sources sources (lambda ()
    (require-table descriptor input)
    (def found (require-table-entry (Pair (.@ descriptor Key) (.@ descriptor Value))
      (.call descriptor .choose/opt input)))
    (def observed (if required? (option-ref found) found))
    (def result (if (some? found)
      (using (row (some-value found) :- :pair)
        (require-table descriptor (.call descriptor .apply-delta input
          (make-table-delta (.@ descriptor Key) (.@ descriptor Value) sources
            (map object-revision sources)
            (list (make-table-change (car row) (some (cdr row)) #f)))))) input))
    (values observed result))))

;; A bounded prefix is a selection in the backend's declared visitation order.
;; Standard uint? rejects inexact/negative counts before traversal. Reuse .filter
;; so specialized subtree sharing, final-only admission and indexes stay centralized;
;; never extract repeatedly or admit intermediate remainders. Oversize counts clamp.
(def (select-table-prefix descriptor (count :~ uint? :- :integer) input (prefix? :- :boolean))
  (def remaining count)
  (.call descriptor .filter (lambda (_key _value)
    (def inside? (> remaining 0))
    (when inside? (set! remaining (1- remaining)))
    (eq? inside? prefix?)) input))

;; Convert the complete finite division result to the original two-value API.
;; False denotes a missing nonempty part, never an assumed empty carrier.
(def (table-division-values (roots :- :list))
  (match roots
    ([] (values #f #f))
    ([left] (values left #f))
    ([left right] (values left right))))

;; Admit one original root and every complete nonempty result before exposing
;; either. Generic division reuses partition in visitation order; a declared
;; structural capability retains its backend algorithm. Count fidelity and
;; disjoint/reconstructing partition laws remain explicit backend premises.
(def (divide-table descriptor input)
  (with-table-sources (table-sources descriptor) (lambda ()
    (require-table descriptor input)
    (def count (.call descriptor .count input))
    (using (count :~ uint? :- :integer)
      (cond
        ((zero? count) [])
        ((= count 1) (list input))
        (else
          (def roots
            (if (.has? descriptor .divide/key)
              (let-values (((left right) (.call descriptor .divide/key input))) (list left right))
              (let (remaining (quotient (+ count 1) 2))
                (let-values (((left right) (.call descriptor .partition
                  (lambda (_key _row)
                    (def keep? (> remaining 0))
                    (set! remaining (1- remaining)) keep?) input))) (list left right)))))
          ;; Complete recognition precedes the progress check and any result.
          (for-each (cut require-table descriptor <>) roots)
          (def sizes (map (cut .call descriptor .count <>) roots))
          (unless (and (andmap (lambda (size) (and (uint? size) (< 0 size count))) sizes)
                       (= (apply + sizes) count))
            (error "invalid table division progress"))
          roots))))))

;; Reserve a target logical key using its declared backend equality. Every old
;; affected owner is removed before warm reservations, permitting final-state swaps.
(def (claim-table-entry owners seen (row :- :pair) key)
  (def previous (.call owners .ref/opt seen (car row)))
  (when (some? previous)
    (raise (make-table-index-conflict 'primary (car row) (some-value previous) key)))
  (.call owners .acons (car row) key seen))

;; Explicit entry projection can change both child Types without claiming an
;; inverse. One shared boundary admits input, Option/Pair responses and the final
;; target. The target's key registry, not host equal?, decides collisions.
(def (map-table-into source target (transform : :procedure) input (optional? :- :boolean))
  (with-table-sources (list source target) (lambda ()
    (with-table-sources (append (table-sources source) (table-sources target)) (lambda ()
      (require-table source input)
      (def owners (table-key-table target (.@ source Key)))
      (with-table-sources (table-sources owners) (lambda ()
        (def seen (.@ owners .empty))
        (def binding (Pair (.@ target Key) (.@ target Value)))
        (def rows (with-list-builder (emit)
          (.call source .for-each (lambda (key value)
            (def response (transform key value))
            ;; Copy callback-owned shells BEFORE child recognition. A child
            ;; predicate may mutate the original response, never this decision.
            (def next (require-table-entry binding (if optional? response (some response))))
            (when (some? next)
              (using (output (some-value next) :- :pair)
                (set! seen (claim-table-entry owners seen output key))
                (emit output)))) input)))
        ;; Construct only the complete target. Empty and partial target roots
        ;; need not satisfy a business refinement or final unique index family.
        (require-table target (.call target .<-list rows)))))))))

;; Merge both original snapshots, never newly staged bindings. Callback options
;; are fresh shells; neither mutating an input Option nor reusing an output shell
;; may rewrite another decision or an optimistic old-value expectation.
(def (merge-table-bindings descriptor (choose : :procedure) left right)
  (def sources (table-sources descriptor))
  (with-table-sources sources (lambda ()
    (require-table descriptor left)
    (require-table descriptor right)
    ;; Backend callbacks must describe actual admitted keys and optional values.
    ;; The specialized traversal's visitation order remains its own contract.
    (def (project key a b)
      ;; Snapshot both backend shells before any recognizer can reuse them.
      (def l (map/option identity a)) (def r (map/option identity b))
      (require-table-key descriptor key)
      (require-table-option (.@ descriptor Value) l)
      (require-table-option (.@ descriptor Value) r)
      (require-table-option (.@ descriptor Value)
        (map/option identity (choose key l r))))
    (def result (if (.has? descriptor .merge/key/opt)
      (.call descriptor .merge/key/opt project left right)
      (let (changes (with-list-builder (emit)
        ;; Preserve generic left order, then visit only right-exclusive keys.
        ;; Capture changes before any index writes so unique swaps are legal.
        (def (visit key a b)
          (def next (project key a b))
          (unless (table-option=? a next) (emit (make-table-change key a next))))
        (.call descriptor .for-each (lambda (key value)
          (visit key (some value) (.call descriptor .ref/opt right key))) left)
        (.call descriptor .for-each (lambda (key value)
          (unless (.call descriptor .key? left key) (visit key #f (some value)))) right)))
        (if (null? changes) left
          (.call descriptor .apply-delta left
            (make-table-delta (.@ descriptor Key) (.@ descriptor Value)
              sources (map object-revision sources) changes))))))
    (require-table descriptor result))))

;; A read relation must not require an unrelated empty output to be admitted.
;; Both roots precede shared-identity shortcuts. Reuse declared RBTree/Trie
;; algorithms with one strict value decision; generic domains use existing folds.
(def (equal-table-bindings? descriptor left right) => :boolean
  (if (with-table-sources (table-sources descriptor) (lambda ()
        (require-table descriptor left)
        (require-table descriptor right)
        ;; Each leaf decision is checked, even if a later comparison would be false.
        (def (same? a b) => :boolean
          (def result (.call (.@ descriptor Value) .=? a b))
          (using (result : :boolean)
            (if result #t #f)))
        (def result
          (if (.has? descriptor .=?/key)
            (.call descriptor .=?/key same? left right)
            (and (.call descriptor .every (lambda (key value)
                (def found (.call descriptor .ref/opt right key))
                (and found (same? value (some-value found)))) left)
              (.call descriptor .every (lambda (key _) (.call descriptor .key? left key)) right))))
        (using (result : :boolean)
          (if result #t #f))))
    #t #f))

;; Select from one admitted snapshot. Shared validation surrounds declared
;; structural capabilities; generic tables stage only removals, then reuse their
;; final-state delta installer. No empty seed or partial indexed root is required.
(def (select-table descriptor (predicate : :procedure) input (split? :- :boolean))
  (def sources (table-sources descriptor))
  (with-table-sources sources (lambda ()
    (require-table descriptor input)
    ;; Every backend observes the same strict Bool boundary and exact failure.
    (def (classify key value) => :boolean
      (def selected? (predicate key value))
      (using (selected? : :boolean)
        (if selected? #t #f)))
    ;; Each side starts at the original root; unchanged selections retain it.
    ;; All decisions precede installation, and no predicate is replayed.
    (def (generic)
      (def removals (.call descriptor .foldl (lambda (key value sides)
        (using (sides :- :pair)
          (def selected? (classify key value))
          (if selected?
            (if split? (cons (car sides)
              (cons (make-table-change key (some value) #f) (cdr sides))) sides)
            (cons (cons (make-table-change key (some value) #f) (car sides)) (cdr sides))))) (cons [] []) input))
      ;; Capture ordered deletions using the existing optimistic delta format.
      (def (install (changes :- :list))
        (if (null? changes) input
          (.call descriptor .apply-delta input
            (make-table-delta (.@ descriptor Key) (.@ descriptor Value)
              sources (map object-revision sources) (reverse changes)))))
      (using (removals :- :pair)
        (def yes (install (car removals)))
        (cons yes (and split? (install (cdr removals))))))
    (def roots (cond
      ((and split? (.has? descriptor .partition/key))
        (let-values (((yes no) (.call descriptor .partition/key classify input))) (cons yes no)))
      ((and (not split?) (.has? descriptor .filter/key))
        (cons (.call descriptor .filter/key classify input) #f))
      (else (generic))))
    (using (roots :- :pair)
      (require-table descriptor (car roots))
      (when split? (require-table descriptor (cdr roots)))
      roots))))


;; Immutable, protocol-owned snapshots retain both logical-key registries. No
;; state constructor or cache accessor is exported, and no prior-state chain is kept.
(defstruct table-projection-state (owner (sources :- :list) (versions :- :list) source target ledger owners) final: #t)

;; Incremental optional entry projection: .ap scans once, .unap observes the source,
;; .get observes the target, and .apply-delta returns a new state atomically. Stable
;; pure callbacks and persistent carriers are premises; explicit origins invalidate
;; all states when projection metadata changes. multiple?: #t accepts a finite
;; proper list of entries per row; duplicate logical output keys always refuse,
;; even within one row. No inverse projection is inferred.
(def (table-projection source target (transform : :procedure)
       (origins : :list := []) multiple?: (multiple? : :boolean := #f))
  ;; Snapshot explicit origins before any descriptor getter is forced.
  (def captured (map identity origins))
  (with-table-sources (append (list source target) captured) (lambda ()
    (def binding (Pair (.@ target Key) (.@ target Value)))
    (def ledger (table-key-table source (List binding)))
    (def owners (table-key-table target (.@ source Key)))
    (def touched (table-key-table source Unit))
    (def sources (delete-duplicates/hash
      (append (table-sources source) (table-sources target) captured
        (table-sources ledger) (table-sources owners) (table-sources touched))
      table: (make-hash-table-eq) from-end?: #t))
    (with-table-sources sources (lambda ()
      (def versions (map object-revision sources))
      (def owner (list source target transform))
      ;; Check stamps before callbacks; hold every inherited delta origin during
      ;; preparation. Failed attempts cannot publish roots, caches or new stamps.
      (def (guard (dependencies :- :list) (action :- :procedure))
        (with-table-sources dependencies action sources versions "stale table projection"))
      ;; State ownership is independent of backend carrier identity and lineage.
      (def (check state)
        (unless (and (table-projection-state? state)
                     (eq? owner (table-projection-state-owner state)))
          (error "incompatible table projection state"))
        (using (state :- table-projection-state)
          (unless (equal? state.versions
                         (map object-revision state.sources))
            (error "stale table projection state"))))
      ;; One shared read boundary covers the source, target and inherited origins.
      (def (observe state (access :- :procedure))
        (check state)
        (using (state :- table-projection-state)
          (guard state.sources (lambda () (check state) (access state)))))
      ;; Share one finite entry protocol between optional and multivalued modes.
      ;; Copy ALL caller-owned list/pair shells before any child recognizer runs;
      ;; recognition retains admitted Function leaves instead of normalizing again.
      (def (entries key value)
        (def response (transform key value))
        (if multiple?
          (using (response : :list)
            (def rows (map (lambda (row) (if (pair? row) (cons (car row) (cdr row)) row)) response))
            (for-each (lambda (row) (require-table-option binding (some row))) rows)
            rows)
          (let (next (require-table-entry binding response))
            (if (some? next) (list (some-value next)) []))))
      ;; Cold preparation visits the original source once. Only the complete row
      ;; list reaches target construction; no refined empty/prefix is required.
      (def (initialize input)
        (guard sources (lambda ()
          (require-table source input)
          (def cache (.@ ledger .empty)) (def seen (.@ owners .empty))
          (def rows (with-list-builder (emit)
            (.call source .for-each (lambda (key value)
              (def next (entries key value))
              (for-each (lambda (row)
                (set! seen (claim-table-entry owners seen row key))
                (emit row)) next)
              (unless (null? next) (set! cache (.call ledger .acons key next cache)))) input)))
          (def result (require-table target (.call target .<-list rows)))
          (make-table-projection-state owner sources versions input result cache seen))))
      ;; Admit ALL source conflicts and the complete source before projection.
      ;; Coalesce by source equality, preserving first-touch order; project only
      ;; final present values, once per touched key, never deleted/intermediate rows.
      ;; The optional standard continuation receives the admitted successor and
      ;; the EXACT delta just installed, with no diff scan or retained history.
      ;; values delivers two results; the default keeps ordinary state-only use.
      (def (update state delta (receive : :procedure := (lambda (next _delta) next)))
        (check state)
        (unless (table-delta? delta) (error "table delta required"))
        (using ((state :- table-projection-state) (delta :- table-delta))
          (def dependencies (delete-duplicates/hash
            (append sources state.sources delta.sources)
            table: (make-hash-table-eq) from-end?: #t))
          (guard dependencies (lambda ()
            (check state)
            (def next-source (require-table source
              (.call source .apply-delta state.source delta)))
            (def keys (table-distinct-keys touched
              (map table-change-key delta.changes)))
            (def cache state.ledger)
            (def seen state.owners)
            ;; Retract every affected old owner before any new claim. Target edits
            ;; are private ordinary deltas; indexes inspect only the final root.
            (def removals (with-list-builder (emit)
              (for-each (lambda (key)
                ;; Eviction may recycle the provider's Option shell. Retain the
                ;; already owned cached row list before any backend call.
                (def old (map/option identity (.call ledger .ref/opt cache key)))
                (when (some? old)
                  (begin
                    (set! cache (.call ledger .remove cache key))
                    (for-each (lambda (row)
                      (using (row :- :pair)
                        (set! seen (.call owners .remove seen (car row)))
                        (emit (make-table-change (car row) (some (cdr row)) #f))))
                      (some-value old))))) keys)))
            (def additions (with-list-builder (emit)
              (for-each (lambda (key)
                (def final (.call source .ref/opt next-source key))
                (when (some? final)
                  (let (next (entries key (some-value final)))
                    (for-each (lambda (row)
                      (using (row :- :pair)
                        (set! seen (claim-table-entry owners seen row key))
                        (emit (make-table-change (car row) #f (some (cdr row)))))) next)
                    (unless (null? next) (set! cache (.call ledger .acons key next cache)))))) keys)))
            (def output-delta (make-table-delta (.@ target Key) (.@ target Value) dependencies
              (map object-revision dependencies) (append removals additions)))
            (def result (require-table target
              (.call target .apply-delta state.target output-delta)))
            (def next (make-table-projection-state owner dependencies (map object-revision dependencies)
              next-source result cache seen))
            (receive next output-delta)))))
      (.cc Wrapper. Domain: source Value: target .sources: sources
        .ap: initialize .unap: (cut observe <> table-projection-state-source)
        .get: (cut observe <> table-projection-state-target) .apply-delta: update))))))

;; One private pair owns both immutable view caches, never a predecessor chain.
(defstruct %table-projection-chain (owner upstream downstream) final: #t)

;; Compose table views by delivering the upstream's exact output delta to
;; the downstream. Descriptor identity at the middle is intentional: representation
;; changes require an explicit view. Existing views own admission, origins, logical
;; equality and collision refusal; this layer neither diffs nor wraps their leaves.
(def (table-projection-compose upstream downstream)
  (with-table-sources (list upstream downstream) (lambda ()
    (def source (.@ upstream Domain))
    (def middle (.@ upstream Value))
    (def target (.@ downstream Value))
    (def binary? (.has? upstream .apply-deltas))
    (when (eq? binary? (.has? upstream .apply-delta))
      (error "one projection revision protocol required"))
    (unless (eq? middle (.@ downstream Domain)) (error "incompatible projection composition"))
    (def sources (delete-duplicates/hash
      (append (list upstream downstream source) (table-sources middle)
        (table-sources target) (.@ upstream .sources) (.@ downstream .sources))
      table: (make-hash-table-eq) from-end?: #t))
    (with-table-sources sources (lambda ()
      (def versions (map object-revision sources))
      (def owner (list upstream downstream))
      ;; Hold both declarations across callbacks; a change requires fresh caches.
      (def (guard (action :- :procedure))
        (with-table-sources sources action sources versions "stale projection composition"))
      ;; Both subordinate observations must succeed before exposing either endpoint.
      ;; Their existing guards also admit inherited delta origins, including no-ops.
      (def (observe state (receive :- :procedure))
        (guard (lambda ()
          (unless (and (%table-projection-chain? state)
                       (eq? owner (%table-projection-chain-owner state)))
            (error "incompatible projection composition state"))
          (using (state :- %table-projection-chain)
            (receive (.call upstream .unap state.upstream)
                     (.call downstream .get state.downstream))))))
      ;; Initialize each cache once; the middle root is already fully admitted.
      (def (initialize input)
        (guard (lambda ()
          (def first (.call upstream .ap input))
          (def second (.call downstream .ap (.call upstream .get first)))
          (make-%table-projection-chain owner first second))))
      ;; Immutable successors remain private until BOTH installs succeed. Failure
      ;; preserves the caller's old state; effects inside callbacks are not undone.
      (def (update state (receive : :procedure) (revise :- :procedure))
        (observe state (lambda (_source _target)
          (using (state :- %table-projection-chain)
            (revise state.upstream
              (lambda (first middle-delta)
                (.call downstream .apply-delta state.downstream middle-delta
                  (lambda (second output-delta)
                    (receive (make-%table-projection-chain owner first second) output-delta)))))))))
      (def composed (.cc Wrapper. Domain: source Value: target .sources: sources
        .ap: initialize
        .unap: (lambda (state) (observe state (lambda (input _output) input)))
        .get: (lambda (state) (observe state (lambda (_input output) output)))))
      ;; Keep the upstream's declared arity through nested composition. Standard
      ;; cut forwards both requests to ONE joint admission, never two unary steps.
      (if binary?
        (.cc composed .apply-deltas: (lambda (state left right (receive (lambda (next _delta) next)))
          (update state receive (cut .call upstream .apply-deltas <> left right <>))))
        (.cc composed .apply-delta: (lambda (state delta (receive (lambda (next _delta) next)))
          (update state receive (cut .call upstream .apply-delta <> delta <>))))))))))

;; A lookup join keeps independent immutable source heads and the existing
;; projection state. No mutable ambient right-hand context is shared by branches.
(defstruct %table-lookup-join (owner indexed right projection (sources :- :list) (versions :- :list)) final: #t)

;; Maintain an explicit many-to-one foreign-key lookup. Existing grouped indexes
;; find right-side dependents; a typed Sum distinguishes absence from stored false.
;; Existing table-projection owns output claims, key swaps, final admission and
;; exact delta delivery. classify/project are stable pure callbacks with origins.
(def (table-lookup-join left right target (classify : :procedure) (project : :procedure)
       (origins : :list := []))
  ;; Snapshot explicit origins before any descriptor getter is forced.
  (def captured (map identity origins))
  (with-table-sources (append (list left right target) captured) (lambda ()
    (def primary (table-key-table left (.@ left Value)))
    (def groups (table-key-table right primary))
    (def indexed-type (table-indexes primary
      (list (.o name: 'lookup table: groups unique?: #f project: classify))))
    (def presence (Sum present: (.@ right Value) missing: Unit))
    (def row-type (Pair (.@ left Value) presence))
    (def joined (table-key-table left row-type))
    (def touched (table-key-table left Unit))
    (def dependencies (delete-duplicates/hash
      (append (table-sources left) (table-sources right) (table-sources target)
        (table-sources joined) (table-sources touched) (.@ indexed-type .sources)
        (list indexed-type presence row-type) captured)
      table: (make-hash-table-eq) from-end?: #t))
    ;; Convert only the private presence tag to a fresh public Option shell.
    ;; Child Functions remain the already admitted leaves in both directions.
    (def projection (table-projection joined target
      (lambda (key row)
        (def found (cdr row))
        (project key (car row) (and (eq? (.@ found tag) 'present) (some (.@ found value))))) dependencies))
    (def sources (cons projection dependencies))
    (with-table-sources sources (lambda ()
      (def versions (map object-revision sources))
      (def owner (list left right target classify project))
      ;; Protect the complete preparation/delivery scope and captured metadata.
      (def (guard (live :- :list) (action :- :procedure))
        (with-table-sources live action sources versions "stale table lookup join"))
      ;; Historical source origins are retained even by zero-edit successors.
      (def (observe state (action :- :procedure))
        (unless (and (%table-lookup-join? state) (eq? owner (%table-lookup-join-owner state)))
          (error "incompatible table lookup join"))
        (using (state :- %table-lookup-join)
          (guard state.sources (lambda ()
            (unless (equal? state.versions
              (map object-revision state.sources)) (error "stale table lookup join state"))
            (action)))))
      ;; Read the declared foreign key without coercing it or cooking payloads.
      (def (enrich key row context)
        (def foreign (classify key row))
        (require-table-key right foreign)
        (def found (.call right .ref/opt context foreign))
        (cons row (if (some? found) (.call presence make 'present (some-value found))
                    (.call presence make 'missing (void)))))
      ;; Capture the caller's Pair before recognizers can mutate its shell.
      ;; Both complete sources precede any indexing or user projection callback.
      (def (initialize (input : :pair))
        (def l (car input)) (def r (cdr input))
        (guard sources (lambda ()
          (require-table left l) (require-table right r)
          (def indexed (.call indexed-type .wrap l))
          (def rows (.call primary .foldl
            (lambda (key row rows) (cons (cons key (enrich key row r)) rows)) [] l))
          (def state (.call projection .ap (.call joined .<-list (reverse rows))))
          (make-%table-lookup-join owner indexed r state sources versions))))
      ;; The index admission continuation stages the right source after complete
      ;; left admission but before any classification. Each source delta installs
      ;; once. All caches remain private if either source or projection refuses.
      (def (update state delta-left delta-right (receive : :procedure := (lambda (next _delta) next)))
        (unless (and (table-delta? delta-left) (table-delta? delta-right)) (error "table deltas required"))
        (using ((delta-left :- table-delta) (delta-right :- table-delta))
          (observe state (lambda ()
            (using (state :- %table-lookup-join)
              (def live (delete-duplicates/hash
                (append state.sources delta-left.sources
                  delta-right.sources) table: (make-hash-table-eq) from-end?: #t))
              (guard live (lambda ()
                (def next-right #f)
                (def indexed (.call indexed-type .apply-delta state.indexed delta-left
                  (lambda (next-left)
                    (require-table left next-left)
                    (set! next-right (require-table right
                      (.call right .apply-delta state.right delta-right))))))
                (def next-left (.call indexed-type .unwrap indexed))
                (def seen (.@ touched .empty))
                ;; One backend-owned key registry coalesces left edits and both
                ;; old/final dependency buckets, including deletion and migration.
                (def keys (with-list-builder (emit)
                  ;; This callback is local to one immutable revision attempt.
                  (def (visit key)
                    (unless (.call touched .key? seen key)
                      (set! seen (.call touched .acons key (void) seen)) (emit key)))
                  (for-each (lambda (change)
                    (using (change :- table-change) (visit change.key))) delta-left.changes)
                  (for-each (lambda (change)
                    (using (change :- table-change)
                      (for-each (lambda (snapshot)
                        (def bucket (.call indexed-type .index-ref/opt snapshot 'lookup change.key))
                        (when (some? bucket) (.call primary .for-each (lambda (key _row) (visit key)) (some-value bucket))))
                        (list state.indexed indexed)))) delta-right.changes)))
                (def before (.call projection .unap state.projection))
                (def edits (map (lambda (key)
                  (def old (map/option identity (.call joined .ref/opt before key)))
                  (def row (.call primary .ref/opt next-left key))
                  (make-table-change key old (map/option (lambda (row) (enrich key row next-right)) row))) keys))
                (def delta (make-table-delta (.@ joined Key) row-type live (map object-revision live) edits))
                (.call projection .apply-delta state.projection delta
                  (lambda (next output)
                    (receive (make-%table-lookup-join owner indexed next-right next live
                      (map object-revision live)) output))))))))))
      (.cc Wrapper. Domain: (Pair left right) Value: target .sources: sources .ap: initialize
        .unap: (lambda (state) (observe state (lambda ()
          (using (state :- %table-lookup-join)
            (cons (.call indexed-type .unwrap state.indexed) state.right)))))
        .get: (lambda (state) (observe state (lambda ()
          (using (state :- %table-lookup-join) (.call projection .get state.projection)))))
        .apply-deltas: update))))))

;; Immutable grouped source heads and the existing projection own one revision.
(defstruct %table-group-join (owner left right projection (sources :- :list) (versions :- :list)) final: #t)

;; Expand finite matching groups into distinct (left-key . right-key) rows.
;; groups supplies group-key equality; pairs supplies pair-key equality through
;; its declared Pair Key and .key-table capability. Pure classification and faithful
;; component equality are premises. Existing projection owns all output collisions.
(def (table-group-join left right target groups pairs
       (classify-left : :procedure) (classify-right : :procedure) (project : :procedure)
       (origins : :list := []) multiple?: (multiple? : :boolean := #f))
  ;; Snapshot explicit origins before any descriptor getter is forced.
  (def captured (map identity origins))
  (with-table-sources (append (list left right target groups pairs) captured) (lambda ()
    (def pair-key (.@ pairs Key))
    (unless (and (.has? pair-key left) (.has? pair-key right)
                 (eq? (.@ pair-key left) (.@ left Key)) (eq? (.@ pair-key right) (.@ right Key)))
      (error "join requires declared component Pair keys"))
    (def ltype (table-key-table left (.@ left Value)))
    (def rtype (table-key-table right (.@ right Value)))
    ;; Explicit multiplicity follows indexes and projections; ordinary list-valued
    ;; group keys still denote one group. Both indexes share membership admission.
    (def cl (if multiple? classify-left (lambda (key row) (list (classify-left key row)))))
    (def cr (if multiple? classify-right (lambda (key row) (list (classify-right key row)))))
    (def li (table-indexes ltype (list (.o name: 'group unique?: #f
      table: (table-key-table groups ltype) multiple?: #t project: cl))))
    (def ri (table-indexes rtype (list (.o name: 'group unique?: #f
      table: (table-key-table groups rtype) multiple?: #t project: cr))))
    (def row-type (Pair (.@ left Value) (.@ right Value)))
    (def joined (table-key-table pairs row-type))
    (def touched (table-key-table pairs Unit))
    (def memberships (table-key-table groups Unit))
    (def dependencies (delete-duplicates/hash
      (append (append-map table-sources (list left right target groups pairs joined touched memberships))
        (.@ li .sources) (.@ ri .sources) (list li ri pair-key row-type) captured)
      table: (make-hash-table-eq) from-end?: #t))
    (def projection (table-projection joined target
      (lambda (key row) (project (car key) (car row) (cdr key) (cdr row))) dependencies))
    (def sources (cons projection dependencies))
    (with-table-sources sources (lambda ()
      (def versions (map object-revision sources))
      (def owner (list left right target groups pairs))
      ;; Hold descriptor and inherited origin stamps throughout one preparation.
      (def (guard (live :- :list) (action :- :procedure))
        (with-table-sources live action sources versions "stale table group join"))
      ;; Reject foreign or stale states before any classification or consumer.
      (def (observe state (action :- :procedure))
        (unless (and (%table-group-join? state) (eq? owner (%table-group-join-owner state)))
          (error "incompatible table group join"))
        (using (state :- %table-group-join)
          (guard state.sources (lambda ()
            (unless (equal? state.versions
              (map object-revision state.sources)) (error "stale table group join state"))
            (action)))))
      ;; Enumerate one row's matching bucket, retaining admitted Function leaves.
      (def (matches index snapshot (classify :- :procedure) key row (visit :- :procedure))
        (for-each (lambda (group)
          (def bucket (.call index .index-ref/opt snapshot 'group group))
          (when (some? bucket) (visit (some-value bucket))))
          (require-table-index-keys memberships (classify key row) 'table-group-join)))
      ;; Admit both complete roots before constructing either grouped index.
      (def (initialize (input : :pair))
        (def l (car input)) (def r (cdr input))
        (guard sources (lambda ()
          (require-table left l) (require-table right r)
          (def il (.call li .wrap l)) (def ir (.call ri .wrap r))
          (def seen (and multiple? (.@ touched .empty)))
          (def rows (with-list-builder (emit)
            (.call ltype .for-each (lambda (lk lv)
              (matches ri ir cl lk lv (lambda (bucket)
                (.call rtype .for-each (lambda (rk rv)
                  (def key (cons lk rk))
                  ;; Multiple common groups still own just one joined row.
                  (unless (and multiple? (.call touched .key? seen key))
                    (when multiple? (set! seen (.call touched .acons key (void) seen)))
                    (emit (cons key (cons lv rv))))) bucket)))) l)))
          (def projected (.call projection .ap (.call joined .<-list rows)))
          (make-%table-group-join owner il ir projected sources versions))))
      ;; Stage both source installers once, before either index classifier.
      ;; Enumerate old AND final buckets for edited rows on both sides. Pair-key
      ;; equality coalesces their overlap; no unchanged group is reprojected.
      (def (update state dl dr (receive : :procedure := (lambda (next _delta) next)))
        (unless (and (table-delta? dl) (table-delta? dr)) (error "table deltas required"))
        (using ((dl :- table-delta) (dr :- table-delta))
          (observe state (lambda ()
            (using (state :- %table-group-join)
              (def live (delete-duplicates/hash
                (append state.sources dl.sources dr.sources)
                table: (make-hash-table-eq) from-end?: #t))
              (guard live (lambda ()
                (def old-l state.left) (def old-r state.right)
                (def ir #f)
                (def il (.call li .apply-delta old-l dl (lambda (l)
                  (require-table left l)
                  (set! ir (.call ri .apply-delta old-r dr (cut require-table right <>))))))
                (def l (.call li .unwrap il)) (def r (.call ri .unwrap ir))
                (def seen (.@ touched .empty))
                (def keys (with-list-builder (emit)
                  ;; One local registry unifies both edited-endpoint inventories.
                  (def (visit lk rk)
                    (def key (cons lk rk))
                    (unless (.call touched .key? seen key)
                      (set! seen (.call touched .acons key (void) seen)) (emit key)))
                  (for-each (lambda (snapshots)
                    (using (snapshots :- :pair)
                      (def sl (car snapshots)) (def sr (cdr snapshots))
                      (for-each (lambda (change)
                        (using (change :- table-change)
                          (def lk change.key)
                          (def lv (.call ltype .ref/opt (.call li .unwrap sl) lk))
                          (when (some? lv)
                            (matches ri sr cl lk (some-value lv) (lambda (bucket)
                              (.call rtype .for-each (lambda (rk _rv) (visit lk rk)) bucket)))))) dl.changes)
                      (for-each (lambda (change)
                        (using (change :- table-change)
                          (def rk change.key)
                          (def rv (.call rtype .ref/opt (.call ri .unwrap sr) rk))
                          (when (some? rv)
                            (matches li sl cr rk (some-value rv) (lambda (bucket)
                              (.call ltype .for-each (lambda (lk _lv) (visit lk rk)) bucket)))))) dr.changes)))
                    (list (cons old-l old-r) (cons il ir)))))
                (def before (.call projection .unap state.projection))
                (def edits (map (lambda (key)
                  (using (key :- :pair)
                    (def final #f)
                    ;; Bind the leaf once: group/right queries may recycle the left
                    ;; reader's Option. Pattern capture adds no shell or wrapper.
                    (match (.call ltype .ref/opt l (car key))
                      ((some left-row)
                        (matches ri ir cl (car key) left-row (lambda (bucket)
                          ;; Absence from a later group cannot erase an earlier match.
                          (unless (some? final)
                            (set! final (map/option (lambda (right-row) (cons left-row right-row))
                              (.call rtype .ref/opt bucket (cdr key))))))))
                      (else (void)))
                    (make-table-change key (map/option identity (.call joined .ref/opt before key)) final))) keys))
                (def delta (make-table-delta pair-key row-type live (map object-revision live) edits))
                (.call projection .apply-delta state.projection delta
                  (lambda (next output)
                    (receive (make-%table-group-join owner il ir next live (map object-revision live)) output))))))))))
      (.cc Wrapper. Domain: (Pair left right) Value: target .sources: sources .ap: initialize
        .unap: (lambda (state) (observe state (lambda ()
          (using (state :- %table-group-join)
            (cons (.call li .unwrap state.left) (.call ri .unwrap state.right))))))
        .get: (lambda (state) (observe state (lambda ()
          (using (state :- %table-group-join) (.call projection .get state.projection)))))
        .apply-deltas: update))))))

;; One immutable binary view owns both admitted source roots and their result.
(defstruct %table-combination (owner (sources :- :list) (versions :- :list) (inputs :- :list) target) final: #t)

;; Incremental key-preserving heterogeneous merge. A resolver receives admitted
;; optional left/right payloads and returns an admitted target Option. Both roots
;; install before any resolution; absent/absent never invents a union-domain key.
(def (table-combination left right target (choose : :procedure) (origins : :list := []))
  ;; Snapshot explicit origins before any descriptor getter is forced.
  (def captured (map identity origins))
  (with-table-sources (append (list left right target) captured) (lambda ()
    (unless (and (eq? (.@ left Key) (.@ right Key)) (eq? (.@ left Key) (.@ target Key)))
      (error "incompatible table combination keys"))
    (def sources (append (append-map table-sources (list left right target)) captured))
    (with-table-sources sources (lambda ()
      (make-table-combination left right target left right target choose require-table sources "table combination"))))))

;; Share one finite binary revision engine between value tables and Unit-valued
;; sets. Callers supply their existing admission boundary; no leaves are wrapped.
(def (make-table-combination left right target lt rt tt (choose :- :procedure) (admit :- :procedure)
       (dependencies :- :list) (label :- :string))
  (def domain (Pair left right))
  (def touched (table-key-table tt Unit))
  (def sources (delete-duplicates/hash
    (append (list domain) (table-sources touched) dependencies)
    table: (make-hash-table-eq) from-end?: #t))
  (def versions (map object-revision sources))
  (def owner (list left right target choose))
  ;; All callbacks see protected live metadata, including inherited origins.
  (def (guard (dependencies :- :list) (action :- :procedure))
    (with-table-sources dependencies (lambda ()
      (unless (equal? versions (map object-revision sources))
        (error (string-append "stale " label)))
      (action))))
  ;; Private provenance and historical stamps are checked before any work.
  (def (observe state (action :- :procedure))
    (unless (and (%table-combination? state) (eq? owner (%table-combination-owner state)))
      (error (string-append "incompatible " label " state")))
    (using (state :- %table-combination)
      (guard state.sources (lambda ()
        (unless (equal? state.versions
                       (map object-revision state.sources))
          (error (string-append "stale " label " state")))
        (action)))))
  ;; Copy backend-owned Option shells before another lookup can reuse one.
  ;; Unit and Function keys are admitted already, never normalized again.
  (def (selected a b key)
    (def l (map/option identity (.call lt .ref/opt a key)))
    (def r (map/option identity (.call rt .ref/opt b key)))
    (if (or l r)
      (let* ((response (choose key l r))
             ;; Capture the caller-owned Option shell before child recognition.
             (captured (map/option identity response)))
        (require-table-option (.@ tt Value) captured)
        captured)
      #f))
  ;; The only ownership object is allocated after every complete root passes.
  (def (snapshot (inputs :- :pair) output (dependencies :- :list)) => %table-combination
    (make-%table-combination owner dependencies (map object-revision dependencies) inputs output))
  ;; Reuse the target key-space registry to deduplicate candidates by its
  ;; declared equality. Only final selected elements enter a refined target.
  (def (initialize (input : :pair))
    (def inputs (cons (car input) (cdr input)))
    (guard sources (lambda ()
      (admit left (car inputs)) (admit right (cdr inputs))
      (def keys (.@ touched .empty))
      ;; This backend fold inserts keys only; Unit leaves retain identity.
      (def (collect key _row) (set! keys (.call touched .acons key (void) keys)))
      (.call lt .for-each collect (car inputs))
      (.call rt .for-each collect (cdr inputs))
      (def rows (.call touched .foldr (lambda (key _row rows)
        (def value (selected (car inputs) (cdr inputs) key))
        (if (some? value) (cons (cons key (some-value value)) rows) rows)) [] keys))
      (snapshot inputs (admit target (.call tt .<-list rows)) sources))))
  ;; Both ordered source installations finish before result preparation.
  ;; Coalescing the two edit streams bounds target membership work by their
  ;; distinct keys; unchanged result memberships emit no target writes.
  (def (update state delta-left delta-right (receive : :procedure := (lambda (next _delta) next)))
    (unless (and (table-delta? delta-left) (table-delta? delta-right))
      (error "two table deltas required"))
    (using ((delta-left :- table-delta) (delta-right :- table-delta))
      (observe state (lambda ()
        (using (state :- %table-combination)
          (def dependencies (delete-duplicates/hash
            (append state.sources delta-left.sources
              delta-right.sources) table: (make-hash-table-eq) from-end?: #t))
          (guard dependencies (lambda ()
            (require-table-delta lt delta-left) (require-table-delta rt delta-right)
            (using (input state.inputs :- :pair)
              (def a (.call lt .apply-delta (car input) delta-left))
              (def b (.call rt .apply-delta (cdr input) delta-right))
              (admit left a) (admit right b)
              (def keys (.@ touched .empty))
              (def edits (with-list-builder (emit)
                (for-each (lambda (change)
                  (using (change :- table-change)
                    (def key change.key)
                    (unless (.call touched .key? keys key)
                      (set! keys (.call touched .acons key (void) keys))
                      (let ((before (map/option identity (.call tt .ref/opt state.target key)))
                            (after (selected a b key)))
                        (unless (table-option=? before after)
                          (emit (make-table-change key before after)))))))
                  (append delta-left.changes delta-right.changes))))
              (def delta (make-table-delta (.@ tt Key) (.@ tt Value) dependencies
                (map object-revision dependencies) edits))
              (def output (admit target (.call tt .apply-delta state.target delta)))
              (receive (snapshot (cons a b) output dependencies) delta)))))))))
  (.cc Wrapper. Domain: domain Value: target .sources: sources
    .ap: initialize
    .unap: (lambda (state) (observe state (lambda ()
      (using (state :- %table-combination)
        (using (inputs state.inputs :- :pair)
          (cons (car inputs) (cdr inputs)))))))
    .get: (lambda (state) (observe state (lambda ()
      (using (state :- %table-combination) state.target))))
    .apply-deltas: update)
)
