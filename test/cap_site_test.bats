#!/usr/bin/env -S bats --jobs 16
#
# Capability probing, its resolver and preset hooks (BU_CAP_MISS_RESOLVER,
# BU_CAP_PRESET) and site/*.sh glue.
#
# On managed environments (module systems, HPC clusters) a base shell is
# missing fzf/jq/node until a site-specific load command runs.  A site file
# may install a BU_CAP_MISS_RESOLVER function that makes such binaries
# available on demand during probing.  These tests cover the miss path, the
# resolver success/failure paths, and the site/*.sh sourcing contract.

setup() {
    load "test_helper/bats-assert/load.bash"
    load "test_helper/bats-support/load.bash"

    DIR="$( cd "$( dirname "$BATS_TEST_FILENAME" )" >/dev/null 2>&1 && pwd )"
    # shellcheck source=../bu_entrypoint.sh
    source "$DIR"/../bu_entrypoint.sh

    # shellcheck source=./test_helper/bu_bats_decl.sh
    source "$BU_NULL"
}

teardown() {
    # A test that moved site/ aside (or left a fixture behind) must not leak
    # that state into a parallel test file's activation.
    local site_dir="$DIR/../site"
    rm -f "$site_dir"/zz_bats_site_marker.sh
    local backup="$BATS_TEST_TMPDIR/site-backup"
    if [[ -d "$backup" && ! -d "$site_dir" ]]; then
        mv "$backup" "$site_dir"
    fi
}

function test_cap_probe_miss_without_resolver { #@test
    unset BU_CAP_MISS_RESOLVER
    bu_cap_probe bats_test_cap_no_resolver definitely-not-a-real-binary-xyz
    assert_equal "${BU_CAP[bats_test_cap_no_resolver]:-}" ""
}

function test_cap_probe_resolver_creates_binary_on_demand { #@test
    mkdir -p "$BATS_TEST_TMPDIR/stub-bin"

    # A resolver that manufactures the requested binary in a directory that is
    # already on PATH (the probe re-runs `command -v` after the call).
    __test_make_binary_resolver() {
        local binary=$2
        local dir="$BATS_TEST_TMPDIR/stub-bin"
        printf '#!/usr/bin/env bash\nexit 0\n' > "$dir/$binary"
        chmod +x "$dir/$binary"
    }

    BU_CAP_MISS_RESOLVER=__test_make_binary_resolver
    PATH="$BATS_TEST_TMPDIR/stub-bin:$PATH"

    bu_cap_probe bats_test_cap_resolver some-on-demand-binary-xyz
    assert_equal "${BU_CAP[bats_test_cap_resolver]}" "$BATS_TEST_TMPDIR/stub-bin/some-on-demand-binary-xyz"
}

function test_cap_probe_failing_resolver_leaves_cap_empty { #@test
    __test_failing_resolver() { return 1; }
    BU_CAP_MISS_RESOLVER=__test_failing_resolver

    run bu_cap_probe bats_test_cap_fail definitely-not-a-real-binary-xyz
    assert_success
    assert_equal "${BU_CAP[bats_test_cap_fail]:-}" ""
}

function test_activation_succeeds_with_failing_resolver_under_set_e { #@test
    # A resolver that returns non-zero must not abort activation, even under
    # `set -e` (the probe runs while the entrypoint is being sourced).
    run bash -c '
        set -e
        __test_failing_resolver() { return 1; }
        BU_CAP_MISS_RESOLVER=__test_failing_resolver
        export BU_CAP_MISS_RESOLVER
        source "$1"/bu_entrypoint.sh >/dev/null 2>&1
        # Force at least one resolver invocation after activation to prove the
        # guard holds on the direct path too.
        bu_cap_probe bats_test_cap_forced definitely-not-a-real-binary-xyz
        echo "ACTIVATED cap=${BU_CAP[bats_test_cap_forced]:-EMPTY}"
    ' _ "$DIR"/..
    assert_success
    assert_output --partial "ACTIVATED cap=EMPTY"
}

