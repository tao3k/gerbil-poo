# Public commands delegate to Gerbil; task recipes retain only deadlines and progress.
set shell := ["bash", "-euo", "pipefail", "-c"]
set positional-arguments
platform-env := if os() == "macos" { "env -u SDKROOT -u CPATH -u LIBRARY_PATH -u C_INCLUDE_PATH -u CPLUS_INCLUDE_PATH -u MACOSX_DEPLOYMENT_TARGET COMPILER_PATH=/usr/bin" } else { "env" }
physical-cores := if os() == "macos" { `sysctl -n hw.physicalcpu 2>/dev/null || getconf _NPROCESSORS_ONLN` } else { `getconf _NPROCESSORS_ONLN` }
export GERBIL_PATH := env_var_or_default("GERBIL_PATH", justfile_directory() + "/.build/package")
export GERBIL_BUILD_CORES := env_var_or_default("GERBIL_BUILD_CORES", physical-cores)
export GERBIL_BUILD_VERBOSE := env_var_or_default("GERBIL_BUILD_VERBOSE", "3")
export GERBIL_TEST_JOBS := env_var_or_default("GERBIL_TEST_JOBS", physical-cores)
test-context-limit := if os() == "macos" { "2" } else { "4" }
test-context-recipe := if os() == "macos" { "_test-shared-packages" } else { "_test-packages" }
test-runtime-options := "-:max-heap=2G,debug=q"
timeout-executable := if os() == "macos" { `command -v gtimeout 2>/dev/null || command -v timeout 2>/dev/null || true` } else { `command -v timeout 2>/dev/null || command -v gtimeout 2>/dev/null || true` }

# Packaging assertions belong to task management, not runtime TestSuites.
check-layout:
    #!/usr/bin/env bash
    set -euo pipefail
    for module in testing/type.ss testing/function.ss testing/generation-graph.ss testing/recursive-generation.ss; do test -f "$module"; done
    for retired in property-testing.ss function-testing.ss generation-graph.ss recursive-generation.ss; do test ! -e "$retired"; done
    for module in testing/property.ss testing/property/{generator,model,replay,test}.ss; do test -f "$module"; done
    test ! -e testing/core
    printf 'LAYOUT-OK\n'

build-core: check-layout (_build-root "core")

_build-root package:
    #!/usr/bin/env bash
    set -euo pipefail
    test -n "{{ timeout-executable }}" || { echo "GNU timeout is required" >&2; exit 127; }
    # Gerbil holds advisory flock/lockf locks on compiler-owned .o.lock inodes
    # and keeps the unheld marker file after completion. Refuse only when an
    # owning build actively holds the lock.
    for lock in "$GERBIL_PATH"/lib/static/*.o.lock; do
        [[ -e "$lock" ]] || continue
        if command -v flock >/dev/null 2>&1; then
            if ! flock --nonblock "$lock" true; then
                printf 'BUILD-LOCK %s: let the owning build finish; use a fresh prefix after interruption\n' "$lock" >&2
                exit 1
            fi
        elif command -v lockf >/dev/null 2>&1; then
            if ! lockf -k -t 0 "$lock" true 2>/dev/null; then
                printf 'BUILD-LOCK %s: let the owning build finish; use a fresh prefix after interruption\n' "$lock" >&2
                exit 1
            fi
        fi
    done
    if [[ "$1" != core ]]; then cd "$1"; fi
    entry=(gerbil {{ test-runtime-options }})
    printf 'BUILD-CONCURRENCY root=%s cores=%s\n' "$1" "$GERBIL_BUILD_CORES"
    if {{ platform-env }} {{ timeout-executable }} --signal=TERM --kill-after=3s 0 "${entry[@]}" build; then
        exit 0
    else
        build_status=$?
        # Standard make may publish interface markers before a backend fails.
        # Invalidate its declared outputs so retry cannot admit a partial build.
        printf 'BUILD-CLEANUP root-preparation status=%s\n' "$build_status" >&2
        if ! {{ platform-env }} {{ timeout-executable }} --signal=TERM --kill-after=3s 90s "${entry[@]}" clean; then
            printf 'BUILD-CLEANUP root failed; standard clean is still required\n' >&2
        fi
        exit "$build_status"
    fi

# Build optional property-testing libraries outside default production builds.
build-testing: build-core
    #!/usr/bin/env bash
    set -euo pipefail
    test -n "{{ timeout-executable }}" || { echo "GNU timeout is required" >&2; exit 127; }
    printf 'BUILD-CONCURRENCY root=testing cores=%s\n' "$GERBIL_BUILD_CORES"
    {{ platform-env }} {{ timeout-executable }} --signal=TERM --kill-after=3s 0 gxi {{ test-runtime-options }} testing/build.ss compile

# Linked programs use their own native package.
build-shared: build-testing (_build-root "benchmarks/representation-startup")

build-benchmarks group: build-core
    cd "benchmarks/$1" && {{ platform-env }} {{ timeout-executable }} --signal=TERM --kill-after=3s 90s gerbil {{ test-runtime-options }} build

build: build-core

test: build-testing
    just _test-parallel
    just test-examples

test-examples +files='examples/t/...':
    just _test "$@"

test-single-process: build-testing
    GERBIL_TEST_JOBS=1 just _test t/*/*-test.ss
    GERBIL_TEST_JOBS=1 just test-examples

