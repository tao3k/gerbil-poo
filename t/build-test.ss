;;; -*- Gerbil -*-
;;; Standard build declarations and resolved imports; no requested runtime evaluation.
(import (only-in :gerbil/expander import-module expander-context-id module-context-import
                 module-context? module-import? module-import-source module-export-context
                 import-set? import-set-source)
        (only-in :std/encoding/json string->json JSONReadOptions)
        :std/error
        (only-in :std/io/tempfile call-with-temporary-directory)
        :std/iter
        (only-in :std/list/list delete-duplicates/hash take drop)
        (only-in :std/make make)
        (only-in :std/misc/ports read-all-as-string)
        (only-in :std/misc/process run-process)
        :std/test
        (only-in :std/text/rx compile-rx rx-search)
        (prefix-in (only-in "../benchmarks/representation-startup/build.ss" main) startup.)
        (prefix-in (only-in "../build.ss" main) root.)
        (only-in "../support/compile-jobs.ss" call-with-build-jobs)
        (only-in "build.ss" test-build-spec test-build-partitions))

(export build-test)

;; Preserve the declaration/input projection independently of backend flags;
;; a separate assertion checks each root has one tracked compiler policy.
(def (build-inputs specs) (map (cut take <> 3) specs))

(include "../testing/property/build.ss")

