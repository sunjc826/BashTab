#!/usr/bin/env -S bats --jobs 16

# Tests for shell reload requests (bu_request_reload and the __bu_cli_reload
# pair in lib/core/bu_core_cli.sh) and for settings registered with --reload.
#
# A bats test body runs in a subshell of the bats process, where the callback
# is never called ($BASHPID != $$), so each case runs in a fresh bash. Its
# callback appends one "reload: REASONS" line per call to $LOG.

setup() {
    load "test_helper/bats-assert/load.bash"
    load "test_helper/bats-support/load.bash"

    DIR="$( cd "$( dirname "$BATS_TEST_FILENAME" )" >/dev/null 2>&1 && pwd )"
    LOG="$BATS_TEST_TMPDIR/reload.log"
    PRELUDE="$BATS_TEST_TMPDIR/prelude.sh"

    cat > "$PRELUDE" <<'EOF'
source "$1"/bu_entrypoint.sh >/dev/null 2>&1
LOG=$2
on_reload() {
    local IFS='|'
    echo "reload: $*" >>"$LOG"
    echo "callback stdout"
}
BU_RELOAD_CALLBACK=on_reload
# What the CLI wrapper does around a command
wrapped() {
    local -A __bu_cli_reload=()
    __bu_cli_reload_enter
    "$@"
    __bu_cli_reload_leave "$?"
}
export -f wrapped bu_request_reload __bu_cli_reload_enter __bu_cli_reload_leave
EOF
}

# Run a script in a fresh bash after the prelude, stdout and stderr merged.
# Args: script
function run_case {
    : > "$LOG"
    run env -u BU_RELOAD_REQUEST_FILE -u COMP_CWORD TERM=dumb \
        BU_OUT_DIR="$BATS_TEST_TMPDIR/out" \
        BU_CONFIG_LOCAL_FILE="$BATS_TEST_TMPDIR/settings.sh" \
        bash -c "$(< "$PRELUDE")"$'\n'"$1" _ "$DIR/.." "$LOG" </dev/null
}