# Reuse the four test groups and Just's standard queue, allocating native gxtest
# --parallel workers per group so every physical core stays utilized.
_test-parallel:
    #!/usr/bin/env bash
    set -euo pipefail
    [[ "$GERBIL_BUILD_CORES" =~ ^[0-9]+$ ]] || { echo "GERBIL_BUILD_CORES must be a nonnegative integer" >&2; exit 2; }
    workers=$((10#$GERBIL_BUILD_CORES))
    if (( workers < 1 )); then workers=1; elif (( workers > {{ test-context-limit }} )); then workers={{ test-context-limit }}; fi
    per_group=$(( (10#$GERBIL_TEST_JOBS + workers - 1) / workers ))
    if (( per_group < 1 )); then per_group=1; fi
    printf 'TEST-CONCURRENCY cores=%s packages=%s gxtest-per-package=%s heap=2G\n' "$GERBIL_BUILD_CORES" "$workers" "$per_group"
    GERBIL_TEST_JOBS="$per_group" just --jobs "$workers" {{ test-context-recipe }}

[parallel]
_test-packages: (_test-groups "backends" "collection-deltas" "collection-styles" "collections" "coordination" "recovery" "revisions" "publication" "tools") (_test-groups "collection-order" "collection-updates" "closure" "construction" "objects" "generalized" "components" "feedback" "recursion") (_test-groups "contracts" "methods" "signatures" "property") (_test-groups "declarations" "inference" "representations" "scalars")

# Gerbil discovers and runs each selected suite from source.
_test-groups +groups:
    #!/usr/bin/env bash
    set -euo pipefail
    targets=()
    shopt -s extglob
    for group in "$@"; do
        case "$group" in
            "representations/!collection-testing")
                targets+=("t/representations/"!(collection-testing)-test.ss) ;;
            representations/collection-testing)
                targets+=("t/representations/collection-testing-test.ss") ;;
            *)
                targets+=("t/$group/"*-test.ss) ;;
        esac
    done
    just _test "${targets[@]}"

test-file file:
    just _test "$1"

test-group group:
    just _test "t/$1"

test-atomic name:
    just _test t/*/"$1-test.ss"

# The official runner owns discovery, fixtures, cases and failures. This boundary
# retains its verbose progress, enables native `gxtest --parallel` for multi-file
# runs when GERBIL_TEST_JOBS > 1, and refuses empty or unsuccessful executions.
_test +targets:
    #!/usr/bin/env bash
    set -euo pipefail
    log="$(mktemp "${TMPDIR:-/tmp}/gerbil-poo-test.XXXXXX")"
    trap 'rm -f "$log"' EXIT
    parallel_args=()
    has_parallel=0
    has_filter=0
    target_count=0
    for arg in "$@"; do
        case "$arg" in
            --parallel|--parallel=*) has_parallel=1 ;;
            -r|--run|--run=*) has_filter=1 ;;
            -*) ;;
            *) target_count=$((target_count + 1)) ;;
        esac
    done
    jobs="${GERBIL_TEST_JOBS:-1}"
    if [[ "$jobs" =~ ^[0-9]+$ ]] && (( jobs > 1 && has_parallel == 0 && has_filter == 0 )); then
        if (( target_count > 1 )) || [[ "$*" == *"/..."* ]]; then
            parallel_args=(--parallel "$jobs")
        fi
    fi
    GERBIL_LOADPATH="$GERBIL_PATH/lib:{{ justfile_directory() }}${GERBIL_LOADPATH:+:$GERBIL_LOADPATH}" {{ platform-env }} gerbil {{ test-runtime-options }} test -v 5 "${parallel_args[@]}" "$@" 2>&1 | tee "$log"
    grep -Eq '^(\[[^]]+\] )?MODULE-OK ' "$log"
    grep -Eq '^(\[[^]]+\] )?CASE-OK ' "$log"
    grep -Eq '^(\[[^]]+\] )?HARNESS-OK ' "$log"
    grep -Eq '^(\[[^]]+\] )?OK$' "$log"
    if grep -Eq '^(\[[^]]+\] )?ERROR |^FAILED MODULES |\*\*\* ERROR|Heap overflow|Stack overflow|^\*\*\* WARNING -- Variable .* is undefined' "$log"; then exit 1; fi
    printf 'TEST-PROCESS-EXIT\n'

test-source-file file: build-core
    just _test "$1"

check width='2' samples='1' pairs='4': build-shared (check-parallel-built width samples pairs)

# Explicit single-process check for cross-suite state.
check-single-process width='2' samples='1' pairs='4': build-shared (check-built width samples pairs)

check-parallel-built width='2' samples='1' pairs='4': check-layout
    just _test-parallel
    just test-examples
    just _test t/build-test.ss
    just _run-collections "$1" "$2" "$3"
    just _run-generators 8 2

check-built width='2' samples='1' pairs='4': check-layout
    GERBIL_TEST_JOBS=1 just _test t/*/*-test.ss
    GERBIL_TEST_JOBS=1 just test-examples
    just _test t/build-test.ss
    just _run-collections "$1" "$2" "$3"
    just _run-generators 8 2

# Shared executable and module-action own loading; no new test or benchmark runner.
benchmark-generators repetitions='20' pairs='4': build-shared
    just _run-generators "$1" "$2"

_run-generators repetitions pairs:
    {{ platform-env }} {{ timeout-executable }} --signal=TERM --kill-after=3s 300s "$GERBIL_PATH/bin/representation-main" {{ test-runtime-options }} clan/poo/benchmarks/generation-benchmark 'clan/poo/benchmarks/generation-benchmark#main' "$1" "$2"

_run-collections width samples pairs:
    {{ platform-env }} {{ timeout-executable }} --signal=TERM --kill-after=3s 300s "$GERBIL_PATH/bin/representation-main" {{ test-runtime-options }} clan/poo/benchmarks/collection-paired-benchmark 'clan/poo/benchmarks/collection-paired-benchmark#main' "$1" "$2" "$3"

clean:
    {{ platform-env }} {{ timeout-executable }} --signal=TERM --kill-after=3s 300s gerbil {{ test-runtime-options }} clean
    printf '%s\0' benchmarks/*/gerbil.pkg | {{ platform-env }} {{ timeout-executable }} --signal=TERM --kill-after=3s 300s xargs -0 -n 1 sh -c 'cd "$(dirname "$1")" && exec gerbil {{ test-runtime-options }} clean' clean

benchmark-collections width='64' samples='10' pairs='6': build-shared (_run-collections width samples pairs)

# Reuse the existing compiled module entry and complete paired measurement engine.
benchmark-slot-dependencies: build-shared
    {{ platform-env }} {{ timeout-executable }} --signal=TERM --kill-after=3s 300s "$GERBIL_PATH/bin/representation-main" {{ test-runtime-options }} clan/poo/benchmarks/collection-paired-benchmark 'clan/poo/benchmarks/collection-paired-benchmark#run-dependency-study'

benchmark-class-proto width='1000' samples='3': (build-benchmarks "class-proto")
    {{ platform-env }} {{ timeout-executable }} --signal=TERM --kill-after=5s 300s "$GERBIL_PATH/bin/class-proto-benchmark" {{ test-runtime-options }} "$1" "$2"

benchmark-object-scale regime='natural' policy='tree' width='all' depth='all': (build-benchmarks "object-scale")
    {{ platform-env }} {{ timeout-executable }} --signal=TERM --kill-after=5s 90s "$GERBIL_PATH/bin/object-scale-benchmark" {{ test-runtime-options }} "$1" "$2" "$3" "$4"

benchmark-representation: build-shared
    {{ platform-env }} {{ timeout-executable }} --signal=TERM --kill-after=3s 90s "$GERBIL_PATH/bin/representation-main" {{ test-runtime-options }} clan/poo/benchmarks/workloads/representation-service 'clan/poo/benchmarks/workloads/representation-service#main' 64 symbolic
    {{ platform-env }} {{ timeout-executable }} --signal=TERM --kill-after=3s 90s "$GERBIL_PATH/bin/representation-main" {{ test-runtime-options }} clan/poo/benchmarks/workloads/representation-service 'clan/poo/benchmarks/workloads/representation-service#main' 64 indexed
    {{ platform-env }} {{ timeout-executable }} --signal=TERM --kill-after=3s 90s "$GERBIL_PATH/bin/representation-main" {{ test-runtime-options }} clan/poo/benchmarks/workloads/representation-service 'clan/poo/benchmarks/workloads/representation-service#joint-main' 64 symbolic
    {{ platform-env }} {{ timeout-executable }} --signal=TERM --kill-after=3s 90s "$GERBIL_PATH/bin/representation-main" {{ test-runtime-options }} clan/poo/benchmarks/workloads/representation-service 'clan/poo/benchmarks/workloads/representation-service#joint-main' 64 indexed

benchmark-representation-startup: build-shared
    {{ platform-env }} gerbil {{ test-runtime-options }} test -v 5 benchmarks/representation-startup.ss

benchmark-closure: (build-benchmarks "closure")
    mkdir -p .build/closure
    {{ platform-env }} {{ timeout-executable }} --signal=TERM --kill-after=3s 300s "$GERBIL_PATH/bin/closure-suite" {{ test-runtime-options }} "$GERBIL_PATH/bin/closure-scale-benchmark" "{{ timeout-executable }}" .build/closure/closure-benchmarks.scm

benchmark-closure-paired: (build-benchmarks "closure")
    mkdir -p .build/closure
    {{ platform-env }} {{ timeout-executable }} --signal=TERM --kill-after=3s 300s "$GERBIL_PATH/bin/closure-paired-suite" {{ test-runtime-options }} "$GERBIL_PATH/bin/closure-paired-benchmark" "{{ timeout-executable }}" .build/closure/closure-paired.scm

benchmark-closure-phases: (build-benchmarks "closure")
    mkdir -p .build/closure
    {{ platform-env }} {{ timeout-executable }} --signal=TERM --kill-after=3s 20s "$GERBIL_PATH/bin/closure-phases" {{ test-runtime-options }} .build/closure/closure-phases.scm

benchmark-dispatch: (build-benchmarks "dispatch")
    mkdir -p .build/dispatch
    {{ platform-env }} {{ timeout-executable }} --signal=TERM --kill-after=3s 20s "$GERBIL_PATH/bin/dispatch-benchmark" {{ test-runtime-options }} .build/dispatch/dispatch-benchmarks.scm "$GERBIL_PATH/bin/dispatch-benchmark"

benchmark-metadata: (build-benchmarks "metadata")
    mkdir -p .build/metadata
    {{ platform-env }} {{ timeout-executable }} --signal=TERM --kill-after=3s 20s "$GERBIL_PATH/bin/metadata-benchmark" {{ test-runtime-options }} .build/metadata/metadata-benchmarks.scm "$GERBIL_PATH/bin/metadata-benchmark"
    {{ platform-env }} {{ timeout-executable }} --signal=TERM --kill-after=3s 90s "$GERBIL_PATH/bin/metadata-report" {{ test-runtime-options }} .build/metadata/metadata-benchmarks.scm

benchmark-metadata-paired: (build-benchmarks "metadata")
    mkdir -p .build/metadata
    {{ platform-env }} {{ timeout-executable }} --signal=TERM --kill-after=3s 90s "$GERBIL_PATH/bin/metadata-paired-suite" {{ test-runtime-options }} "$GERBIL_PATH/bin/metadata-paired-benchmark" "{{ timeout-executable }}" .build/metadata/metadata-paired.scm

benchmark-combination: (build-benchmarks "combination")
    mkdir -p .build/combination
    {{ platform-env }} {{ timeout-executable }} --signal=TERM --kill-after=5s 300s "$GERBIL_PATH/bin/combination-suite" {{ test-runtime-options }} "$GERBIL_PATH/bin/combination-benchmark" "{{ timeout-executable }}" .build/combination/results.scm

benchmark-scc: build-core (_build-root "benchmarks/graph")
    just _test "$GERBIL_PATH/lib/clan/poo/benchmarks/scc-test.ssi"
    just _test benchmarks/owned-invalidation-test.ss
    just benchmark-dense-repair-built natural
    just benchmark-dense-repair-built collected

# Each sample owns its process and its complete predecessor and successor.
benchmark-dense-repair-built regime:
    test "$1" = natural || test "$1" = collected
    test -n "{{ timeout-executable }}"
    {{ timeout-executable }} --signal=TERM --kill-after=3s 180s just _test -r "^dense-repair-$1-test\$" "$GERBIL_PATH/lib/clan/poo/benchmarks/dense-repair-test.ssi"

# Standard test execution of the fixed higher-resolution offset study.
benchmark-slot-offset: build-core
    just _test benchmarks/slot-offset-test.ss

# Width sweeps isolate symbolic stores, shared shapes and offset resolution.
benchmark-slot-index: build-core
    just _test benchmarks/slot-index-test.ss

# Fixed indexed-deletion study through the ordinary runner and shared producer.
benchmark-prototype-map: build-core
    just _test benchmarks/prototype-map-test.ss

# Private traversal and immutable-map composition share the full standard sampler.
benchmark-prototype-traversal: build-core
    just _test benchmarks/prototype-traversal-test.ss

# Higher-resolution complete publication retains the same paired controls.
benchmark-prototype-composition: build-core
    just _test benchmarks/prototype-composition-test.ss

# Structural snapshots and private enumeration use the same standard test entry.
benchmark-names: build-core
    just _test benchmarks/names-test.ss

# Explicit and opaque SlotSpec encodings retain full construction and publication.
benchmark-slot-construction: build-core
    just _test benchmarks/slot-construction-test.ss

# Catalog capture, clone, reflection and checked module publication remain paired.
benchmark-prototype-catalog: build-core
    just _test benchmarks/prototype-catalog-test.ss

# Point metadata lookup includes cold preparation, observation and full workflows.
benchmark-declaration-index: build-core
    just _test benchmarks/declaration-index-test.ss

# Longer cold/full workflow confirmation retains the ordinary bounded test entry.
benchmark-cold-query: build-core
    just _test benchmarks/cold-query-test.ss

# Darwin shares module initialization in two contexts. The collection property
# suite runs beside the general property suite rather than queuing behind it.
# The official runner and each original fixture/case remain unchanged.
[parallel]
_test-shared-packages: (_test-groups "backends" "collection-deltas" "collection-styles" "collections" "coordination" "recovery" "revisions" "publication" "tools" "declarations" "inference" "representations/!collection-testing" "scalars") (_test-groups "collection-order" "collection-updates" "closure" "construction" "objects" "generalized" "components" "feedback" "recursion" "contracts" "methods" "signatures" "property" "representations/collection-testing")
