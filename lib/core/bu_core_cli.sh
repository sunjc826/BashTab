# bash-ide source=./bu_core_autocomplete.sh

# MARK: Top-level CLI
# Sorts keys alphabetically
#
# @stdin Keys (space or line separated)
# @stdout Sorted keys (one per line)
# bash-ide parse-func-sig
__bu_cli_sort_keys()
{
    tr ' ' '\n' | sort
}

# Gets the properties of a bu sub-command
#
# @arg $1 {string} bu_command bu sub-command
# @set BU_RET Properties of the command. One of `function`, `source`, `execute`, or `no-default-found`.
# bash-ide parse-func-sig
__bu_cli_command_type()
{
    local bu_command=$1
    local function_or_script_path=${BU_COMMANDS[$bu_command]:-}
    if [[ -z "$function_or_script_path" ]]
    then
        # Collision-parked losers live in the qualified side-store.
        function_or_script_path=${BU_COMMANDS_QUALIFIED[$bu_command]:-}
    fi
    if [[ -z "$function_or_script_path" ]]
    then
        # Also accept non bu command
        function_or_script_path=$bu_command
    fi
    local properties="${BU_COMMAND_PROPERTIES[$bu_command,type]:-}"
    if [[ -z "$properties" ]]
    then
        if bu_symbol_is_function "$function_or_script_path"
        then
            properties=function
        elif [[ -x "$function_or_script_path" ]]
        then
            properties=execute
        elif [[ -f "$function_or_script_path" ]]
        then
            properties=source
            # Fallback demotion: a plain file with no exec bit and no
            # declared dispatch intent is silently sourced into the caller.
            # Surface the ambiguity so it doesn't surface later as unrelated
            # breakage (cwd/env/PATH hijack).
            bu_log_warn "Command[$bu_command] at '$function_or_script_path' has no exec bit and no '# Dispatch: source' declaration; it is being sourced into the caller's shell. Add '# Dispatch: source' to declare mutating intent, or 'chmod +x' to run it as a separate process."
        else
            properties=no-default-found
        fi

        # Cache it
        BU_COMMAND_PROPERTIES[$bu_command,type]=$properties
    fi
    BU_RET=$properties
}

