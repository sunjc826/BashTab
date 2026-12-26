# bash-ide source=../../bu_custom_source.sh
# bash-ide source=./bu_core_var.sh
# Note: static.sh should be sourced outside of this file!
# bash-ide source=../../config/bu_config_static.sh
# Note: dynamic.sh should be sourced outside of this file!
# bash-ide source=../../config/bu_config_dynamic.sh

# MARK: Filesystem utilities

# Create directories if they do not exist
#
# @arg $@ {string} args... List of directories to create
#
# @example
# ```bash
# bu_mkdir /tmp/dir1 /tmp/dir2
# ```
# bash-ide parse-func-sig
bu_mkdir()
{
    local missing=()
    local dir
    for dir
    do
        if [[ ! -e "$dir" ]]
        then
            missing+=("$dir")
        fi
    done
    if ((${#missing[@]}))
    then
        mkdir -p "${missing[@]}"
    fi
}

# Convert a path to an absolute path without resolving symlinks
#
# @arg $1 {string} dir Path to convert (relative or absolute)
# @arg $2 {string} [cwd=$PWD] Base directory for resolving relative paths
# @set BU_RET The absolute path
#
# @notes
# - Does not resolve symlinks (use the builtin `realpath` command for that)
# - Simply converts relative paths to absolute paths
# - Removes leading `./` from relative paths before appending to base directory
# - Returns absolute paths unchanged
# - Does not simplify ..
# - No forking is needed as compared to realpath
#
# @example
# ```bash
# bu_realpath /tmp/file  # $BU_RET=/tmp/file
# bu_realpath ../dir  # $BU_RET=$PWD/../dir
# bu_realpath dir /home/user  # $BU_RET=/home/user/dir
# ```
# bash-ide parse-func-sig
bu_realpath()
{
    local -r dir=$1
    local -r cwd=${2:-$PWD}

    case "$dir" in
    /*)
        BU_RET=$dir
        ;;
    *)
        BU_RET=$cwd/${dir#./}
        ;;
    esac
}

BU_BASE_PROC_DIR=$BU_OUT_DIR/proc
BU_PROC_DIR=$BU_BASE_PROC_DIR/$$
BU_CACHE_DIR=$BU_OUT_DIR/cache
BU_NAMED_CACHE_DIR=$BU_CACHE_DIR/named
BU_HASHED_CACHE_DIR=$BU_CACHE_DIR/hashed
BU_LOG_DIR=$BU_OUT_DIR/log
BU_LAST_RUN_CMDS=$BU_LOG_DIR/last_run_cmds.sh
BU_HISTORY=$BU_OUT_DIR/bu_history.sh
BU_TMP_DIR=$BU_OUT_DIR/tmp
BU_PROC_TMP_DIR=$BU_PROC_DIR/tmp
BU_SHIMS_DIR=$BU_DIR/shims

bu_mkdir \
    "$BU_NAMED_CACHE_DIR" \
    "$BU_HASHED_CACHE_DIR" \
    "$BU_LOG_DIR" \
    "$BU_TMP_DIR" \
    "$BU_PROC_TMP_DIR" \
    "$BU_SHIMS_DIR"

# Variables prefixed with BU_PROC_ are process specific
# Opt-in scratch capture avoids a subshell. The fifo path reads only one line:
# leftover lines contaminate later captures, and missing newlines can block.
BU_PROC_FIFO=$BU_PROC_DIR/scratch.fifo
BU_PROC_FILE=$BU_PROC_DIR/scratch.txt
# Use an fd to further reduce overhead
# TODO: Think about fds leaking if we re-source the file, e.g. when overridding source-once
BU_PROC_FIFO_FD=
# Probably have some kind of cleanup policy
if [[ ${BU_PROC_SCRATCH_ENABLED:-false} == true ]]
then
    if [[ ! -e "$BU_PROC_DIR" ]]
    then
        mkdir "$BU_PROC_DIR"
    fi
    if [[ ! -e "$BU_PROC_FIFO" ]]
    then
        mkfifo "$BU_PROC_FIFO"
    fi
    exec {BU_PROC_FIFO_FD}<>"$BU_PROC_FIFO"
fi

BU_ENV_IS_MACOS=
# Detect if we are in WSL
BU_ENV_IS_WSL=
case "$(uname -s)" in
Darwin)
    BU_ENV_IS_MACOS=true
    BU_ENV_IS_WSL=false
    ;;
Linux)
    BU_ENV_IS_MACOS=false
    read -r < /proc/version
    if [[ "$REPLY" = *Microsoft* ]]
    then
        BU_ENV_IS_WSL=true
    else
        BU_ENV_IS_WSL=false
    fi
    ;;
*)
    echo "Unrecognized uname: $(uname -s)" >&2
esac


# MARK: Conversion utilities

# Execute a command and capture its output into the global variable `BU_RET`,
# then print `BU_RET` to stdout in the specified format.
#
# @arg $@ {string} args... Command to execute
# @option --str or --spaces: Specify the output format. `--str` prints `BU_RET` as a single string,
#   while `--spaces` prints each element of `BU_RET` on a new line. Default is `--spaces`.
# @stdout Formatted output of `BU_RET` from the executed command
#
# @returns
# - Exit code of the executed command
#
# @example
# ```bash
# some_command() { BU_RET=hello; }
# bu_ret_to_stdout --str some_command  # stdout=hello
#
# some_command2() { BU_RET=(hello world); }
# # Note that --str will only print the first element of the array
# bu_ret_to_stdout --str some_command2  # stdout='hello'
# bu_ret_to_stdout --spaces some_command2 # stdout='hello world '
# bu_ret_to_stdout --lines some_command2  # stdout='hello\nworld\n'
# ```
bu_ret_to_stdout()
{
    local mode=str
    case "$1" in
    --str|--spaces|--lines)
        mode=${1#--}
        shift
        ;;
    -*)
        echo "Unrecognized option $1" >&2
        return 1
        ;;
    esac

    "$@"
    local exit_code=$?    
    case "$mode" in
    str)
        printf '%s' "$BU_RET"
        ;;
    spaces)
        printf '%s ' "${BU_RET[@]}"
        ;;
    lines)
        printf '%s\n' "${BU_RET[@]}" 
        ;;
    esac
    return "$exit_code"
}

# Capture command stdout into BU_RET (or --outparam).
# By default, --str returns the whole output with trailing newlines stripped
# ($() semantics), --spaces returns every word, and --lines returns each line.
# BU_PROC_SCRATCH_ENABLED enables the legacy fifo/scratch-file path (except
# by default on WSL). --no-proc bypasses it; --proc falls back to a subshell
# when no scratch fd exists. The opt-in fifo path reads only the first line
# and requires a trailing newline; leftover lines affect subsequent captures.
bu_stdout_to_ret()
{
    local mode=str
    local is_proc=
    local outparam_name=BU_RET
    local shift_by
    while (($#))
    do
        shift_by=1
        case "$1" in
        --str|--spaces|--lines)
            mode=${1#--}
            ;;
        --proc)
            is_proc=true
            ;;
        --no-proc)
            is_proc=false
            ;;
        -o|--outparam)
            outparam_name=$2
            shift_by=2
            ;;
        -*)
            echo "Unrecognized option $1" >&2
            return 1
            ;;
        *)
            break
            ;;
        esac
        shift "$shift_by"
    done

    if [[ -z "${BU_PROC_FIFO_FD:-}" ]]
    then
        is_proc=false
    fi
    if [[ -z "$is_proc" ]]
    then
        if "$BU_ENV_IS_WSL"
        then
            # WSL doesn't have the best filesystem performance,
            # so there's not much to gain from the proc file optimization
            is_proc=false
        else
            is_proc=true
        fi
    fi
    local -n __bu_stdout_to_ret_outvar=$outparam_name
    local exit_code=
    case "$mode" in
    str)
        if "$is_proc"
        then
            __bu_stdout_to_ret_outvar=
            "$@" >&"$BU_PROC_FIFO_FD"
            exit_code=$?
            # We must have a newline, we assume that a non-zero exit code does not guarantee a newline
            (( exit_code == 0 )) && read -r "${outparam_name?}" <&"$BU_PROC_FIFO_FD"
        else
            __bu_stdout_to_ret_outvar=$("$@")
            exit_code=$?
        fi
        ;;
    spaces)
        # Note that the behavior is slightly different between is_proc true and false
        # For multiline output, is_proc=true will only process the first line
        if "$is_proc"
        then
            __bu_stdout_to_ret_outvar=()
            "$@" >&"$BU_PROC_FIFO_FD"
            exit_code=$?
            read -r -a "${outparam_name?}" <&"$BU_PROC_FIFO_FD"
        else
            __bu_stdout_to_ret_outvar=($("$@"))
            exit_code=$?
        fi
        ;;
    lines)
        if "$is_proc"
        then
            __bu_stdout_to_ret_outvar=()
            "$@" >"$BU_PROC_FILE"
            exit_code=$?
            mapfile -t "$outparam_name" <"$BU_PROC_FILE"
        else
            local fd
            exec {fd}< <("$@")
            local pid=$!
            mapfile -t "$outparam_name" <&"$fd"
            wait "$pid"
            exit_code=$?
        fi
        ;;
    esac
    return "$exit_code"
}

# Read the entire content of a file into a string variable
#
# @arg $1 {string} file File to read
# @arg $2 {string} [ret=BU_RET] Name of the variable to store the result in
# @set BU_RET or the variable named in `$2`: Content of the file as a string
#
# @example
# ```bash
# bu_cat_str /path/to/file # $BU_RET contains the file content as a string
# bu_cat_str /path/to/file MY_VAR # $MY_VAR contains the file content as a string
# ```
# bash-ide parse-func-sig
bu_cat_str()
{
    local file=$1
    local ret=${2:-BU_RET}
    eval "$ret"=
    mapfile -d '' "$ret" <"$file"
}

# Read the entire content of a file into an array variable, splitting by lines
#
# @arg $1 {string} file File to read
# @arg $2 {string} [ret=BU_RET] Name of the array variable to store the result in
# @set BU_RET[@] or the array variable named in `$2`: Content of the file as an array of lines
#
# @example
# ```bash
# bu_cat_arr /path/to/file # ${BU_RET[@]} contains the file content as an array of lines
# bu_cat_arr /path/to/file MY_ARR # ${MY_ARR[@]} contains the file content as an array of lines
# ```
# bash-ide parse-func-sig
bu_cat_arr()
{
    local file=$1
    local ret=${2:-BU_RET}
    mapfile -t "$ret" <"$file"
}

# Append the content of a file to an existing array variable, splitting by lines
#
# @arg $1 {string} file File to read
# @arg $2 {string} [ret=BU_RET] Name of the array variable to append to
# @set BU_RET[@] or the array variable named in `$2`: Content of the file appended to the array
#
# @example
# ```bash
# bu_cat_arr_append /path/to/file # ${BU_RET[@]} has the file content appended
# bu_cat_arr_append /path/to/file MY_ARR # ${MY_ARR[@]} has the file content appended
# ```
# bash-ide parse-func-sig
bu_cat_arr_append()
{
    local file=$1
    local ret=${2:-BU_RET}
    mapfile -t <"$file"
    eval "$ret"+=\( \"\${MAPFILE[@]}\" \)
}

# MARK: Command script header parsing

# Command scripts declare metadata in `# Key: value` header comments near the
# top of the file (see docs/structured_output.md, "Command discovery and the
# # Synopsis convention").  These two functions provide a single memoized
# parser so every consumer (Dispatch, Synopsis, Fields, Tab-Execute,
# Help-Topic, and future headers) reads the header exactly once per file
# instead of running its own awk per header type.

# path -> newline-joined "key<TAB>value" lines for every recognized header.
declare -A -g __BU_COMMAND_HEADER_BLOCK=()
# path -> "1" once parsed (the block itself may legitimately be empty).
declare -A -g __BU_COMMAND_HEADER_PARSED=()
# path -> "Dispatch" header value, pre-extracted by the batch parser so the
# scan's hot path (__bu_command_dispatch_decl) is a single assoc lookup.
declare -A -g __BU_COMMAND_HEADER_DISPATCH=()

# Parse a command script's `# Key: value` header comments into the header
# cache.  Idempotent and memoized by path: the first call runs one awk pass
# over the file; later calls are no-ops.  The cache is invalidated wholesale
# at the start of each command-registry scan (see __bu_init_env_commands),
# which is the natural boundary — a scan re-reads the filesystem, so any
# cached header may be stale.  No per-file stat fingerprinting is needed.
#
# @arg $1 {string} file Path to the command script
#
# @returns
# - Always exits 0 (a missing file caches an empty header block — a normal,
#   non-fatal condition).
#
# @notes
# - Directive headers (`Dispatch`, `Tab-Execute`, `Tab-Execute-Field`) are
#   only honored within the first 8 lines so they must sit at the very top
#   of the file; all other headers are honored within the first 30 lines.
#   A Column run starting in that window continues until its first non-Column line.
# - Values are extracted verbatim (no variable/command substitution) with
#   leading space after the colon and trailing whitespace trimmed.
# bash-ide parse-func-sig
__bu_command_headers_parse()
{
    local -r file=$1
    [[ -n "${__BU_COMMAND_HEADER_PARSED[$file]:-}" ]] && return 0
    if [[ ! -f "$file" ]]
    then
        # Missing file: mark parsed with an empty block so repeated lookups
        # of a known-bad path don't re-check existence every time.
        __BU_COMMAND_HEADER_BLOCK[$file]=
        __BU_COMMAND_HEADER_PARSED[$file]=1
        return 0
    fi
    __BU_COMMAND_HEADER_BLOCK[$file]=$(awk '
        FNR > 30 && !(column_run && /^#[[:space:]]*Column:[[:space:]]/) { exit }
        { column_run = ($0 ~ /^#[[:space:]]*Column:[[:space:]]/) }
        /^#[[:space:]]*[A-Za-z][A-Za-z0-9-]*:[[:space:]]/ {
            line = $0
            sub(/^#[[:space:]]*/, "", line)
            key = line
            sub(/:.*/, "", key)
            # Directive headers must sit at the top of the file (lines 1-8).
            if ((key == "Dispatch" || key == "Tab-Execute" || key == "Tab-Execute-Field") && FNR > 8) next
            val = line
            sub(/^[^:]*:[[:space:]]*/, "", val)
            sub(/[[:space:]]+$/, "", val)
            print key "\t" val
        }
    ' "$file" 2>/dev/null)
    __BU_COMMAND_HEADER_PARSED[$file]=1
    return 0
}

# Read a single header value from a command script via the memoized header
# cache.  The value extraction is pure bash; the parse memo means a file is
# awk-scanned once and only re-scanned when its mtime:size changes.
#
# @arg $1 {string} file Path to the command script
# @arg $2 {string} key Header key (e.g. `Synopsis`, `Fields`)
# @arg $3 {var} _hdr_out Name of the variable to receive the value (nameref)
#
# @returns
# - Always exits 0 (a missing key or file yields an empty value — a normal,
#   non-fatal condition, so this is safe to call under `set -e`).
# bash-ide parse-func-sig
__bu_command_header_get()
{
    local -r file=$1
    local -r key=$2
    local -n _hdr_out=$3
    _hdr_out=
    __bu_command_headers_parse "$file"
    local block=$'\n'${__BU_COMMAND_HEADER_BLOCK[$file]}
    if [[ "$block" == *$'\n'"$key"$'\t'* ]]
    then
        local rest=${block#*$'\n'"$key"$'\t'}
        _hdr_out=${rest%%$'\n'*}
    fi
    return 0
}

# *Description*:
# Read every value of a repeated header, in declaration order.
# *Params*:
# - `$1`: File; `$2`: header key; `$3`: output array name.
__bu_command_header_get_all()
{
    local -n _hga_out=$3
    local _hga_line
    _hga_out=()
    __bu_command_headers_parse "$1"
    while IFS= read -r _hga_line
    do
        [[ "$_hga_line" == "$2"$'\t'* ]] && _hga_out+=("${_hga_line#*$'\t'}")
    done <<< "${__BU_COMMAND_HEADER_BLOCK[$1]}"
    return 0
}

# Parse the headers of many command scripts under one directory in a single
# awk process.  Thin wrapper over __bu_command_headers_batch_paths.
#
# @arg $1 {string} dir Directory (prefix applied to the relative paths)
# @arg $@ {string} args... Relative file paths within that directory
#
# @returns
# - Always exits 0.
# bash-ide parse-func-sig
__bu_command_headers_batch()
{
    local -r dir=$1
    shift
    __bu_command_headers_batch_paths "${@/#/"$dir/"}"
}

# Parse the headers of many command scripts in a single awk process,
# populating the memoized header cache.  The command scan calls it once for
# the candidates of every search directory, so the per-file registration loop
# does not fork an awk per file.
#
# awk builds each file's header block itself and prints one quoted
# associative-array assignment per cache, eval'ed in a single step.  A bash
# `while read` loop over one line per header would read its pipe one byte per
# syscall and cost several times the awk pass on large command directories.
#
# @arg $@ {string} args... Paths of the command scripts
#
# @returns
# - Always exits 0.  Every given path is marked parsed (empty block); the
#   awk pass fills in blocks for files that actually declare headers.
# bash-ide parse-func-sig
__bu_command_headers_batch_paths()
{
    local _path
    local _assignments
    local -a _readable=()
    local -a _dispatch=()
    local -A _seen=()

    # Mark every path parsed with an empty block; the awk below fills in the
    # real blocks for files that declare headers.  awk gets each path once (a
    # file under nested search dirs is listed twice, and its block would be
    # doubled) and only readable ones (an unreadable file is fatal to awk, so
    # its END, and with it every other file's headers, would be lost).
    for _path in "$@"
    do
        __BU_COMMAND_HEADER_BLOCK[$_path]=
        __BU_COMMAND_HEADER_PARSED[$_path]=1
        __BU_COMMAND_HEADER_DISPATCH[$_path]=
        if [[ -z "${_seen[$_path]:-}" && -r "$_path" ]]
        then
            _seen[$_path]=1
            _readable+=("$_path")
        fi
    done
    ((${#_readable[@]} == 0)) && return 0

    # Block per file: key<TAB>value lines in declaration order.  Dispatch is
    # pre-extracted for the scan's hot path (the last one wins).  Reads past
    # line 30 only for a contiguous Column run starting in the window, and
    # skips the rest of the file after that.
    if _assignments=$(awk '
        # Escape s for use inside single quotes in eval (\047 is a single
        # quote).  split/join rather than gsub: awks disagree on backslashes in
        # a gsub replacement.  s must be one line: BSD awk also splits at
        # newlines.
        function escape(s,    n, i, parts, out) {
            n = split(s, parts, "\047")
            out = parts[1]
            for (i = 2; i <= n; i++) out = out "\047\\\047\047" parts[i]
            return out
        }
        FNR == 1 { column_run = 0 }
        FNR > 30 && !(column_run && /^#[[:space:]]*Column:[[:space:]]/) { nextfile }
        { column_run = ($0 ~ /^#[[:space:]]*Column:[[:space:]]/) }
        /^#[[:space:]]*[A-Za-z][A-Za-z0-9-]*:[[:space:]]/ {
            line = $0
            sub(/^#[[:space:]]*/, "", line)
            key = line
            sub(/:.*/, "", key)
            # Directive headers must sit at the top of the file (lines 1-8).
            if ((key == "Dispatch" || key == "Tab-Execute" || key == "Tab-Execute-Field") && FNR > 8) next
            val = line
            sub(/^[^:]*:[[:space:]]*/, "", val)
            sub(/[[:space:]]+$/, "", val)
            # Not a ?: in the assignment: mawk creates block[FILENAME] before
            # evaluating the right-hand side, so `in` would always be true.
            line = escape(key "\t" val)
            if (FILENAME in block) block[FILENAME] = block[FILENAME] "\n" line
            else block[FILENAME] = line
            if (key == "Dispatch") dispatch[FILENAME] = escape(val)
        }
        END {
            printf "__BU_COMMAND_HEADER_BLOCK+=("
            for (f in block) printf " [\047%s\047]=\047%s\047", escape(f), block[f]
            print " )"
            printf "__BU_COMMAND_HEADER_DISPATCH+=("
            for (f in dispatch) printf " [\047%s\047]=\047%s\047", escape(f), dispatch[f]
            print " )"
        }
    ' "${_readable[@]}" 2>/dev/null)
    then
        eval "$_assignments"
        return 0
    fi

    # One file awk cannot process (removed since it was listed, or bytes that
    # are invalid in the locale, for BSD awk) aborts the whole batch.  Parse
    # file by file instead, so only that file goes without headers.
    for _path in "${_readable[@]}"
    do
        __BU_COMMAND_HEADER_PARSED[$_path]=
        __bu_command_header_get_all "$_path" Dispatch _dispatch
        __BU_COMMAND_HEADER_DISPATCH[$_path]=${_dispatch[*]: -1}
    done
    return 0
}

# MARK: Shell symbol helpers

# Check if a symbol is a function
# Uses the exit status without capturing output; an alias cannot hide the function.
#
# @arg $1 string Symbol name
#
# @returns
# - Exit code 0 if the symbol is a function, non-zero otherwise
bu_symbol_is_function()
{
    declare -F -- "$1" >/dev/null
}

# Check if a symbol is a file
#
# @arg $1 string Symbol name
#
# @returns
# - Exit code 0 if the symbol is a file, non-zero otherwise
bu_symbol_is_file()
{
    bu_stdout_to_ret type -t "$1"
    [[ "$BU_RET" = file ]]
}

# Run fzf with its child shell pinned to the current bash.
# fzf runs --preview/--bind commands via `$SHELL -c`, and `$SHELL` is the login
# shell (zsh by default on macOS), not the bash we are running in. Only bash can
# see `export -f` functions, so use this instead of plain `fzf` whenever those
# commands call a BashTab function.
#
# @arg $@ {string} args... Arguments passed through to fzf
#
# @returns
# - fzf's stdout and exit code
# bash-ide parse-func-sig
__bu_fzf()
{
    SHELL="$BASH" command fzf "$@"
}

# MARK: Caching functions
bu_cached_keyed_execute()
{
    local mode=lines
    local is_invalidate_cache=false
    local shift_by
    while (($#))
    do
        shift_by=1
        case "$1" in
        --str|--line|--lines)
            mode=${1#--}
            ;;
        --invalidate-cache)
            is_invalidate_cache=true
            ;;
        --invalidate-cache-bool)
            is_invalidate_cache=$2
            shift_by=2
            ;;
        -*)
            echo "Unrecognized option $1" >&2
            return 1
            ;;
        *)
            break
            ;;
        esac
        shift "$shift_by"
    done

    local cache_key=$1
    shift
    if [[ -z "$cache_key" ]]
    then
        "$@"
        return
    fi

    local cache_path=$BU_NAMED_CACHE_DIR/$cache_key
    if "$is_invalidate_cache"
    then
        rm "$cache_path" || true
    elif [[ -e "$cache_path" ]]
    then
        case "$mode" in
        lines)
            mapfile -t BU_RET < "$cache_path"
            ;;
        str)
            mapfile -d '' -t BU_RET < "$cache_path"
            ;;
        line)
            read -r BU_RET < "$cache_path"
            ;;
        esac
    else
        local exit_code
        # Start from an empty result: a scalar-producing command (anything
        # built on bu_stdout_to_ret --str) assigns element 0 only, and the
        # str join below would otherwise carry a stale array left in BU_RET
        # by an earlier call into the cached value — on a cold cache the tput
        # colour strings came out suffixed with the config registry's names.
        BU_RET=()
        "$@"
        exit_code=$?
        if ((exit_code))
        then
            echo "Failed: command[$*]" >&2
            return "$exit_code"
        fi
        case "$mode" in
        str)
            printf "%s" "${BU_RET}" > "$cache_path"
            BU_RET=${BU_RET[*]}
            ;;
        lines)
            printf "%s\n" "${BU_RET[@]}" > "$cache_path"
            ;;
        line)
            printf "%s " "${BU_RET[@]}" > "$cache_path"
            ;;
        esac
    fi
}

# MARK: Colors

# Setup tput color codes into variables
#
# @arg $1 {var} __bu_setup_tput_outvar Name of the output variable to store the tput code
# @arg $@ {string} args... Arguments to pass to tput
#
# @returns
# - `${!1}`: Variable containing the tput code
# bash-ide parse-func-sig
__bu_setup_tput()
{
    local -n __bu_setup_tput_outvar=$1
    shift
    local joined_cmd=$*
    # Note that the --str --proc mode will lock up at the `read` if there is no newline.
    # tput functions don't make a newline, so we avoid the --proc mode in all cases, WSL or not. 
    # tput output is TERM-dependent (e.g. sgr0 is \E[m\017 under screen TERMs
    # but \E(B\E[m under xterm), so the cache key must include the TERM value;
    # otherwise whichever TERM runs first poisons every later session. The
    # `|| BU_RET=` guard stays load-bearing: TERM-less / capability-less
    # environments (ssh without a tty, cron, TERM=dumb) degrade to empty.
    bu_cached_keyed_execute --str tput_"${TERM:-dumb}"_"${joined_cmd// /_}" bu_stdout_to_ret --no-proc --str tput "$@" 2>/dev/null || BU_RET=
    __bu_setup_tput_outvar=$BU_RET
}

BU_TPUT_UNDERLINE=
BU_TPUT_NO_UNDERLINE=
BU_TPUT_BOLD=
BU_TPUT_RESET=
BU_TPUT_BLACK=
BU_TPUT_RED=
BU_TPUT_GREEN=
BU_TPUT_YELLOW=
BU_TPUT_DARK_BLUE=
BU_TPUT_VIOLET=
BU_TPUT_BLUE=
BU_TPUT_WHITE=
BU_TPUT_GREY=

BU_TPUT_VSCODE_DARK_BLUE=
BU_TPUT_VSCODE_BLACK=
BU_TPUT_VSCODE_PINK=
BU_TPUT_VSCODE_BLUE=
BU_TPUT_VSCODE_RED=
BU_TPUT_VSCODE_YELLOW=
BU_TPUT_VSCODE_WHITE=
BU_TPUT_VSCODE_ORANGE=
BU_TPUT_VSCODE_GREEN=
BU_TPUT_VSCODE_DARK_GREEN=

__bu_setup_tput BU_TPUT_UNDERLINE    smul
__bu_setup_tput BU_TPUT_NO_UNDERLINE rmul
__bu_setup_tput BU_TPUT_BOLD         bold
BU_TPUT_COLORS=$(tput colors 2>/dev/null) || BU_TPUT_COLORS=0
((BU_TPUT_COLORS > 0)) || BU_TPUT_COLORS=0
if ((BU_TPUT_COLORS > 0)) 
then
__bu_setup_tput BU_TPUT_RESET        sgr0
__bu_setup_tput BU_TPUT_BLACK        setaf 0
__bu_setup_tput BU_TPUT_RED          setaf 1
__bu_setup_tput BU_TPUT_GREEN        setaf 2
__bu_setup_tput BU_TPUT_YELLOW       setaf 3
__bu_setup_tput BU_TPUT_DARK_BLUE    setaf 4
__bu_setup_tput BU_TPUT_VIOLET       setaf 5
__bu_setup_tput BU_TPUT_BLUE         setaf 6
__bu_setup_tput BU_TPUT_WHITE        setaf 7
fi
if ((BU_TPUT_COLORS >= 16))
then
__bu_setup_tput BU_TPUT_GREY         setaf 8
fi
if ((BU_TPUT_COLORS >= 256))
then
# This is the VSCode Dark+ theme, hex color scheme converted to xterm256 colors
# Conversion done with https://gist.github.com/chrisdiana/c71f224626b5b9516bdb
__bu_setup_tput BU_TPUT_VSCODE_DARK_BLUE  setaf 74
__bu_setup_tput BU_TPUT_VSCODE_BLACK      setaf 16
__bu_setup_tput BU_TPUT_VSCODE_PINK       setaf 175
__bu_setup_tput BU_TPUT_VSCODE_BLUE       setaf 153
__bu_setup_tput BU_TPUT_VSCODE_RED        setaf 167
__bu_setup_tput BU_TPUT_VSCODE_YELLOW     setaf 187
__bu_setup_tput BU_TPUT_VSCODE_WHITE      setaf 188
__bu_setup_tput BU_TPUT_VSCODE_ORANGE     setaf 174
__bu_setup_tput BU_TPUT_VSCODE_GREEN      setaf 151
__bu_setup_tput BU_TPUT_VSCODE_DARK_GREEN setaf 65
else
BU_TPUT_VSCODE_DARK_BLUE=$BU_TPUT_BLUE
BU_TPUT_VSCODE_BLACK=$BU_TPUT_GREY
BU_TPUT_VSCODE_PINK=$BU_TPUT_RED
BU_TPUT_VSCODE_BLUE=$BU_TPUT_BLUE
BU_TPUT_VSCODE_RED=$BU_TPUT_RED
BU_TPUT_VSCODE_YELLOW=$BU_TPUT_YELLOW
BU_TPUT_VSCODE_WHITE=$BU_TPUT_WHITE
BU_TPUT_VSCODE_ORANGE=$BU_TPUT_YELLOW
BU_TPUT_VSCODE_GREEN=$BU_TPUT_GREEN
BU_TPUT_VSCODE_DARK_GREEN=$BU_TPUT_GREEN
fi


# MARK: Logging

# Internal logging function
#
# @arg $1 {string} color Color code
# @arg $2 {string} log_lvl Log level
# @arg $3 {string} log_prefix Log prefix
# @arg $@ {string} args... Log message
# @option -i|--idx <index> (optional): Stacktrace index offset for the logging context
#
# @notes
# - This should not be called externally, because it (in particular log_idx) assumes it is called by a bu_log_[LOG_LVL] function.
# bash-ide parse-func-sig
__bu_log()
{
    local color=$1
    local log_lvl=$2
    local log_prefix=$3
    shift 3

    if ! __bu_log_lvl_enabled "$log_lvl"
    then
        return 0
    fi

    local log_idx=0
    case "${1-}" in
    -i|--idx)
        log_idx=$2
        shift 2
        ;;
    esac
    __bu_log_print "$color" "$log_prefix" "$((log_idx + 2))" "$@"
}

