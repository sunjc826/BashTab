#!/usr/bin/env bash
# Dispatch: source
# Pipeline: producer
# Synopsis: Infer the output record shape of a producer command
# Column: name string Field name
# Column: type string Observed JSON type, mixed when it varies, null when never emitted
# Column: types string Every observed JSON type, joined by |
# Column: required bool Field is present on every record
# Column: count int Records that carry the field
# Column: null_count int Records where the field is null
# Column: declared_type string Type from the producer's column declaration, null when undeclared
# Column: unit string Declared unit, null when there is none
# Column: description string Declared description, null when undeclared
function __bu_bu_get_shape_main()
{
local -r invocation_dir=$PWD

# shellcheck source=./__bu_entrypoint_decl.sh
source "$BU_NULL"

bu_scope_push_function
bu_run_log_command "$@"

local producer=
local format=auto
local columns=
local is_help=false
local error_msg=
local autocompletion=()
local shift_by=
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
        # Display columns as key:Label (comma-separated)
        bu_parse_positional $# --hint "Comma-separated columns"
        columns=${!shift_by}
        ;;
    -h|--help)# _FLAG
        # Print help
        is_help=true
        ;;
    *)
        if [[ -n "$producer" ]]
        then
            bu_parse_error_enum "$1"
            break
        fi
        producer=$1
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
if bu_env_is_in_autocomplete
then
    bu_autocomplete
    return 0
fi

if "$is_help"
then
    bu_autohelp \
        --description "
Infer the output record shape of a producer command: one record per field
with its observed JSON type(s), whether it is present on every record, and
presence/null counts. Runs the producer once (in a subshell) and pipes its
JSONL through schema inference.

Declared fields from the producer's # Fields: or # Column: headers are
listed first (in declared order), even when the producer emitted no records;
inferred-only fields follow.

A field declared with # Column: (or bu_register_output_columns) also carries
its declared_type, unit and description next to the observed type, so a
mismatch stands out: a declared int that arrives as a string shows type
string, declared_type int. All three are null for an undeclared field.
" \
        --example "Inspect a producer" "bu get-shape get-command" \
        --example "Types for grouping/aggregation" "bu get-shape get-command | bu where 'type == \"number\"' select name"
    return 0
fi

if [[ -z "$producer" ]]
then
    error_msg="Expected a producer command name (e.g. bu get-shape get-command)"
    bu_autohelp
    return 1
fi

local producer_file=${BU_COMMANDS[$producer]:-}
if [[ -z "$producer_file" || ! -f "$producer_file" ]]
then
    bu_log_err "Unknown or non-file producer[$producer]. bu get-shape resolves file-backed commands only."
    bu_scope_pop_function
    return 1
fi

# Declared schema (name list + order) from the # Fields: or # Column: headers.
local declared=
__bu_command_fields_get "$producer_file" declared
local -a declared_fields=()
read -r -a declared_fields <<< "$declared"
local declared_json='[]'
if ((${#declared_fields[@]} > 0))
then
    declared_json=$("$BU_OUT_JQ" -cn --args '$ARGS.positional' -- "${declared_fields[@]}")
fi

# Declared type/unit/description per field, as JSONL. Tracing is static; a
# producer it cannot trace simply has no declared columns.
local declared_columns=
declared_columns=$(__bu_column_explain_pipeline "bu $producer" 2>/dev/null) || declared_columns=

# Run the producer once in a subshell and infer the schema in a single jq
# pass: per-field type(s), required flag, and counts, merged with the
# declared field list (declared order first, then inferred-only fields) and
# the declared columns.
local -a out_args=(--format "$format")
[[ -n "$columns" ]] && out_args+=(--columns "$columns")

( BU_COMP_FAKE=1 bu "$producer" --format jsonl 2>/dev/null ) \
    | "$BU_OUT_JQ" -sc --argjson declared "$declared_json" --arg columns "$declared_columns" '
        . as $rows
        | ($columns | split("\n") | map(select(. != "") | fromjson | select(.source == "declared")
            | {key: .column, value: .}) | from_entries) as $column_map
        | ($rows | length) as $total
        | (($rows | map(keys_unsorted) | add) // []) | unique as $seen
        | ($declared + [ $seen[] | select(. as $k | $declared | index($k) == null) ]) as $keys
        | $keys[] as $k
        | ([$rows[] | select(has($k))] | length) as $cnt
        | ([$rows[] | select(has($k) and .[$k] == null)] | length) as $nulls
        | ([$rows[] | select(has($k)) | .[$k] | type] | unique) as $ts
        | {
            name: $k,
            type: (if ($ts | length) == 1 then $ts[0] elif ($ts | length) > 1 then "mixed" else null end),
            types: ($ts | join("|")),
            required: ($total > 0 and $cnt == $total),
            count: $cnt,
            null_count: $nulls,
            declared_type: $column_map[$k].type,
            unit: ($column_map[$k].unit | if . == "" then null else . end),
            description: $column_map[$k].description
          }
    ' | bu_out "${out_args[@]}"

bu_scope_pop_function
}

__bu_bu_get_shape_main "$@"
