# Progress bar for long loops in commands.
#
#   local i=0
#   for file in "${files[@]}"
#   do
#       bu_progress copy "$i" "${#files[@]}" files
#       cp -- "$file" "$dest"
#       i=$((i + 1))
#   done
#   bu_progress copy "$i" "${#files[@]}" files
#   bu_progress_end
#
# draws one line on stderr, which each call rewrites:
#
#   copy [############------------------]  40% 12/30 files
#
# WHEN IT DRAWS: the BU_PROGRESS setting.
#   auto (default) draws when stderr is a terminal and TERM is not dumb,
#   always draws even when stderr is redirected, never does not draw.
#   Nothing is drawn during autocompletion. Redraws are at least
#   BU_PROGRESS_INTERVAL_MS apart, so it can be called for every item.
#
# OTHER OUTPUT WHILE A BAR IS SHOWN.
#   bu_log_* (except bu_log_tty) and the exit handler erase the bar before
#   they print, and the next bu_progress call draws it again. Nothing else
#   knows about the bar: call bu_progress_end before a plain `printf >&2`,
#   before printing to stdout, and before a child process that prints.
#
# WHERE TO CALL IT.
#   The state is kept in shell variables, so call bu_progress and
#   bu_progress_end from the shell that owns the loop, not from a subshell or
#   a pipeline stage (`... | while read`): those change only their own copy,
#   and the parent does not learn that a bar is on the screen. Feed such a
#   loop with `while read ...; do ...; done < <(...)` instead.
#
# See "Progress bar" in docs/technical_reference.md.

# bash-ide source=./bu_core_base.sh
# shellcheck source=./bu_core_base.sh
source "$BU_NULL"

# Minimum time between two redraws, in milliseconds. Tunable via the
# environment; not a registered setting because it is a plain integer.
declare -g BU_PROGRESS_INTERVAL_MS=${BU_PROGRESS_INTERVAL_MS:-100}

# Whether a bar is on the screen. bu_core_base.sh reads it before printing a
# log line or a traceback.
declare -g __BU_PROGRESS_SHOWN=false
# LABEL and DONE of the last call. An empty DONE means that no phase is running.
declare -g __BU_PROGRESS_LABEL=
declare -g __BU_PROGRESS_DONE=
# Terminal width, looked up once per phase
declare -g __BU_PROGRESS_WIDTH=80
# Time of the last redraw, in microseconds
declare -g __BU_PROGRESS_DRAWN_US=0

# *Description*:
# Check whether `bu_progress` may draw, from `BU_PROGRESS` and stderr
#
# *Returns*:
# - Exit code 0 if it may draw, 1 otherwise
#
# *Notes*:
# - Only use as a condition, never as a bare statement under `set -e`
__bu_progress_is_enabled()
{
    if bu_env_is_in_autocomplete
    then
        return 1
    fi
    case "${BU_PROGRESS:-auto}" in
    always) return 0 ;;
    never) return 1 ;;
    esac
    # A dumb terminal prints the erase sequence instead of acting on it
    [[ -t 2 && "${TERM:-dumb}" != dumb ]]
}