# Check whether a log level is currently enabled
#
# @arg $1 string Log level
#
# @returns
# - Exit code 0 if messages at this level are shown, 1 otherwise
#
# @notes
# - Compares against `BU_AUTOCOMPLETE_LOG_LVL` while autocompleting, `BU_LOG_LVL` otherwise.
# - Only use as a condition (`if`, `!`, `&&`, `||`), never as a bare statement under set -e.
__bu_log_lvl_enabled()
{
    local log_lvl_setting
    if bu_env_is_in_autocomplete
    then
        log_lvl_setting=${BU_AUTOCOMPLETE_LOG_LVL-}
    else
        log_lvl_setting=${BU_LOG_LVL-}
    fi
    (( $1 >= log_lvl_setting ))
}

# Where log lines go while autocompleting, appended to. The readline Tab
# backend points it at a file for the length of its completion function,
# which cannot write to the terminal without garbling the line.
declare -g __BU_LOG_AUTOCOMPLETE_OUT=/dev/tty

# Print a single log line in the standard format: `PREFIX  file:line[func] message`
#
# @arg $1 {string} color Color code
# @arg $2 {string} log_prefix Log prefix
# @arg $3 string Index into the caller's `FUNCNAME` of the function to attribute the line to
# @arg $@ {string} args... Log message
#
# @notes
# - Writes to `__BU_LOG_AUTOCOMPLETE_OUT` (/dev/tty) while autocompleting,
#   stderr otherwise.
# - On stderr, erases a shown progress bar first (see bu_core_progress.sh).
__bu_log_print()
{
    local color=$1
    local log_prefix=$2
    # Shift by one to account for this function's own frame
    local -r frame=$(( $3 + 1 ))
    shift 3

    local BU_RET
    bu_basename "${BASH_SOURCE[frame]-}"
    local -r basename=$BU_RET
    # 7 because SUCCESS is the longest log prefix
    printf -v log_prefix '%-7s' "$log_prefix"

    if bu_env_is_in_autocomplete
    then
        printf "${color}${log_prefix} ${basename}:${BASH_LINENO[frame-1]-}[${FUNCNAME[frame]-}] %s${BU_TPUT_RESET}\n" "$*" >>"$__BU_LOG_AUTOCOMPLETE_OUT"
    else
        # Default: this file is loaded before bu_core_progress.sh
        if "${__BU_PROGRESS_SHOWN:-false}"
        then
            __bu_progress_erase
        fi
        printf "${color}${log_prefix} ${basename}:${BASH_LINENO[frame-1]-}[${FUNCNAME[frame]-}] %s${BU_TPUT_RESET}\n" "$*" >&2
    fi
}

