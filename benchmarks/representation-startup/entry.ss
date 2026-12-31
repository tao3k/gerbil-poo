;;; Shared POO foundation with standard on-demand business-module initialization.
(import (only-in :gerbil/runtime/loader list-modules)
        (runtime: :std/crypto/digest)
        (only-in :clan/poo/io module-action)
        (runtime: :clan/poo/fun)
        (runtime: :clan/poo/types/object-contract))

(export main)
;; Link the common observation and value-admission foundation. Business modules remain ordinary compiled
;; plugins: the same module and explicit binding can be called by gxi or this exe.
;; No import-time enumeration, custom search path or entry registry is installed.
;; Compiled measurement plugins require the standard digest FFI module in the
;; executable dependency graph; the compiler owns its linkage and initialization.
(def (main module binding . arguments)
  (let (before (list-modules))
    (display "MODULE-ENTRY ")
    (write (vector (and (assoc module before) #t)
      (andmap (lambda (id) (let (entry (assoc id before)) (and entry (eq? (cdr entry) 'builtin))))
        '("clan/poo/object" "clan/poo/mop/prototype" "clan/poo/fun"))
      (length before)))
    (newline) (force-output))
  ((module-action module (string->symbol binding)) arguments))
