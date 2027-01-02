;;; Deterministic JSON adapters for POO types.

(import :std/encoding/json)

(export string<-json json<-string json-normalize)

(def %json-write-options (JSONWriteOptions sort-keys: #t))
(def %json-read-options
  (JSONReadOptions key-as-symbol: #f
                   array-as-vector: #f
                   object-as-hash: #t))

(def (string<-json value)
  (json->string value %json-write-options))

(def (json<-string (text : :string))
  ;; POO's Class and Slot decoders use the HashTable interface for object
  ;; lookup.  Keep that public representation when decoding JSON objects.
  (string->json text %json-read-options))
(def (json-normalize value) (json<-string (string<-json value)))