# Assert an error condition
#
# @arg $@ {string} args... Error message
# @option -i|--idx <index> (optional): Stacktrace index offset for the logging context
#
# @returns
# - Exit code 1
#
# @notes
# - This assumes that set -e is set, so that the assertion failure will terminate the script
# bash-ide parse-func-sig
bu_assert_err()
{
    __bu_log "$BU_TPUT_VSCODE_RED" "$BU_LOG_LVL_ERR" ERR "$@"
    return 1
}

# Log an error message
#
# @arg $@ {string} args... Log message
# @option -i|--idx <index> (optional): Stacktrace index offset for the logging context
# bash-ide parse-func-sig
bu_log_err()
{
    __bu_log "$BU_TPUT_VSCODE_RED" "$BU_LOG_LVL_ERR" ERR "$@"
}

# Log a warning message
#
# @arg $@ {string} args... Log message
# @option -i|--idx <index> (optional): Stacktrace index offset for the logging context
# bash-ide parse-func-sig
bu_log_warn() 
{
    __bu_log "$BU_TPUT_VSCODE_ORANGE" "$BU_LOG_LVL_WARN" WARN "$@"
}

# Log an informational message
#
# @arg $@ {string} args... Log message
# @option -i|--idx <index> (optional): Stacktrace index offset for the logging context
# bash-ide parse-func-sig
bu_log_info() 
{ 
    __bu_log "$BU_TPUT_VSCODE_YELLOW" "$BU_LOG_LVL_INFO" INFO "$@"
}

# Log a trace message (lowest level, hidden unless BU_LOG_LVL=trace)
#
# @arg $@ {string} args... Log message
# @option -i|--idx <index> (optional): Stacktrace index offset for the logging context
bu_log_trace()
{
    local log_idx=0
    case "${1-}" in
    -i|--idx)
        log_idx=$2
        shift 2
        ;;
    esac
    __bu_log "$BU_TPUT_GREY" "$BU_LOG_LVL_TRACE" TRACE -i "$log_idx" "[${EPOCHREALTIME-}] $*"
}

# Log a debug message
#
# @arg $@ {string} args... Log message
# @option -i|--idx <index> (optional): Stacktrace index offset for the logging context
# bash-ide parse-func-sig
bu_log_debug()
{ 
    __bu_log "$BU_TPUT_VSCODE_DARK_GREEN" "$BU_LOG_LVL_DEBUG" DEBUG "$@"
}

# Log a success message
#
# @arg $@ {string} args... Log message
# @option -i|--idx <index> (optional): Stacktrace index offset for the logging context
# bash-ide parse-func-sig
bu_log_success()
{
    __bu_log "$BU_TPUT_GREEN" "$BU_LOG_LVL_INFO" SUCCESS "$@"
}

# Log a message directly to the terminal (TTY)
#
# @arg $@ {string} args... Log message
# bash-ide parse-func-sig
bu_log_tty()
{
    printf '%s\n' "$*" > /dev/tty
}

# Log an input validation error, followed by a hint pointing the user at `--help`
#
# @arg $@ {string} args... Error message
# @option -i|--idx <index> (optional): Stacktrace index offset for the logging context
#
# @returns
# - Exit code 0 (the caller is expected to `return 1` itself)
#
# @notes
# - The hint is `hint:  <cli> <script> --help`, where `<cli>` is `${BU_USER_DEFINED_CLI_COMMAND_NAME:-bu}`
#   and `<script>` is the basename (without `.sh`) of the file defining the attributed function.
# - The exit handler suppresses the traceback for a logged error followed by `return 1`.
#
# @example
# ```bash
# if [[ -z "$name" ]]
# then
#     bu_log_err_usage "Missing --name"
#     return 1
# fi
# ```
bu_log_err_usage()
{
    local log_idx=0
    case "${1-}" in
    -i|--idx)
        log_idx=$2
        shift 2
        ;;
    esac
    bu_log_err -i "$((log_idx + 1))" "$@"

    if ! __bu_log_lvl_enabled "$BU_LOG_LVL_ERR"
    then
        return 0
    fi

    local BU_RET
    bu_basename "${BASH_SOURCE[log_idx+1]-}"
    local -r script_name=${BU_RET%.sh}
    local -r hint="${BU_TPUT_GREY}hint:  ${BU_USER_DEFINED_CLI_COMMAND_NAME:-bu} ${script_name} --help${BU_TPUT_RESET}"
    if bu_env_is_in_autocomplete
    then
        printf '%s\n' "$hint" >>"$__BU_LOG_AUTOCOMPLETE_OUT"
    else
        printf '%s\n' "$hint" >&2
    fi
    return 0
}

# Internal command logging function
#
# @arg $1 {string} color Color code
# @arg $2 {string} log_lvl Log level
# @arg $3 {string} log_prefix Log prefix
# @arg $@ {string} args... Command to execute
# @option -i|--idx <index> (optional): Stacktrace index offset for the logging context
# @option --ignore-exit-code (optional): Do not report or propagate a non-zero exit code
#
# @returns
# - Exit code 1 if the command ran and failed (without `--ignore-exit-code`), 0 otherwise
#
# @notes
# - This should not be called externally, because it (in particular log_idx) assumes it is called by a bu_log_cmd_[LOG_LVL] function.
# - If the log level is suppressed, the command is not run at all.
# bash-ide parse-func-sig
__bu_log_cmd()
{
    local color=$1
    local log_lvl=$2
    local log_prefix=$3
    shift 3

    local log_idx=0
    local is_ignore_exit_code=false
    while (($#))
    do
        case "$1" in
        -i|--idx)
            log_idx=$2
            shift 2
            ;;
        --ignore-exit-code)
            is_ignore_exit_code=true
            shift
            ;;
        *)
            break
            ;;
        esac
    done

    if (( ! $# )) || ! __bu_log_lvl_enabled "$log_lvl"
    then
        return 0
    fi

    local rc=0
    # Frame of the bu_log_cmd_* caller, relative to __bu_log_cmd_exec
    local -r frame=$((log_idx + 3))
    if bu_env_is_in_autocomplete
    then
        __bu_log_cmd_exec "$color" "$log_prefix" "$frame" "$is_ignore_exit_code" "$@" &>>"$__BU_LOG_AUTOCOMPLETE_OUT" || rc=$?
    else
        # `echo` and `printf` are run without a log line of their own, which
        # would have erased the progress bar
        if "${__BU_PROGRESS_SHOWN:-false}"
        then
            __bu_progress_erase
        fi
        __bu_log_cmd_exec "$color" "$log_prefix" "$frame" "$is_ignore_exit_code" "$@" >&2 || rc=$?
    fi

    if (( rc )) && ! "$is_ignore_exit_code"
    then
        return 1
    fi
    return 0
}

# Log and run a command, with its output already redirected by the caller
#
# @arg $1 {string} color Color code
# @arg $2 {string} log_prefix Log prefix
# @arg $3 {string} frame Index into the caller's `FUNCNAME` of the function to attribute the line to
# @arg $4 {string} is_ignore_exit_code Whether to ignore a non-zero exit code (`true`/`false`)
# @arg $@ {string} args... Command to execute
#
# @returns
# - Exit code of the command
# bash-ide parse-func-sig
__bu_log_cmd_exec()
{
    local color=$1
    local log_prefix=$2
    local -r frame=$3
    local -r is_ignore_exit_code=$4
    shift 4

    case "$1" in
    echo|printf)
        ;;
    *)
        local quoted_cmd
        printf -v quoted_cmd '%q ' "$@"
        __bu_log_print "$color" "$log_prefix" "$frame" "${quoted_cmd% }"
        ;;
    esac

    local rc=0
    printf '%s' "$color"
    "$@" || rc=$?
    printf '%s' "$BU_TPUT_RESET"
    # `printf '%q ' ...` leaves the line unterminated
    if [[ "$1" == printf && "${2-}" == '%q ' ]]
    then
        echo
    fi
    if (( rc )) && ! "$is_ignore_exit_code"
    then
        printf '%s\n' "${color}(cmd failed)${BU_TPUT_RESET}"
    fi
    return "$rc"
}

# Log and run an informational command at the error level
#
# @arg $@ {string} args... Command to execute
# @option -i|--idx <index> (optional): Stacktrace index offset for the logging context
# @option --ignore-exit-code (optional): Do not report or propagate a non-zero exit code
#
# @returns
# - Exit code 1 if the command ran and failed (without `--ignore-exit-code`), 0 otherwise
#
# @notes
# - If the error level is suppressed, the command is not run.
# bash-ide parse-func-sig
bu_log_cmd_err()
{
    __bu_log_cmd "$BU_TPUT_VSCODE_RED" "$BU_LOG_LVL_ERR" ERR "$@"
}

# Log and run an informational command at the warning level
#
# @arg $@ {string} args... Command to execute
# @option -i|--idx <index> (optional): Stacktrace index offset for the logging context
# @option --ignore-exit-code (optional): Do not report or propagate a non-zero exit code
#
# @returns
# - Exit code 1 if the command ran and failed (without `--ignore-exit-code`), 0 otherwise
#
# @notes
# - If the warning level is suppressed, the command is not run.
# bash-ide parse-func-sig
bu_log_cmd_warn()
{
    __bu_log_cmd "$BU_TPUT_VSCODE_ORANGE" "$BU_LOG_LVL_WARN" WARN "$@"
}

# Log and run an informational command (e.g. `cat` a config, `tail` a log) at the info level
#
# @arg $@ {string} args... Command to execute
# @option -i|--idx <index> (optional): Stacktrace index offset for the logging context
# @option --ignore-exit-code (optional): Do not report or propagate a non-zero exit code
#
# @returns
# - Exit code 1 if the command ran and failed (without `--ignore-exit-code`), 0 otherwise
#
# @notes
# - If the info level is suppressed, the command is not run.
# - The command line is logged (`%q`-quoted) before running, unless the command is `echo` or `printf`.
# - The command's stdout and stderr both go to stderr (/dev/tty while autocompleting).
#
# @example
# ```bash
# bu_log_cmd_info cat "$config_file"
# bu_log_cmd_info --ignore-exit-code pgrep -a my-daemon
# ```
# bash-ide parse-func-sig
bu_log_cmd_info()
{
    __bu_log_cmd "$BU_TPUT_VSCODE_YELLOW" "$BU_LOG_LVL_INFO" INFO "$@"
}

# Log and run an informational command at the debug level
#
# @arg $@ {string} args... Command to execute
# @option -i|--idx <index> (optional): Stacktrace index offset for the logging context
# @option --ignore-exit-code (optional): Do not report or propagate a non-zero exit code
#
# @returns
# - Exit code 1 if the command ran and failed (without `--ignore-exit-code`), 0 otherwise
#
# @notes
# - If the debug level is suppressed, the command is not run.
# bash-ide parse-func-sig
bu_log_cmd_debug()
{
    __bu_log_cmd "$BU_TPUT_VSCODE_DARK_GREEN" "$BU_LOG_LVL_DEBUG" DEBUG "$@"
}

# Log an unrecognized option error message
#
# @arg $1 string Unrecognized option
# @option -i|--idx <index> (optional): Index offset for the logging context
#
# @example
# ```bash
# bu_log_unrecognized_option --idx 1 --unknown-option
# ```
bu_log_unrecognized_option()
{
    local log_idx=0
    case "$1" in
    -i|--idx)
        log_idx=$2
        shift 2
        ;;
    esac
    : "$((log_idx++))"
    bu_log_err -i "$log_idx" "Unrecognized option $1"
}

# MARK: List manipulation

# @arg $1 {string} [delim] Separator
# @arg $@ {string} args... List of entries to join
# @set BU_RET Value of the joined string
#
# @example
# ```bash
# bu_list_join , a b c
# echo "$BU_RET" # a,b,c
# ```
bu_list_join()
{
    local delim=${1-}
    local first_entry=${2-}
    BU_RET=
    if shift 2
    then
        printf -v BU_RET %s "$first_entry" "${@/#/$delim}"
    fi
}

