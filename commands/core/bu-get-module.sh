#!/usr/bin/env bash
# Pipeline: producer
# Dispatch: source
# Tab-Execute: true
# Synopsis: List loaded BashTab modules and requested ones that were not found
# Help-Topic: modules
# Column: name string Module name
# Column: loaded bool Whether the module is loaded (false: requested but not found)
# Column: rank int Command shadowing priority in module order
# Column: version string Declared module version
# Column: path string Registered preinit path, or where a missing module was looked for
# Column: describe string Git revision description
# Column: branch string Current Git branch
# Column: dirty bool Whether the module has uncommitted changes
function __bu_bu_get_module_main()
{
local -r invocation_dir=$PWD

# shellcheck source=./__bu_entrypoint_decl.sh
source "$BU_NULL"

bu_scope_push_function
bu_run_log_command "$@"

local -a names=()
local -a excludes=()
local format=auto
local columns=
local no_status=false
local is_help=false
local error_msg=
local options_finished=false
local autocompletion=()
local shift_by=
# Modules asked for with bu_module_require but not found: "name:path"
__bu_module_missing_entries
local -a missing_entries=("${BU_RET[@]}")
local -a known_names=("${!BU_MODULE_REGISTRY[@]}" "${missing_entries[@]%%:*}")
while (($#))
do
    bu_parse_multiselect $# "$1"
    case "$1" in
    --format)# FORMAT
        # Output format
        bu_parse_positional $# --enum ${BU_OUT_FORMATS[@]} enum-- --hint "Output format"
        bu_validate_positional "${!shift_by}"
        format=${!shift_by}
        ;;
    --columns)# COLUMNS
        # Fields to display, in order (comma-separated)
        bu_parse_positional $# --enum name loaded rank version path describe branch dirty enum-- --hint "Comma-separated fields"
        columns=${!shift_by}
        ;;
    --no-status)# _FLAG
        # Skip live git probes (describe/branch/dirty)
        no_status=true
        ;;
    --exclude)# PATTERN
        # Leave out modules matching this name or pattern (repeatable)
        bu_parse_positional $# --glob --enum "${known_names[@]}" enum-- --hint "Module name or pattern"
        excludes+=("${!shift_by}")
        ;;
    -h|--help)# _FLAG
        # Print help
        is_help=true
        ;;
    *)# NAME
        # Module name or pattern (repeatable); none lists every module.
        # Matched before the git probes run, so only matches pay for them.
        if bu_env_is_in_autocomplete && [[ "$1" != -* ]]
        then
            autocompletion=(--glob --enum "${known_names[@]}" enum-- --hint "Module name or pattern")
        fi
        if [[ "$1" == -* ]]
        then
            bu_parse_error_enum "$1"
            break
        fi
        names+=("$1")
        ;;
    esac
    if "$is_help"
    then
        break
    fi
    if (( $# < shift_by ))
    then
        bu_parse_error_argn "$1" $#
        break
    fi
    shift "$shift_by"
done
local remaining_options=("$@")
if bu_env_is_in_autocomplete
then
    bu_autocomplete
    return 0
fi

if "$is_help"
then
    bu_autohelp \
        --description "
List all modules registered in BU_MODULE_LIST.
Each entry has the form \"name:version:preinit_path;\".
Module scripts set this when sourced;
top-level projects set it in their activate script.

Modules that an activate or module script asked for with bu_module_require
but that were not found are listed after them, with loaded=false and path
set to the directory or file that was looked for (BU_MODULE_MISSING).

The version field is declarative: a hardcoded string the module script
registers and nobody bumps. describe, branch, and dirty are live git
identity, probed from the directory containing each module's registered
preinit path — a module outside a git repo (or --no-status) reports empty
describe/branch and dirty=null. Missing modules are never probed.

Output is structured: piped output defaults to JSONL, terminal output
defaults to a table. Use --format to override.
" \
        --example "List modules" "" \
        --example "One module" "myapp" \
        --example "Requested modules that were not found" "| bu query-object where loaded -eq false" \
        --example "List modules as a JSON array" "--format json" \
        --example "List modules as a list" "--format list" \
        --example "Modules with uncommitted changes" "| bu query-object where dirty -eq true" \
        --example "Skip live git probes" "--no-status"
    return 0
fi

# Parse BU_MODULE_LIST: "name:version:path;name:version:path;..."
local -a entries=()
if [[ -n "$BU_MODULE_LIST" ]]; then
    local _ifs=$IFS
    IFS=';'
    entries=($BU_MODULE_LIST)
    IFS=$_ifs
fi

# Filter by name here, before the git probes; seen feeds the missing-name
# report (the record loop below runs in a pipeline subshell).
local -a selected=()
local -A seen=()
local entry
for entry in "${entries[@]}"
do
    [[ -z "$entry" ]] && continue
    bu_glob_match "${entry%%:*}" "${names[@]}" || continue
    seen[${entry%%:*}]=1
    bu_glob_excludes "${entry%%:*}" "${excludes[@]}" && continue
    selected+=("$entry")
done
local -a selected_missing=()
for entry in "${missing_entries[@]}"
do
    bu_glob_match "${entry%%:*}" "${names[@]}" || continue
    seen[${entry%%:*}]=1
    bu_glob_excludes "${entry%%:*}" "${excludes[@]}" && continue
    selected_missing+=("$entry")
done

if ((${#entries[@]} == 0 && ${#missing_entries[@]} == 0))
then
    # Hints go to stderr so they never pollute the structured stream
    bu_log_info "No modules registered."
    bu_log_info "Modules register by appending to BU_MODULE_LIST in their module script."
    bu_log_info "Use 'bu new-module --name <name>' to scaffold a properly registered module."
else
    # Stream one typed record per entry, then let bu_out decide presentation
    # (table on a terminal, JSONL when piped).  bu_out_record forks one jq per
    # record — fine here because module registries are small.
    {
        for entry in "${selected[@]}"
        do
            [[ -z "$entry" ]] && continue
            local name=${entry%%:*}
            local rest=${entry#*:}
            local version=${rest%%:*}
            local path=${rest#*:}

            # Precedence rank (lower wins bare-name collisions). Read from
            # BU_MODULE_RANK; null when the module-list parser never ranked
            # this entry (e.g. a hand-set BU_MODULE_LIST in tests/subshells).
            local rank=null
            if [[ -n "${BU_MODULE_RANK[$name]:-}" ]]; then
                rank=${BU_MODULE_RANK[$name]}
            fi

            local describe=
            local branch=
            local dirty=null

            if ! "$no_status"
            then
                # Probe only absolute paths whose directory exists.  A bogus
                # or relative registered path must not fall through to
                # probing the caller's CWD.
                local dir=
                if [[ "$path" == /* ]]
                then
                    bu_dirname "$path"
                    dir=$BU_RET
                fi
                if [[ -n "$dir" && -d "$dir" ]]
                then
                    describe=$(git -C "$dir" describe --tags --always --dirty 2>/dev/null || true)
                    branch=$(git -C "$dir" branch --show-current 2>/dev/null || true)
                    if [[ -n "$describe" ]]
                    then
                        if [[ "$describe" == *-dirty ]]
                        then
                            dirty=true
                        else
                            dirty=false
                        fi
                    fi
                fi
            fi

            bu_out_record name="$name" loaded:=true rank:="$rank" version="$version" path="$path" \
                describe="$describe" branch="$branch" dirty:="$dirty"
        done
        # No git probe: path is where the module is not
        for entry in "${selected_missing[@]}"
        do
            bu_out_record name="${entry%%:*}" loaded:=false rank:=null version= path="${entry#*:}" \
                describe= branch= dirty:=null
        done
    } | bu_out --format "$format" ${columns:+--columns "$columns"}
fi

local exit_code=0
bu_glob_report_missing module seen "${names[@]}" || exit_code=1

bu_scope_pop_function
return "$exit_code"
}

__bu_bu_get_module_main "$@"
