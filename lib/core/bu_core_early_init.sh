# The purpose of early init is so that we can make some things available to downstream repos
# to use in their pre-init callbacks. Most importantly, the builtin bu commands.
# This avoids some of the need to do double initialization, i.e.
# initialize BashTab fully just to have the bu builtin commands,
# then call the bu builtin commands inside a downstream repo activation script,
# then reinitialize again.

# bash-ide source=./bu_core_base.sh
# bash-ide source=./bu_core_autocomplete.sh
# bash-ide source=./bu_core_cache.sh

# Read an explicit `# Dispatch: <type>` declaration from a command script
# header (first 8 lines).  Returns `source` or `execute` in BU_RET, or
# empty when the script declares no dispatch intent.
#
# @arg $1 {string} file Path to the command script
# @set BU_RET declared dispatch type, or empty
__bu_command_dispatch_decl()
{
    BU_RET=
    local -r file=$1
    local _decl=
    if [[ -v __BU_COMMAND_HEADER_DISPATCH[$file] ]]
    then
        # Fast path: batch-scanned files have their Dispatch pre-extracted.
        _decl=${__BU_COMMAND_HEADER_DISPATCH[$file]}
    else
        __bu_command_header_get "$file" "Dispatch" _decl
    fi
    # Only "source" or "execute" are valid dispatch types.
    case "$_decl" in
    source|execute) BU_RET=$_decl ;;
    esac
    return 0
}