;; Re-enter standard make after the fixture's CLI build. Bound its backend
;; children and drain them before restoring the caller's options, on success
;; and refusal; the test process retains its existing heap ceiling.
;; Resolve relative extra-inputs against the fixture directory so native stat
;; checks (e.g. Gerbil v0.19.1 CAS mtime) inspect the fixture rather than the
;; test runner's process CWD.
(def (resolve-fixture-spec spec (directory : :string))
  (match spec
    ([kind mod [plist ...] . rest]
     (if (pgetq extra-inputs: plist #f)
       (cons* kind mod
              (let loop ((items plist))
                (cond
                 ((null? items) '())
                 ((eq? (car items) extra-inputs:)
                  (cons* extra-inputs:
                         (map (cut path-expand <> directory) (cadr items))
                         (cddr items)))
                 (else (cons* (car items) (cadr items) (loop (cddr items))))))
              rest)
       spec))
    (_ spec)))

(def (make-fixture spec directory libdir heap)
  (def options (getenv "GAMBOPT" #f))
  (try
    (setenv "GAMBOPT" (string-append (or options "")
      (if (or (not options) (equal? options "")) "" ",") "max-heap=" heap ",debug=q"))
    (call-with-build-jobs
      (lambda ()
        (parameterize ((current-directory directory))
          (make (map (cut resolve-fixture-spec <> directory) spec)
                srcdir: directory libdir: libdir dependency-processes: #t))))
    (finally (setenv "GAMBOPT" options))))

(def build-test
  (test-suite "standard test package declarations"
    (test-case "kernel host policy is a tracked standard compiler input"
      (def policy (path-expand "testing/property/build.ss"))
      (def policy-source (call-with-input-file policy read-all-as-string))
      (call-with-temporary-directory "kernel-input-" (lambda (project)
        (create-directory* (path-expand "examples/property-kernel" project))
        (create-directory* (path-expand "testing/property" project))
        (copy-file policy (path-expand "testing/property/build.ss" project))
        (call-with-output-file (path-expand "gerbil.pkg" project)
          (lambda (port) (write '(package: clan/poo/testing) port)))
        (call-with-output-file (path-expand "examples/property-kernel.ss" project)
          (lambda (port) (write '(export value) port) (newline port)
            (write '(include "property-kernel/cases.ss") port) (newline port)))
        (call-with-output-file (path-expand "examples/property-kernel/cases.ss" project)
          (lambda (port) (write '(def value 7) port) (newline port)))
        (call-with-output-file (path-expand "build.ss" project)
          (lambda (port)
            (display "#!/usr/bin/env -S gxi -:max-heap=1G,debug=q\n" port)
            (for-each (lambda (form) (write form port) (newline port))
              '((import :std/build-script) (include "testing/property/build.ss")
                (defbuild-script (list property-kernel-build-spec))))))
        (run-process ["chmod" "755" (path-expand "build.ss" project)])
        (def options (getenv "GAMBOPT" #f))
        (def bounded (string-append (or options "")
          (if (or (not options) (equal? options "")) "" ",") "max-heap=1G,debug=q"))
        ;; Qualify the public build entry once, then reuse its standard owner
        ;; for the same unchanged-input and revised-input checks.
        (run-process ["env" (string-append "GERBIL_PATH=" (path-expand "package" project))
                      (string-append "GAMBOPT=" bounded) "gerbil" "-:max-heap=1G,debug=q" "build"]
          directory: project stdout-redirection: #f stderr-redirection: #f)
        ;; Preserve the original backend bound while reusing prepared outputs.
        (def build (cut make-fixture [property-kernel-build-spec]
          project (path-expand "package/lib" project) "1G"))
        (def target (path-expand "package/lib/clan/poo/testing/examples/property-kernel.ssi" project))
        (def before (file-info-last-modification-time (file-info target)))
        (build)
        (check (time->seconds (file-info-last-modification-time (file-info target))) => (time->seconds before))
        ;; Fast reuse may finish within a filesystem tick. Wait relatively:
        ;; a filesystem timestamp is not an absolute VM sleep deadline. The
        ;; strict timestamp assertion below still admits the actual ordering.
        (thread-sleep! 1.1)
        (call-with-output-file (path-expand "testing/property/build.ss" project)
          (lambda (port) (display policy-source port) (display "\n;; changed compiler-policy source\n" port)))
        (check (> (time->seconds (file-info-last-modification-time
          (file-info (path-expand "testing/property/build.ss" project))))
          (time->seconds before)) => #t)
        (build)
        (check (> (time->seconds (file-info-last-modification-time (file-info target)))
                   (time->seconds before)) => #t))))
    (test-case "standard build metadata exclude progress output"
      ;; Consume one datum from the generated build protocol; never evaluate it
      ;; or reconstruct the compiler's dependency graph.
      (def (metadata entry . commands)
        (call-with-input-string (with-output-to-string (lambda () (apply entry commands)))
          (lambda (port)
            (def value (read port))
            (check (eof-object? (read port)) => #t)
            value)))
      (def (executables spec)
        (filter (lambda (entry) (and (pair? entry) (eq? (car entry) exe:))) spec))
      (for-each (lambda (entry)
        (check-equal? (metadata entry "meta") '("spec" "compile" "clean")))
        (list root.main startup.main))
      (def core (metadata root.main "spec"))
      (def startup (executables (metadata startup.main "spec")))
      (check-equal? (executables core) '())
      (check-equal? (map cadr startup)
        '("benchmarks/representation-startup/entry" "benchmarks/representation-startup/main"))
      (check-equal? (pgetq bin: (cddar startup)) "representation-main")
      (check-equal? (pgetq bin: (cddadr startup)) "representation-startup")
      (def (spec-module entry)
        (if (string? entry) entry (cadr entry)))
      (for-each (lambda (program)
        (check (member "-D___SINGLE_HOST_LIMIT=512" program) ? pair?))
        startup)
      (for-each (lambda (entry)
        (when (pair? entry)
          (check (member "-cc-options" entry) => #f)
          (check (ormap (lambda (v) (and (string? v) (rx-search (compile-rx "-O2|SINGLE_HOST_LIMIT") v) #t)) entry) => #f)))
        core)
      (for-each (lambda (directory)
        (check (ormap (cut string-prefix? directory <>) (map spec-module core)) => #f))
        '("examples/" "t/fixtures/" "benchmarks/workloads/" "testing/")))
    (test-case "shared graph preserves included-source dependencies and package order"
      (let (complete (build-inputs (test-build-spec)))
        (check (and (member '(gxc: "collection-order/table-cursor-test"
          (extra-inputs: ("collection-order/../build.ss"))) complete) #t) => #t)
        (check (and (member '(gxc: "collection-order/table-order-test"
          (extra-inputs: ("collection-order/../build.ss"
                          "collection-order/table-order/observations.ss"))) complete) #t) => #t)
        (check (and (member '(gxc: "collection-updates/table-mapping-test"
          (extra-inputs: ("collection-updates/../build.ss"
                          "collection-updates/table-mapping/composition.ss"
                          "collection-updates/table-mapping/retraction.ss"))) complete) #t) => #t))
      (check (build-inputs (test-build-spec "collection-order")) =>
        '((gxc: "rationaldict-order-test" (extra-inputs: ("../build.ss")))
          (gxc: "table-cursor-test" (extra-inputs: ("../build.ss")))
          (gxc: "table-order-test" (extra-inputs: ("../build.ss" "table-order/observations.ss")))
          (gxc: "table-split-test" (extra-inputs: ("../build.ss"))))))
    (test-case "compiler partitions cover every existing package exactly once"
      (let* ((parts (test-build-partitions))
             (groups (apply append (map cdr parts)))
             (all (test-build-spec)))
        (check (build-inputs (test-build-spec "collection-deltas")) =>
          '((gxc: "table-batch-test" (extra-inputs: ("../build.ss" "table-batch/capture.ss"
            "table-batch/origins.ss" "table-batch/transport.ss")))))
        (check (build-inputs (test-build-spec "recovery")) =>
          '((gxc: "coordinator-interleaving-test" (extra-inputs: ("../build.ss")))))
        (check (length parts) => 4)
        (check (length all) => 93)
        (check (length (filter (lambda (spec) (string-suffix? "-test" (cadr spec))) all)) => 87)
        (for (name '("construction/graph-order-repair-test" "feedback/graph-algorithms-test"
                     "objects/class-diagnostics-test" "objects/shape-admission-test"
                     "methods/duim-pane" "methods/duim-pane-test"
                     "collection-styles/uint-trie-set-admission-test"))
          (check (and (member name (map cadr all)) #t) => #t))
        ;; Grouping cannot leave any root unbounded or duplicate its policy.
        (for (spec all)
          (check-equal? (length (filter (cut equal? <> "-cc-options") (drop spec 3))) 1)
          (check-equal? (drop spec 3)
            (if (member (cadr spec)
                  '("feedback/graph-algorithms-test" "construction/graph-order-repair-test"))
              '("-cc-options" "-D___SINGLE_HOST_LIMIT=512")
              '("-cc-options" "-Og -D___SINGLE_HOST_LIMIT=512"))))
        (check (length groups) => 26)
        (check (length (delete-duplicates/hash groups)) => (length groups))
        (check (apply + (map (lambda (group) (length (test-build-spec group))) groups)) => (length all))))
    (test-case "Just selects source test groups and keeps the core build independent"
      (def graph (string->json (run-process ["just" "--dump" "--dump-format" "json"])
        (JSONReadOptions key-as-symbol: #f array-as-vector: #f object-as-hash: #t)))
      (def recipes (hash-ref graph "recipes"))
      (def examples (hash-ref recipes "test-examples"))
      (check (hash-ref examples "dependencies") => '())
      (def tests (hash-ref recipes "_test-packages"))
      (check (hash-ref tests "attributes") => '("parallel"))
      (check (map (cut hash-ref <> "recipe") (hash-ref tests "dependencies")) =>
        '("_test-groups" "_test-groups" "_test-groups" "_test-groups"))
      (check (map (cut hash-ref <> "arguments") (hash-ref tests "dependencies")) =>
        (map cdr (test-build-partitions)))
      ;; Sharing import contexts changes no package membership or suite coverage.
      (def shared (hash-ref recipes "_test-shared-packages"))
      (check (hash-ref shared "attributes") => '("parallel"))
      (check (map (cut hash-ref <> "arguments") (hash-ref shared "dependencies")) =>
        (let (parts (map cdr (test-build-partitions)))
          (list (append (list-ref parts 0)
                  (map (lambda (group)
                         (if (equal? group "representations") "representations/!collection-testing" group))
                       (list-ref parts 3)))
                (append (list-ref parts 1) (list-ref parts 2) '("representations/collection-testing")))))
      (check (hash-key? recipes "_build-test-prototypes") => #f)
      (check (hash-key? recipes "_build-test-publication") => #f))
    (test-case "failed root builds clear partial standard make markers before retry"
      (def task-file (path-expand "justfile"))
      (call-with-temporary-directory "root-refusal-" (lambda (project)
        ;; Keep the actual layout preflight inputs, not empty stand-ins. Only
        ;; the tiny standard fixture below belongs to this build declaration.
        (for (file '("testing/type.ss" "testing/function.ss" "testing/generation-graph.ss"
                     "testing/recursive-generation.ss" "testing/property.ss"
                     "testing/property/generator.ss" "testing/property/model.ss"
                     "testing/property/replay.ss" "testing/property/test.ss"))
          (def target (path-expand file project))
          (create-directory* (path-directory target)) (copy-file file target))
        (call-with-output-file (path-expand "gerbil.pkg" project)
          (lambda (port) (write '(package: clan/poo/testing) port)))
        (call-with-output-file (path-expand "build.ss" project)
          (lambda (port)
            (display "#!/usr/bin/env -S gxi -:max-heap=2G,debug=q\n" port)
            (write '(import :std/build-script) port) (newline port)
            (write '(defbuild-script ["broken"]) port) (newline port)))
        (run-process ["chmod" "755" (path-expand "build.ss" project)])
        (call-with-output-file (path-expand "broken.ss" project)
          (lambda (port)
            (write '(export value) port) (newline port)
            (write '(begin-foreign (c-declare "#error expected-backend-refusal")) port) (newline port)
            (write '(def value #f) port) (newline port)))
        ;; An active Gerbil build holds an advisory flock/lockf lock on this
        ;; compiler-owned marker (and leaves the unheld inode behind on exit).
        ;; The public build must refuse while held, and proceed once unheld.
        (let* ((static (path-expand "package/lib/static" project))
               (lock (path-expand "clan__poo__testing__broken.o.lock" static))
               (ready (path-expand "lock.ready" project))
               (status #f))
          (create-directory* static)
          (call-with-output-file lock void)
          (let ((holder
                  (open-process
                    [path: "bash"
                     arguments: ["-c"
                                 "lock=\"$1\"; ready=\"$2\"; if command -v flock >/dev/null 2>&1; then exec flock \"$lock\" bash -c 'touch \"$1\"; cat >/dev/null' _ \"$ready\"; else exec lockf -k \"$lock\" bash -c 'touch \"$1\"; cat >/dev/null' _ \"$ready\"; fi"
                                 "_" lock ready]
                     stdin-redirection: #t stdout-redirection: #f stderr-redirection: #f])))
            (unwind-protect
              (begin
                (let wait ((n 0))
                  (unless (file-exists? ready)
                    (when (>= n 200) (error "lock holder did not acquire lock"))
                    (thread-sleep! 0.02)
                    (wait (+ n 1))))
                (let (output (run-process
                  ["env" (string-append "GERBIL_PATH=" (path-expand "package" project))
                   "just" "--justfile" task-file "--working-directory" project "build-core"]
                  directory: project stderr-redirection: #t
                  check-status: (lambda (code _settings) (set! status code))))
                  (check (and (exact-integer? status) (not (zero? status))) => #t)
                  (check (and (rx-search (compile-rx "BUILD-LOCK") output) #t) => #t)
                  (check (rx-search (compile-rx "BUILD-CONCURRENCY") output) => #f)
                  (check (file-exists? lock) => #t)))
              (begin
                (with-catch void (cut close-output-port holder))
                (with-catch void (cut process-status holder))
                (with-catch void (cut close-port holder))
                (when (file-exists? ready) (delete-file ready)))))
          ;; Keep the unheld .o.lock inode on disk for the next build check to
          ;; verify that completed flock/lockf lockfiles do not falsely block.
          (check (file-exists? lock) => #t))
        (for (_ (in-range 2))
          (def status #f)
          ;; The real public compiler must fail BOTH attempts, never admit
          ;; the first attempt's early .ssi/static Scheme files as completion.
          (def output (run-process
            ["env" (string-append "GERBIL_PATH=" (path-expand "package" project))
             "just" "--justfile" task-file "--working-directory" project "build-core"]
            directory: project stderr-redirection: #t
            check-status: (lambda (code _settings) (set! status code))))
          (check (and (exact-integer? status) (not (zero? status))) => #t)
          (check (and (rx-search (compile-rx "expected-backend-refusal") output) #t) => #t)
          (check (file-exists? (path-expand "package/lib/clan/poo/testing/broken.ssi" project)) => #f)
          (check (file-exists? (path-expand "package/lib/static/clan__poo__testing__broken.scm" project)) => #f)
          (check (and (rx-search (compile-rx "BUILD-CLEANUP root-preparation status=") output) #t) => #t)))))
    (test-case "shared build cleanup retains values failure identity and single evaluation"
      (check (call-with-values (lambda () (call-with-build-jobs (lambda () (values 1 #f)))) list) => '(1 #f))
      (def calls 0) (def cause (with-catch values (lambda () (error "original build refusal"))))
      (def caught (with-catch values (lambda ()
        (call-with-build-jobs (lambda () (set! calls (+ calls 1)) (raise cause))))))
      (check-eq? caught cause)
      (check calls => 1))
    (test-case "compiler observations identify shared IO and typed property imports"
      ;; Observe already-resolved public descriptors only. There is no source
      ;; scan, recursive resolver, loader substitution or private compiler entry.
      (def (source entry)
        (cond ((module-context? entry) entry)
              ((import-set? entry) (import-set-source entry))
              ((module-import? entry) (module-export-context (module-import-source entry)))
              (else (error "unexpected resolved import descriptor" entry))))
      (for-each (lambda (owner)
        (def dependencies (map (lambda (entry) (expander-context-id (source entry)))
          (module-context-import (import-module (car owner) #f #f))))
        (check (and (memq (cdr owner) dependencies) #t) => #t)
        (check (and (memq 'clan/poo/testing/type dependencies) #t) => #f))
        '((:clan/poo/debug . clan/poo/io)
          (:clan/poo/support/testing . clan/poo/support/io))))
    (test-case "unknown package refuses instead of silently dropping checks"
      (check-exception (test-build-spec "not-a-declared-package") Error?))
    (test-case "shared test compiler policy invalidates outputs without source edits"
      (call-with-temporary-directory "test-policy-input-" (lambda (project)
        (def directory (path-expand "t/recovery" project))
        (def policy (path-expand "t/build.ss" project))
        (create-directory* directory)
        (copy-file "t/build.ss" policy)
        (create-directory* (path-expand "support" project))
        (copy-file "support/compile-jobs.ss" (path-expand "support/compile-jobs.ss" project))
        (copy-file "t/recovery/build.ss" (path-expand "build.ss" directory))
        (run-process ["chmod" "755" (path-expand "build.ss" directory)])
        (call-with-output-file (path-expand "gerbil.pkg" directory)
          (lambda (port) (write '(package: clan/poo/t/recovery) port)))
        (call-with-output-file (path-expand "coordinator-interleaving-test.ss" directory)
          (lambda (port) (write '(export value) port) (newline port)
            (write '(def value 7) port) (newline port)))
        ;; Qualify the unchanged package script once, including its cleanup.
        (run-process ["env" (string-append "GERBIL_PATH=" (path-expand "package" project))
                      "gerbil" "-:max-heap=1G,debug=q" "build"]
          directory: directory stdout-redirection: #f stderr-redirection: #f)
        ;; Preserve its two-GiB backend policy for the same freshness checks.
        (def build (cut make-fixture (test-build-spec "recovery")
          directory (path-expand "package/lib" project) "2G"))
        (def target (path-expand "package/lib/clan/poo/t/recovery/coordinator-interleaving-test.ssi" project))
        (def before (time->seconds (file-info-last-modification-time (file-info target))))
        (build)
        (check-equal? (time->seconds (file-info-last-modification-time (file-info target))) before)
        ;; Cross a filesystem tick with a relative wait, then require make's
        ;; strict timestamp premise instead of trusting the wait itself.
        (thread-sleep! 1.1)
        (call-with-output-file [path: policy append: #t]
          (lambda (port) (display "\n;; changed shared test compiler policy\n" port)))
        (check (> (time->seconds (file-info-last-modification-time (file-info policy))) before) => #t)
        (build)
        (check (> (time->seconds (file-info-last-modification-time (file-info target))) before) => #t))))
))
