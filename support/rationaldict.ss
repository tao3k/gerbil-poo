;;; Persistent rational-key dictionary backed by Gerbil v0.19.1's parametric RBTreeOf.

(import :std/interface
        :std/iter
        :std/struct/rbtree
        (only-in ./base number-comparer))

(export RationalDictOf RationalDictOf::template RationalDictOf::instance?
        rationaldict rationaldict::t make-rationaldict rationaldict?
        rationaldict-tree empty-rationaldict rationaldict-empty?
        rationaldict-ref rationaldict-put rationaldict-remove
        rationaldict-has-key? rationaldict-keys rationaldict-values
        list->rationaldict rationaldict->list rationaldict-fold rationaldict-foldr rationaldict=?
        rationaldict-min-key rationaldict-max-key rationaldict-iter)

(extern namespace: std/struct/rbtree RBTreeOf::template-root Tree-left Tree-right Tree-key Tree-value +empty+)

(deftemplate {V} RationalDictOf
  (struct ()
    ((tree :- (RBTreeOf :real V)))
    transparent: #t final: #t))

(definstance rationaldict (RationalDictOf :t))

(defstruct rationaldict-from-iterator ((stack :- :list) from) final: #t)
(def (push-rbtree-ge node from (stack :- :list)) => :list
  (let loop ((node node) (stack stack))
    (if (eq? node +empty+)
      stack
      (if (< (Tree-key node) from)
        (loop (Tree-right node) stack)
        (loop (Tree-left node) (cons node stack))))))
(implement Iterator rationaldict-from-iterator
  (next! (lambda (self)
    (using (self :- rationaldict-from-iterator)
      (let (stack self.stack)
        (if (null? stack)
          #!eof
          (let (node (car stack))
            (set! self.stack (push-rbtree-ge (Tree-right node) self.from (cdr stack)))
            (cons (Tree-key node) (Tree-value node)))))))))
(seal-class! rationaldict-from-iterator::t)
(implement Iterable RationalDictOf::template
  (iter (lambda (self)
          (using (self :- RationalDictOf::template)
            (iter self.tree)))))

;; Standard RBTree requires a fixnum comparison result, even for rational/bignum
;; keys. Reuse the existing three-way numeric comparer instead of subtraction.
(def empty-rationaldict (rationaldict (rationaldict::tree number-comparer)))
(def absent (gensym 'absent))

(def {V} (rationaldict-empty? (dict : (RationalDictOf V))) => :boolean
  (rbtree-empty? dict.tree))
(def {V} (rationaldict-ref (dict : (RationalDictOf V)) (key : :real)
                           (default : :procedure := (cut error "rationaldict-ref: missing key" dict key)))
  (def value (rbtree-ref dict.tree key absent))
  (if (eq? value absent) (default) value))
(def {V} (rationaldict-put (dict : (RationalDictOf V)) (key : :real) (value : V))
  => (:- (RationalDictOf V))
  (let (next (struct-copy dict) :- (RationalDictOf V))
    (set! next.tree (rbtree-put dict.tree key value))
    next))
(def {V} (rationaldict-remove (dict : (RationalDictOf V)) (key : :real))
  => (:- (RationalDictOf V))
  (let (next (struct-copy dict) :- (RationalDictOf V))
    (set! next.tree (rbtree-remove dict.tree key))
    next))
(def {V} (rationaldict-has-key? (dict : (RationalDictOf V)) (key : :real)) => :boolean
  (not (eq? absent (rbtree-ref dict.tree key absent))))
(def {V} (rationaldict-keys (dict : (RationalDictOf V))) => (:- (List :real))
  (rbtree-foldr (lambda (key _value acc) (cons key acc)) '() dict.tree))
(def {V} (rationaldict-values (dict : (RationalDictOf V))) => (:- (List V))
  (rbtree-foldr (lambda (_key value acc) (cons value acc)) '() dict.tree))
(def (list->rationaldict (entries : :list)) => rationaldict
  ;; V19 owns the transient construction path; only the completed tree escapes.
  (rationaldict (:> rationaldict::tree (list->rbtree number-comparer entries))))
(def {V} (rationaldict->list (dict : (RationalDictOf V))) => (:- (AList :real V))
  (rbtree->list dict.tree))
(def {V} (rationaldict-iter (dict : (RationalDictOf V)) (from #f)) => Iterator
  (if from
    (Iterator (make-rationaldict-from-iterator
                (push-rbtree-ge (RBTreeOf::template-root dict.tree) from '())
                from))
    (iter dict.tree)))
(def {V} (rationaldict-fold (proc : :procedure) seed (dict : (RationalDictOf V)))
  (rbtree-fold proc seed dict.tree))
(def {V} (rationaldict-foldr (proc : :procedure) seed (dict : (RationalDictOf V)))
  (rbtree-foldr proc seed dict.tree))
(def {V1 V2} (rationaldict=? (left : (RationalDictOf V1)) (right : (RationalDictOf V2))
                             (value=? : :procedure := equal?)) => :boolean
  (if (using ((left-entries (iter left.tree) :- Iterator)
              (right-entries (iter right.tree) :- Iterator))
        (let compare-next ()
          (def left-entry (left-entries.next!))
          (def right-entry (right-entries.next!))
          (cond
           ((eq? left-entry #!eof) (eq? right-entry #!eof))
           ((eq? right-entry #!eof) #f)
           ((and (= (car left-entry) (car right-entry))
                 (value=? (cdr left-entry) (cdr right-entry)))
            (compare-next))
           (else #f))))
    #t #f))
(def* {V D} rationaldict-min-key
  (((dict : (RationalDictOf V)))
   => (Maybe :real)
   (rationaldict-min-key dict #f))
  (((dict : (RationalDictOf V)) (default : D))
   => (:- (U :real D))
   (let (root (RBTreeOf::template-root dict.tree))
     (if (eq? root +empty+) default
       (let loop ((node root))
         (let (left (Tree-left node))
           (if (eq? left +empty+) (Tree-key node) (loop left))))))))
(def* {V D} rationaldict-max-key
  (((dict : (RationalDictOf V)))
   => (Maybe :real)
   (rationaldict-max-key dict #f))
  (((dict : (RationalDictOf V)) (default : D))
   => (:- (U :real D))
   (let (root (RBTreeOf::template-root dict.tree))
     (if (eq? root +empty+) default
       (let loop ((node root))
         (let (right (Tree-right node))
           (if (eq? right +empty+) (Tree-key node) (loop right))))))))
