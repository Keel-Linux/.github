#!/usr/bin/env bats
# keel-commission --journey (decision 0109): the stage "operator journey"
# after the checks of a pass, against the fake PVE host of commission.bash.
# The guest's keel is a fake that turns the overlays of the spec into
# units and the answer of the WAF probe; the test relay is a directory.

# The stand-ins are written in single quotes on purpose: they expand when
# they run.
# shellcheck disable=SC2016

bats_require_minimum_version 1.5.0

load commission

WAF='http://127.0.0.1/keel-health?keel-waf-probe=%3Cscript%3Ealert(1)%3C%2Fscript%3E'
KJ="$BATS_TEST_DIRNAME/../bin/keel-journey"
KR="$BATS_TEST_DIRNAME/../bin/keel-commission-relay"
NODE_PY="$BATS_TEST_DIRNAME/../lib/commission/journey_node.py"

# journey_setup: the contract, a good machine, its spec, the fakes of the
# node (keel, timeout, dpkg, apt-get) and of the relay, and a journey.
journey_setup() {
    small_contract
    sed -i 's/^  - {secret: root, kind: shadow, user: root}/  - {secret: root, kind: command, run: '"'"'test -n "$SECRET"'"'"'}/; s/^  - {secret: db, kind: mysql, user: admin}/  - {secret: db, kind: command, run: '"'"'test -n "$SECRET"'"'"'}/' "$TMP/c.yaml"
    good_machine
    RELAYROOT="$TMP/relay"
    export RELAYROOT WAF
    mkdir -p "$GUEST/etc/keel/secrets" "$RELAYROOT"
    printf 'version: 1\nappliance:\n  name: demo\ninstallation:\n  mode: simple\noverlays:\n  nginx: enabled\n  coraza: enabled  # the WAF\n  anubis: enabled\nsecrets: {}\n' > "$GUEST/etc/keel/instance.yaml"
    printf 'nginx\nanubis@keel.service\n' > "$STATE/active"
    printf 'https://127.0.0.1/ 200\n%s 403\n' "$WAF" > "$STATE/urls"
    cat > "$GBIN/keel" <<'EOF'
#!/bin/bash
spec="$GUEST/etc/keel/instance.yaml"
printf 'keel %s\n' "$*" >> "$STATE/keel-calls"
case "$*" in
    diff)
        if [ -e "$STATE/drift" ]; then
            printf 'overlays.anubis: drift (enabled, the unit fails)\ndiff: 1 drift; drift\n'
            exit 1
        fi
        printf 'overlays.nginx: same (enabled)\ndiff: 22 same, 0 drift, 0 unknown; no drift\n' ;;
    "spec apply --system")
        if [ -e "$STATE/apply-refuses" ]; then
            echo "secrets.root_password: /etc/keel/secrets/root_password: secret file not found"
            exit 3
        fi
        grep -v -x -e anubis@keel.service -e crowdsec.service "$STATE/active" > "$STATE/active.new"
        grep -q '^  anubis: enabled' "$spec" && echo anubis@keel.service >> "$STATE/active.new"
        mv "$STATE/active.new" "$STATE/active"
        code=404
        grep -q '^  coraza: enabled' "$spec" && code=403
        printf 'https://127.0.0.1/ 200\n%s %s\n' "$WAF" "$code" > "$STATE/urls"
        echo "4 changes, 0 failed" ;;
    "spec complete")
        if [ -e "$STATE/complete-works" ]; then
            printf 'appliance:\n  name: demo\noverlays:\n  coraza: enabled\n  anubis: enabled\n' >> "$spec"
            exit 0
        fi
        echo "keel: unknown command complete"
        exit 2 ;;
    "mail --help") [ -e "$STATE/keel-mail" ] ;;
    *) cat "$STATE/keel.$KC_FAKE_VMID" 2>/dev/null ;;
esac
EOF
    # timeout: a TCP probe reaches the port when $STATE/reach-PORT is there
    cat > "$GBIN/timeout" <<'EOF'
#!/bin/bash
shift
case "$*" in
    *"/dev/tcp/"*) a="$*"; [ -e "$STATE/reach-${a##*/}" ]; exit ;;
