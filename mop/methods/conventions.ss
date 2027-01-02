;;; -*- Gerbil -*-
;;; SPDX-FileCopyrightText: 2026 tao3k team and Contributors
;;;
;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later

;;; Abstract Calling Conventions (Accepter / Combiner / Invoker) for Multiple
;;; Dispatch and Method Combinations (LTUO Ch. 9 §Calling Conventions & Hard
;;; Exercise on arbitrary mandatory/curried/optional/rest/keyword arities).

(import :std/interface
        :std/instance
        ../../object
        (only-in ../prototype define-type Type Type. element?))

(export (interface-out PooCallingConvention)
        poo-convention-of
        CallingConvention CallingConvention. calling-convention?
        UncurriedConvention. CurriedConvention. RestConvention.
        OptionalKeywordConvention. make-optional-keyword-convention
        curried-accepter curried-invoker
        parse-convention-args
        call-with-convention adapt-dispatcher)

;;; Native Gerbil v0.19.1 interface for abstract calling conventions.
(interface PooCallingConvention
  (convention-name) => :symbol
  (convention-accept (k : :procedure)) => :procedure
  (convention-invoke (fn : :procedure) (args : :list)))

(instance PooCallingConvention (self object)
  ((convention-name)
   (let (n (.@ self name))
     (using (n :- :symbol) n)))
  ((convention-accept k)
   (let (p ((.@ self .accepter) k))
     (using (p :- :procedure) p)))
  ((convention-invoke fn args)
   ((.@ self .invoker) fn args)))

(def (poo-convention-of (c : object)) => PooCallingConvention
  (unless (calling-convention? c)
    (error "expected CallingConvention" c))
  (PooCallingConvention c))

;;; First-class POO CallingConvention descriptor.
(define-type (CallingConvention @ Type.)
  .element?: (lambda (value)
               (and (object? value)
                    (.has? value .type) (eq? (.@ value .type) @)
                    (.has? value name) (symbol? (.@ value name))
                    (.has? value .accepter) (procedure? (.@ value .accepter))
                    (.has? value .invoker) (procedure? (.@ value .invoker)))))

(define-type (CallingConvention. @ [] name .accepter .invoker)
  .type: CallingConvention)

