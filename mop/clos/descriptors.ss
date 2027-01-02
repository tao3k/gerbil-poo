;;; -*- Gerbil -*-
;;; SPDX-FileCopyrightText: 2026 tao3k team and Contributors
;;;
;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later

;;; Core scalar predicates and leaf value descriptors shared across CLOS types.

(import :clan/poo/object
        (only-in :clan/poo/types/class-validation required-slots?)
        (only-in :clan/poo/mop/prototype prototype-instance? define-type Type. element?))

(export ClosType. clos-prototype
        natural? symbol-or-false? any-value? procedure-or-false?
        string-or-false? symbol-list? allocation?
        ClosSlotCell ClosMopProfile ClosFailure ClosFailure. ClosUnboundSlotFailure)

(def ClosType. Type.)

(def (clos-prototype type-value kind-value)
  (.o (.type := type-value) (kind := kind-value) (schema := 'v1)))

(def (natural? value) => :boolean
  (and (exact-integer? value) (>= value 0)))

(def (symbol-or-false? value) => :boolean
  (or (not value) (symbol? value)))

(def (any-value? _value) => :boolean #t)

(def (procedure-or-false? value) => :boolean
  (or (not value) (procedure? value)))

(def (string-or-false? value) => :boolean
  (or (not value) (string? value)))

(def (symbol-list? value) => :boolean
  (if (and (list? value) (andmap symbol? value)) #t #f))

(def (allocation? value) => :boolean
  (if (memq value '(instance class)) #t #f))

(def (clos-slot-cell-element? candidate)
  (and (prototype-instance? (.ref ClosSlotCell 'proto) candidate)
       (required-slots? candidate (bound? boolean?) (value any-value?))))

;;; Slot cells distinguish an unbound slot from a slot whose value is =#f=.
(define-type (ClosSlotCell @ ClosType.)
  proto: (clos-prototype ClosSlotCell 'clos/slot-cell)
  .element?: clos-slot-cell-element?)

(def (clos-mop-profile-element? candidate)
  (and (prototype-instance? (.ref ClosMopProfile 'proto) candidate)
       (required-slots? candidate
         (identity symbol?)
         (version symbol?)
         (status symbol?)
         (operations symbol-list?)
         (dependency-readers symbol-list?)
         (customization-protocols symbol-list?)
         (sealed? boolean?)
         (documentation string-or-false?))))

;;; A MOP profile is a sealed capability inventory.  It exposes no mutable
;;; registry and therefore cannot add a second metaobject dispatch hierarchy.
(define-type (ClosMopProfile @ ClosType.)
  proto: (clos-prototype ClosMopProfile 'clos/mop-profile)
  .element?: clos-mop-profile-element?)

(def (clos-failure-element? candidate)
  (and (prototype-instance? (.ref ClosFailure 'proto) candidate)
       (required-slots? candidate
         (code symbol?)
         (generic any-value?)
         (qualifier any-value?)
         (method any-value?)
         (class symbol-or-false?)
         (slot symbol-or-false?)
         (operation symbol-or-false?))))

;;; Boundary: failures preserve symbolic dispatch context and never retain raw
;;; argument payloads.
(define-type (ClosFailure @ ClosType.)
  proto: (clos-prototype ClosFailure 'clos/failure)
  .element?: clos-failure-element?)

;;; The inherited failure prototype is stable for the lifetime of this module.
;;; Hoist it once so subtype construction does not repeat reflective lookup.
(def ClosFailure. (.ref ClosFailure 'proto))

(def (clos-unbound-slot-failure-element? candidate)
  (and (element? ClosFailure candidate)
       (prototype-instance? (.ref ClosUnboundSlotFailure 'proto) candidate)
       (required-slots? candidate (instance any-value?))))

;;; UNBOUND-SLOT refines the common failure carrier with the exact instance;
;;; the inherited `slot` field is its cell-error name adaptation.
(define-type (ClosUnboundSlotFailure @ ClosFailure)
  proto: (.o (:: @ ClosFailure.)
             .type: ClosUnboundSlotFailure
             kind: 'clos/unbound-slot schema: 'v1)
  .element?: clos-unbound-slot-failure-element?)
