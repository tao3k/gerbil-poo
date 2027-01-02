;;; Persistent rational-key dictionary backed by Gerbil V19's red-black tree.

(import :std/interface
        :std/iter
        :std/struct/rbtree
        (only-in ./base number-comparer))

(export rationaldict? empty-rationaldict rationaldict-empty?
        rationaldict-ref rationaldict-put rationaldict-remove
        rationaldict-has-key? rationaldict-keys rationaldict-values
        list->rationaldict rationaldict->list rationaldict-fold rationaldict-foldr rationaldict=?
        rationaldict-min-key rationaldict-max-key rationaldict-iter)

(extern namespace: std/struct/rbtree RBTree-root Tree-left Tree-right Tree-key Tree-value +empty+)

(defstruct rationaldict ((tree :- RBTree)) transparent: #t final: #t)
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
;; Standard RBTree requires a fixnum comparison result, even for rational/bignum
;; keys. Reuse the existing three-way numeric comparer instead of subtraction.
(def empty-rationaldict (rationaldict (RBTree number-comparer)))
(def absent (gensym 'absent))

(def (rationaldict-empty? (dict : rationaldict)) => :boolean
  (rbtree-empty? dict.tree))
(def (rationaldict-ref (dict : rationaldict) (key : :real)
                       (default : :procedure := (cut error "rationaldict-ref: missing key" dict key)))
  (def value (rbtree-ref dict.tree key absent))
  (if (eq? value absent) (default) value))
(def (rationaldict-put (dict : rationaldict) (key : :real) value) => rationaldict
  (rationaldict (rbtree-put dict.tree key value)))
(def (rationaldict-remove (dict : rationaldict) (key : :real)) => rationaldict
  (rationaldict (rbtree-remove dict.tree key)))
(def (rationaldict-has-key? (dict : rationaldict) (key : :real)) => :boolean
  (not (eq? absent (rbtree-ref dict.tree key absent))))
(def (rationaldict-keys (dict : rationaldict)) => :list
  (rbtree-foldr (lambda (key _value acc) (cons key acc)) '() dict.tree))
(def (rationaldict-values (dict : rationaldict)) => :list
  (rbtree-foldr (lambda (_key value acc) (cons value acc)) '() dict.tree))
(def (list->rationaldict (entries : :list)) => rationaldict
  ;; V19 owns the transient construction path; only the completed tree escapes.
  (rationaldict (list->rbtree number-comparer entries)))
(def (rationaldict->list (dict : rationaldict))
  (rbtree->list dict.tree))
(def (rationaldict-iter (dict : rationaldict) (from #f))
  (if from
    (Iterator (make-rationaldict-from-iterator
                (push-rbtree-ge (RBTree-root dict.tree) from '())
                from))
    (iter dict.tree)))
(def (rationaldict-fold (proc : :procedure) seed (dict : rationaldict))
  (rbtree-fold proc seed dict.tree))
(def (rationaldict-foldr (proc : :procedure) seed (dict : rationaldict))
  (rbtree-foldr proc seed dict.tree))
(def (rationaldict=? (left : rationaldict) (right : rationaldict) (value=? : :procedure := equal?)) => :boolean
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
(def (rationaldict-min-key (dict : rationaldict) (default #f))
  (let (root (RBTree-root dict.tree))
    (if (eq? root +empty+) default
      (let loop ((node root))
        (let (left (Tree-left node))
          (if (eq? left +empty+) (Tree-key node) (loop left)))))))
(def (rationaldict-max-key (dict : rationaldict) (default #f))
  (let (root (RBTree-root dict.tree))
    (if (eq? root +empty+) default
      (let loop ((node root))
        (let (right (Tree-right node))
          (if (eq? right +empty+) (Tree-key node) (loop right)))))))
