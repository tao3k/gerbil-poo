;;; Native source-bound I/O study; no Lean checkout or custom timing interpreter.
(import (prefix-in ./metadata-paired-suite paired.) ./factory-cases)

(export main read-study)
;; Run one fixed complete study and restore the previous driver configuration.
(def (main binary timeout output)
  (paired.with-study specification (lambda () (paired.main binary timeout output))))
;; Re-admit a complete receipt against current source and executable identities.
(def (read-study path)
  (paired.with-study specification (lambda () (paired.read-study path))))
