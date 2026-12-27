---
layout: page
title: Structured Output
permalink: /structured-output/
nav_order: 6
---

# Structured Output (PowerShell-inspired)

BashTab commands can emit **records instead of text**. Instead of parsing
columns with awk/grep, you filter and shape fields with SQL-style cmdlets or
raw jq, and presentation (table vs JSON) is decided automatically at the end
of the pipeline — just like PowerShell's `Out-Default`.

Everything is built on one idea: **JSONL (one JSON object per line) is the
object stream**, and **jq is the engine**. All of it lives in
[`lib/core/bu_core_out.sh`](../lib/core/bu_core_out.sh).

## Quick tour

```bash
# On a terminal, bu commands render tables
$ bu get-command
name                  type    definition                                  synopsis
--------------------  ------  ------------------------------------------  --------------------------------------------
convert-from-lines    source  commands/pipeline/bu-convert-from-lines.sh   Convert line-oriented text to JSONL records
get-command           source  commands/core/bu-get-command.sh              List registered commands and their properties
...

# Piped, the same command emits JSONL — jq is your Where-Object
$ bu get-command | jq -r 'select(.type == "source") | .name'

# SQL-style cmdlets compose the same operations
$ bu get-command | bu where '.type == "source"' \
    | bu select name,verb | bu sort verb

# ...or as a single query
$ bu get-command | bu query-object where '.type == "source"' \
    select name,verb order-by verb

# Grouping and aggregation
$ bu get-command | bu query-object group-by verb agg count order-by count desc
verb         count
-----------  -----
convert-from 2
convert-to   3
format       2
...
```

## The pipeline model

```
producer → recordify → transform → sink
(raw)      (→JSONL)    (JSONL→JSONL)  (→display)
```

| Layer | Core functions | Cmdlets |
|---|---|---|
| Recordifiers | `bu_out_record`, `bu_out_from_tsv`, `bu_out_from_lines` | `bu new-record`, `bu convert-from-tsv`, `bu convert-from-lines` |
| Transforms | `bu_out_where`, `bu_out_select`, `bu_out_sort_by`, `bu_out_group_by`, `bu_out_distinct` | `bu where`, `bu select`, `bu sort`, `bu count`, `bu query-object`, `bu distinct-object` |
| Sinks | `bu_format_table`, `bu_format_list`, `bu_format_json`, `bu_format_jsonl`, `bu_format_tsv`, `bu_format_csv`, `bu_format_markdown`, `bu_format_html` | `bu format-table`, `bu format-list`, `bu convert-to-json`, `bu convert-to-jsonl`, `bu convert-to-tsv`, `bu convert-to-csv`, `bu convert-to-markdown`, `bu convert-to-html` |
| Dispatcher | `bu_out` | `bu out-default` |

The **functions** are the scripting API — pure JSONL in/out. The **cmdlets**
wrap them for interactive use and add two behaviors:

1. **Implicit Out-Default**: every cmdlet pipes through `bu_out`. At the end
   of a terminal pipeline you get a table; anywhere mid-pipeline you get
   JSONL. No explicit formatter needed.
2. **Pipeline-aware completion** (see below).

### Out-Default format resolution

First match wins:

1. Explicit `--format` flag (`auto table list json jsonl tsv csv markdown html`)
2. `BU_OUTPUT_FORMAT` environment variable
3. stdout is a terminal → `table`; otherwise → `jsonl`

### Stream vs buffer

| Behavior | Formatters / stages |
|---|---|
| Streams (O(1) latency) | `jsonl`, `tsv`, `csv --columns`, `markdown`, `html`, `list`, `where`, `select`, `distinct`¹, `table --stream` |
| Buffers all input | `table` (auto-width), `json` (array envelope), `csv` (no `--columns`: union of keys), `sort`, `group-by` |

¹ `distinct` streams first occurrences but remembers keys seen so far —
inherent to dedupe.

## Authoring structured commands

The pattern — zero forks in the record loop, exactly two jq processes:

```bash
{
    for entry in "${entries[@]}"; do
        printf '%s\t%s\t%s\n' "$name" "$version" "$path"   # builtin printf only
    done
} | bu_out_from_tsv --columns name,version,path | bu_out --format "$format"
```

- Values must not contain tabs/newlines in TSV mode; for arbitrary strings use
  `bu_out_record key="$value"` per record (one jq fork each).
- Expose `--format` (enum `auto table list json jsonl tsv csv markdown html`) and `--columns`
  (comma list, supports `key:Label` display labels) for free via the standard
  `bu_parse_positional` autocomplete DSL — see `commands/bu-get-command.sh`.
- Hints for humans (e.g. "No modules registered") go to **stderr** via
  `bu_log_info` so they never pollute the structured stream.

Register your command's fields so completion can offer them downstream:

```bash
# In your module's preinit script
bu_register_output_fields "bu get-pokemon" name id type hp attack
```

### PowerShell mapping