# Args: expected log lines (none: the callback was not called)
function assert_reloads {
    local expected=
    (($# == 0)) || printf -v expected 'reload: %s\n' "$@"
    assert_equal "$(< "$LOG")" "${expected%$'\n'}"
}

# MARK: Requests

function test_reload_request_without_wrapper { #@test
    run_case 'bu_request_reload x; echo "rc=$? file=${BU_RELOAD_REQUEST_FILE-unset}"'
    assert_output 'rc=0 file=unset'
    assert_reloads
}

function test_reload_request_in_shell { #@test
    run_case 'wrapped bu_request_reload "widget changed" 2>/dev/null
echo "file=${BU_RELOAD_REQUEST_FILE-unset}"; ls "$BU_TMP_DIR" | grep bu-reload'
    # The callback's stdout went to stderr, and the request file is gone
    assert_output 'file=unset'
    assert_reloads 'widget changed'
}

function test_reload_request_from_subprocess { #@test
    run_case 'wrapped bash -c "bu_request_reload from-a-subprocess"'
    assert_success
    assert_reloads from-a-subprocess
}

function test_reload_no_request { #@test
    run_case 'wrapped true; wrapped bash -c true'
    assert_success
    assert_output ''
    assert_reloads
}

function test_reload_keeps_exit_status { #@test
    run_case 'f() { bu_request_reload x; return 7; }; wrapped f 2>/dev/null; echo "rc=$?"'
    assert_output 'rc=7'
    assert_reloads x
}

function test_reload_several_requests_and_newlines { #@test
    run_case 'f() { bu_request_reload $'"'"'one\ntwo'"'"'; bu_request_reload; bu_request_reload a b; }; wrapped f'
    assert_reloads 'one two|reload requested|a b'
}

function test_reload_request_creates_directory_and_never_fails { #@test
    run_case 'BU_RELOAD_REQUEST_FILE=$BU_OUT_DIR/new/dir/file; bu_request_reload x; echo "rc=$?"; cat "$BU_RELOAD_REQUEST_FILE"
BU_RELOAD_REQUEST_FILE=/dev/null/dir/file; bu_request_reload x; echo "rc=$?"
BU_RELOAD_REQUEST_FILE=$BU_OUT_DIR; bu_request_reload x; echo "rc=$?"'
    assert_output $'rc=0\nx\nrc=0\nrc=0'
}

# MARK: Nesting

function test_reload_nested_in_same_shell { #@test
    run_case 'wrapped wrapped bu_request_reload nested'
    assert_reloads nested
}

function test_reload_nested_in_child_process { #@test
    run_case 'wrapped bash -c "wrapped bu_request_reload inner"'
    refute_output --partial 'needs a reload'
    assert_reloads inner
}

function test_reload_nested_in_subshell { #@test
    run_case 'f() { ( wrapped bu_request_reload sub ); }; wrapped f'
    refute_output --partial 'needs a reload'
    assert_reloads sub
}

function test_reload_parent_gone { #@test
    # An editor started from a command that has since ended
    run_case 'true & pid=$!; wait "$pid"
export BU_RELOAD_REQUEST_FILE=$BU_TMP_DIR/bu-reload.$pid
wrapped bu_request_reload orphaned
[[ ! -e "$BU_RELOAD_REQUEST_FILE" ]] && echo "not written"'
    assert_output --partial 'not written'
    assert_reloads orphaned
}

function test_reload_after_interrupted_call { #@test
    # Ctrl-C unwinds to the prompt without __bu_cli_reload_leave
    run_case 'interrupted() { local -A __bu_cli_reload=(); __bu_cli_reload_enter; bu_request_reload stale; }
interrupted
wrapped bu_request_reload fresh
echo "file=${BU_RELOAD_REQUEST_FILE-unset}"'
    assert_output --partial 'file=unset'
    assert_reloads fresh
}

# MARK: Callback

function test_reload_piped_cannot_reload { #@test
    run_case 'wrapped bu_request_reload piped 2>&1 | cat'
    assert_output --partial 'needs a reload'
    assert_output --partial piped
    assert_reloads
}

function test_reload_without_callback { #@test
    run_case 'BU_RELOAD_CALLBACK=; wrapped bu_request_reload orphan'
    assert_output --partial 'needs a reload'
    assert_output --partial orphan
    assert_reloads
}

function test_reload_requests_during_callback_are_dropped { #@test
    run_case 'on_reload() { echo "reload: $*" >>"$LOG"; bu_request_reload again; wrapped bu_request_reload nested; }
wrapped bu_request_reload first; wrapped true'
    assert_reloads first
}

function test_reload_callback_assigning_common_names { #@test
    # Activation scripts assign plain globals under the wrapper frame
    run_case 'on_reload() { rc=99; file=x; parent=y; reasons=z; }
f() { bu_request_reload x; return 3; }
wrapped f; echo "rc=$? global=$rc,$file"'
    assert_output 'rc=3 global=99,x'
}

function test_reload_bu_function { #@test
    # The real wrapper, with a command that runs as a subprocess
    run_case 'mkdir -p "$BU_OUT_DIR/cmds"
printf "%s\n" "#!/usr/bin/env bash" "source \"$BU_DIR\"/bu_entrypoint.sh" "bu_request_reload from-command" "exit 5" > "$BU_OUT_DIR/cmds/bu-touch-widget.sh"
chmod +x "$BU_OUT_DIR/cmds/bu-touch-widget.sh"
BU_COMMANDS[touch-widget]=$BU_OUT_DIR/cmds/bu-touch-widget.sh
bu touch-widget 2>/dev/null; echo "rc=$?"'
    assert_line 'rc=5'
    assert_reloads from-command
}

# MARK: Settings

function test_reload_set_config { #@test
    run_case 'bu_config_register BU_TEST_RELOADING --reload --default a
bu set-config BU_TEST_RELOADING b; bu set-config --unset BU_TEST_RELOADING'
    assert_success
    assert_reloads 'BU_TEST_RELOADING changed' 'BU_TEST_RELOADING changed'
}

function test_reload_set_config_not_declared { #@test
    # Registering again without --reload takes the property back
    run_case 'bu_config_register BU_TEST_RELOADING --reload --default a
bu_config_register BU_TEST_RELOADING --default a
bu set-config BU_TEST_RELOADING b; bu set-config --unset BU_TEST_RELOADING'
    assert_success
    assert_reloads
}

function test_reload_set_config_dry_run { #@test
    run_case 'bu_config_register BU_TEST_RELOADING --reload --default a
bu set-config --dry-run BU_TEST_RELOADING b'
    assert_success
    assert_reloads
}

function test_reload_set_config_file { #@test
    run_case 'bu_config_register BU_TEST_RELOADING --reload --default a
bu set-config --file "$BU_OUT_DIR/other.sh" BU_TEST_RELOADING b'
    assert_success
    assert_reloads
    # The file the phase reads, named explicitly
    run_case 'bu_config_register BU_TEST_RELOADING --reload --default a
bu set-config --file "$BU_CONFIG_LOCAL_FILE" BU_TEST_RELOADING b'
    assert_success
    assert_reloads 'BU_TEST_RELOADING changed'
}

function test_reload_get_config_column { #@test
    run_case 'bu_config_register BU_TEST_RELOADING --reload --default a
bu_config_register BU_TEST_STEADY --default a
bu get-config "BU_TEST_*" --format tsv --columns name,reload | sort
bu get-config BU_TEST_STEADY --format jsonl | jq -r "keys_unsorted[-1]"'
    assert_output $'BU_TEST_RELOADING\ttrue\nBU_TEST_STEADY\t\nreload'
}