esac
exec "$@"
EOF
    cat > "$GBIN/dpkg-deb" <<'EOF'
#!/bin/bash
sed -n 's/^Package: //p' "$2"
EOF
    cat > "$GBIN/dpkg" <<'EOF'
#!/bin/bash
grep -qx "$2" "$STATE/installed" 2>/dev/null
EOF
    cat > "$GBIN/dpkg-query" <<'EOF'
#!/bin/bash
printf '%s=9.9 ' "${*: -1}"
EOF
    cat > "$GBIN/apt-get" <<'EOF'
#!/bin/bash
printf 'apt-get %s\n' "$*" >> "$STATE/apt"
[ ! -e "$STATE/apt-fails" ] || { echo "E: broken"; exit 100; }
echo "Setting up keel (9.9) ..."
EOF
    chmod +x "$GBIN"/*
    # the relay host: its maildir is under $RELAYROOT
    cat > "$FAKES/relay" <<'EOF'
#!/bin/bash
printf 'relay\n' >> "$LOG"
sed "s#/var/lib/journey-relay#$RELAYROOT/var/lib/journey-relay#g" | bash -s
EOF
    chmod +x "$FAKES/relay"
    J="$TMP/app/tests"
    mkdir -p "$J/journey.d"
    # the reset of the application: the mail goes to the relay with what
    # the case wants (another recipient, a rewritten To:, another sender)
    cat > "$J/journey.d/reset.sh" <<'EOF'
#!/bin/bash
to="$JOURNEY_MAIL_TO"
[ ! -e "$STATE/reset-other" ] || to=other@journey.test
printf 'pass\tform\tthe form answered 200\nrecipient\t%s\n' "$to"
[ ! -e "$STATE/no-delivery" ] || exit 0
header=$to
[ ! -e "$STATE/rewrite" ] || header=sender@relay.test
rp=sender@relay.test
[ ! -e "$STATE/other-sender" ] || rp=wordpress@node.example
d="$RELAYROOT/var/lib/journey-relay/Maildir/new"
mkdir -p "$d"
if [ -e "$STATE/body-only" ]; then
    printf 'Return-Path: <%s>\nX-Original-To: someone@journey.test\nTo: %s\n\nX-Original-To: %s\n' "$rp" "$to" "$to" > "$d/$RANDOM.$$"
    exit 0
fi
printf 'Return-Path: <%s>\nX-Original-To: %s\nTo: %s\n\nbody\nTo: %s\n' "$rp" "$to" "$header" "$to" > "$d/$RANDOM.$$"
EOF
    cat > "$J/journey.d/check.sh" <<'EOF'
#!/bin/bash
printf '%s' "$JOURNEY_SECRET" > "$STATE/check-secret"
pwd > "$STATE/check-dir"
printf 'pass\tsave\tthe post is saved\n'
[ ! -e "$STATE/check-fails" ] || printf 'fail\tdelete\t403\tmore\n'
[ ! -e "$STATE/check-badname" ] || printf 'pass\tx y\todd\n'
[ ! -e "$STATE/check-leaks" ] || printf 'fail\tleak\tthe secret is %s, \033[31mred\n' "$JOURNEY_SECRET"
EOF
    cat > "$J/journey.yaml" <<'EOF'
application: demo
secret: db
overlays: [coraza, anubis]
mail: {reset: bash journey.d/reset.sh, timeout: 30}
checks:
  - {name: editor, covers: [editor], run: bash journey.d/check.sh, output: lines}
EOF
    export KC_RELAY="$FAKES/relay" KC_RELAY_WAIT=1
}

relay_file() {
    printf 'host=2001:db8::25\nuser=sender\npassword=RelayPass123\nsender=sender@relay.test\ndomain=journey.test\n' > "$TMP/relay.conf"
    chmod 600 "$TMP/relay.conf"
}

# has STATUS NAME DETAIL: the record has the line journey.NAME, its
# detail starting with DETAIL
has() {
    grep -qF -- "$1"$'\t'"journey.$2"$'\t'"$3" "$OUT/lxc-preseed/record.tsv" || { echo "missing: $*"; return 1; }
}

run_journey() {
    run_pass lxc-preseed --journey "$J/journey.yaml" "$@"
    echo "$output"
}

# ---- the format ----------------------------------------------------------

@test "keel-journey: a valid journey, the usage, the help and the script" {
    journey_setup
    run "$KJ" --check "$J/journey.yaml"
    [ "$status" -eq 0 ]
    [[ "$output" == *"is a valid operator journey"* ]]
    run "$KJ"
    [ "$status" -eq 2 ]
    [[ "$output" == *"usage: keel-journey"* ]]
    run "$KJ" --help
    [ "$status" -eq 0 ]
    [[ "$output" == *"on_status"* ]]
    run "$KJ" --script "$J/journey.yaml"
    [ "$status" -eq 0 ]
    [[ "$output" == *"the journey checks of demo (decision 0109)"* ]]
    [[ "$output" == *"journey.d/check.sh"* ]]
    run python3 -I "$BATS_TEST_DIRNAME/../lib/commission/journey.py" tsv "$J/journey.yaml"
    [[ "$output" == *$'overlay\tcoraza\t-\t'"$WAF"$'\t403\t-'* ]]
    [[ "$output" == *$'overlay\tanubis\tanubis@keel.service\t-\t-\t-'* ]]
    [[ "$output" == *$'mail\t30\tbash journey.d/reset.sh'* ]]
    [[ "$output" == *$'secret\tdb'* ]]
}

@test "keel-journey: every rule says what is wrong" {
    journey_setup
    cat > "$J/bad.yaml" <<'EOF'
application: Bad
secret: "no way"
instance: [1]
extra: 1
overlays:
  - 5
  - {name: Bad}
  - {name: syncthing}
  - {name: anubis, unit: "a b", url: "ftp://x", on_status: 99, off_status: 1, more: 1}
  - {name: anubis, unit: x.service, on_status: 403}
  - {name: w, url: "http://127.0.0.1/", on_status: 403, off_status: true}
mail: {reset: "bash journey.d/none.sh", timeout: 0, x: 1}
checks:
  - {name: c, covers: [Not A Name], run: "bash journey.d/none.sh"}
  - {name: d, covers: x, run: ""}
EOF
    run "$KJ" --check "$J/bad.yaml"
    [ "$status" -eq 2 ]
    for want in "unknown key: extra" "application: is required" "secret: must be the name" \
        "instance: must be a mapping" "overlays[0]: is not a name or a mapping" \
        "overlays[1].name: must match" "syncthing has no default probe" "overlays[3]: unknown key: more" \
        "overlays[3].unit: must be a unit name" "overlays[3].url: must be an http" \
        "overlays[3].on_status: must be the HTTP status" "overlays[3].off_status: must be an HTTP status" \
        "overlays[4].name: anubis is used twice" "overlays[4].on_status: only with url" \
        "overlays[5].off_status" "mail: unknown key: x" "mail.reset: journey.d/none.sh is not in the repository" \
        "mail.timeout: must be a number" "checks[0].covers: unknown item Not A Name" \
        "checks[0].run: journey.d/none.sh is not in the repository" "checks[1].covers: must be a list of names" \
        "checks[1].run: must be a command on one line"; do
        [[ "$output" == *"$want"* ]] || { echo "missing: $want"; return 1; }
    done
    printf 'application: x\noverlays: 1\nchecks: 1\nmail: 1\n' > "$J/bad.yaml"
    run "$KJ" --check "$J/bad.yaml"
    [[ "$output" == *"overlays: must be a list"* ]]
    [[ "$output" == *"checks: must be a list"* ]]
    [[ "$output" == *"mail: must be a mapping with reset"* ]]
    printf 'application: x\nmail: {reset: "a\\tb"}\n' > "$J/bad.yaml"
    run "$KJ" --check "$J/bad.yaml"
    [[ "$output" == *"mail.reset: must be a command on one line"* ]]
    printf 'application: x\n' > "$J/bad.yaml"
    run "$KJ" --check "$J/bad.yaml"
    [[ "$output" == *"the journey has no overlay, no mail and no check"* ]]
    run "$KJ" --check "$J/none.yaml"
    [ "$status" -eq 2 ]
    [[ "$output" == *"cannot read"* ]]
    run python3 -I "$BATS_TEST_DIRNAME/../lib/commission/journey.py" magic "$J/journey.yaml"
    [ "$status" -eq 2 ]
}

@test "journey_node.py: the spec, one word of an overlay, and the mail section" {
    f="$TMP/i.yaml"
    printf 'version: 1\noverlays:\n  coraza: enabled  # the WAF\n  anubis: disabled\nmail:\n  relay: skip\nsecrets: {}\n' > "$f"
    chmod 640 "$f"
    run python3 -I "$NODE_PY" spec "$f"
    [ "$status" -eq 1 ]
    [ "$output" = "the spec has no appliance section" ]
    run python3 -I "$NODE_PY" overlay "$f" coraza disabled
    [ "$output" = ok ]
    grep -qx '  coraza: disabled  # the WAF' "$f"
    [ "$(stat -c %a "$f")" = 640 ]
    run python3 -I "$NODE_PY" overlay "$f" crowdsec disabled
    [ "$status" -eq 1 ]
    [[ "$output" == *"has no line crowdsec"* ]]
    run python3 -I "$NODE_PY" mail "$f" 2001:db8::25 465 sender sender@relay.test
    [ "$output" = ok ]
    [ "$(grep -c '^mail:' "$f")" = 1 ]
    grep -qx "    host: '2001:db8::25'" "$f"
    grep -qx '    port: 465' "$f"
    grep -qx '    password: {file: /etc/keel/secrets/mail_relay_password}' "$f"
    grep -qx 'secrets: {}' "$f"
    printf 'version: 1' > "$f"
    run python3 -I "$NODE_PY" mail "$f" h 587 u s@x
    [ "$(head -n 2 "$f")" = $'version: 1\nmail:' ]
    run python3 -I "$NODE_PY" overlay "$f" coraza enabled
    [ "$output" = "the spec has no overlays section in block style" ]
    # a nested key of the same name is not the overlay; a key with a
    # hyphen, a quoted key and a comment after the mail section stay
    printf 'overlays:\n  nginx: enabled\n  sub:\n    coraza: enabled\nmail: {relay: skip}\n# a comment\nkeel-extra:\n  a: 1\n"quoted-key": 1\n' > "$f"
    run python3 -I "$NODE_PY" overlay "$f" coraza disabled
    [[ "$output" == *"has no line coraza"* ]]
    run python3 -I "$NODE_PY" mail "$f" h 587 u s@x
    [ "$(grep -c '^mail' "$f")" = 1 ]
    grep -qx '# a comment' "$f"
    grep -qx '  a: 1' "$f"
    grep -qx '"quoted-key": 1' "$f"
    [ -z "$(ls -A "$TMP" | grep '^\.journey\.')" ]
    run python3 -I "$NODE_PY" spec "$TMP/none.yaml"
    [[ "$output" == *"cannot edit"* ]]
    run python3 -I "$NODE_PY" overlay "$f" coraza on
    [ "$status" -eq 2 ]
}

# ---- the stage ------------------------------------------------------------

@test "journey: a node that does all, from overlays to mail and checks, passes" {
    journey_setup
    relay_file
    touch "$STATE/keel-mail" "$STATE/reach-587" "$STATE/reach-465"
    run_journey --relay "$TMP/relay.conf"
    [ "$status" -eq 0 ]
    for want in "pass  journey.diff.firstboot" "pass  journey.spec.complete" \
        "pass  journey.overlay.coraza.off.apply" "pass  journey.diff.overlay.coraza.off" \
        "pass  journey.overlay.coraza.off.probe" "pass  journey.overlay.coraza.on.probe" \
        "pass  journey.overlay.anubis.off.probe" "pass  journey.overlay.anubis.on.probe" \
        "pass  journey.mail.587.reach" "pass  journey.mail.587.apply" "pass  journey.mail.587.reset.form" \
        "pass  journey.mail.587.recipient" "pass  journey.mail.587.delivered" "pass  journey.mail.587.rcpt" \
        "pass  journey.mail.587.sender" "pass  journey.mail.465.sender" \
        "pass  journey.editor.save" "pass  journey.editor " "pass  journey.diff.final" \
        "pass  journey.system.running"; do
        [[ "$output" == *"$want"* ]] || { echo "missing: $want"; return 1; }
    done
    # the spec ends as it began, each word changed back, and the mail
    # section of the last port
    grep -qx '  coraza: enabled  # the WAF' "$GUEST/etc/keel/instance.yaml"
    grep -qx '    port: 465' "$GUEST/etc/keel/instance.yaml"
    # the password: in a file of root only, in no record and no output
    [ "$(cat "$GUEST/etc/keel/secrets/mail_relay_password")" = RelayPass123 ]
    [ "$(stat -c %a "$GUEST/etc/keel/secrets/mail_relay_password")" = 600 ]
    [ -z "$(grep -r RelayPass123 "$OUT")" ]
    [[ "$output" != *RelayPass123* ]]
    # the checks get the secret of the journey and run from the copy of tests/
    [ -s "$STATE/check-secret" ]
    grep -q '/var/lib/keel-commission/journey/tests$' "$STATE/check-dir"
    [ -z "$(grep -r "$(cat "$STATE/check-secret")" "$OUT")" ]
    grep -qx $'journey\t'"$(sha256sum < "$J/journey.yaml" | cut -d' ' -f1)" "$OUT/lxc-preseed/meta"
    grep -qx $'result\tpass' "$OUT/lxc-preseed/meta"
}

@test "journey: the defects of 2026-12-16 are named fails" {
    journey_setup
    relay_file
    touch "$STATE/drift" "$STATE/check-fails" "$STATE/check-badname" "$STATE/check-leaks"
    printf 'version: 1\ninstallation:\n  mode: simple\n' > "$GUEST/etc/keel/instance.yaml"
    run_journey --relay "$TMP/relay.conf"
    [ "$status" -eq 1 ]
    has fail diff.firstboot "keel diff exit 1: diff: 1 drift; drift overlays.anubis: drift"
    has fail spec.complete "the spec has no appliance and no overlays section"
    has fail spec.completed "keel spec complete exit 2: keel: unknown command complete"
    has fail overlay.coraza "not tested: the spec has no overlays section"
    has fail overlay.anubis "not tested"
    has fail mail.spec "the keel of this node has no mail section"
    has fail editor.delete "403 more"
    has pass bad-name "odd"
    has fail diff.final "keel diff exit 1"
    has fail editor.leak "the secret is (a secret),  [31mred"
    [ -z "$(grep -r "$(cat "$STATE/check-secret")" "$OUT")" ]
    [[ "$output" != *"$(cat "$STATE/check-secret")"* ]]
    [[ "$output" != *"journey.overlay.coraza.off"* ]]
}

@test "journey: keel spec complete completes the spec, and an apply that refuses" {
    journey_setup
    touch "$STATE/complete-works" "$STATE/apply-refuses"
    printf 'version: 1\n' > "$GUEST/etc/keel/instance.yaml"
    sed -i '/^mail:/d' "$J/journey.yaml"
    run_journey
    [ "$status" -eq 1 ]
    [[ "$output" == *"pass  journey.spec.completed"* ]]
    [[ "$output" == *"fail  journey.overlay.coraza.off.apply"*"keel spec apply --system exit 3: secrets.root_password"* ]]
    [ "$(grep -c 'journey.apply.secret-files' "$OUT/lxc-preseed/record.tsv")" = 1 ]
    # the apply did nothing: the WAF stays on, so off fails and on passes
    [[ "$output" == *"fail  journey.overlay.coraza.off.probe"*"the overlay is not off: $WAF 403"* ]]
    [[ "$output" == *"pass  journey.overlay.coraza.on.probe"* ]]
    [[ "$output" == *"fail  journey.overlay.anubis.off.probe"*"the overlay is not off: anubis@keel.service active"* ]]
}

@test "journey: the mail relay, its port closed, a recipient changed, another sender, nothing delivered" {
    journey_setup
    relay_file
    touch "$STATE/keel-mail" "$STATE/reach-587" "$STATE/rewrite" "$STATE/other-sender"
    sed -i '/^overlays:/d; /^checks:/,$d' "$J/journey.yaml"
    run_journey --relay "$TMP/relay.conf"
    [ "$status" -eq 1 ]
    [[ "$output" == *"fail  journey.mail.587.rcpt"*"the recipient changed: To: sender@relay.test"* ]]
    [[ "$output" == *"fail  journey.mail.587.sender"*"the envelope sender is 'wordpress@node.example', not sender@relay.test"* ]]
    [[ "$output" == *"fail  journey.mail.465.reach"*"the node does not reach 2001:db8::25 port 465"* ]]
    rm -f "$STATE/exists" "$STATE/rewrite" "$STATE/other-sender"
    touch "$STATE/reset-other" "$STATE/body-only" "$STATE/reach-465"
    run_journey --relay "$TMP/relay.conf"
    [[ "$output" == *"fail  journey.mail.587.recipient"*"the application used 'other@journey.test', the journey gave journey-9001-587-"* ]]
    [[ "$output" == *"fail  journey.mail.587.delivered"*"the relay holds no mail to journey-9001-587-"* ]]
    # a spec that cannot take the mail section, and an apply that refuses it
    rm -f "$STATE/exists"
    mv "$GUEST/etc/keel/instance.yaml" "$TMP/spec.saved"
    run_journey --relay "$TMP/relay.conf"
    [[ "$output" == *"fail  journey.mail.587.spec"*"cannot edit"* ]]
    rm -f "$STATE/exists"
    mv "$TMP/spec.saved" "$GUEST/etc/keel/instance.yaml"
    touch "$STATE/apply-refuses"
    run_journey --relay "$TMP/relay.conf"
    [[ "$output" == *"fail  journey.mail.587.apply"* ]]
    [[ "$output" != *"journey.mail.587.recipient"* ]]
}

@test "journey: the mail of a journey with no --relay is not tested, a fail" {
    journey_setup
    sed -i '/^overlays:/d; /^checks:/,$d' "$J/journey.yaml"
    run_journey
    [ "$status" -eq 1 ]
    [[ "$output" == *"fail  journey.mail.relay"*"not tested: no --relay names a test relay"* ]]
}

@test "journey: --upgrade installs the packages of the set that the node has" {
    journey_setup
    mkdir "$TMP/debs"
    # a + in a name is no pattern
    printf 'Package: keel\n' > "$TMP/debs/keel_9.9+keel1_all.deb"
    printf 'Package: other\n' > "$TMP/debs/other_1_all.deb"
    (cd "$TMP/debs" && sha256sum ./*.deb > SHA256SUMS)
    printf 'keel\n' > "$STATE/installed"
    sed -i '/^mail:/d' "$J/journey.yaml"
    run_journey --upgrade "$TMP/debs"
    [ "$status" -eq 0 ]
    [[ "$output" == *"pass  journey.upgrade.install"*"keel=9.9"* ]]
    grep -q 'install ./keel_9.9+keel1_all.deb$' "$STATE/apt"
    rm -f "$STATE/exists"
    touch "$STATE/apt-fails"
    run_journey --upgrade "$TMP/debs"
    [[ "$output" == *"fail  journey.upgrade.install"*"exit 100:"* ]]
    rm -f "$STATE/exists" "$STATE/installed"
    run_journey --upgrade "$TMP/debs"
    [[ "$output" == *"fail  journey.upgrade.install"*"exit 4: no package of the set is installed on the node"* ]]
    # a package whose bytes changed in the node
    rm -f "$STATE/exists"
    printf 'keel\n' > "$STATE/installed"
    cat > "$GBIN/sha256sum" <<'EOF'
#!/bin/bash
echo "keel_9.9+keel1_all.deb: FAILED"
exit 1
EOF
    chmod +x "$GBIN/sha256sum"
    run_journey --upgrade "$TMP/debs"
    [[ "$output" == *"fail  journey.upgrade.install"*"exit 3: keel_9.9+keel1_all.deb: FAILED"* ]]
}

@test "journey: the copy into the node fails, and a container whose first boot did not end has the journey" {
    journey_setup
    cat > "$GBIN/base64" <<'EOF'
#!/bin/bash
exit 1
EOF
    chmod +x "$GBIN/base64"
    run_journey
    [ "$status" -eq 1 ]
    [[ "$output" == *"fail  journey.copy"* ]]
    [[ "$output" != *"journey.diff"* ]]
    rm -f "$STATE/exists" "$GBIN/base64"
    rm "$STATE/boot-done" "$GUEST/etc/default/inithooks"
    run_journey
    [[ "$output" == *"fail  firstboot.finished"* ]]
    [[ "$output" == *"pass  journey.diff.firstboot"* ]]
}

@test "journey: the instance of the journey is the description of the preseed" {
    journey_setup
    printf 'instance:\n  version: 1\n  installation: {mode: simple}\n  secrets: {root_password: secret:root}\n' >> "$J/journey.yaml"
    run_journey --keep
    f="$GUEST/9001/rootfs/etc/keel/instance.yaml"
    grep -q 'mode: simple' "$f"
    [ -z "$(grep appliance "$f")" ]
    grep -q 'file: /etc/keel/secrets/root_password' "$f"
}

@test "journey: the options are checked before any machine" {
    journey_setup
    cp -R "$J/journey.yaml" "$J/journey.d" "$TMP/app/"
    run_pass lxc-preseed --journey "$TMP/app/journey.yaml"
    [ "$status" -eq 2 ]
    [[ "$output" == *"must be in the tests/ directory"* ]]
    run_pass lxc-preseed --relay "$TMP/x"
    [ "$status" -eq 2 ]
    [[ "$output" == *"--upgrade and --relay need --journey"* ]]
    run "$KC" --contract "$TMP/c.yaml" --iso local:iso/k.iso --vmid 9001 --pass vm-iso \
        --site br2 --out "$OUT" --journey "$J/journey.yaml"
    [ "$status" -eq 2 ]
    [[ "$output" == *"--journey is not for the pass vm-iso"* ]]
    printf 'application: x\n' > "$TMP/bad.yaml"
    run_pass lxc-preseed --journey "$TMP/bad.yaml"
    [ "$status" -eq 2 ]
    [[ "$output" == *"the journey has no overlay"* ]]
    sed -i 's/^secret: db/secret: nope/' "$J/journey.yaml"
    run_journey
    [ "$status" -eq 2 ]
    [[ "$output" == *"names the secret nope, which the contract does not declare"* ]]
    sed -i 's/^secret: nope/secret: db/' "$J/journey.yaml"
    mkdir "$TMP/debs"
    run_journey --upgrade "$TMP/debs"
    [[ "$output" == *"is no directory with a SHA256SUMS"* ]]
    printf 'x\n' > "$TMP/debs/SHA256SUMS"
    run_journey --upgrade "$TMP/debs"
    [[ "$output" == *"has no .deb file"* ]]
    printf 'Package: keel\n' > "$TMP/debs/keel.deb"
    printf '%064d  keel.deb\n' 0 > "$TMP/debs/SHA256SUMS"
    run_journey --upgrade "$TMP/debs"
    [[ "$output" == *"do not match its SHA256SUMS"* ]]
    (cd "$TMP/debs" && sha256sum keel.deb > SHA256SUMS)
    printf 'Package: extra\n' > "$TMP/debs/extra.deb"
    run_journey --upgrade "$TMP/debs"
    [ "$status" -eq 2 ]
    [[ "$output" == *"extra.deb of '$TMP/debs' has no line in its SHA256SUMS"* ]]
    relay_file
    KC_RELAY_WAIT=x run_journey --relay "$TMP/relay.conf"
    [ "$status" -eq 2 ]
    [[ "$output" == *"KC_RELAY_WAIT 'x' is not a number of seconds"* ]]
    unset KC_RELAY
    run_journey --relay "$TMP/relay.conf"
    [ "$status" -eq 2 ]
    [[ "$output" == *"KC_RELAY is not set"* ]]
    export KC_RELAY="$FAKES/relay"
    run_journey --relay "$TMP/none"
    [[ "$output" == *"is no file with a value"* ]]
    chmod 644 "$TMP/relay.conf"
    run_journey --relay "$TMP/relay.conf"
    [[ "$output" == *"may be read by others"* ]]
    chmod 600 "$TMP/relay.conf"
    sed -i 's/^sender=.*/sender=no address/' "$TMP/relay.conf"
    run_journey --relay "$TMP/relay.conf"
    [ "$status" -eq 2 ]
    [[ "$output" == *"the relay file has no usable sender= line"* ]]
}

