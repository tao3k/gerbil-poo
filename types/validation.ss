;;; Shared structural traversal and persistent validation for existing Types.
(import (only-in :std/list/list-builder with-list-builder) :std/iter
        (only-in :std/list/list map-in-order foldl)
        (only-in :std/vector/vector vector-for-each/index)
        ./value-diagnostics
        (only-in ../object/slot-observation %call-with-recorded-slot-reads %record-slot-reads!)
        (only-in ../object replay-slot-reads!)
        (only-in ../object .o .slot? .slot?/object .get)
        (only-in ../mop/prototype element? validate raise-type-error))

(export list-shape tuple-shape validate-container validate-list validate-tuple validate-intersection)

;; Shape/arity refusal precedes child checks. Container indices are zero-based;
;; all child diagnostics remain ordered and no malformed list tail is traversed.
(def (list-shape descriptor type candidate (location : :list) (check-field : :procedure))
  (if (list? candidate)
    (with-list-builder (issue!)
      (for ((value candidate) (index (in-range (length candidate))))
        (for-each issue! (check-field type value (append location [index])))))
    [(.o kind: 'expected-list path: location expected: descriptor)]))

;; Tuple fields have heterogeneous Types and exact vector arity. No child is
;; demanded when the carrier or arity is wrong, including an empty tuple.
(def (tuple-shape descriptor (types : :vector) candidate (location : :list) (check-field : :procedure))
  (cond
    ((not (vector? candidate)) [(.o kind: 'expected-tuple path: location expected: descriptor)])
    ((not (= (vector-length types) (vector-length candidate)))
     [(.o kind: 'tuple-arity path: location expected: (vector-length types))])
    (else
     (with-list-builder (issue!)
       (vector-for-each/index
         (lambda (index value)
           (for-each issue! (check-field (vector-ref types index) value
                                        (append location [index])))) candidate)))))

;; Run a complete structural pass before normalization; final membership checks
;; the returned container. Custom validator/getter effects are not rolled back.
(def (validate-container descriptor candidate (normalize : :procedure))
  (def failures (diagnose-structure descriptor candidate '()))
  (unless (null? failures) (raise-type-error descriptor candidate failures))
  (let (checked (normalize candidate))
    (unless (element? descriptor checked) (raise-type-error descriptor checked))
    checked))

;; Reuse the standard left-to-right map for child validation. Unchanged elements
;; preserve the original list identity; a changed batch returns only its full list.
(def (validate-list descriptor type candidate)
  (validate-container descriptor candidate
    (lambda (source)
      (def checked (map-in-order (cut validate type <>) source))
      (if (andmap eq? source checked) source checked))))

;; Normalize into a private vector in index order; never mutate the source. No
;; partial vector escapes on failure. The original identity survives no changes.
(def (validate-tuple descriptor (types : :vector) candidate)
  (validate-container descriptor candidate
    (lambda (source)
      (def checked (make-vector (vector-length source)))
      (def changed? #f)
      (vector-for-each/index
        (lambda (index value)
          (def normalized (validate (vector-ref types index) value))
          (unless (eq? value normalized) (set! changed? #t))
          (vector-set! checked index normalized)) source)
      (if changed? checked source))))

;; Compose actual Type normalizers left-to-right, then check every Type against
;; the final value. Native read evidence rejects changes across author callbacks.
(def (validate-intersection descriptor (types : :list) candidate)
  (defvalues (checked reads)
    (%call-with-recorded-slot-reads
      (lambda ()
        (def result (foldl (lambda (type value) (validate type value)) candidate types))
        (unless (element? descriptor result) (raise-type-error descriptor result))
        result)))
  (replay-slot-reads! reads void)
  (%record-slot-reads! reads)
  checked)