# List the command candidates of command search dirs, decided from the file
# name alone so no other file in them is opened: a BU_COMMAND_FILE_EXTENSIONS
# extension, not a dotfile, not a `_*` helper (which includes the generated
# __bu_entrypoint_decl.sh), not matched by the dir's .bashtabignore (one glob
# per line, tried against the relative path and the basename; # comments and
# blank lines are ignored).  BU_COMMAND_SEARCH_DIR_RECURSIVE=false limits a
# dir to itself.  All dirs share at most two finds (recursive or not): one
# process per dir would be most of the cost.
#
# @arg $@ {string} dirs... Command search dirs (one given twice is reported once)
# @set BU_RET "dir<TAB>relative path" per candidate, grouped by dir in argument order
# bash-ide parse-func-sig
__bu_command_dirs_candidates()
{
    local -a name_opts=() dirs=() recursive_dirs=() flat_dirs=() ignore_patterns=() files=()
    local -A seen=() dir_files=()
    local dir ext line file file_name pat is_ignored
    local found=
    BU_RET=()
    for ext in "${BU_COMMAND_FILE_EXTENSIONS[@]}"
    do
        ((${#name_opts[@]})) && name_opts+=(-o)
        name_opts+=(-name "*.$ext")
    done
    ((${#name_opts[@]})) || return 0

    for dir in "$@"
    do
        [[ -z "$dir" || -n "${seen[$dir]:-}" ]] && continue
        seen[$dir]=1
        dirs+=("$dir")
        if "${BU_COMMAND_SEARCH_DIR_RECURSIVE[$dir]:-true}"; then
            recursive_dirs+=("$dir")
        else
            flat_dirs+=("$dir")
        fi
    done

    # %H is the start point exactly as given, so each line maps back to its
    # dir even when one dir is nested in another.  `|| true`: find fails when
    # any dir is missing or unreadable, which must not abort an errexit caller.
    if ((${#recursive_dirs[@]})); then
        found=$(find "${recursive_dirs[@]}" -type f \( "${name_opts[@]}" \) -printf "%H\t%P\n" 2>/dev/null) || true
    fi
    if ((${#flat_dirs[@]})); then
        found+=$'\n'$(find "${flat_dirs[@]}" -maxdepth 1 -type f \( "${name_opts[@]}" \) -printf "%H\t%P\n" 2>/dev/null) || true
    fi
    while IFS= read -r line
    do
        [[ -n "$line" ]] || continue
        dir_files[${line%%$'\t'*}]+=${line#*$'\t'}$'\n'
    done <<< "$found"

    for dir in "${dirs[@]}"
    do
        [[ -n "${dir_files[$dir]:-}" ]] || continue
        ignore_patterns=()
        if [[ -f "$dir/.bashtabignore" ]]; then
            while IFS= read -r line; do
                line=${line%%#*}               # strip # comments
                line=${line#"${line%%[![:space:]]*}"}  # ltrim
                line=${line%"${line##*[![:space:]]}"}  # rtrim
                [[ -n "$line" ]] && ignore_patterns+=("$line")
            done < "$dir/.bashtabignore"
        fi

        mapfile -t files <<< "${dir_files[$dir]%$'\n'}"
        for file in "${files[@]}"
        do
            file_name=${file##*/}
            case "$file_name" in
            _*|.*)
                continue
                ;;
            esac
            is_ignored=false
            for pat in "${ignore_patterns[@]}"; do
                if [[ "$file" == $pat || "$file_name" == $pat ]]; then
                    is_ignored=true
                    break
                fi
            done
            "$is_ignored" || BU_RET+=("$dir"$'\t'"$file")
        done
    done
    return 0
}

# Single-dir form of __bu_command_dirs_candidates.
#
# @arg $1 {string} dir Command search dir
# @set BU_RET candidate paths, relative to the dir
# bash-ide parse-func-sig
__bu_command_dir_candidates()
{
    __bu_command_dirs_candidates "$1"
    BU_RET=("${BU_RET[@]#*$'\t'}")
    return 0
}

# bash-ide parse-func-sig
__bu_init_env_commands()
{
    local _column_command
    # ── Recursion guard for --is-compatible probes ──
    # The framework probes gated commands with `BU_IS_COMPAT_PROBE=1 bash
    # <script> --is-compatible`.  An executable command generated from the
    # older script_template.sh sources bu_entrypoint before honoring
    # --is-compatible; that entrypoint load would re-run this scan and
    # re-probe every gated command, each spawning another bash → infinite
    # recursion that hangs until Ctrl-C.  Skip the scan entirely here: the
    # probe only needs the bu_* functions (loaded earlier), not the command
    # registry, and its own scan results are discarded anyway.
    if [[ "${BU_IS_COMPAT_PROBE:-}" == 1 ]]; then
        return 0
    fi

    local dir

    # ── Lazy mode: defer the scan, only do PATH appends ──
    # Nothing is probed, so the compat cache must not be touched either:
    # saving it here would record every gated command as available.
    if "${BU_COMMAND_SCAN_LAZY:-false}"; then
        for dir in "${!BU_COMMAND_SEARCH_DIRS[@]}"
        do
            bu_env_append_path "$dir"
        done
        __BU_COMMAND_SCAN_PENDING=true
        return 0
    fi
    # A full scan settles any deferred one
    __BU_COMMAND_SCAN_PENDING=false

    # ── Determine whether --is-compatible probes can be skipped ──
    local compat_probe=${BU_COMMAND_COMPAT_PROBE:-true}
    local compat_cache_valid=false
    local fingerprint=

    if ! "$compat_probe"; then
        # Nothing is probed, so nothing is unavailable.  Drop what the command
        # cache may have restored, and leave the compat cache alone (fingerprint
        # stays empty, so it is not saved below either).
        BU_COMMAND_UNAVAILABLE=()
    elif "$BU_COMMAND_CACHE_LOADED"; then
        # Command cache was loaded — BU_COMMAND_UNAVAILABLE is already
        # populated.  Use it to skip --is-compatible probes.
        compat_cache_valid=true
    elif "$BU_COMMAND_CACHE_ENABLED" && bu_cap_cache_fingerprint; then
        # Try the per-environment compat cache (only when caching is enabled)
        fingerprint=$BU_RET
        if bu_cap_cache_load "$fingerprint"; then
            compat_cache_valid=true
        fi
    fi

    # The command scan is the header cache's invalidation boundary: files may
    # have changed since the last scan, so drop the memo before re-reading.
    # No per-file stat fingerprinting needed — the scan re-reads everything.
    __BU_COMMAND_HEADER_BLOCK=()
    __BU_COMMAND_HEADER_PARSED=()
    __BU_COMMAND_HEADER_DISPATCH=()
    for _column_command in "${!__BU_COLUMN_FILES[@]}"; do
        unset 'BU_OUT_PRODUCER_COLUMNS[$_column_command]'
    done
    __BU_COLUMN_FILES=()

    local file
    local convert_file_to_subcommand
    local command
    # Scan-time pipeline-contract coverage buckets (aggregated into one warning
    # per bucket after the full scan, not one warning per command).
    local -a _pipeline_contract_missing=()
    local -a _pipeline_contract_missing_fields=()

    # ── Discover and parse the candidates of every dir in one batch ──
    # Candidates are decided from the file name alone, so no other file in the
    # directories is ever opened.  One find (per recursion mode), one header
    # awk and one compat grep cover all dirs, so the registration loop below
    # only reads their results (no per-file or per-dir fork).
    local -a _candidates=() _candidate_paths=() _dir_files=()
    local -A _dir_start=() _dir_count=() _compat_files=()
    local _candidate _candidate_path _i
    __bu_command_dirs_candidates "${!BU_COMMAND_SEARCH_DIRS[@]}"
    _candidates=("${BU_RET[@]}")
    for _i in "${!_candidates[@]}"
    do
        _candidate=${_candidates[_i]}
        dir=${_candidate%%$'\t'*}
        _candidate_path=$dir/${_candidate#*$'\t'}
        # Candidates are grouped by dir: remember each dir's slice
        : "${_dir_start[$dir]:=$_i}"
        _dir_count[$dir]=$((_i - ${_dir_start[$dir]} + 1))
        _candidate_paths+=("$_candidate_path")
        if [[ ! -e "${_candidate_path%/*}"/__bu_entrypoint_decl.sh ]]
        then
            bu_gen_substitute BU_DIR <"$BU_LIB_TEMPLATE_DIR"/bu_entrypoint_decl_template.sh >"${_candidate_path%/*}"/__bu_entrypoint_decl.sh
        fi
    done

    __bu_command_headers_batch_paths "${_candidate_paths[@]}"

    # Scripts declaring --is-compatible.  Left empty when probing is off, so
    # gated scripts register like any other.
    if "$compat_probe" && ((${#_candidate_paths[@]}))
    then
        while IFS= read -r _candidate_path
        do
            _compat_files[$_candidate_path]=1
        done < <(grep -lE -- '--is-compatible[)"]' "${_candidate_paths[@]}" 2>/dev/null)
    fi

    for dir in "${!BU_COMMAND_SEARCH_DIRS[@]}"
    do
        bu_env_append_path "$dir"
        [[ -n "${_dir_count[$dir]:-}" ]] || continue

        convert_file_to_subcommand=${BU_COMMAND_SEARCH_DIRS[$dir]}
        _dir_files=("${_candidates[@]:${_dir_start[$dir]}:${_dir_count[$dir]}}")
        _dir_files=("${_dir_files[@]#*$'\t'}")
        for file in "${_dir_files[@]}"
        do
            local script_path=$dir/$file
            command=${file%.sh}
            if [[ -n "$convert_file_to_subcommand" ]]
            then
                # Converter callback return codes:
                #   0 — use BU_RET as the command name
                #   1 — keep the default name (file name without .sh)
                #   2 — REJECT: skip this file entirely, do not register
                # The || capture is errexit-safe: prevents set -e from
                # aborting when the converter returns non-zero.
                local convert_rc=0
                $convert_file_to_subcommand "$file" || convert_rc=$?
                case $convert_rc in
                0) command=$BU_RET ;;
                2) continue ;;
                # 1 or any other non-zero: keep default command name
                esac
            fi

            # If the script declares --is-compatible, run it to check.
            # Scripts without it are assumed compatible (backward compat).
            # Matches both case-style (--is-compatible)) and if-style (--is-compatible").
            if [[ -n "${_compat_files[$script_path]:-}" ]]; then
                if $compat_cache_valid; then
                    # Cache hit — check if this command was marked unavailable
                    if [[ -n "${BU_COMMAND_UNAVAILABLE[$command]:-}" ]]; then
                        BU_COMMAND_PROPERTIES[$command,unavailable_path]=$script_path
                        continue
                    fi
                elif "$BU_COMMAND_COMPAT_DEFERRED"; then
                    # Deferred mode — register optimistically and mark the
                    # script path pending.  The probe runs on first dispatch
                    # (see bu_cap_ensure_compat) instead of at scan time.
                    BU_COMMAND_PROPERTIES[$command,compat_pending]=$script_path
                else
                    # Cache miss — probe
                    local reason
                    if ! reason=$(BU_IS_COMPAT_PROBE=1 bash "$script_path" --is-compatible 2>&1); then
                        BU_COMMAND_UNAVAILABLE[$command]=$reason
                        BU_COMMAND_PROPERTIES[$command,unavailable_path]=$script_path
                        continue
                    fi
                fi
            fi

            # Register through the write funnel: the definition write settles
            # the dispatch type from the file's # Dispatch: header (unsetting
            # any stale cached type when the header is absent).
            local _dir_module=${BU_COMMAND_SEARCH_DIR_MODULE[$dir]:-}
            __bu_command_register "$command" "$script_path" \
                --settle-from-file "$script_path" \
                --module "$_dir_module"

            # ── Pipeline-contract coverage collection (memo-only reads) ──
            # Gated behind BU_PIPELINE_CONTRACT_WARN (on by default). Reads the
            # batch header memo populated above — no per-file forks.
            if [[ "${BU_PIPELINE_CONTRACT_WARN:-true}" != false ]]
            then
                local _pc_effect=${BU_OUT_STAGE_EFFECT["bu $command"]:-}
                local _pc_header=
                if [[ -z "$_pc_effect" ]]
                then
                    __bu_command_header_get "$script_path" "Pipeline" _pc_header
                fi
                if [[ -z "$_pc_effect" && -z "$_pc_header" ]]
                then
                    # No # Pipeline: header and no registered stage effect.
                    _pipeline_contract_missing+=("$command")
                elif [[ "$_pc_header" == transform || "$_pc_header" == consume ]]
                then
                    # A stdin-extracting stage must declare the fields it reads,
                    # otherwise it passes the post-pipe filter on format alone.
                    local _pc_req_all= _pc_req_any=
                    __bu_command_header_get "$script_path" "Requires-All" _pc_req_all
                    __bu_command_header_get "$script_path" "Requires-Any" _pc_req_any
                    if [[ -z "$_pc_req_all" && -z "$_pc_req_any" ]]
                    then
                        _pipeline_contract_missing_fields+=("$command")
                    fi
                fi
            fi
        done
    done

    # ── Aggregated pipeline-contract warnings ──
    # One message per bucket after the full scan.  Gated behind
    # BU_PIPELINE_CONTRACT_WARN (on by default; "false" silences).
    if [[ "${BU_PIPELINE_CONTRACT_WARN:-true}" != false ]]
    then
        if ((${#_pipeline_contract_missing[@]} > 0))
        then
            local -a _pcw_head=("${_pipeline_contract_missing[@]:0:5}")
            local _pcw_names="${_pcw_head[*]}"
            if ((${#_pipeline_contract_missing[@]} > 5))
            then
                _pcw_names+=" ..."
            fi
            bu_log_warn "${#_pipeline_contract_missing[@]} command(s) have no pipeline contract (${_pcw_names}): add a '# Pipeline:' header or register a stage effect"
        fi
        if ((${#_pipeline_contract_missing_fields[@]} > 0))
        then
            local -a _pcw_head2=("${_pipeline_contract_missing_fields[@]:0:5}")
            local _pcw_names2="${_pcw_head2[*]}"
            if ((${#_pipeline_contract_missing_fields[@]} > 5))
            then
                _pcw_names2+=" ..."
            fi
            bu_log_warn "${#_pipeline_contract_missing_fields[@]} consume/transform command(s) are missing a field contract (${_pcw_names2}): declare the fields their stdin extraction reads via '# Requires-All:' or '# Requires-Any:'"
        fi
    fi

    # Save compat cache if we probed fresh (only when caching is enabled,
    # the command cache wasn't loaded, and deferred mode is off — nothing
    # was probed in deferred mode, and saving would write an all-available
    # cache that poisons later non-deferred shells).
    if "$BU_COMMAND_CACHE_ENABLED" && ! "$BU_COMMAND_CACHE_LOADED" && ! $compat_cache_valid && ! "$BU_COMMAND_COMPAT_DEFERRED" && [[ -n "$fingerprint" ]]; then
        bu_cap_cache_save "$fingerprint"
    fi
}

# Run the deferred command-registry scan if BU_COMMAND_SCAN_LAZY deferred it.
# Called at the top of the CLI dispatcher and completion entry point so the
# first by-name dispatch or completion transparently completes initialization.
# Cheap no-op when the scan already ran.
# bash-ide parse-func-sig
bu_ensure_command_scan()
{
    if [[ "${__BU_COMMAND_SCAN_PENDING:-false}" != true ]]; then
        return 0
    fi
    __BU_COMMAND_SCAN_PENDING=false
    # Temporarily clear lazy mode so __bu_init_env_commands runs the scan
    local _saved=${BU_COMMAND_SCAN_LAZY:-}
    local -r _saved_path=$PATH
    BU_COMMAND_SCAN_LAZY=false
    __bu_init_env_commands
    if [[ "$_saved" != true ]]; then
        # Not deferred by the user but by early init: a module pre-init is
        # dispatching.  __bu_init_env appends the dirs once all are registered;
        # appending the ones known so far here would change the PATH order.
        PATH=$_saved_path
    fi
    if [[ -n "$_saved" ]]; then
        BU_COMMAND_SCAN_LAZY=$_saved
    else
        unset BU_COMMAND_SCAN_LAZY
    fi
    # Register script-level completions from the freshly-scanned registry.
    # Guarded: __bu_init_autocomplete is defined in bu_core_init.sh, which is
    # sourced AFTER the pre-init callbacks.  A module pre-init that dispatches
    # `bu` (e.g. `bu import-environment`) reaches this scan via the lazy path
    # before the function exists; in that case the later bu_init registers
    # completions anyway.
    if declare -F __bu_init_autocomplete &>/dev/null; then
        __bu_init_autocomplete
    fi
}

# PATH appends only: the full scan runs once, in __bu_init_env, after the
# module pre-inits have registered their dirs.  A pre-init that dispatches `bu`
# before then triggers it through bu_ensure_command_scan.
BU_COMMAND_SCAN_LAZY=true __bu_init_env_commands
# Get bu_impl.sh on PATH so that bu can be called
bu_env_append_path "$BU_LIB_BINSRC_DIR"
