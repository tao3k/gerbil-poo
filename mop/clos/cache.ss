;;; -*- Gerbil -*-
;;; SPDX-FileCopyrightText: 2026 tao3k team and Contributors
;;;
;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later

;;; Call-local CLOS pure-dispatch verification cache, carrier purity proofs,
;;; and post-body live list-spine verification.

(import :clan/poo/object
        :clan/poo/object/read-projection
        (only-in :clan/poo/object/slot-observation
                 %slot-read-active? slot-read-observers-compatible?))

(export (struct-out pure-dispatch-cache)
        %clos-pure-dispatch-cache
        %quiet-clos-dispatch?
        %start-pure-dispatch-cache
        %enter-clos-body!
        %revoke-pure-dispatch-cache!
        cached-pure-object?
        pure-class-carrier?
        pure-method-carrier?
        pure-generic-carrier?
        ensure-post-body-purity!
        pure-bucket-hit?
        pure-bucket-put
        cached-methods-spine?
        effective-method-post-body-valid?)

(extern namespace: clan/poo/object
        %prepared-vector-slot-ref
        %prepared-vector-slots-ref
        %object-all-constant-slots?
        %object-direct-constant-slots?)
(extern namespace: clan/poo/object/state %object-mutation-epoch)
(extern namespace: clan/poo/object/slot-observation %borrow-owned-list)

