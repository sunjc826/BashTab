#!/usr/bin/env -S bats --jobs 8

# Tests for __bu_autocomplete_filter_prefix, the completion engine's final
# prefix filter over COMPREPLY and BU_COMPREPLY_METADATA.

setup() {
    load "test_helper/bats-assert/load.bash"
    load "test_helper/bats-support/load.bash"

    DIR="$( cd "$( dirname "$BATS_TEST_FILENAME" )" >/dev/null 2>&1 && pwd )"
    # shellcheck source=../bu_entrypoint.sh
    source "$DIR"/../bu_entrypoint.sh

    # shellcheck source=./test_helper/bu_bats_decl.sh
    source "$BU_NULL"

    COMPREPLY=()
    BU_COMPREPLY_METADATA=()
}

# Assert that the array named $1 holds exactly the remaining arguments
__assert_array() {
    local -n _actual=$1
    shift
    local -a expected=("$@")
    assert_equal "${#_actual[@]}: $(printf '<%s>' "${_actual[@]}")" \
        "${#expected[@]}: $(printf '<%s>' "${expected[@]}")"
}

function test_filter_prefix_no_metadata { #@test
    COMPREPLY=(foo_bar other foo_qux xfoo_)
    __bu_autocomplete_filter_prefix foo_
    __assert_array COMPREPLY foo_bar foo_qux
    __assert_array BU_COMPREPLY_METADATA
}

function test_filter_prefix_metadata_aligned { #@test
    COMPREPLY=(--all --bar --almost)
    BU_COMPREPLY_METADATA=("every one" "a bar" "100% nearly")
    __bu_autocomplete_filter_prefix --al
    __assert_array COMPREPLY --all --almost
    __assert_array BU_COMPREPLY_METADATA "every one" "100% nearly"
}

function test_filter_prefix_metadata_covers_head_only { #@test
    COMPREPLY=(--flag repo:x --other repo:a other:b repo:c)
    BU_COMPREPLY_METADATA=(flag "head x" other)
    __bu_autocomplete_filter_prefix repo:
    __assert_array COMPREPLY repo:x repo:a repo:c
    __assert_array BU_COMPREPLY_METADATA "head x"
}

function test_filter_prefix_head_survivor_and_whole_tail { #@test
    COMPREPLY=(--flag repo:x repo:a repo:b)
    BU_COMPREPLY_METADATA=(flag "head x")
    __bu_autocomplete_filter_prefix repo:
    __assert_array COMPREPLY repo:x repo:a repo:b
    __assert_array BU_COMPREPLY_METADATA "head x"
}

function test_filter_prefix_whole_tail_only { #@test
    COMPREPLY=(--flag repo:a repo:b)
    BU_COMPREPLY_METADATA=(flag)
    __bu_autocomplete_filter_prefix repo:
    __assert_array COMPREPLY repo:a repo:b
    __assert_array BU_COMPREPLY_METADATA
}

# Pipeline field hints are attached by index, so metadata can have holes
function test_filter_prefix_sparse_metadata { #@test
    COMPREPLY=(name host hits port)
    BU_COMPREPLY_METADATA=()
    BU_COMPREPLY_METADATA[2]="int  number of hits"
    __bu_autocomplete_filter_prefix h
    __assert_array COMPREPLY host hits
    __assert_array BU_COMPREPLY_METADATA "" "int  number of hits"
}

function test_filter_prefix_metadata_longer_than_compreply { #@test
    COMPREPLY=(a b)
    BU_COMPREPLY_METADATA=(ma mb stale)
    __bu_autocomplete_filter_prefix ""
    __assert_array COMPREPLY a b
    __assert_array BU_COMPREPLY_METADATA ma mb
}

function test_filter_prefix_empty_prefix { #@test
    COMPREPLY=(--flag a b)
    BU_COMPREPLY_METADATA=(flag)
    __bu_autocomplete_filter_prefix ""
    __assert_array COMPREPLY --flag a b
    __assert_array BU_COMPREPLY_METADATA flag

    # Empty entries hold no word
    COMPREPLY=(a "" b)
    BU_COMPREPLY_METADATA=()
    __bu_autocomplete_filter_prefix ""
    __assert_array COMPREPLY a b
}

function test_filter_prefix_splits_words { #@test
    COMPREPLY=('classic markdown plain')
    __bu_autocomplete_filter_prefix m
    __assert_array COMPREPLY markdown

    COMPREPLY=($'classic markdown\tplain')
    __bu_autocomplete_filter_prefix ""
    __assert_array COMPREPLY classic markdown plain

    # A single word with blanks around it still loses them
    COMPREPLY=('foo ' ' fob')
    __bu_autocomplete_filter_prefix fo
    __assert_array COMPREPLY foo fob
}

function test_filter_prefix_splits_words_in_head { #@test
    COMPREPLY=('alpha beta almond' --flag tail)
    BU_COMPREPLY_METADATA=(words flag)
    __bu_autocomplete_filter_prefix al
    __assert_array COMPREPLY alpha almond
    __assert_array BU_COMPREPLY_METADATA words words
}

function test_filter_prefix_does_not_expand { #@test
    COMPREPLY=('$HOME' '$(echo hi)' '~' '100%5')
    __bu_autocomplete_filter_prefix ""
    __assert_array COMPREPLY '$HOME' '$(echo' 'hi)' '~' '100%5'

    COMPREPLY=('$HOME' 100%5)
    BU_COMPREPLY_METADATA=(home percent)
    __bu_autocomplete_filter_prefix 1
    __assert_array COMPREPLY 100%5
    __assert_array BU_COMPREPLY_METADATA percent

    # Neither side is a pattern
    COMPREPLY=('a*b' axb)
    BU_COMPREPLY_METADATA=()
    __bu_autocomplete_filter_prefix 'a*'
    __assert_array COMPREPLY 'a*b'
}

