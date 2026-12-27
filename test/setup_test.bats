#!/usr/bin/env -S bats --jobs 16
#
# ./setup's Fig toolchain: node from PATH or a site resolver, pnpm from PATH or
# corepack.  Each test runs a copy of setup in its own root, with stub tools
# and nothing else on PATH.  The stubs write their command lines to $CALLS.

setup() {
    load "test_helper/bats-assert/load.bash"
    load "test_helper/bats-support/load.bash"

    DIR="$( cd "$( dirname "$BATS_TEST_FILENAME" )" >/dev/null 2>&1 && pwd )"
    ROOT=$(cd "$BATS_TEST_TMPDIR" && pwd -P)/root    # as setup resolves it
    SYSTEM_BIN=$BATS_TEST_TMPDIR/system
    SITE_BIN=$BATS_TEST_TMPDIR/module
    CALLS=$BATS_TEST_TMPDIR/calls
    mkdir -p "$ROOT"/{site,fig_specs} "$SYSTEM_BIN" "$SITE_BIN"
    cp "$DIR/../setup" "$ROOT/setup"
    echo '{}' > "$ROOT/fig_specs/package.json"
    : > "$CALLS"

    local tool
    for tool in bash dirname ln mkdir realpath; do
        ln -s "$(type -P "$tool")" "$SYSTEM_BIN/$tool"
    done
    stub "$SYSTEM_BIN/git" ''
}

# Write the executable $1, which logs its arguments and then runs the code $2.
stub() {
    printf '#!%s\necho "%s $*" >> "%s"\n%s\n' "$BASH" "${1##*/}" "$CALLS" "$2" > "$1"
    chmod +x "$1"
}

# Stub node $1 with version $2.  `node -e SCRIPT TIMEOUT COMMAND...`, setup's
# time limit, runs COMMAND.
stub_node() {
    stub "$1" 'case "$1" in --version) echo '"$2"' ;; -e) shift 3; "$@" ;; esac'
}

# Stub corepack $1, whose pnpm shim runs the code $2 for `pnpm --version`.
stub_corepack() {
    stub "$BATS_TEST_TMPDIR/shim" 'if [[ "$1" == --version ]]; then echo "pinned in $PWD" >> "'"$CALLS"'"; '"$2"'; fi'
    stub "$1" 'ln -s "'"$BATS_TEST_TMPDIR"'/shim" "$3/pnpm"'
}

site_file() {
    cat > "$ROOT/site/10-test.sh"
}

run_setup() {
    run env -i HOME="$BATS_TEST_TMPDIR" PATH="$SYSTEM_BIN" "$BASH" "$ROOT/setup"
    assert_success
    assert_line "=== Setup complete ==="
}

assert_built() {
    run cat "$CALLS"
    assert_line --regexp '(pnpm|shim) install .*--frozen-lockfile'
    assert_line --regexp '(pnpm|shim) exec autocomplete-tools compile'
    assert_line "node fig_convert_to_json.mjs"
}

assert_skipped() {
    assert_line --partial "skipping Fig specs"
    assert_line --partial "Install Node.js 18 or later and pnpm"
    run cat "$CALLS"
    refute_output --partial --frozen-lockfile
    refute_output --partial fig_convert_to_json.mjs
}

function test_setup_is_executable { #@test
    assert [ -x "$DIR/../setup" ]
}

function test_setup_without_node_skips { #@test
    stub "$SYSTEM_BIN/pnpm" ''
    run_setup
    assert_skipped
}

function test_setup_old_node_with_pnpm_skips { #@test
    stub_node "$SYSTEM_BIN/node" v10.24.0
    stub "$SYSTEM_BIN/pnpm" ''
    run_setup
    assert_line --partial "$SYSTEM_BIN/node (v10.24.0)"
    assert_skipped
}

function test_setup_node_without_pnpm_or_corepack_skips { #@test
    stub_node "$SYSTEM_BIN/node" v18.0.0
    run_setup
    assert_skipped
}

function test_setup_node_with_pnpm_builds { #@test
    stub_node "$SYSTEM_BIN/node" v18.0.0
    stub "$SYSTEM_BIN/pnpm" ''
    run_setup
    refute_output --partial "provided by"
    assert_built
    refute_line --partial corepack
}

