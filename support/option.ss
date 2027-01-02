;;; -*- Gerbil -*-
;;; Option adapters built directly on Gerbil v0.19.1's :std/struct/option.
(import (prefix-in (only-in :std/struct/option option-ref/else) std.)
        (only-in :std/struct/option
                 SomeOf Some Some::t make-Some Some? Some-value option?))

(export some some::t make-some some? some-value some-value-set!
        SomeOf Some Some::t make-Some Some? Some-value Option
        option? option-ref option-ref/some option-get/default
        map/option map/option/some)

(deftype (Option T) (Maybe (SomeOf T)))

(defalias some Some)
(defalias some::t Some::t)
(defalias make-some make-Some)
(defalias some? Some?)
(defalias some-value Some-value)

(def (some-value-set! (opt : Some) val)
  (set! opt.value val))

(def {T} (option-ref (x : T))
  (if (and x (option? x))
    (std.option-ref/else x false)
    (error "no value" x)))

(defspecializer {T} (option-ref/some (x : (SomeOf T)))
  for: option-ref
  => T
  x.value)

(def (option-get/default x (default : :procedure := false))
  (if (and x (option? x))
    (std.option-ref/else x default)
    (default)))

(def {T} (map/option (f : :procedure) (x : T))
  (if (and x (option? x))
    (Some (f (std.option-ref/else x false)))
    x))

(defspecializer {T} (map/option/some (f : :procedure) (x : (SomeOf T)))
  for: map/option
  => Some
  (Some (f x.value)))
