;;-*- Gerbil -*-
;;; More types on top of POO and its MOP

(import
  (prefix-in (only-in :gerbil/core @method Maybe U deftype match) core.)
  (for-syntax :gerbil/expander)
  (only-in :gerbil/runtime/mop class-type? class-instance? class-type-final? class-type-slot-list
           class-type-id class-type-name class-type-struct? subclass? struct-copy new-instance
           make-class-slot-accessor make-class-slot-mutator)
  (only-in :gerbil/runtime/interface interface-descriptor? interface-descriptor-type
           interface-descriptor-methods interface-instance-object satisfies?)
  (only-in :gerbil/runtime/hash HashTable::interface)
  (only-in :std/assert assert!)
  :std/interface
  :std/iter
  (only-in :std/vector/u8vector big uint->u8vector u8vector->uint)
  (only-in :std/vector/vector vector-for-each/index)
  (only-in :std/hash/misc hash-key-value-map hash-ensure-ref)
  (only-in :std/list/list pop! map-in-order append-map)
  (only-in :std/list/list-builder with-list-builder)
  (only-in :std/list/alist acons plist->alist)
  (only-in :std/list/walist walist WrappedAList? walist->list)
  (only-in :std/number/misc n-bits->n-u8)
  (only-in :std/encoding/hex hex-decode hex-encode)
  (only-in :std/func compose)
  ./types/value-diagnostics
  ./types/validation
  ./types/variant-validation
  ./types/optional-validation
  (only-in ./support/base λ invalid ignore-errors)
  (only-in ./support/option Some Some? Some-value)
  (only-in ./support/io u8vector<-<-marshal <-u8vector<-unmarshal write-u8vector*
           write-uint-u8vector read-uint-u8vector unmarshal-n-u8)
  (only-in ./support/json json-normalize string<-json json<-string)
  (only-in ./object object .@ .ref .ref/object object<-alist .slot? .slot?/object .all-slots .all-slots/object
           .call .cc .o .putslot! seal-object! object::t object?
           object-revision object-revision/object object-instantiated? object-instantiated?/object
           compute-precedence-list!)
  (only-in ./mop/prototype define-type Type Type. Class. Any Bool Object Lens lens-of-get-set
           MonomorphicObject. MonomorphicObject ObjectObject Function. Function CaseFunction Fun
           TypeError TypeError? raise-type-error validate element? :sexp sexp<- json<- <-json)
  (only-in ./number UInt UIntN Real Integer)
  (only-in ./brace @method)
  (only-in ./io methods.bytes<-marshal methods.marshal<-bytes
           methods.marshal<-fixed-length-bytes methods.string<-json
           marshal unmarshal string<- <-string))

(export (except-out #t %owned-list-slot-spec %ref-owned-list object .ref/object .slot?/object .all-slots/object
                    object-revision/object object-instantiated?/object)
        (interface-out PooObject PooType PooCodec PooLens PooPrism)
        Any Bool Object MonomorphicObject. MonomorphicObject ObjectObject
        Function. Function CaseFunction Fun
        Type Type. define-type element? validate TypeError TypeError? raise-type-error
        Lens lens-of-get-set
        :sexp sexp<- json<- <-json)

(include "types/sequences.ss")

(include "types/scalar-codecs.ss")

(include "types/combinations.ss")

(include "types/pairs.ss")

(include "types/optional.ss")

(include "types/associative.ss")

(include "types/nominal.ss")

(include "types/optics.ss")

(include "types/record.ss")

(include "types/sum.ss")

(include "types/interfaces.ss")
