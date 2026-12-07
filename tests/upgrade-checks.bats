#!/usr/bin/env bats
# keel-upgrade-checks (decisions 0090 and 0102): the file of upgrade checks
# of an application, tests/upgrade-checks.yaml. --check says if the file is
# valid. --script prints the bash script that runs the checks inside one
# node.

bats_require_minimum_version 1.5.0

setup() {
    KU="$BATS_TEST_DIRNAME/../bin/keel-upgrade-checks"
    TMP="$(mktemp -d)"
    mkdir -p "$TMP/tests/upgrade-checks.d"
    printf '#!/bin/bash\nprintf "pass\\tpage\\t200\\n"\n' > "$TMP/tests/upgrade-checks.d/web.sh"
    cat > "$TMP/tests/upgrade-checks.yaml" <<'EOF'
application: example
mode: cloud_simple
contract: true
checks:
  - name: site
    covers: [site]
    run: test -d /
  - name: web
    covers: [login, write]
    run: bash upgrade-checks.d/web.sh
    output: lines
    timeout: 60
not_applicable:
  upload: the example stores no files
EOF
    F="$TMP/tests/upgrade-checks.yaml"
}

teardown() {
    rm -rf "$TMP"
}

@test "a valid file is accepted" {
    run "$KU" --check "$F"
    [ "$status" -eq 0 ]
    [[ "$output" == *"is a valid file of upgrade checks"* ]]
}

@test "with no option or a wrong option the usage is printed" {
    run "$KU"
    [ "$status" -eq 2 ]
    [[ "$output" == *"usage:"* ]]
    run "$KU" --magic "$F"
    [ "$status" -eq 2 ]
    [[ "$output" == *"usage:"* ]]
    run "$KU" --check
    [ "$status" -eq 2 ]
}

@test "--help prints the usage and the format" {
    run "$KU" --help
    [ "$status" -eq 0 ]
    [[ "$output" == *"not_applicable"* ]]
}

@test "a file that is not there or not YAML or not a mapping is refused" {
    run "$KU" --check "$TMP/none.yaml"
    [ "$status" -eq 2 ]
    [[ "$output" == *"cannot read"* ]]
    printf 'a: [\n' > "$TMP/bad.yaml"
    run "$KU" --check "$TMP/bad.yaml"
    [ "$status" -eq 2 ]
    [[ "$output" == *"cannot read"* ]]
    printf -- '- 1\n' > "$TMP/list.yaml"
    run "$KU" --check "$TMP/list.yaml"
    [ "$status" -eq 2 ]
    [[ "$output" == *"is not a mapping"* ]]
}

@test "every rule of the file says what is wrong" {
    cat > "$TMP/tests/c.yaml" <<'EOF'
application: Bad_Name
mode: lonely
contract: maybe
extra: 1
checks:
  - not a mapping
  - {name: Bad, covers: [magic], run: "", output: words, timeout: 0}
  - {name: dup, covers: site, run: "true"}
  - {name: dup, covers: [], run: "a\tb"}
  - {name: gone, covers: [upload], run: bash upgrade-checks.d/none.sh, timeout: 99999}
  - {name: x, covers: [write], run: "true", other: 1}
not_applicable:
  upload: ""
  write: the write is not there
  magic: no
EOF
    run "$KU" --check "$TMP/tests/c.yaml"
    [ "$status" -eq 2 ]
    for want in \
        "application: must match" \
        "mode: must be one of" \
        "contract: must be true or false" \
        "unknown key: extra" \
        "checks[0]: is not a mapping" \
        "checks[1].name: must match" \
        "checks[1].covers: unknown item magic" \
        "checks[1].run: must be a command" \
        "checks[1].output: must be exit or lines" \
        "checks[1].timeout: must be a number of seconds from 1 to 3600" \
        "checks[2].covers: must be a list" \
        "checks[3].name: dup is used twice" \
        "checks[3].covers: must name at least one item" \
        "checks[3].run: must be a command" \
        "checks[4].run: upgrade-checks.d/none.sh is not in the repository" \
        "checks[4].timeout: must be a number of seconds from 1 to 3600" \
        "checks[5]: unknown key: other" \
        "not_applicable.upload: must give the reason" \
        "not_applicable.write: write has a check" \
        "not_applicable: unknown item magic" \
        "site: no check and no reason in not_applicable" \
        "login: no check and no reason in not_applicable"; do
        [[ "$output" == *"$want"* ]] || { echo "missing: $want"; return 1; }
    done
}

@test "the required keys and an empty list of checks are refused" {
    printf 'not_applicable: [1]\n' > "$TMP/tests/e.yaml"
    run "$KU" --check "$TMP/tests/e.yaml"
    [ "$status" -eq 2 ]
    [[ "$output" == *"application: is required"* ]]
    [[ "$output" == *"mode: is required"* ]]
    [[ "$output" == *"checks: must be a list with at least one check"* ]]
    [[ "$output" == *"not_applicable: must be a mapping"* ]]
}

@test "the script runs each check and prints one line for each" {
    run "$KU" --script "$F"
    [ "$status" -eq 0 ]
    printf '%s\n' "$output" > "$TMP/run.sh"
    bash -n "$TMP/run.sh"
    run bash -c "cd '$TMP/tests' && bash '$TMP/run.sh'"
    [ "$status" -eq 0 ]
    [[ "$output" == *$'pass\tsite\texit 0'* ]]
    [[ "$output" == *$'pass\tweb.page\t200'* ]]
    [[ "$output" == *$'pass\tweb\texit 0, 1 pass, 0 fail'* ]]
    [[ "$output" == *"summary: 2 pass, 0 fail"* ]]
}

@test "a failed check, a fail line or no pass line makes the script fail" {
    printf '#!/bin/bash\nprintf "fail\\tlogin\\t401\\n"\n' > "$TMP/tests/upgrade-checks.d/bad.sh"
    printf '#!/bin/bash\necho nothing\n' > "$TMP/tests/upgrade-checks.d/quiet.sh"
    cat > "$TMP/tests/f.yaml" <<'EOF'
application: example
mode: simple
checks:
  - {name: site, covers: [site], run: "exit 3"}
  - {name: bad, covers: [login], run: bash upgrade-checks.d/bad.sh, output: lines}
  - {name: quiet, covers: [write], run: bash upgrade-checks.d/quiet.sh, output: lines}
  - {name: slow, covers: [upload], run: sleep 5, timeout: 1}
EOF
    run "$KU" --check "$TMP/tests/f.yaml"
    [ "$status" -eq 0 ]
    run "$KU" --script "$TMP/tests/f.yaml"
    [ "$status" -eq 0 ]
    printf '%s\n' "$output" > "$TMP/run.sh"
    run bash -c "cd '$TMP/tests' && bash '$TMP/run.sh'"
    [ "$status" -eq 1 ]
    [[ "$output" == *$'fail\tsite\texit 3'* ]]
    [[ "$output" == *$'fail\tbad.login\t401'* ]]
    [[ "$output" == *$'fail\tbad\texit 0, 0 pass, 1 fail'* ]]
    [[ "$output" == *$'fail\tquiet\texit 0, 0 pass, 0 fail'* ]]
    [[ "$output" == *$'fail\tslow\texit 124'* ]]
    [[ "$output" == *"summary: 0 pass, 4 fail"* ]]
}

@test "the script of a file that is not valid is not printed" {
    printf 'application: x\n' > "$TMP/tests/g.yaml"
    run "$KU" --script "$TMP/tests/g.yaml"
    [ "$status" -eq 2 ]
    [[ "$output" != *"#!/bin/bash"* ]]
}
