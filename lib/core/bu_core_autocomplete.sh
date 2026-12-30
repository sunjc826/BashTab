# bash-ide source=./bu_core_base.sh
# bash-ide source=../../bu_user_defined_decl.sh

# MARK: Custom compopt

# Requires 
# has_name: String
# completion_options: AssociativeArray 
# to be defined
# Compute fzf dropdown positioning to fit within the terminal.
#
# @arg $1 string Terminal columns (COLUMNS)
# @arg $2 string Anchor column — the column where the dropdown should start
#          (typically the column of the completing word's first character)
# @arg $3 string Completing word length (characters of text being replaced)
# @arg $4 string Base fzf text width (completions + padding, min ~60)
# @arg $5 string Preview window width (0 if no preview, typically 40)
# @set BU_RET[0] left_margin (fzf --margin 0,right,0,left part)
# @set BU_RET[1] right_margin
# @set BU_RET[2] box_length (chars available inside borders for text)
__bu_fzf_compute_dimensions()
{
    local columns=$1
    local anchor_col=$2
    local word_len=$3
    local base_width=$4
    local preview_width=${5:-0}

    local borders_width=3
    (( preview_width > 0 )) && borders_width=5

    local left_pos=$anchor_col
    (( left_pos < 0 )) && left_pos=0

    local min_width=$((base_width + preview_width + word_len))
    local right_pos=$(( left_pos + min_width ))
    (( right_pos > columns )) && right_pos=$columns
    left_pos=$(( right_pos - min_width ))
    (( left_pos < 0 )) && left_pos=0
    right_pos=$(( left_pos + min_width ))
    (( right_pos > columns )) && right_pos=$columns

    local box_length=$((right_pos - left_pos - preview_width - borders_width))
    (( box_length < 20 )) && box_length=20

    local right_margin=$(( columns - right_pos ))
    (( right_margin < 0 )) && right_margin=0

    BU_RET=("$left_pos" "$right_margin" "$box_length")
}

# Strip terminal escapes from stdin so that `${#line}` is the display width.
# BU_TPUT_RESET (`tput sgr0`) is not plain CSI: it is \e(B\e[m under xterm
# terminfo and \e[m\x0f under screen/tmux terminfo on macOS, so besides CSI
# (ESC [ ... letter, incl. `\e[6 q`), OSC (ESC ] ... BEL/ST) and DCS/SOS/PM/APC
# this strips charset selection (ESC ( X / ESC ) X) and SO/SI shifts.
# On Linux the previous GNU sed expressions run first, ahead of these (their
# OSC body excludes ESC too: a greedy [^\x07]* ran from an ST-terminated OSC to
# the last ST/BEL on the line, swallowing the visible text in between).
#
# @arg $@ {string} args... Extra sed arguments applied first (e.g. `-e 's/\\n/ /g'`)
# @stdin Lines to strip
# @stdout The lines without escapes
__bu_autocomplete_strip_ansi()
{
    local -a legacy_exprs=()
    if [[ "$BU_ENV_IS_MACOS" == false ]]
    then
        legacy_exprs=(
            -e 's/\x1B\(B\x1B\[m//g'
            -e "s/\x1B\[([0-9]{1,3}(;[0-9]{1,3})*)?[mGK]//g"
            -e 's/\x1B\[[^a-zA-Z]*[a-zA-Z]//g'
            -e 's/\x1B\][^\x07\x1B]*(\x07|\x1B\\)//g'
            -e 's/\x1B[PX^_][^\x1B]*(\x1B\\)?//g'
        )
    fi
    sed -E "$@" "${legacy_exprs[@]}" \
        -e $'s/\e\\[[^a-zA-Z]*[a-zA-Z]//g' \
        -e $'s/\e\\][^\a\e]*(\a|\e\\\\)//g' \
        -e $'s/\e[PX^_][^\e]*(\e\\\\)?//g' \
        -e $'s/\e[()][0-9A-Za-z]//g' \
        -e $'s/[\x0e\x0f]//g'
}

__bu_autocomplete_collect_compopt()
{
    if [[ "$1" = compopt ]]
    then
        shift
    fi
    completion_options=()
    has_name=false
    while (($#))
    do
        case "$1" in
        -o|+o) completion_options[$2]=$1 ; shift 2 ;;
        -D|-E|-I) shift ;;
        *) has_name=true ; shift; break ;;
        esac
    done
}

bu_copy_associative_array()
{
    local -n __map1=$1
    local -n __map2=$2
    __map2=()
    local key
    for key in "${!__map1[@]}"
    do
        # shellcheck disable=SC2004
        __map2[$key]=${__map1[$key]}
    done
}

bu_insert_associative_array()
{
    local -n __map1=$1
    # shellcheck disable=SC2178
    local -n __map2=$2
    local key
    for key in "${!__map1[@]}"
    do
        # shellcheck disable=SC2004
        __map2[$key]=${__map1[$key]}
    done
}

bu_autocomplete_initialize_current_completion_options()
{
    local completion_command=$1
    local has_name
    local -A completion_options=()
    # shellcheck disable=SC2046
    __bu_autocomplete_collect_compopt $(compopt "$completion_command" 2>/dev/null)
    bu_copy_associative_array completion_options BU_COMPOPT_CURRENT_COMPLETION_OPTIONS
    BU_COMPOPT_DYNAMIC_COMPLETION_OPTIONS=()
    # bu_print_var BU_COMPOPT_CURRENT_COMPLETION_OPTIONS 
}

# While true, `compopt` without a command name only records the options: the
# readline Tab backend runs the engine inside a completion function of its own,
# whose options the completion functions it calls must not change
declare -g __BU_COMPOPT_RECORD_ONLY=false

bu_autocomplete_def_compopt()
{
    BU_COMPOPT_IS_CUSTOM=true
    # shellcheck disable=SC2329
    compopt()
    {
        # shellcheck disable=SC2034
        local -A completion_options=()
        local has_name=false
        __bu_autocomplete_collect_compopt "$@"

        if ! "$has_name"
        then
            bu_insert_associative_array completion_options BU_COMPOPT_DYNAMIC_COMPLETION_OPTIONS
            if "$__BU_COMPOPT_RECORD_ONLY"
            then
                return 0
            fi
        fi

        builtin compopt "$@"
    }
}

bu_autocomplete_undef_compopt()
{
    unset -f compopt
    BU_COMPOPT_IS_CUSTOM=false
}

bu_autocomplete_def_compopt

# *Description*:
# Split a leading quote (single or double) off a word being completed, so the
# completion machinery can match and display candidates without the quote, then
# re-attach it at insertion time.  Candidates cannot carry the opening quote
# through the prefix filter, and a leading `'` would otherwise be misread by fzf as
# an extended-search operator when seeding --query.
#
# *Params*:
# - `$1`: The word being completed (e.g. `'so`, `"so`, or `so`)
#
# *Returns*:
# - `${BU_RET[0]}`: The quote prefix (`'`, `"`, or empty)
# - `${BU_RET[1]}`: The dequoted remainder
__bu_autocomplete_quote_prefix()
{
    local word=$1
    local prefix=
    local rest=$word
    case "$word" in
    \'*) prefix="'"; rest=${word#\'} ;;
    \"*) prefix='"'; rest=${word#\"} ;;
    esac
    BU_RET=("$prefix" "$rest")
}

