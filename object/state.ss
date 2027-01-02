;;; -*- Gerbil -*-
;;; Mutation ownership and transitive invalidation, independent of slot evaluation.
(import :gerbil/runtime/hash
        :std/iter
        (only-in :std/hash/misc hash-ensure-ref))

(export (rename-out object-state (object-state %object-state))
        object-state::t
        object-state?
        make-object-state
        object-state-revision
        object-state-sealed?
        object-state-sealed?-set!
        object-state-misses
        depend-on-state!
        depend-on-slot-miss!
        invalidate-state!
        prepare-invalidation
        prepare-slot-population
        %object-mutation-epoch)

;; Monotonic fixnum incremented whenever any POO object revision advances.
(def %global-object-mutation-epoch 0)

(def (%object-mutation-epoch) => :fixnum
  %global-object-mutation-epoch)

;; Weak child keys prevent a retained prototype from keeping abandoned instances alive.
(defstruct object-state
  ((revision :- :fixnum)
   (sealed?  :- :boolean)
   dependents
   misses)
  final: #t
  constructor: :init!)
;; Allocate dependency storage lazily; leaf objects need no weak table.
(defmethod {:init! object-state}
  (lambda (self)
    (using (self :- object-state)
      (set! self.revision 0)
      (set! self.sealed? #f)
      (set! self.dependents #f)
      (set! self.misses #f))))
(seal-class! object-state::t)
;; A filtered edge ignores only one direct assignment. Its payload never
;; holds the weak key. A second registration can widen the edge.
(defstruct slot-excluded-edge ((state :- object-state) slot) final: #t)
;; An excluded edge is distinct from an unverified child state such as #f.
(def excluded-edge (cons #f #f))

(def (depend-on-state! (parent :- object-state) child (child-state :- object-state) (excluded-slot #f))
  (unless parent.dependents
    (set! parent.dependents (make-hash-table-eq weak-keys: #t)))
  (let* ((index parent.dependents)
         (prior (and excluded-slot (hash-get index child))))
    (hash-put! index child
      (if (and excluded-slot
               (or (not prior)
                   (and (slot-excluded-edge? prior)
                        (eq? excluded-slot (slot-excluded-edge-slot prior)))))
        (make-slot-excluded-edge child-state excluded-slot)
        child-state))))

;; Whole-object edits still use the ordinary reverse edges. Population starts
;; the same traversal at only the consumers of an observed miss of this slot.
(def (depend-on-slot-miss! (parent :- object-state) (slot : :symbol) child (child-state :- object-state)) => :void
  (unless parent.misses
    (set! parent.misses (make-hash-table-eq)))
  (let (bucket (hash-ensure-ref parent.misses slot
                 (lambda () (make-hash-table-eq weak-keys: #t))))
    (hash-put! bucket child (cons child-state child-state.revision)))
  (void))

(def (prepare-slot-population (state :- object-state) (slot : :symbol) (check : :procedure) (clear : :procedure)) => (Maybe :procedure)
  (let* ((misses state.misses)
         (bucket (and misses (hash-get misses slot))))
    (and bucket
         (let* ((roots
                  (for/fold (roots '()) (([owner . observed] bucket))
                    (let (dependent (car observed))
                      (using (dependent :- object-state)
                        (if (fx= (cdr observed) dependent.revision)
                          (cons (cons owner dependent) roots)
                          roots)))))
                (invalidate! (if (null? roots) void (prepare-invalidation roots check clear))))
           (lambda ()
             (hash-remove! misses slot)
             (invalidate!))))))

;; A scoped visit is also an affected owner, but has not opened its whole row.
(defstruct scoped-visit ((state :- object-state) slot) final: #t)

;; One admitted owner advances once before its existing cache-clear callback.
;; Clear failures keep their original effects; this is not effect rollback.
(def (clear-state! owner (state :- object-state) (clear : :procedure)) => :void
  (set! state.revision (fx+ 1 state.revision))
  (set! %global-object-mutation-epoch (fx+ 1 %global-object-mutation-epoch))
  (set! state.misses #f)
  (clear owner)
  (void))
;; Root preflight precedes strategy selection: it may register a dependency.
;; A still-pristine leaf needs no traversal table or pending-owner spine. Any
;; retained weak table, including an empty one, keeps the complete graph path.
;; Graph checks finish before the first clear; diamonds still commit once each.
(def (invalidate-state! root (state :- object-state) (check : :procedure) (clear : :procedure) (edited-slot #f))
  (check root state)
  (let (deps state.dependents)
    (if (or (not deps) (fx= (hash-length deps) 0))
      (clear-state! root state clear)
      ((prepare-invalidation (list (cons root state))
         (lambda (owner child-state) (unless (eq? owner root) (check owner child-state)))
         clear (and edited-slot (lambda (_) edited-slot)))))))

;; Validate the current affected closure before advancing any revisions.
;; Only the first step of an explicitly scoped direct edit filters edges.
(def (prepare-invalidation (roots : :list) (check : :procedure) (clear : :procedure) (root-slot #f)) => :procedure
  (let ((seen (make-hash-table-eq)) (affected '()))
    (def (admitted-state edge edited-slot)
      (if (slot-excluded-edge? edge)
        (if (eq? edited-slot (slot-excluded-edge-slot edge))
          excluded-edge
          (slot-excluded-edge-state edge))
        edge))
    (def (walk state edited-slot)
      (let (index (object-state-dependents state))
        (when index
          ;; Weak tables already expose key and edge to the visitor.
          (hash-for-each
            (lambda (child edge)
              (let (child-state (admitted-state edge edited-slot))
                (unless (eq? child-state excluded-edge)
                  (visit child child-state #f))))
            index))))
    (def (visit owner state edited-slot)
      (let (prior (hash-get seen owner))
        (cond
         ((not prior)
          (hash-put! seen owner (if edited-slot (make-scoped-visit state edited-slot) state))
          (check owner state)
          (set! affected (cons (cons owner state) affected))
          (walk state edited-slot))
         ((and (not edited-slot) (scoped-visit? prior))
          ;; Another root or a return edge reaches this owner without a
          ;; scope. Expand the whole row, but advance the owner only once.
          (unless (eq? state (scoped-visit-state prior))
            (error "dependency graph changed during invalidation"))
          (hash-put! seen owner state)
          (walk state #f)))))
    (for-each (lambda (root)
                (visit (car root) (cdr root) (and root-slot (root-slot (car root)))))
              roots)
    ;; Late preflight registration may open a previously unvisited edge.
    ;; Every admitted edge must have reached its child without a scope.
    (def checked-slot #f)
    (def (check-edge! child edge)
      (let (child-state (admitted-state edge checked-slot))
        (unless (eq? child-state excluded-edge)
          (let (prepared (hash-get seen child))
            (unless (and prepared (eq? prepared child-state))
              (error "dependency graph changed during invalidation"))))))
    (for-each (lambda (entry)
                (let (index (object-state-dependents (cdr entry)))
                  (when index
                    (set! checked-slot
                      (and root-slot
                           (let (visited (hash-get seen (car entry)))
                             (and (scoped-visit? visited) (scoped-visit-slot visited)))))
                    (hash-for-each check-edge! index))))
              affected)
    (lambda ()
      (for-each (lambda (entry) (clear-state! (car entry) (cdr entry) clear)) affected))))