# Reverse a list of entries
#
# @arg $@ {string} args... List of entries
# @set BU_RET[@] Array of entries in reverse order
#
# @example
# ```bash
# bu_list_reverse a b c # ${BU_RET[@]}=(c b a)
# ```
bu_list_reverse()
{
    BU_RET=()
    for (( i=$#; i>0; i-- ))
    do
        BU_RET+=("${!i}")
    done
}

# Remove empty entries from a list
#
# @arg $@ {string} args... List of entries
# @set BU_RET Array of entries with empty entries removed
#
# @example
# ```bash
# bu_list_filter_out_empty a "" b c "" # ${BU_RET[@]}=(a b c)
# ```
# bash-ide parse-func-sig
bu_list_filter_out_empty()
{
    BU_RET=()
    local arg
    for arg
    do
        if [[ -n "$arg" ]]
        then
            BU_RET+=("$arg")
        fi
    done
}

# Sort a list of entries
#
# @arg $@ {string} args... List of entries
# @set BU_RET[@] Array of sorted entries
#
# @example
# ```bash
# bu_list_sort c a b # ${BU_RET[@]}=(a b c)
# ```
# bash-ide parse-func-sig
bu_list_sort()
{
    local ifs_defined=false
    local saved_ifs=$IFS
    if [[ -v IFS ]]
    then
        ifs_defined=true
        saved_ifs=$IFS
    fi
    IFS=$'\n' BU_RET=($(printf '%s\n' "$@" | sort))
    # TODO: Do we need this?
    if "$ifs_defined"
    then
        IFS=$saved_ifs
    fi
}

# bash-ide parse-func-sig
bu_list_version_sort()
{
    local ifs_defined=false
    local saved_ifs=$IFS
    if [[ -v IFS ]]
    then
        ifs_defined=true
        saved_ifs=$IFS
    fi
    IFS=$'\n' BU_RET=($(printf '%s\n' "$@" | sort --version-sort))
    # TODO: Do we need this?
    if "$ifs_defined"
    then
        IFS=$saved_ifs
    fi
}

# Check if a string exists in a list of strings
#
# @arg $1 {string} needle String to search for (needle)
# @arg $@ {string} args... List of strings (haystack)
#
# @returns
# - Exit code:
#   - `0`: if the string exists in the list
#   - `1`: if the string does not exist in the list
#
# @example
# ```bash
# HAYSTACK=(a b c)
# bu_list_exists_str b "${HAYSTACK[@]}" # returns 0
# bu_list_exists_str d "${HAYSTACK[@]}" # returns 1
# ```
# bash-ide parse-func-sig
bu_list_exists_str()
{
    local needle=$1
    shift
    local arg
    for arg
    do
        if [[ "$arg" == "$needle" ]]
        then
            return 0
        fi
    done
    return 1 # Not found
}

# MARK: String manipulation

# @arg $@ {string} args... String to convert to lower case
# @stdout Lower-cased string
#
# @notes
# - For better performance, consider using parameter expansion: `${var,,}`
#
# @example
# ```bash
# bu_tolower "AbC" # stdout=abc
# ```
# bash-ide parse-func-sig
bu_tolower()
{
    tr '[:upper:]' '[:lower:]' <<<"$*"
}

# @arg $@ {string} args... String to convert to upper case
# @stdout Upper-cased string
#
# @notes
# - For better performance, consider using parameter expansion: `${var^^}`
#
# @example
# ```bash
# bu_toupper "AbC" # stdout=ABC
# ```
# bash-ide parse-func-sig
bu_toupper()
{
    tr '[:lower:]' '[:upper:]' <<<"$*"
}

# @stdin string to trim whitespaces
# @stdout trimmed string
#
# @example
# ```bash
# echo '  abc ' | bu_gen_trim # stdout=abc
# ```
# bash-ide parse-func-sig
bu_gen_trim()
{
    awk '{$1=$1};1'
}

# trim is kind of a misnomer here.
# *Params*:
# One of
# - `stdin`: string to trim
# - `$1`: string to trim
#
# *Returns*:
# - `stdout`: string with empty lines, including those with whitespaces only removed
#
# *Examples*:
# ```bash
# echo '
# abc
# ' | bu_gen_trim_empty_lines # stdout='abc'
# ```
#
# ```bash
# bu_gen_trim_empty_lines '
# abc
# ' # stdout='abc'
# ```
bu_gen_trim_empty_lines()
{
    if [[ -n "$1" ]]
    then
        sed '/^ *$/d' <<<"$1"
    else
        sed '/^ *$/d'
    fi
}

# Remove empty lines from a string
#
# @stdin string to remove empty lines from
# @stdout string with empty lines removed
#
# @example
# ```bash
# echo '
# abc
#
# ' | bu_gen_remove_empty_lines # stdout='abc'
# ```
# bash-ide parse-func-sig
bu_gen_remove_empty_lines()
{
    sed -r -e '/^$/d'
}

# MARK: Glob matching
#
# Name filters for getter cmdlets, with PowerShell -Name semantics:
# - several patterns may be given, a name is kept if any of them matches
# - a pattern is a bash glob (`*`, `?`, `[...]`), matched against the whole
#   name; one without wildcards is an exact name
# - an exact name that matches nothing is an error (bu_glob_report_missing),
#   a wildcard that matches nothing is just an empty result
#
# The patterns reach the command only if bash has not expanded them against
# files first, so callers document them quoted ('BU_*'). Parameters taking a
# pattern pass `--glob` to bu_parse_positional, which makes completion list
# what a typed pattern matches and marks the option `(glob)` in --help.

# Test whether a string contains an unescaped glob wildcard: `*`, `?`, `[`,
# or an extglob opener (`+(`, `@(`, `!(`).
#
# @arg $1 {string} str String to test
#
# @returns
# - `$?`: 0 if the string is a pattern, 1 if it is a plain name
#
# @example
# ```bash
# bu_glob_has_wildcard 'BU_*'   # 0
# bu_glob_has_wildcard 'BU_\*'  # 1 (escaped)
# bu_glob_has_wildcard HOME     # 1
# ```
# bash-ide parse-func-sig
bu_glob_has_wildcard()
{
    local -r str=$1
    [[ "$str" == *[\*\?\[\(]* ]] || return 1
    local -i i
    local ch
    for ((i = 0; i < ${#str}; i++))
    do
        ch=${str:i:1}
        case "$ch" in
        \\)
            : $((i++))
            ;;
        \*|\?|\[)
            return 0
            ;;
        [+@!])
            [[ "${str:i+1:1}" == '(' ]] && return 0
            ;;
        esac
    done
    return 1
}

# Test whether a name matches any of the given glob patterns. With no
# patterns every name matches (no filter given).
#
# @arg $1 {string} name Name to test
# @arg $@ {string} args... Glob patterns
#
# @returns
# - `$?`: 0 if the name is kept, 1 otherwise
#
# @example
# ```bash
# bu_glob_match BU_OUT_DIR 'BU_OUT*' HOME  # 0
# bu_glob_match PATH 'BU_*'                # 1
# bu_glob_match PATH                       # 0
# ```
# bash-ide parse-func-sig
bu_glob_match()
{
    local -r name=$1
    shift
    (($#)) || return 0
    local pattern
    for pattern
    do
        # Unquoted right-hand side: pattern match, not string equality
        [[ "$name" == $pattern ]] && return 0
    done
    return 1
}

# Test whether a name matches any of the given exclude patterns. With no
# patterns nothing is excluded.
#
# @arg $1 string Name to test
# @arg $@ {string} args... Glob patterns to exclude
#
# @returns
# - `$?`: 0 if the name is excluded, 1 otherwise
#
# @example
# ```bash
# bu_glob_excludes BU_OUT_JQ '*_JQ'  # 0
# bu_glob_excludes BU_OUT_JQ         # 1
# ```
# bash-ide parse-func-sig
bu_glob_excludes()
{
    (($# > 1)) || return 1
    bu_glob_match "$@"
}

# Log an error for each exact name (pattern without wildcards) that matched
# nothing, as PowerShell does for `Get-Variable -Name NOSUCH`. Wildcard
# patterns never report: matching nothing is a valid, empty result.
#
# @arg $1 {string} noun Noun for the message ("variable" gives "No variable named 'X'")
# @arg $2 {var} __bu_glob_report_missing_seen Name of an associative array whose keys are the names that matched
#         an include pattern (before excludes are applied)
# @arg $@ {string} args... The include patterns
#
# @returns
# - `$?`: 1 if an exact name was not found, 0 otherwise
#
# @example
# ```bash
# local -A seen=([HOME]=1)
# bu_glob_report_missing variable seen HOME 'BU_*'  # 0
# bu_glob_report_missing variable seen NOSUCH       # 1, logs the error
# ```
# bash-ide parse-func-sig
bu_glob_report_missing()
{
    local -r noun=$1
    local -n __bu_glob_report_missing_seen=$2
    shift 2
    local pattern key is_found
    local -i exit_code=0
    for pattern
    do
        bu_glob_has_wildcard "$pattern" && continue
        is_found=false
        if [[ "$pattern" != *\\* ]]
        then
            [[ -n "${__bu_glob_report_missing_seen[$pattern]+x}" ]] && is_found=true
        else
            # Escaped wildcards (BU_\*): compare as a pattern
            for key in "${!__bu_glob_report_missing_seen[@]}"
            do
                if [[ "$key" == $pattern ]]
                then
                    is_found=true
                    break
                fi
            done
        fi
        if ! "$is_found"
        then
            bu_log_err -i 1 "No $noun named '$pattern'"
            exit_code=1
        fi
    done
    return "$exit_code"
}

# MARK: RAII Scopes

# Push a new scope onto the scope stack
#
# @noargs
#
# @example
# ```bash
# if some_condition; then
#     bu_scope_push
#     touch /tmp/some_temp_file
#     bu_scope_add_cleanup rm -f /tmp/some_temp_file
#     
#     some_command /tmp/some_temp_file
#     some_other_command /tmp/some_temp_file
#
#     bu_scope_pop
# fi
# ```
# bash-ide parse-func-sig
bu_scope_push()
{
    BU_SCOPE_STACK+=("${#BU_SCOPE_STACK[@]}")
}

# Push a new function-level scope onto the scope stack
#
# @noargs
#
# @example
# ```bash
# function my_function() {
#     bu_scope_push_function
#     if some_condition; then
#         # Early return with cleanup
#         bu_scope_pop_function
#         return 1
#     fi
#     some_command
#     bu_scope_pop_function
# }
# ```
# bash-ide parse-func-sig
bu_scope_push_function()
{
    BU_SCOPE_STACK+=("_${#BU_SCOPE_STACK[@]}")
}

# Get the current scope handle
#
# @noargs
# @set BU_RET Current scope handle
#
# @example
# ```bash
# bu_scope_push
# bu_scope_handle # $BU_RET contains the current scope handle, e.g. 0
# bu_scope_pop
# ```
# bash-ide parse-func-sig
bu_scope_handle()
{
    if ((!"${#BU_SCOPE_STACK[@]}"))
    then
        bu_log_err "Dynamic stack is empty"
        return 1
    fi

    BU_RET=${BU_SCOPE_STACK[-1]}
}

# Register a cleanup command to be executed when the scope which the handle refers to is popped
#
# @arg $1 {string} handle Scope handle
# @arg $@ {string} args... Command to register as cleanup
#
# @example
# ```bash
# bu_scope_push
# bu_scope_handle # $BU_RET contains the current scope handle
# handle=$BU_RET
# touch /tmp/some_temp_file
# bu_scope_handle_add_cleanup "$handle" rm -f /tmp/some_temp_file
# bu_scope_pop
# ```
# bash-ide parse-func-sig
bu_scope_handle_add_cleanup()
{
    local handle=$1
    shift
    local -n deferred=BU_SCOPE_CLEANUPS_"$handle"
    # Use a local scratch variable, not BU_RET.  Callers commonly
    # produce a value in BU_RET and then register a cleanup that frees
    # the resource identified by that value — clobbering BU_RET here
    # would corrupt the returned handle.
    local _cmd
    printf -v _cmd "%q " "$@"
    deferred+=("$_cmd")
}

# Register a cleanup command to be executed when the current scope is popped
#
# @arg $@ {string} args... Command to register as cleanup
#
# @example
# ```bash
# bu_scope_push
# touch /tmp/some_temp_file
# bu_scope_add_cleanup rm -f /tmp/some_temp_file
# bu_scope_pop
# ```
# bash-ide parse-func-sig
bu_scope_add_cleanup()
{
    if ((!"${#BU_SCOPE_STACK[@]}"))
    then
        bu_log_err -i 1 "Dynamic stack is empty"
        return 1
    fi

    bu_scope_handle_add_cleanup "${BU_SCOPE_STACK[-1]}" "$@"
}

# Pop the current scope from the scope stack and execute all registered cleanup commands
#
# @noargs
#
# @example
# ```bash
# bu_scope_push
# touch /tmp/some_temp_file
# bu_scope_add_cleanup rm -f /tmp/some_temp_file
# bu_scope_pop
# ```
# bash-ide parse-func-sig
bu_scope_pop()
{
    if ((!"${#BU_SCOPE_STACK[@]}"))
    then
        bu_log_err -i 1 "Dynamic stack is empty"
        return 1
    fi

    local -n deferred=BU_SCOPE_CLEANUPS_${BU_SCOPE_STACK[-1]}
    local i
    local ret=0
    bu_log_debug "Cleaning up ${BU_SCOPE_STACK[-1]}"
    for (( i=${#deferred[@]}-1; i >= 0; i-- ))
    do
        bu_log_debug "Cleaning up ${BU_SCOPE_STACK[-1]}[$i]: \"${deferred[i]}\""
        if ! eval "${deferred[i]}"
        then
            bu_log_err "Cleanup failed: \"${deferred[i]}\""
            ret=1
        fi
    done
    unset -v "BU_SCOPE_CLEANUPS_${BU_SCOPE_STACK[-1]}" 'BU_SCOPE_STACK[-1]'
    return "$ret"
}

# Pop the current function-level scope including all nested scopes from the scope stack and execute all registered cleanup commands
#
# @noargs
#
# @example
# ```bash
# function my_function() {
#     bu_scope_push_function
#     touch /tmp/some_temp_file
#     bu_scope_add_cleanup rm -f /tmp/some_temp_file
#     if some_condition; then
#         # Nested scope
#         bu_scope_push
#         touch /tmp/some_temp_file2
#         bu_scope_add_cleanup rm -f /tmp/some_temp_file2
#         # Early return with cleanup
#         bu_scope_pop_function
#         return
#     fi
#     bu_scope_pop_function
# }
# ```
# bash-ide parse-func-sig
bu_scope_pop_function()
{
    if ((!"${#BU_SCOPE_STACK[@]}"))
    then
        bu_log_err -i 1 "Dynamic stack is empty"
        return 1
    fi

    local i
    for (( i=${#BU_SCOPE_STACK[@]}-1; i >= 0; i-- ))
    do
        if [[ "${BU_SCOPE_STACK[-1]:0:1}" == _ ]]
        then
            break
        fi
    done

    if (( i < 0 ))
    then
        log_err "No function-level scope found"
        return 1
    fi
    local j
    local target=$i
    local ret=0
    for (( i=${#BU_SCOPE_STACK[@]}-1; i >= "$target"; i-- ))
    do
        local -n deferred=BU_SCOPE_CLEANUPS_${BU_SCOPE_STACK[$i]}
        bu_log_debug "Cleaning up ${BU_SCOPE_STACK[-1]}"
        for (( j=${#deferred[@]}-1; j >= 0; j-- ))
        do
            bu_log_debug "Cleaning up ${BU_SCOPE_STACK[-1]}[$j]: \"${deferred[j]}\""
            if ! eval "${deferred[j]}"
            then
                bu_log_err "Cleanup failed: \"${deferred[j]}\""
                ret=1
            fi
        done
        unset -v "BU_SCOPE_CLEANUPS_${BU_SCOPE_STACK[$i]}" "BU_SCOPE_STACK[$i]"
    done
    return "$ret"
}

# Pop all scopes from the scope stack and execute all registered cleanup commands
#
# @noargs
#
# @returns
# - Exit code 0 if all cleanups succeeded, non-zero otherwise
#
# @example
# ```bash
# bu_scope_push
# touch /tmp/some_temp_file
# bu_scope_add_cleanup rm -f /tmp/some_temp_file
# bu_scope_push
# touch /tmp/some_temp_file2
# bu_scope_add_cleanup rm -f /tmp/some_temp_file2
# bu_scope_pop_all
# ```
# bash-ide parse-func-sig
bu_scope_pop_all()
{
    local exit_code=0
    for (( i=${#BU_SCOPE_STACK[@]}; i > 0; i-- ))
    do
        if ! bu_scope_pop
        then
            exit_code=1
        fi
    done
    return "$exit_code"
}

# MARK: Scope-related utilities

# Call pushd with suppressed output
#
# @arg $1 string Directory to change to
#
# @returns
# - Exit code of the `pushd` command
bu_pushd_silent()
{
    pushd "$1" >/dev/null
}

# Call popd with suppressed output
#
# @noargs
#
# @returns
# - Exit code of the `popd` command
# bash-ide parse-func-sig
bu_popd_silent()
{
    popd >/dev/null
}

# Close file descriptors
#
# @arg $@ {string} args... File descriptors to close
#
# @returns
# - Exit code of the `exec` command
# bash-ide parse-func-sig
bu_close_fd()
{
    local exit_code=0
    local ret
    local fd
    for fd
    do
        exec {fd}>&-
        ret=$?
        if ((ret))
        then
            exit_code=$ret
        fi
    done
    return "$exit_code"
}

# Set a shell option for the current scope, restoring the previous value when the scope is popped
#
# @arg $1 {string} opt Shell option to set (e.g. `errexit`, `nounset`, etc.)
#
# @example
# ```bash
# bu_scope_push
# bu_scoped_set errexit
# some_command_that_may_fail
# bu_scope_pop
# ```
# bash-ide parse-func-sig
bu_scoped_set_opt()
{
    local opt=$1
    if ! [[ -o "$opt" ]]
    then
        set -o "$opt"
        bu_scope_add_cleanup set +o "$opt"
    fi
}

# Unset a shell option for the current scope, restoring the previous value when the scope is popped
#
# @arg $1 {string} opt Shell option to unset (e.g. `errexit`, `nounset`, etc.)
#
# @example
# ```bash
# bu_scope_push
# bu_scoped_unset nounset
# some_command_that_may_use_unset_variables
# bu_scope_pop
# ```
# bash-ide parse-func-sig
bu_scoped_unset_opt()
{
    local opt=$1
    if [[ -o "$opt" ]]
    then
        set +o "$opt"
        bu_scope_add_cleanup set -o "$opt"
    fi
}

# Set or unset a shell option for the current scope, restoring the previous value when the scope is popped
#
# @arg $1 string Shell option to set or unset, prefixed with `-` to set or `+` to unset (e.g. `-errexit`, `+nounset`, etc.)
#
# @example
# ```bash
# bu_scope_push
# bu_scoped_set -e
# some_command_that_may_fail
# bu_scope_pop
# ```
bu_scoped_set()
{
    local opt
    case "${1:1}" in
    a) opt=allexport;;
    B) opt=braceexpand;;
    e) opt=errexit;;
    E) opt=errtrace;;
    T) opt=functrace;;
    h) opt=hashall;;
    H) opt=histexpand;;
    k) opt=keyword;;
    m) opt=monitor;;
    C) opt=noclobber;;
    n) opt=noexec;;
    b) opt=notify;;
    u) opt=nounset;;
    t) opt=onecmd;;
    P) opt=physical;;
    f) opt=noglob;;
    v) opt=verbose;;
    x) opt=xtrace;;
    *) bu_log_unrecognized_option "$1"; return 1;;
    esac

    case "${1:0:1}" in
    +) bu_scoped_unset_opt "$opt";;
    -) bu_scoped_set_opt "$opt";;
    *) bu_log_unrecognized_option "$1"; return 1;;
    esac
}

# Push a directory onto the directory stack and register a cleanup to pop it when the scope is popped
#
# @arg $1 string Directory to change to
# bash-ide parse-func-sig
bu_scoped_pushd()
{
    bu_pushd_silent "$@"
    bu_scope_add_cleanup bu_popd_silent
}

# Number of source lines shown before and after each frame when
# BU_STACKTRACE_STYLE=full. Tunable via the environment (export it before
# sourcing) — not a registered setting because it is a plain integer.
BU_STACKTRACE_CONTEXT_LINES=${BU_STACKTRACE_CONTEXT_LINES:-4}

# awk program used by __bu_traceback_highlight. Kept as a quoted heredoc so
# the shell performs no expansion on the awk source. It performs a light,
# single-pass syntax highlight: bash reserved words, brackets/parens/braces,
# comments, and single/double-quoted strings. It deliberately does not parse
# `$((...))`, `${...}`, or heredocs — "light" highlighting trades a little
# precision for zero dependencies and speed on the error path.
BU_TRACEBACK_HIGHLIGHT_AWK=$(cat <<'AWK'
function add(text, color) {
    out = out (color != "" ? color : "") text (color != "" ? rs : "")
}
BEGIN {
    split("case coproc do done elif else esac fi for function if in select then time until while", tmp)
    for (k in tmp) keywords[tmp[k]] = 1
}
{
    line = $0
    out = ""
    state = "normal"
    buf = ""
    word = ""
    i = 1
    n = length(line)
    while (i <= n) {
        c = substr(line, i, 1)
        if (state == "comment") {
            add(substr(line, i), cm)
            break
        }
        if (state == "single") {
            if (c == "'") {
                buf = buf "'"
                add(buf, st)
                state = "normal"
            } else {
                buf = buf c
            }
            i++
            continue
        }
        if (state == "double") {
            if (c == "\\" && i < n) {
                buf = buf substr(line, i, 2)
                i += 2
                continue
            }
            if (c == "\"") {
                buf = buf "\""
                add(buf, st)
                state = "normal"
            } else {
                buf = buf c
            }
            i++
            continue
        }
        if (c == "#") {
            add(substr(line, i), cm)
            break
        }
        if (c == "'") {
            buf = "'"
            state = "single"
            i++
            continue
        }
        if (c == "\"") {
            buf = "\""
            state = "double"
            i++
            continue
        }
        if (c == "(" || c == ")" || c == "[" || c == "]" || c == "{" || c == "}") {
            add(c, br)
            i++
            continue
        }
        if (c ~ /[A-Za-z0-9_]/) {
            word = ""
            while (i <= n && substr(line, i, 1) ~ /[A-Za-z0-9_]/) {
                word = word substr(line, i, 1)
                i++
            }
            add(word, (word in keywords) ? kw : "")
            continue
        }
        add(c, "")
        i++
    }
    # An unterminated quote at end-of-line is still a string; emit what we
    # accumulated so it is not silently dropped.
    if (state == "single" || state == "double") {
        add(buf, st)
    }
    print out
}
AWK
)

# Lightly syntax-highlight a single line of shell source: bash reserved words
# (violet), brackets/parens/braces (yellow), comments (grey, or blue on
# 8-colour terminals), and quoted strings (green). When the terminal has no
# color support the BU_TPUT_* codes are empty and the line is returned
# unchanged.
#
# @arg $1 {string} line Source line to highlight
# @stdout The highlighted line
# bash-ide parse-func-sig
__bu_traceback_highlight()
{
    local -r line=$1
    awk \
        -v kw="${BU_TPUT_VIOLET:-}" \
        -v br="${BU_TPUT_YELLOW:-}" \
        -v cm="${BU_TPUT_GREY:-${BU_TPUT_DARK_BLUE:-}}" \
        -v st="${BU_TPUT_GREEN:-}" \
        -v rs="${BU_TPUT_RESET:-}" \
        "$BU_TRACEBACK_HIGHLIGHT_AWK" <<<"$line"
}

# Print one traceback frame in the short (single-line) style.
#
# @arg $1 {string} idx Frame index
# @arg $2 {string} what Command text (frame 0) or function name (later frames)
# @arg $3 {string} file Source file path
# @arg $4 {string} line Line number
# bash-ide parse-func-sig
__bu_traceback_print_frame_short()
{
    local -r idx=$1
    local -r what=$2
    local -r file=$3
    local -r line=$4
    printf "    %s: %s%s%s at %s%s:%s%s\n" \
        "$idx" \
        "$BU_TPUT_BOLD" "$what" "$BU_TPUT_RESET" \
        "$BU_TPUT_UNDERLINE" "$(basename -- "$file")" "$line" "$BU_TPUT_NO_UNDERLINE"
}

# Print one traceback frame in the full (verbose) style: a Python-style
# "File ... line N, in func" header followed by the surrounding source lines,
# with the fault line highlighted. Falls back to a single grey line when the
# source file is unavailable (missing, unreadable, or a non-numeric line).
#
# @arg $1 {string} what Command text (frame 0) or function name (later frames)
# @arg $2 {string} file Source file path
# @arg $3 {string} line Line number
# bash-ide parse-func-sig
__bu_traceback_print_frame_full()
{
    local -r what=$1
    local -r file=$2
    local -r line=$3

    printf '  File "%s", line %s, in %s\n' \
        "${BU_TPUT_UNDERLINE}$file${BU_TPUT_NO_UNDERLINE}" \
        "${BU_TPUT_BOLD}$line${BU_TPUT_RESET}" \
        "${BU_TPUT_BOLD}${what:-<module>}${BU_TPUT_RESET}"

    if [[ -z "$file" || ! -r "$file" || ! "$line" =~ ^[0-9]+$ ]]
    then
        printf '    %s<source unavailable>%s\n' "$BU_TPUT_GREY" "$BU_TPUT_RESET"
        return 0
    fi

    local -r context=${BU_STACKTRACE_CONTEXT_LINES:-2}
    local start=$((line - context))
    local end=$((line + context))
    ((start < 1)) && start=1

    local -a snippet=()
    mapfile -t snippet < <(sed -n "${start},${end}p" "$file" 2>/dev/null || true)

    if ((${#snippet[@]} == 0))
    then
        printf '    %s<no source at line %s>%s\n' "$BU_TPUT_GREY" "$line" "$BU_TPUT_RESET"
        return 0
    fi

    local -i n=$start
    local src src_hl
    for src in "${snippet[@]}"
    do
        src_hl=$(__bu_traceback_highlight "$src")
        if (( n == line ))
        then
            printf '  %s>%s %s%5d%s %s│%s %s\n' \
                "$BU_TPUT_RED" "$BU_TPUT_RESET" \
                "$BU_TPUT_RED" "$n" "$BU_TPUT_RESET" \
                "$BU_TPUT_GREY" "$BU_TPUT_RESET" \
                "$src_hl"
        else
            printf '    %s%5d%s %s│%s %s\n' \
                "$BU_TPUT_GREY" "$n" "$BU_TPUT_RESET" \
                "$BU_TPUT_GREY" "$BU_TPUT_RESET" \
                "$src_hl"
        fi
        n=$((n + 1))
    done
    return 0
}

# Dispatch one traceback frame to the active rendering style.
#
# @arg $1 {string} style Style (short or full)
# @arg $2 {string} idx Frame index
# @arg $3 {string} what Command text (frame 0) or function name (later frames)
# @arg $4 {string} file Source file path
# @arg $5 {string} line Line number
# bash-ide parse-func-sig
__bu_traceback_print_frame()
{
    local -r style=$1
    local -r idx=$2
    local -r what=$3
    local -r file=$4
    local -r line=$5
    case "$style" in
    full)
        __bu_traceback_print_frame_full "$what" "$file" "$line"
        ;;
    *)
        __bu_traceback_print_frame_short "$idx" "$what" "$file" "$line"
        ;;
    esac
}

BU_EXIT_HANDLER_CLEANING_UP=false

# Exit handler to perform cleanup and print traceback on error
#
# @noargs
#
# @returns Exit code of the script
# bash-ide parse-func-sig
__bu_exit_handler()
{
    local exit_code=$?
    set +xv
    if "${__BU_PROGRESS_SHOWN:-false}"
    then
        __bu_progress_erase
    fi
    local debug=false # Set to true if needed
    local dev
    if "$debug"
    then
        dev=/dev/tty
    else
        dev=/dev/stdout
    fi
    # Two failure classes reach here with non-zero exit under errexit:
    # 1. A command genuinely failed → ERR trap captured BU_ERR_COMMAND
    #    and BU_ERR_LINENO.  A traceback is useful for debugging.
    # 2. The script validated input and bailed (bu_log_err + return 1).
    #    No command "failed", the ERR trap never fired, and the logged
    #    error is the diagnostic.  Printing empty-frame traceback noise
    #    here buries the real message and trains users to ignore them.
    #
    # Gate: only print the traceback block when the ERR trap actually
    # fired (BU_ERR_COMMAND is non-empty).  debug mode bypasses the gate
    # and always prints for troubleshooting.
    if "$debug" || { [[ $- =~ e && "$exit_code" != 0 && -n "${BU_ERR_COMMAND:-}" ]]; }
    then
        set +e
        {
        echo
        echo "Script exited with code: ${BU_TPUT_RED}$exit_code${BU_TPUT_RESET}"
        echo "Traceback (most recent call last):"
        local i file line what
        for i in "${!BASH_LINENO[@]}"
        do
            if (( i == 0 ))
            then
                what=$BU_ERR_COMMAND
                line=$BU_ERR_LINENO
                file=${BASH_SOURCE[i+1]}
            else
                # Skip top-of-stack frames that carry no information
                # (no function name and line 0 — remnant of the root
                # frame when the ERR trap never fired).
                if [[ -z "${FUNCNAME[i+1]:-}" && "${BASH_LINENO[i]:-}" == "0" ]]; then
                    continue
                fi
                what=${FUNCNAME[i+1]}
                line=${BASH_LINENO[i]}
                file=${BASH_SOURCE[i+1]}
            fi
            __bu_traceback_print_frame "${BU_STACKTRACE_STYLE:-short}" "$i" "$what" "$file" "$line"
        done
        } >"$dev"

        if "${BU_EXIT_HANDLER_VSCODE_POPUP:-false}"
        then
            if command -v code &>/dev/null
            then
                code --goto "${BASH_SOURCE[1]}${BU_ERR_LINENO:+:$BU_ERR_LINENO}"
            fi
        fi
    fi

    set +e
    BU_EXIT_HANDLER_CLEANING_UP=true
    if ! bu_scope_pop_all
    then
        bu_log_err Something failed during cleanup
    fi

    if "$debug"
    then
        sleep 120
    fi
    return "$exit_code"
}

# Setup the exit handler without enabling errexit
#
# @noargs
#
# @notes
# - A no-op during autocompletion: the command is then sourced into the
#   completing shell, whose ERR/EXIT traps it must not replace
# bash-ide parse-func-sig
bu_exit_handler_setup_no_e()
{
    if bu_env_is_in_autocomplete
    then
        return 0
    fi
    trap 'BU_ERR_LINENO=$LINENO; BU_ERR_COMMAND=$BASH_COMMAND' ERR
    trap __bu_exit_handler EXIT
}

# Setup the exit handler with errexit enabled
#
# @noargs
#
# @notes
# - A no-op during autocompletion (see bu_exit_handler_setup_no_e)
# bash-ide parse-func-sig
bu_exit_handler_setup()
{
    if bu_env_is_in_autocomplete
    then
        return 0
    fi
    set -e -E
    bu_exit_handler_setup_no_e
}

# bash-ide parse-func-sig
bu_exit_handler_restore()
{
    if [[ $- == *e* ]]
    then
        bu_exit_handler_setup
    fi
}

# MARK: Synchronization, file management

# Acquire an exclusive lock on a file, storing the lock file descriptor in a companion .lockfd file
#
# @arg $1 {string} file_path File path to lock
# bash-ide parse-func-sig
bu_sync_acquire_file()
{
    local file_path=$1
    local lockfile_path=${file_path}.lock
    local fd_path=${file_path}.lockfd
    local lockfile_fd=
    exec {lockfile_fd}>"$lockfile_path"
    flock --exclusive "$lockfile_fd"
    bu_log_debug "lockfile_fd[$lockfile_fd]"
    echo "$lockfile_fd" > "$fd_path"
}

# Acquire an exclusive lock on a file descriptor
#
# @arg $1 {string} fd File descriptor to lock
# bash-ide parse-func-sig
bu_sync_acquire_fd()
{
    local fd=$1
    bu_log_debug "fd[$fd]"
    flock --exclusive "$fd"
}

# Release an exclusive lock on a file locked by bu_sync_acquire_file, using the lock file descriptor stored in the companion .lockfd file
#
# @arg $1 {string} file_path File path to unlock
# bash-ide parse-func-sig
bu_sync_release_file()
{
    local file_path=$1
    local lockfile_path=${file_path}.lock
    local fd_path=${file_path}.lockfd
    local lockfile_fd=
    if ! lockfile_fd=$(cat "$fd_path")
    then
        bu_log_err "cat fd_path[$fd_path] failed"
        return 1
    fi
    if [[ -z "$lockfile_fd" ]]
    then
        bu_log_err "lockfile doesn't contain fd"
        return 1
    fi
    : > "$fd_path"
    bu_log_debug "Unlocking file descriptor lockfile_fd[$lockfile_fd]"
    if ! flock --unlock "$lockfile_fd"
    then
        bu_log_err "Unlock lockfile_fd[$lockfile_fd] failed"
        if ! exec {lockfile_fd}>&-
        then
            bu_log_err "Could not close lockfile_fd[$lockfile_fd]"
        fi
        return 1
    fi
    bu_log_debug "Closing file descriptor lockfile_fd[$lockfile_fd]"
    if ! exec {lockfile_fd}>&-
    then
        bu_log_err "Close lockfile_fd[$lockfile_fd] failed"
        return 1
    fi
    return 0
}

# Release an exclusive lock on a file descriptor locked by bu_sync_acquire_fd
#
# @arg $1 {string} fd File descriptor to unlock
# bash-ide parse-func-sig
bu_sync_release_fd()
{
    local fd=$1
    bu_log_debug "Unlocking fd[$fd]"
    flock --unlock "$fd"
    bu_log_debug "Closing fd[$fd]"
    if ! exec {fd}>&-
    then
        bu_log_err "Close fd[$fd] failed"
        return 1
    fi
}

# Cycle a log file, keeping only the last N (possibly unique) lines
#
# @arg $1 {string} filepath File path to cycle
# @arg $2 {string} should_lock Whether to acquire a lock on the file (true/false) whilst cycling
# @arg $3 {string} [num_lines="+1"] Number of lines to keep (default: all)
# @arg $4 {string} unique Whether to keep only unique lines.
#         If true, only the last occurrence of each line is kept. (more expensive operation)
#         If false, the uniq command is used to remove consecutive duplicate lines.
# bash-ide parse-func-sig
bu_sync_cycle_file()
{
    local filepath=$1
    local should_lock=$2
    local num_lines=${3:-"+1"}
    local unique=$4

    if [[ ! -e "$filepath" ]]
    then
        return 0
    fi

    if "$should_lock"
    then
        if ! bu_sync_acquire_file "$filepath"
        then
            bu_log_warn "Failed to acquire filepath[$filepath]"
            return 0
        fi
    fi

    if "$unique"
    then
        tac "$filepath" | awk '! seen[$0] { seen[$0] = 1; print $0; }' | tac
    else
        uniq "$filepath"
    fi |\
    tail -n "$num_lines" > "$filepath".tmp

    mv "$filepath"{.tmp,}

    if "$should_lock"
    then
        if ! bu_sync_release_file "$filepath"
        then
            bu_log_err "Failed to release filepath[$filepath]"
            return 1
        fi
    fi
}

# Cycle the last run commands log file, keeping only the last 500 unique lines
#
# @noargs
# bash-ide parse-func-sig
bu_sync_cycle_last_run_cmds()
{
    bu_sync_cycle_file "$BU_LAST_RUN_CMDS" true 500 false || return 1
}

# Cycle numbered files, e.g. log files
#
# @arg $1 {string} file_base Base file name (without extension)
# @arg $2 {string} cycle_length Cycle length (number of files to keep)
# @arg $3 {string} [target_dir=.] Target directory (default: current directory)
# @arg $4 {string} [file_ext=log] File extension (default: log)
# @set BU_RET[@] Array containing the write and read file descriptors for the new file
#                   (`BU_RET[0]`: write fd, `BU_RET[1]`: read fd)
#
# @returns
# - Exit code:
#   - `0`: Success
#   - `1`: Failure
# bash-ide parse-func-sig
bu_sync_cycle_numbered_files()
{
    local file_base=$1
    local cycle_length=$2
    local target_dir=${3:-.}
    local file_ext=${4:-log}

    mkdir -p "$target_dir"
    local original_dir=$PWD

    if ! cd "$target_dir" 2>/dev/null
    then
        bu_log_err "Failed to cd to $target_dir"
        return 1
    fi

    if ! bu_sync_acquire_file "$file_base"
    then
        bu_log_warn "Failed to acquire lock for file_base[$file_base]"
        cd "$original_dir" || true
        return 0
    fi

    # Rotate existing log files
    if [[ -e "$file_base"."$file_ext" ]]
    then
        mv "$file_base"{.,.0.}"$file_ext"
    fi

    local i
    for (( i = cycle_length; i > 0; i-- ))
    do
        if [[ -e "$file_base.$((i-1)).$file_ext" ]]
        then
            mv "$file_base.$((i-1)).$file_ext" "$file_base.$i.$file_ext"
        fi
    done

    # Create file descriptors for the new log file
    local read_fd=
    local write_fd=
    touch "$file_base.$file_ext"
    exec {write_fd}>"$file_base.$file_ext"
    exec {read_fd}<"$file_base.$file_ext"

    bu_sync_release_file "$file_base"

    BU_RET=("$write_fd" "$read_fd")
    cd "$original_dir" || return 1
}

# Poll a log file for a pattern to appear (or disappear)
#
# @arg $1 {string} log_file Log file path
# @arg $2 {string} wait_pattern Pattern to wait for (regular expression)
# @arg $3 {string} error_pattern Error pattern (regular expression) that causes immediate failure if found
# @arg $4 {string} [poll_timeout=60] Poll timeout in seconds (default: 60)
# @arg $5 {string} [poll_interval=3] Poll interval in seconds (default: 3)
# @arg $6 {string} [file_not_exists_timeout=20] File not exists timeout in seconds (default: 20)
# @option --negate (optional): If present, wait for the pattern to disappear
#
# @returns
# - Exit code:
#   - `0`: if the pattern was found (or disappeared, if `--negate` is used)
#   - `1`: if the error pattern was found or the timeout was reached
bu_sync_log_poll_wait()
{
    local is_negate=false
    if [[ "$1" = --negate ]]
    then
        is_negate=true
        shift
    fi

    local log_file=$1
    local wait_pattern=$2
    local error_pattern=$3
    local poll_timeout=${4:-60}
    local poll_interval=${5:-3}
    local file_not_exists_timeout=${6:-20}
    local start=$SECONDS
    local duration=
    local file_exists_wait=false

    while :
    do
        if [[ ! -e "$log_file" ]]
        then
            if "$file_exists_wait"
            then
                bu_log_err "We had already waited for the file once, but now it is gone"
                return 1
            fi

            file_exists_wait=true

            bu_log_warn "$log_file doesn't exist, sleeping for $file_not_exists_timeout seconds in case it is being generated"
            while :
            do
                sleep "$poll_interval"
                bu_log_info 'Waiting for file to exist'
                if [[ -e "$log_file" ]]
                then
                    break
                fi
                duration=$((SECONDS - start))
                bu_log_info "wait: $duration"
                if (( duration > file_not_exists_timeout ))
                then
                    bu_log_err "File still doesn't exist after $duration"
                    return 1
                fi
            done
        fi

        sleep "$poll_interval"
        bu_log_info "Waiting for pattern[$wait_pattern], is_negate[$is_negate]"
        if grep -qE "$wait_pattern" "$log_file"
        then
            if ! "$is_negate"
            then
                bu_log_success "Found pattern[$wait_pattern]"
                break
            fi
        else
            if "$is_negate"
            then
                bu_log_success "Pattern[$wait_pattern] no longer exists"
                break
            fi
        fi

        if [[ -n "$error_pattern" ]] && grep -E "$error_pattern" "$log_file"
        then
            bu_log_err "Found error[$error_pattern]"
            return 1
        fi
        duration=$((SECONDS - start))
        bu_log_info "wait: $duration"
        bu_log_cmd_info tail -n 5 "$log_file" || true
        if (( duration > poll_timeout ))
        then
            bu_log_err "wait failed after $duration seconds"
            return 1
        fi
    done
}

# Wait for all fifos in the argument list to be written to
#
# @arg $@ {string} args... List of fifo paths to wait on
#
# @returns
# - Exit code:
#   - `0`: Success
#   - `1`: Failure
# bash-ide parse-func-sig
bu_sync_wait_group_wait()
{
    local fifo
    local discarded
    for fifo
    do
        if [[ ! -e "$fifo" ]]
        then
            bu_log_err "The fifo[$fifo] does not exist"
            return 1
        fi
        read -r discarded <"$fifo"
    done
}

# Signal readiness to all fifos in the argument list by writing "ready" to them
#
# @arg $@ {string} args... List of fifo paths to signal readiness to
#
# @returns
# - Exit code:
#   - `0`: Success
#   - `1`: Failure
# bash-ide parse-func-sig
bu_sync_wait_group_ready()
{
    local fifo
    for fifo
    do
        if [[ ! -e "$fifo" ]]
        then
            bu_log_err "The fifo[$fifo] does not exist"
            return 1
        fi
        echo ready > "$fifo"
    done
}

# Wait for all children to be ready, then signal readiness to them
#
# @arg $@ {string} args... List of fifo paths to wait on and signal readiness to
#
# @returns
# - Exit code:
#   - `0`: Success
#   - `1`: Failure
# bash-ide parse-func-sig
bu_sync_wait_group_parent()
{
    bu_log_info "Wait group: Waiting on children"
    bu_sync_wait_group_wait "$@" || return 1
    bu_log_info "Wait group: Children ready"
    bu_sync_wait_group_ready "$@" || return 1
    bu_log_info "Wait group: Unblocking children"
}

# Signal readiness to the parent, then wait for the parent to be ready
#
# @arg $1 string Parent fifo path
#
# @returns
# - Exit code:
#   - `0`: Success
#   - `1`: Failure
bu_sync_wait_group_child()
{
    if (($# != 1))
    then
        bu_log_err "Expected exactly 1 parent, got $# fifos[$*]"
        return 1
    fi
    bu_log_info "Wait group: Child ready"
    bu_sync_wait_group_ready "$1" || return 1
    bu_log_info "Wait group: Waiting on parent"
    bu_sync_wait_group_wait "$1" || return 1
    bu_log_info "Wait group: Parent ready"
}

# MARK: Environment/Path utilities
# Get function definition location
#
# @arg $1 string Function name
# @stdout Function definition location
bu_env_whichfunc()
{
    shopt -s extdebug
    declare -F "$1"
    shopt -u extdebug
}

# Append a path to a generic path-like environment variable if it is not already present
#
# @arg $1 {var} __path_var Name of the path variable (e.g. PATH, LD_LIBRARY_PATH, etc.)
# @arg $2 {string} path_to_append Path to append
# bash-ide parse-func-sig
__bu_env_append_generic_path()
{
    local -n __path_var=$1
    local path_to_append=$2
    if [[ ":$__path_var:" != *":$path_to_append:"* ]]
    then
        __path_var=${__path_var:+$__path_var:}$path_to_append
    fi
}

# Prepend a path to a generic path-like environment variable, moving it to the
# front if it is already present (e.g. after macOS path_helper put /bin ahead)
#
# @arg $1 {var} __path_var Name of the path variable (e.g. PATH, LD_LIBRARY_PATH, etc.)
# @arg $2 {string} path_to_prepend Path to prepend
__bu_env_prepend_generic_path()
{
    local -n __path_var=$1
    local path_to_prepend=$2
    if [[ ":$__path_var:" == *":$path_to_prepend:"* ]]
    then
        __bu_env_remove_from_generic_path "$1" "$path_to_prepend"
    fi
    __path_var=$path_to_prepend${__path_var:+:$__path_var}
}

# Prepend a path to a generic path-like environment variable, even if it is already present
#
# @arg $1 {var} __path_var Name of the path variable (e.g. PATH, LD_LIBRARY_PATH, etc.)
# @arg $2 {string} path_to_prepend Path to prepend
# bash-ide parse-func-sig
__bu_env_prepend_generic_path_force()
{
    local -n __path_var=$1
    local path_to_prepend=$2
    __path_var=$path_to_prepend${__path_var:+:$__path_var}
}

# Append a path to the PATH environment variable if it is not already present
#
# @arg $1 string Path to append
bu_env_append_path()
{
    __bu_env_append_generic_path PATH "$1"
}

# Prepend a path to the PATH environment variable, moving it to the front if already present
#
# @arg $1 string Path to prepend
bu_env_prepend_path()
{
    __bu_env_prepend_generic_path PATH "$1"
}

# Prepend a path to the PATH environment variable, even if it is already present
#
# @arg $1 string Path to prepend
bu_env_prepend_path_force()
{
    __bu_env_prepend_generic_path_force PATH "$1"
}

# Prepend a path to the LD_LIBRARY_PATH environment variable if it is not already present
#
# @arg $1 string Path to prepend
bu_env_append_ld_library_path()
{
    __bu_env_append_generic_path LD_LIBRARY_PATH "$1"
}

# Prepend a path to the PYTHONPATH environment variable, moving it to the front if already present
#
# @arg $1 string Path to prepend
bu_env_prepend_pythonpath()
{
    __bu_env_prepend_generic_path PYTHONPATH "$1"
}

# Append a path to the PYTHONPATH environment variable if it is not already present
#
# @arg $1 string Path to append
bu_env_append_pythonpath()
{
    __bu_env_append_generic_path PYTHONPATH "$1"
}

# Prepend a path to the PYTHONPATH environment variable, even if it is already present
#
# @arg $1 string Path to prepend
bu_env_prepend_pythonpath_force()
{
    __bu_env_prepend_generic_path_force PYTHONPATH "$1"
}

# Remove a path from a generic path-like environment variable
#
# @arg $1 {var} __path_var Name of the path variable (e.g. PATH, LD_LIBRARY_PATH, etc.)
# @arg $2 {string} path_to_remove Path to remove
# bash-ide parse-func-sig
__bu_env_remove_from_generic_path()
{
    local -n __path_var=$1
    local path_to_remove=$2
    if [[ "$__path_var" = "$path_to_remove" ]]
    then
    __path_var=
    else
    __path_var=${__path_var//:$path_to_remove:/:} # delete instances in the middle
    __path_var=${__path_var#$path_to_remove:} # delete instance at the beginning
    __path_var=${__path_var%:$path_to_remove} # delete instance at the end
    fi
}

# Remove a path from the PATH environment variable
#
# @arg $1 string Path to remove
bu_env_remove_from_path()
{
    __bu_env_remove_from_generic_path PATH "$1"
}

# Remove a path from the LD_LIBRARY_PATH environment variable
#
# @arg $1 string Path to remove
bu_env_remove_from_ld_library_path()
{
    __bu_env_remove_from_generic_path LD_LIBRARY_PATH "$1"
}

# Remove a path from the PYTHONPATH environment variable
#
# @arg $1 string Path to remove
bu_env_remove_from_pythonpath()
{
    __bu_env_remove_from_generic_path PYTHONPATH "$1"
}

# Rename a bash function
#
# @arg $1 {string} old_func_name Old function name
# @arg $2 {string} new_func_name New function name
# bash-ide parse-func-sig
bu_env_rename_func()
{
    local old_func_name=$1
    local new_func_name=$2

    eval "$(declare -f "$old_func_name" | sed -r "s/\b$old_func_name\b/$new_func_name/g")"
}

# Check if the current shell session is inside a tmux session
#
# @noargs
#
# @returns
# - Exit code:
#   - `0`: If in tmux
#   - `1`: If not in tmux
# bash-ide parse-func-sig
bu_env_is_in_tmux()
{
    [[ -n "${TMUX:-}" && ("${TERM:-}" == screen* || "${TERM:-}" == tmux*) ]]
}

# Check if the current shell code is executing in an autocomplete context
#
# @noargs
#
# @returns
# - Exit code:
#   - `0`: If in autocomplete context
#   - `1`: If not in autocomplete context
#
# @notes
# - Set BU_COMP_FAKE to a non-empty value to force this to be false
# bash-ide parse-func-sig
bu_env_is_in_autocomplete()
{
    [[ -n "${COMP_CWORD:-}" && -z "${BU_COMP_FAKE:-}" ]]
}

# MARK: Run utils
# Execute a command with caching based on specified environment variables and bash variables
#
# @arg $@ {string} args... Command and its arguments to execute
# @option --check: If present, only check if the command is cached, do not execute it
# @option --error-pattern <pattern>: Regular expression pattern to search for in the command output that indicates an error
# @option --allow-empty: If present, do not treat empty output as an error
# @option --env-vars <var1,var2,...>: Comma-separated list of environment variable names to include in the cache key
# @option --bash-vars <var1,var2,...>: Comma-separated list of bash variable names to include in the cache key
# @option --dir <cache_dir>: Directory to use for caching (default: `$BU_HASHED_CACHE_DIR`)
# @option --invalidate or --invalidate-cache: If present, invalidate the cache for this command before executing
# @option --invalidate-bool or --invalidate-cache-bool <true|false>: Boolean to control cache invalidation
# @option --strict-equality: If present, use strict equality (including command line) for cache hits
# @option --: End of options; the remaining arguments are treated as the command to execute
# @stdout The output of the command, either from cache or from execution
#
# @returns
# - Exit code:
#   - `0`: If the command was executed successfully or the cached output was used
#   - `1`: If the command failed, the error pattern was found, or the output was empty (unless `--allow-empty` is used)
# - If `--check` is used, the command outputs the cache key and returns `0` if cached, `1` if not cached
bu_cached_execute()
{
    local is_check=false
    local error_pattern=
    local error_if_empty=true
    local cache_env_vars=()
    local cache_bash_vars=()
    local cache_dir=$BU_HASHED_CACHE_DIR
    local is_strict_equality=false
    local is_invalidate_cache=false

    local shift_by
    while (($#))
    do
        shift_by=1
        case "$1" in
        --check)
            is_check=true
            ;;
        --error-pattern)
            error_pattern=$2
            shift_by=2
            ;;
        --allow-empty)
            error_if_empty=false
            ;;
        --env-vars)
            bu_str_split , "$2" cache_env_vars
            shift_by=2
            ;;
        --bash-vars)
            bu_str_split , "$2" cache_bash_vars
            shift_by=2
            ;;
        --dir)
            cache_dir=$2
            shift_by=2
            ;;
        --invalidate|--invalidate-cache)
            is_invalidate_cache=true
            ;;
        --invalidate-bool|--invalidate-cache-bool)
            is_invalidate_cache=$2
            shift_by=2
            ;;
        --strict-equality)
            is_strict_equality=true
            ;;
        --)
            shift
            break
            ;;
        -*)
            bu_log_unrecognized_option "$1"
            return 1
            ;;
        *)
            break
            ;;
        esac

        shift "$shift_by"
    done

    if "$BU_INVALIDATE_CACHE"
    then
        is_invalidate_cache=true
    fi

    local command_line=("$@")
    if ! bu_symbol_is_function "${command_line[0]}" && ((${#cache_bash_vars[@]}))
    then
        bu_log_err "Cannot specify --bash-var when not calling a bash function"
        return 1
    fi

    local tmpfile
    local do_cache=true
    if ! tmpfile=$(mktemp "$BU_OUT_DIR"/bu_cached_execute.XXXXXXXXXX)
    then
        do_cache=false
    fi
    
    local hash_value
    if ! hash_value=$({
        if ((${#cache_bash_vars[@]}))
        then
            declare -p "${cache_bash_vars[@]}" | awk '{print $NF}'
        fi
        if ((${#cache_env_vars[@]}))
        then
            paste -d = <(printf '%s\n' "${cache_env_vars[@]}") <(printenv "${cache_env_vars[@]}")
        fi
        printf '%s ' "${command_line[@]}"
    } | tee "$tmpfile" | md5sum | awk '{print $1}')
    then
        bu_log_err 'Generation of cache key failed'
        do_cache=false
    fi

    if "$do_cache"
    then
        local need_to_run=true
        local stdout_file=$cache_dir/$hash_value.stdout.txt
        local command_file=$cache_dir/$hash_value.command.txt
        if "$is_invalidate_cache"
        then
            rm -f "$stdout_file"
        elif [[ -e "$stdout_file" ]]
        then
            if ! "$is_strict_equality" || diff "$tmpfile" "$command_file"
            then
                need_to_run=false
            fi
        fi

        if "$is_check"
        then
            printf '%s\n' "$hash_value"
            if "$need_to_run"
            then
                return 1
            else
                return 0
            fi
        fi

        if "$need_to_run"
        then
            mv "$tmpfile" "$command_file"
            bu_log_warn "Cache not found, running command ${command_line[*]}"
            local command_failed=false
            if ! "${command_line[@]}" > "$stdout_file"
            then
                command_failed=true
            fi

            if [[ -n "$error_pattern" ]]
            then
                bu_log_debug "Checking for error pattern: $error_pattern"
                if grep -E "$error_pattern" "$stdout_file"
                then
                    bu_log_err "Found error_pattern[$error_pattern]"
                    command_failed=true
                fi
            fi

            if "$error_if_empty"
            then
                bu_log_debug 'Checking if output is blank'
                if [[ -z $(grep '[^[:space:]]' "$stdout_file") ]]
                then
                    bu_log_err 'Command did not give any output (pass --allow-empty to skip this check)'
                    command_failed=true
                fi
            fi

            if "$command_failed"
            then
                bu_log_err "Command ${command_line[*]} failed"
                rm -f "$stdout_file" "$command_file"
                return 1
            fi
        else
            if "$error_if_empty"
            then
                bu_log_debug 'Checking if output is blank'
                if [[ ! -s "$stdout_file" ]]
                then
                    bu_log_err 'Command did not give any output (pass --allow-empty to skip this check)'
                    rm -f "$stdout_file" "$command_file"
                    return 1
                fi
            fi
        fi
        cat "$stdout_file"
    else
        "${command_line[@]}"
    fi

    if [[ -e "$tmpfile" ]]
    then
        rm -f "$tmpfile"
    fi

    return 0
}

# Cycle command logs, keeping only a specified number of log files
#
# @arg $1 {string} command Command name (used as the base name for log files)
# @arg $2 {string} cycle_length Cycle length (number of log files to keep)
# @set BU_RET[@] Array containing the write and read file descriptors for the new log file
#                   (`${BU_RET[0]}`: write fd, `${BU_RET[1]}`: read fd)
__bu_cycle_logs()
{
    BU_RET=()
    local command=$1
    local cycle_length=$2
    mkdir -p "$BU_LOG_DIR/$command"
    pushd "$BU_LOG_DIR" &>/dev/null

    if ! bu_sync_acquire_file "$command"
    then
        bu_log_warn "Failed to acquire command[$command]"
        return 1
    fi

    pushd "$command" &>/dev/null

    if [[ -e "$command.log" ]]
    then
        mv "$command.log" "$command.0.log"
    fi

    for (( i = cycle_length; i > 0; i-- ))
    do
        if [[ -e "$command.$((i-1)).log" ]]
        then
            mv "$command.$((i-1)).log" "$command.$i.log"
        fi
    done

    local read_fd=
    local write_fd=
    touch "$command.log"
    exec {write_fd}>"$command.log"
    exec {read_fd}<"$command.log"

    popd &>/dev/null

    bu_sync_release_file "$command"

    BU_RET=("$write_fd" "$read_fd")
    popd &>/dev/null
}

# Log the current command to the last run commands history file
#
# @arg $@ {string} args... Arguments to log (typically `$@` from the calling function)
#
# @notes
# - Does nothing if called from autocomplete context to avoid spam
# - Writes to `$BU_LAST_RUN_CMDS` file
# - The file will get trimmed if it gets too long
# - The command will be logged as: `<calling_script_name> <arguments>`
#
# @example
# ```bash
# bu_run_log_command "$@"
# ```
# bash-ide parse-func-sig
bu_run_log_command()
{
    if bu_env_is_in_autocomplete
    then
        return 0
    fi

    bu_basename "${BASH_SOURCE[1]}" 
    printf '%q ' "$BU_RET" "$@" >> "$BU_LAST_RUN_CMDS"
    bu_scope_add_cleanup bu_sync_cycle_last_run_cmds
}

# Edit one or more files with the configured editor
#
# @arg $@ {string} args... File paths to edit
#
# @notes
# - Uses `$VISUAL` or `$EDITOR` environment variables to determine the editor
# - Supports special handling for VS Code (both `code` and `bu_code_wait.sh`)
# - Falls back to VS Code (if available) or vim if no editor is configured
#
# @example
# ```bash
# bu_edit_file /path/to/file1.txt
# bu_edit_file /path/to/file1.txt /path/to/file2.txt
# ```
# bash-ide parse-func-sig
bu_edit_file()
{
    local files=("$@")
    if ((!$#))
    then
        bu_log_warn 'No files given'
        return
    fi
    local editor=${VISUAL:-$EDITOR}
    case "$editor" in
    *'bu_code_wait.sh'|'code '*)
        code "${files[@]}"
        ;;
    '')
        if command -v code &>/dev/null
        then
            code "${files[@]}"
        elif command -v vim &>/dev/null
        then
            vim "${files[@]}"
        elif command -v vi &>/dev/null
        then
            vi "${files[@]}"
        else
            bu_log_err "No editor found"
        fi
        ;;
    *)
        $editor "${files[@]}"
        ;;
    esac
}

# Open a log file with the configured editor or viewer
#
# @arg $1 {string} log_file Log file path to open
#
# @notes
# - Uses `$VISUAL` or `$EDITOR` environment variables to determine the editor/viewer
# - Supports special handling for VS Code (both `code` and `bu_code_wait.sh`)
# - Falls back to VS Code (if available) or `less` if no editor is configured
#
# @example
# ```bash
# bu_run_open_logs /path/to/logfile.log
# ```
# bash-ide parse-func-sig
bu_run_open_logs()
{
    local log_file=$1
    local editor=${VISUAL:-$EDITOR}
    case "$editor" in
    *'bu_code_wait.sh'|'code '*)
        code "$log_file"
        ;;
    '')
        if command -v code &>/dev/null
        then
            code "$log_file"
        else
            less "$log_file"
        fi 
        ;;
    *)
        $editor "$log_file"
        ;;
    esac
}

# Sleep for a specified number of seconds, optionally displaying a progress bar if `tqdm` is available.
#
# @arg $1 {string} num_seconds Number of seconds to sleep
# bash-ide parse-func-sig
bu_sleep()
{
    local num_seconds=$1
    bu_log_info "Sleeping for $num_seconds seconds"
    if command -v tqdm &>/dev/null
    then
        for i in $(seq "$num_seconds")
        do
            sleep 1
            echo
        done | tqdm --total "$num_seconds" >/dev/null
    else
        sleep "$num_seconds"
    fi
}

# Run a command with various options such as logging, debugging, and working directory management.
#
# @arg $@ {string} args... Command and its arguments to run
# @option --gdb: Run the command under gdb
# @option --log: Enable logging to a file
# @option --log-stdout: Enable logging to stdout
# @option --copy-logs-to <path>: Copy logs to the specified path after execution
# @option --open-logs: Open the log file after execution
# @option --kill: Kill existing instances of the command before running
# @option --ignore-non-zero-exit-code: Ignore non-zero exit codes from the command
# @option --watch <interval>: Re-run the command at the specified interval (in seconds)
# @option --ldd: Print the output of `ldd` for the command before running
# @option --dry-run: Print the command that would be run without actually executing it
# @option --cached: Run the command with caching
# @option --no-log-last-run-cmd: Do not log the command to the last run commands history
# @option --cmd-log-file <file>: Log the command to the specified file
# @option --working-directory <dir>: Change to the specified working directory before running the command
# @option --mapfile: Capture the command's output into an array variable
# @option --mapfile-str: Capture the command's output into a string variable
# @option --mapfile-outparam <var>: Specify the output variable name for mapfile options (default: BU_RET)
# @option --tmux-name <name>: Set the tmux window name to the specified name
# @option --wait-group <fifo>: Use the specified fifo for wait group synchronization
# @option --: End of options; the remaining arguments are treated as the command to run
# @set BU_RET[@] If `--mapfile`, contains the command's output
# @set BU_RET If `--mapfile-str`, contains the command's output as a string
#
# @returns
# - Exit code:
#   - `0`: If the command was executed successfully
#   - `1`: If the command failed (unless `--ignore-non-zero-exit-code` is used)
bu_run()
{
    bu_scope_push_function
    local invocation_dir=$PWD
    local is_gdb=false
    local is_log=false
    local is_log_stdout=false
    local copy_logs_to=
    local is_open_logs=false
    local is_kill_existing=false
    local is_ignore_non_zero_exit_code=false
    local watch_interval=
    local is_ldd=false
    local is_dry_run=false
    local is_cached_execute=false
    local is_log_last_run_cmd=true
    local cmd_log_file=
    local working_directory=
    local is_mapfile=false
    local is_mapfile_str=false
    local mapfile_outparam=BU_RET
    local tmux_name=
    local wait_group_fifo=
    local shift_by
    while (($#))
    do
        shift_by=1
        case "$1" in
        --gdb)
            is_gdb=true
            ;;
        --log)
            is_log=true
            ;;
        --log-stdout)
            is_log_stdout=true
            ;;
        --copy-logs-to)
            copy_logs_to=$2
            shift_by=2
            ;;
        --open-logs)
            is_open_logs=true
            ;;
        --kill)
            is_kill_existing=true
            ;;
        --ignore-non-zero-exit-code)
            is_ignore_non_zero_exit_code=true
            ;;
        --watch)
            watch_interval=$2
            shift_by=2
            ;;
        --ldd)
            is_ldd=true
            ;;
        --dry-run)
            is_dry_run=true
            ;;
        --cached)
            is_cached_execute=true
            ;;
        --no-log-last-run-cmd)
            is_log_last_run_cmd=false
            ;;
        --cmd-log-file)
            cmd_log_file=$2
            shift_by=2
            ;;
        --working-directory)
            working_directory=$(realpath -- "$2")
            shift_by=2
            ;;
        --mapfile)
            is_mapfile=true
            ;;
        --mapfile-str)
            is_mapfile_str=true
            ;;
        --mapfile-outparam)
            mapfile_outparam=$2
            shift_by=2
            ;;
        --tmux-name)
            tmux_name=$2
            shift_by=2
            ;;
        --wait-group)
            wait_group_fifo=$2
            shift_by=2
            ;;
        "")
            # Swallow empty options to support patterns like "$optional_option" which could be an empty string
            ;;
        --)
            shift
            break
            ;;
        -*)
            bu_log_unrecognized_option "$1"
            bu_scope_pop_function
            return 1
            ;;
        *)
            # While -- is more rigorous, this is more user-friendly.
            break
            ;;
        esac
        shift "$shift_by"
    done

    local command_list=("$@")
    local command_type
    if ! command_type=$(type -t "$command_list")
    then
        bu_log_err "type $command_list failed"
        return 1
    fi

    case "$command_type" in
    function|alias)
        ;;
    file)
        if ! command_list[0]=$(command -v "$command_list")
        then
            bu_log_err "command -v $command_list" failed
            bu_scope_pop_function
            return 1
        fi
        ;;
    *)
        bu_log_err "Unexpected type $command_type"
        bu_scope_pop_function
        return 1
    esac
    bu_basename "$command_list"
    local command_base=$BU_RET
    local gdb_prefix=()
    local cached_execute_prefix=()
    if "$is_gdb"
    then
        gdb_prefix=(gdb)
        gdb_prefix+=("${command_list[0]}" --args)
        if "$is_log" || "$is_log_stdout"
        then
            bu_log_warn "Logging not supported when debugging with gdb"
            is_log=false
            is_log_stdout=false
            copy_logs_to=
        fi
    elif "$is_cached_execute"
    then
        cached_execute_prefix=(bu_cached_execute)
    else
        # TODO: Trap here?
        :
    fi

    if "$is_log_last_run_cmd"
    then
        {
            printf '%q ' "${command_list[@]}"
            echo
        } >> "$BU_LAST_RUN_CMDS"

        if [[ -n "$cmd_log_file" ]]
        then
            bu_dirname "$cmd_log_file"
            local cmd_log_file_dir=$BU_RET
            bu_mkdir "$cmd_log_file_dir"
            {
                printf '%q ' "${command_list[@]}"
                echo
            } >> "$cmd_log_file"
        fi

        if bu_env_is_in_tmux
        then
            tmux rename-window -t "$TMUX_PANE" "${tmux_name:-$command}"
        fi
    fi

    if "$is_ldd"
    then
        bu_log_info "LD_LIBRARY_PATH=$LD_LIBRARY_PATH"
        bu_log_cmd_info ldd "${command_list[0]}"
    fi

    bu_log_cmd_info printf '%q ' "PWD=$PWD" "${gdb_prefix[@]}" "${cached_execute_prefix[@]}" "${command_list[@]}"

    local log_file=$BU_LOG_DIR/$command_base/$command_base.log
    if "$is_dry_run"
    then
        bu_log_info 'Dry-run, not actually running'
        # This is a hack to open the last log from the previous run
        if "$is_open_logs"
        then
            bu_run_open_logs "$log_file"
        fi
        bu_scope_pop_function
        return 0
    fi

    if "$is_kill_existing"
    then
        bu_log_info 'Killing existing command'
        local command_count=$(pkill -u "$USER" --count --full "${command_list[*]}")
        case "$command_count" in
        0) ;;
        1)
            pkill -u "$USER" --signal SIGTERM --full "${command_list[*]}" || true
            sleep 5
            local new_command_count=$(pkill -u "$USER" --count --full "${command_list[*]}")
            case "$new_command_count" in
            0)
                bu_log_success 'pkill is successful'
                ;;
            1)
                bu_log_warn 'SIGTERM not successful, falling back to SIGKILL'
                pkill -u "$USER" --signal SIGKILL --full "${command_list[*]}" || true
                sleep 5
                new_command_count=$(pkill -u "$USER" --count --full "${command_list[*]}")
                if ((new_command_count))
                then
                    bu_log_err 'For some reason even SIGKILL did not kill the command, or maybe this is a new instance'
                    bu_scope_pop_function
                    return 1
                fi
                ;;
            esac
            ;;
        *)
            bu_log_err "More than 1 instance of ${command_list[*]} found"
            bu_scope_pop_function
            return 1
        esac
    fi

    local write_fd
    local read_fd
    if "$is_log" || "$is_log_stdout"
    then
        __bu_cycle_logs "$command_base" 5
        write_fd=${BU_RET[0]}
        read_fd=${BU_RET[1]}
        bu_scope_add_cleanup bu_close_fd "$write_fd" "$read_fd"
    fi

    if [[ -n "$wait_group_fifo" ]]
    then
        if ! bu_sync_wait_group_child "$wait_group_fifo"
        then
            bu_log_err "Wait group failed"
            return 1
        fi
    fi

    local command_exit_code=0
    bu_scope_push
    if [[ -z "$working_directory" ]]
    then
        bu_scoped_pushd "$invocation_dir"
    else
        bu_scoped_pushd "$working_directory"
    fi
    bu_scoped_set +e
    bu_scoped_set_opt pipefail

    if [[ -n "$watch_interval" ]]
    then
        watch -n "$watch_interval" "${command_list[@]}"
    elif "$is_log"
    then
        "${command_list[@]}" |& tee --ignore-interrupts /dev/fd/"$write_fd"
        command_exit_code=$?
    elif "$is_log_stdout"
    then
        "${command_list[@]}" | tee --ignore-interrupts /dev/fd/"$write_fd"
    else
        local command_escaped=$(printf '%q ' "${gdb_prefix[@]}" "${cached_execute_prefix[@]}" "${command_list[@]}")
        eval "$command_escaped"
        command_exit_code=$?
    fi
    bu_scope_pop

    if [[ -n "$copy_logs_to" ]]
    then
        if ! "$is_log" && ! "$is_log_stdout"
        then
            bu_scope_pop_function
            bu_log_err 'Logging not enabled, but --copy-logs-to specified'
            return 1
        fi
        if [[ -d "$copy_logs_to" ]]
        then
            copy_logs_to=$copy_logs_to/$command_base.log
        else
            bu_dirname "$copy_logs_to"
            bu_mkdir "$BU_RET"
        fi
        if [[ -n "$read_fd" ]]
        then
            cp /dev/fd/"$read_fd" "$copy_logs_to"
            bu_log_info "Logs are copied to $(realpath -- "$copy_logs_to")"
        else
            bu_log_err 'Logic error, read_fd is empty'
        fi
    elif "$is_log" || "$is_log_stdout"
    then
        bu_log_info "Logs are at $log_file"
    fi

    if "$is_mapfile" || "$is_mapfile_str"
    then
        if ! "$is_log" && ! "$is_log_stdout"
        then
            bu_log_err 'Logging not enabled, but --mapfile/--mapfile-str specified'
            bu_scope_pop_function
            return 1
        fi
        local mapfile_file=
        if [[ -n "$copy_logs_to" ]]
        then
            mapfile_file=$copy_logs_to
        elif [[ -n "$read_fd" ]]
        then
            mapfile_file=/dev/fd/$read_fd
        else
            bu_log_err 'Logic error, read_fd is empty'
        fi

        if "$is_mapfile"
        then
            mapfile -t "$mapfile_outparam" <"$mapfile_file"
        else
            mapfile -d '' "$mapfile_outparam" <"$mapfile_file"
        fi
    fi

    if "$is_open_logs"
    then
        if [[ -n "$copy_logs_to" ]]
        then
            bu_run_open_logs "$copy_logs_to"
        else
            bu_run_open_logs "$log_file"
        fi
    fi

    if "$is_ignore_non_zero_exit_code" && ((command_exit_code))
    then
        bu_log_warn "Command $command_base exited with non-zero exit code[$command_exit_code], ignoring..."
        bu_scope_pop_function
        return 0
    fi

    bu_scope_pop_function
    return "$command_exit_code"
}