# Split a raw command-line word typed at a `--glob` parameter into the
# pattern the command will receive and whether bash will pathname-expand it
# first. A quoted word ('BU_*', "BU_*", also still open) and an escaped one
# (BU_\*) reach the command intact; an unquoted wildcard is matched against
# files in the working directory before the command runs.
#
# @arg $1 string Raw word, quotes and backslashes included
# @set BU_RET[0] The word after quote removal
# @set BU_RET[1] `true` if it holds an unquoted, unescaped wildcard
__bu_autocomplete_glob_word()
{
    local -r raw=$1
    local pattern=
    local is_exposed=false
    local -i i
    case "$raw" in
    \'*)
        pattern=${raw#\'}
        pattern=${pattern%\'}
        ;;
    \"*)
        pattern=${raw#\"}
        pattern=${pattern%\"}
        ;;
    *)
        bu_glob_has_wildcard "$raw" && is_exposed=true
        for ((i = 0; i < ${#raw}; i++))
        do
            if [[ "${raw:i:1}" == \\ ]]
            then
                : $((i++))
            fi
            pattern+=${raw:i:1}
        done
        ;;
    esac
    BU_RET=("$pattern" "$is_exposed")
}

# Sort the array named $1 in place, in byte order (insertion sort, no
# forks). LC_ALL=C keeps the order the same on every host: `[[ < ]]`
# otherwise collates by locale, which differs between libcs.
#
# @arg $1 string Name of the array variable to sort
__bu_autocomplete_sort_bytewise()
{
    local -n _sort_arr=$1
    local LC_ALL=C
    local i j item
    for ((i = 1; i < ${#_sort_arr[@]}; i++))
    do
        item=${_sort_arr[i]}
        j=$((i - 1))
        while ((j >= 0)) && [[ "${_sort_arr[j]}" > "$item" ]]
        do
            _sort_arr[j + 1]=${_sort_arr[j]}
            j=$((j - 1))
        done
        _sort_arr[j + 1]=$item
    done
    return 0
}

# Replace the candidates of a `--glob` parameter, whose word is a pattern,
# by a hint listing the candidates the pattern matches. The hint is shown
# without touching the word (see the hint handling in
# `__bu_autocomplete_completion_func_master_impl`), so the pattern stays on
# the command line. If bash would expand the pattern against files here,
# the hint says so and shows the quoted form. Matches are listed in byte
# order, whatever order `COMPREPLY` had.
#
# @arg $1 string Pattern (quotes removed)
# @arg $2 string Raw word as typed
# @arg $3 string `true` if the word is an unquoted wildcard
# @arg $4 string `true` if `COMPREPLY` carries ANSI colors
# @set COMPREPLY emptied
# @set BU_COMPREPLY_METADATA emptied
# @set bu_autocomplete_hint the match summary, after any `--hint` text
__bu_autocomplete_glob_hint()
{
    local -r pattern=$1
    local -r raw=$2
    local -r is_exposed=$3
    local -r has_ansi_colors=$4
    local -r max_shown=10
    local -a matches=()
    local -A seen=()
    local candidate
    for candidate in "${COMPREPLY[@]}"
    do
        if "$has_ansi_colors"
        then
            while [[ "$candidate" =~ ^(.*)$'\e'\[[0-9\;]*m(.*)$ ]]
            do
                candidate=${BASH_REMATCH[1]}${BASH_REMATCH[2]}
            done
        fi
        [[ -n "$candidate" && -z "${seen[$candidate]+x}" ]] || continue
        seen[$candidate]=1
        bu_glob_match "$candidate" "$pattern" && matches+=("$candidate")
    done
    # Candidates arrive in whatever order the generator collected them
    # (directory scan, associative-array iteration): sort for a stable hint.
    __bu_autocomplete_sort_bytewise matches

    local summary
    case ${#matches[@]} in
    0)
        summary="'$pattern' matches nothing"
        ;;
    *)
        summary="'$pattern' matches ${#matches[@]}: ${matches[*]:0:max_shown}"
        ((${#matches[@]} > max_shown)) && summary+=" … (+$((${#matches[@]} - max_shown)) more)"
        ;;
    esac

    if "$is_exposed"
    then
        local quoted
        if [[ "$pattern" != *\'* ]]
        then
            quoted="'$pattern'"
        else
            printf -v quoted %q "$pattern"
        fi
        local -a files=()
        mapfile -t files < <(compgen -G "$raw" 2>/dev/null)
        if ((${#files[@]}))
        then
            summary+=" · unquoted, bash expands it to ${#files[@]} file(s) here first: quote it as $quoted"
        elif shopt -q nullglob || shopt -q failglob
        then
            summary+=" · unquoted, and nullglob/failglob is on: quote it as $quoted"
        fi
    fi

    bu_autocomplete_hint=${bu_autocomplete_hint:+$bu_autocomplete_hint · }$summary
    COMPREPLY=()
    BU_COMPREPLY_METADATA=()
}

# MARK: Parsers
__BU_AUTOCOMPLETE_WORKING_DIRECTORY=.
# Case-arm alternatives (`-v|--verb`). Every repetition needs a `|`, so a
# line has one way to match: the older `(X+ S* |? S*)* X+` let a long word
# split into exponentially many runs, and mawk's backtracking matcher hung
# on arm bodies (`if bu_env_is_in_autocomplete && ...` took over 20s).
__BU_AUTOCOMPLETE_OPTION_REGEX='[-\+[:alnum:]_/]+([[:space:]]*\|[[:space:]]*[-\+[:alnum:]_/]+)*[[:space:]]*'

# Append the content of a file to an existing array variable, splitting by lines
#
# @arg $1 string File to read
# @arg $2 string Name of the array variable to append to (default: `BU_RET`)
# @set BU_RET[@] or the array variable named in `$2`: Content of the file appended to the array
#
# @example
# ```bash
# bu_cat_arr_append /path/to/file # ${BU_RET[@]} has the file content appended
# bu_cat_arr_append /path/to/file MY_ARR # ${MY_ARR[@]} has the file content appended
# ```
bu_cat_arr_append()
{
    local file=$1
    local ret=${2:-BU_RET}
    mapfile -t <"$file"
    # shellcheck disable=SC1083
    eval "$ret"+=\( \"\${MAPFILE[@]}\" \)
}

# Parses out all the cases inside a case block. 
#
# @arg $1 string Function name or script path to parse
# @arg $2 string Start indicator regex (default: `case .* in`)
# @arg $3 string End indicator regex (default: `esac`)
# @arg $4 string Start line number of the function/script (default: 1)
# @stdout List of options inside the case block, separated by newlines and spaces
#
# @example
# ```bash
# bu_autocomplete_parse_case_block_options my_function
# bu_autocomplete_parse_case_block_options /path/to/script.sh
# ```
bu_autocomplete_parse_case_block_options()
{
    local function_or_script_path=$1
    local start_indicator=${2:-'case .* in'}
    local end_indicator=$3
    local start_lineno=${4:-1}

    start_indicator=/$start_indicator/
    if [[ -z "$end_indicator" ]]
    then
        end_indicator='! is_in_option && /^[[:space:]]*esac[[:space:]]*/'
    else
        end_indicator=/$end_indicator/
    fi

    if bu_symbol_is_function "$function_or_script_path"
    then
        declare -f "$function_or_script_path"
    else
        cat "$function_or_script_path"
    fi |\
    awk '
    BEGIN {
        is_start = 0
        is_in_option = 0
        case_count = 0
    }
    NR < '"$start_lineno"' { next }
    ! is_start && '"$start_indicator"' {
        is_start = 1
        is_in_option = 0
    }

    ! is_start { next }

    { line = $0 }

    ! is_in_option && ( \
        ( /^[[:space:]]*'"$__BU_AUTOCOMPLETE_OPTION_REGEX"'\)/ && gsub( /\).*/, "", line ) ) \
        || \
        ( /^[[:space:]]*'"$__BU_AUTOCOMPLETE_OPTION_REGEX"'\|\\/ && gsub( /\|\\/, "", line ) ) \
    ) {
        print line
    }

    { line = $0 }

    ! is_in_option && ( \
        ( /^[[:space:]]*'"$__BU_AUTOCOMPLETE_OPTION_REGEX"'\)/ && gsub( /\).*/, "", line ) ) \
    ) {
        is_in_option = 1
    }

    is_in_option && /[[:space:]]*case .* in[[:space:]]*/ {
        ++case_count;
    }

    is_in_option && /[[:space:]]*esac[[:space:]]*/ {
        --case_count;
    }

    is_in_option && !case_count && /.*;;[[:space:]]*$/ {
        is_in_option = 0
    }

    '"$end_indicator"' { exit }
    ' | tr '|' ' '
}

# Cached version of `bu_autocomplete_parse_case_block_options`
#
# @arg $1 string Function name or script path to parse
# @arg $2 string Start indicator regex (default: `case .* in`)
# @arg $3 string End indicator regex (default: `esac`)
# @arg $4 string Start line number of the function/script (default: 1)
# @arg $5 string Cache key
# @arg $6 string Invalidate cache boolean (default: false)
# @set BU_RET[@] List of options inside the case block
#
# @example
# ```bash
# bu_autocomplete_parse_case_block_options_cached my_function '' '' '' my_cache_key false # ${BU_RET[@]} has the options
# bu_autocomplete_parse_case_block_options_cached /path/to/script.sh '' '' '' my_cache_key false # ${BU_RET[@]} has the options
# ```
bu_autocomplete_parse_case_block_options_cached()
{
    local function_or_script_path=$1
    local start_indicator=$2
    local end_indicator=$3
    local start_lineno=$4
    local cache_key=$5
    local is_invalidate_cache=$6
    bu_cached_keyed_execute \
        --invalidate-cache-bool "$is_invalidate_cache" \
        "$cache_key" \
        bu_stdout_to_ret --lines bu_autocomplete_parse_case_block_options "$function_or_script_path" "$start_indicator" "$end_indicator" "$start_lineno"
}

bu_autocomplete_parse_case_block_options_v2()
{
    local function_or_script_path=$1
    local start_indicator=${2:-'case .* in'}
    local end_indicator=$3
    local start_lineno=${4:-1}

    start_indicator=/$start_indicator/
    if [[ -z "$end_indicator" ]]
    then
        end_indicator='! is_in_option && /^[[:space:]]*esac[[:space:]]*/'
    else
        end_indicator=/$end_indicator/
    fi

    cat <<EOF
local -a bu_script_options=() bu_script_option_synopsis=() bu_script_option_docs=()
EOF

    # bu_log_debug "end_lineno[$end_lineno] start_row[$start_row]"

    if bu_symbol_is_function "$function_or_script_path"
    then
        declare -f "$function_or_script_path"
    else
        cat "$function_or_script_path"
    fi |\
    awk '
    # Escape prose for safe embedding in bash double-quoted assignments.
    # Deliberately NOT escaping $: ${VAR} and $(cmd) remain live so docs
    # can interpolate colors/paths and opt into dynamic content — unlike
    # backticks, $(...) has no innocent prose reading.
    function esc(s) {
        gsub(/\\/, "\\\\", s)
        gsub(/"/, "\\\"", s)
        gsub(/`/, "\\`", s)
        return s
    }
    NR < '"$start_lineno"' { next }
    '"$start_indicator"' {
        if (!is_start) {
            is_start = 1
            idx = -1
            outside = 0
            in_alternatives = 1
            pre_documentation = 2
            in_documentation = 3
            post_documentation = 4
            state = 0
            is_in_option = 0
            is_in_documentation = 0

            case_count = 0
            debug_print = 0
        }
    }
    
    ! is_start { next }

    {
        if (debug_print) {
            printf "# state=%s\n", state 
        } 
    }

    { line = $0 }

    state < pre_documentation && ( \
        ( /^[[:space:]]*'"$__BU_AUTOCOMPLETE_OPTION_REGEX"'\|\\/ && gsub( /\|\\/, "", line ) ) \
    ) {
        if (debug_print) {
            printf "# 1: %s\n", NR
        }
        gsub(/^[[:space:]]*/, "", line)
        if ( state == outside ) {
            idx = idx + 1
            state = in_alternatives
            printf "bu_script_options[%d]=\"%s\n", idx, esc(line)
        } else {
            printf "%s\n", esc(line)
        }
        next
    }

    state < pre_documentation && ( \
        ( /^[[:space:]]*'"$__BU_AUTOCOMPLETE_OPTION_REGEX"'\)/ && gsub( /\).*/, "", line) ) \
    ) {
        if (debug_print) {
            printf "# 2: %s\n", NR
        }
        gsub(/^[[:space:]]*/, "", line)

        if ( state == outside ) {
            idx = idx + 1
            printf "bu_script_options[%d]=\"%s\"\n", idx, esc(line)

            option_parameter_description = $0
            if (! sub(/.*\) *# */, "", option_parameter_description)) {
                option_parameter_description = ""
            }
            printf "bu_script_option_synopsis[%d]=\"%s\"\n", idx, esc(option_parameter_description)
        } else {
            printf "%s\"\n", esc(line)
        }
        printf "bu_script_option_docs[%d]=\"", idx, line
        state = pre_documentation
        next
    }

    { line = $0 }

    state == pre_documentation {
        if (debug_print) {
            printf "# 3: %s\n", NR
        }
        if ( $0 ~ /^[[:space:]]*# ?.*/ ) {
            state = in_documentation
        } else {
            # Close the docs string, then re-check this line against the two
            # option-arm patterns before dropping to post_documentation.
            # Single-line arms (e.g. `alpha) a=true;;`) put the next arm on
            # the line that terminates the previous arm doc scan; this
            # re-check exists so a cleanup does not silently swallow every
            # other single-line arm.
            printf "\"\n"

            if ( /^[[:space:]]*'"$__BU_AUTOCOMPLETE_OPTION_REGEX"'\|\\/ ) {
                if (debug_print) {
                    printf "# 8: %s\n", NR
                }
                # Multi-line alternatives group directly after a single-line
                # arm: open a new options row.
                gsub( /\|\\/, "", line )
                gsub(/^[[:space:]]*/, "", line)
                idx = idx + 1
                state = in_alternatives
                printf "bu_script_options[%d]=\"%s\n", idx, esc(line)
                next
            }

            if ( /^[[:space:]]*'"$__BU_AUTOCOMPLETE_OPTION_REGEX"'\)/ ) {
                if (debug_print) {
                    printf "# 9: %s\n", NR
                }
                # Next single-line arm: emit its option row exactly like the
                # primary arm-close matcher outside branch, and stay in
                # pre_documentation so a chain of consecutive single-line arms
                # is all caught.
                gsub( /\).*/, "", line )
                gsub(/^[[:space:]]*/, "", line)
                idx = idx + 1
                printf "bu_script_options[%d]=\"%s\"\n", idx, esc(line)

                option_parameter_description = $0
                if (! sub(/.*\) *# */, "", option_parameter_description)) {
                    option_parameter_description = ""
                }
                printf "bu_script_option_synopsis[%d]=\"%s\"\n", idx, esc(option_parameter_description)

                printf "bu_script_option_docs[%d]=\"", idx, line
                state = pre_documentation
                next
            }

            state = post_documentation
        }
    }

    state == in_documentation {
        if (debug_print) {
            printf "# 4: %s\n", NR
        }
        if ( $0 ~ /^[[:space:]]*# ?.*/ ) {
            sub( /^[[:space:]]*# ?/, "", line )
            print esc(line)
        } else {
            state = post_documentation
            printf "\"\n"
        }
    }

    state == post_documentation && /[[:space:]]*case .* in[[:space:]]*/ {
        ++case_count;
        if (debug_print) {
            printf "# 5: %s\n", NR
        }
    }

    state == post_documentation && /[[:space:]]*esac[[:space:]]*/ {
        --case_count;
        if (debug_print) {
            printf "# 6: %s\n", NR
        }
        next;
    }

    state == post_documentation && !case_count && /.*;;[[:space:]]*$/ {
        if (debug_print) {
            printf "# 7: %s\n", NR
        }
        state = outside
    }

    '"$end_indicator"' && !case_count { exit 0 }
    '
}


bu_autohelp_parse_case_block_help()
{
    bu_log_trace "parse_case start"
    local function_or_script_path=$1
    local start_indicator=${2:-'case .* in'}
    local end_indicator=$3
    local end_lineno=$4

    start_indicator=/$start_indicator/
    if [[ -z "$end_indicator" ]]
    then
        end_indicator='! is_in_option && /^[[:space:]]*esac[[:space:]]*/'
    else
        end_indicator=/$end_indicator/
    fi

    cat <<EOF
local -a bu_script_options=() bu_script_option_synopsis=() bu_script_option_docs=() bu_script_option_glob=()
EOF

    local start_row=0
    if [[ -n "$end_lineno" ]]
    then
        bu_log_trace "parse_case before awk1 (find start_row)"
        start_row=$(
            if bu_symbol_is_function "$function_or_script_path"
            then
                declare -f "$function_or_script_path"
            else
                cat "$function_or_script_path"
            fi |\
            awk '
            BEGIN {
                start_row = 0
                case_count = 0
            }
            '"$start_indicator"' {
                ++case_count;
                # Ignore nested cases
                if (case_count == 1) {
                    start_row = NR
                }
            }
            '"$end_indicator"' {
                --case_count;
            }
            NR == '"$end_lineno"' {
                print start_row
                exit 0
            }
            '
        )
        bu_log_trace "parse_case after awk1"
    fi

    # bu_log_debug "end_lineno[$end_lineno] start_row[$start_row]"

    bu_log_trace "parse_case before awk2 (extract options)"
    if bu_symbol_is_function "$function_or_script_path"
    then
        declare -f "$function_or_script_path"
    else
        cat "$function_or_script_path"
    fi |\
    awk '
    # Escape prose for safe embedding in bash double-quoted assignments.
    # Deliberately NOT escaping $: ${VAR} and $(cmd) remain live so docs
    # can interpolate colors/paths and opt into dynamic content — unlike
    # backticks, $(...) has no innocent prose reading.
    function esc(s) {
        gsub(/\\/, "\\\\", s)
        gsub(/"/, "\\\"", s)
        gsub(/`/, "\\`", s)
        return s
    }
    NR < '"$start_row"' { next }
    '"$start_indicator"' {
        if (!is_start) {
            is_start = 1
            idx = -1
            outside = 0
            in_alternatives = 1
            pre_documentation = 2
            in_documentation = 3
            post_documentation = 4
            state = 0
            is_in_option = 0
            is_in_documentation = 0

            case_count = 0
            debug_print = 0
        }
    }
    
    ! is_start { next }

    {
        if (debug_print) {
            printf "# state=%s\n", state 
        } 
    }

    { line = $0 }

    state < pre_documentation && ( \
        ( /^[[:space:]]*'"$__BU_AUTOCOMPLETE_OPTION_REGEX"'\|\\/ && gsub( /\|\\/, "", line ) ) \
    ) {
        if (debug_print) {
            printf "# 1: %s\n", NR
        }
        gsub(/^[[:space:]]*/, "", line)
        if ( state == outside ) {
            idx = idx + 1
            state = in_alternatives
            printf "bu_script_options[%d]=\"%s\n", idx, esc(line)
        } else {
            printf "%s\n", esc(line)
        }
        next
    }


    # Documented positional catch-all: *)# SYNOPSIS (autohelp only, not v2)
    state < pre_documentation && /^[[:space:]]*\*\)#/ {
        if (debug_print) {
            printf "# pos: %s\n", NR
        }
        if ( state == outside ) {
            idx = idx + 1
            printf "bu_script_options[%d]=\"*\"\n", idx

            option_parameter_description = $0
            if (! sub(/.*\) *# */, "", option_parameter_description)) {
                option_parameter_description = ""
            }
            printf "bu_script_option_synopsis[%d]=\"%s\"\n", idx, esc(option_parameter_description)

            printf "bu_script_option_docs[%d]=\"", idx, line
            state = pre_documentation
        }
        next
    }
    state < pre_documentation && ( \
        ( /^[[:space:]]*'"$__BU_AUTOCOMPLETE_OPTION_REGEX"'\)/ && gsub( /\).*/, "", line) ) \
    ) {
        if (debug_print) {
            printf "# 2: %s\n", NR
        }
        gsub(/^[[:space:]]*/, "", line)

        if ( state == outside ) {
            idx = idx + 1
            printf "bu_script_options[%d]=\"%s\"\n", idx, esc(line)

            option_parameter_description = $0
            if (! sub(/.*\) *# */, "", option_parameter_description)) {
                option_parameter_description = ""
            }
            printf "bu_script_option_synopsis[%d]=\"%s\"\n", idx, esc(option_parameter_description)
        } else {
            printf "%s\"\n", esc(line)
        }
        printf "bu_script_option_docs[%d]=\"", idx, line
        state = pre_documentation
        next
    }

    { line = $0 }

    state == pre_documentation {
        if (debug_print) {
            printf "# 3: %s\n", NR
        }
        if ( $0 ~ /^[[:space:]]*# ?.*/ ) {
            state = in_documentation
        } else {
            # Close the docs string, then re-check this line against the two
            # option-arm patterns before dropping to post_documentation.
            # Single-line arms (e.g. `alpha) a=true;;`) put the next arm on
            # the line that terminates the previous arm doc scan; this
            # re-check exists so a cleanup does not silently swallow every
            # other single-line arm.
            printf "\"\n"

            if ( /^[[:space:]]*'"$__BU_AUTOCOMPLETE_OPTION_REGEX"'\|\\/ ) {
                if (debug_print) {
                    printf "# 8: %s\n", NR
                }
                # Multi-line alternatives group directly after a single-line
                # arm: open a new options row.
                gsub( /\|\\/, "", line )
                gsub(/^[[:space:]]*/, "", line)
                idx = idx + 1
                state = in_alternatives
                printf "bu_script_options[%d]=\"%s\n", idx, esc(line)
                next
            }

            if ( /^[[:space:]]*'"$__BU_AUTOCOMPLETE_OPTION_REGEX"'\)/ ) {
                if (debug_print) {
                    printf "# 9: %s\n", NR
                }
                # Next single-line arm: emit its option row exactly like the
                # primary arm-close matcher outside branch, and stay in
                # pre_documentation so a chain of consecutive single-line arms
                # is all caught.
                gsub( /\).*/, "", line )
                gsub(/^[[:space:]]*/, "", line)
                idx = idx + 1
                printf "bu_script_options[%d]=\"%s\"\n", idx, esc(line)

                option_parameter_description = $0
                if (! sub(/.*\) *# */, "", option_parameter_description)) {
                    option_parameter_description = ""
                }
                printf "bu_script_option_synopsis[%d]=\"%s\"\n", idx, esc(option_parameter_description)

                printf "bu_script_option_docs[%d]=\"", idx, line
                state = pre_documentation
                next
            }

            state = post_documentation
        }
    }

    state == in_documentation {
        if (debug_print) {
            printf "# 4: %s\n", NR
        }
        if ( $0 ~ /^[[:space:]]*# ?.*/ ) {
            sub( /^[[:space:]]*# ?/, "", line )
            print esc(line)
        } else {
            state = post_documentation
            printf "\"\n"
        }
    }

    # An arm body that passes --glob to its positional DSL takes a pattern
    state == post_documentation && idx >= 0 && /(bu_parse_positional|autocompletion\+?=\()(.*[[:space:]])?--glob([[:space:];)]|$)/ {
        printf "bu_script_option_glob[%d]=1\n", idx
    }

    state == post_documentation && /[[:space:]]*case .* in[[:space:]]*/ {
        ++case_count;
        if (debug_print) {
            printf "# 5: %s\n", NR
        }
    }

    state == post_documentation && /[[:space:]]*esac[[:space:]]*/ {
        --case_count;
        if (debug_print) {
            printf "# 6: %s\n", NR
        }
        next;
    }

    state == post_documentation && !case_count && /.*;;[[:space:]]*$/ {
        if (debug_print) {
            printf "# 7: %s\n", NR
        }
        state = outside
    }

    '"$end_indicator"' && !case_count { exit 0 }
    '
    bu_log_trace "parse_case after awk2"
}

bu_parse_multiselect()
{
    if [[ -n "$error_msg" ]]
    then
        return
    fi

    local -r num_args=$1
    local -r arg1=$2
    if shift 2 && bu_env_is_in_autocomplete && ((num_args > 1)) && [[ -n "$arg1" ]]
    then
        bu_parsed_multiselect_arguments[$arg1]=1
    fi

    if [[ "${__bu_g_is_inject:-}" == true ]]
    then
        autocompletion+=(--options-at "${BASH_SOURCE[1]}" "${BASH_LINENO[0]}" "$@")
    else
        autocompletion=(--options-at "${BASH_SOURCE[1]}" "${BASH_LINENO[0]}" "$@")
    fi
    shift_by=1
    : $((__bu_g_shift_by++))
}

bu_parse_positional()
{
    local -r num_args=$1
    shift
    if (( shift_by >= num_args ))
    then
        return
    fi

    : $((shift_by++)) $((__bu_g_shift_by++))
    if [[ "${__bu_g_is_inject:-}" == true ]]
    then
        autocompletion+=("$@")
    else
        autocompletion=("$@")
    fi
}

bu_validate_positional()
{
    if bu_env_is_in_autocomplete
    then
        return
    fi
    if (($# == 1))
    then
        local -r cur_word=$1
        local -r prev_word=
    else
        local -r cur_word=${!shift_by}
        if ((shift_by))
        then
            local -r prev_idx=$((shift_by - 1))
            local -r prev_word=${!prev_idx}
        else
            local -r prev_word=
        fi
    fi
    # A pattern at a `--glob` parameter is valid even if it matches nothing
    if [[ " ${autocompletion[*]} " == *" --glob "* ]] && bu_glob_has_wildcard "$cur_word"
    then
        return
    fi
    bu_scope_push
    local -r saved_dir=$PWD
    bu_scoped_set +e
    if bu_popd_silent 2>/dev/null
    then
        bu_scope_add_cleanup bu_pushd_silent "$saved_dir"
    fi
    local COMPREPLY=()
    __bu_autocomplete_completion_func_master_helper "${BASH_SOURCE[1]}" "$cur_word" "$prev_word" "${autocompletion[@]}"
    # COMPREPLY is prefix-filtered, so a lone entry is only a completion of
    # cur_word (`a` -> `auto`), not proof that cur_word is valid: always look
    # for cur_word itself. Directory completions carry an appended `/`.
    local -a candidates=("${COMPREPLY[@]}")
    __bu_autocomplete_strip_ansi_arrays candidates
    local candidate
    local is_match=false
    for candidate in "${candidates[@]}"
    do
        if [[ "${candidate%/}" == "${cur_word%/}" ]]
        then
            is_match=true
            break
        fi
    done
    if ! "$is_match"
    then
        is_help=true
        error_msg="[$cur_word] did not match any of the options generated by ${BU_TPUT_UNDERLINE}${autocompletion[*]}${BU_TPUT_NO_UNDERLINE}"
        if ((${#candidates[@]}))
        then
            error_msg+=", possible alternatives: $(echo; printf "%q\n" "${candidates[@]}")"
        fi
    fi
    bu_scope_pop
}

bu_parse_command_context()
{
    BU_RET=()
    local -r start_marker=$1
    if (($# < 2))
    then
        return
    fi

    local -r end_marker=${start_marker:2}--
    autocompletion=(
        :"$end_marker"
        --as-if $BU_CLI_COMMAND_NAME "${start_marker:2}"
    )

    local i
    for (( i = 2; i <= $#; i++ ))
    do
        if [[ "${!i}" = "$end_marker" ]]
        then
            break
        fi
        BU_RET+=("${!i}")
    done
    if [[ "${!i}" = "$end_marker" ]]
    then
        autocompletion=()
    else
        autocompletion+=("${BU_RET[@]}" as-if--)
    fi

    : $(( shift_by += i - 1 )) $(( __bu_g_shift_by += i - 1 ))
}

bu_parse_nested()
{
    local -r nested_impl=$1
    shift
    if (( shift_by >= $# ))
    then
        return
    fi
    shift "$shift_by"
    local nested_args=("$@")
    local saved_shift_by=$shift_by
    shift_by=0
    local __bu_g_shift_by=0
    "$nested_impl" "${nested_args[@]}"
    shift_by=$saved_shift_by
    : $((shift_by += __bu_g_shift_by))
}

bu_parse_nested_multiselect()
{
    local -r nested_impl=$1
    shift
    if (( shift_by >= $# ))
    then
        return
    fi

    local -r last_word=${!shift_by}
    shift "$shift_by"
    local nested_args=("$@")
    autocompletion=(--options-of "$nested_impl")
    if bu_env_is_in_autocomplete
    then
        bu_parsed_multiselect_arguments[$last_word]=1
    fi

    local saved_shift_by=$shift_by
    shift_by=1
    "$nested_impl" "${nested_args[@]}"
    : $((shift_by += saved_shift_by))
}

# Repeatable-subcommand parse, stay-in-multiselect variant.  Identical to
# `bu_parse_nested_multiselect` except it folds the nested shift counter back
# like `bu_parse_nested` (`shift_by = saved_shift_by + __bu_g_shift_by`),
# leaving `shift_by=1` so the outer loop stays at the multiselect position and
# re-enters the same case arm for the next option.  Already-used words are
# still recorded in `bu_parsed_multiselect_arguments` during autocomplete, so
# the remaining options are offered with used ones filtered out.
bu_parse_nested_multiselect_stay()
{
    local -r nested_impl=$1
    shift
    if (( shift_by >= $# ))
    then
        return
    fi

    local -r last_word=${!shift_by}
    shift "$shift_by"
    local nested_args=("$@")
    autocompletion=(--options-of "$nested_impl")
    if bu_env_is_in_autocomplete
    then
        bu_parsed_multiselect_arguments[$last_word]=1
    fi

    local saved_shift_by=$shift_by
    shift_by=1
    local __bu_g_shift_by=0
    "$nested_impl" "${nested_args[@]}"
    shift_by=$saved_shift_by
    : $((shift_by += __bu_g_shift_by))
}

# Compose-mode parse: like `bu_parse_nested` but APPENDS `--options-of <impl>`
# to the accumulated `autocompletion` array instead of replacing it.  Sets an
# inject flag so that `bu_parse_multiselect` and `bu_parse_positional` called
# inside the impl also append rather than reset.  Returns the impl's exit
# status so callers can chain with `||`.
#
# Intended for catch-all arms that want to offer candidates from multiple
# resolver impls:
#
#     *)
#         bu_parse_inject resolver_a "$@" || bu_parse_inject resolver_b "$@"
#         ;;
#
# @arg $1 string Impl function name
# @arg $@ {string} args... Remaining arguments (shifted by `shift_by - 1` before calling impl)
# @set autocompletion Augmented with `--options-of <impl>` plus whatever the
#   impl's own parse calls contribute.
#
# @returns
# - The impl's exit code (0 / 1 / 124).
bu_parse_inject()
{
    local -r inject_impl=$1
    shift

    # Append the impl reference to the existing autocompletion array so
    # the master helper can parse the impl's case block for options.
    autocompletion+=(--options-of "$inject_impl")

    # Save and reset shift state (same pattern as bu_parse_nested).
    local saved_shift_by=$shift_by
    # Use shift_by - 1 so the impl sees the current arg as its first.
    (( saved_shift_by > 0 )) && shift "$((saved_shift_by - 1))"
    local inject_args=("$@")
    shift_by=0
    local __bu_g_shift_by=0

    # Set the inject flag so inner parse calls append.
    local __bu_g_is_inject=true

    "$inject_impl" "${inject_args[@]}"
    local inject_rc=$?

    # Restore the outer loop's shift state. This DIFFERS from
    # `bu_parse_nested` on purpose: nested shifts PAST the current token
    # (`shift "$shift_by"`), so the impl counts only the tokens after it and
    # `shift_by = saved_shift_by + __bu_g_shift_by` is correct. Inject
    # instead RE-PRESENTS the current token (`shift "$((saved_shift_by - 1))"`
    # above), so the impl's own `bu_parse_multiselect`/`bu_parse_positional`
    # calls re-count it in `__bu_g_shift_by`. Adding both counts would
    # double-count the token, which is exactly what the symmetric
    # `shift_by=$saved_shift_by; shift_by += __bu_g_shift_by` restoration
    # here would do — so do NOT "clean up" this asymmetry back to nested's
    # form.
    shift_by=$saved_shift_by
    if (( __bu_g_shift_by > 0 ))
    then
        # The impl consumed at least one token: the re-presented token is
        # already included in __bu_g_shift_by, so drop it from the outer
        # count (guarded for saved_shift_by == 0, where no token was
        # re-presented).
        : $((shift_by += __bu_g_shift_by))
        (( saved_shift_by > 0 )) && : $((shift_by -= 1))
    fi
    # Impl consumed nothing (rejected the token): leave shift_by at the
    # outer value so the outer loop still advances past the token after the
    # whole `||` chain rejects.

    return "$inject_rc"
}

# MARK: Parse errors
bu_parse_error_enum()
{
    local -r unrecognized_option=$1
    is_help=true
    error_msg="Unrecognized option[$unrecognized_option] for function[${FUNCNAME[1]}]"
}

bu_parse_error_argn()
{
    local -r option=$1
    local -r num_args_given=$2
    # shellcheck disable=SC2034
    is_help=true
    error_msg="Expected $shift_by arguments for function[${FUNCNAME[1]}], option[$option], got $num_args_given arguments"
}


# Gets the completion function name for a given command
#
# @arg $1 string Command to get the completion function for
# @set BU_RET
#   - Name of the completion function if exit code = 0
#   - Empty if exit code = 1
#   - The completion spec if exit code = 2
#
# @returns
# - Exit code:
#   - 0 if completion func is found
#   - 1 if no completion found
#   - 2 if non -F completion spec is found
bu_autocomplete_get_completion_func()
{
    local completion_for=$1
    bu_stdout_to_ret complete -p "$completion_for" 2>/dev/null
    if [[ -z "$BU_RET" ]]
    then
        # Trigger lazy loading (bash-completion v2) — only for dedicated completion files,
        # NOT _completion_loader which registers a generic fallback for everything
        { declare -F __load_completion &>/dev/null && __load_completion "$completion_for" </dev/null 2>/dev/null; } || true
        bu_stdout_to_ret complete -p "$completion_for" 2>/dev/null
    fi
    if [[ -z "$BU_RET" ]]
    then
        return 1
    fi
    case "$BU_RET" in
    *' -F '*)
        # Strip everything before (inclusive of) -F
        BU_RET=${BU_RET#* -F }
        # Strip all words after the completion function's name
        BU_RET=${BU_RET%% *}
        ;;
    *)
        BU_RET=${BU_RET% "$completion_for"}
        BU_RET=${BU_RET#complete }
        return 2
    esac
}

# *Description*:
# Populates the `${COMPREPLY[@]}` array with autocompletions for a given command line
#
# *Params*:
# - `...`: All parameters are treated as the command line to get autocompletions for
#
# *Returns*:
# - `${BU_RET_MAP[has_ansi_colors]}`: Whether the command is "ansi aware"
# - `${COMPREPLY[@]}`: List of autocompletions

# *Description*:
# Populate BU_COMPREPLY_METADATA with color-coded file hints:
#   directories  → (empty, already indicated by / suffix + color)
#   symlinks     → "{blue}→ target{reset}  {green}type{reset} ({yellow}size{reset})"
#   regular files → "{green}type{reset} ({yellow}size{reset})"
# Batches a single stat(1) + file(1) call.  Symlink target sizes
# are resolved via stat -L.
#
# *Params*:
# - `$@`: File paths (must be existing paths)
#
# *Returns (appends to)*:
# - `${BU_COMPREPLY_METADATA[@]}`
__bu_file_metadata_append()
{
    (($# == 0)) && return

    # Separate symlinks, directories, regular files
    local -a regs=() links=()
    local f
    for f; do
        if [[ -L "$f" ]]; then links+=("$f")
        else regs+=("$f")
        fi
    done

    # --- Batch stat for sizes ---
    local -A sz_map=()
    if ((${#regs[@]} > 0)); then
        local -a reg_sizes=()
        local line i=0
        while IFS= read -r line; do reg_sizes+=("$line"); done < <(stat -c '%s' -- "${regs[@]}" 2>/dev/null)
        while ((${#reg_sizes[@]} < ${#regs[@]})); do reg_sizes+=(0); done
        for f in "${regs[@]}"; do sz_map["$f"]=${reg_sizes[i]}; i=$((i + 1)); done
    fi
    if ((${#links[@]} > 0)); then
        local -a link_sizes=()
        local line i=0
        while IFS= read -r line; do link_sizes+=("$line"); done < <(stat -L -c '%s' -- "${links[@]}" 2>/dev/null)
        while ((${#link_sizes[@]} < ${#links[@]})); do link_sizes+=(0); done
        for f in "${links[@]}"; do sz_map["$f"]=${link_sizes[i]}; i=$((i + 1)); done
    fi

    # --- Batch file(1) for type tags (regular files, not symlinks) ---
    local -A type_map=()
    if ((${#regs[@]} > 0)); then
        local -a ftypes=()
        local line i=0
        while IFS= read -r line; do ftypes+=("$line"); done < <(file -b -- "${regs[@]}" 2>/dev/null)
        for f in "${regs[@]}"; do type_map["$f"]=${ftypes[i]}; i=$((i + 1)); done
    fi

    # --- Build colored metadata ---
    local g=$BU_TPUT_GREY  gn=$BU_TPUT_GREEN  yl=$BU_TPUT_VSCODE_YELLOW
    local bl=$BU_TPUT_BLUE  rs=$BU_TPUT_RESET
    local sz hint typ tgt short

    for f; do
        if [[ -d "$f" ]]; then
            BU_COMPREPLY_METADATA+=("")
            continue
        fi

        hint=""
        # Symlink target (blue)
        if [[ -L "$f" ]]; then
            tgt=$(readlink "$f" 2>/dev/null)
            hint+="${bl}→ ${tgt}${rs}  "
        fi

        # Type tag (green, from file -b)
        typ=${type_map["$f"]}
        if [[ -n "$typ" ]]; then
            short=$(__bu_file_type_short "$typ")
            [[ -n "$short" ]] && hint+="${gn}${short}${rs} "
        fi

        # Size (yellow inside grey parens)
        sz=${sz_map["$f"]:-0}
        hint+="${g}(${yl}$(__bu_human_size "$sz")${g})${rs}"

        BU_COMPREPLY_METADATA+=("$hint")
    done
}

# *Description*:
# Map file(1) description to a compact type tag (≤ 4 chars).
#
# *Params*:
# - `$1`: Raw file -b output (e.g. "ASCII text", "ELF 64-bit ... executable")
#
# *Returns*:
# - stdout: short type tag, or empty for uninteresting types
__bu_file_type_short()
{
    local desc=$1
    # Chop off comma/colon‑delimited detail
    desc=${desc%%,*}
    desc=${desc%%:*}
    # Strip leading/trailing whitespace
    desc=${desc## }
    desc=${desc%% }

    case "$desc" in
        *"ASCII text"*)                     echo "text" ;;
        *"Unicode text"*|*"UTF-8"*"text"*)  echo "text" ;;
        *"CSV text"*)                        echo "csv"  ;;
        *"JSON"*"data"*)                     echo "json" ;;
        *"YAML"*)                            echo "yaml" ;;
        *"XML"*"document"*|*"XML"*"text"*)   echo "xml"  ;;
        *"HTML"*"document"*|*"HTML"*"text"*) echo "html" ;;
        *"shell script"*|*"Bourne-Again"*)   echo "sh"   ;;
        *"Python"*"script"*)                 echo "py"   ;;
        *"Perl"*"script"*)                   echo "pl"   ;;
        *"Ruby"*"script"*)                   echo "rb"   ;;
        *"Node.js"*"script"*)                echo "js"   ;;
        *"ELF"*"executable"*|*"ELF"*"pie executable"*) echo "exe" ;;
        *"ELF"*"shared object"*)             echo "lib"  ;;
        *"ELF"*)                             echo "elf"  ;;
        *"tar archive"*)                      echo "tar"  ;;
        *"gzip compressed"*)                  echo "gz"   ;;
        *"bzip2 compressed"*)                 echo "bz2"  ;;
        *"Zip archive"*)                      echo "zip"  ;;
        *"7-zip archive"*)                    echo "7z"   ;;
        *"archive"*|*"ar archive"*)          echo "ar"   ;;
        *"PNG image"*)                        echo "png"  ;;
        *"JPEG image"*)                       echo "jpg"  ;;
        *"GIF image"*)                        echo "gif"  ;;
        *"SVG"*)                              echo "svg"  ;;
        *"PDF document"*)                     echo "pdf"  ;;
        *"directory"*)                        echo ""     ;;
        *"symbolic link"*)                    echo ""     ;;
        *"empty"*)                            echo "0B"   ;;
        *"very short file"*)                  echo "tiny" ;;
        *"C source"*)                         echo "c"    ;;
        *"C++ source"*)                       echo "c++"  ;;
        *"makefile"*|*"Makefile"*)            echo "mk"   ;;
        *"data"*)                             echo "bin"  ;;
        *)                                    echo ""     ;;
    esac
}

__bu_human_size()
{
    # Convert bytes to human-readable: 0B, 12K, 4.2M, 1.3G
    local b=$1 s u
    if ((b < 0)); then b=0; fi
    if ((b < 1024)); then
        printf '%sB' "$b"
    elif ((b < 1048576)); then
        awk -v n="$b" 'BEGIN { printf "%.1fK", n / 1024 }'
    elif ((b < 1073741824)); then
        awk -v n="$b" 'BEGIN { printf "%.1fM", n / 1048576 }'
    else
        awk -v n="$b" 'BEGIN { printf "%.1fG", n / 1073741824 }'
    fi
}

# *Description*:
# Clean up COMPREPLY entries from external completion functions.
# Handles two patterns:
#   1. "word (description)" — extracts description to BU_COMPREPLY_METADATA
#   2. Column-padded entries — rtrims trailing whitespace from every entry.
#
# Pattern 2 is needed because some completion functions (notably docker's
# __docker_format_comp_descriptions) pad names to the longest entry's width
# with trailing spaces so that bash's built-in compgen -W display renders
# aligned columns.  Those spaces are display-only and must be stripped
# before the completion text reaches the command line.
#
# *Globals*:
# - COMPREPLY: modified in-place
# - BU_COMPREPLY_METADATA: appended with extracted descriptions (grey)
__bu_extract_inline_descriptions()
{
    local _i _entry _word _desc
    local _grey="${BU_TPUT_GREY:-[90m}"
    for ((_i = 0; _i < ${#COMPREPLY[@]}; _i++))
    do
        _entry=${COMPREPLY[_i]}
        if [[ "$_entry" == *'  ('* ]]
        then
            _word="${_entry%%  (*}"
            _desc="${_entry#*  (}"
            _desc="${_desc%)}"
            COMPREPLY[_i]="${_word%"${_word##*[! ]}"}"
            BU_COMPREPLY_METADATA[_i]="$_grey${_desc}${BU_TPUT_RESET:-[0m}"
        else
            COMPREPLY[_i]="${_entry%"${_entry##*[! ]}"}"
        fi
    done
}

# *Description*:
# Expand a shell alias in command position, so that `ls` aliased to
# `gls --color=auto` completes like `gls --color=auto`.
#
# *Params*:
# - `...`: Command line words
#
# *Returns*:
# - `${BU_RET[@]}`: Command line words with the alias expanded
#
# *Notes*:
# - Only aliases made of plain words are expanded. Anything with quotes,
#   expansions, redirections or control operators is left alone rather than
#   mis-split, as are aliases starting with a variable assignment.
# - Alias chains are followed until the first word is not an alias, or is an
#   alias for itself (`alias ls='ls -G'`), which is where bash stops too.
__bu_autocomplete_expand_alias()
{
    BU_RET=("$@")
    local -A seen=()
    local alias_value
    local -a alias_words
    while [[ -n "${BU_RET[0]}" \
        && -n "${BASH_ALIASES[${BU_RET[0]}]+set}" \
        && -z "${seen[${BU_RET[0]}]+set}" ]]
    do
        seen[${BU_RET[0]}]=1
        alias_value=${BASH_ALIASES[${BU_RET[0]}]}
        if [[ "$alias_value" == *[\;\|\&\<\>\(\)\$\`\'\"\\]* ]]
        then
            break
        fi
        read -r -a alias_words <<<"$alias_value"
        if ((${#alias_words[@]} == 0)) \
            || [[ "${alias_words[0]}" == "${BU_RET[0]}" || "${alias_words[0]}" == *=* ]]
        then
            break
        fi
        BU_RET=("${alias_words[@]}" "${BU_RET[@]:1}")
    done
}

bu_autocomplete_get_autocompletions()
{
    local BU_AUTOCOMPLETE_ACCEPT_ANSI_COLORS=false
    case "$1" in
    --accept-ansi-colors)
        BU_AUTOCOMPLETE_ACCEPT_ANSI_COLORS=true
        shift
        ;;
    esac

    if (($# <= 1))
    then
        bu_compgen -A command "$1"
        # Technically we should have a separate field, e.g accept metadata
        if "$BU_AUTOCOMPLETE_ACCEPT_ANSI_COLORS" && ((${#COMPREPLY[@]} < 1000))
        then
            mapfile -t BU_COMPREPLY_METADATA < <(type -t "${COMPREPLY[@]}")
            BU_COMPREPLY_METADATA=("${BU_COMPREPLY_METADATA[@]/#/${BU_TPUT_GREY}}")
            BU_COMPREPLY_METADATA=("${BU_COMPREPLY_METADATA[@]/%/${BU_TPUT_RESET}}")
        fi
        return
    fi

    # Complete an alias as what it runs. The cursor word stays last, so
    # COMPREPLY still applies to what the user typed.
    __bu_autocomplete_expand_alias "$@"
    set -- "${BU_RET[@]}"

    local has_ansi_colors=false
    # Declared before the fallback arms below: they index the cursor word via
    # ${command_line[-1]} and would otherwise trigger a bad-array-subscript.
    local command_line=("$@")

    bu_autocomplete_get_completion_func "$1"
    case "$?" in
    0)
        # bash-completion's generic handlers get options by parsing GNU-style
        # `--help`, which macOS's BSD tools lack (`ls -<Tab>` offered only
        # `--help --color=`). The Fig specs are written against macOS, so
        # prefer them there.
        local resolved_completion_func=$BU_RET
        if [[ "$BU_ENV_IS_MACOS" == true ]] \
            && [[ " _comp_complete_longopt _longopt _comp_complete_minimal _minimal " == *" $resolved_completion_func "* ]] \
            && __bu_autocomplete_fig_completion_func "$1" "${command_line[-1]}" ""
        then
            has_ansi_colors=false
            BU_RET_MAP=([has_ansi_colors]=$has_ansi_colors)
            return 0
        fi
        BU_RET=$resolved_completion_func
        ;;
    1)
        # Try Fig spec first, then fall back to default completion
        if __bu_autocomplete_fig_completion_func "$1" "${command_line[-1]}" ""
        then
            # Fig handled it — skip the completion-func call below
            has_ansi_colors=false
            BU_RET_MAP=([has_ansi_colors]=$has_ansi_colors)
            return 0
        fi
        __bu_autocomplete_completion_func_default "$1"
        if ! bu_autocomplete_get_completion_func "$1"
        then
            if ! __bu_autocomplete_bash_completion_is_loaded
            then
                __bu_autocomplete_bash_completion_hint
                bu_log_err "No completions for $1: $BU_RET"
            else
                bu_log_err "Failed to get completion func for $1"
            fi
            return 1
        fi
        ;;
    2)
        # shellcheck disable=SC2086
        bu_compgen $BU_RET -- "${command_line[-1]}"
        return 0
        ;;
    esac

    local completion_func=$BU_RET

    local COMP_LINE=${command_line[*]}
    local COMP_POINT=${#COMP_LINE}
    local COMP_CWORD=$(( $# - 1 ))
    local COMP_WORDS=( "${command_line[@]}" )
    local COMP_WORDBREAKS=$' \t\n"\'><=;|&(:'
    local completion_command=${command_line[0]}
    local cur_word=${command_line[-1]}
    local prev_word=
    (( $# >= 2 )) && prev_word=${command_line[-2]}
    COMPREPLY=()
    BU_COMPREPLY_METADATA=()
    local tries
    bu_log_debug \
        "completion_func[$completion_func]" "completion_command[$completion_command]" "cur_word[$cur_word]" "prev_word[$prev_word]" \
        "COMP_POINT[$COMP_POINT] COMP_CWORD[$COMP_CWORD]"
    BU_RET_MAP=()
    "$completion_func" "$completion_command" "$cur_word" "$prev_word" &>/dev/null
    local ret=$?
    has_ansi_colors=${BU_RET_MAP[has_ansi_colors]:-false}
    for (( tries = 3; ret == 124 && tries > 0; tries-- ))
    do
        if ! bu_autocomplete_get_completion_func "$1"
        then
            bu_log_err "Failed to get completion func for $1"
            return 1
        fi
        completion_func=$BU_RET

        "$completion_func" "$completion_command" "$cur_word" "$prev_word" &>/dev/null
        ret=$?
        has_ansi_colors=${BU_RET_MAP[has_ansi_colors]:-false}
    done
    BU_RET_MAP=([has_ansi_colors]=$has_ansi_colors)

    if ((${#COMPREPLY[@]} == 0))
    then
        # Taken from the _variables function from /usr/share/bash-completion/bash_completion
        # Extended to handle prefixes (e.g. inside double quotes: "$HO or "2020-11-$HO)
        if [[ "$cur_word" =~ ^([^$]*)(\$(\{[!#]?)?)([A-Za-z0-9_]*)$ ]]
        then
            local _prefix="${BASH_REMATCH[1]}"
            local _dollar="${BASH_REMATCH[2]}"
            local _brace="${BASH_REMATCH[3]}"
            local _name="${BASH_REMATCH[4]}"
            if [[ -n "$_brace" ]]
            then
                local arrs vars
                vars=( $(compgen -A variable -P "${_prefix}${_dollar}" -S '}' -- "$_name") )
                arrs=( $(compgen -A arrayvar -P "${_prefix}${_dollar}" -S '[' -- "$_name") )
                if ((${#vars[@]} == 1 && ${#arrs[@]} != 0))
                then
                    compopt -o nospace &>/dev/null
                    COMPREPLY+=("${arrs[@]}")
                else
                    COMPREPLY+=("${vars[@]}")
                fi
            else
                COMPREPLY+=( $(compgen -A variable -P "${_prefix}\$" -- "$_name") )
            fi
        else
            if [[ "$cur_word" =~ ^(\$\{[#!]?)([A-Za-z0-9_]*)\[([^]]*)$ ]]
            then
                local IFS=$'\n'
                COMPREPLY+=($(compgen -W '$(printf %s\\n "${!'${BASH_REMATCH[2]}'[@]}")' -P "${BASH_REMATCH[1]}${BASH_REMATCH[2]}[" -S ']}' -- "${BASH_REMATCH[3]}"))
                if [[ ${BASH_REMATCH[3]} == [@*] ]]; then
                    COMPREPLY+=("${BASH_REMATCH[1]}${BASH_REMATCH[2]}[${BASH_REMATCH[3]}]}")
                fi
                # No __ltrim_colon_completions here for simplicity
            else
                if [[ $cur =~ ^\$\{[#!]?[A-Za-z0-9_]*\[.*\]$ ]]
                then
                    COMPREPLY+=("$cur}")
                    # No __ltrim_colon_completions here for simplicity
                    return 0
                fi
            fi
        fi
    fi

    # Extract inline descriptions from external command completions.
    # Some completion functions embed descriptions as "word (description)".
    # Move the description to BU_COMPREPLY_METADATA so it isn't inserted.
    __bu_extract_inline_descriptions

    # File metadata: if completions are existing files/dirs, add hints
    if ((${#COMPREPLY[@]} > 0)) && [[ -e "${COMPREPLY[0]}" && -e "${COMPREPLY[-1]}" ]]; then
        if ((${#COMPREPLY[@]} < 2000)); then
            # Add trailing slashes to directories
            local _fm_i
            for (( _fm_i = 0; _fm_i < ${#COMPREPLY[@]}; _fm_i++ )); do
                if [[ -d "${COMPREPLY[_fm_i]}" && "${COMPREPLY[_fm_i]: -1}" != / ]]; then
                    COMPREPLY[_fm_i]+=/
                fi
            done
            if (( ${#BU_COMPREPLY_METADATA[@]} == 0 )); then
                __bu_file_metadata_append "${COMPREPLY[@]}"
            fi
        fi
    fi

    return "$ret"
}

# Adds autocompletions to the current `${COMPREPLY[@]}` array
#
# @arg $@ {string} args... All parameters are passed to `bu_autocomplete_get_autocompletions`
# @set COMPREPLY[@] Original contents plus new autocompletions
bu_autocomplete_add_autocompletions()
{
    local saved_compreply=("${COMPREPLY[@]}")
    bu_autocomplete_get_autocompletions "$@"
    COMPREPLY+=("${saved_compreply[@]}")
}

# Prints autocompletions to stdout
#
# @arg $@ {string} args... All parameters are passed to `bu_autocomplete_get_autocompletions`
# @stdout List of autocompletions, one per line
bu_autocomplete_print_autocompletions()
{
    bu_autocomplete_get_autocompletions "$@"
    printf "%s\n" "${COMPREPLY[@]}"
}

# Bash 5.3 added compgen -V to store matches directly in an array.
# Declare globally because this file can be sourced through a function.
declare -g __BU_COMPGEN_HAS_TARGET=false
if (( BASH_VERSINFO[0] > 5 || (BASH_VERSINFO[0] == 5 && BASH_VERSINFO[1] >= 3) ))
then
    declare -g __BU_COMPGEN_HAS_TARGET=true
fi

# Wrapper around `compgen` that stores matches in `${COMPREPLY[@]}`
#
# @arg $@ {string} args... All parameters are passed to `compgen`
# @set COMPREPLY[@] Output of `compgen`
bu_compgen()
{
    if "$__BU_COMPGEN_HAS_TARGET"
    then
        COMPREPLY=()
        compgen -V COMPREPLY "$@"
    else
        bu_stdout_to_ret --lines -o COMPREPLY compgen "$@"
    fi
}



__bu_autocomplete_compreply_append_find_files()
{
    local base=$1
    local type=$2
    shift 2
    local find_patterns=("$@")
    local pattern
    local candidates=()
    local absolute_base
    if [[ "${base:0:1}" != / ]]
    then
        absolute_base=$(realpath --canonicalize-missing "$__BU_AUTOCOMPLETE_WORKING_DIRECTORY"/"$base"/)
    else
        absolute_base=$base
    fi

    if [[ ! -d "$absolute_base" ]]
    then
        return 0
    fi

    case "$type" in
    directory)
        for pattern in "${find_patterns[@]}"
        do
            candidates+=($(find -L "$absolute_base/" -path "$absolute_base/$pattern/[[:alnum:]_-]*" -prune -o -type d -path "$absolute_base/$pattern" -printf '%P' 2>/dev/null))
        done
        ;;
    file)
        for pattern in "${find_patterns[@]}"
        do
            candidates+=($(find -L "$absolute_base" -type f -path "*/$pattern" -printf '%P' 2>/dev/null))
        done
        ;;
    esac

    COMPREPLY+=("${candidates[@]}")
}

# MARK: Completion

# Autocomplete worked successfully
BU_AUTOCOMPLETE_EXIT_CODE_SUCCESS=0
# Autocomplete failed
BU_AUTOCOMPLETE_EXIT_CODE_FAIL=1
# Autocomplete should be retried without moving on to the next word
BU_AUTOCOMPLETE_EXIT_CODE_RETRY=124

# *Returns*
# - `${COMPREPLY[@]}`: An array of completions that doesn't necessarily match on cur_word prefix.

# Map raw option synopsis to a compact, color-coded tag.
#   _FLAG         → {green}flag{reset}
#   *_FILTER      → {blue}shortname{reset}  (enum positional)
#   anything else → {yellow}shortname{reset}  (free string positional)
__bu_synopsis_color()
{
    local raw=$1
    local short tag_color

    case "$raw" in
        _FLAG)
            short=flag
            tag_color=$BU_TPUT_GREEN
            ;;
        *_FILTER)
            short=${raw%_FILTER}
            short=${short,,}
            tag_color=$BU_TPUT_BLUE
            ;;
        *)
            short=${raw,,}
            short=${short#script_}
            short=${short#command_}
            tag_color=$BU_TPUT_VSCODE_YELLOW
            ;;
    esac

    printf '%s%s%s' "$tag_color" "$short" "$BU_TPUT_RESET"
}

# Normalize an option token for alias comparison: strip leading `-`/`+`
# characters and lowercase the remainder.
# `--select`, `select` and `SELECT` all normalize to `select`.
#
# @arg $1 string Name of the output variable (nameref)
# @arg $2 string Option token to normalize
#
# @returns
# - `$$1`: Normalized token
__bu_autocomplete_normalize_option()
{
    local -n __bu_autocomplete_normalize_option_out=$1
    local __bu_autocomplete_normalize_option_t=$2
    while [[ "$__bu_autocomplete_normalize_option_t" == [-+]* ]]
    do
        __bu_autocomplete_normalize_option_t=${__bu_autocomplete_normalize_option_t:1}
    done
    __bu_autocomplete_normalize_option_out=${__bu_autocomplete_normalize_option_t,,}
}

# *Description*:
# Remove the quoting from a word being completed, as `compgen` does: quotes go,
# closed or still open, anywhere in the word, and a backslash gives the
# character after it (`\\` is one backslash), except between single quotes.
#
# *Params*:
# - `$1`: Word being completed, as typed
#
# *Returns*:
# - `$BU_RET`: The word without its quoting
__bu_autocomplete_dequote_word()
{
    local -r word=$1
    local prefix=
    local quote=
    local char
    local i
    for ((i = 0; i < ${#word}; i++))
    do
        char=${word:i:1}
        if [[ "$char" == \\ && "$quote" != \' ]]
        then
            i=$((i + 1))
            prefix+=${word:i:1}
        elif [[ -n "$quote" && "$char" == "$quote" ]]
        then
            quote=
        elif [[ -z "$quote" && "$char" == [\'\"] ]]
        then
            quote=$char
        else
            prefix+=$char
        fi
    done
    BU_RET=$prefix
}

# *Description*:
# Keep the words of `COMPREPLY` that start with a prefix, in order, each with
# its `BU_COMPREPLY_METADATA` entry. Like `compgen -W`, an entry holding
# several words (spaces or tabs) contributes each of them, but nothing is
# expanded: `$HOME` and `a*b` stay as they are.
#
# *Params*:
# - `$1`: Word being completed, as typed. It is dequoted first
#   (`__bu_autocomplete_dequote_word`). An empty prefix matches every word.
#
# *Returns*:
# - `${COMPREPLY[@]}`: Matching words
# - `${BU_COMPREPLY_METADATA[@]}`: Metadata of the matching words that have
#   any. Metadata covers the first entries only (option docs, with a
#   completer's candidates after them), so this can be shorter than `COMPREPLY`
#
# *Notes*:
# - Entries and metadata must not contain newlines or `\x1f`.
# - Tens of thousands of candidates are normal here, and one bash statement per
#   candidate costs seconds: match in awk, rebuild with whole-array expansions.
__bu_autocomplete_filter_prefix()
{
    local prefix=
    local -r sep=$'\x1f'
    local -a indices=()
    local -a lines=()
    local -a pairs=()
    local -a head=()
    local head_count=0
    local tail_count
    local head_kept
    local is_whole_tail

    __bu_autocomplete_dequote_word "$1"
    prefix=$BU_RET

    if ((${#BU_COMPREPLY_METADATA[@]}))
    then
        indices=("${!BU_COMPREPLY_METADATA[@]}")
        head_count=$((indices[-1] + 1))
        if ((head_count != ${#BU_COMPREPLY_METADATA[@]}))
        then
            # Sparse (__bu_column_attach_hints sets single entries): fill the
            # holes with empty entries so that it lines up with COMPREPLY
            mapfile -t BU_COMPREPLY_METADATA < <(
                LC_ALL=C paste -d "$sep" \
                    <(printf '%s\n' "${indices[@]}") \
                    <(printf '%s\n' "${BU_COMPREPLY_METADATA[@]}") \
                | LC_ALL=C awk '{
                    at = index($0, "\037")
                    for (i = substr($0, 1, at - 1) + 0; row < i; row++) print ""
                    print substr($0, at + 1)
                    row++
                }'
            )
        fi
        if ((head_count > ${#COMPREPLY[@]}))
        then
            head_count=${#COMPREPLY[@]}
        fi
    fi
    tail_count=$((${#COMPREPLY[@]} - head_count))

    # Input: head_count lines `entry \x1f metadata`, then the other entries.
    # Output: a line `HEAD_KEPT IS_WHOLE_TAIL`, the head words kept, each with
    # its metadata, then the tail words kept, unless that is the whole tail.
    # LC_ALL=C: BSD awk aborts on bytes that are invalid in the locale.
    mapfile -t lines < <(
        {
            if ((head_count))
            then
                LC_ALL=C paste -d "$sep" \
                    <(printf '%s\n' "${COMPREPLY[@]:0:head_count}") \
                    <(printf '%s\n' "${BU_COMPREPLY_METADATA[@]:0:head_count}")
            fi
            if ((tail_count))
            then
                printf '%s\n' "${COMPREPLY[@]:head_count}"
            fi
        } | __BU_FILTER_PREFIX=$prefix LC_ALL=C awk \
            -v head_count="$head_count" -v tail_count="$tail_count" '
            # index(s, "") is 0, so an empty prefix needs its own test
            function is_match(word) {
                return prefix == "" || index(word, prefix) == 1
            }
            BEGIN {
                # Not -v, which interprets backslash escapes
                prefix = ENVIRON["__BU_FILTER_PREFIX"]
                is_whole_tail = 1
            }
            NR <= head_count {
                at = index($0, "\037")
                metadata = substr($0, at)
                word_count = split(substr($0, 1, at - 1), words)
                for (i = 1; i <= word_count; i++)
                    if (is_match(words[i])) head[++head_kept] = words[i] metadata
                next
            }
            {
                # Surrounding blanks count as splitting too
                if (NF != 1 || length($1) != length($0)) is_whole_tail = 0
                for (i = 1; i <= NF; i++) {
                    if (is_match($i)) tail[++tail_kept] = $i
                    else is_whole_tail = 0
                }
            }
            END {
                if (NR - head_count != tail_count) is_whole_tail = 0
                print head_kept + 0, is_whole_tail
                for (i = 1; i <= head_kept; i++) print head[i]
                if (!is_whole_tail)
                    for (i = 1; i <= tail_kept; i++) print tail[i]
            }'
    )
    head_kept=${lines[0]% *}
    is_whole_tail=${lines[0]#* }

    pairs=("${lines[@]:1:head_kept}")
    head=("${pairs[@]%%"$sep"*}")
    if ((is_whole_tail))
    then
        # One slice, much cheaper than reading the entries back
        COMPREPLY=("${head[@]}" "${COMPREPLY[@]:head_count}")
    else
        COMPREPLY=("${head[@]}" "${lines[@]:1+head_kept}")
    fi
    BU_COMPREPLY_METADATA=("${pairs[@]#*"$sep"}")
    if ((${#pairs[@]} && !${#BU_COMPREPLY_METADATA[@]}))
    then
        # Before Bash 5, a single element that becomes empty is dropped
        BU_COMPREPLY_METADATA=("")
    fi
    return 0
}

__bu_autocomplete_completion_func_master_helper()
{
    local completion_command_path=$1
    local cur_word=$2
    local prev_word=$3
    shift 3
    local args=("$@")
    local i=0
    local offset
    local shift_by
    local terminator
    local should_restore_cwd=false
    local original_cwd=$PWD
    local script_path
    local script_lineno
    local option
    local -a sub_args
    local -a stdout
    local generator_cur_word=$cur_word
    local glob_pattern=
    local glob_raw_word=
    local glob_is_exposed=false
    local has_ansi_colors=false
    local -r accept_ansi_colors=${BU_AUTOCOMPLETE_ACCEPT_ANSI_COLORS:-false}
    local current_ansi_color=
    local reset_ansi_color=
    local BU_RET
    local exit_code=$BU_AUTOCOMPLETE_EXIT_CODE_SUCCESS
    # A `--glob` parameter whose word is a pattern: the generators list every
    # candidate (as for an empty word), and the end of this function shows
    # what the pattern matches instead of offering completions.
    if [[ " ${args[*]} " == *" --glob "* ]]
    then
        glob_raw_word=${COMP_WORDS[${COMP_CWORD:-0}]:-$cur_word}
        __bu_autocomplete_glob_word "$glob_raw_word"
        if [[ "${BU_RET[0]}" != "$cur_word" ]]
        then
            # Raw word and cursor word disagree (cursor inside the word):
            # judge the cursor word alone
            glob_raw_word=$cur_word
            __bu_autocomplete_glob_word "$glob_raw_word"
        fi
        if bu_glob_has_wildcard "${BU_RET[0]}"
        then
            glob_pattern=${BU_RET[0]}
            glob_is_exposed=${BU_RET[1]}
            generator_cur_word=
        fi
    fi
    local -a opt_cur_word=("$generator_cur_word")
    while ((i<${#args[@]}))
    do
        shift_by=1
        case "${args[i]}" in
        :*)
            # Explicit literal, syntax inspired by Ruby symbols
            COMPREPLY+=("${current_ansi_color}${args[i]:1}${reset_ansi_color}")
            ;;
        --hint)
            bu_autocomplete_hint=${args[i+1]}
            shift_by=2
            ;;
        -a|--ansi)
            if "$accept_ansi_colors"
            then
                has_ansi_colors=true
                current_ansi_color=${args[i+1]}
                reset_ansi_color=$BU_TPUT_RESET
            fi
            shift_by=2
            ;;
        +a|--no-ansi)
            current_ansi_color=
            reset_ansi_color=
            ;;
        -c|--append-cur-word)
            opt_cur_word=("$generator_cur_word")
            ;;
        --glob)
            # Marker only, handled before the loop
            ;;
        +c|--no-append-cur-word)
            opt_cur_word=()
            ;;
        --options-of|--options-at)
            script_path=${args[i+1]}
            case "${args[i]}" in
            --options-of) 
                script_lineno= 
                shift_by=2
                ;;
            --options-at) 
                script_lineno=${args[i+2]}
                shift_by=3
                ;;
            esac
            # bu_print_var bu_parsed_multiselect_arguments >/dev/tty
            local -a bu_script_options bu_script_option_synopsis bu_script_option_docs
            eval "$(bu_autocomplete_parse_case_block_options_v2 "$script_path" "" "" "$script_lineno")"

            for ((_opt_row=0; _opt_row<${#bu_script_options[@]}; _opt_row++))
            do
                # Translate newlines (from multi-line `opt1|\ … optN)` groups)
                # to pipes, then split. Also handle `declare -f` pretty-print
                # (a | b | c) by trimming whitespace and dropping empties.
                local _entry=${bu_script_options[_opt_row]//$'\n'/|}
                bu_str_split '|' "$_entry"
                local -a line_options=()
                local _opt
                for _opt in "${BU_RET[@]}"; do
                    while [[ "$_opt" == ' '* || "$_opt" == *' ' ]]; do
                        _opt=${_opt# }
                        _opt=${_opt% }
                    done
                    [[ -n "$_opt" ]] && line_options+=("$_opt")
                done
                # Update BU_RET so the non-alias code path below also
                # gets the cleaned tokens (avoids spaces breaking the
                # word splitting of the prefix filter at the end).
                BU_RET=("${line_options[@]}")

                # Alias heuristic: alternatives equal modulo leading -/+ and
                # case (--select, select, SELECT) are the same option. Show a
                # single row, and exclude it once any form has been used.
                # Options that merely share a handler but differ after
                # normalization (--json, --yaml) are NOT merged.
                local is_alias_group=false
                if ((${#line_options[@]} > 1))
                then
                    local norm_base normalized_option
                    __bu_autocomplete_normalize_option norm_base "${line_options[0]}"
                    is_alias_group=true
                    for option in "${line_options[@]:1}"
                    do
                        __bu_autocomplete_normalize_option normalized_option "$option"
                        if [[ "$normalized_option" != "$norm_base" ]]
                        then
                            is_alias_group=false
                            break
                        fi
                    done
                fi

                if "$is_alias_group"
                then
                    local is_alias_used=false
                    for option in "${line_options[@]}"
                    do
                        if [[ "${bu_parsed_multiselect_arguments[$option]}" = 1 ]]
                        then
                            is_alias_used=true
                            break
                        fi
                    done
                    "$is_alias_used" && continue

                    # Prefer the first form, unless the user has typed the
                    # prefix of another form (keeps the row alive through the
                    # prefix filter downstream)
                    local display_option=${line_options[0]}
                    for option in "${line_options[@]:1}"
                    do
                        if [[ -n "$cur_word" && "$option" == "$cur_word"* && "$display_option" != "$cur_word"* ]]
                        then
                            display_option=$option
                            break
                        fi
                    done

                    COMPREPLY+=("${current_ansi_color}${display_option}${reset_ansi_color}")
                    local _syn=${bu_script_option_synopsis[_opt_row]}
                    local _desc=${bu_script_option_docs[_opt_row]}
                    _desc=${_desc%"${_desc##*[![:space:]]}"} # rtrim: extracted docs carry a trailing newline
                    _desc=${_desc//$'\n'/"\n"}
                    _desc=${_desc//$'\t'/}
                    # Short type tag, color-coded: flag=green, enum=blue, str=yellow
                    local _tag=$(__bu_synopsis_color "$_syn")
                    local _aka="aka ${line_options[*]:1}"
                    [[ -n "$_desc" ]] && _aka+=" — "
                    BU_COMPREPLY_METADATA+=("${_tag} ${BU_TPUT_GREY}${_aka}${_desc}${BU_TPUT_RESET}")
                    continue
                fi

                # Some heuristics:
                # If ${BU_RET[@]} is of length 2, and one of them is short-form, and the other is long-form
                # e.g. -d --dir
                # then having either the long-form or the short-form will suffice in ruling out the other.
                if ((${#BU_RET[@]} == 2)) &&
                    [[
                        (
                            (${BU_RET[0]} == [-+][^-]* && ${BU_RET[1]} == --*) ||
                            (${BU_RET[1]} == [-+][^-]* && ${BU_RET[0]} == --*)
                        ) && 
                        (
                            "${bu_parsed_multiselect_arguments[${BU_RET[0]}]}" = 1 ||
                            "${bu_parsed_multiselect_arguments[${BU_RET[1]}]}" = 1
                        )
                    ]]
                then
                    continue
                fi
                # Otherwise, we don't assume that options on the same line mean the same thing
                # In this case, we will only leave out the exact options that have been parsed
                # TODO: Handle the case where an option is allowed to be given more than once.
                for option in "${BU_RET[@]}"; do
                    # TODO: Filtering here
                    case "${bu_parsed_multiselect_arguments[$option]}" in
                    '') 
                        COMPREPLY+=("${current_ansi_color}${option}${reset_ansi_color}")
                        local _syn=${bu_script_option_synopsis[_opt_row]}
                        local _desc=${bu_script_option_docs[_opt_row]}
                        _desc=${_desc%"${_desc##*[![:space:]]}"} # rtrim: extracted docs carry a trailing newline
                        _desc=${_desc//$'\n'/"\n"}
                        _desc=${_desc//$'\t'/}
                        # Short type tag, color-coded: flag=green, enum=blue, str=yellow
                        local _tag=$(__bu_synopsis_color "$_syn")
                        BU_COMPREPLY_METADATA+=("${_tag} ${BU_TPUT_GREY}${_desc}${BU_TPUT_RESET}")
                        ;;
                    1) continue ;;
                    esac
                done
            done
            ;;
        --cwd)
            should_restore_cwd=true
            cd "${args[i+1]}"
            shift_by=2
            ;;
        --sh|--enum|--field-enum|--stdout|--ret|--as-if|--pipeline-fields|--delimited)
            # Generic completion utilities
            terminator=${args[i]#--}--
            for (( offset = 1; i + offset < "${#args[@]}"; offset++ ))
            do
                if [[ "${args[i + offset]}" = "$terminator" ]]
                then
                    break
                fi
            done
            sub_args=("${args[@]:i+1:offset-1}")
            case "${args[i]}" in
            --enum|--field-enum)
                if [[ "${args[i]}" == --field-enum ]]; then
                    __bu_column_attach_hints "${#COMPREPLY[@]}" "${sub_args[@]}"
                fi
                if [[ -n "$current_ansi_color" ]]
                then
                    # TODO: Filtering here
                    sub_args=("${sub_args[@]/#/$current_ansi_color}")
                    sub_args=("${sub_args[@]/%/$reset_ansi_color}")
                fi
                COMPREPLY+=("${sub_args[@]}")
                ;;
            --stdout)
                # shellcheck disable=SC2207
                if [[ -n "$current_ansi_color" ]]
                then
                    # TODO: Filtering here
                    stdout=($("${sub_args[@]}" "${opt_cur_word[@]}"))
                    stdout=("${stdout[@]/#/$current_ansi_color}")
                    stdout=("${stdout[@]/%/$reset_ansi_color}")
                    COMPREPLY+=("${stdout[@]}")
                else
                    COMPREPLY+=($("${sub_args[@]}" "${opt_cur_word[@]}"))
                fi
                ;;
            --ret)
                if "${sub_args[@]}" "${opt_cur_word[@]}"
                then
                    if [[ -n "$current_ansi_color" ]]
                    then
                        # TODO: Filtering here
                        BU_RET=("${BU_RET[@]/#/$current_ansi_color}")
                        BU_RET=("${BU_RET[@]/%/$reset_ansi_color}")
                    fi
                    COMPREPLY+=("${BU_RET[@]}")
                fi
                ;;
            --as-if)
                bu_autocomplete_add_autocompletions "${sub_args[@]}" "${opt_cur_word[@]}"
                ;;
            --pipeline-fields)
                # Shorthand for --ret __bu_out_complete_pipeline_fields [--dot] [--nested] ret--
                # Resolves record fields from the upstream pipeline producer.
                # Optional --dot prefix for jq-style completions (.name, .verb, ...).
                # Optional --nested for tree-aware completion (server.host, server.port).
                # When fields are found, dynamically updates bu_autocomplete_hint to
                # show the available field names. Place --hint BEFORE --pipeline-fields
                # in the DSL array so the dynamic hint can override the static one.
                local _pf_is_dot=false
                local _pf_is_nested=false
                local _pf_arg
                for _pf_arg in "${sub_args[@]}"
                do
                    case "$_pf_arg" in
                    --dot)    _pf_is_dot=true ;;
                    --nested) _pf_is_nested=true ;;
                    esac
                done
                local -a _pf_call_args=()
                "$_pf_is_dot" && _pf_call_args+=(--dot)
                "$_pf_is_nested" && _pf_call_args+=(--nested)
                BU_OUT_COMPLETE_PRODUCER=
                if __bu_out_complete_pipeline_fields "${_pf_call_args[@]}" "${opt_cur_word[@]}"
                then
                    __bu_column_attach_hints "${#COMPREPLY[@]}" "${BU_RET[@]}"
                    if [[ -n "$current_ansi_color" ]]
                    then
                        BU_RET=("${BU_RET[@]/#/$current_ansi_color}")
                        BU_RET=("${BU_RET[@]/%/$reset_ansi_color}")
                    fi
                    COMPREPLY+=("${BU_RET[@]}")
                    # Dynamic hint: show the actual available field names
                    # (overrides any static --hint set earlier in the DSL array)
                    local _pf_hint_prefix="field"
                    "$_pf_is_dot" && _pf_hint_prefix="jq expression"
                    local _pf_field_list="${BU_RET[*]}"
                    bu_autocomplete_hint="$_pf_hint_prefix: ${_pf_field_list// /, }"
                fi
                ;;
            --delimited)
                # Comma-delimited multiselect: completing "name,ve" suggests
                # "name,version" excluding already-selected fields.  Syntax:
                #   --delimited [--delimiter X] opt1 opt2 ... delimited--
                # Options before the sentinel are the allowed tokens; an
                # optional --delimiter overrides the default comma.
                local _dl_delim=,
                local -a _dl_options=()
                local _dl_pending_delim=
                local _dl_arg
                for _dl_arg in "${sub_args[@]}"
                do
                    if [[ -n "$_dl_pending_delim" ]]
                    then
                        _dl_delim=$_dl_arg
                        _dl_pending_delim=
                    elif [[ "$_dl_arg" == --delimiter ]]
                    then
                        _dl_pending_delim=1
                    else
                        _dl_options+=("$_dl_arg")
                    fi
                done
                ((${#_dl_options[@]})) || break

                # Comma-splitting logic: extract prefix and already-used tokens
                local _dl_prefix=
                local -A _dl_used=()
                local _dl_last_seg=${opt_cur_word[0]}
                if [[ "$_dl_last_seg" == *"$_dl_delim"* ]]
                then
                    _dl_prefix=${_dl_last_seg%"$_dl_delim"*}$_dl_delim
                    _dl_last_seg=${_dl_last_seg##*$_dl_delim}
                    local _dl_used_token
                    local _dl_ifs=$IFS
                    IFS=$_dl_delim
                    for _dl_used_token in ${opt_cur_word[0]%"$_dl_delim"*}
                    do
                        [[ -n "$_dl_used_token" ]] && _dl_used[$_dl_used_token]=1
                    done
                    IFS=$_dl_ifs
                fi

                local _dl_opt
                for _dl_opt in "${_dl_options[@]}"
                do
                    [[ -n "${_dl_used[$_dl_opt]:-}" ]] && continue
                    [[ "$_dl_opt" == "$_dl_last_seg"* ]] || continue
                    local _dl_candidate=${_dl_prefix}${_dl_opt}
                    [[ -n "$current_ansi_color" ]] && \
                        _dl_candidate=${current_ansi_color}${_dl_candidate}${reset_ansi_color}
                    COMPREPLY+=("$_dl_candidate")
                done

                # Auto-hint: show available options (overrides static --hint)
                local _dl_hint_list="${_dl_options[*]}"
                bu_autocomplete_hint="${_dl_delim}-separated: ${_dl_hint_list// /, }"
                ;;
            --sh)
                # Exec any arbitrary command
                # Useful for pushd and popd
                "${sub_args[@]}"
                ;;
            esac
            shift_by=$(( 1 + offset ))
            ;;
        *)
            bu_user_defined_autocomplete_lazy "${args[@]:i}"
            case $? in
            "$BU_AUTOCOMPLETE_EXIT_CODE_SUCCESS")
                shift_by=$BU_RET
                ;;
            "$BU_AUTOCOMPLETE_EXIT_CODE_RETRY")
                shift_by=$BU_RET
                exit_code=$BU_AUTOCOMPLETE_EXIT_CODE_RETRY
                ;;
            "$BU_AUTOCOMPLETE_EXIT_CODE_FAIL")
                # If all else fails, treat the arg like a literal
                COMPREPLY+=("${current_ansi_color}${args[i]}${reset_ansi_color}")
                ;;
            esac
            ;;
        esac
        : $(( i += shift_by ))
    done

    if [[ -n "$glob_pattern" ]]
    then
        cd "$original_cwd"
        __bu_autocomplete_glob_hint "$glob_pattern" "$glob_raw_word" "$glob_is_exposed" "$has_ansi_colors"
        BU_RET_MAP=([has_ansi_colors]=false)
        return "$exit_code"
    fi

    if [[ -e "${COMPREPLY[0]}" && -e "${COMPREPLY[-1]}" ]]
    then
        # If we are changing directories, then most likely the list of files are directory dependent,
        # We can also check the value of compopt if there is `-o filenames`
        # like in the fzf completion function but I'm too lazy to add that right now.
        if (( ${#COMPREPLY[@]} < 2000 ))
        then
            for (( i = 0; i < ${#COMPREPLY[@]}; i++ ))
            do
                if [[ -d "${COMPREPLY[i]}" && "${COMPREPLY[i]:${#COMPREPLY[i]}-1}" != / ]]
                then
                    COMPREPLY[i]+=/
                fi
            done
            local dirs_or_files=()
            local non_files=()
            if "$accept_ansi_colors"
            then
                has_ansi_colors=true
                for (( i = 0; i < ${#COMPREPLY[@]}; i++ ))
                do
                    if [[ -e "${COMPREPLY[i]}" ]]
                    then
                        dirs_or_files+=("${COMPREPLY[i]}")
                    else
                        non_files+=("${COMPREPLY[i]}")
                    fi
                done
                # Populate file metadata before ls reorders entries (only if no
                # other metadata was already set by the completion function)
                if (( ${#BU_COMPREPLY_METADATA[@]} == 0 )); then
                    __bu_file_metadata_append "${dirs_or_files[@]}"
                fi
                mapfile -t COMPREPLY < <(ls -d --color -- "${dirs_or_files[@]}")
                COMPREPLY+=("${non_files[@]}")
            else
                if (( ${#BU_COMPREPLY_METADATA[@]} == 0 )); then
                    __bu_file_metadata_append "${COMPREPLY[@]}"
                fi
            fi
        fi
    fi
    # Note that if ansi colors are enabled, we must do the filtering up top individually (if we want to, but this can be a TODO)!
    if ! "$has_ansi_colors"
    then
        local -r had_metadata=${#BU_COMPREPLY_METADATA[@]}
        __bu_autocomplete_filter_prefix "$cur_word"
        if ((had_metadata && ${#COMPREPLY[@]} && !${#BU_COMPREPLY_METADATA[@]}))
        then
            # Only entries without metadata are left. Empty metadata would make
            # bu_autocomplete_get_autocompletions stat and describe every file
            # among them, seconds for a thousand files.
            BU_COMPREPLY_METADATA=("")
        fi
    fi
    cd "$original_cwd"
    BU_RET_MAP=([has_ansi_colors]=$has_ansi_colors)
    return "$exit_code"
}

# Implementation of the master command completion function for sourcing scripts.
# Does not use any of the global COMP_ variables, instead takes all necessary parameters to be more self-contained.
#
# @arg $1 string Completion command path
# @arg $2 string Current word being completed
# @arg $3 string Previous word
# @arg $4 string Current word index
# @arg $5 string Tail being completed
# @arg $@ {string} args... All words in the command line
# @set COMPREPLY[@] List of autocompletions
__bu_autocomplete_completion_func_master_impl()
{
    local completion_command_path=$1
    local cur_word=$2
    local prev_word=$3
    local comp_cword=$4
    local tail=$5
    shift 5
    # The command sourced below runs `set -e` (and its exit handler setup
    # would add -E): `local -` restores the caller's single-letter options
    # when this function returns, so completion never changes the caller's
    # errexit/xtrace/errtrace.
    local -
    set +ex
    # bu_log_tty
    # bu_log_tty "__bu_autocomplete_completion_func_master_impl path[$completion_command_path] cur[$cur_word] prev[$prev_word] cword[$comp_cword] tail[$tail] $(printf "'%s' " "$@")"
    # bu_log_tty
    local comp_words=("$@")
    comp_words[comp_cword]=${comp_words[comp_cword]%$tail}
    local processed_comp_words=(
        "$completion_command_path"
        "${comp_words[@]:1:comp_cword}"
    )
    COMPREPLY=()
    
    local bu_autocomplete_hint=
    local lazy_autocomplete_args=()
    local -A -g bu_parsed_multiselect_arguments=()
    # bu_log_tty reached0
    local exit_code
    # bu_log_tty
    # bu_log_tty "__bu_autocomplete_completion_func_master_impl cword[$comp_cword] $(printf "'%s' " "${comp_words[@]}")"
    # bu_log_tty
    case "${comp_words[comp_cword]}" in
    '>'|'>>'|'<')
        prev_word="${comp_words[comp_cword]}"
        cur_word=
        ;;
    esac
    case "$prev_word" in
    '>'|'>>'|'<')
        bu_autocomplete_initialize_current_completion_options bu
        compopt -o filenames
        compopt -o nospace
        bu_compgen -f -- "$cur_word"
        exit_code=0
        ;;
    *)
        if builtin source "${processed_comp_words[@]}" &>/dev/null
        then
            lazy_autocomplete_args=("${BU_RET[@]}")
        fi
        # bu_log_tty reached3
        # Scripts might set -e, and because we are sourcing them, we unset it
        # (only until this function returns, see `local -` above)
        set +ex
        # bu_log_tty lazy_autocomplete_args="${lazy_autocomplete_args[*]}"
        
        bu_autocomplete_initialize_current_completion_options bu
        __bu_autocomplete_completion_func_master_helper "$completion_command_path" "$cur_word" "$prev_word" "${lazy_autocomplete_args[@]}"
        exit_code=$?
        ;;
    esac

    local is_nospace=false
    local is_filenames=false
    if ((${#command_line[@]} > 1))
    then
        if [[ "${BU_COMPOPT_CURRENT_COMPLETION_OPTIONS[nospace]}" = -o || "${BU_COMPOPT_DYNAMIC_COMPLETION_OPTIONS[nospace]}" = -o ]]
        then
            is_nospace=true
        fi
        if [[ "${BU_COMPOPT_CURRENT_COMPLETION_OPTIONS[filenames]}" = -o || "${BU_COMPOPT_DYNAMIC_COMPLETION_OPTIONS[filenames]}" = -o ]]
        then
            is_filenames=true
        fi
    fi

    # bu_log_tty "COMPREPLY=${COMPREPLY[*]}"
    if [[ -n "$bu_autocomplete_hint" ]]
    then
        compopt -o nosort # Bash 4.4+
        # May be unset in the plain bash completion path (the variable is
        # only set, as a local, by the fzf binding entry point), so default
        # it: a bare "$VAR" here executes an empty command name.
        if ! "${BU_AUTOCOMPLETE_ACCEPT_ANSI_COLORS:-false}"
        then
            if ((!${#COMPREPLY[@]}))
            then
                # regular bash completion
                # https://stackoverflow.com/questions/70538848/simulate-bashs-compreply-response-without-actually-completing-it
                # Add an invisible element
                COMPREPLY=("Hint: $bu_autocomplete_hint" $'\xC2\xA0')
            fi
        else
            # fzf autocomplete case
            BU_COMPREPLY_HINT=$bu_autocomplete_hint
        fi
    fi
    if ((exit_code == BU_AUTOCOMPLETE_EXIT_CODE_RETRY))
    then
        compopt -o nospace
    elif ((${#COMPREPLY} == 1)) && [[ -n "${tail:0:1}" ]] && ! "$is_nospace"
    then
        # When there is (1) only 1 completion suggestion, (2) the cursor is right before a non-space char, (3) No `compopt -o nospace` has been invoked

        # Force add a space because compopt +o nospace doesn't create a space in this case
        COMPREPLY[0]+=' '
    fi
}

__bu_autocomplete_completion_func_cli_resolve_alias()
{
    # shellcheck disable=SC2206
    # Note: NOT readonly — bash 4.4 aborts on re-declaring a readonly
    # array local in a recursive call (alias-of-alias chain)
    local bu_alias_spec=($1)
    shift
    local -r bu_aliased_command=${bu_alias_spec[0]}
    local -r function_or_script_path=${BU_COMMANDS[$bu_aliased_command]}
    if [[ -z "$function_or_script_path" ]]
    then
        return 1
    fi

    local resolved_options=()

    # bu_log_tty "cmdline: $(printf "'%s' " "$@")"

    local arg
    for arg in "${bu_alias_spec[@]:1}"
    do
        case "$arg" in
        '{?}')
            if ((!$#))
            then
                break
            fi
            ;;
        '{}')
            if ((!$#))
            then
                break
            fi
            resolved_options+=("$1")
            shift
            ;;
        '{...}')
            resolved_options+=("$@")
            shift $#
            ;;
        *)
            resolved_options+=("$arg")
            ;;
        esac
        if ((!$#))
        then
            break
        fi
    done

    __bu_cli_command_type "$bu_aliased_command"
    local -r type=$BU_RET
    BU_RET=()
    case "$type" in
    alias)
        __bu_autocomplete_completion_func_cli_resolve_alias "$function_or_script_path" "${resolved_options[@]}"
        ;;
    execute|source|function)
        BU_RET=("$function_or_script_path" "${resolved_options[@]}")
        ;;
    *)
        return 1
        ;;
    esac
}

# Completion function for the master command `bu`
#
# @arg $1 string Completion command (should be `bu`)
# @arg $2 string Current word being completed
# @arg $3 string Previous word
# @set COMPREPLY[@] List of autocompletions
__bu_autocomplete_completion_func_cli()
{
    # Complete deferred command scan on first completion.
    bu_ensure_command_scan

    local -r completion_command=$1
    local -r cur_word=$2
    local -r prev_word=$3

    # Accept the primary CLI name or any registered alias
    if [[ "$completion_command" != "$BU_CLI_COMMAND_NAME" ]]
    then
        local _accepted=false
        local _alias
        for _alias in "${BU_CLI_COMMAND_ALIASES[@]}"; do
            if [[ "$completion_command" == "$_alias" ]]
            then
                _accepted=true
                break
            fi
        done
        "$_accepted" || return 1
    fi
    
    COMPREPLY=()
    if ((COMP_CWORD == 1))
    then
        local _completion_kind=command
        if [[ "$cur_word" == :* ]]
        then
            # Namespace-qualified command syntax: :<ns>:<verb-noun>
            # :<TAB>           → suggest namespaces
            # :ns:<TAB>        → suggest commands in namespace `ns`
            # :ns:get-<TAB>   → suggest commands in namespace `ns` starting with `get-`
            local ns_part=${cur_word#:}
            if [[ "$ns_part" == *:* ]]
            then
                # Namespace specified: complete commands within it
                _completion_kind=scoped-command
                local ns_name=${ns_part%%:*}
                local ns_prefix=":$ns_name:"
                local cmd_prefix=${ns_part#$ns_name:}
                local -a ns_commands=()
                local -A _ns_seen=()
                local cmd
                for cmd in "${!BU_COMMANDS[@]}"
                do
                    if [[ "${BU_COMMAND_PROPERTIES[$cmd,namespace]}" == "$ns_name" ]]
                    then
                        _ns_seen[$cmd]=1
                        ns_commands+=("$cmd")
                    fi
                done
                # Shadowed (collision-parked) commands from the qualified store.
                local _qkey _qbare
                for _qkey in "${!BU_COMMANDS_QUALIFIED[@]}"
                do
                    if [[ "$_qkey" == ":$ns_name:"* ]]
                    then
                        _qbare=${_qkey#*:}
                        _qbare=${_qbare#*:}
                        if [[ -z "${_ns_seen[$_qbare]:-}" ]]
                        then
                            _ns_seen[$_qbare]=1
                            ns_commands+=("$_qbare")
                        fi
                    fi
                done
                if ((${#ns_commands[@]} > 0))
                then
                    local ns_word=":$ns_name:$cmd_prefix"
                    bu_compgen -W "${ns_commands[*]}" -- "$cmd_prefix"
                    local i
                    for (( i = 0; i < ${#COMPREPLY[@]}; i++ ))
                    do
                        COMPREPLY[i]=":$ns_name:${COMPREPLY[i]}"
                    done
                fi
            else
                # No namespace yet: complete namespace names
                _completion_kind=namespace-list
                local -a namespaces=()
                local -A _ns_list_seen=()
                local ns
                for ns in "${!BU_COMMAND_NAMESPACES[@]}"
                do
                    [[ -z "$ns" ]] && continue  # skip default/empty namespace
                    _ns_list_seen[$ns]=1
                    namespaces+=(":$ns:")
                done
                # Namespaces that exist only in the qualified store (every
                # command of that module lost its bare name).
                local _qkey _qns
                for _qkey in "${!BU_COMMANDS_QUALIFIED[@]}"
                do
                    _qns=${_qkey#:}
                    _qns=${_qns%%:*}
                    [[ -z "$_qns" ]] && continue
                    [[ -n "${_ns_list_seen[$_qns]:-}" ]] && continue
                    _ns_list_seen[$_qns]=1
                    namespaces+=(":$_qns:")
                done
                bu_compgen -W "${namespaces[*]}" -- "$cur_word"
                # Accepting a bare :ns: must NOT add a trailing space — the
                # user continues typing the command part.
                compopt -o nospace
            fi
        else
            # Command position after a pipe: only suggest commands whose
            # input format/fields are compatible with the upstream stream.
            local -a _pipe_candidates=("${!BU_COMMANDS[@]}")
            __bu_out_filter_compatible_commands _pipe_candidates
            bu_compgen -W "${_pipe_candidates[*]}" -- "$cur_word"
        fi
        if "${BU_AUTOCOMPLETE_ACCEPT_ANSI_COLORS:-false}"
        then
            local i
            local color
            # Only surface module provenance when more than one module is
            # registered — a single-module project renders byte-identically
            # to the pre-provenance dropdown.
            local _show_module_tag=false
            if ((${#BU_MODULE_REGISTRY[@]} > 1))
            then
                _show_module_tag=true
            fi
            for (( i = 0; i < ${#COMPREPLY[@]}; i++ ))
            do
                # Namespace rows are not registry keys — purpose-built
                # metadata (live command count), never a type probe.
                if [[ "$_completion_kind" == namespace-list ]]
                then
                    local _ns_name=${COMPREPLY[i]#:}
                    _ns_name=${_ns_name%:}
                    local _ns_count=0
                    local _c
                    for _c in "${!BU_COMMANDS[@]}"
                    do
                        [[ "${BU_COMMAND_PROPERTIES[$_c,namespace]:-}" == "$_ns_name" ]] && : $((_ns_count++))
                    done
                    # Count shadowed commands from the qualified store too.
                    local _qk
                    for _qk in "${!BU_COMMANDS_QUALIFIED[@]}"
                    do
                        [[ "$_qk" == ":$_ns_name:"* ]] && : $((_ns_count++))
                    done
                    local _ns_label=commands
                    if (( _ns_count == 1 ))
                    then
                        _ns_label=command
                    fi
                    BU_COMPREPLY_METADATA[i]="${BU_TPUT_VSCODE_DARK_GREEN}namespace${BU_TPUT_RESET} (${_ns_count} ${_ns_label})"
                    COMPREPLY[i]=${BU_TPUT_VSCODE_PINK}${COMPREPLY[i]}${BU_TPUT_RESET}
                    continue
                fi

                # Scoped rows are ":ns:cmd" — strip the qualifier before any
                # registry lookup (the display string is not a registry key).
                local _lookup=${COMPREPLY[i]}
                if [[ "$_completion_kind" == scoped-command ]]
                then
                    _lookup=${_lookup#*:}
                    _lookup=${_lookup#*:}
                fi

                __bu_cli_command_type "$_lookup"
                BU_COMPREPLY_METADATA[i]="${BU_TPUT_GREY}$BU_RET${BU_TPUT_RESET}"
                if [[ "$_completion_kind" == command ]]
                then
                    # Post-pipe satisfied-contract fields (UI-advisory): append
                    # the fields that satisfied this command's Requires contract,
                    # comma-joined and dim, when the upstream filter recorded them.
                    local _pipe_match=${BU_OUT_PIPE_MATCH_FIELDS[$_lookup]:-}
                    if [[ -n "$_pipe_match" ]]
                    then
                        local _pipe_match_joined=${_pipe_match// /,}
                        BU_COMPREPLY_METADATA[i]+=" ${BU_TPUT_GREY}(${_pipe_match_joined})${BU_TPUT_RESET}"
                    fi
                fi
                if "$_show_module_tag"
                then
                    local _mod=${BU_COMMAND_PROPERTIES[$_lookup,module]:-}
                    local _mod_display=bu
                    if [[ -n "$_mod" ]]
                    then
                        _mod_display=${BU_MODULE_DISPLAY_NAMES[$_mod]:-$_mod}
                    fi
                    BU_COMPREPLY_METADATA[i]+=" ${BU_TPUT_VSCODE_BLUE}[${_mod_display}]${BU_TPUT_RESET}"
                fi
                case "$BU_RET" in
                alias)
                    color=$BU_TPUT_VSCODE_DARK_BLUE
                    ;;
                function)
                    color=$BU_TPUT_VSCODE_YELLOW
                    ;;
                source)
                    color=$BU_TPUT_VSCODE_ORANGE
                    ;;
                execute)
                    color=$BU_TPUT_VSCODE_GREEN
                    ;;
                esac
                COMPREPLY[i]=${color}${COMPREPLY[i]}${BU_TPUT_RESET}
            done
            BU_RET_MAP=([has_ansi_colors]=true)
        fi
        return 0
    fi

    local arg1=${COMP_WORDS[1]}
    local function_or_script_path=${BU_COMMANDS[$arg1]}
    if [[ -z "$function_or_script_path" ]]
    then
        return 1
    fi

    if [[ "${BU_COMMAND_PROPERTIES[$arg1,type]}" = 'alias' ]]
    then
        if ! __bu_autocomplete_completion_func_cli_resolve_alias "$function_or_script_path" "${COMP_WORDS[@]:2:COMP_CWORD-1}"
        then
            # bu_log_tty alias comp words failed
            return 1
        fi
        local -r comp_cword=$((${#BU_RET[@]} - 1))
        # Note: NOT readonly — bash 4.4 aborts on re-declaring a readonly
        # array local on subsequent completion invocations
        local comp_words=("${BU_RET[@]}")
        # bu_log_tty alias comp words: "${comp_words[@]}"
        __bu_autocomplete_completion_func_master_impl "${comp_words[0]}" "${comp_words[comp_cword]}" "${comp_words[comp_cword-1]}" "$comp_cword" "" "${comp_words[@]}"

        # Alias --help discoverability: at the alias's FIRST argument a sole
        # --help/-h is intercepted by the dispatcher (prints the expansion and
        # the root command's help).  Offer both here, additively, alongside
        # the delegated slot-value completions — aliases otherwise have no
        # case block, so --help is otherwise absent from the dropdown.
        if (( COMP_CWORD == 2 ))
        then
            local -a _alias_help_entries=()
            local _ah_entry
            for _ah_entry in --help -h
            do
                [[ -z "$cur_word" || "$_ah_entry" == "$cur_word"* ]] && _alias_help_entries+=("$_ah_entry")
            done

            if ((${#_alias_help_entries[@]} > 0))
            then
                # Strip the "Hint: …" + NBSP pseudo-entries the master impl
                # emits when the delegated completion produced nothing — we
                # are about to supply real completions.
                if ((${#COMPREPLY[@]} == 2)) && [[ "${COMPREPLY[0]}" == "Hint: "* ]]
                then
                    COMPREPLY=()
                    BU_COMPREPLY_METADATA=()
                fi

                # Align metadata with COMPREPLY: delegated entries may have
                # produced completions without a parallel metadata row.
                while ((${#BU_COMPREPLY_METADATA[@]} < ${#COMPREPLY[@]}))
                do
                    BU_COMPREPLY_METADATA+=("")
                done

                # Resolve the root command's display name from its script path
                # (comp_words[0] is the terminal command's path, e.g. for an
                # alias chain the help is rendered by the last hop's command).
                local _alias_root_cmd=
                local _ah_cmd
                for _ah_cmd in "${!BU_COMMANDS[@]}"
                do
                    if [[ "${BU_COMMANDS[$_ah_cmd]}" == "${comp_words[0]}" ]]
                    then
                        _alias_root_cmd=$_ah_cmd
                        break
                    fi
                done
                [[ -n "$_alias_root_cmd" ]] || _alias_root_cmd=${function_or_script_path%% *}

                local _ah_existing _ah_dup
                for _ah_entry in "${_alias_help_entries[@]}"
                do
                    # Skip when the delegated completion already offers this
                    # token (e.g. a slotless alias delegating to an option list).
                    _ah_dup=false
                    for _ah_existing in "${COMPREPLY[@]}"
                    do
                        [[ "$_ah_existing" == "$_ah_entry" ]] && _ah_dup=true && break
                    done
                    "$_ah_dup" && continue

                    COMPREPLY+=("$_ah_entry")
                    BU_COMPREPLY_METADATA+=("${BU_TPUT_GREEN}flag${BU_TPUT_RESET} ${BU_TPUT_GREY}show alias expansion and ${_alias_root_cmd} help${BU_TPUT_RESET}")
                done
            fi
        fi
    else
        local -r comp_cword=$((COMP_CWORD - 1))
        # Note: NOT readonly — bash 4.4 aborts on re-declaring a readonly
        # array local on subsequent completion invocations
        local comp_words=(
            "$function_or_script_path"
            "${COMP_WORDS[@]:2}"
        )
        local tail
        if [[ "${COMP_LINE:COMP_POINT-1:1}" = ' ' ]]
        then
            tail=${COMP_WORDS[COMP_CWORD]}
        else
            tail=${COMP_LINE:COMP_POINT}
            tail=${tail%% *}
        fi
        __bu_autocomplete_completion_func_master_impl "$function_or_script_path" "$cur_word" "$prev_word" "$comp_cword" "$tail" "${comp_words[@]}"
    fi
}

__bu_autocomplete_completion_func_script()
{
    local completion_command=$1
    local cur_word=$2
    local prev_word=$3
    __bu_autocomplete_completion_func_master_impl "$completion_command" "$cur_word" "$prev_word" "$COMP_CWORD" "" "${COMP_WORDS[@]}"
}

# Completion function that retrieves autocompletions from a cached file
#
# @arg $1 string Completion command
# @arg $2 string Current word being completed
# @arg $3 string Previous word
# @set COMPREPLY[@] List of autocompletions
__bu_autocomplete_completion_func_cached()
{
    local completion_command=$1
    local cur_word=$2
    local prev_word=$3

    bu_user_defined_convert_command_to_key "$completion_command"
    local key=$BU_RET

    bu_cat_str "$BU_NAMED_CACHE_DIR/$key"
    bu_compgen -W "$BU_RET" -- "$cur_word"
}

# Check whether bash-completion is loaded, i.e. whether `__bu_autocomplete_completion_func_default`
# has a fallback (`_completion_loader` or `_minimal`) for commands without their own compspec.
#
# @returns
# - Exit code 0 if bash-completion is loaded, 1 otherwise
__bu_autocomplete_bash_completion_is_loaded()
{
    bu_symbol_is_function _completion_loader || bu_symbol_is_function _minimal
}

# Find bash-completion's main script: the distro location on Linux, Homebrew's on macOS.
#
# @set BU_RET Path to the script
#
# @returns
# - Exit code 0 if found, 1 otherwise
#
# @notes
# - Homebrew's etc/profile.d/bash_completion.sh is skipped on purpose: it only loads
#   when PS1 is set, so it does nothing in the `bash -c` that fzf reloads run in.
__bu_autocomplete_find_bash_completion()
{
    local candidate
    for candidate in \
        /usr/share/bash-completion/bash_completion \
        /etc/bash_completion \
        "${HOMEBREW_PREFIX:-/opt/homebrew}"/share/bash-completion/bash_completion \
        /usr/local/share/bash-completion/bash_completion
    do
        if [[ -r "$candidate" ]]
        then
            BU_RET=$candidate
            return 0
        fi
    done
    return 1
}
# Used by __bu_fzf_print_autocompletion before bu_entrypoint.sh is sourced
export -f __bu_autocomplete_find_bash_completion

# Explain how to get bash-completion loaded on this OS.
#
# @set BU_RET Hint message
__bu_autocomplete_bash_completion_hint()
{
    if __bu_autocomplete_find_bash_completion
    then
        BU_RET="bash-completion is installed but not loaded. Source it in ~/.bashrc before BashTab: . $BU_RET"
        return
    fi

    if [[ "$BU_ENV_IS_MACOS" == true ]]
    then
        BU_RET="bash-completion is not installed. Run 'brew install bash-completion@2', then source \$(brew --prefix)/etc/profile.d/bash_completion.sh in ~/.bashrc before BashTab"
    else
        BU_RET="bash-completion is not installed. Install the bash-completion package (e.g. 'sudo apt install bash-completion'), then source /usr/share/bash-completion/bash_completion in ~/.bashrc before BashTab"
    fi
}

# Give Homebrew's g-prefixed GNU tools (gls, gcp, gsed, ...) the `--help`
# parsing completion that bash-completion registers for their unprefixed
# names. bash-completion only knows the Linux names, so on macOS gls would
# otherwise complete filenames only, while ls gets a parser that BSD ls,
# lacking `--help`, can't feed.
#
# @notes
# - Homebrew links `opt/<formula>/libexec/gnubin/NAME` to `bin/gNAME`.
# - Compspecs already registered for a gNAME are left alone.
__bu_autocomplete_register_gnu_g_tools()
{
    local prefix=${HOMEBREW_PREFIX:-/opt/homebrew}
    local -a gnubin_paths=("$prefix"/opt/*/libexec/gnubin/*)
    [[ -e "${gnubin_paths[0]}" ]] || return 0

    local -A specs=()
    local spec
    while read -r spec
    do
        specs[${spec##* }]=$spec
    done < <(complete -p 2>/dev/null)

    local gnubin_path name handler
    for gnubin_path in "${gnubin_paths[@]}"
    do
        name=${gnubin_path##*/}
        [[ -z "${specs[g$name]+set}" && -x "$prefix/bin/g$name" ]] || continue
        if [[ "${specs[$name]-}" =~ [[:space:]]-F[[:space:]]+(_comp_complete_longopt|_longopt)[[:space:]] ]]
        then
            handler=${BASH_REMATCH[1]}
            complete -F "$handler" -- "g$name"
        fi
    done
}

# Completion function for the default case when no specific completion function is found.
#
# @arg $1 string Completion command
# @arg $2 string Current word being completed (unused)
# @arg $3 string Previous word (unused)
# @set COMPREPLY[@] List of autocompletions
#
# @returns
# - Exit code:
#   - 0: Autocomplete worked successfully
#   - 124: Autocomplete should be retried
#   - 1 or any other code: Autocomplete failed
__bu_autocomplete_completion_func_default()
{
    local completion_command=$1
    # local cur_word=$2 # unused
    # local prev_word=$3 # unused

    bu_user_defined_convert_command_to_key "$completion_command"
    local key=$BU_RET
    if [[ -e "$BU_NAMED_CACHE_DIR"/"$key" ]]
    then
        complete -F __bu_autocomplete_completion_func_cached -- "$completion_command"
        return 124
    fi

    # Consult bash's default compspec (complete -D) before falling back
    # to _completion_loader / _minimal.  A user or embedding project that
    # installs a custom -D handler expects it to be honoured for every
    # command with no specific compspec, including inside BashTab's fzf
    # completion path.
    local default_spec
    if default_spec=$(complete -p -D 2>/dev/null)
    then
        # Parse the -F <func> from:  complete -F my_func -D
        local default_func=
        local current_spec=
        if [[ "$default_spec" =~ [[:space:]]-F[[:space:]]+([^[:space:]]+) ]]
        then
            default_func=${BASH_REMATCH[1]}
            current_spec=$(complete -p -- "$completion_command" 2>/dev/null) || current_spec=
            # The -D handler is normally this very function (installed by
            # __bu_init_autocomplete).  Registering it again would make the
            # retry loop resolve straight back here, so only honour a
            # foreign handler that isn't already the command's compspec.
            if [[ "$default_func" != "${FUNCNAME[0]}" \
                && ! "$current_spec" =~ [[:space:]]-F[[:space:]]+"$default_func"([[:space:]]|$) ]]
            then
                # Register the default handler for this command so the
                # retry loop re-resolves and invokes it.
                complete -F "$default_func" -- "$completion_command"
                return 124
            fi
        fi
    fi

    if bu_symbol_is_function _completion_loader
    then
        complete -F _completion_loader -- "$completion_command"
    elif bu_symbol_is_function _minimal
    then
        complete -F _minimal -- "$completion_command"
    else
        return 1
    fi

    return 124
}

# Completion func for the `source` builtin/function.
__bu_autocomplete_completion_func_source()
{
    local completion_command=$1
    local cur_word=$2
    local prev_word=$3
    case "$completion_command" in
    source|.) ;;
    *) bu_log_err "Unexpected command[$completion_command]"; return 1;;
    esac

    if ((COMP_CWORD == 1))
    then
        local paths=()
        bu_str_split : "$PATH"
        local dir
        for dir in "${BU_RET[@]}"
        do
            if [[ -d "$dir" ]]
            then
                paths+=("$dir")
            fi
        done
        local -a path_shell_scripts
        mapfile -t path_shell_scripts < <(
            find "${paths[@]}" \
                -mindepth 1 -maxdepth 1 \
                -type f \( -not -executable \) \
                \( -name '*.sh' -or -name 'activate' -or -name '.bashrc' \) \
                -printf "%P\n"
        )

        local -a local_files
        compopt -o filenames
        mapfile -t local_files < <(compgen -f "$cur_word")

        bu_compgen -W "${path_shell_scripts[*]} ${local_files[*]}" -- "$cur_word"
    elif ((COMP_CWORD > 1))
    then
        local script
        if ! script=$(command -v -- "${COMP_WORDS[1]}")
        then
            return
        fi
        # Check if this script is covered by BashTab
        # String concatenation is not ideal, but it should do
        # Alternatively we can have a hashset of the full command paths
        if [[ " ${BU_COMMANDS[*]} " != *" $script "* ]]
        then
            return # Not covered
        fi

        __bu_autocomplete_completion_func_master_impl "$script" "$cur_word" "$prev_word" "$((COMP_CWORD - 1))" "" "${COMP_WORDS[@]:1}"
    fi
}

# Taken from stackoverflow and github gist
__bu_terminal_get_pos()
{
    local row col
    local oldstty=$(stty -g </dev/tty)
    stty raw -echo min 0 </dev/tty
    printf '%b' '\033[6n' >/dev/tty
    IFS='[;' read -r -d R _ row col </dev/tty
    stty "$oldstty" </dev/tty
    BU_RET=("$row" "$col")
    # IFS=';' read -s -d r -p $'\E[6n' row col >/dev/tty </dev/tty
    # row="${row#*[}"
    # BU_RET=("$row" "$col")
}

# Slight optimization over __bu_terminal_get_pos
__bu_terminal_get_pos2()
{
    local row col
    local oldstty=$1
    stty raw -echo min 0 </dev/tty
    printf '%b' '\033[6n' >/dev/tty
    IFS='[;' read -r -d R _ row col </dev/tty
    stty "$oldstty" </dev/tty
    BU_RET=("$row" "$col")
}

__bu_fzf_print_header()
{
    local proc_tmp_dir=$1
    local fzf_selection=$2
    shift 2

    local prev_fzf_selections=()
    mapfile -t prev_fzf_selections <"$proc_tmp_dir"/fzf_dynamic_autocomplete.txt

    printf "%s " "${prev_fzf_selections[@]}" "$fzf_selection"
}
export -f __bu_fzf_print_header

__bu_fzf_print_autocompletion()
{
    # Not sure why bash -ic ... freezes, we need to assume interactive mode to more effectively replicate the current shell
    # Note: On Ubuntu, in a non-interactive shell, the default .bashrc will just early return. No point sourcing it.
    # source "$HOME"/.bashrc &>/dev/null

    if __bu_autocomplete_find_bash_completion
    then
        . "$BU_RET"
    fi

    source "$BU_DIR"/bu_entrypoint.sh &>/dev/null
    # {
    #     local i
    #     echo "$# arg(s): $*"
    #     for ((i=0;i<=$#;i++)); do
    #         printf "%s: %s\n" "$i" "${!i}"
    #     done
    # } >> "$BU_LOG_DIR"/autocomplete_debug.log

    local proc_tmp_dir=$1
    local fzf_selection=$2
    shift 2

    local prev_fzf_selections=()
    mapfile -t prev_fzf_selections <"$proc_tmp_dir"/fzf_dynamic_autocomplete.txt
    printf "%s\n" "$fzf_selection" >> "$proc_tmp_dir"/fzf_dynamic_autocomplete.txt

    local args=("$@")
    args+=("${prev_fzf_selections[@]}" "$fzf_selection" "")
    # printf "'%s' " bu_autocomplete_print_autocompletions "${args[@]}" >> "$BU_LOG_DIR"/autocomplete_debug.log
    bu_autocomplete_print_autocompletions "${args[@]}" #2>&1 | tee --append "$BU_LOG_DIR"/autocomplete_debug.log
}
# We don't really need this export unless we need to do logging earlier than the sourcing of bu_entrypoint.sh
export BU_LOG_DIR
export -f __bu_fzf_print_autocompletion

__bu_fzf_finish()
{
    local proc_tmp_dir=$1

    local prev_fzf_selections=()
    mapfile -t prev_fzf_selections <"$proc_tmp_dir"/fzf_dynamic_autocomplete.txt

    printf "%s " "${prev_fzf_selections[@]}"
}
export -f __bu_fzf_finish


declare -a -g __BU_PADDING_TABLE=(
    ''
    ' '
    '  '
    '   '
    '    '
    '     '
    '      '
    '       '
    '        '
    '         '
    '          '
    '           '
    '            '
    '             '
    '              '
    '               '
    '                '
    '                 '
    '                  '
    '                   '
    '                    '
    '                     '
    '                      '
    '                       '
    '                        '
    '                         '
    '                          '
    '                           '
    '                            '
    '                             '
    '                              '
    '                               '
    '                                '
    '                                 '
    '                                  '
    '                                   '
    '                                    '
    '                                     '
    '                                      '
    '                                       '
    '                                        '
    '                                         '
    '                                          '
    '                                           '
    '                                            '
    '                                             '
    '                                              '
    '                                               '
    '                                                '
    '                                                 '
    '                                                  '
    '                                                   '
    '                                                    '
    '                                                     '
    '                                                      '
    '                                                       '
    '                                                        '
    '                                                         '
    '                                                          '
    '                                                           '
    '                                                            '
    '                                                             '
    '                                                              '
    '                                                               '
    '                                                                '
    '                                                                 '
    '                                                                  '
    '                                                                   '
    '                                                                    '
    '                                                                     '
    '                                                                      '
    '                                                                       '
    '                                                                        '
    '                                                                         '
    '                                                                          '
    '                                                                           '
    '                                                                            '
    '                                                                             '
    '                                                                              '
    '                                                                               '
    '                                                                                '
    '                                                                                 '
    '                                                                                  '
    '                                                                                   '
    '                                                                                    '
    '                                                                                     '
    '                                                                                      '
    '                                                                                       '
    '                                                                                        '
)

# Let's parse without bothering to tokenize first
__bu_parse_bash()
{
    local -n __bu_parse_bash_token_stack=$1
    local -n __bu_parse_bash_color_stack=$2
    local -n __bu_parse_bash_op_idx_stack=$3
    __bu_parse_bash_token_stack=('')
    __bu_parse_bash_color_stack=('')
    __bu_parse_bash_op_idx_stack=(0) # Use 0 as a sentinel value
    local command_line_front=$4
    local i
    local j
    # Possible tokens on the token stack to consider
    # { : means we are in a command group
    # ( : means we are in a subshell or left bracket as part of an arithmetic expression
    # (( : means we are in an arithmetic context
    # $ : means we just saw a dollar sign, it could mean a bunch of things
    # $( : means we are in a command substitution
    # $(( : means we are in a arithmetic subsitution
    # $A : means we are inside a variable, but without the enclosing {
    # ${ : means we are inside a variable
    # ' : means we are enclosed in a single quote
    # " : means we are enclosed in a double quote
    # ) : possible closing bracket
    # Anything else : Word on the token stack
    local bracket_depth=0
    # Assume we won't get crazy deep (3 * 2 * 2 = 12 is more than enough)
    local bracket_colors=("$BU_TPUT_BOLD$BU_TPUT_VSCODE_YELLOW" "$BU_TPUT_BOLD$BU_TPUT_VSCODE_PINK" "$BU_TPUT_BOLD$BU_TPUT_VSCODE_DARK_BLUE")
    # local bracket_colors=(YY PP BB)
    bracket_colors+=("${bracket_colors[@]}")
    bracket_colors+=("${bracket_colors[@]}")
    local is_op_prev=
    local char
    local op
    local is_new_or_append_word
    local is_open_bracket
    local is_close_bracket
    local is_same_op
    local is_separator
    for ((i = 0; i < ${#command_line_front}; i++))
    do
        op=${__bu_parse_bash_token_stack[${__bu_parse_bash_op_idx_stack[-1]}]}
        char="${command_line_front:i:1}"
        if ((${#__bu_parse_bash_token_stack[@]} == "${__bu_parse_bash_op_idx_stack[-1]}" + 1))
        then
            is_op_prev=true
        else
            is_op_prev=false
        fi
        is_new_or_append_word=false
        is_open_bracket=false
        is_close_bracket=false
        is_same_op=false
        is_separator=false # &, |, ;
        case "$char" in
        '{')
            case "$op" in
            "'"|'"') 
                is_new_or_append_word=true
                ;;
            '$')
                __bu_parse_bash_token_stack[-1]='${'
                ;;
            *)
                is_open_bracket=true
                ;;
            esac
            ;;
        '(')
            case "${__bu_parse_bash_token_stack[-1]}" in
            '(')
                if "$is_op_prev"
                then
                    __bu_parse_bash_token_stack[-1]='(('
                else
                    is_open_bracket=true
                fi
                ;;
            '$(')
                if "$is_op_prev"
                then
                    __bu_parse_bash_token_stack[-1]='$(('
                else
                    is_open_bracket=true
                fi
                ;;
            '$')
                if "$is_op_prev"
                then
                    __bu_parse_bash_token_stack[-1]='$('
                    __bu_parse_bash_color_stack[-1]="${bracket_colors[bracket_depth++]}"
                else
                    :
                fi
                ;;
            "'"|'"')
                is_new_or_append_word=true
                ;;
            *)
                is_open_bracket=true
                ;;
            esac
            ;;
        ')')
            case "$op" in
            '"'|"'")
                is_new_or_append_word=true
                ;;
            ')')
                if ! "$is_op_prev"
                then
                    bu_log_err "Syntax error"
                    return 1
                fi
                is_close_bracket=true
                is_same_op=true
                ;;
            *)
                is_close_bracket=true
                ;;
            esac
            ;;
        '}')
            case "$op" in
            '"'|"'")
                is_new_or_append_word=true
                ;;
            *)
                is_close_bracket=true
                ;;
            esac
            ;;
        '|'|'&')
            case "$op" in
            "'"|'"')
                is_new_or_append_word=true
                ;;
            "$char")
                if "$is_op_prev"
                then
                    __bu_parse_bash_token_stack[-1]+=$char
                else
                    is_separator=true
                fi
                ;;
            *)
                is_separator=true
                ;;
            esac
            ;;
        ';') 
            case "$op" in
            "'"|'"')
                is_new_or_append_word=true
                ;;
            *)
                is_separator=true
                ;;
            esac
            ;;
        "'") 
            case "$op" in
            "'")
                is_close_bracket=true
                ;;
            '"')
                is_new_or_append_word=true
                ;;
            *)
                is_open_bracket=true
                ;;
            esac
            ;;
        '"')
            case "$op" in
            '"')
                is_close_bracket=true
                ;;
            "'")
                is_new_or_append_word=true
                ;;
            *)
                is_open_bracket=true
                ;;
            esac
            ;;
        '$')
            case "$op" in
            "'")
                is_new_or_append_word=true
                ;;
            '"')
                is_new_or_append_word=true
                ;;
            '$')
                if "$is_op_prev"
                then
                    __bu_parse_bash_token_stack[-1]='$$'
                    unset -v '__bu_parse_bash_op_idx_stack[-1]'
                else
                    : # Error
                fi
                ;;
            *)
                __bu_parse_bash_op_idx_stack+=("${#__bu_parse_bash_token_stack[@]}")
                __bu_parse_bash_token_stack+=('$')
                __bu_parse_bash_color_stack+=("$BU_TPUT_BOLD$BU_TPUT_VSCODE_DARK_BLUE")
                ;;
            esac
            ;;
        ' ')
            case "$op" in
            "'"|'"')
                is_new_or_append_word=true
                ;;
            *)
                __bu_parse_bash_token_stack+=(' ')
                __bu_parse_bash_color_stack+=('')
                ;;
            esac
            ;;
        *)
            # To keep things simple we will ignore backslash (\)

            case "$op" in
            '$'*|'${'*)
                __bu_parse_bash_token_stack[-1]+=$char
                ;;
            *)
                is_new_or_append_word=true
                ;;
            esac
            ;;
        esac

        if "$is_new_or_append_word"
        then
            if "$is_op_prev"
            then
                __bu_parse_bash_token_stack+=('')
                case "$op" in
                "'"|'"')
                    __bu_parse_bash_color_stack+=("$BU_TPUT_VSCODE_ORANGE")
                    ;;
                *)
                    __bu_parse_bash_color_stack+=('')
                    ;;
                esac
            fi
            __bu_parse_bash_token_stack[-1]+=$char
        fi
        if "$is_open_bracket"
        then
            __bu_parse_bash_op_idx_stack+=("${#__bu_parse_bash_token_stack[@]}")
            __bu_parse_bash_token_stack+=("$char")
            __bu_parse_bash_color_stack+=("${bracket_colors[bracket_depth++]}")
        fi
        if "$is_close_bracket"
        then
            if "$is_same_op"
            then
                __bu_parse_bash_token_stack[-1]+=$char
            else
                __bu_parse_bash_op_idx_stack+=("${#__bu_parse_bash_token_stack[@]}")
                __bu_parse_bash_token_stack+=("$char")
            fi
            # Find the nearest closing bracket
            for ((j=${#__bu_parse_bash_op_idx_stack[@]}-2; j > 0; j--))
            do
                case "${__bu_parse_bash_token_stack[${__bu_parse_bash_op_idx_stack[j]}]}" in
                '$('*|'${'*|'$(('*)
                    break
                    ;;
                ';'|'|'|'||'|'&&'|'$'*)
                    ;;
                *)
                    break
                    ;;
                esac
            done
            case "${__bu_parse_bash_token_stack[${__bu_parse_bash_op_idx_stack[j]}]}" in
            '('|'$('*)
                if [[ "${__bu_parse_bash_token_stack[-1]}" != ')' ]]
                then
                    bu_log_err "Parse error, expected ), got ${__bu_parse_bash_token_stack[-1]}"
                    return 1
                fi
                ;;
            '${'*|'{')
                if [[ "${__bu_parse_bash_token_stack[-1]}" != '}' ]]
                then
                    bu_log_err "Parse error, expected }, got ${__bu_parse_bash_token_stack[-1]}"
                    return 1
                fi
                ;;
            '(('|'$(('*)
                if [[ "${__bu_parse_bash_token_stack[-1]}" = ')' ]]
                then
                    continue
                fi
                if [[ "${__bu_parse_bash_token_stack[-1]}" != '))' ]]
                then
                    bu_log_err "Parse error, expected )), got ${__bu_parse_bash_token_stack[-1]}"
                    return 1
                fi
                ;;
            '"')
                if [[ "${__bu_parse_bash_token_stack[-1]}" != '"' ]]
                then
                    bu_log_err "Parse error, expected \", got ${__bu_parse_bash_token_stack[-1]}"
                    return 1
                fi
                ;;
            "'")
                if [[ "${__bu_parse_bash_token_stack[-1]}" != "'" ]]
                then
                    bu_log_err "Parse error, expected ', got ${__bu_parse_bash_token_stack[-1]}"
                    return 1
                fi
                ;;
            *)
                # printf -- "- %s\n" "${__bu_parse_bash_token_stack[@]}"
                # printf -- "-- %s\n" "${__bu_parse_bash_op_idx_stack[@]}"
                bu_log_err "Unexpected operator [${__bu_parse_bash_token_stack[${__bu_parse_bash_op_idx_stack[j]}]}]"
                return 1
                ;;
            esac
            __bu_parse_bash_token_stack+=('')
            __bu_parse_bash_color_stack+=("${bracket_colors[--bracket_depth]}" '')
            __bu_parse_bash_op_idx_stack=("${__bu_parse_bash_op_idx_stack[@]:0:j}")
        fi
        if "$is_separator"
        then
            __bu_parse_bash_op_idx_stack+=("${#__bu_parse_bash_token_stack[@]}")
            __bu_parse_bash_token_stack+=("$char")
            __bu_parse_bash_color_stack+=("$BU_TPUT_VSCODE_BLUE")
        fi
    done
}

bu_color_bash()
{
    local -a token_stack color_stack op_idx_stack
    local i colored_command_line
    __bu_parse_bash token_stack color_stack op_idx_stack "$*"

    for ((i=op_idx_stack[-1]+1; i < ${#token_stack[@]}; i++))
    do
        case "${token_stack[i]}" in
        *=*)
            color_stack[i]=$BU_TPUT_VSCODE_DARK_GREEN # Setting Environment variable
            ;;
        *)
            color_stack[i]=$BU_TPUT_VSCODE_GREEN # Command
            break
            ;;
        esac
    done

    for ((i=0;i<${#token_stack[@]};i++))
    do
        colored_command_line+=${color_stack[i]}${token_stack[i]}"$BU_TPUT_RESET"
    done
    printf "%s\n" "$colored_command_line"
}

export BU_TPUT_UNDERLINE BU_TPUT_RESET
__bu_bind_fzf_autocomplete_impl_display()
{
    local line=$1
    line=${line//'__ANSI__'/$'\E'}
    line=${line//'\n'/$'\n'}
    printf "%s" "$line"
}

export -f __bu_bind_fzf_autocomplete_impl_display

# *Description*:
# Split the command line in front of the cursor for a Tab backend: the command
# being completed (the one after the last pipe or operator), its leading
# environment assignments and its words. Pure Bash, no forks.
#
# *Params*:
# - `$1`: Command line in front of the cursor
# - `$2`: Command line behind the cursor
#
# *Returns* (assigned to the caller's locals of the same names):
# - `command_line`: words of the command being completed; the last is the word
#   under the cursor ("" after a space)
# - `command_name`, `environment_vars`, `command_line_options_colored`
# - `command_line_front_before_pipe`: the text in front of the command, kept as
#   is when a completion is inserted
# - `command_line_back_no_operator`: the rest of the cursor word behind the cursor
__bu_autocomplete_tab_parse_line()
{
    local command_line_front=$1
    local command_line_back=$2

    # This works for many simple expressions, but even something like
    # grep $(ls) --<autocomplete> will break
    # command_line_front_after_pipe=${command_line_front_after_pipe##*'('}
    # command_line_front_after_pipe=${command_line_front_after_pipe##*'{ '} # Note brace requires a space right after
    # command_line_front_after_pipe=${command_line_front_after_pipe##*'||'}
    # command_line_front_after_pipe=${command_line_front_after_pipe##*'&&'}
    # command_line_front_after_pipe=${command_line_front_after_pipe##*';'}
    # command_line_front_after_pipe=${command_line_front_after_pipe##*'|'}
    # command_line_front_after_pipe=${command_line_front_after_pipe#"${command_line_front_after_pipe%%[![:space:]]*}"}

    local -a token_stack color_stack op_idx_stack 
    local i colored_command_line
    __bu_parse_bash token_stack color_stack op_idx_stack "$command_line_front"

    while ((${#op_idx_stack[@]} > 1))
    do
        case "${token_stack[op_idx_stack[-1]]}" in
        '$('|'$((') break;;
        '"'|"'"|'('|'{') unset -v 'op_idx_stack[-1]';;
        '$'*) unset -v 'op_idx_stack[-1]';;
        *) break;;
        esac
    done

    for ((i = ${op_idx_stack[-1]} + 1; i < ${#token_stack[@]}; i++))
    do
        case "${token_stack[i]}" in
        *=*|' ')
            # For convenience we also append any spaces we find here
            environment_vars+=${token_stack[i]}
            ;;
        *)
            command_name=${token_stack[i]}
            break
            ;;
        esac
    done
    # printf -- "- %s\n" "${token_stack[@]}"
    # printf -- "-- %s\n" "${op_idx_stack[@]}"
    bu_list_join '' "${token_stack[@]:i}"
    local command_line_front_after_pipe=${BU_RET#"${BU_RET%%[![:space:]]*}"} # Remove any leading space

    for ((i++; i < ${#token_stack[@]}; i++))
    do
        case "${token_stack[i]}" in
        -*|--*|' '-*|' '--*)
            command_line_options_colored+=${BU_TPUT_VSCODE_DARK_BLUE}${token_stack[i]}${BU_TPUT_RESET}
            ;;
        *)
            command_line_options_colored+=${token_stack[i]}
            ;;
        esac
    done

    command_name=${command_name#"${command_name%%[![:space:]]*}"}
    environment_vars=${environment_vars#"${environment_vars%%[![:space:]]*}"}

    command_line_front_before_pipe=${command_line_front:0:${#command_line_front}-${#command_line_front_after_pipe}}
    command_line_front_before_pipe=${command_line_front_before_pipe%$environment_vars}

    # printf "%s\n" "$command_line_front_before_pipe"

    # shellcheck disable=SC2206
    command_line=($command_line_front_after_pipe)

    # We need to append a space if we swallowed a space
    if [[ "${command_line_front:${#command_line_front}-1}" = ' ' ]]
    then
        command_line+=("")
    fi

    if ((!${#command_line[@]}))
    then
        command_line+=("")
    fi

    local command_line_back_last_word=${command_line_back%%[[:space:]]*}
    command_line_back_no_operator=${command_line_back_last_word}
    command_line_back_no_operator=${command_line_back_no_operator%%')'*}
    command_line_back_no_operator=${command_line_back_no_operator%%';'*}
    command_line_back_no_operator=${command_line_back_no_operator%%'&&'*}
    command_line_back_no_operator=${command_line_back_no_operator%%'|'*}
}

# Run the completion engine for a Tab backend on the words that
# `__bu_autocomplete_tab_parse_line` left in the caller's `command_line`, and
# read back the completion options the completion function set.
#
# @noargs
# @set COMPREPLY[@] , and the caller's `BU_COMPREPLY_METADATA`, `BU_COMPREPLY_HINT`
#
# @returns
# - Exit code: 0 with candidates, 1 when the engine failed, 2 when there are none
# - The caller's `completion_func_has_ansi_colors`, `is_nospace`,
#   `is_dynamic_nospace`, `is_filenames`
__bu_autocomplete_tab_collect()
{
    if ((${#command_line[@]} > 1))
    then
        bu_autocomplete_initialize_current_completion_options "${command_line[0]}"
    else
        BU_COMPOPT_CURRENT_COMPLETION_OPTIONS=()
        BU_COMPOPT_DYNAMIC_COMPLETION_OPTIONS=()
    fi

    BU_RET_MAP=()
    BU_COMPREPLY_HINT=
    BU_COMPREPLY_METADATA=()
    # bu_print_var BU_COMPOPT_CURRENT_COMPLETION_OPTIONS > /dev/tty
    bu_autocomplete_get_autocompletions --accept-ansi-colors "${command_line[@]}"
    if (($? && !${#COMPREPLY[@]}))
    then
        return 1
    fi

    if ((!${#COMPREPLY[@]}))
    then
        return 2
    fi

    completion_func_has_ansi_colors=${BU_RET_MAP[has_ansi_colors]:-false}
    # bu_print_var BU_COMPOPT_CURRENT_COMPLETION_OPTIONS > /dev/tty
    if ((${#command_line[@]} > 1))
    then
        if [[ "${BU_COMPOPT_CURRENT_COMPLETION_OPTIONS[nospace]}" = -o ]]
        then
            is_nospace=true
        fi
        if [[ "${BU_COMPOPT_DYNAMIC_COMPLETION_OPTIONS[nospace]}" = -o ]]
        then
            is_dynamic_nospace=true
        fi
        if [[ "${BU_COMPOPT_CURRENT_COMPLETION_OPTIONS[filenames]}" = -o || "${BU_COMPOPT_DYNAMIC_COMPLETION_OPTIONS[filenames]}" = -o ]]
        then
            is_filenames=true
        fi
    fi
    return 0
}

# *Description*:
# `__bu_autocomplete_tab_collect` for callers that show the candidates as they
# are: colours stripped, and only candidates that start with the word being
# completed.
#
# The engine leaves coloured candidates (existing paths, `--ansi` lists)
# unfiltered, since the colour codes come before the text. fzf narrows them
# with its query; readline and editors need it done for them.
#
# *Params*: None
#
# *Returns*:
# - Exit code and variables: as `__bu_autocomplete_tab_collect`; 2 also when no
#   candidate matches the word
__bu_autocomplete_tab_collect_plain()
{
    local rc=0
    __bu_autocomplete_tab_collect || rc=$?
    if ((rc))
    then
        return "$rc"
    fi
    __bu_autocomplete_strip_ansi_arrays COMPREPLY BU_COMPREPLY_METADATA
    if "$completion_func_has_ansi_colors"
    then
        __bu_autocomplete_filter_entries "${command_line[-1]}"
        if ((!${#COMPREPLY[@]}))
        then
            return 2
        fi
    fi
    return 0
}

# *Description*:
# Keep the entries of `COMPREPLY` that start with the word being completed,
# each with its `BU_COMPREPLY_METADATA` entry. Unlike
# `__bu_autocomplete_filter_prefix`, an entry is never split at spaces, so
# paths holding some stay whole. Ignores case when readline's
# `completion-ignore-case` is on, as `compgen -d` and `compgen -f` do.
#
# One loop in bash: meant for the coloured lists, which are short (the engine
# colours at most 2000 paths).
#
# *Params*:
# - `$1`: Word being completed, as typed (quotes and backslashes included)
#
# *Returns*:
# - `${COMPREPLY[@]}`, `${BU_COMPREPLY_METADATA[@]}`: The matching entries
__bu_autocomplete_filter_entries()
{
    local prefix
    local entry
    local i
    local is_ignore_case=false
    local -a kept=()
    local -a kept_metadata=()

    __bu_autocomplete_dequote_word "$1"
    prefix=$BU_RET
    if [[ -z "$prefix" ]]
    then
        return 0
    fi
    if [[ "$(bind -v 2>/dev/null)" == *'completion-ignore-case on'* ]]
    then
        is_ignore_case=true
        prefix=${prefix,,}
    fi

    for i in "${!COMPREPLY[@]}"
    do
        entry=${COMPREPLY[i]}
        if "$is_ignore_case"
        then
            entry=${entry,,}
        fi
        if [[ "$entry" == "$prefix"* ]]
        then
            if [[ -n "${BU_COMPREPLY_METADATA[i]:-}" ]]
            then
                kept_metadata[${#kept[@]}]=${BU_COMPREPLY_METADATA[i]}
            fi
            kept+=("${COMPREPLY[i]}")
        fi
    done
    COMPREPLY=("${kept[@]}")
    BU_COMPREPLY_METADATA=()
    for i in "${!kept_metadata[@]}"
    do
        BU_COMPREPLY_METADATA[i]=${kept_metadata[i]}
    done
}

# *Description*:
# Put a chosen completion in place of the word under the cursor, and add the
# trailing space unless the completion asked for none. For the Tab backends
# that pick the candidate themselves.
#
# *Params*:
# - `$1`: The completion as it goes on the line (opening quote included)
#
# Reads the caller's `__bu_autocomplete_tab_parse_line` and
# `__bu_autocomplete_tab_collect` results, its `command_line_back` and its
# optional `move_cursor_to_end`.
#
# *Returns*:
# - `READLINE_LINE`, `READLINE_POINT`
__bu_autocomplete_tab_insert()
{
    local command_line_back=$command_line_back
    # Bash seems to be bugged sometimes when READLINE_LINE is modified multiple times
    # So we use these temporary variables, and set READLINE_LINE, READLINE_POINT in one shot at the end
    local readline_line
    local readline_point
    command_line[-1]=$1
    readline_line=${command_line[*]}
    # Remove the last word of command_line_back
    command_line_back=${command_line_back:${#command_line_back_no_operator}}
    # Remove a space if any, because we're about to insert one later one (of course, depending on if nospace is set, and some other conditions)
    command_line_back=${command_line_back# }
    
    # If we are expecting filenames, then if the file is a directory, we're not done, so don't append a space.
    # Dynamic nospace (compopt -o nospace issued DURING the completion) is
    # honored unconditionally — the completion function asked for no space.
    # Static spec nospace keeps the suffix heuristic: respect it only when
    # the completed word looks like it needs a suffix (directory /, option
    # =, namespace :, etc.) — not for subcommands that just happen to have
    # nospace set by their completion spec.
    if ! "$is_dynamic_nospace" && \
       ! { "$is_filenames" && [[ "${readline_line:${#readline_line}-1}" = / ]]; } && \
       ! { "$is_nospace" && [[ "${readline_line:${#readline_line}-1}" = [/=:@] ]]; } && \
       [[ "${readline_line:${#readline_line}-1}" != ' ' && "${command_line_back:0:1}" != ' ' ]]
    then
        readline_line+=' '
    fi

    readline_line=${command_line_front_before_pipe}${environment_vars}${readline_line}

    readline_point=${#readline_line}
    readline_line+=$command_line_back
    if "${move_cursor_to_end:-false}"
    then
        if [[ "${readline_line:${#readline_line}-1}" != ' ' && "${command_line_back:0:1}" != ' ' ]]
        then
            readline_line+=' '
        fi
        readline_point=${#readline_line}
    fi
    READLINE_LINE=$readline_line
    READLINE_POINT=$readline_point
}

# fzf --color entries of the Tab dropdowns (VSCode Dark+ palette)
declare -a -g __BU_AUTOCOMPLETE_FZF_COLORS=(
    #   fg         Text
    #   bg         Background
    #   preview-fg Preview window text
    #   preview-bg Preview window background
    #   hl         Highlighted substrings
    #   fg+        Text (current line)
    #   bg+        Background (current line)
    #   gutter     Gutter on the left (defaults to bg+)
    #   hl+        Highlighted substrings (current line)
    #   info       Info
    #   border     Border of the preview window and horizontal separators (--border)
    #   prompt     Prompt
    #   pointer    Pointer to the current line
    #   marker     Multi-select marker
    #   spinner    Streaming input indicator
    #   header     Header
    'fg:#569CD6' # VSCode Dark+ dark blue text, approx xterm 74
    'bg:#1F1F1F' # VSCode Dark+ background, approx xterm 16
    'hl:#C586C0' # VSCode Dark+ pink text, approx xterm 175
    'fg+:#9CDCFE' # VSCode Dark+ blue text, approx xterm 153
    'hl+:#D16969' # VSCode Dark+ red text, approx xterm 167
    'header:#DCDCAA' # VSCode Dark+ function text, approx xterm 187
    'prompt:#DCDCAA'
    'info:#B5CEA8'
    'pointer:#CCCCCC' # VSCode Dark+ regular text, approx xterm 188
    'border:#CCCCCC'
    'gutter:#1F1F1F'
    'preview-fg:-1'
    'preview-bg:-1'
)

__bu_bind_fzf_autocomplete_impl()
{
    local command_line_front=$1
    local command_line_back=$2
    local move_cursor_to_end=$3
    local fzf_dynamic_reload=${4:-false}
    local use_tab_to_confirm=${5:-false}

    if "$BU_AUTOCOMPLETE_USE_TREE_SITTER" && bu_symbol_is_function bu_ts_parse; then
        __bu_bind_fzf_autocomplete_impl_ts "$@"
        return
    fi

    local delimiter=$'\x01'
    local i

    local -a command_line=()
    local command_name=
    local environment_vars=
    local command_line_options_colored=
    local command_line_front_before_pipe=
    local command_line_back_no_operator=
    __bu_autocomplete_tab_parse_line "$command_line_front" "$command_line_back"

    tput sc
    local oldstty=$(stty -g </dev/tty)
    __bu_terminal_get_pos2 "$oldstty"
    local row_start=${BU_RET[0]}
    # https://stackoverflow.com/questions/22322879/how-to-print-current-bash-prompt
    # Note that @P is a Bash 4.4 feature.
    # Remove \[ \] markers (preserve content — ANSI codes inside need to survive)
    # and strip kitty OSC 133 shell-integration sequences which contain $? that
    # @P would expand, corrupting them into visible garbage.
    # TODO: the width below assumes \[ \] holds only escape codes. Anything
    # else in there (e.g. a right-aligned segment drawn with tput sc/rc) is
    # counted as visible and shifts the dropdown right; measure a copy with
    # \[...\] removed entirely, as the TS path does, if that ever matters.
    local ps1_clean
    ps1_clean=$(printf '%s' "$PS1" | sed -E 's/\\\[|\\\]//g; s/\\e\\]133;[^\\]*(\\a|\\e\\)//g')
    # Now @P-expand the cleaned prompt and take the last line (after last \n → real newline)
    local ps1_expanded="${ps1_clean@P}"
    local ps1_last_row="${ps1_expanded##*$'\n'}"
    printf "%s" "$ps1_last_row" # | tee /tmp/bashtab_prompt.raw
    #echo "" >> /tmp/bashtab_prompt.raw

    # Compute visible prompt width.  Strip all escape sequences from the
    # already-rendered string (incl. the \e(B in a tput-derived reset).
    local ps1_noesc
    ps1_noesc=$(printf '%s' "$ps1_last_row" | __bu_autocomplete_strip_ansi)
    local col_with_ps1=$((${#ps1_noesc} % COLUMNS))

    local displayed_command_line_back=${BU_TPUT_RED}${command_line_back_no_operator}${BU_TPUT_RESET}${BU_TPUT_GREY}${command_line_back:${#command_line_back_no_operator}}${BU_TPUT_RESET}

    printf "%s%s%s%s%s%s" "${BU_TPUT_GREY}${command_line_front_before_pipe}${BU_TPUT_RESET}" "${BU_TPUT_VSCODE_GREEN}${environment_vars}${BU_TPUT_RESET}" "${BU_TPUT_VSCODE_YELLOW}${command_name}${BU_TPUT_RESET}" "${command_line_options_colored}" "${BU_TPUT_BLUE}${BU_TPUT_UNDERLINE}?${BU_TPUT_RESET}" "$displayed_command_line_back"

    local BU_COMPREPLY_HINT=
    # "Type info"
    local -a BU_COMPREPLY_METADATA=()
    local completion_func_has_ansi_colors=false
    local is_nospace=false
    local is_dynamic_nospace=false
    local is_filenames=false
    __bu_autocomplete_tab_collect
    case "$?" in
    0)
        ;;
    1)
        tput rc
        bu_log_err "bu_autocomplete_get_autocompletions ${command_line[0]} ... failed"
        return 1
        ;;
    *)
        if [[ -n "${BU_COMPREPLY_HINT}" ]]
        then
            printf "\n%s\n" "${BU_TPUT_VSCODE_YELLOW}Hint:${BU_TPUT_RESET} ${BU_COMPREPLY_HINT}"
        fi
        tput rc

        return 0
        ;;
    esac

    local is_ansi=$completion_func_has_ansi_colors
    if ! "$completion_func_has_ansi_colors"
    then
        if "$is_filenames"
        then
            local i
            # We won't do this processing if COMPREPLY is too big to avoid lag
            if ((${#COMPREPLY[@]} < 2000))
            then
                for (( i = 0; i < ${#COMPREPLY[@]}; i++ ))
                do
                    if [[ -d "${COMPREPLY[i]}" && "${COMPREPLY[i]:${#COMPREPLY[i]}-1}" != / ]]
                    then
                        COMPREPLY[i]+=/
                    fi
                done
                if ((${#COMPREPLY[@]})) && [[ -e ${COMPREPLY[0]} && -e ${COMPREPLY[-1]} ]]
                then
                    mapfile -t BU_COMPREPLY_METADATA < <(file "${COMPREPLY[@]}" | sed 's/.*: *//' | awk '{printf "%s\n", substr($0, 1, 20)}')
                    BU_COMPREPLY_METADATA=("${BU_COMPREPLY_METADATA[@]/#/${BU_TPUT_GREY}}")
                    BU_COMPREPLY_METADATA=("${BU_COMPREPLY_METADATA[@]/%/${BU_TPUT_RESET}}")
                fi
                #mapfile -t COMPREPLY < <(printf "%q\n" "${COMPREPLY[@]}")

                # Get some ansi color codes in to make the world more colorful
                # - If completion func already provides ansi colors, then don't proceed 
                # - Heuristic, if 2 elements (the first and the last) of COMPREPLY
                #   exist relative to our current working directory, then we assume
                #   that all the remaining elements also exist. We could strengthen the
                #   heuristic by testing more files.
                if ((${#COMPREPLY[@]})) && [[ -e ${COMPREPLY[0]} && -e ${COMPREPLY[-1]} ]]
                then
                    # Note: -U is a gnu ls option
                    mapfile -t COMPREPLY < <(ls -d -U --color -- "${COMPREPLY[@]}")
                    is_ansi=true
                fi
            fi
        else
            # mapfile -t COMPREPLY < <(printf "%q\n" "${COMPREPLY[@]}")
            case "${command_line[0]}" in          
            *)
                ;;
            esac

            # ── Enrich preview from external command --help / fig specs ──
            if "$BU_AUTOCOMPLETE_BIND_FZF_DISPLAY_METADATA" && bu_symbol_is_function __bu_help_enrich_preview
            then
                local _help_should_preview
                __bu_help_enrich_preview COMPREPLY BU_COMPREPLY_METADATA "${command_line[@]}"
                _help_should_preview=$BU_RET
            fi
        fi
    fi

    __bu_terminal_get_pos2 "$oldstty"
    local row_before_fzf=${BU_RET[0]}


    local base_width=60

    local bu_compreply_metadata_no_ansi=()
    local show_preview=false

    # Force preview when --help descriptions are available for external commands
    if [[ "${_help_should_preview:-false}" == true ]]
    then
        show_preview=true
    fi

    if "$BU_AUTOCOMPLETE_BIND_FZF_DISPLAY_METADATA" && (("${#BU_COMPREPLY_METADATA[@]}" > 0)) && ((${#COMPREPLY[@]} < 2000))
    then
        mapfile -t bu_compreply_metadata_no_ansi < <(__bu_autocomplete_strip_ansi -e 's/\\n/ /g' < <(printf "%s\n" "${BU_COMPREPLY_METADATA[@]}"))
        local total_len=0
        for ((i=0; i < ${#bu_compreply_metadata_no_ansi[@]}; i++))
        do
            : $((total_len+=${#bu_compreply_metadata_no_ansi[i]}))
        done
        local avg_len=$(( total_len / ${#bu_compreply_metadata_no_ansi[@]} ))
        base_width=$(( base_width > avg_len + 30 ? base_width : avg_len + 30 ))
        base_width=$(( base_width > ${#__BU_PADDING_TABLE[@]} ? ${#__BU_PADDING_TABLE[@]} : base_width ))
        for ((i=0; i < ${#bu_compreply_metadata_no_ansi[@]}; i++))
        do
            if (( base_width < ${#bu_compreply_metadata_no_ansi[i]} ))
            then
                show_preview=true
                break
            fi
        done
    fi

    local preview_window_size=0
    if "$show_preview"; then
        preview_window_size=40
    fi

    # Anchor dropdown under the completing word's first character
    local _fw_anchor=$(( (col_with_ps1 - 2 + READLINE_POINT - ${#command_line[-1]}) % COLUMNS ))
    (( _fw_anchor < 0 )) && _fw_anchor=0
    __bu_fzf_compute_dimensions "$COLUMNS" "$_fw_anchor" "${#command_line[-1]}" "$base_width" "$preview_window_size"
    local left_pos=${BU_RET[0]}
    local right_margin=${BU_RET[1]}
    local box_length=${BU_RET[2]}

    # Preserve a typed opening quote across whole-word replacement: candidates
    # can't carry the quote through compgen -W, and fzf misreads a leading `'`
    # as an extended-search operator. Strip it for --query, re-attach on insert.
    local quote_prefix=
    local query_word=${command_line[-1]}
    __bu_autocomplete_quote_prefix "$query_word"
    quote_prefix=${BU_RET[0]}
    query_word=${BU_RET[1]}

    local fzf_opts=(
        --exit-0
        --select-1
        --reverse
        --height 20% --min-height 14
        --extended --exact -i
        --cycle
        --no-sort
        --sync
        --margin "0,$right_margin,0,$left_pos"
        --query "$query_word"
    )

    if [[ -n "$BU_COMPREPLY_HINT" ]]
    then
        fzf_opts+=(--header "Hint: $BU_COMPREPLY_HINT")
    fi

    if "$BU_AUTOCOMPLETE_BIND_FZF_DISPLAY_METADATA" && (("${#BU_COMPREPLY_METADATA[@]}")) && ((${#COMPREPLY[@]} < 2000))
    then
        local i
        local pad
        local min_pad=1
        # Save colored copy before __ANSI__ escape (used for inline display)
        local -a bu_compreply_metadata_colored=("${BU_COMPREPLY_METADATA[@]}")
        # https://github.com/junegunn/fzf/issues/4626
        BU_COMPREPLY_METADATA=("${BU_COMPREPLY_METADATA[@]//$'\E'/'__ANSI__'}") # Extremely hacky to prevent fzf from swallowing our ansi colors
        if ! "$is_ansi"
        then
            # echo box_length: $box_length
            local _trim
            for i in "${!bu_compreply_metadata_no_ansi[@]}"
            do
                _trim=$((box_length - ${#COMPREPLY[i]}))
                ((_trim < 0)) && _trim=0
                bu_compreply_metadata_no_ansi[i]=${bu_compreply_metadata_no_ansi[i]:0:$_trim}
                pad=$((box_length - ${#COMPREPLY[i]} - ${#bu_compreply_metadata_no_ansi[i]}))
                # echo COMPREPLY: ${#COMPREPLY[i]} bu_compreply_metadata_no_ansi: ${#bu_compreply_metadata_no_ansi[i]} ${bu_compreply_metadata_no_ansi[i]} pad: $pad
                COMPREPLY[i]=${COMPREPLY[i]}${delimiter}${__BU_PADDING_TABLE[pad > min_pad ? pad : min_pad]}${bu_compreply_metadata_colored[i]}${delimiter}${BU_COMPREPLY_METADATA[i]}
            done
        else
            # Best effort attempt to strip ansi color codes
            # https://stackoverflow.com/questions/17998978/removing-colors-from-output
            # ansi2txt seems really good, but let's go dependency free and use sed
            local -a compreply_no_color
            mapfile -t compreply_no_color < <(__bu_autocomplete_strip_ansi < <(printf "%s\n" "${COMPREPLY[@]}"))
            # echo box_length: $box_length
            local _trim
            for i in "${!bu_compreply_metadata_no_ansi[@]}"
            do
                _trim=$((box_length - ${#compreply_no_color[i]}))
                ((_trim < 0)) && _trim=0
                bu_compreply_metadata_no_ansi[i]=${bu_compreply_metadata_no_ansi[i]:0:$_trim}
                pad=$((box_length - ${#compreply_no_color[i]} - ${#bu_compreply_metadata_no_ansi[i]}))
                # printf "%q " compreply_no_color: \"${compreply_no_color[i]}\" ${#compreply_no_color[i]} bu_compreply_metadata_no_ansi: ${bu_compreply_metadata_no_ansi[i]} ${#bu_compreply_metadata_no_ansi[i]} ${bu_compreply_metadata_no_ansi[i]} pad: $pad
                # echo
                COMPREPLY[i]=${COMPREPLY[i]}${delimiter}${__BU_PADDING_TABLE[pad > min_pad ? pad : min_pad]}${bu_compreply_metadata_colored[i]}${delimiter}${BU_COMPREPLY_METADATA[i]}
            done
        fi

        fzf_opts+=(
            --delimiter "$delimiter"
            --nth 1
            --with-nth 1,2
        )

        if "${show_preview}"
        then
            fzf_opts+=(
                --preview="__bu_bind_fzf_autocomplete_impl_display {3}" 
                --preview-window=:$preview_window_size:wrap
            )
        fi

        is_ansi=true
    fi

    if "$is_ansi"
    then
        fzf_opts+=(--ansi)
    fi

    bu_list_join , "${__BU_AUTOCOMPLETE_FZF_COLORS[@]}"
    fzf_opts+=(--color=dark,"$BU_RET")

    local selected_command
    if selected_command=$(
        if "$fzf_dynamic_reload"
        then
            # Initial design:
            # - tab: selects a suggestion, then moves on to the next word
            # - enter: selects a suggestion and quits (i.e. almost same as the default accept behavior)
            # - change: no additional handling needed

            local command_line_no_last=("${command_line[@]}")
            if ((${#command_line_no_last[@]}))
            then
                unset command_line_no_last[-1]
            fi
            : > "$BU_PROC_TMP_DIR"/fzf_dynamic_autocomplete.txt
            printf "%s\n" "${COMPREPLY[@]}" | uniq | \
                __bu_fzf \
                    --header '' \
                    "${fzf_opts[@]}" \
                    --bind "tab:clear-query+transform-header(bash -c '__bu_fzf_print_header $BU_PROC_TMP_DIR \"{}\" ${command_line_no_last[*]}')+reload-sync(bash -c '__bu_fzf_print_autocompletion $BU_PROC_TMP_DIR \"{}\" ${command_line_no_last[*]}')" \
                    --bind "enter:transform-query(bash -c '__bu_fzf_finish $BU_PROC_TMP_DIR')+print-query"

            rm -f "$BU_PROC_TMP_DIR"/fzf_dynamic_autocomplete.txt
        else
            # No need for tput lines and tput cols, bash already has $LINES and $COLUMNS
            # margin is Top,Right,Bottom,Left
            # Note that VSCode's completion suggestion box is 12 lines high, for fzf we also need to account for the finder info and search box
            
            if "$use_tab_to_confirm"
            then
                fzf_opts+=(--bind "tab:accept")
            fi
            
            if (("${#COMPREPLY[@]}" > 10000))
            then
                printf "%s\n" "${COMPREPLY[@]}" | \
                    __bu_fzf \
                        "${fzf_opts[@]}"
            else
                printf "%s\n" "${COMPREPLY[@]}" | sort --unique | \
                    __bu_fzf \
                        "${fzf_opts[@]}"
            fi
        fi
    ) && [[ -n "$selected_command" ]]
    then
        if "$BU_AUTOCOMPLETE_BIND_FZF_DISPLAY_METADATA" && (("${#BU_COMPREPLY_METADATA[@]}"))
        then
            selected_command=${selected_command%%"${delimiter}"*}
        fi
        __bu_autocomplete_tab_insert "${quote_prefix}${selected_command}"
    fi
    __bu_terminal_get_pos2 "$oldstty"
    local row_after_fzf=${BU_RET[0]}
    # fzf might shift our command line up if there isn't enough space at the bottom
    # If fzf shifts, then there is no need to restore the cursor
    if ((row_before_fzf == row_after_fzf))
    then
        tput rc
    elif ((row_start < row_before_fzf))
    then
        tput cuu "$((row_before_fzf - row_start))"
    fi
}

# Binds fzf to the autocomplete of the current command line at the cursor position.
# This is a readline binding function.
#
# @noargs
__bu_bind_fzf_autocomplete()
{
    __bu_bind_fzf_autocomplete_impl "${READLINE_LINE:0:$READLINE_POINT}" "${READLINE_LINE:$READLINE_POINT}" false false
}

__bu_bind_fzf_autocomplete_dynamic()
{
    __bu_bind_fzf_autocomplete_impl "${READLINE_LINE:0:$READLINE_POINT}" "${READLINE_LINE:$READLINE_POINT}" false true
}

__bu_bind_fzf_tab_autocomplete()
{
    __bu_bind_fzf_autocomplete_impl "${READLINE_LINE:0:$READLINE_POINT}" "${READLINE_LINE:$READLINE_POINT}" false false true
}

# MARK: Tab backends
#
# What Tab runs is chosen by BU_AUTOCOMPLETE_TAB_BACKEND (see
# bu_autocomplete_enable_tab). All of them complete with the same engine
# (`__bu_autocomplete_tab_parse_line`, `__bu_autocomplete_tab_collect`); they
# differ in how the candidates are shown:
# - fzf:       `__bu_bind_fzf_tab_autocomplete`, a dropdown placed under the
#              word being completed. Finding that place costs terminal queries,
#              stty/tput calls and prompt rendering on every Tab.
# - fzf-cheap: `__bu_bind_fzf_cheap_tab_autocomplete`, the same dropdown on the
#              prompt row, none of that work.
# - readline:  `__bu_bind_readline_tab_prepare`, readline's own completion list
#              with descriptions; needs no fzf.

# Strip ANSI escape sequences (CSI such as SGR colours, OSC, the `ESC ( B`
# charset reset of `tput sgr0`) and SI/SO bytes from every element of arrays,
# in pure Bash: the `__bu_autocomplete_strip_ansi` filter costs a sed process.
#
# The elements are joined and split at each ESC, so every part after the
# first starts with a sequence, which an anchored pattern removes: a few
# array-wide expansions in all, ~20ms for 2000 coloured elements, nothing when
# there is no ESC. (A `//` substitution with an extglob, which tries the
# pattern at every position of every element, is 1.5-3x slower.)
#
# @arg $@ {string} args... Names of the arrays to strip, modified in place. Elements must not
#   contain the US byte (\x1f), which separates them meanwhile.
__bu_autocomplete_strip_ansi_arrays()
{
    local __bu_sa_name __bu_sa_joined __bu_sa_i
    local -a __bu_sa_parts
    for __bu_sa_name in "$@"
    do
        local -n __bu_sa_arr=$__bu_sa_name
        printf -v __bu_sa_joined '%s\x1f' "${__bu_sa_arr[@]}"
        if [[ "$__bu_sa_joined" == *[$'\e\x0e\x0f']* ]]
        then
            # The text before the first ESC is no sequence: a leading `x`
            # keeps the patterns below off it
            __bu_sa_joined=x$__bu_sa_joined
            mapfile -t -d $'\e' __bu_sa_parts <<< "$__bu_sa_joined"
            # CSI: `[`, parameters, then a final byte. Parameters hold no
            # letters, so the shortest prefix ending in one is the sequence.
            __bu_sa_parts=("${__bu_sa_parts[@]#\[*[A-Za-z@~]}")
            if [[ "$__bu_sa_joined" == *$'\e'[\(\)]* ]]
            then
                __bu_sa_parts=("${__bu_sa_parts[@]#[()][A-Za-z0-9]}")
            fi
            if [[ "$__bu_sa_joined" == *$'\e]'* ]]
            then
                # OSC: `]` up to BEL, or up to `ESC \`, whose `\` then opens
                # the next part
                for __bu_sa_i in "${!__bu_sa_parts[@]}"
                do
                    if [[ "${__bu_sa_parts[__bu_sa_i]}" != ']'* ]]
                    then
                        continue
                    fi
                    if [[ "${__bu_sa_parts[__bu_sa_i]}" == *$'\a'* ]]
                    then
                        __bu_sa_parts[__bu_sa_i]=${__bu_sa_parts[__bu_sa_i]#*$'\a'}
                    else
                        __bu_sa_parts[__bu_sa_i]=
                        __bu_sa_parts[__bu_sa_i + 1]=${__bu_sa_parts[__bu_sa_i + 1]#\\}
                    fi
                done
            fi
            printf -v __bu_sa_joined '%s' "${__bu_sa_parts[@]}"
            __bu_sa_joined=${__bu_sa_joined:1}
            __bu_sa_joined=${__bu_sa_joined//[$'\x0e\x0f']/}
            mapfile -t -d $'\x1f' __bu_sa_arr <<< "$__bu_sa_joined"
            # The here-string's newline, after the last separator
            unset -v '__bu_sa_arr[-1]'
        fi
        unset -n __bu_sa_arr
    done
}

# *Description*:
# Tab backend `fzf-cheap`: the fzf dropdown, without placing it under the word
# being completed.
#
# Before a `bind -x` handler runs, bash clears the prompt row, and redraws it
# when the handler returns. `fzf --height` starts on the cursor row and puts
# the cursor back there when it exits, so there is nothing to save, measure or
# restore: no stty or tput call, no cursor-position query (a round trip to the
# terminal, over the network on ssh), no prompt rendering, no sed, file or ls
# decoration. The command line is shown as fzf's prompt instead; no preview
# pane. One fzf and one sort process per Tab, plus whatever the completion
# function itself runs.
#
# This is a readline binding function.
__bu_bind_fzf_cheap_tab_autocomplete()
{
    local command_line_front=${READLINE_LINE:0:$READLINE_POINT}
    local command_line_back=${READLINE_LINE:$READLINE_POINT}
    local delimiter=$'\x01'

    local -a command_line=()
    local command_name=
    local environment_vars=
    local command_line_options_colored=
    local command_line_front_before_pipe=
    local command_line_back_no_operator=
    __bu_autocomplete_tab_parse_line "$command_line_front" "$command_line_back"

    local BU_COMPREPLY_HINT=
    local -a BU_COMPREPLY_METADATA=()
    local completion_func_has_ansi_colors=false
    local is_nospace=false
    local is_dynamic_nospace=false
    local is_filenames=false
    __bu_autocomplete_tab_collect
    case "$?" in
    0)
        ;;
    1)
        bu_log_err "bu_autocomplete_get_autocompletions ${command_line[0]} ... failed"
        return 1
        ;;
    *)
        # Printed where the prompt was; bash redraws the prompt below it
        if [[ -n "$BU_COMPREPLY_HINT" ]]
        then
            printf "%s\n" "${BU_TPUT_VSCODE_YELLOW}Hint:${BU_TPUT_RESET} ${BU_COMPREPLY_HINT}"
        fi
        return 0
        ;;
    esac

    local quote_prefix=
    local query_word=${command_line[-1]}
    __bu_autocomplete_quote_prefix "$query_word"
    quote_prefix=${BU_RET[0]}
    query_word=${BU_RET[1]}

    # The line in front of the cursor word stands in for the prompt
    local fzf_prompt=${command_line_front:0:${#command_line_front}-${#command_line[-1]}}
    local -r max_prompt_len=$(( ${COLUMNS:-80} / 2 ))
    if ((${#fzf_prompt} > max_prompt_len))
    then
        fzf_prompt=…${fzf_prompt:${#fzf_prompt}-max_prompt_len+1}
    fi

    local fzf_opts=(
        --exit-0
        --select-1
        --reverse
        --height 20% --min-height 14
        --extended --exact -i
        --cycle
        --no-sort
        --sync
        --bind tab:accept
        --prompt "$fzf_prompt"
        --query "$query_word"
    )

    if [[ -n "$BU_COMPREPLY_HINT" ]]
    then
        fzf_opts+=(--header "Hint: $BU_COMPREPLY_HINT")
    fi

    local is_ansi=$completion_func_has_ansi_colors
    if "$BU_AUTOCOMPLETE_BIND_FZF_DISPLAY_METADATA" && ((${#BU_COMPREPLY_METADATA[@]})) && ((${#COMPREPLY[@]} < 2000))
    then
        # Metadata goes in a second field, aligned on the longest candidate
        local -a compreply_plain=("${COMPREPLY[@]}")
        if "$is_ansi"
        then
            __bu_autocomplete_strip_ansi_arrays compreply_plain
        fi
        local -a metadata=("${BU_COMPREPLY_METADATA[@]//$'\n'/ }")
        metadata=("${metadata[@]//'\n'/ }")
        local i
        local width=0
        for i in "${!compreply_plain[@]}"
        do
            if ((${#compreply_plain[i]} > width))
            then
                width=${#compreply_plain[i]}
            fi
        done
        width=$(( width + 2 ))
        if ((width > ${#__BU_PADDING_TABLE[@]} - 1))
        then
            width=$(( ${#__BU_PADDING_TABLE[@]} - 1 ))
        fi
        local pad
        for i in "${!compreply_plain[@]}"
        do
            pad=$(( width - ${#compreply_plain[i]} ))
            COMPREPLY[i]=${COMPREPLY[i]}${delimiter}${__BU_PADDING_TABLE[pad > 1 ? pad : 1]}${metadata[i]:-}
        done
        fzf_opts+=(
            --delimiter "$delimiter"
            --nth 1
            --with-nth 1,2
        )
        is_ansi=true
    fi

    if "$is_ansi"
    then
        fzf_opts+=(--ansi)
    fi

    bu_list_join , "${__BU_AUTOCOMPLETE_FZF_COLORS[@]}"
    fzf_opts+=(--color=dark,"$BU_RET")

    local selected_command
    if selected_command=$(
        if ((${#COMPREPLY[@]} > 10000))
        then
            printf "%s\n" "${COMPREPLY[@]}" | __bu_fzf "${fzf_opts[@]}"
        else
            printf "%s\n" "${COMPREPLY[@]}" | sort --unique | __bu_fzf "${fzf_opts[@]}"
        fi
    ) && [[ -n "$selected_command" ]]
    then
        selected_command=${selected_command%%"${delimiter}"*}
        __bu_autocomplete_tab_insert "${quote_prefix}${selected_command}"
    fi
}

# *Description*:
# Append descriptions to readline completion candidates, the way cobra's bash
# completion does: `word  (description)`, the words padded so the descriptions
# line up, the descriptions cut to fit `$COLUMNS`.
#
# With several candidates readline inserts only their common prefix, which
# ends before the padding of the shortest word, so a description is never
# inserted. A single candidate is left bare, since readline inserts it whole.
#
# *Params*: None
#
# *Globals*:
# - `COMPREPLY`: plain-text candidates, modified in place
# - `BU_COMPREPLY_METADATA`: plain-text descriptions, parallel to `COMPREPLY`
__bu_autocomplete_readline_describe()
{
    local -i n=${#COMPREPLY[@]}
    if ((n < 2))
    then
        return 0
    fi

    local -i i
    local -i longest=0
    local has_description=false
    for ((i = 0; i < n; i++))
    do
        if ((${#COMPREPLY[i]} > longest))
        then
            longest=${#COMPREPLY[i]}
        fi
        if [[ -n "${BU_COMPREPLY_METADATA[i]:-}" ]]
        then
            has_description=true
        fi
    done
    if ! "$has_description"
    then
        return 0
    fi

    local -i columns=${COLUMNS:-80}
    local -i room
    local word description
    for ((i = 0; i < n; i++))
    do
        description=${BU_COMPREPLY_METADATA[i]:-}
        if [[ -z "$description" ]]
        then
            continue
        fi
        description=${description//$'\n'/ }
        description=${description//'\n'/ }
        word=${COMPREPLY[i]}
        # 4 = the two spaces and the parentheses
        room=$(( columns - longest - 4 ))
        if ((room > 8 && longest - ${#word} < ${#__BU_PADDING_TABLE[@]}))
        then
            word+=${__BU_PADDING_TABLE[longest - ${#word}]}
        else
            # Too narrow to align: give the description the room instead
            room=$(( columns - ${#word} - 4 ))
        fi
        if ((room > 0))
        then
            if ((${#description} > room))
            then
                description=${description:0:room-1}…
            fi
            COMPREPLY[i]="$word  ($description)"
        fi
    done
}

# The line handed from `__bu_bind_readline_tab_prepare` to
# `__bu_autocomplete_readline_stash_func` (its words, as
# `__bu_autocomplete_tab_parse_line` split them), and the compspec swapped out
declare -a -g __BU_AUTOCOMPLETE_RL_STASH_COMMAND_LINE=()
declare -g __BU_AUTOCOMPLETE_RL_STASH_BEFORE_PIPE=
declare -g __BU_AUTOCOMPLETE_RL_STASH_IS_SET=false
declare -g __BU_AUTOCOMPLETE_RL_STASH_FRONT=
declare -g __BU_AUTOCOMPLETE_RL_SWAPPED_COMMAND=
declare -g __BU_AUTOCOMPLETE_RL_SWAPPED_SPEC=

# Internal key sequences of the readline backend's Tab macro, the readline
# command the second one is bound to, and the line it last ran on
declare -g __BU_AUTOCOMPLETE_RL_PREPARE_KEYSEQ='\C-x\C-_t'
declare -g __BU_AUTOCOMPLETE_RL_COMPLETE_KEYSEQ='\C-x\C-_c'
declare -g __BU_AUTOCOMPLETE_RL_LOG_KEYSEQ='\C-x\C-_l'
declare -g __BU_AUTOCOMPLETE_RL_COMPLETE_ACTION=complete
declare -g __BU_AUTOCOMPLETE_RL_LAST_LINE=
declare -g __BU_AUTOCOMPLETE_RL_LAST_POINT=

# Where the completion function collects the engine's log output and stderr,
# for `__bu_bind_readline_tab_print_log` to print
declare -g __BU_AUTOCOMPLETE_RL_LOG_FILE=${BU_TMP_DIR:-/tmp}/readline-tab.$$

# *Description*:
# Bind a key sequence to a `bind -x` handler, through `__bu_bind_x_run` where
# bash needs it (see `BU_BIND_X_NEEDS_TTY_GUARD`).
#
# *Params*:
# - `$1`: Key sequence, in `bind` notation
# - `$2`: Handler function
__bu_autocomplete_bind_x()
{
    if "$BU_BIND_X_NEEDS_TTY_GUARD"
    then
        bind -x '"'"$1"'": __bu_bind_x_run '"$2"
    else
        bind -x '"'"$1"'": "'"$2"'"'
    fi
}

# *Description*:
# Give back the compspec `__bu_bind_readline_tab_prepare` swapped out, if any.
__bu_autocomplete_readline_restore_spec()
{
    if [[ -z "$__BU_AUTOCOMPLETE_RL_SWAPPED_COMMAND" ]]
    then
        return 0
    fi
    if [[ -n "$__BU_AUTOCOMPLETE_RL_SWAPPED_SPEC" ]]
    then
        eval "$__BU_AUTOCOMPLETE_RL_SWAPPED_SPEC"
    else
        complete -r -- "$__BU_AUTOCOMPLETE_RL_SWAPPED_COMMAND" 2>/dev/null
    fi
    __BU_AUTOCOMPLETE_RL_SWAPPED_COMMAND=
    __BU_AUTOCOMPLETE_RL_SWAPPED_SPEC=
    return 0
}

# *Description*:
# Whether all the paths in `COMPREPLY` are in the same directory, going by
# their text alone. A trailing slash does not count.
#
# *Params*: None
#
# *Returns*:
# - Exit code: 0 when they are, 1 when not
__bu_autocomplete_is_one_directory()
{
    local entry
    local parent
    local first_parent=
    local is_first=true
    for entry in "${COMPREPLY[@]}"
    do
        entry=${entry%/}
        parent=
        if [[ "$entry" == */* ]]
        then
            parent=${entry%/*}/
        fi
        if "$is_first"
        then
            first_parent=$parent
            is_first=false
        elif [[ "$parent" != "$first_parent" ]]
        then
            return 1
        fi
    done
    return 0
}

# *Description*:
# Run the completion engine on the line in the caller's `command_line` and
# turn its candidates into what readline takes.
#
# *Params*: None
#
# *Returns*:
# - Exit code: 0 with candidates (or a hint), 1 when the command's own
#   compspec should run instead
# - `${COMPREPLY[@]}`: The candidates, with descriptions
# - The caller's `compopt_options`: Options for `compopt -o`
__bu_autocomplete_readline_collect()
{
    local BU_COMPREPLY_HINT=
    local -a BU_COMPREPLY_METADATA=()
    local completion_func_has_ansi_colors=false
    local is_nospace=false
    local is_dynamic_nospace=false
    local is_filenames=false
    __bu_autocomplete_tab_collect_plain
    case "$?" in
    0)
        # Paths without `compopt -o filenames`: the same test the engine
        # uses before it adds file metadata
        if ! "$is_filenames" && [[ -e "${COMPREPLY[0]}" && -e "${COMPREPLY[-1]}" ]]
        then
            if __bu_autocomplete_is_one_directory
            then
                is_filenames=true
            else
                # Readline lists only the last component of a filename, which
                # does not tell a/commands from b/commands. Without
                # `filenames` it does not quote what it inserts either.
                __bu_autocomplete_quote_prefix "${command_line[-1]}"
                if [[ -z "${BU_RET[0]}" ]]
                then
                    mapfile -t COMPREPLY < <(printf '%q\n' "${COMPREPLY[@]}")
                fi
            fi
        fi
        if "$is_filenames"
        then
            # The engine ends directories with a slash; readline adds its own
            # (mark-directories), when listing as well
            local i
            for i in "${!COMPREPLY[@]}"
            do
                if [[ "${COMPREPLY[i]}" == ?*/ ]]
                then
                    COMPREPLY[i]=${COMPREPLY[i]%/}
                fi
            done
        elif "$BU_AUTOCOMPLETE_BIND_FZF_DISPLAY_METADATA"
        then
            __bu_autocomplete_readline_describe
        fi
        ;;
    2)
        if [[ -z "$BU_COMPREPLY_HINT" ]]
        then
            return 1
        fi
        # Readline lists both entries and inserts nothing: their common
        # prefix is empty
        COMPREPLY=("Hint: $BU_COMPREPLY_HINT" $'\xC2\xA0')
        ;;
    *)
        return 1
        ;;
    esac

    if "$is_filenames"
    then
        compopt_options+=(filenames)
    fi
    # As in __bu_autocomplete_tab_insert: a nospace from the compspec itself
    # holds only for words that need a suffix
    if "$is_dynamic_nospace" \
        || { "$is_nospace" && ((${#COMPREPLY[@]} == 1)) && [[ "${COMPREPLY[0]: -1}" = [/=:@] ]]; }
    then
        compopt_options+=(nospace)
    fi
    return 0
}

# *Description*:
# Print the candidates Tab would offer for a command line, for callers with no
# readline and no terminal (editors, language servers). Runs the same engine
# as the Tab backends, without colour, and never writes to `/dev/tty`: the
# engine's log lines go to stderr.
#
# *Params*:
# - `$@`: Words of the command line, the cursor at the end of the last one. An
#   empty last word is the cursor after a space; no words is one empty word.
#
# *Returns*:
# - stdout: `==BEGIN AUTOCOMPLETE==`, one candidate per line
#   (`candidate<TAB>metadata` when there is metadata), `==END AUTOCOMPLETE==`;
#   the two sentinel lines are printed even when there is no candidate
# - Exit code: 0 with candidates, 2 when there are none, 1 when the engine
#   failed
#
# @example
# ```bash
# bu_get_completion_candidates bu get-command ""  # get-command's options
# bu_get_completion_candidates b                  # command names
# ```
bu_get_completion_candidates()
{
    # The engine is written for errexit, nounset and pipefail off, as the CLI
    # wrapper runs commands. Save and restore them by hand: `local -` does
    # not restore pipefail before Bash 5.0.
    local -A __bu_cli_caller_opts=()
    __bu_cli_shell_opts_enter
    local -a command_line=("$@")
    if ((!${#command_line[@]}))
    then
        command_line=("")
    fi
    local -a COMPREPLY=()
    local BU_COMPREPLY_HINT=
    local -a BU_COMPREPLY_METADATA=()
    local completion_func_has_ansi_colors=false
    local is_nospace=false
    local is_dynamic_nospace=false
    local is_filenames=false
    local rc=0
    local i
    # stdout is a pipe, not the terminal
    local BU_TPUT_COLORS=0
    # As in __bu_autocomplete_readline_stash_func: when called from a
    # completion function, the engine must not take itself for it, nor change
    # that completion's options
    local COMP_LINE COMP_POINT COMP_WORDS COMP_CWORD COMP_TYPE COMP_KEY
    unset -v COMP_LINE COMP_POINT COMP_WORDS COMP_CWORD COMP_TYPE COMP_KEY
    local __BU_COMPOPT_RECORD_ONLY=true
    # The engine logs to /dev/tty while it completes
    local __BU_LOG_AUTOCOMPLETE_OUT=/dev/stderr

    __bu_autocomplete_tab_collect_plain || rc=$?

    printf '%s\n' '==BEGIN AUTOCOMPLETE=='
    for i in "${!COMPREPLY[@]}"
    do
        if [[ -n "${BU_COMPREPLY_METADATA[i]:-}" ]]
        then
            printf '%s\t%s\n' "${COMPREPLY[i]}" "${BU_COMPREPLY_METADATA[i]}"
        else
            printf '%s\n' "${COMPREPLY[i]}"
        fi
    done
    printf '%s\n' '==END AUTOCOMPLETE=='
    __bu_cli_shell_opts_leave "$rc"
}

# *Description*:
# Compspec function that `__bu_bind_readline_tab_prepare` puts on the command
# being completed for one readline `complete` (or `possible-completions`). It
# puts the original compspec back, runs the engine on the line the handler
# stashed, and hands readline the candidates.
#
# The engine runs here rather than in the handler because bash blanks the
# line for as long as a `bind -x` handler runs, and leaves it on screen while
# a completion function does.
#
# Called for any other completion (the stash is used once, and must belong to
# this line), or when the engine has nothing to add, it returns 124: the
# compspec changed, so bash restarts completion with the original one.
#
# Readline does not redraw the line after a completion function, so nothing
# here may write to the terminal: the engine's log output and stderr go to
# `__BU_AUTOCOMPLETE_RL_LOG_FILE`, and the last key sequence of the Tab macro
# is bound to `__bu_bind_readline_tab_print_log` when there is any.
#
# *Params*:
# - `$2`: The text readline completes. Readline starts a word after any
#   COMP_WORDBREAKS character (`--format=js` completes `js`) and after an
#   opening quote, while the engine completes whole words: the part in front
#   is dropped, as it stays on the line.
__bu_autocomplete_readline_stash_func()
{
    __bu_autocomplete_readline_restore_spec
    if ! "$__BU_AUTOCOMPLETE_RL_STASH_IS_SET" \
        || [[ "$__BU_AUTOCOMPLETE_RL_STASH_FRONT" != *"${COMP_LINE:0:COMP_POINT}" ]]
    then
        __BU_AUTOCOMPLETE_RL_STASH_IS_SET=false
        return 124
    fi
    __BU_AUTOCOMPLETE_RL_STASH_IS_SET=false

    local text=$2
    local -a command_line=("${__BU_AUTOCOMPLETE_RL_STASH_COMMAND_LINE[@]}")
    local command_line_front_before_pipe=$__BU_AUTOCOMPLETE_RL_STASH_BEFORE_PIPE
    local -a compopt_options=()
    local rc=0
    # Bash's own completion variables describe this function's call, and would
    # make everything the engine runs believe it runs as a completion function
    # (bu_env_is_in_autocomplete)
    local COMP_LINE COMP_POINT COMP_WORDS COMP_CWORD COMP_TYPE COMP_KEY
    unset -v COMP_LINE COMP_POINT COMP_WORDS COMP_CWORD COMP_TYPE COMP_KEY

    # Locals, so a Ctrl-C in the engine cannot leave them set
    local __BU_LOG_AUTOCOMPLETE_OUT=$__BU_AUTOCOMPLETE_RL_LOG_FILE
    local __BU_COMPOPT_RECORD_ONLY=true
    : >"$__BU_AUTOCOMPLETE_RL_LOG_FILE"
    __bu_autocomplete_readline_collect 2>>"$__BU_AUTOCOMPLETE_RL_LOG_FILE" || rc=$?
    __BU_COMPOPT_RECORD_ONLY=false
    if [[ -s "$__BU_AUTOCOMPLETE_RL_LOG_FILE" ]]
    then
        __bu_autocomplete_bind_x "$__BU_AUTOCOMPLETE_RL_LOG_KEYSEQ" __bu_bind_readline_tab_print_log
    fi
    if ((rc))
    then
        COMPREPLY=()
        return 124
    fi

    local word=${command_line[-1]}
    if ((${#word} > ${#text}))
    then
        local prefix=${word:0:${#word}-${#text}}
        COMPREPLY=("${COMPREPLY[@]#"$prefix"}")
    fi

    local option
    for option in "${compopt_options[@]}"
    do
        compopt -o "$option"
    done
    return 0
}

# *Description*:
# Print what the readline backend's completion function collected in
# `__BU_AUTOCOMPLETE_RL_LOG_FILE`, then unbind itself. Bash redraws the line
# after a `bind -x` handler, so the output ends up above the prompt.
#
# This is a readline binding function.
__bu_bind_readline_tab_print_log()
{
    local -a lines=()
    mapfile -t lines <"$__BU_AUTOCOMPLETE_RL_LOG_FILE"
    : >"$__BU_AUTOCOMPLETE_RL_LOG_FILE"
    if ((${#lines[@]}))
    then
        printf '%s\n' "${lines[@]}" >&2
    fi
    bind '"'"$__BU_AUTOCOMPLETE_RL_LOG_KEYSEQ"'": ""'
    return 0
}

# *Description*:
# Tab backend `readline`: readline's own completion, fed by BashTab's engine so
# the candidates carry descriptions.
#
# Tab is bound to a macro of three internal key sequences:
# 1. this `bind -x` handler: it parses the line, stashes its words, then
#    points the command's compspec at `__bu_autocomplete_readline_stash_func`;
# 2. readline's `complete`, which calls that function: it runs the engine on
#    the stashed words and adds the descriptions;
# 3. nothing (an empty macro), unless that function bound it to print the
#    engine's log output.
# Bash blanks the line while a `bind -x` handler runs, so the handler does as
# little as it can. Readline does the rest as it always does: common-prefix
# insertion, the list of candidates (show-all-if-ambiguous,
# completion-query-items, ...), quoting, directory slashes. The only process
# started besides the completion functions' own is the subshell reading the
# command's compspec.
#
# A second Tab on an unchanged line lists the candidates. Readline's
# `complete` does that only when the command before it was `complete` too,
# which is never so in the macro, so this handler binds the second key
# sequence to `possible-completions` for that Tab instead.
#
# Command names (the first word) are left to readline. So are filename
# completions, which get no descriptions: readline shows a filename's last
# path component only, and would show the description alone. Its own
# colored-stats / visible-stats settings mark the file types.
#
# This is a readline binding function.
__bu_bind_readline_tab_prepare()
{
    __bu_autocomplete_readline_restore_spec
    __BU_AUTOCOMPLETE_RL_STASH_IS_SET=false

    local action=complete
    if [[ "$READLINE_LINE" == "$__BU_AUTOCOMPLETE_RL_LAST_LINE" && "$READLINE_POINT" == "$__BU_AUTOCOMPLETE_RL_LAST_POINT" ]]
    then
        action=possible-completions
    fi
    __BU_AUTOCOMPLETE_RL_LAST_LINE=$READLINE_LINE
    __BU_AUTOCOMPLETE_RL_LAST_POINT=$READLINE_POINT
    if [[ "$action" != "$__BU_AUTOCOMPLETE_RL_COMPLETE_ACTION" ]]
    then
        bind '"'"$__BU_AUTOCOMPLETE_RL_COMPLETE_KEYSEQ"'": '"$action"
        __BU_AUTOCOMPLETE_RL_COMPLETE_ACTION=$action
    fi

    local command_line_front=${READLINE_LINE:0:$READLINE_POINT}
    local command_line_back=${READLINE_LINE:$READLINE_POINT}

    local -a command_line=()
    local command_name=
    local environment_vars=
    local command_line_options_colored=
    local command_line_front_before_pipe=
    local command_line_back_no_operator=
    __bu_autocomplete_tab_parse_line "$command_line_front" "$command_line_back"
    if ((${#command_line[@]} < 2))
    then
        return 0
    fi

    __BU_AUTOCOMPLETE_RL_STASH_COMMAND_LINE=("${command_line[@]}")
    __BU_AUTOCOMPLETE_RL_STASH_BEFORE_PIPE=$command_line_front_before_pipe
    __BU_AUTOCOMPLETE_RL_STASH_FRONT=$command_line_front
    __BU_AUTOCOMPLETE_RL_STASH_IS_SET=true

    __BU_AUTOCOMPLETE_RL_SWAPPED_COMMAND=${command_line[0]}
    __BU_AUTOCOMPLETE_RL_SWAPPED_SPEC=$(complete -p -- "${command_line[0]}" 2>/dev/null) || __BU_AUTOCOMPLETE_RL_SWAPPED_SPEC=
    complete -F __bu_autocomplete_readline_stash_func -- "${command_line[0]}"
    return 0
}

# *Description*:
# Tree-sitter powered fzf autocomplete implementation.
# Uses the tree-sitter-bash daemon for accurate cursor-position tracking,
# range-based replacement (LSP TextEdit style), and context-aware completion.
__bu_bind_fzf_autocomplete_impl_ts()
{
    local command_line_front=$1
    local command_line_back=$2
    local move_cursor_to_end=$3
    local fzf_dynamic_reload=${4:-false}
    local use_tab_to_confirm=${5:-false}

    local cursor_offset=${#command_line_front}

    # Parse with tree-sitter daemon
    bu_ts_parse "$cursor_offset" "$command_line_front" || {
        # Fall back to built-in parser if tree-sitter fails
        __bu_bind_fzf_autocomplete_impl_legacy "$@"
        return
    }

    local original=${BU_TS_RESULT[original]}
    local pipe_before=${BU_TS_RESULT[pipeBefore]}
    local pipe_after=${BU_TS_RESULT[pipeAfter]}
    local cmd_name=${BU_TS_RESULT[cmdName]}
    local complete_kind=${BU_TS_RESULT[cursor,completeKind]}
    local replace_start=${BU_TS_RESULT[cursor,replaceStart]}
    local replace_end=${BU_TS_RESULT[cursor,replaceEnd]}

    # Build command_line array from cmdWords (unit-separator delimited)
    local -a command_line=()
    local _saved_ifs=$IFS
    IFS=$''
    if [[ -n "${BU_TS_RESULT[cmdWords]}" ]]; then
        command_line=(${BU_TS_RESULT[cmdWords]})
    else
        command_line=("")
    fi
    IFS=$_saved_ifs
    # Bash drops trailing empty fields; restore if original ends with space
    if [[ "${original:${#original}-1}" = ' ' ]]; then
        command_line+=("")
    fi

    tput sc
    local oldstty=$(stty -g </dev/tty)
    __bu_terminal_get_pos2 "$oldstty"
    local row_start=${BU_RET[0]}

    # strip kitty OSC 133 shell-integration sequences which contain $? that
    # @P would expand, corrupting them into visible garbage.
    local ps1_clean=$(sed -E 's/\\e\\]133;[^\\]*(\\a|\\e\\)//g' <<<"$PS1")
    local ps1_clean_last_row=${ps1_clean##*$'\n'}
    # Now @P-expand the cleaned prompt and take the last line (after last \n → real newline)
    local ps1_expanded="${ps1_clean_last_row@P}"
    local ps1_last_row="${ps1_expanded##*$'\n'}"
    printf "%s" "$ps1_last_row" # | tee /tmp/bashtab_prompt_ts.raw
    #echo "" >> /tmp/bashtab_prompt_ts.raw

    # Compute visible prompt width.  Strip all ANSI escape sequences from
    # the already-rendered string: CSI (ESC [ ... letter), OSC (ESC ] ... BEL).
    local ps1_noesc=$(__bu_autocomplete_strip_ansi -e 's/\\\[([^\\]*([^\\]\]|\\[^]])?)*\\\]//g' <<<"$ps1_clean_last_row")
    local ps1_noesc_rendered="${ps1_noesc@P}"
    # @P turns \n into a newline and can introduce escapes (${color},
    # $(tput ...) outside \[ \]): measure only the last rendered row, stripped.
    ps1_noesc_rendered=$(__bu_autocomplete_strip_ansi <<<"${ps1_noesc_rendered##*$'\n'}")
    local col_with_ps1=$((${#ps1_noesc_rendered} % COLUMNS))

    # bu_log_tty "Len:$col_with_ps1|$ps1_noesc|$ps1_clean_last_row|"

    # Print the full command line with syntax highlighting (IDE-style preview)
    # Build the text already typed between command name and the word being completed
    local prefix_end=${#pipe_before}
    if [[ -n "${BU_TS_RESULT[envVars]}" ]]; then
        prefix_end=$((prefix_end + ${#BU_TS_RESULT[envVars]} + 1))
    fi
    prefix_end=$((prefix_end + ${#cmd_name}))
    # When cursor is at end of line, replaceStart/End are both 0; use cursor offset
    local effective_start=$replace_start
    local effective_end=$replace_end
    if (( effective_start == 0 && effective_end == 0 )); then
        effective_start=$cursor_offset
        effective_end=$cursor_offset
    fi
    local already_typed=""
    if (( effective_start > prefix_end )); then
        already_typed="${original:prefix_end:effective_start-prefix_end}"
    fi
    local completing_word=""
    # Only show completing word if it starts after the command name
    if (( effective_end > effective_start && effective_start >= prefix_end )); then
        completing_word="${original:effective_start:effective_end-effective_start}"
    fi

    # Build displayed back portion (first word in red, rest in grey)
    local back_first=${command_line_back%%[[:space:]]*}
    local back_rest=${command_line_back:${#back_first}}
    local displayed_back=${BU_TPUT_RED}${back_first}${BU_TPUT_RESET}${BU_TPUT_GREY}${back_rest}${BU_TPUT_RESET}

    printf "%s%s%s%s%s%s" \
        "${BU_TPUT_GREY}${pipe_before}${BU_TPUT_RESET}" \
        "${BU_TPUT_VSCODE_GREEN}${BU_TS_RESULT[envVars]}${BU_TPUT_RESET}" \
        "${BU_TPUT_VSCODE_YELLOW}${cmd_name}${BU_TPUT_RESET}" \
        "${already_typed}" \
        "${BU_TPUT_VSCODE_RED}${completing_word}${BU_TPUT_BLUE}${BU_TPUT_UNDERLINE}?${BU_TPUT_RESET}" \
        "$displayed_back"

    # --- Generate completions based on the kind of node at cursor ---
    COMPREPLY=()
    local BU_COMPREPLY_METADATA=()
    local BU_COMPREPLY_HINT=
    local BU_RET_MAP=()
    local is_ansi=false
    local is_range_replace=false

    case "$complete_kind" in
    dollar_word|dollar_brace)
        # Variable expansion: complete variable names (range-based)
        is_range_replace=true
        local cur_text=${BU_TS_RESULT[cursor,replaceText]}
        local var_name=${cur_text#\$}
        var_name=${var_name#\{}
        if [[ "$complete_kind" == "dollar_brace" ]]; then
            COMPREPLY=($(compgen -A variable -P "\${" -S "}" -- "$var_name"))
        else
            COMPREPLY=($(compgen -A variable -P "\$" -- "$var_name"))
        fi
        ;;
    *)
        # Generic completion via bash completion system (whole-word replacement)
        bu_autocomplete_initialize_current_completion_options "${command_line[0]}"
        if ((${#command_line[@]} > 1)); then
            bu_autocomplete_initialize_current_completion_options "${command_line[0]}"
        else
            BU_COMPOPT_CURRENT_COMPLETION_OPTIONS=()
            BU_COMPOPT_DYNAMIC_COMPLETION_OPTIONS=()
        fi
        bu_autocomplete_get_autocompletions --accept-ansi-colors "${command_line[@]}"
        is_ansi=${BU_RET_MAP[has_ansi_colors]:-false}
        ;;
    esac

    if (( ${#COMPREPLY[@]} == 0 )) && [[ -z "$BU_COMPREPLY_HINT" ]]; then
        tput rc
        return 0
    fi

    local is_nospace=false
    local is_dynamic_nospace=false
    local is_filenames=false
    if ((${#command_line[@]} > 1)); then
        [[ "${BU_COMPOPT_CURRENT_COMPLETION_OPTIONS[nospace]}" = -o ]] && is_nospace=true
        [[ "${BU_COMPOPT_DYNAMIC_COMPLETION_OPTIONS[nospace]}" = -o ]] && is_dynamic_nospace=true
        [[ "${BU_COMPOPT_CURRENT_COMPLETION_OPTIONS[filenames]}" = -o || "${BU_COMPOPT_DYNAMIC_COMPLETION_OPTIONS[filenames]}" = -o ]] && is_filenames=true
    fi

    # --- Enrich preview from external command --help / fig specs (TS path) ---
    local _help_should_preview_ts=false
    if "$BU_AUTOCOMPLETE_BIND_FZF_DISPLAY_METADATA" && bu_symbol_is_function __bu_help_enrich_preview
    then
        __bu_help_enrich_preview COMPREPLY BU_COMPREPLY_METADATA "${command_line[@]}"
        _help_should_preview_ts=$BU_RET
    fi

    # --- fzf display setup ---
    __bu_terminal_get_pos2 "$oldstty"
    local row_before_fzf=${BU_RET[0]}

    local fzf_opts=(
        --exit-0
        --select-1
        --reverse
        --height 20% --min-height 14
        --extended --exact -i
        --cycle
        --no-sort
        --sync
    )

    # --- Width & metadata calculations (shared with non-TS path) ---
    local base_width=60
    local bu_compreply_metadata_no_ansi=()
    local show_preview=false

    # Force preview when --help descriptions are available for external commands
    if [[ "${_help_should_preview_ts:-false}" == true ]]
    then
        show_preview=true
    fi

    if "$BU_AUTOCOMPLETE_BIND_FZF_DISPLAY_METADATA" && (("${#BU_COMPREPLY_METADATA[@]}" > 0)) && ((${#COMPREPLY[@]} < 2000)); then
        mapfile -t bu_compreply_metadata_no_ansi < <(__bu_autocomplete_strip_ansi -e 's/\\n/ /g' < <(printf "%s\n" "${BU_COMPREPLY_METADATA[@]}"))
        local _ts_total=0 _ts_i
        for ((_ts_i=0; _ts_i < ${#bu_compreply_metadata_no_ansi[@]}; _ts_i++)); do
            : $((_ts_total+=${#bu_compreply_metadata_no_ansi[_ts_i]}))
        done
        local _ts_avg=$(( _ts_total / ${#bu_compreply_metadata_no_ansi[@]} ))
        base_width=$(( base_width > _ts_avg + 30 ? base_width : _ts_avg + 30 ))
        base_width=$(( base_width > ${#__BU_PADDING_TABLE[@]} ? ${#__BU_PADDING_TABLE[@]} : base_width ))
        for ((_ts_i=0; _ts_i < ${#bu_compreply_metadata_no_ansi[@]}; _ts_i++)); do
            if (( base_width < ${#bu_compreply_metadata_no_ansi[_ts_i]} )); then
                show_preview=true; break
            fi
        done
    fi

    local preview_window_size=0
    if "$show_preview"; then
        preview_window_size=40
    fi

    # Anchor under the completing word
    local _fw_replace_len=${BU_TS_RESULT[cursor,replaceEnd]}
    _fw_replace_len=$((_fw_replace_len - ${BU_TS_RESULT[cursor,replaceStart]}))
    (( _fw_replace_len < 0 )) && _fw_replace_len=0
    local _fw_anchor=$(( (col_with_ps1 - 2 + READLINE_POINT - _fw_replace_len) % COLUMNS ))
    (( _fw_anchor < 0 )) && _fw_anchor=0
    __bu_fzf_compute_dimensions "$COLUMNS" "$_fw_anchor" "$_fw_replace_len" "$base_width" "$preview_window_size"
    local left_pos=${BU_RET[0]}
    local right_margin=${BU_RET[1]}
    local box_length=${BU_RET[2]}

    fzf_opts+=(--margin "0,$right_margin,0,$left_pos")

    # Preserve a typed opening quote across whole-word replacement (same as the
    # non-TS path): candidates can't carry the quote through compgen -W, and a
    # leading `'` would be misread by fzf as an extended-search operator.
    local quote_prefix=
    local query_word=${BU_TS_RESULT[cursor,replaceText]}
    __bu_autocomplete_quote_prefix "$query_word"
    quote_prefix=${BU_RET[0]}
    query_word=${BU_RET[1]}
    fzf_opts+=(--query "$query_word")

    if [[ -n "$BU_COMPREPLY_HINT" ]]; then
        fzf_opts+=(--header "Hint: $BU_COMPREPLY_HINT")
    fi

    local fzf_colors=(
        'fg:#569CD6' 'bg:#1F1F1F' 'hl:#C586C0' 'fg+:#9CDCFE'
        'hl+:#D16969' 'header:#DCDCAA' 'prompt:#DCDCAA' 'info:#B5CEA8'
        'pointer:#CCCCCC' 'border:#CCCCCC' 'gutter:#1F1F1F'
        'preview-fg:-1' 'preview-bg:-1'
    )
    bu_list_join , "${fzf_colors[@]}"
    fzf_opts+=(--color=dark,"$BU_RET")

    if "$use_tab_to_confirm"; then
        fzf_opts+=(--bind "tab:accept")
    fi

    # Format metadata alongside completions (same as non-TS path)
    local delimiter=$'\x01'
    if "$BU_AUTOCOMPLETE_BIND_FZF_DISPLAY_METADATA" && (("${#BU_COMPREPLY_METADATA[@]}")) && ((${#COMPREPLY[@]} < 2000)); then
        local _md_i _md_pad _md_min_pad=1
        # Save colored copy before __ANSI__ escape (used for inline display)
        local -a bu_compreply_metadata_colored=("${BU_COMPREPLY_METADATA[@]}")
        # https://github.com/junegunn/fzf/issues/4626
        BU_COMPREPLY_METADATA=("${BU_COMPREPLY_METADATA[@]//$'\E'/'__ANSI__'}")
        if ! "$is_ansi"; then
            local _md_trim
            for _md_i in "${!bu_compreply_metadata_no_ansi[@]}"; do
                _md_trim=$((box_length - ${#COMPREPLY[_md_i]}))
                ((_md_trim < 0)) && _md_trim=0
                bu_compreply_metadata_no_ansi[_md_i]=${bu_compreply_metadata_no_ansi[_md_i]:0:$_md_trim}
                _md_pad=$((box_length - ${#COMPREPLY[_md_i]} - ${#bu_compreply_metadata_no_ansi[_md_i]}))
                COMPREPLY[_md_i]=${COMPREPLY[_md_i]}${delimiter}${__BU_PADDING_TABLE[_md_pad > _md_min_pad ? _md_pad : _md_min_pad]}${bu_compreply_metadata_colored[_md_i]}${delimiter}${BU_COMPREPLY_METADATA[_md_i]}
            done
        else
            local -a _md_stripped
            mapfile -t _md_stripped < <(__bu_autocomplete_strip_ansi < <(printf "%s\n" "${COMPREPLY[@]}"))
            local _md_trim
            for _md_i in "${!bu_compreply_metadata_no_ansi[@]}"; do
                _md_trim=$((box_length - ${#_md_stripped[_md_i]}))
                ((_md_trim < 0)) && _md_trim=0
                bu_compreply_metadata_no_ansi[_md_i]=${bu_compreply_metadata_no_ansi[_md_i]:0:$_md_trim}
                _md_pad=$((box_length - ${#_md_stripped[_md_i]} - ${#bu_compreply_metadata_no_ansi[_md_i]}))
                COMPREPLY[_md_i]=${COMPREPLY[_md_i]}${delimiter}${__BU_PADDING_TABLE[_md_pad > _md_min_pad ? _md_pad : _md_min_pad]}${bu_compreply_metadata_colored[_md_i]}${delimiter}${BU_COMPREPLY_METADATA[_md_i]}
            done
        fi

        fzf_opts+=(
            --delimiter "$delimiter"
            --nth 1
            --with-nth 1,2
        )

        if "$show_preview"; then
            fzf_opts+=(
                --preview="__bu_bind_fzf_autocomplete_impl_display {3}"
                --preview-window=:$preview_window_size:wrap
            )
        fi

        is_ansi=true
    fi

    if "$is_ansi"; then
        fzf_opts+=(--ansi)
    fi

    local selected_command
    if selected_command=$(
        printf "%s
" "${COMPREPLY[@]}" | sort --unique | __bu_fzf "${fzf_opts[@]}"
    ) && [[ -n "$selected_command" ]]; then
        # Strip ANSI color codes from the selection
        # Strip ANSI color codes from the selection (literal ESC via $'\x1b')
        selected_command=$(sed -r $'s/\x1b\\[[0-9;]*[mGK]//g' <<<"$selected_command")
        selected_command=$(sed -r $'s/\x1b\\(B//g' <<<"$selected_command")
        # Strip metadata delimiter from fzf selection (if metadata was shown)
        if "$BU_AUTOCOMPLETE_BIND_FZF_DISPLAY_METADATA" && (("${#BU_COMPREPLY_METADATA[@]}")); then
            selected_command=${selected_command%%"${delimiter}"*}
        fi
        local readline_line
        local readline_point

        if "$is_range_replace"; then
            # --- Range-based replacement (LSP TextEdit) ---
            # Splice: keep text before replaceStart, insert selection, keep after replaceEnd
            readline_line="${original:0:replace_start}${selected_command}${original:replace_end}"
            readline_point=${#readline_line}
        else
            # --- Whole-word replacement (traditional) ---
            command_line[-1]="${quote_prefix}${selected_command}"
            readline_line=${command_line[*]}
            # Remove the last word of command_line_back
            local back_no_op=${command_line_back%%[[:space:]]*}
            back_no_op=${back_no_op%%)*}
            back_no_op=${back_no_op%%;*}
            back_no_op=${back_no_op%%&&*}
            back_no_op=${back_no_op%%|*}
            command_line_back=${command_line_back:${#back_no_op}}
            command_line_back=${command_line_back# }
            if ! "$is_dynamic_nospace" && \
               ! { "$is_filenames" && [[ "${readline_line:${#readline_line}-1}" = / ]]; } && \
               ! { "$is_nospace" && [[ "${readline_line:${#readline_line}-1}" = [/=:@] ]]; } && \
               [[ "${readline_line:${#readline_line}-1}" != ' ' && "${command_line_back:0:1}" != ' ' ]]; then
                readline_line+=' '
            fi
            readline_line=${pipe_before}${readline_line}
            readline_point=${#readline_line}
        fi

        # Append text that was after the cursor
        readline_line+=$command_line_back

        if "$move_cursor_to_end"; then
            readline_point=${#readline_line}
        fi

        READLINE_LINE=$readline_line
        READLINE_POINT=$readline_point
    fi

    __bu_terminal_get_pos2 "$oldstty"
    local row_after_fzf=${BU_RET[0]}
    if ((row_before_fzf == row_after_fzf)); then
        tput rc
    elif ((row_start < row_before_fzf)); then
        tput cuu "$((row_before_fzf - row_start))"
    fi
}

# Fallback: original implementation for when tree-sitter is unavailable
__bu_bind_fzf_autocomplete_impl_legacy()
{
    # This is just a trampoline back to the real function with tree-sitter disabled.
    # We temporarily flip the toggle so the recursive call uses the old path.
    local _saved=$BU_AUTOCOMPLETE_USE_TREE_SITTER
    BU_AUTOCOMPLETE_USE_TREE_SITTER=false
    __bu_bind_fzf_autocomplete_impl "$@"
    BU_AUTOCOMPLETE_USE_TREE_SITTER=$_saved
}

# *Description*:
# Binds fzf to the history of bu command invocations for easy searching.
# This is a readline binding function.
#
# *Params*: None
#
# *Returns*: None
__bu_bind_fzf_history()
{
    touch "$BU_HISTORY"
    local history_result
    if history_result=$(cat "$BU_HISTORY" | fzf --tac --exact +s --sync --header 'bu history')
    then
        READLINE_LINE=$history_result
        READLINE_POINT=${#READLINE_LINE}
    fi
}

bu_autocomplete()
{
    BU_RET=("${autocompletion[@]}")
    case "$1" in
    --no-pop)
        ;;
    --no-pop-fn)
        bu_scope_pop
        ;;
    '')
        bu_scope_pop_function
        ;;
    *)
        bu_log_unrecognized_option "$1"
        ;;
    esac
}

# Requires
# options_finished: Bool
# remaining_options: Array
bu_autocomplete_remaining()
{
    local arg1=
    case "$1" in
    --no-pop|--no-pop-fn)
        arg1=$1
        ;;
    esac

    # shellcheck disable=SC2154
    if "$options_finished" && ((${#remaining_options[@]}))
    then
        autocompletion=("$@")
    fi
    bu_autocomplete "$arg1"
}

# Read with a fixed set of autocompletions
bu_read_word()
{
    BU_RET=
    local reply_name=BU_RET
    local read_args=()
    while (($#))
    do
        case "$1" in
        --prompt) read_args+=(-p "$2 "); shift 2;;
        --reply) reply_name=$2; shift 2;;
        --) shift; break ; ;;
        *) break ;;
        esac
    done
    if (($# <= 100))
    then
        bu_mkdir "$BU_PROC_TMP_DIR"/read
        rm -f "$BU_PROC_TMP_DIR"/read/*
        pushd "$BU_PROC_TMP_DIR"/read &>/dev/null
        touch "$@"
    else
        bu_log_warn "At most 100 autocompletions supported, no autocompletions will be generated"
    fi
    read_args+=("$reply_name")
    read -e -r "${read_args[@]}"

    if (($# <= 100))
    then
        rm -f "$BU_PROC_TMP_DIR"/read/*
        popd &>/dev/null
    fi
}

# This works on Bash 5.2.21 but does not on 4.4
# i.e. even after being disabled, it still shows up
# bind -X | grep -q __bu_bind_fzf_tab_autocomplete
# Hence, to work on older Bash versions, we use a book-keeping variable.
BU_AUTOCOMPLETE_IS_CUSTOM_TAB=false
# The backend Tab is bound to, empty while BashTab Tab is off
BU_AUTOCOMPLETE_ACTIVE_TAB_BACKEND=
# *Description*:
# Bind Tab to BashTab completion.
#
# *Params*:
# - `$1` (optional): Tab backend, one of `fzf`, `fzf-cheap`, `readline`
#   (default: `BU_AUTOCOMPLETE_TAB_BACKEND`). The fzf backends fall back to
#   `readline` when fzf is not installed.
bu_autocomplete_enable_tab()
{
    local backend=${1:-${BU_AUTOCOMPLETE_TAB_BACKEND:-fzf}}
    local handler
    case "$backend" in
    fzf)
        handler=__bu_bind_fzf_tab_autocomplete
        ;;
    fzf-cheap)
        handler=__bu_bind_fzf_cheap_tab_autocomplete
        ;;
    readline)
        handler=__bu_bind_readline_tab_prepare
        ;;
    *)
        bu_log_warn "Unknown Tab backend[$backend], using fzf (choices: fzf fzf-cheap readline)"
        backend=fzf
        handler=__bu_bind_fzf_tab_autocomplete
        ;;
    esac
    if [[ "$backend" == fzf* ]] && ! command -v fzf &>/dev/null
    then
        bu_log_warn "fzf not found, Tab uses the readline backend instead of $backend"
        backend=readline
        handler=__bu_bind_readline_tab_prepare
    fi

    local keyseq='\t'
    if [[ "$backend" == readline ]]
    then
        keyseq=$__BU_AUTOCOMPLETE_RL_PREPARE_KEYSEQ
    fi
    __bu_autocomplete_bind_x "$keyseq" "$handler"
    if [[ "$backend" == readline ]]
    then
        bind '"'"$__BU_AUTOCOMPLETE_RL_COMPLETE_KEYSEQ"'": complete'
        __BU_AUTOCOMPLETE_RL_COMPLETE_ACTION=complete
        bind '"'"$__BU_AUTOCOMPLETE_RL_LOG_KEYSEQ"'": ""'
        bind '"\t": "'"$__BU_AUTOCOMPLETE_RL_PREPARE_KEYSEQ$__BU_AUTOCOMPLETE_RL_COMPLETE_KEYSEQ$__BU_AUTOCOMPLETE_RL_LOG_KEYSEQ"'"'
    fi
    BU_AUTOCOMPLETE_IS_CUSTOM_TAB=true
    BU_AUTOCOMPLETE_ACTIVE_TAB_BACKEND=$backend
    bu_log_info "$backend TAB enabled"
}

bu_autocomplete_disable_tab()
{
    # This works on bash 5.2.21 but doesn't on Bash 4.4
    # bind -r "\t"
    bind '"\t": complete'
    __bu_autocomplete_readline_restore_spec
    BU_AUTOCOMPLETE_IS_CUSTOM_TAB=false
    BU_AUTOCOMPLETE_ACTIVE_TAB_BACKEND=
    bu_log_info "BashTab TAB disabled"
}

bu_autocomplete_toggle_tab()
{
    if "$BU_AUTOCOMPLETE_IS_CUSTOM_TAB"
    then
        bu_autocomplete_disable_tab
    else
        bu_autocomplete_enable_tab
    fi
}

# These autocompletion specs come in useful pretty often

BU_AUTOCOMPLETE_SPEC_DIRECTORY=(
    --sh compopt -o filenames sh--
    --sh compopt -o nospace sh--
    --stdout compgen -d stdout--
)

BU_AUTOCOMPLETE_SPEC_FILE=(
    --sh compopt -o filenames sh--
    --sh compopt -o nospace sh--
    --stdout compgen -f stdout--
)