# Format a command name with verb and noun colorized separately.
# When the command has parsed verb/noun properties, the verb is colored blue,
# the noun green, and the dash grey.  Otherwise the name is bold as-is.
# Output is a %b-ready string already padded to COLWIDTH visible characters.
#
# @arg $1 {string} key command key
# @arg $2 {string} [colw=30] column width (default 30)
# @stdout padded, colorized command name
# bash-ide parse-func-sig
__bu_cli_colorize_command_name()
{
    local -r key=$1
    local -r colw=${2:-30}
    local verb=${BU_COMMAND_PROPERTIES[$key,verb]:-}
    local noun=${BU_COMMAND_PROPERTIES[$key,noun]:-}
    local display

    if [[ -n "$verb" && -n "$noun" ]]
    then
        # Verb (bold blue), dash (grey), noun (bold green)
        display="${BU_TPUT_BOLD}${BU_TPUT_BLUE}${verb}${BU_TPUT_RESET}"
        display+="${BU_TPUT_GREY}-${BU_TPUT_RESET}"
        display+="${BU_TPUT_BOLD}${BU_TPUT_GREEN}${noun}${BU_TPUT_RESET}"
    else
        # Fallback: bold-only (no verb/noun split)
        display="${BU_TPUT_BOLD}${key}${BU_TPUT_RESET}"
    fi

    local visible_len=${#key}
    local padding=$((colw - visible_len))
    ((padding < 1)) && padding=1
    printf '%s%*s' "$display" "$padding" ''
}

# Convert a readline key-binding escape sequence to a human-readable
# label (e.g. `\C-x` → `Ctrl-X`, `\ea` → `Alt-A`).
#
# @arg $1 {string} raw Raw key sequence as stored in BU_KEY_BINDINGS
# @stdout colored human-readable label
# bash-ide parse-func-sig
__bu_cli_format_keybinding()
{
    local -r raw=$1
    local label

    if [[ "$raw" == '\C-'* ]]
    then
        local chord=${raw#\\C-}
        case "$chord" in
        @) label='Ctrl-Space' ;;
        *)  label="Ctrl-${chord^^}" ;;
        esac
        printf '%s%s%s' "${BU_TPUT_BOLD}${BU_TPUT_YELLOW}" "$label" "${BU_TPUT_RESET}"
    elif [[ "$raw" == '\e'* ]]
    then
        local chord=${raw#\\e}
        label="Alt-${chord^^}"
        printf '%s%s%s' "${BU_TPUT_BOLD}${BU_TPUT_VIOLET}" "$label" "${BU_TPUT_RESET}"
    else
        printf '%s' "$raw"
    fi
}

# Render the environment diagnostics section for the top-level help.
# Shows platform, bash version, key capability status, and a summary
# of any commands that are unavailable due to missing dependencies.
#
# @noargs
# bash-ide parse-func-sig
__bu_cli_environment_section()
{
    local -r dim="${BU_TPUT_GREY}"
    local -r rst="${BU_TPUT_RESET}"
    local -r em="${BU_TPUT_BOLD}"
    local -r green="${BU_TPUT_GREEN}"
    local -r red="${BU_TPUT_RED}"
    local -r yellow="${BU_TPUT_YELLOW}"

    echo
    echo "${em}Environment${rst}"
    echo

    # Platform line
    local platform_display
    if [[ -n "${BU_PLATFORM_NAME:-}" ]]; then
        platform_display="${BU_PLATFORM_NAME}"
        if [[ -n "${BU_PLATFORM_ID:-}" ]]; then
            platform_display+=" ${dim}(${BU_PLATFORM_ID}"
            [[ -n "${BU_PLATFORM_FAMILY:-}" && "${BU_PLATFORM_FAMILY}" != "${BU_PLATFORM_ID}" ]] && \
                platform_display+=", ${BU_PLATFORM_FAMILY}"
            platform_display+=")${rst}"
        fi
    else
        platform_display="${dim}unknown${rst}"
    fi
    printf '  %-13s %b\n' 'Platform' "$platform_display"

    # Bash version
    printf '  %-13s %s\n' 'Bash' "${BASH_VERSION:-unknown}"

    # Capability table — key capabilities with check/cross
    local caps=(fzf jq node jc docker dpkg pacman)
    local cap label hint version_str

    for cap in "${caps[@]}"; do
        if [[ -n "${BU_CAP[$cap]:-}" ]]; then
            # Try to get a version string
            version_str=
            case "$cap" in
                fzf)    version_str=$(fzf --version 2>/dev/null | head -1) ;;
                jq)     version_str=$(jq --version 2>/dev/null | head -1) ;;
                node)   version_str=$(node --version 2>/dev/null | head -1) ;;
                jc)     version_str=$(jc --version 2>/dev/null | head -1) ;;
                docker) version_str=$(docker --version 2>/dev/null | head -1 | sed 's/Docker version //') ;;
                dpkg)   version_str=$(dpkg --version 2>/dev/null | head -1 | grep -oP '[0-9.]+' | head -1) ;;
                pacman) version_str=$(pacman --version 2>/dev/null | head -1 | grep -oP '[0-9.]+' | head -1) ;;
            esac
            local check="${green}✓${rst}"
            [[ -n "$version_str" ]] && check+=" ${dim}${version_str}${rst}"
            printf '  %-13s %b\n' "$cap" "$check"
        else
            bu_install_hint "$cap" 2>/dev/null || true
            local cross="${red}✗${rst}"
            if [[ -n "${BU_RET:-}" ]]; then
                cross+=" ${dim}— ${BU_RET}${rst}"
            fi
            printf '  %-13s %b\n' "$cap" "$cross"
        fi
    done

    # Tree-sitter status (derived, not a cap)
    if [[ -n "${BU_CAP[node]:-}" ]]; then
        if "${BU_AUTOCOMPLETE_USE_TREE_SITTER:-false}"; then
            printf '  %-13s %b\n' 'tree-sitter' "${green}✓${rst} ${dim}enabled${rst}"
        else
            printf '  %-13s %b\n' 'tree-sitter' "${dim}disabled${rst}"
        fi
    else
        printf '  %-13s %b\n' 'tree-sitter' "${red}✗${rst} ${dim}node not found${rst}"
    fi

    # Command availability summary
    local total=$((${#BU_COMMANDS[@]} + ${#BU_COMMAND_UNAVAILABLE[@]}))
    local available=${#BU_COMMANDS[@]}
    local -a unavailable_entries=()
    local cmd reason
    for cmd in "${!BU_COMMAND_UNAVAILABLE[@]}"; do
        reason=${BU_COMMAND_UNAVAILABLE[$cmd]}
        unavailable_entries+=("$cmd — $reason")
    done

    echo
    if ((total == available)); then
        printf '  %-13s %s/%s commands available\n' 'Commands' "$available" "$total"
    elif ((available == 0)); then
        printf '  %-13s %s/%s commands available\n' 'Commands' "${red}$available${rst}" "$total"
    else
        printf '  %-13s %s/%s commands available\n' 'Commands' "${yellow}$available${rst}" "$total"
        if ((${#unavailable_entries[@]} <= 5)); then
            local u
            for u in "${unavailable_entries[@]}"; do
                printf '  %-13s   %b\n' '' "${dim}— ${u}${rst}"
            done
        else
            printf '  %-13s   %b\n' '' "${dim}— ${#unavailable_entries[@]} commands unavailable${rst}"
        fi
    fi
    echo
}

# Displays help information for the master command
#
# @noargs
# bash-ide parse-func-sig
__bu_cli_help()
{
    # Render the page as one uninterrupted document: shadow the pager setting
    # locally so every nested table sink skips paging instead of opening a
    # separate pager per section (execute/source/function/alias/key bindings).
    local BU_TABLE_PAGER=
    local -r title="${BU_TPUT_BOLD}${BU_TPUT_DARK_BLUE}Help for ${BU_CLI_COMMAND_NAME}${BU_TPUT_RESET}"
    local -r dim="${BU_TPUT_GREY}"
    local -r rst="${BU_TPUT_RESET}"
    local -r em="${BU_TPUT_BOLD}"
    local -r ul="${BU_TPUT_UNDERLINE}"
    local -r cli=$BU_CLI_COMMAND_NAME

    echo "$title"
    echo
    echo "${em}${cli}${rst} is a ${em}Verb-Noun${rst} CLI with fzf-powered tab completion and a"
    echo "PowerShell-inspired JSONL object pipeline."
    echo
    echo "${em}Getting started${rst}"
    echo "  Type ${em}${cli}${rst} ${dim}<TAB>${rst} to explore commands in a fuzzy-search dropdown."
    echo "  Command names follow ${em}Verb-Noun${rst} — the verb is ${BU_TPUT_BOLD}${BU_TPUT_BLUE}blue${rst} and the"
    echo "  noun is ${BU_TPUT_BOLD}${BU_TPUT_GREEN}green${rst} in the listing below."
    echo "  Run ${em}${cli} <command> --help${rst} for details on any subcommand."
    echo
    echo "${em}Pipelines${rst}"
    echo "  Commands emit ${em}JSONL${rst} (one JSON object per line). Chain them with | :"
    echo "    ${dim}${cli} get-command | ${cli} where '.type == \"source\"' | ${cli} format-table${rst}"
    echo "  Or use classic Unix pipes — jq, awk, etc. work on the JSONL stream."
    echo
    # Teaser: list the LIVE key-binding registry (sorted, same order as the
    # full table below), so it never goes stale when defaults change or an
    # embedder overrides a chord.  Guarded on a non-empty registry.
    if ((${#BU_KEY_BINDINGS[@]}))
    then
        echo "${em}Key bindings${rst} (see bottom of this page for the full list)"
        local _kb_key _kb_label _kb_doc
        for _kb_key in $(__bu_cli_sort_keys <<<"${!BU_KEY_BINDINGS[*]}")
        do
            _kb_label=$(__bu_cli_format_keybinding "$_kb_key")
            _kb_doc=${BU_KEY_BINDING_DOCS[$_kb_key]:-${BU_KEY_BINDINGS[$_kb_key]}}
            printf '  %b  %s\n' "$_kb_label" "$_kb_doc"
        done
    fi

    # ── Environment diagnostics ──────────────────────────────────
    __bu_cli_environment_section

    local key value properties

    local -A executable_scripts=()
    local -A source_scripts=()
    local -A functions=()
    local -A aliases=()
    for key in "${!BU_COMMANDS[@]}"
    do
        value=${BU_COMMANDS[$key]}
        __bu_cli_command_type "$key"
        properties=$BU_RET
        case "$properties" in
        execute)
            executable_scripts[$key]=$value
            ;;
        source)
            source_scripts[$key]=$value
            ;;
        function)
            functions[$key]=$value
            ;;
        alias)
            aliases[$key]=$value
            ;;
        *)
            bu_log_warn "Unrecognized properties[$properties] for command[$key]"
            ;;
        esac
    done

    # Helper: emit tab-separated rows from a command array, then pipe
    # through bu_out_from_tsv -> bu_format_table for auto-width rendering.
    # bash-ide parse-func-sig
    __bu_cli_emit_command_table()
    {
        local -n _arr=$1
        local _key _name _path _first=1
        for _key in $(__bu_cli_sort_keys <<<"${!_arr[*]}")
        do
            _path=${_arr[$_key]}
            _name=$(__bu_cli_colorize_command_name "$_key" 0)
            _name=${_name%"${_name##*[! ]}"}
            [[ -z "$_name" ]] && _name=$_key
            printf '%s	%s\n' "$_name" "$_path"
        done
    }

    # Helper: run a section header + sorted TSV through the table pipeline.
    __bu_cli_emit_command_section()
    {
        local -n _arr=$1
        local _header=$2
        ((${#_arr[@]})) || return 0
        echo
        echo "$_header"
        echo
        __bu_cli_emit_command_table "$1" \
        | bu_out_from_tsv --columns name,path \
        | bu_format_table --columns name,path
    }

    __bu_cli_emit_command_section executable_scripts \
        "The following commands using a ${BU_TPUT_UNDERLINE}new${BU_TPUT_RESET} shell context are available"

    __bu_cli_emit_command_section source_scripts \
        "The following commands using the ${BU_TPUT_UNDERLINE}current${BU_TPUT_RESET} shell context are available"

    __bu_cli_emit_command_section functions \
        "The following functions are available"

    __bu_cli_emit_command_section aliases \
        "The following aliases are available"

    # --- Key bindings ---
    if ((${#BU_KEY_BINDINGS[@]}))
    then
        echo
        echo "The following ${BU_TPUT_UNDERLINE}key bindings${BU_TPUT_NO_UNDERLINE} are available"
        echo
        {
            local _kb_key
            for _kb_key in $(__bu_cli_sort_keys <<<"${!BU_KEY_BINDINGS[*]}")
            do
                printf '%s	%s	%s	%s\n' \
                    "$(__bu_cli_format_keybinding "$_kb_key")" \
                    "${BU_KEY_BINDINGS[$_kb_key]}" \
                    "${BU_KEY_BINDING_MODULES[$_kb_key]:-}" \
                    "${BU_KEY_BINDING_DOCS[$_kb_key]:-}"
            done
        } | bu_out_from_tsv --columns chord,function,module,description \
          | bu_format_table --columns chord:Chord,function:Function,module:Module,description:Description
    fi
} >&2

# Generates automatic help documentation for a CLI script
#
# @option --description <description>: Description of the script
# @option --example <purpose> <command-line>: Example command line and its purpose. Can be specified multiple times.
bu_autohelp()
{
    set +e
    bu_log_trace "bu_autohelp start"
    local description=
    local example_purposes=()
    local example_command_lines=()
    local shift_by
    while (($#))
    do
        shift_by=1
        case "$1" in
        --description)
            description=$2
            shift_by=2
            ;;
        --example)
            local purpose=$2
            local command_line=$3
            example_purposes+=("$purpose")
            example_command_lines+=("$command_line")
            shift_by=3
            ;;
        *)
            bu_log_unrecognized_option "$1"
            ;;
        esac
        if (( $# < shift_by ))
        then
            bu_log_err "Expected $((shift_by-1)) arguments for option $1"
        fi
        shift "$shift_by"
    done
    local script_path=${BASH_SOURCE[1]}
    bu_basename "$script_path"
    local script_name=$BU_RET

    local exit_code=0
    if [[ -n "$error_msg" ]]
    then
        bu_log_err "$error_msg"
        exit_code=1
    fi

    local command
    for command in "${!BU_COMMANDS[@]}"
    do
        if [[ "${BU_COMMANDS[$command]}" = "$script_path" ]]
        then
            break
        fi
    done

    if [[ "${BU_COMMANDS[${command:-}]:-}" != "$script_path" ]]
    then
        command=
    fi
    local padding=$'\t'
    local -a bu_script_options=()
    local -a bu_script_option_synopsis=()
    local -a bu_script_option_docs=()
    local -a bu_script_option_glob=()
    bu_log_trace "bu_autohelp before parse_case"
    eval "$(bu_autohelp_parse_case_block_help "${script_path}" "" "" "${BASH_LINENO[0]}")"
    bu_log_trace "bu_autohelp after parse_case"

    # ── Resolve static synopsis ──
    # Precedence: registry → file scan → alias synthesis → empty
    local autohelp_synopsis=${BU_COMMAND_PROPERTIES[$command,synopsis]:-}
    if [[ -z "$autohelp_synopsis" && -n "$command" ]]
    then
        local _ah_type
        __bu_cli_command_type "$command"
        _ah_type=$BU_RET
        case "$_ah_type" in
        execute|source)
            # Scan script_path (which is BU_COMMANDS[$command]) for # Synopsis:
            __bu_command_header_get "$script_path" "Synopsis" autohelp_synopsis
            ;;
        alias)
            autohelp_synopsis="alias for: ${BU_COMMANDS[$command]}"
            ;;
        esac
    fi

    printf '%s\n' "${BU_TPUT_BOLD}NAME${BU_TPUT_RESET}"
    printf "$padding%s\n" "${command:+$BU_CLI_COMMAND_NAME }${command}${command:+ - }${script_path}"
    if [[ -n "$autohelp_synopsis" ]]
    then
        printf "$padding%s\n" "$autohelp_synopsis"
    fi

    printf '\n%s\n\n' "${BU_TPUT_BOLD}SYNOPSIS${BU_TPUT_RESET}"
    
    local option
    local option_parameter_description
    printf '\t%s ' "${command:+$BU_CLI_COMMAND_NAME }${command:-$script_path}" 
    for i in "${!bu_script_options[@]}"
    do
        option=${bu_script_options[i]}
        option_parameter_description=${bu_script_option_synopsis[i]}
        option_parameter_description="${option_parameter_description#"${option_parameter_description%%[![:space:]]*}"}"
        option_parameter_description="${option_parameter_description%"${option_parameter_description##*[![:space:]]}"}"
        bu_script_option_synopsis[i]=$option_parameter_description
        if [[ "$option" == '*' ]]
        then
            # Positional catch-all: print the synopsis as an underlined argument
            printf '%s ' "${BU_TPUT_UNDERLINE}$option_parameter_description${BU_TPUT_NO_UNDERLINE}"
        else
            case "$option_parameter_description" in
            '')
                printf "[%s ?] " "${BU_TPUT_BOLD}$option${BU_TPUT_RESET}"
                ;;
            _FLAG)
                printf "[%s] " "${BU_TPUT_BOLD}$option${BU_TPUT_RESET}"
                ;;
            *)
                printf "[%s %s] " "${BU_TPUT_BOLD}$option${BU_TPUT_RESET}" "${BU_TPUT_UNDERLINE}$option_parameter_description${BU_TPUT_NO_UNDERLINE}" 
                ;;
            esac
        fi
    done
    printf "\n"

    if [[ -n "$description" ]]
    then
        printf '\n%s\n\n' "${BU_TPUT_BOLD}DESCRIPTION${BU_TPUT_RESET}"

        if [[ -n "$command" ]]
        then
            local namespace=${BU_COMMAND_PROPERTIES[$command,namespace]:-}
            local verb=${BU_COMMAND_PROPERTIES[$command,verb]:-}
            local noun=${BU_COMMAND_PROPERTIES[$command,noun]:-}
            printf "$padding%s\n" "Namespace: $namespace" "Verb: $verb" "Noun: $noun"
            echo
        fi  

        local -a description_lines
        mapfile -t description_lines < <(bu_gen_remove_empty_lines <<<"$description" | bu_gen_trim)
        printf "$padding%s\n" "${description_lines[@]}"
    fi

    # Pipeline context section: show the command's role in a JSONL pipeline
    if [[ -n "$command" ]]
    then
        local _plh_cmd_name="${BU_CLI_COMMAND_NAME} ${command}"
        local _plh_text=
        __bu_out_pipeline_help "$_plh_cmd_name" "$padding" _plh_text
        if [[ -n "$_plh_text" ]]
        then
            printf '\n%s\n\n' "${BU_TPUT_BOLD}PIPELINE${BU_TPUT_RESET}"
            printf '%s\n' "$_plh_text"
        fi
    fi

    [[ -n "$command" ]] && __bu_column_help "bu $command" "$padding"

    printf '\n%s\n\n' "${BU_TPUT_BOLD}OPTIONS${BU_TPUT_RESET}"
    local i
    local option
    local option_docs
    local glob_label
    for i in "${!bu_script_options[@]}"
    do
        option=${bu_script_options[i]}
        option_parameter_description=${bu_script_option_synopsis[i]}
        option_docs=${bu_script_option_docs[i]}
        glob_label=
        if [[ -n "${bu_script_option_glob[i]:-}" ]]
        then
            glob_label="${BU_TPUT_GREY}(glob)${BU_TPUT_RESET}"
        fi

        if [[ "$option" == '*' ]]
        then
            # Positional catch-all: show synopsis as the name, labeled (positional)
            local _pos_name="${BU_TPUT_BOLD}${option_parameter_description}${BU_TPUT_RESET}"
            local _pos_label="${BU_TPUT_GREY}(positional${glob_label:+, glob})${BU_TPUT_RESET}"
            if [[ -z "$option_docs" ]]
            then
                printf "$padding%s %s (No additional help)\n\n" "$_pos_name" "$_pos_label"
            else
                printf "$padding%s %s\n$padding$padding%s\n" "$_pos_name" "$_pos_label" "${option_docs//$'\n'/$'\n'$padding$padding}"
            fi
        else
            option=${option//\|/${BU_TPUT_BLUE},${BU_TPUT_RESET}${BU_TPUT_BOLD}}

        case "$option_parameter_description" in
        '')
            option_parameter_description='?'
            ;;
        _FLAG)
            option_parameter_description=
            ;;
        *)
            ;;
        esac

        if [[ -z "$option_docs" ]]
        then
            printf "$padding%s%s%s (No additional help)\n\n" "${BU_TPUT_BOLD}$option${BU_TPUT_RESET}" "${option_parameter_description:+ ${BU_TPUT_UNDERLINE}$option_parameter_description${BU_TPUT_NO_UNDERLINE}}" "${glob_label:+ $glob_label}"
        else
            printf "$padding%s%s%s\n$padding$padding%s\n" "${BU_TPUT_BOLD}$option${BU_TPUT_RESET}" "${option_parameter_description:+ ${BU_TPUT_UNDERLINE}$option_parameter_description${BU_TPUT_NO_UNDERLINE}}" "${glob_label:+ $glob_label}" "${option_docs//$'\n'/$'\n'$padding$padding}"
        fi
        fi
    done

    if ((${#bu_script_option_glob[@]}))
    then
        echo
        printf "$padding%s\n" \
            "${BU_TPUT_GREY}(glob): takes a plain name or a bash pattern (* ? [...]). Quote patterns ('BU_*'):" \
            "unquoted, bash expands them against files in the current directory before the command runs.${BU_TPUT_RESET}"
    fi

    if ((${#example_purposes[@]}))
    then
        printf "\n%s\n\n" "${BU_TPUT_BOLD}EXAMPLES${BU_TPUT_RESET}"

        __bu_cli_command_type "${script_path}"
        local opt_source=
        case "$BU_RET" in
        source) opt_source='source ';;
        esac

        local i
        for i in "${!example_purposes[@]}"
        do
            printf "$padding%s:\n\n" "${example_purposes[i]}"
            printf "$padding$padding%s %s\n\n" "${BU_TPUT_BOLD}\$ ${opt_source}${script_name}" "${example_command_lines[i]}${BU_TPUT_RESET}"
        done
    fi

    # SEE ALSO back-reference: point at this command's subsystem topic when
    # one is registered (explicit # Help-Topic: header, else parent dir).
    # Guarded with type -t so autohelp still works in stripped-down contexts
    # where the help-topic core was not sourced.
    if type -t bu_help_topic_for_script &>/dev/null
    then
        if bu_help_topic_for_script "$script_path"
        then
            local _see_also_topic=$BU_RET
            printf '\n%s\n\n' "${BU_TPUT_BOLD}SEE ALSO${BU_TPUT_RESET}"
            printf "$padding%s\n" "${BU_CLI_COMMAND_NAME} get-help ${_see_also_topic} (the ${_see_also_topic} subsystem topic)"
        fi
    fi

    bu_scope_pop_function 2>/dev/null || true
    return "$exit_code"
}

# *Description*:
# The top-level CLI command `$BU_CLI_COMMAND_NAME` (default `bu`)
#
# *Params*:
# - `$1`: Sub-command
# - `...`: All parameters are passed to the sub-command
#
# *Returns*:
# - Exit code of the sub-command
# `command source` bypasses our source wrapper while preserving the caller's
# errexit exemption (e.g. `bu ... || ...`). Nested `builtin source` calls can
# lose that exemption on Bash 5.2 and abort even when the failure is caught.
#
# The dispatcher and every command it sources run with errexit, nounset and
# pipefail OFF whatever the caller has set: the caller's options govern the
# caller's statements, not a command's implementation. The wrapper saves them
# in its local `__bu_cli_caller_opts` (seen by commands through dynamic
# scope, read and changed only via bu_cli_get/set_caller_shell_option),
# resets them, and restores them after the source, returning the command's
# status unchanged. Not `local -`: that would also undo the option changes a
# command like `bu set-shell-option` is asked to make in the caller's shell.
#
# The `__bu_cli_reload` pair around the source runs the shell reloads that
# commands ask for with bu_request_reload.
eval "$BU_CLI_COMMAND_NAME"'() {
    local -A __bu_cli_caller_opts=()
    local -A __bu_cli_reload=()
    __bu_cli_shell_opts_enter
    __bu_cli_reload_enter
    command source bu_impl.sh "$@"
    __bu_cli_reload_leave "$?"
    __bu_cli_shell_opts_leave "$?"
}'

# Always define bu
if [[ "$BU_CLI_COMMAND_NAME" != bu ]]
then
    # bash-ide parse-func-sig
    bu() {
        local -A __bu_cli_caller_opts=()
        local -A __bu_cli_reload=()
        __bu_cli_shell_opts_enter
        __bu_cli_reload_enter
        command source bu_impl.sh "$@"
        __bu_cli_reload_leave "$?"
        __bu_cli_shell_opts_leave "$?"
    }
fi

# MARK: Shell reload requests
#
# A command asks for the calling shell to be activated again with
# bu_request_reload, which appends to the file named by the exported
# BU_RELOAD_REQUEST_FILE, so it works from a sourced command and from a
# subprocess. The outermost `bu` call of each shell owns that file: it hands
# the requests to the shell above it, if a `bu` call is waiting there, and
# calls BU_RELOAD_CALLBACK, the embedder's reload function, once the command
# has returned. See "Reloading the shell after a command" in
# docs/technical_reference.md.

# *Description*:
# Ask for the calling shell to be reloaded once the current `bu` command has
# returned. Does nothing when no `bu` call is waiting.
#
# *Params*:
# - `...` (optional): the reason, shown to the user (default `reload requested`)
#
# *Returns*:
# - Exit code 0, always
bu_request_reload()
{
    local IFS=' '
    local reason=${*:-reload requested}
    local -r file=${BU_RELOAD_REQUEST_FILE:-}
    local dir=
    [[ -n "$file" ]] || return 0
    [[ "$file" == */* ]] && dir=${file%/*}
    if [[ -n "$dir" && ! -d "$dir" ]]
    then
        mkdir -p "$dir" 2>/dev/null || return 0
    fi
    # One line per request
    { printf '%s\n' "${reason//$'\n'/ }" >>"$file"; } 2>/dev/null || true
    return 0
}

# *Description*:
# Start collecting reload requests, before a CLI wrapper runs its command.
# The wrapper must have declared `local -A __bu_cli_reload=()`. Inside another
# `bu` call of the same shell this does nothing, and the outer call collects.
#
# *Returns*:
# - Exit code 0, always
#
# *Notes*:
# - An interrupted command (Ctrl-C) never reaches __bu_cli_reload_leave, so
#   __BU_CLI_RELOAD_SHELL alone cannot tell a nested call: the call depth must
#   also be greater than that of the call that set it.
__bu_cli_reload_enter()
{
    if [[ "${__BU_CLI_RELOAD_SHELL:-}" == "$BASHPID" ]] && ((${#FUNCNAME[@]} > ${__BU_CLI_RELOAD_DEPTH:-0}))
    then
        return 0
    fi
    local -r file=${BU_TMP_DIR:-${TMPDIR:-/tmp}}/bu-reload.$BASHPID
    __bu_cli_reload[is_collecting]=true
    __bu_cli_reload[file]=$file
    __bu_cli_reload[parent_file]=${BU_RELOAD_REQUEST_FILE:-}
    __bu_cli_reload[parent_shell]=${__BU_CLI_RELOAD_SHELL:-}
    __bu_cli_reload[parent_depth]=${__BU_CLI_RELOAD_DEPTH:-}
    if [[ "${__bu_cli_reload[parent_file]}" == "$file" ]]
    then
        # Left behind by an interrupted call in this shell
        __bu_cli_reload[parent_file]=
        __bu_cli_reload[parent_shell]=
        __bu_cli_reload[parent_depth]=
    fi
    # Not exported: a child shell collects its own requests
    __BU_CLI_RELOAD_SHELL=$BASHPID
    __BU_CLI_RELOAD_DEPTH=${#FUNCNAME[@]}
    export BU_RELOAD_REQUEST_FILE=$file
    # From an interrupted call, or an earlier process with this pid
    if [[ -e "$file" ]]
    then
        command rm -f -- "$file"
    fi
    return 0
}

# *Description*:
# Act on the reload requests made since __bu_cli_reload_enter, after a CLI
# wrapper's command has returned.
#
# *Params*:
# - `$1`: exit status of the command
#
# *Returns*:
# - `$1`, unchanged
#
# *Notes*:
# - The callback sources activation scripts under this frame, and these may
#   assign any global: hence the prefixed local names, which are not readonly.
__bu_cli_reload_leave()
{
    if [[ "${__bu_cli_reload[is_collecting]:-}" != true ]]
    then
        return "$1"
    fi
    local __bu_cli_reload_rc=$1
    local __bu_cli_reload_file=${__bu_cli_reload[file]}
    local __bu_cli_reload_parent=${__bu_cli_reload[parent_file]:-}
    local __bu_cli_reload_pid=${__bu_cli_reload_parent##*.}
    local __bu_cli_reload_handled=false
    local -a __bu_cli_reload_reasons=()

    if [[ -e "$__bu_cli_reload_file" ]]
    then
        mapfile -t __bu_cli_reload_reasons <"$__bu_cli_reload_file"
        command rm -f -- "$__bu_cli_reload_file"
    fi

    if ((${#__bu_cli_reload_reasons[@]}))
    then
        # The shell above is stale too. It may be gone: an editor or terminal
        # multiplexer started from a command outlives it and keeps the
        # exported variable.
        if [[ "$__bu_cli_reload_pid" =~ ^[0-9]+$ ]] && kill -0 "$__bu_cli_reload_pid" 2>/dev/null &&
            { printf '%s\n' "${__bu_cli_reload_reasons[@]}" >>"$__bu_cli_reload_parent"; } 2>/dev/null
        then
            __bu_cli_reload_handled=true
        fi

        # A subshell cannot reload the shell it was forked from
        if [[ "$BASHPID" == "$$" && -n "${BU_RELOAD_CALLBACK:-}" ]] && declare -F -- "$BU_RELOAD_CALLBACK" >/dev/null
        then
            __bu_cli_reload_handled=true
            "$BU_RELOAD_CALLBACK" "${__bu_cli_reload_reasons[@]}" >&2 || true
            # Requests made by the reload itself are already satisfied
            if [[ -e "$__bu_cli_reload_file" ]]
            then
                command rm -f -- "$__bu_cli_reload_file"
            fi
        fi

        if ! "$__bu_cli_reload_handled"
        then
            printf -v __bu_cli_reload_pid '%s; ' "${__bu_cli_reload_reasons[@]}"
            bu_log_err "This shell needs a reload to pick up changes (${__bu_cli_reload_pid%; }): activate it again or open a new one"
        fi
    fi

    if [[ -n "$__bu_cli_reload_parent" ]]
    then
        export BU_RELOAD_REQUEST_FILE=$__bu_cli_reload_parent
    else
        unset -v BU_RELOAD_REQUEST_FILE
    fi
    __BU_CLI_RELOAD_SHELL=${__bu_cli_reload[parent_shell]:-}
    __BU_CLI_RELOAD_DEPTH=${__bu_cli_reload[parent_depth]:-}
    return "$__bu_cli_reload_rc"
}

# The `set -o` options the CLI wrapper resets for the duration of a command.
declare -g -a BU_CLI_RESET_SHELL_OPTIONS=(errexit nounset pipefail)

# Save the caller's errexit/nounset/pipefail into the wrapper's
# `__bu_cli_caller_opts` and turn them off. Always returns 0.
# bash-ide parse-func-sig
__bu_cli_shell_opts_enter()
{
    local opt
    for opt in "${BU_CLI_RESET_SHELL_OPTIONS[@]}"
    do
        if [[ -o "$opt" ]]
        then
            __bu_cli_caller_opts[$opt]=on
        else
            __bu_cli_caller_opts[$opt]=off
        fi
    done
    set +e +u +o pipefail
    return 0
}

# Restore the options saved by __bu_cli_shell_opts_enter (including any
# change a command made through bu_cli_set_caller_shell_option)
#
# @arg $1 string Exit status of the command
#
# @returns
# - `$1`, unchanged
__bu_cli_shell_opts_leave()
{
    local opt
    for opt in "${BU_CLI_RESET_SHELL_OPTIONS[@]}"
    do
        if [[ "${__bu_cli_caller_opts[$opt]}" == on ]]
        then
            set -o "$opt"
        else
            set +o "$opt"
        fi
    done
    return "$1"
}

# Read a `set -o` option as the caller of the `bu` command sees it. Inside a
# command, errexit/nounset/pipefail are always off (the CLI wrapper resets
# them), so commands reporting the caller's shell state read them here.
# Outside the wrapper this is the live value.
#
# @arg $1 string Option name (as listed by `set -o`)
# @set BU_RET on or off
bu_cli_get_caller_shell_option()
{
    if [[ -n "${__bu_cli_caller_opts[$1]+set}" ]]
    then
        BU_RET=${__bu_cli_caller_opts[$1]}
    elif [[ -o "$1" ]]
    then
        BU_RET=on
    else
        BU_RET=off
    fi
    return 0
}

# Set a `set -o` option in the shell of the `bu` command's caller. For the
# options the CLI wrapper resets, the change is recorded so the wrapper
# applies it on return instead of restoring the old value; every other
# option is set directly.
#
# @arg $1 {string} opt Option name (as listed by `set -o`)
# @arg $2 {string} value on or off
#
# @returns
# - Exit code of `set`: non-zero for an unknown option
# bash-ide parse-func-sig
bu_cli_set_caller_shell_option()
{
    local -r opt=$1
    local -r value=$2
    if [[ -n "${__bu_cli_caller_opts[$opt]+set}" ]]
    then
        __bu_cli_caller_opts[$opt]=$value
        return 0
    fi
    if [[ "$value" == on ]]
    then
        set -o "$opt"
    else
        set +o "$opt"
    fi
}

# Row action for `bu show-command`, run inside bu view-table (its own
# process) with the cursor record in BU_TV_RECORD. The last line printed
# becomes the viewer's status message.
#
# @arg $1 {string} mode `help` (page `bu NAME --help`), `preview` (print it, for the
#   preview pane), `open` (open the script, or where
#   the function is defined, in $VISUAL / $EDITOR), `use` (queue NAME in
#   BU_SHOW_COMMAND_QUEUE and quit the viewer), `all` (toggle the
#   collision-parked commands on the next reload)
#
# @returns
# - Non-zero shows as a failure on the status line
# bash-ide parse-func-sig
__bu_cli_show_command_action()
{
    local -r mode=$1
    local name= type= definition= file= line=
    local -a where=()
    IFS=$'\t' read -r name type definition < <("$BU_OUT_JQ" -r '[.name, .type, (.definition // "")] | @tsv' <<<"${BU_TV_RECORD:-}" 2>/dev/null)

    case "$mode" in
    help)
        bu_tv_interactive __bu_cli_show_command_page "$name" || return
        echo "bu $name --help"
        ;;
    preview)
        bu "$name" --help 2>&1
        ;;
    open)
        case "$type" in
        execute|source)
            file=$definition
            ;;
        function)
            if shopt -q extdebug
            then
                read -r -a where < <(declare -F "$definition")
            else
                shopt -s extdebug
                read -r -a where < <(declare -F "$definition")
                shopt -u extdebug
            fi
            line=${where[1]:-}
            file=${where[2]:-}
            ;;
        alias)
            echo "$name is an alias for: bu $definition"
            return 0
            ;;
        esac
        if [[ ! -f "$file" ]]
        then
            echo "No source file for $name (${type:-unknown type})"
            return 0
        fi
        bu_tv_interactive "${VISUAL:-${EDITOR:-vi}}" ${line:+"+$line"} "$file" || return
        echo "Viewed $file"
        ;;
    use)
        [[ -n "${BU_SHOW_COMMAND_QUEUE:-}" ]] && printf '%s\n' "$name" > "$BU_SHOW_COMMAND_QUEUE"
        _TV_QUIT=true
        ;;
    all)
        if [[ "${BU_SHOW_COMMAND_ALL:-}" == true ]]
        then
            BU_SHOW_COMMAND_ALL=
            echo "Hiding shadowed commands"
        else
            BU_SHOW_COMMAND_ALL=true
            echo "Showing shadowed commands"
        fi
        ;;
    *)
        echo "Unknown show-command action: $mode"
        return 1
        ;;
    esac
}

# Page a command's help through $PAGER (default less -R), without the SO
# byte tput sgr0 emits on some terminals (less -R shows it as ^O)
__bu_cli_show_command_page()
{
    local -a pager=()
    read -r -a pager <<<"${PAGER:-less -R}"
    bu "$1" --help 2>&1 | tr -d '\017' | "${pager[@]}"
}


BU_ENUM_NAMESPACE_STYLE=(
    none # default
    prefix-keep
    powershell-keep
    prefix
    powershell
)