| PowerShell | BashTab |
|---|---|
| `[PSCustomObject]@{...}` | `bu new-record k=v` / `bu_out_record` |
| ConvertFrom-Csv | `bu convert-from-tsv`, `bu convert-from-lines` |
| Where-Object | `bu where '<jq expr>'` (or raw `jq`) |
| Select-Object | `bu select a,b=version` |
| Select-Object -ExpandProperty | `bu select path --expand` — bare values print as plain text unless `--format` or `BU_OUTPUT_FORMAT` is given, so `cd "$(bu select path --expand)"` works. |
| Sort-Object | `bu sort key [--desc]` |
| Group-Object + Measure-Object | `group-by` + `agg` (flat records, not nested) |
| Measure-Object | `bu count` (= `query-object agg count`; `--format tsv` prints the bare number), `agg sum:f,max:f` without `group-by`, `bu measure-object [field]` |
| Select-Object -Unique | `bu distinct-object` |
| Format-Table / Format-List | `bu format-table` / `bu format-list` |
| ConvertTo-Json | `bu convert-to-json` (+ `jsonl`, `tsv`) |
| Out-Default | `bu out-default` (implicit in every cmdlet) |
| `Get-Cmdlet | Select -First 5` | `first 5` in query-object |

## `bu query-object` — SQL in one command

Clause keywords work **bare or dashed** (`select` / `--select`) and in **any
order**; execution always follows SQL logical order:

```
where → group-by → having → select → distinct → order-by → first
```

| Clause | Semantics |
|---|---|
| `where '<jq expr>'` | Pre-group filter, **source** field names. Repeatable, ANDed. |
| `where field -op value` | Structured comparison: `-eq -ne -gt -lt -ge -le`, `-like -notlike` (glob, bare = substring), `-match -notmatch` (regex), `-contains -notcontains`, `-in -notin` (comma list), `-isnull -isnotnull`; case-insensitive `-ieq -ine -ilike -inotlike -imatch -inotmatch` (`-ieq`/`-ine` compare as lower-cased strings, no numeric coercion). Chain with `and`/`or`. |
| `grep 'pattern'` | Search a pattern across any field value of each record (grep of a row). Default regex; `-like`/`-ilike` glob (`*`/`?`, bare = substring); `-i`/`-ilike` case-insensitive. Repeatable, ANDed. |
| `group-by a[,b]` | Collapse to one record per (composite) key. No `agg` = SELECT DISTINCT keys. |
| `agg [name=]func[:field]` | Aggregates, repeatable and/or comma-separated. `count`, `sum:f`, `avg:f` (numeric only), `min:f`, `max:f`, `first:f`, `last:f`, `collect:f` (array of values). Default name: `func_field`. Without `group-by` the whole stream is one group: always exactly one record (`{"count":0}` on empty input). |
| `having '<jq expr>'` | Post-group filter on group/aggregate fields. Repeatable, ANDed. |
| `select a,b=version` | Project/reorder/rename (`new=old`). |
| `distinct` | Dedupe whole records (first occurrence wins, order preserved, key-order canonicalized). |
| `order-by field [--desc]` | Sort by **output** field names (SELECT aliases, like SQL). |
| `first N` | LIMIT; streams, short-circuits slow producers. |
| `--format`, `--columns` | Output control (`--columns` accepts `key:Label`). |

```bash
bu get-command | bu query-object where '.type == "source"' \
    group-by verb agg count,collect:noun having '.count > 1' \
    select v=verb,n=count order-by n desc first 3

# grep a pattern across any field (regex), or glob/case-insensitive:
bu get-command | bu query-object grep '^get-' select name,verb
bu get-command | bu query-object grep -like command select name
bu get-command | bu query-object grep -ilike get-* select name
```

Design notes:

- Records missing a group key form a `null` group.
- `agg` without `group-by` follows SQL's aggregate-without-GROUP-BY: one
  row even for empty input (`count` and `sum` are `0`, other aggregates
  `null`). `bu where verdict -ne pass | bu count --format tsv` prints how many
  records survived the filter.
- `select x distinct` ≡ `group-by x` once sorted; `distinct` preserves
  original order, `group-by` sorts.
- Composition is eval-free: each clause is a function stage, absent clauses
  are `cat` in the default pipeline executor. The combined executor builds
  a jq program from the same parsed clauses, without shell `eval`.

### Incremental aggregation

`group-by` reduces incoming records to state for each group. `count`, `sum`,
`avg`, `min`, `max`, `first`, and `last` retain only their aggregate state;
`avg` tracks a numeric sum and count. `collect` additionally retains its field
values, including missing/null values. Unused fields and full input records
are not retained.

This applies to both query executors and `bu_out_group_by`. Output remains
sorted by the original grouping keys, with the same aggregate aliases and
numeric/null handling. Memory is proportional to the number of groups and the
size of their retained values, rather than all input records. If nearly every
record creates a new group, or `collect` retains large values, memory can still
be substantial.

Incremental does not mean final groups can be emitted early: later records can
change an existing group. Grouping still requires EOF, so a following `first N`
does not generally avoid reading the full input. `--explain` labels grouping
as `retains-group-state` and describes this EOF requirement.

### Query execution modes

`BU_QUERY_EXECUTOR` selects the implementation for `query-object` and its
query aliases (`where`, `select`, `sort`, `grep`, etc.):

