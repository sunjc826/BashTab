#!/usr/bin/env -S bats --jobs 4

# Integration tests for the help-enrich preview pipeline: verify that
# completing options for external commands produces correct descriptions
# in BU_COMPREPLY_METADATA — exercising the actual completion functions.

setup() {
    load "test_helper/bats-assert/load.bash"
    load "test_helper/bats-support/load.bash"

    DIR="$( cd "$( dirname "$BATS_TEST_FILENAME" )" >/dev/null 2>&1 && pwd )"
    source "$DIR"/../bu_entrypoint.sh
    source "$BU_NULL"

    rm -rf "${BU_CACHE_DIR}/help-parse" 2>/dev/null || true
}

# Helper: run completion + enrichment, return candidate -> description map.
_run_pipeline() {
    local prefix=$1; shift
    local -a cmdline=("$@" "$prefix")
    local command_line=("${cmdline[@]}")

    COMPREPLY=()
    BU_COMPREPLY_METADATA=()
    BU_RET_MAP=()

    bu_autocomplete_get_autocompletions --accept-ansi-colors "${cmdline[@]}" 2>/dev/null || true
    if bu_symbol_is_function __bu_help_enrich_preview; then
        __bu_help_enrich_preview COMPREPLY BU_COMPREPLY_METADATA "${cmdline[@]}" 2>/dev/null || true
    fi

    declare -A -g _RESULTS=()
    local i clean
    for ((i = 0; i < ${#COMPREPLY[@]}; i++)); do
        clean=$(sed -r 's/\x1B\[([0-9]{1,3}(;[0-9]{1,3})*)?[mGK]//g' <<<"${BU_COMPREPLY_METADATA[$i]}")
        _RESULTS[${COMPREPLY[$i]}]=$clean
    done
}

# ── git top-level: --no-pager has pager description, not exec-path ──
function test_git_no_pager_not_exec_path { #@test
    _run_pipeline -- git
    local np="${_RESULTS[--no-pager]:-}"
    local ep="${_RESULTS[--exec-path]:-}"
    assert [ -n "$np" ]
    assert [ -n "$ep" ]
    refute [ "$np" = "$ep" ]
    [[ "$np" == *"pager"* || "$np" == *"Pager"* || "$np" == *"pipe"* ]]
    [[ "$ep" == *"EXEC_PATH"* || "$ep" == *"exec-path"* || "$ep" == *"core"* ]]
}

# ── git: exact match for a partially-typed option ──
function test_git_partial_prefix { #@test
    _run_pipeline --no- git
    local desc="${_RESULTS[--no-pager]:-}"
    assert [ -n "$desc" ]
    [[ "$desc" == *"pager"* || "$desc" == *"Pager"* || "$desc" == *"pipe"* ]]
}

# ── ls: --all is about dotfiles, not color ──
function test_ls_all_not_color { #@test
    _run_pipeline -- ls
    local desc="${_RESULTS[--all]:-}"
    assert [ -n "$desc" ]
    refute [[ "$desc" == *"colored escape"* ]]
    refute [[ "$desc" == *"Output colored"* ]]
    [[ "$desc" == *"ignore"* || "$desc" == *"dot"* || "$desc" == *"entries"* ]]
}

# ── gnu parser: description beside the option, or on the lines below it ──
function test_gnu_parser_description_layouts { #@test
    _fake_beside() {
        printf '%s\n' 'Usage: x [OPTION]...' \
            '  -a, --all                  do not ignore dot entries' \
            '      --size=SIZE            scale by SIZE;' \
            '                             see below' \
            '  -l                         long format'
    }
    # coreutils 9.x and clap (uutils)
    _fake_below() {
        printf '%s\n' 'Usage: x [OPTION]...' \
            '  -a, --all' '         do not ignore dot entries' \
            '      --size=SIZE' '         scale by SIZE;' '         see below' \
            '      --color[=WHEN]' '         color the output' \
            '  -o, --output <FILE>' '          write to FILE' \
            '  -l' '         long format'
    }
    local cmd
    for cmd in _fake_beside _fake_below; do
        __BU_HELP_PARSE_CACHE_MAP=()
        __bu_help_parse_gnu "$cmd"
        assert_equal "${__BU_HELP_PARSE_CACHE_MAP[-a]}" 'do not ignore dot entries'
        assert_equal "${__BU_HELP_PARSE_CACHE_MAP[--all]}" 'do not ignore dot entries'
        assert_equal "${__BU_HELP_PARSE_CACHE_MAP[--size]}" 'scale by SIZE; see below'
        assert_equal "${__BU_HELP_PARSE_CACHE_MAP[-l]}" 'long format'
    done
    assert_equal "${__BU_HELP_PARSE_CACHE_MAP[--color]}" 'color the output'
    assert_equal "${__BU_HELP_PARSE_CACHE_MAP[-o]}" 'write to FILE'
    assert_equal "${__BU_HELP_PARSE_CACHE_MAP[--output]}" 'write to FILE'
}

# ── gnu parser: several long names for one option, in both layouts ──
function test_gnu_parser_several_long_names { #@test
    _fake_beside() {
        printf '%s\n' '  -a, --all                  everything; not with' \
            '                             --foo, --bar' \
            '      --utc, --universal, --zulu  use UTC' \
            '  -c, --check, --check=diagnose-first  check order' \
            '  -C, --check=quiet, --check=silent    like -c, but quiet' \
            '  -z                         last' \
            '      --foo, --bar and --baz are ignored'
    }
    _fake_below() {
        printf '%s\n' '  -a, --all' '         everything; not with' '         --foo, --bar' \
            '      --utc, --universal, --zulu' '         use UTC' \
            '  -c, --check, --check=diagnose-first' '         check order' \
            '  -C, --check=quiet, --check=silent' '         like -c, but quiet' \
            '  -z' '         last' '         --foo, --bar and --baz are ignored'
    }
    local cmd name
    for cmd in _fake_beside _fake_below; do
        __BU_HELP_PARSE_CACHE_MAP=()
        __bu_help_parse_gnu "$cmd"
        for name in --utc --universal --zulu; do
            assert_equal "${__BU_HELP_PARSE_CACHE_MAP[$name]}" 'use UTC'
        done
        # A name listed twice keeps its first description
        assert_equal "${__BU_HELP_PARSE_CACHE_MAP[-c]}" 'check order'
        assert_equal "${__BU_HELP_PARSE_CACHE_MAP[--check]}" 'check order'
        assert_equal "${__BU_HELP_PARSE_CACHE_MAP[-C]}" 'like -c, but quiet'
        # Names inside a wrapped description stay in it
        assert_equal "${__BU_HELP_PARSE_CACHE_MAP[--all]}" 'everything; not with --foo, --bar'
        assert_equal "${__BU_HELP_PARSE_CACHE_MAP[-z]}" 'last --foo, --bar and --baz are ignored'
        assert_equal "${__BU_HELP_PARSE_CACHE_MAP[--foo]-none}" none
    done
}

# ── ls: --color has color description ──
function test_ls_color { #@test
    _run_pipeline -- ls
    local desc="${_RESULTS[--color]:-}"
    assert [ -n "$desc" ]
    [[ "$desc" == *"color"* || "$desc" == *"Color"* ]]
}