# MARK: VSCode

# bash-ide parse-func-sig
bu_vscode_find_latest_server()
{
    if "$BU_ENV_IS_WSL"
    then
        ls -dt "$HOME"/.vscode-server/bin/* 2>/dev/null | head -n 1
    else
        ls -dt "$HOME"/.vscode-server/cli/servers/Stable-* 2>/dev/null | head -n 1
    fi
}

# bash-ide parse-func-sig
bu_vscode_find_latest_socket()
{
    if "$BU_ENV_IS_WSL"
    then
        ls -t /tmp/vscode-ipc* 2>/dev/null | head -n 1
    else
        ls -t /run/user/"$UID"/vscode-ipc* 2>/dev/null | head -n 1
    fi
}

# bash-ide parse-func-sig
bu_vscode_is_socket_inactive()
{
    local grep_result
    if ! grep_result=$(timeout 1 code --status |& grep --only-matching --max-count=1 -E 'Version|ENOENT')
    then
        return 1
    fi
    case "$grep_result" in
    Version)
        return 0
        ;;
    ENOENT)
        return 1
        ;;
    *)
        return 1
        ;;
    esac
}

# MARK: Pretty 

# Pretty print associative (or non-associative) array variable
#
# @arg $1 {var} __bu_print_var_name Name of the associative array variable
# @stdout Pretty printed key-value pairs of the associative array
bu_print_var()
{
    local -n __bu_print_var_name=$1
    local key
    local value
    printf "name: %s\nvalue:\n" "$1"
    for key in "${!__bu_print_var_name[@]}"
    do
        printf "  [%s]=%s\n" "$key" "${__bu_print_var_name[$key]}"
    done
}

# Pretty print the current scope stack
#
# @noargs
# @stdout Pretty printed scope stack
# bash-ide parse-func-sig
bu_scope_print()
{
    bu_print_var BU_SCOPE_STACK
}

# MARK: Code gen

# Substitute variables in the input stream
#
# @arg $@ {string} args... List of variable names or functions to substitute.
#          Note that functions do not take any parameters,
#          so they are more like computed variables.
# @stdout Input stream with variables substituted
# bash-ide parse-func-sig
bu_gen_substitute()
{
    bu_scope_push
    bu_scoped_set_opt pipefail
    local vars_to_subst=("$@")
    local var
    local sed_expr=()
    local value
    local var_result
    for var in "${vars_to_subst[@]}"
    do
        case "$(type -t "$var")" in
        function|file)
            var_result="$var"_result
            if [[ -z "${var_result}" ]]
            then
                if ! value=$("$var" | tr '\n' '\0' | sed 's/\x00/\\n/g')
                then
                    bu_log_err "Evaluation of $var failed"
                    bu_scope_pop
                    return 1
                fi
                declare -g "$var"_result=$value
            else
                value=${!var_result}
            fi
            ;;
        *)
            if [[ ! -v "$var" ]]
            then
                bu_log_warn "$var is undefined, despite being in the substitution list, skipping..."
                continue
            fi
            value=${!var}
            ;;
        esac
        if bu_is_null "$value"
        then
            continue
        fi
        sed_expr+=('s'$'\001''@'"$var"'@'$'\001'"$value"$'\001''g')
    done
    printf '%s\n' "${sed_expr[@]}" > "$BU_PROC_TMP_DIR"/sed.txt
    sed -f "$BU_PROC_TMP_DIR"/sed.txt
    bu_scope_pop
}



# MARK: Bindings

# Edit the current command line using the default editor
# Meant to be bound to a readline keybinding
# bash-ide parse-func-sig
__bu_bind_edit()
{
    local editor=${VISUAL:-${EDITOR:-vim}}
    local tmp_file=$(mktemp).sh
    printf '%s\n' "$READLINE_LINE" > "$tmp_file"
    $editor "$tmp_file"
    READLINE_LINE=$(< "$tmp_file")
    READLINE_POINT=${#READLINE_LINE}
    rm -f "$tmp_file"
}

# Toggle gdb prefix on the current command line
# Meant to be bound to a readline keybinding
# bash-ide parse-func-sig
__bu_bind_toggle_gdb()
{
    local words=()
    read -r -a words <<<"$READLINE_LINE"
    case "$words" in
    gdb) words=("${words[@]:3}") ;;
    '') return ;;
    *) words=(gdb "${words[0]}" --args "${words[@]}")
    esac
    READLINE_LINE=${words[*]}
}
