;;; Reuse the strict source-bound paired driver, including EOF and failure admission.
(import (prefix-in ./metadata-paired-suite paired.) ./generalized-cases)

(export main read-study)
;; Execute the fixed generalized descriptor; dynamic scope cannot leak into metadata.
(def (main binary timeout output)
  (paired.with-study specification (lambda () (paired.main binary timeout output))))
;; Re-admit the complete native receipt against current source/binary identities.
(def (read-study path)
  (paired.with-study specification (lambda () (paired.read-study path))))