# ---- the nodes of a cloud pass ---------------------------------------------

@test "journey: a cloud pass runs the journey on its first node only, never on a VM" {
    load_libs() {
        KC_LIB="$BATS_TEST_DIRNAME/../lib/commission"
        # shellcheck source=lib/commission/checks.sh
        . "$KC_LIB/checks.sh"
        # shellcheck source=lib/commission/nodes.sh
        . "$KC_LIB/nodes.sh"
    }
    load_libs
    KC_RECORD="$TMP/record.tsv"
    journey_run() { echo "journey on $KC_NODE"; }
    KC_KIND=lxc KC_NODE=one KC_JOURNEY=j
    run node_journey
    [ "$output" = "journey on one" ]
    KC_KIND=vm
    run node_journey
    grep -qx $'fail\tjourney.vm\tthe first node is a VM: the journey is not for a VM' "$KC_RECORD"
    KC_JOURNEY=""
    : > "$KC_RECORD"
    run node_journey
    [ ! -s "$KC_RECORD" ]
}

# ---- the test relay ----------------------------------------------------------

@test "keel-commission-relay: the relay file, mode 600, and the self test" {
    printf '#!/bin/bash\ncat > "$TMP/relay-script"\nprintf "host\\t2001:db8::25\\npass\\tselftest.587.allowed\\t250\\n"\n[ ! -e "$TMP/relay-fails" ] || printf "fail\\tselftest.465.no-login\\t250\\n"\n[ ! -e "$TMP/relay-broken" ]\n' > "$TMP/relay-host"
    chmod +x "$TMP/relay-host"
    export KC_RELAY="$TMP/relay-host"
    run "$KR" --out "$TMP/r.conf"
    [ "$status" -eq 0 ]
    [[ "$output" == *"pass	selftest.587.allowed"* ]]
    [ "$(stat -c %a "$TMP/r.conf")" = 600 ]
    grep -qx 'host=2001:db8::25' "$TMP/r.conf"
    grep -qx 'domain=journey.test' "$TMP/r.conf"
    pw=$(sed -n 's/^password=//p' "$TMP/r.conf")
    [[ $pw =~ ^[A-Za-z0-9]{24}$ ]]
    [[ "$output" != *"$pw"* ]]
    # the password goes to the relay only in the script on stdin
    grep -q "^RELAY_PASSWORD=$pw\$" "$TMP/relay-script"
    grep -q 'reject_sender_login_mismatch' "$TMP/relay-script"
    touch "$TMP/relay-fails"
    run "$KR" --out "$TMP/r.conf" --host relay.example --domain t.test --user u --sender u@t.test
    [ "$status" -eq 1 ]
    grep -qx 'host=relay.example' "$TMP/r.conf"
    touch "$TMP/relay-broken"
    run "$KR" --out "$TMP/r.conf"
    [ "$status" -eq 3 ]
    [[ "$output" == *"the setup of the relay failed"* ]]
}

@test "keel-commission-relay: the usage and the values are checked" {
    run "$KR"
    [ "$status" -eq 2 ]
    [[ "$output" == *"usage: keel-commission-relay"* ]]
    run "$KR" --magic
    [ "$status" -eq 2 ]
    for bad in "--domain a_b" "--user a;b" "--sender nobody" "--host a;b"; do
        # shellcheck disable=SC2086
        run "$KR" --out "$TMP/r.conf" $bad
        [ "$status" -eq 2 ] || { echo "accepted: $bad"; return 1; }
    done
    unset KC_RELAY
    run "$KR" --out "$TMP/r.conf"
    [[ "$output" == *"KC_RELAY is not set"* ]]
    printf '#!/bin/bash\ncat > /dev/null\necho pass\n' > "$TMP/relay-host"
    chmod +x "$TMP/relay-host"
    KC_RELAY="$TMP/relay-host" run "$KR" --out "$TMP/r.conf"
    [ "$status" -eq 3 ]
    [[ "$output" == *"the relay named no address"* ]]
    KC_RELAY="$TMP/relay-host" run "$KR" --out "$TMP/no/dir/r.conf" --host h
    [ "$status" -eq 3 ]
    [[ "$output" == *"cannot write"* ]]
}
