#!/usr/bin/env -S bats --jobs 16

# Tests for the progress bar in lib/core/bu_core_progress.sh, and for the
# places in lib/core/bu_core_base.sh that erase it (log lines, exit handler).
#
# Each test writes a fixture and sources it from a clean shell with the
# entrypoint loaded and `set -eu` on. TERM=dumb degrades all tput codes to
# empty. Assertions see `\r\e[K` as `<E>`, so `<E>text` is a drawn frame and
# a `<E>` followed by anything else is an erased bar.

setup() {
    load "test_helper/bats-assert/load.bash"
    load "test_helper/bats-support/load.bash"

    DIR="$( cd "$( dirname "$BATS_TEST_FILENAME" )" >/dev/null 2>&1 && pwd )"
    TOOL="$BATS_TEST_TMPDIR/my-tool.sh"
    RUNNER="$BATS_TEST_TMPDIR/runner.sh"
    # Long enough that only the frames that are always drawn appear
    LONG=BU_PROGRESS_INTERVAL_MS=100000

    cat > "$RUNNER" <<'EOF'
source "$1"/bu_entrypoint.sh >/dev/null 2>&1
set -eu
source "$2"
EOF
}

# Write the fixture script from stdin.
function write_tool {
    cat > "$TOOL"
}

# Run a command in a clean environment, stdout and stderr merged. stdin is
# /dev/null because `bash -c` reads ~/.bashrc when stdin is a socket and SHLVL
# is unset (it takes that for an sshd command).
# Args: [extra environment assignments...] -- command...
function run_clean {
    local -a assignments=()
    while [[ "$1" != -- ]]
    do
        assignments+=("$1")
        shift
    done
    shift
    run env -i HOME="$HOME" PATH="$PATH" TERM=dumb COLUMNS=80 \
        BU_OUT_DIR="$BATS_TEST_TMPDIR/out" "${assignments[@]}" "$@" </dev/null
    output=${output//$'\r\e[K'/<E>}
}

# Run the fixture with stderr redirected.
# Args: extra environment assignments
function run_tool {
    run_clean "$@" -- bash -c "$(< "$RUNNER")" _ "$DIR/.." "$TOOL"
}

# Run the fixture on a terminal, with both BSD/macOS and util-linux script(1).
# Args: extra environment assignments
function run_tool_tty {
    local command_line
    if [[ "$OSTYPE" == darwin* ]]
    then
        run_clean "$@" -- script -q /dev/null bash "$RUNNER" "$DIR/.." "$TOOL"
    else
        printf -v command_line 'bash %q %q %q' "$RUNNER" "$DIR/.." "$TOOL"
        run_clean "$@" -- script -qec "$command_line" /dev/null
    fi
    # The terminal ends lines with \r\n
    output=${output//$'\r'/}
}

# MARK: When to draw

function write_draw_tool {
    write_tool <<'EOF'
bu_progress copy 1 4 files
bu_progress copy 4 4 files
bu_progress_end
echo done
EOF
}

function test_progress_auto_redirected_prints_nothing { #@test
    write_draw_tool
    run_tool TERM=xterm
    assert_success
    assert_output done
}

function test_progress_auto_terminal_draws_and_erases { #@test
    write_draw_tool
    run_tool_tty TERM=xterm
    assert_success
    assert_output --partial "<E>copy [#######-----------------------]  25% 1/4 files<E>copy [##############################] 100% 4/4 files<E>done"
}

function test_progress_auto_dumb_terminal_prints_nothing { #@test
    write_draw_tool
    run_tool_tty TERM=dumb
    assert_success
    assert_output --partial done
    refute_output --partial '<E>'
    refute_output --partial copy
}

function test_progress_never_on_terminal_prints_nothing { #@test
    write_draw_tool
    run_tool_tty TERM=xterm BU_PROGRESS=never
    assert_success
    assert_output --partial done
    refute_output --partial '<E>'
    refute_output --partial copy
}

function test_progress_autocomplete_prints_nothing { #@test
    write_tool <<'EOF'
COMP_CWORD=1
bu_progress copy 1 4
bu_progress_end
echo done
EOF
    run_tool BU_PROGRESS=always
    assert_success
    assert_output done
}

# MARK: Throttling

function write_loop_tool {
    write_tool <<'EOF'
for i in 0 1 2 3 4
do
    bu_progress copy "$i" 4
done
EOF
}

readonly FRAME_0='<E>copy [------------------------------]   0% 0/4'
readonly FRAME_1='<E>copy [#######-----------------------]  25% 1/4'
readonly FRAME_2='<E>copy [###############---------------]  50% 2/4'
readonly FRAME_3='<E>copy [######################--------]  75% 3/4'
readonly FRAME_4='<E>copy [##############################] 100% 4/4'

function test_progress_long_interval_draws_first_and_last { #@test
    write_loop_tool
    run_tool BU_PROGRESS=always "$LONG"
    assert_success
    assert_output "$FRAME_0$FRAME_4"
}

function test_progress_long_interval_without_epochrealtime { #@test
    write_loop_tool
    sed -i.bak '1i\
unset EPOCHREALTIME
' "$TOOL"
    run_tool BU_PROGRESS=always "$LONG"
    assert_success
    assert_output "$FRAME_0$FRAME_4"
}

function test_progress_zero_interval_draws_every_frame { #@test
    write_loop_tool
    run_tool BU_PROGRESS=always BU_PROGRESS_INTERVAL_MS=0
    assert_success
    assert_output "$FRAME_0$FRAME_1$FRAME_2$FRAME_3$FRAME_4"
}

function test_progress_interval_elapsed_draws { #@test
    # A whole second, because that is the resolution of the Bash 4.4 clock
    write_tool <<'EOF'
bu_progress copy 1 4
sleep 1.1
bu_progress copy 3 4
EOF
    run_tool BU_PROGRESS=always BU_PROGRESS_INTERVAL_MS=1000
    assert_success
    assert_output "$FRAME_1$FRAME_3"
}

function test_progress_new_label_draws_at_once { #@test
    write_tool <<'EOF'
bu_progress copy 1 4
bu_progress copy 2 4
bu_progress hash 2 4
bu_progress hash 3 4
EOF
    run_tool BU_PROGRESS=always "$LONG"
    assert_success
    assert_output "$FRAME_1${FRAME_2/copy/hash}"
}

function test_progress_restart_draws_at_once { #@test
    write_tool <<'EOF'
bu_progress copy 2 4
bu_progress copy 3 4
bu_progress copy 1 4
bu_progress copy 2 4
EOF
    run_tool BU_PROGRESS=always "$LONG"
    assert_success
    assert_output "$FRAME_2$FRAME_1"
}

# MARK: Counts

function test_progress_done_above_total { #@test
    write_tool <<'EOF'
bu_progress copy 9 4
EOF
    run_tool BU_PROGRESS=always
    assert_success
    assert_output "$FRAME_4"
}

function test_progress_total_zero_is_finished { #@test
    write_tool <<'EOF'
bu_progress copy 0 0 files
EOF
    run_tool BU_PROGRESS=always
    assert_success
    assert_output '<E>copy [##############################] 100% 0/0 files'
}

function test_progress_leading_zeros_are_decimal { #@test
    write_tool <<'EOF'
bu_progress copy 08 09
EOF
    run_tool BU_PROGRESS=always
    assert_success
    assert_output '<E>copy [##########################----]  88% 8/9'
}

function test_progress_non_integer_fails_even_when_never { #@test
    write_tool <<'EOF'
tool_main() {
    bu_progress copy 1.5 4 || echo "rc=$?"
    bu_progress copy 1 -4 || echo "rc=$?"
    bu_progress copy || echo "rc=$?"
}
tool_main
EOF
    run_tool BU_PROGRESS=never
    assert_success
    assert_output "ERR     my-tool.sh:2[tool_main] bu_progress: DONE and TOTAL must be non-negative integers, got '1.5' and '4'
rc=1
ERR     my-tool.sh:3[tool_main] bu_progress: DONE and TOTAL must be non-negative integers, got '1' and '-4'
rc=1
ERR     my-tool.sh:4[tool_main] bu_progress: DONE and TOTAL must be non-negative integers, got '' and ''
rc=1"
}

# MARK: Width

function test_progress_narrow_terminal_shrinks_bar { #@test
    write_tool <<'EOF'
bu_progress copy 2 4 files
EOF
    run_tool BU_PROGRESS=always COLUMNS=31
    assert_success
    assert_output '<E>copy [####----]  50% 2/4 files'
}

function test_progress_drops_bar_below_five_cells { #@test
    write_tool <<'EOF'
bu_progress copy 2 4 files
EOF
    run_tool BU_PROGRESS=always COLUMNS=28
    assert_success
    assert_output '<E>copy [##---]  50% 2/4 files'
    run_tool BU_PROGRESS=always COLUMNS=27
    assert_success
    assert_output '<E>copy 2/4 files'
}

function test_progress_long_label_is_cut { #@test
    write_tool <<'EOF'
bu_progress abcdefghijklmnopq 2 4 files
EOF
    run_tool BU_PROGRESS=always COLUMNS=20
    assert_success
    assert_output '<E>abcdefghijklmnopq 2'
}

function test_progress_width_from_terminal_without_columns { #@test
    write_tool <<'EOF'
stty cols 31 <&2
unset COLUMNS
bu_progress copy 2 4 files
stty cols 80 <&2
unset COLUMNS
bu_progress copy 3 4 files
bu_progress_end
EOF
    # The second frame is in the same phase, so it keeps the width
    run_tool_tty TERM=xterm BU_PROGRESS_INTERVAL_MS=0
    assert_success
    assert_output --partial '<E>copy [####----]  50% 2/4 files<E>copy [######--]  75% 3/4 files<E>'
}

function test_progress_unknown_width_is_80 { #@test
    write_tool <<'EOF'
unset COLUMNS
bu_progress "$(printf 'x%.0s' {1..100})" 2 4
EOF
    run_tool BU_PROGRESS=always
    assert_success
    assert_output "<E>$(printf 'x%.0s' {1..79})"
}

function test_progress_newline_in_label_stays_on_one_line { #@test
    write_tool <<'EOF'
bu_progress $'co\npy' 4 4
EOF
    run_tool BU_PROGRESS=always
    assert_success
    assert_output "${FRAME_4/copy/co?py}"
}

# MARK: Erasing

function test_progress_end_erases_once { #@test
    write_tool <<'EOF'
bu_progress_end
bu_progress copy 1 4
bu_progress_end
bu_progress_end
echo done
EOF
    run_tool BU_PROGRESS=always
    assert_success
    assert_output "$FRAME_1<E>done"
}

function test_progress_end_resets_phase { #@test
    write_tool <<'EOF'
bu_progress copy 1 4
bu_progress_end
COLUMNS=31
bu_progress copy 2 4 files
EOF
    run_tool BU_PROGRESS=always "$LONG"
    assert_success
    assert_output "$FRAME_1<E><E>copy [####----]  50% 2/4 files"
}

function test_progress_log_line_erases_and_next_call_redraws { #@test
    write_tool <<'EOF'
bu_progress copy 1 4
bu_log_warn hello
bu_progress copy 2 4
EOF
    run_tool BU_PROGRESS=always "$LONG"
    assert_success
    assert_output "$FRAME_1<E>WARN    my-tool.sh:2[source] hello
$FRAME_2"
}

function test_progress_suppressed_log_line_keeps_bar { #@test
    write_tool <<'EOF'
bu_progress copy 1 4
bu_log_debug hello
bu_log_cmd_debug echo hello
bu_progress copy 2 4
EOF
    run_tool BU_PROGRESS=always "$LONG"
    assert_success
    assert_output "$FRAME_1"
}

function test_progress_log_cmd_erases { #@test
    # `echo` is run without a log line of its own
    write_tool <<'EOF'
bu_progress copy 1 4
bu_log_cmd_warn echo hello
EOF
    run_tool BU_PROGRESS=always "$LONG"
    assert_success
    assert_output "$FRAME_1<E>hello"
}

function test_progress_exit_handler_erases_before_traceback { #@test
    local script="$BATS_TEST_TMPDIR/failing.sh"
    cat > "$script" <<EOF
source "$DIR/../bu_entrypoint.sh" >/dev/null 2>&1
bu_exit_handler_setup
bu_progress copy 1 4
false
EOF
    run_clean BU_PROGRESS=always -- bash "$script"
    assert_failure 1
    assert_output --partial "$FRAME_1<E>
Script exited with code: 1
Traceback (most recent call last):"
}

function test_progress_warning_and_traceback_on_clean_lines { #@test
    local script="$BATS_TEST_TMPDIR/repro.sh"
    cat > "$script" <<EOF
source "$DIR/../bu_entrypoint.sh" >/dev/null 2>&1
bu_exit_handler_setup
for i in 1 2 3; do bu_progress copy "\$i" 3; done
bu_log_warn "one file skipped"
bu_progress copy 3 3
false
EOF
    run_clean BU_PROGRESS=always "$LONG" -- bash "$script"
    assert_failure 1
    local -r last='<E>copy [##############################] 100% 3/3'
    assert_output --partial "$last<E>WARN    repro.sh:4[main] one file skipped
$last<E>
Script exited with code: 1"
}