# *Description*:
# Look up the terminal width
#
# *Returns*:
# - `$__BU_PROGRESS_WIDTH`: number of columns, 80 if unknown
__bu_progress_lookup_width()
{
    local -r positive_regex='^0*[1-9][0-9]*$'
    local size=

    __BU_PROGRESS_WIDTH=80
    if [[ "${COLUMNS:-}" =~ $positive_regex ]]
    then
        __BU_PROGRESS_WIDTH=$((10#$COLUMNS))
        return 0
    fi
    # Scripts do not inherit COLUMNS. This prints "ROWS COLUMNS", which is
    # "0 0" for a terminal that was never given a size.
    size=$(stty size <&2 2>/dev/null) || size=
    size=${size##* }
    if [[ "$size" =~ $positive_regex ]]
    then
        __BU_PROGRESS_WIDTH=$((10#$size))
    fi
    return 0
}

# *Description*:
# Erase the bar if one is shown. The phase goes on, and its next
# `bu_progress` call draws at once.
__bu_progress_erase()
{
    if "$__BU_PROGRESS_SHOWN"
    then
        __BU_PROGRESS_SHOWN=false
        # Never fail: the exit handler runs this under `set -e` and still has
        # cleanups to run when the terminal is gone.
        printf '\r\e[K' >&2 || true
    fi
    return 0
}

# *Description*:
# Draw or update a progress bar on stderr. Call it once per item; the header
# of this file has the usage loop.
#
# *Params*:
# - `$1`: label. A different label starts a new phase.
# - `$2`: number of items done. More than the total is shown as the total.
# - `$3`: total number of items. 0 is shown as a finished phase.
# - `$4` (optional): unit shown after the counts, e.g. `files`
#
# *Returns*:
# - Exit code 1 if DONE or TOTAL is not a non-negative integer, 0 otherwise
#
# *Notes*:
# - Redraws at most once per `BU_PROGRESS_INTERVAL_MS`, except for the first
#   frame of a phase (new label, or DONE went down), the frame where DONE is
#   TOTAL, and the first frame after the bar was erased.
bu_progress()
{
    local -r label=${1-}
    local -r unit=${4-}
    local -r integer_regex='^[0-9]+$'
    local num_done total
    local interval_ms=${BU_PROGRESS_INTERVAL_MS:-100}
    local now_us elapsed_us
    local percent=100 cells=30 limit filled
    local counts tail line bar_done bar_todo

    # Checked before anything that depends on the terminal, so that a bad
    # call also fails in tests, where stderr is not one.
    if [[ ! "${2-}" =~ $integer_regex || ! "${3-}" =~ $integer_regex ]]
    then
        bu_log_err -i 1 "bu_progress: DONE and TOTAL must be non-negative integers, got '${2-}' and '${3-}'"
        return 1
    fi

    if ! __bu_progress_is_enabled
    then
        return 0
    fi

    # 10#: a leading zero would make them octal
    num_done=$((10#$2))
    total=$((10#$3))

    if [[ -z "$__BU_PROGRESS_DONE" || "$label" != "$__BU_PROGRESS_LABEL" ]] ||
        ((num_done < __BU_PROGRESS_DONE))
    then
        # A new phase: forget the bar on the screen so that this frame, which
        # overwrites it, is drawn at once.
        __BU_PROGRESS_SHOWN=false
        __bu_progress_lookup_width
    fi
    __BU_PROGRESS_LABEL=$label
    __BU_PROGRESS_DONE=$num_done

    if ((num_done > total))
    then
        num_done=$total
    fi

    # Strip every non-digit: the decimal point follows the locale. Bash 4.4
    # has no EPOCHREALTIME.
    now_us=${EPOCHREALTIME-}
    now_us=${now_us//[!0-9]/}
    if [[ -z "$now_us" ]]
    then
        now_us=$((${SECONDS:-0} * 1000000))
    fi

    if "$__BU_PROGRESS_SHOWN" && ((num_done != total))
    then
        if [[ ! "$interval_ms" =~ $integer_regex ]]
        then
            interval_ms=100
        fi
        elapsed_us=$((now_us - __BU_PROGRESS_DRAWN_US))
        # Negative when the clock was set back: draw, or the bar would freeze
        if ((elapsed_us >= 0 && elapsed_us < 10#$interval_ms * 1000))
        then
            return 0
        fi
    fi

    if ((total > 0))
    then
        percent=$((num_done * 100 / total))
    fi
    counts="$num_done/$total${unit:+ $unit}"
    printf -v tail '] %3d%% %s' "$percent" "$counts"

    # A line that wraps cannot be erased with \r, and some terminals wrap as
    # soon as the last column is written.
    limit=$((__BU_PROGRESS_WIDTH - 1))
    if ((${#label} + 2 + cells + ${#tail} > limit))
    then
        cells=$((limit - ${#label} - 2 - ${#tail}))
    fi
    if ((cells >= 5))
    then
        filled=$cells
        if ((total > 0))
        then
            filled=$((num_done * cells / total))
        fi
        printf -v bar_done '%*s' "$filled" ''
        printf -v bar_todo '%*s' "$((cells - filled))" ''
        line="$label [${bar_done// /#}${bar_todo// /-}$tail"
    else
        line="$label $counts"
    fi
    # A newline or tab, e.g. from a file name in the label, takes more than
    # the one cell it is counted as.
    line=${line//[[:cntrl:]]/?}
    line=${line:0:limit}

    __BU_PROGRESS_SHOWN=true
    __BU_PROGRESS_DRAWN_US=$now_us
    printf '\r\e[K%s' "$line" >&2 || true
    return 0
}

# *Description*:
# Erase the progress bar, if one is shown, and end its phase. Safe to call
# repeatedly and when nothing was drawn.
#
# *Notes*:
# - Call it after the loop, and before anything other than `bu_log_*` prints
bu_progress_end()
{
    __bu_progress_erase
    __BU_PROGRESS_LABEL=
    __BU_PROGRESS_DONE=
    return 0
}
