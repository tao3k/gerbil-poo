(define-type (PreZipping. @ [Type.]
  ;; StepF :: Type <- Type
  ;; PathF :: Type <- Type
  .path-step ;; (OrFalse (Pair (StepF a) (PathF a))) <- (PathF a)
  .step-down)) ;; (PathF a) <- (StepF a) (PathF a)

(define-type (Zipping. @ [PreZipping.]
  ;; Zipper = (Pair Node (PathF Node))
  .zipper<- ;; Zipper <- T
  .<-top-zipper ;; T <- Zipper
  .stepUp)) ;; node <- (StepF Node) Node

(define-type (FocusableZipping. @ [Zipping.]
  .refocus)) ;; Zipper <- FocusKey Zipper

;;; Typed key focuses share the existing Lens, delta and ownership protocols.

;; Refuse incompatible keys before a backend comparison or any update callback.
(def (require-table-key descriptor key)
  (unless (element? (.@ descriptor Key) key)
    (raise-type-error (.@ descriptor Key) key 'table-focus))
  key)

;; Recognize admitted optional values without normalizing Function leaves again.
;; False is absence; (some #f) remains a stored false. Other shells are refused.
(def (require-table-option type response)
  (match response
    (#f response)
    ((some value)
      (unless (element? type value)
        (raise-type-error type value 'table))
      response)
    (else (error "table update must return Option" response))))

;; Capture the caller-owned Option shell before metadata or root recognition.
;; Optional association preserves the old binding on absence; it never deletes.
;; Reuse update admission for both branches, including an absent request.
(def (table-association-update descriptor response) => :procedure
  (def captured (map/option identity response))
  (lambda (old)
    (require-table-option (.@ descriptor Value) captured)
    (or captured old)))

;; Capture once, install privately, then recognize the complete successor. This
;; reuses delta shell copies, unchanged-value identity and exact failure causes.
;; A custom whole-table refinement may refuse even a well-typed child replacement.
(def (update-table-focus descriptor key transform before)
  (with-table-sources (table-sources descriptor) (lambda ()
    (def delta (.call descriptor .delta/opt key transform before))
    (require-table descriptor (.call descriptor .apply-delta before delta)))))

;; Construct an ordinary Lens over either roots or style-owned states. Read and
;; update retain their originating protocol; setters take VALUE before STATE.
;; Validation is recognition only: callers admit raw Function payloads explicitly.
(def (make-table-key-focus descriptor key (optional? :- :boolean)
       (read :- :procedure) (update :- :procedure) (guard :- :procedure))
  (guard (lambda () (require-table-key descriptor key)))
  (.cc (lens-of-get-set
    (lambda (input) (guard (lambda ()
      (def observed (read input))
      (if optional? (map/option identity observed) observed))))
    (lambda (value input)
      ;; Own the request before root admission can run user recognizers.
      (def response (if optional? (map/option identity value) (some value)))
      ;; The shared point update captures the generation BEFORE payload admission.
      ;; It already owns Option recognition and complete successor validation.
      (guard (lambda () (update input (lambda (_) response))))))
    ;; Lens.modify must capture ownership BEFORE the user modifier. A generic
    ;; get/transform/set sequence would otherwise overwrite a reentrant winner.
    .modify: (lambda (transform input)
      (using (transform : :procedure)
        (guard (lambda ()
          (update input (lambda (old)
            (def response (transform (if optional? old (option-ref old))))
            ;; Point capture owns the result before its single payload admission.
            (if optional? response (some response))))))))))

;; A retained raw-root focus remembers its complete origin revisions. Both
;; accessors protect those origins, including declared dependencies and child Types.
(def (table-key-focus descriptor key (optional? :- :boolean))
  (def sources (table-sources descriptor))
  (def versions (map object-revision sources))
  ;; Supported metadata edits invalidate old focuses, including an empty read.
  (def (guard (action :- :procedure))
    (with-table-sources sources action sources versions "stale table focus"))
  (make-table-key-focus descriptor key optional?
    (lambda (input)
      (require-table descriptor input)
      ((.ref descriptor (if optional? '.ref/opt '.ref)) input key))
    (lambda (input transform) (update-table-focus descriptor key transform input)) guard))
