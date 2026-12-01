#!/usr/bin/env -S gxi -:max-heap=2G,debug=q
;;; Standard package declaration; Gerbil owns inputs, dependencies and freshness.
(export main project-build-source)
(import :std/build-script (only-in :std/source this-source-file)
        (only-in :std/make include-gambit-sharp append-options)
        (only-in "support/compile-jobs.ss" call-with-build-jobs))
;; Preserve the established compiler backend bound in the official entry.
(let (options (getenv "GAMBOPT" #f))
  (setenv "GAMBOPT" (string-append (if options (string-append options ",") "") "max-heap=2G,debug=q")))
;; Use the package root for benchmark build specs that include sibling modules.
(def project-build-file (this-source-file))
(defrules project-build-source () ((_ . _) project-build-file))
;; Split large Gambit-generated C procedures at 512 labels by default so GCC
;; does not exceed max-gcse-memory or emit -Wdisabled-optimization warnings.
;; Do not hardcode -O2 here; Gambit and callers own the C optimization level
;; (overrideable via GERBIL_POO_CC_OPTIONS).
(def +default-cc-options+
  (or (getenv "GERBIL_POO_CC_OPTIONS" #f)
      "-D___SINGLE_HOST_LIMIT=512"))

;; Declare one production C policy through standard make. Explicit inputs keep
;; compiler policy and each module's existing included sources in freshness checks.
(def (production-module name (inputs []) (cc-options "") . options)
  (let ((flags (append-options +default-cc-options+ cc-options)))
    (if (equal? flags "")
      [gxc: name [extra-inputs: (cons "build.ss" inputs)] options ...]
      [gxc: name [extra-inputs: (cons "build.ss" inputs)]
        "-cc-options" flags options ...])))

(def (production-spec spec)
  (if (string? spec) (production-module spec) spec))

;; Declare the existing platform-specific linkage for dynamic math symbols.
(def +gerbil-poo-fq-spec+
  (cond-expand
   (darwin
    ;; Gambit loads this AOT module as a Mach-O bundle. Math symbols such as
    ;; pow are resolved from the host runtime when the bundle is loaded.
    (production-module "number/finite-field" [] "" "-ld-options" "-Wl,-undefined,dynamic_lookup"))
   (else "number/finite-field")))

(def +gerbil-poo-build-spec+
  `("brace"
    "support/base"
    "support/index"
    "support/debug"
    "support/io"
    "support/json"
    "support/list"
    "support/option"
    "support/rationaldict"
    "support/repr"
    "support/syntax"
    "support/object-syntax"
    "support/testing"
    "graph/closure"
    "graph/cyclic-publication"
    "support/cli"
    "debug"
    ,+gerbil-poo-fq-spec+
    "recursive/evaluation"
    "recursive/cache"
    "recursive/handling"
    "fun"
    ,(apply production-module "io"
      ["io/bytes.ss" "io/representation.ss" "io/serialization.ss" "io/gambit-writer.ss"]
      "" (include-gambit-sharp))
    "types/validation-rebinding"
    "types/value-diagnostics"
    "types/class-validation"
    "types/function-signature"
    "mop/prototype"
    "object/read-projection"
    "mop/clos/class-declaration-ir"
    "mop/clos/classes"
    "mop/clos/declaration-ir"
    "mop/clos/declaration-ir-core"
    "mop/clos/dispatch"
    "mop/clos/evolution"
    "mop/clos/funcs"
    "mop/clos/generic-evolution"
    "mop/clos/generic-syntax"
    "mop/clos/instance-state"
    "mop/clos/lambda-list"
    "mop/clos/lifecycle"
    "mop/clos/load-form"
    "mop/clos/method-bundle-syntax"
    "mop/clos/method-combination"
    "mop/clos/method-combination-declaration-ir"
    "mop/clos/model"
    "mop/clos/profile"
    "mop/clos/objects"
    "mop/clos/reflection"
    "mop/clos/syntax"
    "mop/clos/types"
    "mop"
    "types/parameters"
    "types/syntax"
    "types/relation"
    "types/prototype-types"
    "mop/methods/combination"
    "mop/methods/dispatch"
    "mop/methods/extension"
    "mop/declarative-metadata"
    "types/validation"
    "types/variant-validation"
    "types/optional-validation"
    "types/object-contract"
    "recursive/validation"
    "recursive/topology"
    "recursive/staging"
    "recursive/publication"
    "recursive/approvals"
    "recursive/coordination"
    "mop/generic-family"
    "mop/contract-family"
    "graph/computation"
    "graph/schedule"
    "graph/component/revision"
    "graph/component/publication"
    "graph/component/joint"
    "mop/generalized-prototype"
    "graph/construction"
    "graph/staged-publication"
    ,(production-module "number" ["number/modular.ss" "number/exponentiation.ss"])
    "object/prototype-map"
    ,(apply production-module "object/slot-layout" [] "" (include-gambit-sharp))
    "object/read-route"
    "object/slot-observation"
    "object/state"
    "mop/meta-prototype"
    "object/declaration"
    "recursive/declaration"
    "mop/methods/declaration"
    "mop/generalized-declaration"
    "mop/lens-laws"
    "mop/generalized-closure"
    "mop/focused-closure"
    "graph/feedback/closure"
    "graph/feedback/cache"
    "graph/feedback/builder"
    "graph/scc"
    "graph/feedback"
    "object/reflection"
    ,(production-module "object" ["object/representation.ss" "object/construction.ss" "object/slot-values.ss" "object/observation.ss" "object/slot-access.ss" "object/operations.ss" "object/syntax.ss" "object/mutation.ss"])
    "number/polynomial"
    "mop/prototype-composition"
    "table/rationaldict"
    ;; std/make tracks the standard includes as explicit compiler inputs.
    ,(production-module "table"
      ["table/iterator.ss" "table/observation.ss" "table/io.ss" "table/validation.ss"
       "table/delta.ss" "table/fold.ss" "table/translation.ss"
       "table/protocol.ss" "table/focus.ss" "table/mapping.ss" "table/styles.ss" "table/sets.ss" "table/indexes.ss" "table/order.ss"])
    ,(production-module "trie" ["trie/representation.ss" "trie/changes.ss" "trie/protocol.ss" "trie/types.ss"])
    ,(production-module "type"
      ["types/sequences.ss" "types/scalar-codecs.ss" "types/combinations.ss"
       "types/pairs.ss" "types/optional.ss" "types/associative.ss" "types/sum.ss"
       "types/gerbil-types.ss"])))

(def build
  (let ()
    (defbuild-script (map production-spec +gerbil-poo-build-spec+))
    main))

(def (main . options)
  (when (or (null? options) (equal? (car options) "compile"))
    (displayln "BUILD-CONCURRENCY root-configured-cores=" (getenv "GERBIL_BUILD_CORES" "0")))
  (call-with-build-jobs (cut apply build options)))