| Mode | Behavior |
|---|---|
| `pipeline` (default) | Original executor: separate processes for clauses, forwarding `cat` stages for unused clauses, and `head` for `first`. |
| `combined` | One jq evaluator for the query clauses, followed by the existing Out-Default formatter. Projection, aggregates, and distinct use shared definitions with the pipeline executor. |

```bash
# Try it for a single query, or select it for the current shell:
BU_QUERY_EXECUTOR=combined bu query-object --from services.jsonl select name first 5
export BU_QUERY_EXECUTOR=combined

# Persist the preference using the normal config command:
bu set-config BU_QUERY_EXECUTOR combined

# Return to the original executor:
bu set-config BU_QUERY_EXECUTOR pipeline
```

Both modes retain clause order, renaming, numeric comparison behavior,
grouping/aggregates, expansion, distinct, output formats, file input/output,
and the existing `--debug` plan used by completion. The setting changes the
query executor only; standalone `bu_out_*` functions retain their pipelines.

Combined queries stream filtering and projection, and remember seen records
for order-preserving distinct. Grouping retains aggregate state per group;
sorting still buffers its input. Both operations need EOF before yielding
final results. `first N` counts results after all preceding clauses
and stops requesting records through jq's `limit`, rather than closing an
internal pipe. `first 0` produces no records without reading input. Input
errors beyond the limit are not examined. As with raw jq generally,
expressions using `input`, `inputs`, or input-position builtins see the
combined evaluator's input rather than a separate clause process's input.

JSONL, JSON, and TSV files are read directly by the combined evaluator; CSV
still requires `jc`. A JSON array must be parsed before its elements can be
queried. Both executors preserve query, input-converter, and formatter failures
through cleanup, even without shell `pipefail`.

An external producer in `producer | bu query-object first N` can still
receive SIGPIPE when the query stops reading, and the outer pipeline can
therefore fail under `set -o pipefail`. Combined mode eliminates the query's
internal `head`/forwarder cancellation; it does not drain the remaining
producer output or hide upstream failures.

### Query errors

Both executors return a nonzero status for a failed stage and add its name and
status to stderr, alongside the tool's original diagnostic. For example:

```text
query-object [pipeline]: where stage failed (status 5)
query-object [combined]: query stage failed (status 5)
```

Pipeline mode can identify individual transform stages. Combined mode reports
the shared jq evaluator as `query`, since its clauses execute together. Invalid
field specifications caught while building that evaluator report `compile`.

When multiple stages fail, the rightmost non-SIGPIPE failure determines the
query status. Cleanup failures are reported but do not replace an existing
query failure. Results already emitted before an error remain partial output;
check the exit status before treating an output file as complete.

In pipeline mode, SIGPIPE (141) from a writer before a successful `first` stage
is treated as expected cancellation. Other failures are retained, including
broken-write errors when SIGPIPE is ignored. SIGPIPE caused by downstream
failure is secondary to that failure. This handling is internal to the query;
it does not change shell options or the status of external upstream producers.

### Explain a query without running it

`--explain` describes the parsed query and its execution stages without consuming
stdin, reading the data file, executing predicates, or writing `outfile`:

```bash
BU_QUERY_EXECUTOR=combined bu query-object --explain \
  where active -eq true select name,score order-by score desc first 5
```

The readable plan shows:

- Input source and format, and the eventual output destination and format.
- Logical clause order, expressions, projections, aggregates, sort direction,
  and the result limit.
- Streaming operations, sorting that buffers input, grouping that retains
  per-group state, and distinct's retained set of seen values.
- Execution stages: the combined jq evaluator, or the original pipeline with
  forwarding `cat` stages and `head`.
- How `first` interacts with buffering and upstream cancellation.

Sorting and grouping need all input before they yield results. A table or JSON
formatter instead buffers the **query results**, which may already be limited
by `first`. JSON file input parses each complete JSON value before unrolling
arrays; CSV conversion buffers input. Combined `first 0` bypasses input and
the other query stages.

Use `--format json` for a pretty-printed JSON plan, or `--format jsonl` for one
compact JSON object:

```bash
bu query-object --explain --format json group-by team agg count,avg:score
```

The structured plan has `version: 1`, `executor`, `input`, `output`, `stages`,
`execution`, and `notes`, alongside the clause and field summary. An expanded
projection has unknown `outputFields` (`null`). Other format choices produce
readable explanations. `--format` still describes the query's eventual output
format; with `auto`, the plan resolves `BU_OUTPUT_FORMAT`, the output file,
and terminal detection as normal. The explanation itself always goes to stdout.

This is a static description, without timings or actual row counts. Raw jq
expressions are passed through as text; constructs such as `input`/`inputs`
can alter the ordinary per-record behavior described by the plan. Argument,
file-path, and dependency checks still apply.

### The existing `--debug` summary

`--debug` parses the query without reading stdin or executing its transforms:

```bash
bu query-object --debug select label=name,score order-by score first 5
# {"clauses":["select","order-by"],"outputFields":["label","score"]}
```

`clauses` lists the kinds of clauses relevant to field analysis. `outputFields`
contains projected names (after renaming), or group keys and aggregate names
when there is no projection. Otherwise it is `null`; completion can inherit
the upstream fields. The summary is a completion aid, not a runtime trace:
it omits `first`, sort direction, clause expressions, and executor details.
Argument and file-path checks still apply. Both executors emit the same format.
`--debug` and `--explain` share a plan builder; `--debug` preserves its original
JSON projection for completion and takes precedence when both flags are present.