function test_filter_prefix_dequotes { #@test
    COMPREPLY=(foo_bar foo_qux)
    __bu_autocomplete_filter_prefix '"foo_b'
    __assert_array COMPREPLY foo_bar

    COMPREPLY=(foo_bar foo_qux)
    __bu_autocomplete_filter_prefix "'foo_q"
    __assert_array COMPREPLY foo_qux

    COMPREPLY=(foo_bar foo_qux)
    __bu_autocomplete_filter_prefix 'foo\_b'
    __assert_array COMPREPLY foo_bar

    COMPREPLY=('$HOME' '$HOST')
    __bu_autocomplete_filter_prefix '"\$HOM'
    __assert_array COMPREPLY '$HOME'

    # Inside single quotes a backslash is itself, and awk must not read \t
    COMPREPLY=('a\tb' $'a')
    __bu_autocomplete_filter_prefix "'a\\t"
    __assert_array COMPREPLY 'a\tb'
}

function test_filter_prefix_dequotes_closed_and_inner_quotes { #@test
    local word
    for word in '"foo_bar"' "'foo_bar'" 'foo"_b' "foo'_b'ar" '"foo"_b' 'foo_b\'
    do
        COMPREPLY=(foo_bar foo_qux)
        __bu_autocomplete_filter_prefix "$word"
        __assert_array COMPREPLY foo_bar
    done

    # The other kind of quote is an ordinary character inside quotes
    COMPREPLY=("it's" its)
    __bu_autocomplete_filter_prefix "\"it's\""
    __assert_array COMPREPLY "it's"

    # Only quotes: an empty prefix
    COMPREPLY=(a b)
    __bu_autocomplete_filter_prefix '""'
    __assert_array COMPREPLY a b
}

function test_filter_prefix_dequotes_escaped_backslash { #@test
    local word
    for word in 'DOM\\al' '"DOM\\al' "'DOM\\al'"
    do
        COMPREPLY=('DOM\alice' 'DOM\bob' DOMalice)
        __bu_autocomplete_filter_prefix "$word"
        __assert_array COMPREPLY 'DOM\alice'
    done
}

function test_filter_prefix_compares_as_strings { #@test
    COMPREPLY=(10 1e1 010 10.0)
    __bu_autocomplete_filter_prefix 10
    __assert_array COMPREPLY 10 10.0
}

function test_filter_prefix_non_ascii { #@test
    # \xff is not valid UTF-8, which BSD awk rejects in a UTF-8 locale
    COMPREPLY=(été étage $'ét\xff' autre)
    BU_COMPREPLY_METADATA=(saison)
    __bu_autocomplete_filter_prefix ét
    __assert_array COMPREPLY été étage $'ét\xff'
    __assert_array BU_COMPREPLY_METADATA saison
}

function test_filter_prefix_nothing_matches { #@test
    COMPREPLY=(--flag a b)
    BU_COMPREPLY_METADATA=(flag)
    __bu_autocomplete_filter_prefix zz
    __assert_array COMPREPLY
    __assert_array BU_COMPREPLY_METADATA

    __bu_autocomplete_filter_prefix ""
    __assert_array COMPREPLY
}

function test_filter_prefix_keeps_lone_empty_metadata { #@test
    COMPREPLY=(dir/)
    BU_COMPREPLY_METADATA=("")
    __bu_autocomplete_filter_prefix d
    __assert_array COMPREPLY dir/
    __assert_array BU_COMPREPLY_METADATA ""
}

# Files offered next to documented options: once the prefix leaves only files,
# they must not each be described with stat and file, which takes seconds
function test_filter_prefix_files_after_options_get_no_file_hints { #@test
    local script=$BATS_TEST_TMPDIR/files_cmd.sh
    touch "$BATS_TEST_TMPDIR"/f1 "$BATS_TEST_TMPDIR"/f2
    cat >"$script" <<'SCRIPT'
list_files() { BU_RET=("${BASH_SOURCE[0]%/*}"/f?); }
while (($#)); do
    bu_parse_multiselect $# "$1" --ret list_files ret--
    case "$1" in
    --flag)# _FLAG
        # A documented flag
        ;;
    *) ;;
    esac
    shift "$shift_by"
done
bu_autocomplete --no-pop
SCRIPT
    complete -F __bu_autocomplete_completion_func_script "$script"
    bu_autocomplete_get_autocompletions "$script" "$BATS_TEST_TMPDIR"/f
    __assert_array COMPREPLY "$BATS_TEST_TMPDIR"/f1 "$BATS_TEST_TMPDIR"/f2
    __assert_array BU_COMPREPLY_METADATA ""
}

function test_filter_prefix_10000_candidates_under_500ms { #@test
    local -a candidates=()
    local TIMEFORMAT=%R
    local elapsed best=999999
    mapfile -t candidates < <(seq -f 'repo:target%g' 1 10000)
    # Best of a few runs: the suite runs many tests in parallel
    for _ in 1 2 3 4 5
    do
        COMPREPLY=(--flag "${candidates[@]}")
        BU_COMPREPLY_METADATA=(flag)
        { time __bu_autocomplete_filter_prefix repo: ; } 2>"$BATS_TEST_TMPDIR"/time
        elapsed=$(<"$BATS_TEST_TMPDIR"/time)
        elapsed=$((10#${elapsed//[!0-9]/}))
        ((elapsed < best)) && best=$elapsed
    done
    assert_equal "${#COMPREPLY[@]}" 10000
    assert_equal "${COMPREPLY[9999]}" repo:target10000
    echo "best: $best ms"
    assert [ "$best" -lt 500 ]
}