;; Call-local pure-dispatch verification cache. Active during quiet, hook-free
;; CLOS dispatch when all core CLOS type declarations retain their initial stock
;; revisions. Before method-body entry, all validated carriers hit directly.
;; After method-body entry (%enter-clos-body!), hits remain valid ONLY when
;; (%object-mutation-epoch) is unchanged (zero POO mutations anywhere in memory),
;; every cached graph node was verified pure-constant (zero computed slots /
;; protocol hooks), and ClosEffectiveMethod checks its live list spines against
;; any raw pair tampering (set-car!/set-cdr!). Protocol hooks and long-form
;; builders permanently revoke the cache via %revoke-pure-dispatch-cache!.
(defstruct pure-dispatch-cache
  ((active? :- :boolean)
   (body-entered? :- :boolean)
   (purity-checked? :- :boolean)
   (all-constant? :- :boolean)
   (epoch :- :fixnum)
   (generic-obj :- (Maybe object)) (generic-rev :- (Maybe :fixnum))
   (effective-obj :- (Maybe object)) (effective-rev :- (Maybe :fixnum))
   (effective-pure? :- :boolean)
   methods (methods-count :- :fixnum)
   classes (classes-count :- :fixnum)
   states (states-count :- :fixnum))
  final: #t)

(def %clos-pure-dispatch-cache (make-parameter #f))

(def (%quiet-clos-dispatch?) => :boolean
  (if (and (not (%slot-read-active?))
           (slot-read-observers-compatible? '())
           (not (current-owned-read-open-guard)))
    #t #f))

(def (%start-pure-dispatch-cache) => pure-dispatch-cache
  (make-pure-dispatch-cache #t #f #f #t (%object-mutation-epoch) #f #f #f #f #f '() 0 '() 0 '() 0))

(def (%enter-clos-body!) => :void
  (let (cache (%clos-pure-dispatch-cache))
    (when cache
      (using (cache :- pure-dispatch-cache)
        (set! cache.body-entered? #t))))
  (void))

(def (%revoke-pure-dispatch-cache!) => :void
  (let (cache (%clos-pure-dispatch-cache))
    (when cache
      (using (cache :- pure-dispatch-cache)
        (set! cache.active? #f))))
  (void))

(def clos-class-validated-slots
  '(identity direct-superclasses direct-slots default-initargs generation
    slot-missing-handler slot-unbound-handler direct-subclasses
    redefinition-update-handler different-class-update-handler
    documentation metaclass))

(def clos-direct-slot-validated-slots
  '(identity allocation initargs initfunction readers writers documentation))

;; SMP-locked weak-keyed revision cache of verified pure-constant CLOS carriers
;; (maps obj -> revision at which obj + its direct descriptor subtree had zero
;; computed slots / protocol hooks). Checked lazily ONLY on post-body hits so
;; 1-method, long-combination, and reflection calls pay zero purity-scan cost.
(def pure-carrier-revisions
  (make-hash-table-eq weak-keys: #t lock: (make-mutex 'pure-carrier-revisions)))

(def (cached-pure-object? (obj : object) (verify : :procedure)) => :boolean
  (let ((rev (object-revision obj)))
    (if (eq? (hash-get pure-carrier-revisions obj) rev)
      #t
      (let (ok (verify obj))
        (when (and ok (eq? (object-revision obj) rev))
          (hash-put! pure-carrier-revisions obj rev))
        (if ok #t #f)))))

(def (pure-class-carrier? (cls : object)) => :boolean
  (cached-pure-object? cls
    (lambda (c)
      (and (%object-direct-constant-slots? c clos-class-validated-slots)
           (let (slots (%borrow-owned-list (%prepared-vector-slot-ref c 'direct-slots)))
             (or (not (list? slots))
                 (andmap (lambda (ds)
                           (and (object? ds)
                                (%object-direct-constant-slots? ds clos-direct-slot-validated-slots)))
                         slots)))))))

(def (pure-method-carrier? (m : object)) => :boolean
  (cached-pure-object? m
    (lambda (meth)
      (and (%object-all-constant-slots? meth)
           (let ((ll (%prepared-vector-slot-ref meth 'lambda-list))
                 (specs (%borrow-owned-list (%prepared-vector-slot-ref meth 'specializers))))
             (and (or (not ll) (and (object? ll) (%object-all-constant-slots? ll)))
                  (list? specs)
                  (andmap (lambda (sp)
                            (and (object? sp) (%object-all-constant-slots? sp)
                                 (let (k (%prepared-vector-slot-ref sp 'kind))
                                   (or (not (eq? k 'class))
                                       (let (tgt (%prepared-vector-slot-ref sp 'target))
                                         (and (object? tgt) (pure-class-carrier? tgt)))))))
                          specs)))))))

(def (pure-generic-carrier? (gf : object)) => :boolean
  (cached-pure-object? gf
    (lambda (g)
      (and (%object-all-constant-slots? g)
           (let ((ll (%prepared-vector-slot-ref g 'lambda-list))
                 (ms (%borrow-owned-list (%prepared-vector-slot-ref g 'methods))))
             (and (object? ll) (%object-all-constant-slots? ll)
                  (list? ms) (andmap pure-method-carrier? ms)))))))

(def (pure-bucket-all? bucket (pred : :procedure)) => :boolean
  (if (hash-table? bucket)
    (not (hash-find (lambda (k _v) (not (pred k))) bucket))
    (let loop ((rest bucket))
      (or (null? rest)
          (and (pred (caar rest)) (loop (cdr rest)))))))

(def (ensure-post-body-purity! (cache :- pure-dispatch-cache)) => :boolean
  (if cache.purity-checked?
    cache.all-constant?
    (let* ((gf cache.generic-obj)
           (ok (and (or (not gf) (pure-generic-carrier? gf))
                    (pure-bucket-all? cache.methods pure-method-carrier?)
                    (pure-bucket-all? cache.classes pure-class-carrier?)
                    (pure-bucket-all? cache.states
                      (lambda (st) (cached-pure-object? st %object-all-constant-slots?))))))
      (set! cache.all-constant? (if ok #t #f))
      (set! cache.purity-checked? #t)
      cache.all-constant?)))

(def (pure-bucket-hit? bucket candidate rev) => :boolean
  (if (hash-table? bucket)
    (eq? (hash-get bucket candidate) rev)
    (let loop ((rest bucket))
      (and (pair? rest)
           (let (entry (car rest))
             (if (eq? (car entry) candidate)
               (eq? (cdr entry) rev)
               (loop (cdr rest))))))))

(def (pure-bucket-put bucket (count :- :fixnum) candidate rev)
  (cond
    ((hash-table? bucket)
     (hash-put! bucket candidate rev)
     (values bucket count))
    ((fx>= count 8)
     (let (tbl (make-hash-table-eq))
       (let loop ((rest bucket))
         (unless (null? rest)
           (let (entry (car rest))
             (hash-put! tbl (car entry) (cdr entry)))
           (loop (cdr rest))))
       (hash-put! tbl candidate rev)
       (values tbl (fx+ count 1))))
    (else
     (values (cons (cons candidate rev) bucket) (fx+ count 1)))))

;; Cycle-safe and improper-list-safe spine verification for ClosEffectiveMethod
;; method lists: checks proper list? first (Floyd cycle check) then verifies
;; every method hits the pure-dispatch methods bucket at its live revision.
(def (cached-methods-spine? (cache :- pure-dispatch-cache) xs) => :boolean
  (if (and (list? xs)
           (let loop ((rest xs))
             (or (null? rest)
                 (let (m (car rest))
                   (and (object? m)
                        (pure-bucket-hit? cache.methods m (object-revision m))
                        (loop (cdr rest)))))))
    #t #f))

;; Post-body ClosEffectiveMethod validation fast path: verifies that the
;; carrier is pure-constant (memoized call-locally on `cache.effective-pure?`
;; with zero global lock traffic) and reads all 8 prepared slots in one batch
;; to verify none of its raw Scheme list spines were tampered with.
(def (effective-method-post-body-valid? (cache :- pure-dispatch-cache) (em : object)) => :boolean
  (if (and (or cache.effective-pure?
               (and (%object-all-constant-slots? em)
                    (begin (set! cache.effective-pure? #t) #t)))
           (let-values (((g args ar) (%prepared-vector-slots-ref em 'generic 'arguments 'around)))
             (and (object? g)
                  (eq? g cache.generic-obj)
                  (eq? (object-revision g) cache.generic-rev)
                  (list? args)
                  (cached-methods-spine? cache ar)
                  (let-values (((bf pr af) (%prepared-vector-slots-ref em 'before 'primary 'after)))
                    (and (cached-methods-spine? cache bf)
                         (cached-methods-spine? cache pr)
                         (cached-methods-spine? cache af)
                         (let-values (((gs ex _g2) (%prepared-vector-slots-ref em 'groups 'executor 'generic)))
                           (and (list? gs)
                                (or (not ex) (procedure? ex)))))))))
    #t #f))
