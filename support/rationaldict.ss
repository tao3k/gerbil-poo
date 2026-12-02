;;; Persistent rational-key dictionary backed by Gerbil V19's red-black tree.

(export rationaldict? empty-rationaldict rationaldict-empty?
        rationaldict-ref rationaldict-put rationaldict-remove
        rationaldict-has-key? rationaldict-keys rationaldict-values
        list->rationaldict rationaldict->list rationaldict-fold rationaldict-foldr rationaldict=?
        rationaldict-min-key rationaldict-max-key rationaldict-iter)

(import :std/iter :std/struct/rbtree (only-in ./base number-comparer))

(defstruct rationaldict (tree) transparent: #t final: #t)
;; Standard RBTree requires a fixnum comparison result, even for rational/bignum
;; keys. Reuse the existing three-way numeric comparer instead of subtraction.
(def empty-rationaldict (rationaldict (RBTree number-comparer)))
(def absent (gensym 'absent))

(def (rationaldict-empty? (dict : rationaldict)) => :boolean
  (if (rbtree-empty? dict.tree) #t #f))
(def (rationaldict-ref (dict : rationaldict) (key : :real)
                       (default : :procedure := (cut error "rationaldict-ref: missing key" dict key)))
  (def value (rbtree-ref dict.tree key absent))
  (if (eq? value absent) (default) value))
(def (rationaldict-put (dict : rationaldict) (key : :real) value) => rationaldict
  (rationaldict (rbtree-put dict.tree key value)))
(def (rationaldict-remove (dict : rationaldict) (key : :real)) => rationaldict
  (rationaldict (rbtree-remove dict.tree key)))
(def (rationaldict-has-key? (dict : rationaldict) (key : :real)) => :boolean
  (if (not (eq? absent (rbtree-ref dict.tree key absent))) #t #f))
(def (rationaldict-keys (dict : rationaldict)) => :list
  (for/collect ((key (in-rbtree-keys dict.tree))) key))
(def (rationaldict-values (dict : rationaldict)) => :list
  (for/collect ((value (in-rbtree-values dict.tree))) value))
(def (list->rationaldict (entries : :list)) => rationaldict
  ;; V19 owns the transient construction path; only the completed tree escapes.
  (rationaldict (list->rbtree number-comparer entries)))
(def (rationaldict->list (dict : rationaldict))
  (rbtree->list dict.tree))
(def (rationaldict-iter (dict : rationaldict) (from #f))
  (def entries (iter dict.tree))
  (if from
    (in-coroutine
     (lambda (yield)
       (for (entry entries)
         (when (>= (car entry) from) (yield entry)))))
    entries))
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
  (let/cc return
    (rbtree-for-each (lambda (key _value) (return key)) dict.tree)
    default))
(def (rationaldict-max-key (dict : rationaldict) (default #f))
  (let/cc return
    (rbtree-for-eachr (lambda (key _value) (return key)) dict.tree)
    default))
