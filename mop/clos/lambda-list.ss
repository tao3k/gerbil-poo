;;; -*- Gerbil -*-
;;; SPDX-FileCopyrightText: 2026 tao3k team and Contributors
;;;
;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later

;;; Functional argument binding helpers for hygienically lowered CLOS methods.

(import :clan/poo/object
        (only-in :std/list/list drop)
        "funcs.ss")

(export clos-positional-supplied? clos-positional-argument
        clos-rest-arguments clos-key-argument
        clos-method-combination-options-valid?
        clos-combination-required-argument
        clos-combination-optional-supplied?
        clos-combination-optional-argument
        clos-combination-rest-arguments
        clos-combination-key-argument)

(def (clos-positional-supplied? (arguments : :list) (index : :fixnum)) => :boolean
  (if (< index (length arguments)) #t #f))

(def (clos-positional-argument (arguments : :list) (index : :fixnum) (default-value : :procedure))
  (if (clos-positional-supplied? arguments index)
    (list-ref arguments index)
    (default-value)))

(def (clos-rest-arguments (arguments : :list) (start : :fixnum))
  (drop arguments (min start (length arguments))))

(def (clos-key-argument (arguments : :list) (start : :fixnum) name)
  (call-with-values
   (lambda ()
     (clos-initarg-ref (clos-rest-arguments arguments start) name))
   cons))

(def (clos-method-combination-options-valid?
      (arguments : :list) (required : :fixnum) (optional : :fixnum)
      (rest? : :boolean) (key? : :boolean) (keys : :list) (allow-other-keys? : :boolean)) => :boolean
  (let* ((count (length arguments))
         (start (+ required optional))
         (open-tail? (or rest? key?)))
    (if (and (>= count required)
             (or open-tail? (<= count start))
             (or (not key?)
                 (let* ((tail (clos-rest-arguments arguments start))
                        (valid-index (clos-identity-index keys)))
                   (and (clos-initarg-list? tail)
                        (or allow-other-keys?
                            (and (clos-allow-other-keys? tail) #t)
                            (not
                             (clos-first-invalid-initarg
                              tail valid-index
                              clos-allow-other-keys-name?)))))))
      #t #f)))

(def (clos-combination-required-argument generic (arguments : :list) (index : :fixnum))
  (let (generic-required (.ref (.ref generic 'lambda-list) 'required))
    (if (and (< index generic-required) (< index (length arguments)))
      (list-ref arguments index)
      #f)))

(def (clos-combination-optional-supplied? generic (arguments : :list) (index : :fixnum)) => :boolean
  (let* ((lambda-list (.ref generic 'lambda-list))
         (required (.ref lambda-list 'required))
         (optional (.ref lambda-list 'optional))
         (position (+ required index)))
    (if (and (< index optional) (< position (length arguments))) #t #f)))

(def (clos-combination-optional-argument generic (arguments : :list) (index : :fixnum) (default : :procedure))
  (if (clos-combination-optional-supplied? generic arguments index)
    (list-ref arguments (+ (.ref (.ref generic 'lambda-list) 'required) index))
    (default)))

(def (clos-combination-rest-arguments generic (arguments : :list))
  (let (lambda-list (.ref generic 'lambda-list))
    (clos-rest-arguments
     arguments (+ (.ref lambda-list 'required) (.ref lambda-list 'optional)))))

(def (clos-combination-key-argument generic (arguments : :list) name)
  (let (lambda-list (.ref generic 'lambda-list))
    (clos-key-argument
     arguments (+ (.ref lambda-list 'required) (.ref lambda-list 'optional))
     name)))