function test_setup_resolver_node_and_corepack_pnpm { #@test
    # The resolver trips errexit, nounset and pipefail, and returns non-zero
    stub_node "$SITE_BIN/node" v22.1.0
    stub_corepack "$SITE_BIN/corepack" "echo 9.1.0"
    site_file <<SITE
false
_site_resolve() {
    echo "resolver \$*" >> "$CALLS"
    echo "\$NOT_SET_ANYWHERE"
    false
    PATH="$SITE_BIN:\$PATH"
    return 1
}
BU_CAP_MISS_RESOLVER=_site_resolve
SITE
    run_setup
    assert_line "[fig] node provided by site resolver: $SITE_BIN/node (v22.1.0)"
    assert_line "[fig] pnpm provided by corepack: $ROOT/tmp/corepack-bin/pnpm (9.1.0)"
    assert_built
    assert_line "corepack enable --install-directory $ROOT/tmp/corepack-bin pnpm"
    # In fig_specs, whose package.json pins the pnpm version
    assert_line "pinned in $ROOT/fig_specs"
    assert_equal "$(grep '^resolver' "$CALLS")" "resolver node node"
}

function test_setup_resolver_node_wins_over_old_node { #@test
    local path
    stub_node "$SYSTEM_BIN/node" v10.24.0
    stub "$SYSTEM_BIN/pnpm" ''
    stub_node "$SITE_BIN/node" v22.1.0
    for path in "$SITE_BIN:\$PATH" "\$PATH:$SITE_BIN"; do
        site_file <<SITE
_site_resolve() { PATH="$path"; }
BU_CAP_MISS_RESOLVER=_site_resolve
SITE
        : > "$CALLS"
        run_setup
        assert_line "[fig] node provided by site resolver: $SITE_BIN/node (v22.1.0)"
        assert_built
    done
}

function test_setup_resolver_without_usable_node_skips { #@test
    stub_node "$SITE_BIN/node" v16.20.0
    stub "$SYSTEM_BIN/pnpm" ''
    site_file <<SITE
_site_resolve() { PATH="$SITE_BIN:\$PATH"; }
BU_CAP_MISS_RESOLVER=_site_resolve
SITE
    run_setup
    assert_line --partial "$SITE_BIN/node (v16.20.0)"
    assert_skipped
}

function test_setup_site_node_function { #@test
    # With a resolver, and with nothing but the function
    local resolver
    stub_node "$SITE_BIN/node" v22.1.0
    stub_corepack "$SITE_BIN/corepack" "echo 9.1.0"
    for resolver in _site_resolve ''; do
        site_file <<SITE
_site_resolve() { PATH="$SITE_BIN:\$PATH"; }
node() { unset -f node; _site_resolve; node "\$@"; }
BU_CAP_MISS_RESOLVER=$resolver
SITE
        : > "$CALLS"
        rm -rf "$ROOT/tmp"
        run_setup
        assert_line --regexp "^\[fig\] node provided by site .*: $SITE_BIN/node \(v22\.1\.0\)$"
        assert_built
    done
}

function test_setup_corepack_download_failure_skips { #@test
    stub_node "$SYSTEM_BIN/node" v22.1.0
    stub_corepack "$SYSTEM_BIN/corepack" "exit 1"
    run_setup
    assert_line --partial "corepack could not provide pnpm"
    assert_skipped
}

function test_setup_corepack_download_is_bounded { #@test
    local node
    node=$(type -P node) || skip "node is not installed"
    ln -s "$node" "$SYSTEM_BIN/node"
    ln -s "$(type -P sleep)" "$SYSTEM_BIN/sleep"
    stub_corepack "$SYSTEM_BIN/corepack" "exec sleep 60"
    sed 's/^\(FIG_PNPM_FETCH_TIMEOUT_MS\)=.*/\1=300/' "$DIR/../setup" > "$ROOT/setup"
    SECONDS=0
    run_setup
    assert [ "$SECONDS" -lt 30 ]
    assert_line --partial ETIMEDOUT
    assert_skipped
}
