#!/usr/bin/env -S gxi -:max-heap=2G,debug=q
;;; -*- Gerbil -*-
;;; Standard package declaration; Gerbil owns inputs, dependencies and freshness.
(import :std/build-script
        (only-in :std/make include-gambit-sharp)
        (only-in "support/compile-jobs.ss" call-with-build-jobs))

(export main)

;; Preserve the established compiler backend bound in the official entry.
(let (options (getenv "GAMBOPT" #f))
  (setenv "GAMBOPT" (string-append (if options (string-append options ",") "") "max-heap=2G,debug=q")))

;; Declare library modules without hardcoding C compiler flags; downstream
;; consumers and Gambit own C optimization and host-splitting policy.
(def (library-module name (inputs []) . options)
  (cond
   ((and (null? inputs) (null? options)) name)
   ((null? inputs) [gxc: name options ...])
   (else [gxc: name [extra-inputs: inputs] options ...])))

;; Declare the existing platform-specific linkage for dynamic math symbols.
(def +gerbil-poo-fq-spec+
  (cond-expand
   (darwin
    ;; Gambit loads this AOT module as a Mach-O bundle. Math symbols such as
    ;; pow are resolved from the host runtime when the bundle is loaded.
    (library-module "number/finite-field" [] "-ld-options" "-Wl,-undefined,dynamic_lookup"))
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
    ,(apply library-module "io"
      ["io/bytes.ss" "io/representation.ss" "io/serialization.ss" "io/gambit-writer.ss"]
      (include-gambit-sharp))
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
    "mop/clos/invocation"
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
    "mop/clos/publication"
    "mop/clos/objects"
    "mop/clos/reflection"
    "mop/clos/syntax"
    "mop/clos/descriptors"
    "mop/clos/cache"
    "mop/clos/types"
    "mop"
    "types/parameters"
    "types/syntax"
    "types/relation"
    "types/prototype-types"
    "mop/methods/combination"
    "mop/methods/protocol"
    "mop/methods/conventions"
    "mop/methods/effects"
    "mop/methods/dispatch"
    "mop/methods/specializers"
    "mop/methods/subjective"
    "mop/methods/orthogonal"
    "mop/methods/families"
    "mop/methods/family-contracts"
    "mop/methods/dictionaries"
    "mop/methods/retroactive"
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
    ,(library-module "number" ["number/modular.ss" "number/exponentiation.ss"])
    "object/prototype-map"
    ,(apply library-module "object/slot-layout" [] (include-gambit-sharp))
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
    ,(library-module "object" ["object/representation.ss" "object/construction.ss" "object/slot-values.ss" "object/observation.ss" "object/slot-access.ss" "object/operations.ss" "object/syntax.ss" "object/mutation.ss"])
    "number/polynomial"
    "mop/prototype-composition"
    "table/rationaldict"
    ;; std/make tracks the standard includes as explicit compiler inputs.
    ,(library-module "table"
      ["table/iterator.ss" "table/observation.ss" "table/io.ss" "table/validation.ss"
       "table/delta.ss" "table/fold.ss" "table/translation.ss"
       "table/protocol.ss" "table/focus.ss" "table/mapping.ss" "table/styles.ss" "table/sets.ss" "table/indexes.ss" "table/order.ss"])
    ,(library-module "trie" ["trie/representation.ss" "trie/changes.ss" "trie/protocol.ss" "trie/types.ss"])
    ,(library-module "type"
      ["types/sequences.ss" "types/scalar-codecs.ss" "types/combinations.ss"
       "types/pairs.ss" "types/optional.ss" "types/associative.ss"
       "types/nominal.ss" "types/optics.ss" "types/record.ss"
       "types/sum.ss" "types/interfaces.ss"])))

(def build
  (let ()
    (defbuild-script +gerbil-poo-build-spec+)
    main))

(def (main . options)
  (when (or (null? options) (equal? (car options) "compile"))
    (displayln "BUILD-CONCURRENCY root-configured-cores=" (getenv "GERBIL_BUILD_CORES" "0")))
  (call-with-build-jobs (cut apply build options)))