## Tables

`bu_format_table` (buffered, the default sink):

- Column widths from data, then widest columns shrink until the table fits
  `$COLUMNS`; overflow truncated with `…`.
- Header is bold on a terminal; rows are right-trimmed (no trailing spaces).
- `--columns a,b:Label` — order/select fields, rename headers.
- `--colors name=green,version=yellow` — per-column color (keys, not labels).
- `--style name` — table border/separator style (see below); default
  `unicode`, overridable via `BU_TABLE_STYLE`.
- `--stream` — emit immediately with proportional widths from `$COLUMNS`
  (requires `--columns`). Use for large/slow streams.
- Empty input → no output (PowerShell semantics).

### Table styles

`bu format-table --style <name>` (or `BU_TABLE_STYLE=<name>`) picks a
border/separator look. `unicode` (single-line box-drawing `┌─┬┐ │ ├┼┤ └┴┘`)
is the default. The rest:

| Style | Look |
|---|---|
| `plain` | Padded columns only — no header underline, no bold |
| `ascii` | `+`/`-`/`\|` box |
| `unicode` | Single-line box-drawing (`┌─┬┐ │ ├┼┤ └┴┘`) |
| `double` | Double-line box-drawing (`╔═╦╗ ║ ╠╬╣ ╚╩╝`) |
| `clickhouse` | ClickHouse `PrettyCompact` — single-line box, no header rule |
| `markdown` | `\| a \| b \|` + `\|---\|---\|` header (GitHub-flavoured) |
| `mysql` | `+----+` borders between every row |
| `psql` | Postgres-style `-+-` header separator only |

Styles are registered in `__BU_TABLE_STYLES` (a name → JSON-descriptor
assoc) and extended with `bu_register_table_style <name> <descriptor>`,
e.g. from a module preinit script. A descriptor sets `left`/`vsep`/`right`
(line wrappers) and optional `top`/`hsep`/`rsep`/`bottom` rule specs
(`{left,char,join,right,min,pad}`) plus `header_bold`.

The `markdown` style is for reading on a terminal: it is fitted to
`$COLUMNS` (cells truncated, columns hidden) and does not escape `|` in cells.
For a table to paste into a document (a GitHub Actions job summary, a wiki
page) use `--format markdown` (`bu_format_markdown`) instead: every cell in
full, `|` escaped as `\|`, line breaks as `<br>`, no padding or colour.

`bu_format_list` renders `key : value` blocks — good for wide records on
narrow terminals.

## Pipeline-aware completion

After a pipe, field names of the producer's records are offered:

```bash
bu get-command | bu select <TAB>     # name verb noun namespace type definition synopsis fields stage input output requires_all requires_any module shadows shadowed_by columns
bu get-command | bu select name,<TAB>  # comma-aware: the remaining fields
bu get-command | bu where <TAB>      # .name .verb .noun .namespace .type .definition .synopsis .fields .stage .input .output .requires_all .requires_any
```

Sources, in order:

