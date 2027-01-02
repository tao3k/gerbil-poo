;;-*- Gerbil -*-
;; Prototype Object Orientation Functionally, in Gerbil Scheme.
;;
;; Next version of poo, with multiple inheritance and a budding meta-object protocol.
;; See doc/poo.md for documentation

(import
  (prefix-in (only-in Runtime object?) @) ;; Rename it before we shadow it
  (only-in :gerbil/runtime/c3 c4-linearize*)
  (only-in :gerbil/runtime/interface interface-instance? interface-instance-object)
  (prefix-in (only-in :gerbil/runtime/mop object-class find-method make-class-instance) read-runtime.)
  (only-in :gerbil/runtime/table
           symbolic-hash raw-table-ref symbolic-table-ref symbolic-table-set!
           raw-table? raw-table-for-each &raw-table-count &raw-table-table)
  (for-syntax :std/iter
              (only-in :std/list/list push! delete-duplicates/hash)
              (only-in :std/list/list-builder with-list-builder))
  :std/iter
  :std/stxparam
  (only-in :std/error deferror-class Exception)
  (only-in :std/hash/misc hash->list/sort hash-ref/else hash-ensure-modify!)
  (only-in :std/list/list flatten delete-duplicates/hash map-in-order)
  (only-in :std/list/list-builder with-list-builder)
  (only-in :std/string/symbol symbol<?)
  (only-in :std/values first-value)
  (only-in ./support/base λ let-id-rule defonce %graph-table-seed)
  (only-in ./support/object-syntax
           parse-object-options
           deduplicate-slot-identifiers prepare-shared-slot-specs
           prepared-specs-need-slot-scope?
           normalize-slot-specs normalize-slot-specs-for-match)
  ./object/prototype-map
  (only-in ./object/read-route standard-symbol-table-writes?
           %issued-read? %read-issuance)
  ./object/slot-layout
  ./object/slot-observation
  ./object/state)

;; Reexport renamed version of core things we shadow
(export (except-out #t object-record-read object-read-query object-read-bootstrap
                    %call-with-fresh-slot-read-group %admitted-vector-read-fields!
                    object-deliver-value require-object-read-route! object-issued-read-current?
                    call-with-issued-reads %call-with-current-slot-reads %replay-fresh-slot-reads! replay-read-list!
                    active-read-replays issue-object-read %issue-read
                    object-slot-names object-slot-names/object
                    object-slot-present? object-slot-present?/object
                    object-read-key object-read-dependencies object-read-value
                    require-current-read-sweep! %projection-read-visit-index %pure-read-sweep? %read-index-size-effect-free?
                    record-key-field record-dependencies-field record-value-field
                    slot-spec-discards-super? compile-slot-specs prepare-declaration-specifications compute-object-precedence!
                    %prepared-vector-slot-ref %prepared-vector-slot-ref/object
                    %prepared-vector-slots-ref %prepared-vector-slots-ref/object
                    %registered-field-reader
                    %bind-current-slot-reads %prepared-slot-present? %prepared-slot-present?/object
                    %register-slot-dependencies!
                    %with-slot-edit-protection %publish-slot-edits!
                    %put-assigned-slot! %depend-on-object-except-slot!
                    %owned-list-slot-spec %ref-owned-list define-slot-ref
                    %slot-ref-fast-object %slot-ref-slow %ref-owned-list/object %ref-inline-body
                    %fast-present-slot-ref %fast-present-slot-ref/object
                    %fast-present-slot-ref/borrow %fast-present-slot-ref/borrow/object
                    %fast-present-slot-ref-body define-fast-present-slot-ref
                    instance-storage-info instance-native-table
                    %live-object-instance %live-object-instance/object %live-object-layout
                    instantiate-for-demand! compile-slot-funs-for-demand!
                    current-constant-method? live-constant-slot-thunk
                    constant-slot-thunk-factory make-constant-slot-thunk constant-slot-thunk-code constant-slot-thunk?
                    entries-all-constant? %object-all-constant-slots? %object-direct-constant-slots?
                    instantiate-with-preparation!
                    prepare-slot-values publish-preparation! compile-slot-funs-with!)
        @object?)

(include "object/representation.ss")
(include "object/construction.ss")

(include "object/slot-values.ss")
;; Receiver-bound observations share this module's object/Slot authority.
(include "object/observation.ss")

(include "object/slot-access.ss")

(include "object/operations.ss")

(include "object/syntax.ss")

(include "object/mutation.ss")
