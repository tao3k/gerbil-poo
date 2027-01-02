;;; First-class Optics over POO prototypes and staged records/sums:
;;; - Prism. (dual of Lens, using :std/struct/option Some / #f for universal laws)
;;; - SkewLens. & focus-extension (LTUO Ch. 9 modular-extension refocusing)
;;; - field-lens* (multi-hop nested lens composition across Record. and StructRecord.)

(define-type (Prism. @ Class.)
  slots: =>.+ {
    .preview: { } ;; 's -> (Option 'a), i.e. (Some a) or #f
    .review: { }} ;; 'a -> 's
  .preview: (lambda (p s) (.call p .preview s))
  .review: (lambda (p a) (.call p .review a))
  .matching?: (lambda (p s) (if (Some? (.call p .preview s)) #t #f))
  .modify-if: (lambda (p (f : :procedure) s)
                (let (hit (.call p .preview s))
                  (if (Some? hit)
                    (.call p .review (f (Some-value hit)))
                    s)))
  .compose: (lambda (p1 p2)
              (prism-of
                (lambda (s)
                  (let (mid (.call p1 .preview s))
                    (and (Some? mid) (.call p2 .preview (Some-value mid)))))
                (lambda (a)
                  (.call p1 .review (.call p2 .review a))))))

(def (prism-of (preview : :procedure) (review : :procedure))
  {(:: @ (.@ Prism. proto)) .preview: preview .review: review})

;; LTUO Ch. 9 SkewLens: { .view : s -> r ; .update : (i -> p) -> j -> q }
;; Composes covariantly on view and contravariantly on update, forming a
;; category with id-skew-lens and lifting modular extensions via focus-extension.
(define-type (SkewLens. @ Class.)
  slots: =>.+ {
    .view: { }
    .update: { }}
  .view: (lambda (l s) (.call l .view s))
  .update: (lambda (l f) (.call l .update f))
  .compose: (lambda (outer inner)
              (let ((ov (.@ outer .view)) (ou (.@ outer .update))
                    (iv (.@ inner .view)) (iu (.@ inner .update)))
                (skew-lens-of
                  (lambda (s) (iv (ov s)))
                  (lambda (f) (ou (iu f)))))))

(def (skew-lens-of (view : :procedure) (update : :procedure))
  {(:: @ (.@ SkewLens. proto)) .view: view .update: update})

(def id-skew-lens
  (skew-lens-of identity identity))

(def (lens->skew-lens (lens : object))
  (let ((get (cut .call Lens .get lens <>))
        (mod (lambda (f) (cut .call Lens .modify lens f <>))))
    (skew-lens-of get mod)))

;; LTUO Ch. 9 skew-ext: refocus a modular extension (r -> i -> p) into (s -> j -> q)
;; through a SkewLens without assuming symmetric view/update types.
(def (focus-extension (skew : object) (ext : :procedure)) => :procedure
  (let ((view (.@ skew .view))
        (update (.@ skew .update)))
    (lambda (self super)
      ((update (lambda (inner-super) (ext (view self) inner-super))) super))))

;; Resolve the POO field type descriptor of a field in Record. or StructRecord., or #f.
(def (record-field-type (desc : object) (name : :symbol))
  (def cpl (compute-precedence-list! desc))
  (cond
   ((memq StructRecord. cpl)
    (let (spec (hash-get (.@ desc field-table) name))
      (and spec (struct-field-spec-type spec))))
   ((memq Record. cpl)
    (let (eff (.@ desc effective-slots))
      (and (.slot? eff name)
           (let (slot (.ref eff name))
             (and (.slot? slot 'type) (.@ slot type))))))
   (else #f)))

;; Compose a chain of typed record field lenses across any mix of Record. and
;; StructRecord. descriptors, matching LTUO Ch. 9 field-lens* path order.
(def (field-lens* (root : object) . fields)
  (unless (and (record-type? root) (pair? fields) (andmap symbol? fields))
    (error "field-lens* requires a Record/StructRecord descriptor and one or more symbol field names" root fields))
  (let loop ((desc root) (rest fields) (acc #f))
    (def fname (car rest))
    (def step (.call desc .field-lens fname))
    (def next-acc (if acc (.call Lens .compose acc step) step))
    (if (null? (cdr rest))
      next-acc
      (let (child-type (record-field-type desc fname))
        (unless (and child-type (record-type? child-type))
          (error "Nested field in field-lens* does not have a Record/StructRecord type" fname desc))
        (loop child-type (cdr rest) next-acc)))))
