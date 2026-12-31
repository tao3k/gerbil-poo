;;; -*- Gerbil -*-
;;; Option adapters built directly on Gerbil v0.19.1's :std/struct/option.
(import (only-in :std/struct/option
                 Some Some::t make-Some Some? Some-value option?))

(export some some::t make-some some? some-value some-value-set!
        Some Some::t make-Some Some? Some-value
        option? option-ref option-get/default map/option)

(defalias some Some)
(defalias some::t Some::t)
(defalias make-some make-Some)
(defalias some? Some?)
(defalias some-value Some-value)

(def (some-value-set! (opt : Some) val)
  (set! opt.value val))

(def (option-ref x)
  (if (Some? x) (Some-value x) (error "no value" x)))

(def (option-get/default x (default : :procedure := false))
  (if (Some? x) (Some-value x) (default)))

(def (map/option (f : :procedure) x)
  (if (Some? x) (Some (f (Some-value x))) x))
