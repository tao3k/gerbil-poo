;;; -*- Gerbil -*-
;;; Finite recursive Type graphs; scalar samplers are supplied by the caller.
(import :std/error
        :std/iter
        (only-in :std/list/list map-in-order delete-duplicates/hash)
        (only-in ../mop/prototype Type validate)
        ../object
        (only-in ../support/base require-value)
        (only-in ../type List. Tuple. Pair. Union. Or. Maybe. OrFalse. Sum. StructRecord. StructSum. struct-field-spec-type struct-variant-spec-tag struct-variant-spec-record)
        (only-in ./property/generator with-sources with-generation-check boolean-result))

(export generator-sources
        compile-graph
        graph-nodes
        graph-sources
        graph-costs
        graph-stamps
        graph-sources-current?
        node-descriptor
        node-kind
        node-children
        node-sampler
        node-branches
        generation-refusal?
        generation-refusal-kind
        refuse-generation)

;; Controlled resource refusal is distinct from a property exception or false result.
(deferror-class GenerationRefusal () generation-refusal?)
;; Inspect the precise exhausted resource without parsing an error message.
(def (generation-refusal-kind cause) (car (Error-irritants cause)))
;; All controlled limits carry the original operation/resource tag.
(def (refuse-generation (kind : :symbol)) (raise (GenerationRefusal "generation limit" irritants: [kind])))
;; Graph nodes contain stable integer edges; no recursive value is used as a hash key.
(defstruct node (descriptor (kind :- :symbol) (children :- :list) sampler (branches :- :list)) final: #t)
;; Graph discovery captures every descriptor and explicit sampler dependency.
(defstruct graph ((nodes :- :vector) (sources :- :list) (costs :- :vector) (stamps :- :list)) final: #t)

;; Discovery and evaluation share the same epoch and opaque-sampler admission.
;; Callers prepare the sampler spine once; checking never rebuilds a node list.
;; Every present hook uses the core Boolean contract before the next participant.
(def (graph-sources-current? (stamps : :list) (samplers : :list)) => :boolean
  ;; Keep epoch reads pure and separate from observer actions. Recheck after
  ;; each true reply, so a revised participant cannot reach the next hook.
  (def (epochs-current?)
    (every (lambda (entry) (= (cdr entry) (object-revision (car entry)))) stamps))
  (if (and (epochs-current?)
        (every (lambda (sampler)
          (or (not (.has? sampler .current?))
            (and (boolean-result (.call sampler .current?) "source observer must return a boolean")
                 (epochs-current?)))) samplers))
    #t #f))

;; One preparation boundary owns the constructor's declaration binding. Retarget
;; through a fresh constructor, never by inheriting a different Type's parser/tree.
;; Mandatory identities cannot be removed by replacing application dependencies.
(def (generator-sources sampler (retain! void) (expected #f)) => :pair
  (retain! sampler)
  ;; Register a returned identity inside its checked action, before returning
  ;; observers can revise a previously unseen Type. Later reads share the ledger.
  (def (source name)
    (with-sources []
      (def value (.ref sampler name))
      (retain! value)
      value))
  (def descriptor (source 'descriptor))
  (when (and expected (not (eq? descriptor expected))) (error "sampler descriptor mismatch"))
  (def bound (source 'bound-descriptor))
  (unless (eq? descriptor bound)
    (error "sampler descriptor binding changed; construct a new sampler"))
  ;; Own the complete dependency spine and all first epochs BEFORE the returning
  ;; observer. No new wrapping or source registry is retained on the sampler.
  (def captured (with-sources []
    (def dependencies (.get sampler sources))
    (unless (list? dependencies) (error "finite sampler sources required"))
    (def owned (list-copy dependencies))
    (for-each retain! owned)
    owned))
  (cons sampler (cons descriptor captured)))

;; Validate bounded configuration before allocating a graph or dynamic-program table.
;; These caps bound protocol bookkeeping, not arbitrary callback execution or bytes.
(def (check-limits depth nodes descriptors search)
  (let (refuse (lambda () (error "invalid recursive generation limits" depth nodes descriptors search)))
    (require-value depth (in-range-inclusive? 0 64) refuse)
    (require-value nodes (in-range-inclusive? 0 65536) refuse)
    (require-value descriptors (in-range-inclusive? 1 1024) refuse)
    (require-value search (in-range-inclusive? 1 1048576) refuse)))
;; Classify standard carrier constructors; explicit .generator overrides remain
;; opaque leaves with declared callback dependencies. Container semantics are reused.
(def (describe descriptor (scalar :- :procedure) (capture! :- :procedure) (discover :- :procedure)
               (declare-children :- :procedure) (own-directory :- :procedure))
  (validate Type descriptor)
  (def ancestors (compute-precedence-list! descriptor))
  ;; Explicit finite-empty samplers must not poison an otherwise viable Union.
  (def (as-leaf)
    (def sampler (scalar descriptor))
    ;; Admit the returned sampler through the SAME constructor/source boundary
    ;; as bridges and products, before optional metadata or later factories.
    (generator-sources sampler capture! descriptor)
    (values (if (and (.has? sampler .inhabited?) (not (.get sampler .inhabited?))) 'empty 'leaf) [] sampler #f))
  ;; One edge-discovery action owns quota, source admission and first observation.
  ;; Metadata callbacks cannot run ahead of the captured earlier child epochs.
  (def (carrier kind children)
    (values kind (declare-children children) #f #f))
  ;; Fixed named edges use the same quota/observation action as Sum branches.
  ;; Capture each returned Type before another computed field can revise it.
  (def (fields kind names)
    (values kind (map-in-order (lambda (name)
      (discover (lambda () (.ref descriptor name)))) names) #f #f))
  (cond
    ((.has? descriptor .generator) (as-leaf))
    ((memq List. ancestors) (fields 'list '(type)))
    ((memq Tuple. ancestors) (carrier 'tuple (.get descriptor type-list)))
    ((memq Pair. ancestors) (fields 'pair '(left right)))
    ((memq Sum. ancestors)
     ;; Own the effective directory epoch before reading any tag or payload Type.
     ;; Duplicate child Types remain distinct branches; their labels are not IDs.
     (def directory (with-sources []
       (def returned (.get descriptor variants))
       (unless (object? returned) (error "Sum variant directory required"))
       (capture! returned)
       returned))
     ;; Own returned labels before the post-observation source check can edit
     ;; their spine. Payload Types remain dynamic and use the same edge gate.
     (def owned (with-sources []
       (own-directory (.get descriptor variant-names) "distinct finite Sum tags required"
         (lambda (names) (and (every symbol? names)
           (= (length names) (length (delete-duplicates/hash names table: (make-hash-table-eq)))))))))
     (values 'sum (map-in-order (lambda (tag) (discover (lambda () (.ref directory tag)))) owned) #f owned))
    ;; Both protocols share a finite alternative membership grammar. Runtime
    ;; selection/normalization still belongs to the original descriptor.
    ((or (memq Union. ancestors) (memq Or. ancestors))
     (carrier 'union (.get descriptor types)))
    ((memq StructRecord. ancestors)
     (carrier 'struct-record (map struct-field-spec-type (.get descriptor field-specs))))
    ((memq StructSum. ancestors)
     (def specs (.get descriptor variant-specs))
     (def tags (map struct-variant-spec-tag specs))
     (def recs (map struct-variant-spec-record specs))
     (values 'struct-sum (declare-children recs) #f tags))
    ((memq Maybe. ancestors) (fields 'maybe '(type)))
    ((memq OrFalse. ancestors) (fields 'or-false '(type)))
    (else (as-leaf))))

;; Refuse cycles containing only transparent alternatives. A supported recursive
;; cycle must cross a concrete List/Tuple/Pair or tagged Sum carrier, so finite values make
;; structural progress. This is guarded finite-data generation, not arbitrary knots.
(def (check-guarded (nodes :- :vector))
  (using (colors (make-vector (vector-length nodes) 'white) :- :vector)
    ;; Standard finite graph DFS visits each transparent edge once; graph admission
    ;; already bounds both vertices and edges before this local traversal starts.
    (def (visit (index :- :fixnum))
      (case (vector-ref colors index)
        ((gray) (refuse-generation 'unguarded))
        ((white)
         (vector-set! colors index 'gray)
         (using (n (vector-ref nodes index) :- node)
           (when (memq n.kind '(union maybe or-false))
             (for-each visit n.children)))
         (vector-set! colors index 'black))))
    (for-each visit (iota (vector-length nodes)))))

;; Saturated minimum node costs at each unfolding depth. Every edge reads the
;; preceding row, so SCCs need no unsafe host fixed point. #f means no finite
;; inhabitant at this depth; nodes+1 means inhabited but over the configured quota.
(def (cost-table (nodes :- :vector) (depth :- :fixnum) (budget :- :fixnum)) => :vector
  (using (table (make-vector (+ depth 1)) :- :vector)
    (def cap (+ budget 1))
    (def width (vector-length nodes))
    (vector-set! table 0 (make-vector width #f))
    (for (level (in-range 1 (+ depth 1)))
      (using ((previous (vector-ref table (- level 1)) :- :vector)
              (row (make-vector width #f) :- :vector))
        (for (index (in-range width))
          (using (n (vector-ref nodes index) :- node)
            (def costs (map (cut vector-ref previous <>) n.children))
            (vector-set! row index
              (case n.kind
                ((leaf list maybe or-false) 1)
                ((tuple pair struct-record) (and (every identity costs) (min cap (+ 1 (apply + costs)))))
                ((union sum struct-sum) (let (known (filter identity costs)) (and (pair? known) (min cap (+ 1 (apply min known))))))
                (else #f)))))
        (vector-set! table level row)))
    table))

;; Discover shared/cyclic descriptors by object identity, charging one unit per
;; visited edge occurrence plus the root. Callbacks and descriptor slots must stay
;; stable during compilation; the resulting sampler checks these captured stamps.
(def (compile-graph root depth budget descriptor-budget search (scalar : :procedure))
  (check-limits depth budget descriptor-budget search)
  (let ()
  (def indices (make-hash-table-eq))
  (def rows (make-vector descriptor-budget #f))
  (def types (make-vector descriptor-budget #f))
  (def count 0)
  (def remaining descriptor-budget)
  (def sources [])
  (def stamps [])
  (def samplers [])
  (def observed (make-hash-table-eq))
  ;; One ledger captures each discovered identity once. A later edge or factory
  ;; cannot refresh an epoch already owned by this preparation.
  (def (capture! source)
    (unless (hash-key? observed source)
      (hash-put! observed source #t)
      (set! sources (cons source sources))
      (set! stamps (cons (cons source (object-revision source)) stamps))))
  ;; Reuse the same immutable stamps at runtime. The temporary checker protects
  ;; nested checked work inside a factory, but is never retained on the graph.
  (def (check!)
    (unless (graph-sources-current? stamps samplers)
      (refuse-generation 'stale)))
  ;; Reserve an identity before reading children, closing shared edges without
  ;; unfolding their Types recursively or invoking recursive .element? methods.
  (def (intern descriptor)
    (when (zero? remaining) (refuse-generation 'descriptors))
    (set! remaining (- remaining 1))
    (or (hash-get indices descriptor)
      (let (index count)
        (capture! descriptor)
        (set! count (+ count 1))
        (vector-set! types index descriptor)
        (hash-put! indices descriptor index)
        index)))
  ;; Reserve edge fuel before reading metadata, then capture its Type before
  ;; another edge callback. Intern still charges repeated/shared occurrences.
  (def (discover read)
    (when (zero? remaining) (refuse-generation 'descriptors))
    (intern (with-sources [] (read))))
  ;; One finite-directory boundary admits shape, semantic grammar and complete
  ;; occurrence width before copying. Sum labels and known Type rows share it.
  (def (own-directory row message (valid? (lambda (_) #t)))
    (unless (and (list? row) (valid? row)) (error message))
    (when (> (length row) remaining) (refuse-generation 'descriptors))
    (list-copy row))
  ;; Capture all known epochs before any inherited child checks. Registration
  ;; spends no extra fuel; intern still charges every shared occurrence.
  (def (declare-children children)
    (def owned (own-directory children "proper descriptor child list required"))
    (for-each capture! owned)
    (map-in-order (lambda (child) (discover (lambda () child))) owned))
  (intern root)
  (with-generation-check check!
  (let loop ((index 0))
    (when (< index count)
      (let (type (vector-ref types index))
        (let-values (((kind children sampler tags) (with-sources [] (describe type scalar capture! discover declare-children own-directory))))
          (vector-set! rows index (make-node type kind children sampler
            (if (memq kind '(union sum struct-sum)) (map cons (or tags (make-list (length children) #f)) children) [])))
          (when sampler (set! samplers (cons sampler samplers)))
          (check!)))
      (loop (+ index 1))))
  (let (nodes (subvector rows 0 count))
    (check-guarded nodes)
    (make-graph nodes sources (cost-table nodes depth budget) stamps)))))
