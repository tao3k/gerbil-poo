(import (only-in ./closure-suite read-study))

(export main)
(def (main path)
  (defvalues (header rows) (read-study path))
  (displayln "CLOSURE-NATIVE-STUDY-OK rows=" (length rows)))
