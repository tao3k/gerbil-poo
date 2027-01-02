(import
  :std/format
  (only-in :std/func compose)
  ./support/base ./support/debug
  ./object ./mop/prototype ./io ./type ./brace)

(export (except-out #t typed-property-action typed-property-diagnostics))

;; A bit like DBG, but with types
(defrules DDT ()
  ((_ tag-expr)
   (DDT-helper tag-expr '() '() '() #f #f #f))
  ((_ tag-expr forms ... type expr)
   (let ((tagval tag-expr)
         (thunk (λ () expr)))
     (if tagval
       (DDT/internal tagval () () 'expr type thunk forms ...)
       (thunk)))))

(defrules DDT/internal ()
  ((DDT/internal tagval (dbg-type ...) (dbg-expr ...) expr type thunk)
   (DDT-helper tagval '(dbg-expr ...) (list dbg-type ...) (list (lambda () dbg-expr) ...) expr type thunk))
  ((DDT/internal tagval (dbg-type ...) (dbg-expr ...) expr type thunk typeN exprN more ...)
   (DDT/internal tagval (dbg-type ... typeN) (dbg-expr ... exprN) expr type thunk more ...)))

;; NB: fprintf uses the current-error-port and calls force-output
(def (DDT-helper tag (dbg-exprs : :list) (dbg-types : :list) (dbg-thunks : :list) expr type thunk)
  (letrec
      ((f (λ (fmt . args)
            (force-output (current-output-port)) ;; avoid out-of-order issues due to stdout buffering
            (apply fprintf (current-error-port) fmt args)
            (force-output (current-error-port))))
       (v (λ (t x)
            (cond
             ((not t) (f " %a\n" x))
             ((procedure? t)
              (f " %a\n" (try (t x) (catch (_) (format "[CONVERSION ERROR] %s" x)))))
             ((element? Type t)
              (if (element? t x)
                (f " %s\n" (sexp<- t x))
                (f " [TYPE ERROR: not a %s] %s\n" (.@ t sexp) x)))
             (else
              (error "Invalid type or DDT printing specifier" t x)))))
       (x (λ (expr type thunk)
            (f "  %s =>" expr)
            (call-with-values thunk (λ x (let (vx (apply values x)) (v type vx) vx))))))
    (if tag
      (begin
        (unless (void? tag) (f "%a\n" tag))
        (for-each x dbg-exprs dbg-types dbg-thunks)
        (if thunk (x expr type thunk) (void)))
      (if thunk (thunk) (void)))))

;; Method to inherit from another object and trace its procedure-valued methods.
;; Example usage: { foo: => (trace-inherited-method `(.@ ,(.@ @ sexp) foo)) }
(def (trace-inherited-slot name (slot-name : :symbol)) => $computed-slot-spec
  ($computed-slot-spec
   (lambda (self superfun)
     (def inherited (superfun))
     (if (procedure? inherited) (traced-function `(.@ ,name ,slot-name) inherited) inherited))))

;; Create a variant of a poo that traces all its methods.
(def (trace-poo (poo : object) (name (.@ poo sexp)))
  (def wrapped {(:: @ poo)})
  (for-each (lambda (slot) (.putslot! wrapped slot (trace-inherited-slot name slot)))
            (.all-slots poo))
  wrapped)

;; DDT itself does not need typed generators. Reuse the existing IO entry and
;; standard variadic composition; no procedure or initialization cache is added.
(def typed-property-action
  (compose (module-action "clan/poo/testing/type" 'clan/poo/testing/type#property-action) list))
;; Resolve diagnostics only when rendering is selected, preserving a disabled tag.
(def typed-property-diagnostics
  (compose (module-action "clan/poo/testing/type" 'clan/poo/testing/type#report-diagnostics) list))

;; FUN/Reader owns execution once; DDT owns optional rendering and returns the
;; original report. Disabling the tag skips rendering, not the requested check.
;; Use support/testing's assertion when the outcome must admit a test success.
(def (property-debug-action tag descriptor predicate sampler: (sampler #f) dependencies: (dependencies []))
  (typed-property-action descriptor predicate
    (lambda (report) (DDT tag typed-property-diagnostics report))
    sampler: sampler dependencies: dependencies))
