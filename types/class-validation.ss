;;; Recursive Class validation through its current effective Slot protocols.
(import (only-in :std/list/list filter-map)
        (only-in ../object object .o .slot? .slot?/object .get .ref .ref/object .call .all-slots .all-slots/object object?)
        (only-in ../object/slot-observation %slot-read-active?)
        (only-in ./validation-rebinding rebind-validation finish-validation)
        (only-in ./value-diagnostics diagnose-structure diagnose-value))

(export class-diagnostics class-shape class-slot-shape class-slot-validate class-validation-fields validate-class
        with-present-slot required-slots?)

(extern namespace: clan/poo/object %prepared-slot-present? %prepared-vector-slot-ref
        %fast-present-slot-ref %fast-present-slot-ref/borrow)

;; Query POO's prepared method table. Cold and bootstrap receivers, observed
;; checks and unknown table adapters use the ordinary reflective path.
(def (%prepared-local-slot? receiver key) => :boolean
  (if (and (symbol? key)
           (not (%slot-read-active?))
           (%prepared-slot-present? receiver key))
    #t #f))

;; Default Slot membership and fixed field contracts share ordinary POO reads.
;; Prepared local presence can use the existing Slot index when unobserved.
(defrules with-present-slot (%ref-owned-list)
  ((_ (value candidate name) present absent)
   (let ((receiver candidate) (key name))
     (let (fast (%fast-present-slot-ref receiver key))
       (if (not (eq? fast absent-value))
         (let (value fast) present)
         (if (or (%prepared-local-slot? receiver key) (.slot? receiver key))
           (let (value (.ref receiver key)) present)
           absent)))))
  ((_ (value candidate name read: %ref-owned-list) present absent)
   (let ((receiver candidate) (key name))
     (let (fast (%fast-present-slot-ref/borrow receiver key))
       (if (not (eq? fast absent-value))
         (let (value fast) present)
         (if (or (%prepared-local-slot? receiver key) (.slot? receiver key))
           (let (value (%ref-owned-list receiver key)) present)
           absent)))))
  ((_ (value candidate name read: reader) present absent)
   (let ((receiver candidate) (key name))
     (if (or (%prepared-local-slot? receiver key) (.slot? receiver key))
       (let (value (reader receiver key)) present)
       absent))))

;; Probe only already stored metadata. Callers use the ordinary demand path
;; when this check declines, and carry their own semantic read evidence.
(defrule (with-stored-slot (value candidate name) present absent)
  (let (value (%prepared-vector-slot-ref candidate name))
    (if (eq? value absent-value) absent present)))

;; Both checks keep field order, short-circuit and return a Boolean.
(defrule (check-required-slots with-slot candidate (name predicate option ...) ...)
  (let (receiver candidate)
    (and (with-slot (value receiver 'name option ...) (predicate value) #f) ... #t)))

(defrules required-slots? ()
  ((_ candidate stored: fields ...)
   (check-required-slots with-stored-slot candidate fields ...))
  ((_ candidate fields ...)
   (check-required-slots with-present-slot candidate fields ...)))

;; A standard Slot checks required/optional presence and constants before its
;; declared child Type. Missing optional fields never demand their child Type.
;; Custom Slot classes may override this method along with their validator.
(def (class-slot-shape (slot : object) (name : :symbol) (candidate : object) (location : :list) (check-field : :procedure))
  (def field-path (append location (list name)))
  (cond
    ((not (.slot? candidate name))
     (if (.get slot optional) '() [(.o kind: 'missing-field path: field-path)]))
    (else
     (def value (.ref candidate name))
     (cond
       ((and (.slot? slot 'constant) (not (equal? (.get slot constant) value)))
        [(.o kind: 'constant-mismatch path: field-path)])
       ((.slot? slot 'type) (check-field (.get slot type) value field-path))
       (else '())))))

;; Only present fields reach this method; Class owns optional absence handling.
;; The inherited raw value is explicit so custom validators can read other checked
;; receiver fields without recursively demanding their own active field.
(def (class-slot-validate (slot : object) _name original _receiver)
  (if (.slot? slot 'type) (.call (.get slot type) .validate original) original))

;; Inspect only inventory names for sealed extras; do not force unknown values.
;; Each effective Slot dispatches through its own metaclass's shape method.
(def (class-shape (descriptor : object) candidate (location : :list) (check-field : :procedure))
  (if (not (object? candidate)) [(.o kind: 'expected-object path: location)]
    (let* ((slots (.get descriptor effective-slots)) (names (.all-slots slots)))
      (append
        (if (.get descriptor sealed)
          (filter-map (lambda (name) (and (not (memq name names))
                         (.o kind: 'unknown-field path: (append location (list name)))))
                      (.all-slots candidate)) '())
        ;; Keep callback and diagnostic order, allocating an
        ;; immutable group spine only for non-empty results. A mutable builder
        ;; would share that spine across captured continuation re-entry.
        (let collect ((remaining names) (groups '()))
          (if (pair? remaining)
            (let* ((name (car remaining))
                   (rest (cdr remaining))
                   (slot (.ref slots name))
                   (group (.call (.get slot .type) .slot.shape slot name candidate location check-field)))
              (collect rest (if (null? group) groups (cons group groups))))
            (foldl (lambda (group result) (foldr cons result group)) remaining groups)))))))

;; Full diagnostics retain custom Class membership and Slot checker refusals.
;; Structural traversal alone remains available for wrapping nested refinements.
(def (class-diagnostics (descriptor : object) candidate (location : :list))
  (def failures (class-shape descriptor candidate location diagnose-value))
  (cond ((pair? failures) failures)
        ((.call descriptor .element? candidate) '())
        (else [(.o kind: 'class-rejected path: location)])))

;; Expose receiver-bound checks for ordinary validation and finite graph closure.
;; Only present effective fields participate; optional absence remains untouched.
(def (class-validation-fields (descriptor : object) (candidate : object))
  (def slots (.get descriptor effective-slots))
  (filter-map (lambda (name)
                (and (.slot? candidate name)
                  (let (slot (.ref slots name))
                    (cons name (lambda (original receiver)
                      (.call (.get slot .type) .slot.validate slot name original receiver))))))
              (.all-slots slots)))

;; Complete shape admission precedes receiver-bound Slot normalization. All
;; checks finish before final membership; computed dependencies use the rebound
;; receiver and ordinary inherited specification/override/cache semantics.
(def (validate-class (descriptor : object) candidate (refuse : :procedure))
  (def shape (diagnose-structure descriptor candidate '()))
  (unless (null? shape) (refuse descriptor candidate shape))
  (let* ((checks (class-validation-fields descriptor candidate))
         (checked (rebind-validation candidate checks)))
    (finish-validation (lambda ()
      (unless (.call descriptor .element? checked) (refuse descriptor checked 'class-rejected))))
    checked))