1. **Static registry** `BU_OUT_PRODUCER_FIELDS` (longest producer-prefix
   match, so flags and later stages don't break it). Seeded for the builtins;
   extend with `bu_register_output_fields`.
2. **Opt-in probing**: `BU_OUT_PROBE_PIPELINE=true` plus the producer head in
   `BU_OUT_PROBE_COMMANDS` executes the producer as typed and reads keys off
   the first JSONL record. Off by default — it runs user-typed text.

Producer text is resolved from the completion bindings via dynamic scope
(`command_line_front_before_pipe` for the legacy parser, `pipe_before` for
tree-sitter), with a `COMP_WORDS` pipe-walk fallback.

### Command completion after a pipe

At the command position after a pipe (`bu get-command | <TAB>`), candidate
commands are filtered by compatibility with the upstream stream:

- **Format** — a command is offered only if its `input` format token matches
  the upstream `output` (e.g. after `bu convert-to-tsv`, jsonl consumers like
  `bu select` are hidden; `bu convert-from-tsv` and `bu convert-from-lines`
  remain). Unknown formats are never filtered out — only positively-known
  mismatches are hidden.
- **Fields** — a command with a `# Requires-All:` contract is offered only when
  the upstream producer's fields are statically known to include every
  required field; a `# Requires-Any:` contract is satisfied when at least one
  is present. Static resolution uses multi-stage analysis, the field
  registry, and `# Fields:` headers (no producer execution).

### Static pipeline validation

`bu validate-pipeline '<pipeline>'` statically checks a pipeline's field
references and reports any field a stage reads that is not produced
upstream — the runtime analogue of the completion filter:

```bash
bu validate-pipeline 'bu get-command | bu sort madeup'   # {"field":"madeup"}
bu validate-pipeline 'bu get-command | bu select name'   # (no output = valid)
```

Only structurally-parseable reads are checked: `sort`/`select`/`where`/
`group-by` field arguments and `# Requires-All:`/`# Requires-Any:` contracts.
Raw jq expressions, `order-by` aliases, and `grep` patterns are skipped;
unknown producers make validation skip rather than report false positives.

### Inferred output schema

`bu get-shape <producer>` runs a producer once and infers the record shape:
one record per field with its observed JSON type(s), whether it is present
on every record, presence/null counts, and the declared type, unit and
description:

```bash
bu get-shape get-command    # name/type/types/required/count/null_count/declared_type/unit/description per field
```

Declared fields from the producer's `# Fields:` or `# Column:` headers are
listed first (in declared order), even when the producer emitted no records;
inferred-only fields follow. `type` and `types` are always observed, never
hand-authored. A field declared with `# Column:` (or
`bu_register_output_columns`) also carries its `declared_type`, `unit` and
`description`, so a mismatch stands out: a declared `int` that arrives as a
string shows `type` `string` next to `declared_type` `int`. All three are
null for an undeclared field.

### File schema inference

Cmdlets and clauses that read a data file infer the record schema directly
from the file — the header row for CSV/TSV, the first record's keys for
JSONL/JSON — and feed it into the same field-aware completion machinery as a
pipeline producer. No producer execution and no hand-authored registry
entry:

```bash
bu query-object --from data.csv select <TAB>   # type name verb version ...
bu query-object --from data.csv where <TAB>    # field names from the header
bu import-tsv data.tsv | bu select <TAB>       # same, via a recordify_file stage
```

Formats are detected by extension: `.csv` (via `jc`), `.tsv`/`.tab`,
`.jsonl`/`.ndjson`, and `.json`. `query-object --from` dispatches the same
way at runtime, so `--from data.csv` / `--from data.tsv` query a file
directly instead of requiring a `convert-from-*` stage first.

The `import-*` cmdlets are thin `# Pipeline: recordify_file` file producers
that emit JSONL and register the file's schema for downstream completion:

```bash
bu import-csv   data.csv    # jc --csv; header row becomes the keys
bu import-tsv   data.tsv    # first row is the header
bu import-jsonl data.jsonl  # passthrough (identity), registers the schema
bu import-json  data.json   # unroll an array / pass an object through
```

Inference is read-only and bounded: it inspects only regular files (never
FIFOs/devices), reads at most the header plus one row (CSV/TSV) or the first
record (JSONL/JSON), and is memoized per `path:mtime:size` for the session.
Distinct field *values* are also completed at the `where -eq` / `-in` value
position from the same bounded file sample.

### Runtime record validation

Commands with `# Requires-All:` / `# Requires-Any:` contracts validate incoming
JSONL records before passing them to their input-processing loop. This includes
both consumers and transforms that act on records, such as `remove-git-tag`.
The defaults preserve the original behavior: warn about missing fields in the
first record and pass the stream through.

```bash
# Check every record and reject the first invalid one:
bu set-config BU_OUT_VALIDATE_RECORDS all
bu set-config BU_OUT_VALIDATION error

# Restore the original behavior:
bu set-config BU_OUT_VALIDATE_RECORDS first
bu set-config BU_OUT_VALIDATION warn
```

`BU_OUT_VALIDATION` accepts `off`, `warn`, or `error`.
`BU_OUT_VALIDATE_RECORDS` accepts `first` or `all`.
The legacy `BU_OUT_STRICT=false` switch also disables validation, regardless of
these settings. A command without a field contract passes input through.

In warning mode, records pass through without reformatting and diagnostics go
to stderr. Error mode stops at the first invalid record, does not forward it or
subsequent records, and returns status **2**. Diagnostics include the command,
input line number, and missing fields; malformed JSON and non-object records
are also invalid. Blank lines count as invalid JSON records. Field presence is
the contract: a present field whose value is `null` still counts as present.
Type checks are not inferred from the first record.

For example, under `all`/`error`, this stream fails on record 2:

```jsonl
{"name":"alpha"}
{"unexpected":"beta"}
```

Validation uses one streaming jq process, rather than spawning jq per field
per record. Built-in commands propagate its status even when their input loop
uses process substitution. Commands that gather names before acting abort
before applying those actions; streaming consumers may already have acted on
valid preceding records. This is not transactional rollback or whole-stream
preflight validation.

When adding a consumer, use the managed reader and check its status instead of
an unchecked `done < <(__bu_out_strict_guard ...)`:

```bash
local validation_fd validation_pid validation_status=0 record
__bu_out_strict_open validation_fd validation_pid my-command || return 1
while IFS= read -r record; do
    # Process the validated record (or accumulate records before acting).
    :
done <&"$validation_fd"
__bu_out_strict_close "$validation_fd" "$validation_pid" || validation_status=$?
# Perform the command's scope cleanup, then return validation_status if nonzero.
```

An optional fourth argument to `__bu_out_strict_open` is a jq expression for
extracting consumer values, such as `.name // empty`. Read the stream to EOF
and always close/wait; the helper preserves validator and extractor failures.

### Alias merging in option completion

Case-pattern alternatives equal modulo leading `-`/`+` and case
(`--select|select|SELECT`) collapse into one row: the **first** form wins
(the row switches to a typed prefix so the prefix filter keeps it), metadata lists
`aka <other forms>`, and using any form excludes the group. Alternatives that
differ after normalization (`-v|--verb`, `--json|--yaml`) stay separate rows.
Put the preferred insert form first in the pattern.

### Multi-word verbs

Command name parsing honors `BU_MULTI_WORD_VERBS` (default `convert-to`,
`convert-from`), longest match first — `bu-convert-to-jsonl.sh` registers
verb=`convert-to`, noun=`jsonl`. Extend the array for custom multi-word verbs.

## Configuration reference

| Variable | Default | Purpose |
|---|---|---|
| `BU_OUTPUT_FORMAT` | *(empty)* | Force output format when `--format auto` |
| `BU_QUERY_EXECUTOR` | `pipeline` | Query execution mode: `pipeline` (original separate stages) or `combined` (one jq evaluator before formatting). |
| `BU_TABLE_STYLE` | `unicode` | Default table style. `plain`, `ascii`, `unicode`, `double`, `clickhouse`, `markdown`, `mysql`, or `psql` (see [Table styles](#table-styles)). Overridden per-call by `--style`. |
| `BU_TABLE_PAGER` | `preset:less` | Pager for tables. `preset:less` → `less -FRX` (short output prints and returns), `preset:bat` → `bat --paging=always`, `preset:never` → cat, or a raw command like `less -FRX`. Empty disables. |
| `BU_OUT_PRODUCER_FIELDS` | builtins | Assoc: producer prefix → field list |
| `BU_OUT_PROBE_PIPELINE` | `false` | Master switch for live probing during completion |
| `BU_OUT_PROBE_COMMANDS` | *(empty)* | Assoc allowlist of probe-safe producer heads |
| `BU_OUT_STRICT` | `true` | Legacy master switch; `false` disables record validation. |
| `BU_OUT_VALIDATION` | `warn` | Contract validation action: `off`, `warn`, or `error`. |
| `BU_OUT_VALIDATE_RECORDS` | `first` | Validate the `first` record or `all` records. |
| `BU_OUT_PIPE_METADATA` | `true` | Record which pipeline produced a pipe, so `... \| bu get-column` can describe it (see [Describing a live pipe](#describing-a-live-pipe)). `false` writes no sidecars. |
| `BU_PIPELINE_CONTRACT_WARN` | `true` | Scan-time warnings for commands missing a `# Pipeline:` header or field contract (`false` silences) |
| `BU_MULTI_WORD_VERBS` | `convert-to convert-from` | Multi-word verb list for name parsing |

**Dependency**: `jq` (≥1.6) is required for all of the above; the module
checks at source time and errors with install instructions otherwise.

## Command discovery and the `# Synopsis` convention

Every command may declare a static one-line description via a `# Synopsis:`
comment in the first 30 lines of its script file:

```bash
#!/usr/bin/env bash
# Synopsis: List registered commands and their properties
```

Rules:
- One sentence, imperative, <100 characters, no trailing period.
- Plain text only — no variable interpolation, no command substitution,
  no ANSI color codes. The text is extracted verbatim.
- First match within the first 30 lines wins; scanning stops there.
- Non-file commands (aliases, functions) get synopses from the registry
  (set via `--synopsis` on registration functions). An alias without a
  registered synopsis has an empty synopsis; its expansion is exposed as
  the `definition` field of `bu get-command`.

### Pipeline contract headers

Command scripts declare their pipeline behavior with `# Key: value` headers
in the same first-30-lines block. All of them are read by a single shared
header parser (`__bu_command_header_get`), so adding a header is cheap and
needs no central registry.

```bash
#!/usr/bin/env bash
# Pipeline: codec            # stage effect: producer | passthrough | project |
                            #   query | transform | consume | standalone | sink |
                            #   codec | recordify_tsv | recordify_lines |
                            #   recordify_new | recordify_jc | recordify_file
# Requires-All: host port   # (optional) EVERY field must be present
# Requires-Any: unit name    # (optional) at least ONE field must be present
# Fields: name path version  # (optional) output fields this producer emits
```

- `# Pipeline:` — the pipeline stage effect. `input`/`output` format tokens
  in `bu get-command` are derived from it (and, for `codec`, from the noun:
  `convert-to-json` → `jsonl → json`). Function/alias commands that have no
  file register via `bu_register_stage_effect` instead.
  - `producer` — `none → jsonl`: emits records from its own data sources.
  - `transform` — `jsonl → jsonl`: consumes records and emits its own result
    records (output schema = its own `# Fields:`, falling back to input).
  - `consume` — `jsonl → none`: acts on each record, no stream out.
  - `standalone` — `none → none`: participates in no pipeline at all.
- `# Requires-All:` — field names a cmdlet must ALL receive on piped JSONL
  (AND; surfaced in `bu get-command` and the `--help` PIPELINE section).
- `# Requires-Any:` — field names a cmdlet accepts ANY one of (OR; the
  structural-typing fallback, e.g. services reading `.unit // .name`).
- `# Fields:` — output field names a producer emits, used for pipeline-aware
  completion after a pipe.

### `# Column:` — types, units, and descriptions

Declare one output column per header line:

```bash
# Pipeline: producer
# Column: name string Widget name
# Column: up bool Widget responds to pings
# Column: lag int ns Ping round trip, p50
# Column: host string Widget host
```

The grammar is `# Column: <name> <type> [<unit>] <description>`. Supported
types are `string int float bool object array any`. An unrecognized type
token starts the description and the type becomes `any`. A missing name is
invalid. The optional unit is recognized only from
`ns us ms s min h d bytes kb mb gb pct bps ticks`; other tokens start the
description (`count int nanoseconds are not a unit` has no unit).

Column names, in declaration order, supply the field list when there is no
`# Fields:` header. If both exist, `# Fields:` wins. Headers normally occupy
the first 30 lines, but a contiguous run of `# Column:` lines starting in
that window is read to its end. A code line or another kind of header ends
the continuation.

Functions and aliases without files can register the same metadata:

```bash
bu_register_output_columns "bu get-widget" \
    "name string Widget name" "lag int ns Ping round trip, p50"
```

This also registers the field names for pipeline analysis. File declarations
are parsed and cached lazily. Inspect a command or trace a quoted pipeline
with `bu get-column` (also spelled `bu explain-column`):

```bash
bu get-column get-module
bu explain-column 'get-module | where dirty -eq true | select name,r=rank'
bu get-column 'get-widget | query-object group-by host agg count,avg:lag,worst=max:lag'
```

Tracing is static: no producer is executed. Registered commands can omit the
`bu` prefix. Filters retain descriptions; projections retain or rename them;
aggregates synthesize descriptions and carry units through numeric aggregates.
The output fields are `column type unit description source producer derived`.
`source` is `declared`, `derived`, or `none` for fields without descriptions.
Unknown stages such as `jq` fail instead of guessing. Use `--format` and
`--columns` to choose the presentation.

`bu get-command` reports the same declarations in its `columns` field: an
array of `{column, type, unit, description}` objects in declared order, or
null when the command declares none (a command with only `# Fields:` is
null). That makes description coverage a query:

```bash
bu get-command | bu where columns -isnull                            # no column descriptions
bu get-command | bu where columns -isnull and stage -eq producer     # producers only
```

Declared columns appear in an **OUTPUT COLUMNS** section before **OPTIONS**
in command help. Field Tab completions, including comma lists in `select`,
`group-by`, and `--columns`, show `type unit  description` in the hint column.
Renamed fields retain their original descriptions. The completion DSL's
`--field-enum ... field-enum--` adds these hints to enumerated field names.

#### `# Columns-From:` — columns that depend on the arguments

Some producers emit different fields for different flags (`get-volume
--inodes`), and recordifiers take their field names from the command line
(`convert-from-tsv --columns name,version`). A fixed list of `# Column:` lines
cannot describe those. Name a function instead:

```bash
# Pipeline: producer
# Column: name string Filesystem
# Column: size int bytes Size on disk
# Column: inodes int Inodes used
# Columns-From: __myapp_volume_columns
```

```bash
# In the module's preinit (the function must be defined before it is needed;
# a command script is not sourced to describe it).
__myapp_volume_columns() {
    BU_RET=(name size)
    case " $* " in *' --inodes '*) BU_RET=(name inodes) ;; esac
    return 0
}
```

The function receives the stage's arguments, the words after the command
name, exactly as they appear in the pipeline text: nothing is expanded and
the producer is not run. It sets `BU_RET` to one entry per output column, in
order. An entry is a full declaration in the `# Column:` grammar
(`note string Free-form note`) or a bare name, which takes its type, unit and
description from the command's own `# Column:` line of that name. So the
usual pattern is to declare every possible column statically (they all show
in `--help`) and let the function pick. If the function is not defined,
returns non-zero, or declares nothing, the static declarations are used.

Function and alias commands register the same thing with
`bu_register_output_columns_from "bu get-volume" __myapp_volume_columns`.

`bu get-column`, lineage through `select`/`agg`, field completion hints and
the pipe form all go through it:

```bash
bu get-column 'get-volume --inodes | select name,n=inodes'
bu get-column 'convert-from-tsv --columns name,version'
printf 'a\t1\n' | bu convert-from-tsv --columns name,n | bu get-column
```

The built-in recordifiers use it: `convert-from-tsv` (`--columns`),
`convert-from-lines` (`--column`) and `new-record` (`key=value` is `string`,
`key:=value` is `any`).

#### Describing a live pipe

`bu get-column 'a | b'` is static: it explains a pipeline without running it.
With no argument and records on stdin, `bu get-column` describes the pipeline
that is feeding it:

```bash
bu get-command | bu where verb -eq get | bu get-column --columns column,type,source,observed
bu get-command | bu where verb -eq get | bu explain-column
```

The declared columns and their lineage come out as in the static form, plus an
`observed` column: the value types actually seen on stdin, in the `# Column:`
vocabulary (`string int float bool array object null`; a number is `int` when
it has no fractional part), in first-seen order and joined with commas
(`int,float`, `int,null`). A declared column that no record carried is
`absent`; on an empty stream `observed` is null. A field that nobody declared
is appended with `source` = `inferred`, its type set to the one non-null type
observed (`any` when there are several), and no unit or description.

**How the reader knows the pipeline.** A pipe carries bytes, not metadata, but
every pipe has an inode that both ends can see: the writer's
`/proc/<pid>/fd/1` and the reader's `/proc/<pid>/fd/0` both link to
`pipe:[<inode>]`. Each top-level `bu` dispatch whose stdout is a pipe writes a
*sidecar* `$BU_OUT_DIR/pipes/<inode>` before the command runs:

```text
pgid 48213
upstream 91532
stage bu where verb -eq _
```

`upstream` is the inode of the stage's own stdin pipe (empty when stdin is not
a pipe). The reader reads its first line of input, looks up the sidecar for
its fd 0, prepends the stage, and follows `upstream` until it reaches a
producer, an empty `upstream`, or 64 hops; then it hands the rebuilt pipeline
to the static analyzer and deletes the sidecars it used. Reading a line first
is what makes this race-free: a sidecar is on disk before its command writes a
byte, and a middle stage reads its own input before writing.

- **pgid rule.** Inodes are recycled, so a sidecar is accepted only when its
  `pgid` equals the reader's. The members of one pipeline share a process
  group, under job control and in scripts alike; a stale sidecar left by an
  earlier job does not.
- **`_` placeholder.** An argument that is empty or contains whitespace, `|`,
  a quote or a backslash is stored as `_`. The analyzer reads a stage word by
  word, and lineage depends on clause structure (what `select` keeps, what
  `agg` computes), never on filter values, so those values are not written to
  disk verbatim. The key of a `key=value` argument is kept (`name=_`), since
  for `bu new-record` it names a field.
- **Broken chain.** A stage that is not a `bu` command (`grep`, `jq`, `cat`)
  writes no sidecar. If the chain cannot be followed back to a producer, or
  stdin is a file, or the analyzer cannot trace the pipeline, the reason is
  logged at info level and every column is inferred from the records.
  The pipe form never fails. A chain whose earliest known stage defines its
  own schema is complete wherever its input came from
  (`cat hosts.tsv | bu convert-from-tsv --columns name,ip | bu get-column`).
- **`bu get-member`.** The same lookup feeds `bu get-member`: when the
  pipeline is known, each observed field also carries the declared `type`,
  `unit` and `description` of its column (null for a field nobody declared).
  Without a chain it emits its four basic fields, as before.
- **Nesting.** Only the outermost dispatch writes; a command that calls `bu`
  internally leaves no sidecars for its private pipes.
- **Reaping.** A pipeline with no `bu get-column` at the end leaves its
  sidecars behind. Files older than an hour are deleted on 1 write in 128
  (in the background) and on every pipe-form `bu get-column`.
- **Cost.** Nothing when stdout is not a pipe. Otherwise one `readlink` fork
  and one small file write per dispatch (a few milliseconds). Set
  `BU_OUT_PIPE_METADATA=false` to turn it off. Without `/proc` (macOS) no
  sidecars are written and the pipe form always infers.

### Agent and script integration

Agents and scripts should enumerate capabilities via:

```bash
bu get-command --format jsonl
```

Each record includes all seventeen fields (`columns` abridged here):

```json
{"name":"get-command","verb":"get","noun":"command","namespace":"bu",
 "type":"source","definition":"/path/to/commands/core/bu-get-command.sh",
 "synopsis":"List registered commands and their properties",
 "fields":"name verb noun namespace type definition synopsis fields stage input output requires_all requires_any module shadows shadowed_by columns",
 "stage":"producer","input":"none","output":"jsonl","requires_all":"","requires_any":"",
 "module":"bu","shadows":null,"shadowed_by":null,
 "columns":[{"column":"name","type":"string","unit":null,"description":"Command name"}]}
```

- `definition` — what the name resolves to: the script path for `execute`/`source`
  commands, the function name for `function` commands, or the full expansion spec
  for `alias` commands (e.g. `query-object --where {...}`)
- `synopsis` — one-line description (static, safe to parse)
- `fields` — output fields this command produces (space-joined, for pipeline composition)
- `stage` — pipeline stage effect: `producer`, `passthrough`, `project`, `query`,
  `transform`, `consume`, `standalone`, `sink`, `codec`, `recordify_*`, or empty
  if unregistered
- `input` / `output` — stream format tokens (`jsonl`, `json`, `tsv`, `csv`,
  `text`, `base64`, `display`, `none`): what the cmdlet accepts as pipeline
  input and what it emits. Derived from `stage` (and, for `codec`, the noun)
- `requires_all` — fields the cmdlet must ALL receive from upstream
  (`# Requires-All:` header, AND), space-joined
- `requires_any` — fields the cmdlet accepts ANY one of (`# Requires-Any:`
  header, OR), space-joined
- `columns` — declared output columns as an array of
  `{column, type, unit, description}` objects, null when none are declared

This is a single fast call (~7ms awk scan) that gives agents a complete
manifest of available commands — no per-command `--help` forks needed.

New commands created with `bu new-command` get a placeholder `# Synopsis:` line
in the template so they never ship without one.

## Testing

`test/out_test.bats` (126 tests, run via `./bu_run_tests.sh`):

- All assertions are TTY-independent: captured stdout is a pipe, so
  Out-Default deterministically resolves to JSONL and headers are unbolded.
- Terminal behavior is covered with a real pty via `script(1)`.
- Completion is tested end-to-end through `bu_autocomplete_get_autocompletions`
  with binding locals (`command_line_front_before_pipe`, `pipe_before`)
  simulated per test.
