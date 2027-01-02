;;; Generic finite model traces. Domains supply admission and normalization.
(import :std/error :std/iter :std/interface (only-in ./generator data-list-shrinks finite-shrink-children with-sources with-generation-check)
        (prefix-in (only-in ./generator make-generator make-sample sample-sequence sample-children sample-value) core.))

(export make-model model? make-system system? valid-trace? repair-trace shrink-trace trace-generator draw-trace check-trace
        trace-report? trace-report-matched? trace-report-phase trace-report-index
        trace-report-has-command? trace-report-command trace-report-expected trace-report-actual)
;; Private model records hold ordinary callbacks, not POO descriptors. Trace
;; laws require pure model transitions. The shared source boundary also refuses
;; declared revisions between actions without retaining wrappers or run checks.
(defstruct reference
  ((initial :- :procedure) (enabled :- :procedure) (advance :- :procedure)
   (observe :- :procedure) (accept :- :procedure) (normalize :- :procedure))
  final: #t)
;; Each fixture supplies owned state and its actual transition/observation functions.
(defstruct fixture (initial (step :- :procedure) (observe :- :procedure)) final: #t)
;; Presence is separate from payload so false remains a valid command.
(defstruct trace-report
  ((matched? :- :boolean) (phase :- :symbol) (index :- :fixnum)
   (has-command? :- :boolean) command expected actual)
  final: #t)

;; Public recognizers retain ordinary Gerbil record identity.
(defalias model? reference?)
;; An actual fixture remains private to its scoped caller.
(defalias system? fixture?)

;; The model's normalization and membership are explicit domain responsibilities.
(def (make-model (initial : :procedure) (enabled : :procedure) (advance : :procedure)
                 (observe : :procedure) (accept : :procedure) (normalize : :procedure)) => reference
  (make-reference initial enabled advance observe accept normalize))
;; The fixture constructor owns no setup/cleanup policy; its caller supplies scope.
(def (make-system initial (step : :procedure) (observe : :procedure)) => fixture
  (make-fixture initial step observe))
;; Model predicates cannot confuse arbitrary truthy values with authorization.
(def (judgment value (message :- :string)) => :boolean
  (unless (boolean? value) (error message value))
  (if value #t #f))
;; One shared fold advances retained commands. Selection returns two values,
;; separating keep/omit from a command payload which may itself be false. Each
;; caller action shares the active source/check scope; refusal skips the next one.
;; Admitters check shape first; this one copy freezes the command spine BEFORE
;; initialization or selection can edit caller-owned pairs. Payloads stay shared.
(def (fold-trace (model :- reference) (commands :- :list) (select :- :procedure))
  (def owned (list-copy commands))
  (foldl (lambda (raw progress)
    (let-values (((keep? command) (select (car progress) raw)))
      (if keep?
        (let-values (((next _reply) (with-sources [] ((reference-advance model) (car progress) command))))
          (cons next (cons command (cdr progress)))) progress)))
    (cons (with-sources [] ((reference-initial model))) []) owned))
;; Retain the exact normalized commands admitted by every model prefix. A false
;; result rejects the whole trace; an empty prepared list is a successful trace.
(def (prepare-trace (model :- reference) commands)
  (let/cc invalid
    (unless (list? commands) (invalid #f))
    (reverse (cdr (fold-trace model commands (lambda (state raw)
      (unless (judgment (with-sources [] ((reference-accept model) raw)) "command predicate must return a boolean") (invalid #f))
      (def command (with-sources [] ((reference-normalize model) raw)))
      (unless (judgment (with-sources [] ((reference-enabled model) state command)) "trace precondition must return a boolean") (invalid #f))
      (values #t command)))))))
;; Boolean admission is only a projection of the same preparation protocol.
(def (valid-trace? (model : reference) commands) => :boolean
  (if (prepare-trace model commands) #t #f))
;; Finite spine admission precedes initialization. Dependency retirement uses
;; the same fold and never treats an improper tail as a completed prefix.
(def (repair-trace (model : reference) (commands : :list))
  (reverse (cdr (fold-trace model commands (lambda (state raw)
    (if (judgment (with-sources [] ((reference-accept model) raw)) "command predicate must return a boolean")
      (let (command (with-sources [] ((reference-normalize model) raw)))
        (values (judgment (with-sources [] ((reference-enabled model) state command)) "trace precondition must return a boolean") command))
      (values #f #f)))))))
;; Share the collection neighborhood: aligned blocks precede parameter shrinks.
;; Repair each proposal once in model order; no draw, fixture or handle renaming
;; participates. The shared sequence policy enforces finite parameter lists
;; before any candidate is repaired; callback causes keep their identity.
;; The runner alone decides domain admission, strict descent, falsity and budgets.
(def (shrink-trace (model : reference) commands (shrink : :procedure))
  (map (cut repair-trace model <>) (data-list-shrinks commands shrink 0)))
;; Sealed lazy iterators for trace shrinking (zero coroutine overhead).
(defstruct %list-map-iterator ((tail :- :list) (transform :- :procedure)) final: #t)
(implement Iterator %list-map-iterator
  (next! (lambda (self)
    (using (self :- %list-map-iterator)
      (let ((rest self.tail))
        (if (null? rest) #!eof
          (begin
            (set! self.tail (cdr rest))
            (self.transform (car rest)))))))))
(seal-class! %list-map-iterator::t)
(defstruct %lazy-map-iterator
  ((open :- :procedure) (transform :- :procedure) (inner :- (Maybe Iterator)))
  final: #t)
(implement Iterator %lazy-map-iterator
  (next! (lambda (self)
    (using (self :- %lazy-map-iterator)
      (let ((it (or self.inner
                    (let ((opened (iter (self.open))))
                      (set! self.inner opened)
                      opened))))
        (using (it :- Iterator)
          (let ((val (it.next!)))
            (if (eq? val #!eof) #!eof (self.transform val)))))))))
(seal-class! %lazy-map-iterator::t)

;; Exact natural limits exclude the iterator's valid reverse/fractional ranges.
;; This predicate is a contract on configuration, not on generated commands.
(def (trace-limit? value) => :boolean (and (exact-integer? value) (>= value 0)))
;; Gerbil contracts admit the entire configuration before model initialization.
;; Two-value drawing and the existing state fold retain their order and causes;
;; zero cap still initializes once but invokes no draw/command callback.
(def (draw-trace (model : reference) (draw : :procedure)
                 (steps :~ trace-limit?) (random : :procedure) (size :~ trace-limit?))
  (let/cc done
    (def progress (for/fold (progress (cons (with-sources [] ((reference-initial model))) [])) (_ (in-range (min steps size)))
      (let-values (((continue? raw) (with-sources [] (draw (car progress) random size))))
        (unless (judgment continue? "draw continuation must return a boolean") (done (reverse (cdr progress))))
        (unless (judgment (with-sources [] ((reference-accept model) raw)) "command predicate must return a boolean")
          (error "generated command is outside its domain"))
        (let (command (with-sources [] ((reference-normalize model) raw)))
          (unless (judgment (with-sources [] ((reference-enabled model) (car progress) command)) "trace precondition must return a boolean")
            (error "disabled generated command" command))
          (let-values (((next _reply) (with-sources [] ((reference-advance model) (car progress) command))))
            (cons next (cons command (cdr progress))))))))
    (reverse (cdr progress))))
;; One command exposes a lazy coordinate sequence after admitting and owning its
;; finite result spine. The outer generator rebuilds descendants from each repaired
;; trace, so parameter samples have no independent recursive children here.
(def (trace-command command (shrink :- :procedure))
  (core.make-sample command (lambda ()
    (let (owned (finite-shrink-children shrink command))
      (Iterator (%list-map-iterator owned
        (lambda (candidate) (core.make-sample candidate (lambda () [])))))))))
;; Share sequence structural/coordinate order, without repairing an unused root
;; or constructing every repaired candidate before the first budgeted pull.
(def (trace-neighborhood (model :- reference) (commands :- :list) (shrink :- :procedure))
  (def root (core.sample-sequence (map (cut trace-command <> shrink) commands)))
  (Iterator (%lazy-map-iterator
    (lambda () ((core.sample-children root)))
    (lambda (candidate) (repair-trace model (core.sample-value candidate)))
    #f)))

;; The ordinary generator owns lazy iteration, provenance and restart from each
;; confirmed repaired value. The runner's existing proposal budget stops demand;
;; draw limits and callback contracts precede initialization. Standard generator
;; options pass unchanged to their existing owner, including current?/sources.
(def (trace-generator model draw shrink steps . options)
  (using ((model : reference) (draw : :procedure) (shrink : :procedure) (steps :~ trace-limit?))
    (apply core.make-generator (lambda (random size) (draw-trace model draw steps random size))
      (lambda (commands) (trace-neighborhood model commands shrink)) options)))

;; Proper finite spines use the standard proper-list? predicate contract, rather
;; than authorizing the whole spine from a known :pair/:list carrier alone.
;; Standard parameter contracts admit the entire request before model preparation
;; or fixture entry. Callback arity, purity and termination remain caller laws.
;; Scope and first-difference execution are generic. The same? callback receives
;; phase/expected/actual, permitting typed domains to normalize at that boundary.
(def (check-trace (model : reference) (commands : :list) (with-system : :procedure)
                  same?: (same? : :procedure := (lambda (_phase left right) (equal? left right)))
                  prepare-system: (prepare : :procedure := identity))
  (def prepared (prepare-trace model commands))
  (unless prepared (error "invalid command trace"))
  ;; The comparison fold exits before any later step or unnecessary observation.
  ;; Source checks surround each observer separately, including argument evaluation;
  ;; a revised reference cannot trigger the following actual observer or step.
  (def (run actual)
    (unless (system? actual) (error "system required"))
    (let/cc different
      (def (compare phase index present? command expected found)
        (unless (judgment (with-sources [] (same? phase expected found)) "trace equality must return a boolean")
          (different (make-trace-report #f phase index present? command expected found))))
      (def reference (with-sources [] ((reference-initial model))))
      (def initial (fixture-initial actual))
      (let* ((expected (with-sources [] ((reference-observe model) reference)))
             (found (with-sources [] ((fixture-observe actual) initial))))
        (compare 'initial 0 #f #f expected found))
      (for/fold (states (cons reference initial)) ((command prepared) (index (in-range (length prepared))))
        (let*-values (((next expected) (with-sources [] ((reference-advance model) (car states) command)))
                      ((updated found) (with-sources [] ((fixture-step actual) (cdr states) command))))
          (compare 'result index #t command expected found)
          (let* ((expected-state (with-sources [] ((reference-observe model) next)))
                 (found-state (with-sources [] ((fixture-observe actual) updated))))
            (compare 'state index #t command expected-state found-state))
          (cons next updated)))
      (make-trace-report #t 'complete (length prepared) #f #f #f #f)))
  ;; Count active attempts BEFORE preparation: a caught duplicate refusal cannot
  ;; authorize the earlier receipt. Closed callbacks refuse without touching the
  ;; caller's raw fixture or changing a previously completed observation.
  (def active? #t) (def uses 0) (def result #f)
  ;; The existing transient check also interrupts nested producers and every
  ;; later model/fixture action if preparation catches a reentrant-use error.
  (def (require-use!)
    (unless (and active? (= uses 1)) (error "trace fixture callback is not active or was reused")))
  (try
    (let (returned (with-sources [] (with-system (lambda (actual)
      (when active? (set! uses (1+ uses)))
      (require-use!)
      (with-generation-check require-use!
        (set! result (run (with-sources [] (prepare actual)))) result)))))
      (unless (and (= uses 1) result (eq? returned result))
        (error "trace fixture did not return its observation")) result)
    (finally (set! active? #f))))