(def (calling-convention? value) => :boolean
  (if (element? CallingConvention value) #t #f))

;;; 1. Uncurried Scheme convention: gathers all arguments at once into a list.
(define-type (UncurriedConvention. @ CallingConvention.)
  name: 'uncurried
  .accepter: (lambda (k) (lambda args (k args)))
  .invoker: (lambda (fn args) (apply fn args)))

;;; 2. Curried fixed-arity convention (LTUO Ch. 9 footnote:
;;; (λ (f) (λ (x) (λ (y) ... (f (list x y ...))))) & curried invoker).
(def (curried-accepter (arity : :fixnum)) => :procedure
  (unless (fx>= arity 0) (error "curried arity must be non-negative" arity))
  (lambda (k)
    (let build ((remaining arity) (acc '()))
      (if (fx= remaining 0)
        (k (reverse! acc))
        (lambda (arg)
          (build (fx- remaining 1) (cons arg acc)))))))

(def (curried-invoker (arity : :fixnum)) => :procedure
  (unless (fx>= arity 0) (error "curried arity must be non-negative" arity))
  (lambda (fn args)
    (let loop ((f fn) (rest args) (remaining arity))
      (cond
        ((fx= remaining 0)
         (unless (null? rest) (error "curried invoker excess arguments" rest))
         f)
        ((null? rest)
         (error "curried invoker missing arguments" remaining))
        (else
         (loop (f (car rest)) (cdr rest) (fx- remaining 1)))))))

(define-type (CurriedConvention. @ CallingConvention. arity)
  name: 'curried
  .accepter: (curried-accepter arity)
  .invoker: (curried-invoker arity))

;;; 3. Fixed positional prefix + explicit rest tail convention.
(define-type (RestConvention. @ CallingConvention. required)
  name: 'rest
  .accepter: (lambda (k)
               (lambda args
                 (when (fx< (length args) required)
                   (error "insufficient required arguments" required (length args)))
                 (k args)))
  .invoker: (lambda (fn args)
              (let split ((n required) (rest args) (head '()))
                (if (fx= n 0)
                  (apply fn (append (reverse! head) (list rest)))
                  (split (fx- n 1) (cdr rest) (cons (car rest) head))))))

;;; 4. Full Optional / Keyword / Rest / Curried-Required Convention (LTUO Ch. 9 Hard Exercise).
;; Splits raw call arguments after the required prefix into:
;;   - positional optionals (up to (length optional-defaults), filling missing with defaults)
;;   - keyword/value pairs (starting at the first keyword? datum or after optionals)
;;   - optional trailing rest list (when rest?: #t)
;; Produces a canonical flat list:
;;   (req_1 ... req_m opt_1 ... opt_p kw-alist)           when rest?: #f
;;   (req_1 ... req_m opt_1 ... opt_p kw-alist rest-list) when rest?: #t
(def (parse-convention-args (raw : :list)
                            (required : :fixnum)
                            (optional-defaults : :list)
                            (keyword-defaults : :list)
                            (rest? : :boolean)
                            (allow-other-keys? : :boolean)) => :list
  ;; 1. Extract mandatory positional arguments.
  (let req-loop ((n required) (tail raw) (req-acc '()))
    (if (fx> n 0)
      (begin
        (when (null? tail)
          (error "insufficient required arguments" required (length raw)))
        (req-loop (fx- n 1) (cdr tail) (cons (car tail) req-acc)))
      (let* ((req-args (reverse! req-acc))
             (has-kws? (or (pair? keyword-defaults) allow-other-keys?)))
        ;; 2. Extract optional positional arguments (stopping early on keyword? when keywords enabled).
        (let opt-loop ((defs optional-defaults) (t tail) (opt-acc '()))
          (cond
            ((null? defs)
             (let ((opt-args (reverse! opt-acc)))
               ;; 3. Extract keyword/value pairs and/or rest arguments.
               (if has-kws?
                 (let kw-loop ((r t) (supplied '()) (rest-acc '()))
                   (cond
                     ((null? r)
                      (let* ((supplied-rev (reverse! supplied))
                             (resolved-kws
                              (let build-kws ((kd keyword-defaults) (acc '()))
                                (if (null? kd)
                                  (let ((base (reverse! acc)))
                                    (if allow-other-keys?
                                      (append base
                                              (filter (lambda (p) (not (assq (car p) keyword-defaults)))
                                                      supplied-rev))
                                      base))
                                  (let* ((kw (caar kd))
                                         (def-val (cdar kd))
                                         (hit (assq kw supplied-rev)))
                                    (build-kws (cdr kd)
                                               (cons (cons kw (if hit (cdr hit) def-val)) acc)))))))
                        (if rest?
                          (append req-args opt-args (list resolved-kws (reverse! rest-acc)))
                          (append req-args opt-args (list resolved-kws)))))
                     ((keyword? (car r))
                      (let ((kw (car r)))
                        (when (null? (cdr r))
                          (error "missing value for keyword argument" kw))
                        (unless (or allow-other-keys? (assq kw keyword-defaults))
                          (error "unknown keyword argument" kw))
                        (kw-loop (cddr r)
                                 (if (assq kw supplied) supplied (cons (cons kw (cadr r)) supplied))
                                 rest-acc)))
                     (rest?
                      (kw-loop (cdr r) supplied (cons (car r) rest-acc)))
                     (else
                      (error "unexpected excess positional argument" (car r)))))
                 (begin
                   (when (and (not rest?) (pair? t))
                     (error "excess positional arguments" t))
                   (if rest?
                     (append req-args opt-args (list '() t))
                     (append req-args opt-args (list '())))))))
            ((or (null? t) (and has-kws? (keyword? (car t))))
             ;; Fill remaining optionals from defaults.
             (opt-loop (cdr defs) t (cons (car defs) opt-acc)))
            (else
             (opt-loop (cdr defs) (cdr t) (cons (car t) opt-acc)))))))))

(def (make-opt-kw-accepter (required : :fixnum)
                           (optional-defaults : :list)
                           (keyword-defaults : :list)
                           (rest? : :boolean)
                           (allow-other-keys? : :boolean)
                           (curried-required? : :boolean)) => :procedure
  (if curried-required?
    (lambda (k)
      (let build ((remaining required) (req-acc '()))
        (if (fx= remaining 0)
          (let ((prefix (reverse! req-acc)))
            (lambda tail-args
              (k (parse-convention-args (append prefix tail-args)
                   required optional-defaults keyword-defaults rest? allow-other-keys?))))
          (lambda (arg)
            (build (fx- remaining 1) (cons arg req-acc))))))
    (lambda (k)
      (lambda args
        (k (parse-convention-args args
             required optional-defaults keyword-defaults rest? allow-other-keys?))))))

;; Invoker passes canonical arguments cleanly into the method:
;; - When curried-required?: #f, calls (apply fn (append positional [rest] kw-alist-as-flat-or-alist))
;;   Specifically: positional args (required + optionals), followed by kw-alist (or rest when rest?: #t).
;;   Methods receive (req ... opt ... kw-alist) or (req ... opt ... kw-alist rest-list), or when
;;   curried-required?: #t: (((fn req1) req2) ... opt ... kw-alist [rest-list]).
(def (make-opt-kw-invoker (required : :fixnum) (curried-required? : :boolean)) => :procedure
  (if curried-required?
    (lambda (fn args)
      (let loop ((f fn) (rest args) (n required))
        (if (fx= n 0)
          (apply f rest)
          (begin
            (when (null? rest)
              (error "curried invoker missing required argument" n))
            (loop (f (car rest)) (cdr rest) (fx- n 1))))))
    (lambda (fn args)
      (apply fn args))))

(define-type (OptionalKeywordConvention. @ CallingConvention.
                                         required optional-defaults keyword-defaults
                                         rest? allow-other-keys? curried-required?)
  name: 'optional-keyword
  .accepter: (make-opt-kw-accepter required optional-defaults keyword-defaults
                                   rest? allow-other-keys? curried-required?)
  .invoker: (make-opt-kw-invoker required curried-required?))

(def (make-optional-keyword-convention (required : :fixnum)
                                       optional-defaults: (optional-defaults '())
                                       keywords: (keywords '())
                                       rest?: (rest? #f)
                                       allow-other-keys?: (allow-other-keys? #f)
                                       curried-required?: (curried-required? #f))
  (unless (and (fixnum? required) (fx>= required 0))
    (error "required arity must be a non-negative fixnum" required))
  (unless (list? optional-defaults)
    (error "optional-defaults must be a list" optional-defaults))
  (unless (and (list? keywords)
               (andmap (lambda (p) (and (pair? p) (keyword? (car p)))) keywords))
    (error "keywords must be an alist of (keyword . default)" keywords))
  (unless (and (boolean? rest?) (boolean? allow-other-keys?) (boolean? curried-required?))
    (error "convention flags must be Booleans"))
  (.cc OptionalKeywordConvention.
       required: required
       optional-defaults: (map identity optional-defaults)
       keyword-defaults: (map (lambda (p) (cons (car p) (cdr p))) keywords)
       rest?: rest?
       allow-other-keys?: allow-other-keys?
       curried-required?: curried-required?))

(def (call-with-convention (convention : object) (fn : :procedure) (args : :list))
  (unless (calling-convention? convention)
    (error "expected CallingConvention" convention))
  ((.@ convention .invoker) fn args))

;; Wrap any list-accepting dispatcher into the convention's callable surface via .accepter.
(def (adapt-dispatcher (convention : object) (dispatch-on-list : :procedure)) => :procedure
  (unless (calling-convention? convention)
    (error "expected CallingConvention" convention))
  (let (res ((.@ convention .accepter) dispatch-on-list))
    (unless (procedure? res)
      (error "calling convention .accepter must return a procedure" convention res))
    (using (res :- :procedure) res)))
