;;; -*- Gerbil -*-
;;; SPDX-FileCopyrightText: 2026 tao3k team and Contributors
;;;
;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later

;;; Stable phase-owned facade for POO CLOS declaration parsing.

(import ./declaration-ir-core
        ./class-declaration-ir
        ./method-combination-declaration-ir)

(export parse-clos-class-declaration-ir
        parse-clos-generic-declaration-ir
        parse-clos-method-declaration-ir
        parse-clos-method-combination-declaration-ir
        parse-clos-long-method-combination-declaration-ir
        (struct-out
         clos-class-declaration-ir
         clos-slot-declaration-ir
         clos-generic-declaration-ir
         clos-method-combination-reference-declaration-ir
         clos-method-declaration-ir
         clos-method-combination-declaration-ir
         clos-long-method-combination-declaration-ir
         clos-method-group-declaration-ir
         clos-lambda-declaration-ir
         clos-parameter-declaration-ir
         clos-optional-declaration-ir
         clos-key-declaration-ir
         clos-aux-declaration-ir))