# Compare __bu_cap_command_v with `command -v` for every kind of name.
__test_compare_command_v() {
    local name expected expected_status actual_status
    for name in ls "$BASH" "$BATS_TEST_TMPDIR" echo cd [ if '[[' ']]' '{' '!' time \
        __test_cv_function __test_cv_alias __test_cv_quoted __test_cv_quote \
        definitely-not-a-real-binary-xyz /no/such/file ''
    do
        expected_status=0
        expected=$(command -v -- "$name" 2>/dev/null) || expected_status=1
        actual_status=0
        __bu_cap_command_v "$name" || actual_status=$?
        assert_equal "$name: $actual_status $BU_RET" "$name: $expected_status $expected"
    done
}

function test_cap_command_v_matches_command_v { #@test
    __test_cv_function() { :; }
    alias __test_cv_alias='ls -l' __test_cv_quoted="echo it's" __test_cv_quote="'"

    shopt -u expand_aliases
    __test_compare_command_v
    shopt -s expand_aliases
    __test_compare_command_v

    # Hashing off: the $(command -v) fallback
    set +h
    __test_compare_command_v
    set -h
}

function test_cap_command_v_replaces_stale_hash_entry { #@test
    local dir="$BATS_TEST_TMPDIR/stale-bin"
    mkdir -p "$dir"
    printf '#!/bin/sh\n' > "$dir/bats-stale-binary-xyz"
    chmod +x "$dir/bats-stale-binary-xyz"
    PATH="$dir:$PATH"
    hash -p /no/such/place/bats-stale-binary-xyz bats-stale-binary-xyz

    __bu_cap_command_v bats-stale-binary-xyz
    assert_equal "$BU_RET" "$dir/bats-stale-binary-xyz"
}

function test_cap_probe_does_not_fork { #@test
    command -v strace >/dev/null || skip "strace is not installed"
    cat > "$BATS_TEST_TMPDIR/probe.sh" <<'EOF'
bu_log_debug() { :; }
a_function() { :; }
source "$1"/lib/core/bu_core_cap.sh
declare -A -g BU_CAP=()
bu_cap_detect_platform
bu_cap_probe file ls
bu_cap_probe function a_function
bu_cap_probe builtin echo
bu_cap_probe missing definitely-not-a-real-binary-xyz
echo "${BU_CAP[file]##*/} ${BU_CAP[function]} ${BU_CAP[builtin]} [${BU_CAP[missing]}]"
EOF
    local trace="$BATS_TEST_TMPDIR/strace.out"
    run env -u BU_CAP_MISS_RESOLVER strace -f -qq -e trace=clone,clone3,fork,vfork \
        -o "$trace" "$BASH" "$BATS_TEST_TMPDIR/probe.sh" "$DIR"/..
    assert_success
    assert_output "ls a_function echo []"
    run grep -cE 'clone|fork' "$trace"
    assert_output 0
}

function test_platform_id_matches_os_release { #@test
    [[ -f /etc/os-release ]] || skip "no /etc/os-release"
    local expected
    expected=$(builtin source /etc/os-release && printf '%s' "${ID:-}")
    bu_cap_detect_platform
    assert_equal "$BU_PLATFORM_ID" "$expected"
}

function test_cap_preset_replaces_probe { #@test
    local probed=false
    bu_cap_probe() { probed=true; }
    __test_preset() { BU_CAP=([jq]=/preset/jq [docker]=/preset/docker [docker,sudo]=); }
    BU_CAP_PRESET=__test_preset

    bu_cap_detect_platform
    local platform=$BU_PLATFORM_ID
    BU_PLATFORM_ID=not-detected
    bu_cap_init

    assert_equal "$probed" false
    assert_equal "${BU_CAP[jq]}" /preset/jq
    assert_equal "${#BU_CAP[@]}" 3
    # The platform is detected with a preset too
    assert_equal "$BU_PLATFORM_ID" "$platform"
}

function test_cap_preset_declining_falls_back_to_probe { #@test
    local probed=false
    bu_cap_probe() { probed=true; BU_CAP[$1]=/probed/$1; }
    docker() { :; }    # keep `docker info` in bu_cap_probe_all off the real one
    __test_preset() { BU_CAP[bats_preset_only]=/preset/x; return 1; }
    BU_CAP_PRESET=__test_preset

    bu_cap_init

    assert_equal "$probed" true
    assert_equal "${BU_CAP[jq]}" /probed/jq
    assert_equal "${BU_CAP[bats_preset_only]-unset}" unset
}

function test_cap_preset_empty_or_undefined_probes { #@test
    local probed preset
    bu_cap_probe() { probed=true; BU_CAP[$1]=; }
    for preset in "" __test_no_such_function
    do
        probed=false
        BU_CAP_PRESET=$preset
        bu_cap_init
        assert_equal "$preset: $probed" "$preset: true"
    done
}

function test_activation_succeeds_with_declining_preset_under_set_e { #@test
    run bash -c '
        set -e
        __test_preset() { BU_CAP[bats_preset_only]=x; false; return 1; }
        BU_CAP_PRESET=__test_preset
        source "$1"/bu_entrypoint.sh >/dev/null 2>&1
        echo "ACTIVATED ${BU_CAP[bats_preset_only]-unset} ${BU_CAP[gfind]:+probed}"
    ' _ "$DIR"/..
    assert_success
    assert_output "ACTIVATED unset probed"
}

function test_site_files_are_sourced_at_entrypoint { #@test
    local site_dir="$DIR/../site"
    local fixture="$site_dir/zz_bats_site_marker.sh"
    rm -f "$fixture"

    # Plain assignment: visible as a global even though site files are sourced
    # through the custom source() function.
    printf 'BATS_SITE_SOURCED_MARKER=yes\n' > "$fixture"

    run bash -c 'source "$1"/bu_entrypoint.sh >/dev/null 2>&1; printf "%s" "${BATS_SITE_SOURCED_MARKER:-unset}"' _ "$DIR"/..
    rm -f "$fixture"

    assert_success
    assert_output "yes"
}

function test_missing_site_dir_is_silent { #@test
    local site_dir="$DIR/../site"
    local backup="$BATS_TEST_TMPDIR/site-backup"
    rm -rf "$backup"
    mv "$site_dir" "$backup"

    run bash -c 'source "$1"/bu_entrypoint.sh >/dev/null 2>&1; echo ACTIVATED' _ "$DIR"/..

    mv "$backup" "$site_dir"

    assert_success
    assert_output "ACTIVATED"
}
