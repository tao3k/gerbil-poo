(defstruct %mapped-iterator
  ((source :- Iterator) (transform :- :procedure) (guard :- (Maybe :procedure)))
  final: #t)
;; Pull through the standard Iterator exactly once; preserve EOF without mapping it.
(def (%mapped-next (source :- Iterator) (transform :- :procedure))
  (def value (source.next!))
  (if (eq? value #!eof) #!eof (transform value)))
(implement Iterator %mapped-iterator
  (next! (lambda (self)
    (using (self :- %mapped-iterator)
      (if self.guard
        (using (guard self.guard :- :procedure)
          (guard (lambda () (%mapped-next self.source self.transform))))
        (%mapped-next self.source self.transform))))))
(seal-class! %mapped-iterator::t)

;; Optional guards cover the complete pull, even EOF. Ordinary iterator mapping
;; keeps its original unguarded path and allocates no per-pull guard thunk.
(def (iterator-map (transform : :procedure) source (guard :? :procedure := #f))
  (Iterator (%mapped-iterator (iter source) transform guard)))
