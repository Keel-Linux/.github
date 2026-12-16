# shellcheck shell=bash
# The stage "operator journey" of keel-commission (decision 0109): after
# the checks of a pass, and before the machine goes, the node is used as
# an operator uses it. Each step writes journey.* lines to the record of
# the pass, and a fail line makes the pass fail as any other check.
#
#   a. --upgrade DIR: the .deb files of DIR (with SHA256SUMS) go into the
#      node, and apt installs those of the installed packages (the
#      candidate set of decision 0090)
#   b. keel diff after the first boot
#   c. each overlay of the journey: one word of /etc/keel/instance.yaml
#      changes to disabled, keel spec apply --system, keel diff, the probe
#      says off; then the same to enabled, the probe says on (decision 0106)
#   d. --relay FILE: the mail section of the spec names the test relay on
#      port 587 (STARTTLS) and then 465 (TLS from the start); after the
#      apply, the reset command of the journey makes the application send
#      its own reset mail, and the relay host must hold it, addressed to
#      the recipient the application used, from the allowed sender
#   e. the checks of the journey, as the upgrade checks of 0090
#   f. keel diff, and systemd says running with no failed unit
#
# What the node prints goes to the record only through jrec: a name that
# is not one word gets another name, and a tab or a line break in a detail
# becomes a space. The relay password goes into the node only on the
# standard input of a script, to a file that only root reads.
#
# The quoted strings are scripts of the node or of the relay host: they
# expand there.
# shellcheck disable=SC2016

# where the tests, the packages and the helper go inside the node
KC_JOURNEY_DIR=/var/lib/keel-commission/journey
# the maildir of the catch-all user of the test relay (keel-commission-relay)
KC_RELAY_MAILDIR=/var/lib/journey-relay/Maildir
KC_RELAY_WAIT="${KC_RELAY_WAIT:-300}"

# journey_env: check --journey, --upgrade and --relay before any machine
# is made. Needs the contract (KC_TSV) and the pass (KC_KIND).
journey_env() {
    local name
    if [ -z "${KC_JOURNEY:-}" ]; then
        [ -z "${KC_UPGRADE:-}${KC_RELAY_FILE:-}" ] || die 2 "--upgrade and --relay need --journey"
        return 0
    fi
    [ "$KC_KIND" != vm ] || die 2 "--journey is not for the pass vm-iso"
    KC_JOURNEY_TSV=$(python3 -I "$KC_LIB/journey.py" tsv "$KC_JOURNEY") || exit 2
    name=$(sed -n 's/^secret\t//p' <<< "$KC_JOURNEY_TSV")
    if [ -n "$name" ] && ! grep -qx $'secret\t'"$name" <<< "$KC_TSV"; then
        die 2 "the journey names the secret $name, which the contract does not declare"
    fi
    # the whole directory goes into the node: never one that can hold the
    # relay file or a token
    [ "$(basename "$(dirname "$(readlink -f "$KC_JOURNEY")")")" = tests ] \
        || die 2 "the journey file must be in the tests/ directory of the application"
    if grep -q $'^instance\t' <<< "$KC_JOURNEY_TSV"; then
        # read by pass_preseed and pass_incus
        # shellcheck disable=SC2034
        KC_INSTANCE_FROM="$KC_JOURNEY"
    fi
    [ -z "${KC_UPGRADE:-}" ] || upgrade_env
    [ -z "${KC_RELAY_FILE:-}" ] || relay_env
}

# upgrade_env: DIR has .deb files, and SHA256SUMS has a line for each of
# them that it matches.
upgrade_env() {
    [ -s "$KC_UPGRADE/SHA256SUMS" ] || die 2 "--upgrade '$KC_UPGRADE' is no directory with a SHA256SUMS"
    compgen -G "$KC_UPGRADE/*.deb" > /dev/null || die 2 "--upgrade '$KC_UPGRADE' has no .deb file"
    (cd "$KC_UPGRADE" && sha256sum -c --quiet --ignore-missing SHA256SUMS > /dev/null 2>&1) \
        || die 2 "the .deb files of '$KC_UPGRADE' do not match its SHA256SUMS"
    local f
    for f in "$KC_UPGRADE"/*.deb; do
        awk -v f="${f##*/}" '$2 == f || $2 == "*" f || $2 == "./" f { found = 1 } END { exit !found }' "$KC_UPGRADE/SHA256SUMS" \
            || die 2 "${f##*/} of '$KC_UPGRADE' has no line in its SHA256SUMS"
    done
}

# relay_env: the relay file holds host=, user=, password=, sender= and
# domain= lines, and only its owner may read it, as KC_NTFY_TOKEN_FILE.
# Each value goes into the spec or a command of the node, so each must be
# one word of the characters of its kind. The password is never printed.
relay_env() {
    local key value
    local -A pattern
    pattern[host]='^[0-9A-Za-z.:-]+$' pattern[user]='^[A-Za-z0-9@._+-]+$' pattern[password]='^[^[:space:]]+$'
    pattern[sender]='^[A-Za-z0-9._+-]+@[A-Za-z0-9.-]+$' pattern[domain]='^[a-z0-9.-]+$'
    [ -n "${KC_RELAY:-}" ] || die 2 "KC_RELAY is not set: nothing reaches the test relay"
    [ -s "$KC_RELAY_FILE" ] || die 2 "--relay '$KC_RELAY_FILE' is no file with a value"
    [[ $(stat -c %a "$KC_RELAY_FILE") =~ ^[46]00$ ]] \
        || die 2 "--relay '$KC_RELAY_FILE' may be read by others: it must be mode 600 or 400"
    [[ $KC_RELAY_WAIT =~ ^[0-9]{1,5}$ ]] || die 2 "KC_RELAY_WAIT '$KC_RELAY_WAIT' is not a number of seconds"
    for key in host user password sender domain; do
        value=$(sed -n "s/^$key=//p" "$KC_RELAY_FILE" | head -n 1)
        [[ $value =~ ${pattern[$key]} ]] || die 2 "the relay file has no usable $key= line"
        printf -v "KC_RELAY_${key^^}" '%s' "$value"
    done
}

# relay_sh: run the script on stdin on the relay host.
relay_sh() {
    # shellcheck disable=SC2086
    $KC_RELAY
}

# jrec pass|fail NAME DETAIL: one journey line in the record, with no
# control character and no value of a secret.
jrec() {
    local name="journey.$2" detail="${3//[[:cntrl:]]/ }" value
    [[ $2 =~ ^[A-Za-z0-9][A-Za-z0-9._:-]{0,80}$ ]] || name=journey.bad-name
    # a check or keel that prints a secret it read does not put it here
    for value in "${KC_RELAY_PASSWORD:-}" "${KC_SECRETS[@]}"; do
        [ -z "$value" ] || detail="${detail//"$value"/(a secret)}"
    done
    record "$1" "$name" "${detail:0:240}"
}

# journey_sh SCRIPT: run SCRIPT in the node from the journey directory.
journey_sh() {
    printf 'cd %s || exit 97\n%s\n' "$KC_JOURNEY_DIR" "$1" | guest_sh 2> /dev/null
}

# journey_push: the tests/ directory of the journey file, the packages of
# --upgrade and the helper go into the node, as one tar in a script.
journey_push() {
    local d="$KC_WORK/journey"
    rm -rf "$d"
    mkdir -p "$d/tests" "$d/debs"
    cp -R "$(dirname "$KC_JOURNEY")/." "$d/tests/"
    cp "$KC_LIB/journey_node.py" "$d/node.py"
    [ -z "${KC_UPGRADE:-}" ] || cp "$KC_UPGRADE"/*.deb "$KC_UPGRADE/SHA256SUMS" "$d/debs/"
    {
        printf 'set -e; umask 077; rm -rf %s; mkdir -p %s; cd %s\n' "$KC_JOURNEY_DIR" "$KC_JOURNEY_DIR" "$KC_JOURNEY_DIR"
        printf "base64 -d <<'KC_JOURNEY_EOF' | tar -xz --no-same-owner\n"
        tar -C "$d" -czf - . | base64
        printf 'KC_JOURNEY_EOF\n'
    } | guest_sh > /dev/null 2>&1
}

# journey_upgrade: step a.
journey_upgrade() {
    local out rc
    out=$(journey_sh 'cd debs && sha256sum -c --quiet --ignore-missing SHA256SUMS > ../upgrade.out 2>&1 || { echo 3; tail -n 1 ../upgrade.out; exit; }
set --; for f in *.deb; do dpkg -s "$(dpkg-deb -f "$f" Package)" > /dev/null 2>&1 && set -- "$@" "./$f"; done
[ "$#" -gt 0 ] || { echo 4; echo "no package of the set is installed on the node"; exit; }
DEBIAN_FRONTEND=noninteractive apt-get -y -o Dpkg::Options::=--force-confold install "$@" > ../upgrade.out 2>&1; echo "$?"
for f in "$@"; do dpkg-query -W -f "\${Package}=\${Version} " "$(dpkg-deb -f "$f" Package)"; done; echo; tail -n 1 ../upgrade.out')
    rc=$(head -n 1 <<< "$out")
    if [ "$rc" = 0 ]; then
        jrec pass upgrade.install "$(sed -n 2p <<< "$out")"
    else
        jrec fail upgrade.install "exit ${rc:-none}: $(tail -n +2 <<< "$out")"
    fi
}

# journey_diff NAME: keel diff exits 0 and says "no drift".
journey_diff() {
    local out rc
    out=$(journey_sh 'keel diff > diff.out 2>&1; echo "$?"; tail -n 1 diff.out; grep -E ": (drift|unknown)" diff.out | head -n 4 | paste -sd ";" -')
    rc=$(head -n 1 <<< "$out")
    if [ "$rc" = 0 ] && [[ $(sed -n 2p <<< "$out") == *"no drift"* ]]; then
        jrec pass "diff.$1" "$(sed -n 2p <<< "$out")"
    else
        jrec fail "diff.$1" "keel diff exit ${rc:-none}: $(tail -n +2 <<< "$out")"
    fi
}

# journey_apply NAME: keel spec apply --system exits 0. The deleted secret
# files of the preseed (decision 0106, finding 5) are named once.
journey_apply() {
    local out rc
    out=$(journey_sh 'keel spec apply --system > apply.out 2>&1; echo "$?"; grep -m 1 -i -E "error|refus|fail|not found" apply.out || tail -n 1 apply.out')
    rc=$(head -n 1 <<< "$out")
    if [ "$rc" = 0 ]; then
        jrec pass "$1" "keel spec apply --system exit 0"
        return 0
    fi
    jrec fail "$1" "keel spec apply --system exit ${rc:-none}: $(tail -n +2 <<< "$out")"
    if [[ $out == *"secret file not found"* ]] && [ -z "${KC_JOURNEY_SECRETS_SAID:-}" ]; then
        KC_JOURNEY_SECRETS_SAID=1
        jrec fail apply.secret-files "apply reads the secret files that the first boot removed (decision 0106, item 7)"
    fi
    return 1
}

# journey_probe NAME on|off UNIT URL ON OFF: the overlay is in that state:
# the unit is active (on) or not (off); the URL answers ON (on), and OFF
# or, with no OFF, any other status (off). Three tries.
journey_probe() {
    local word="$2" unit="$3" url="$4" on="$5" off="$6" got ok s try
    for try in 1 2 3; do
        ok=1 got=""
        if [ "$unit" != - ]; then
            s=$(journey_sh "systemctl is-active --quiet $unit && echo active || echo inactive")
            got="$unit $s"
            [[ ($word = on && $s = active) || ($word = off && $s != active) ]] || ok=0
        fi
        if [ "$url" != - ]; then
            s=$(journey_sh "curl -sk -o /dev/null -m 20 -w '%{http_code}' '$url'")
            got+="${got:+, }$url $s"
            [[ ($word = on && $s = "$on") || ($word = off && $off = - && $s != "$on") || ($word = off && $s = "$off") ]] || ok=0
        fi
        [ "$ok" = 0 ] || break
        [ "$try" = 3 ] || sleep "$KC_POLL"
    done
    if [ "$ok" = 1 ]; then
        jrec pass "overlay.$1.$word.probe" "$got"
    else
        jrec fail "overlay.$1.$word.probe" "the overlay is not $word: $got"
    fi
}

# journey_toggle NAME enabled|disabled UNIT URL ON OFF: one word of the
# spec, the apply, keel diff and the probe.
journey_toggle() {
    local word=on out
    [ "$2" = enabled ] || word=off
    out=$(journey_sh "python3 -I node.py overlay /etc/keel/instance.yaml $1 $2")
    if [ "$out" != ok ]; then
        jrec fail "overlay.$1.$word.spec" "${out:-no answer}"
        return 0
    fi
    journey_apply "overlay.$1.$word.apply"
    journey_diff "overlay.$1.$word"
    journey_probe "$1" "$word" "$3" "$4" "$5" "$6"
}

# journey_complete: a spec with no appliance or no overlays (the installer
# of 19.0-22 to 19.0-26) is a fail. The operator then runs keel spec
# complete (decision 0106, item 5); with no such command, or when it does
# not complete the spec, each overlay is a fail that says it was not
# tested.
journey_complete() {
    local out name
    out=$(journey_sh 'python3 -I node.py spec /etc/keel/instance.yaml')
    if [ "$out" = complete ]; then
        jrec pass spec.complete "the spec declares appliance and overlays"
        return 0
    fi
    jrec fail spec.complete "${out:-no answer}: the installer did not write the whole spec (decision 0106)"
    out=$(journey_sh 'keel spec complete > complete.out 2>&1; echo "$?"; tail -n 1 complete.out; python3 -I node.py spec /etc/keel/instance.yaml')
    if [ "$(tail -n 1 <<< "$out")" = complete ]; then
        jrec pass spec.completed "keel spec complete wrote the missing sections"
        return 0
    fi
    jrec fail spec.completed "keel spec complete exit $(head -n 1 <<< "$out"): $(sed -n 2p <<< "$out")"
    for name in $(awk -F'\t' '$1 == "overlay" { print $2 }' <<< "$KC_JOURNEY_TSV"); do
        jrec fail "overlay.$name" "not tested: the spec has no overlays section"
    done
    return 1
}

# journey_overlays: step c. Each overlay goes off, then on, so the checks
# after it run with the overlay in front.
journey_overlays() {
    local name unit url on off
    journey_complete || return 0
    while IFS=$'\t' read -r -u 3 _ name unit url on off; do
        journey_toggle "$name" disabled "$unit" "$url" "$on" "$off"
        journey_toggle "$name" enabled "$unit" "$url" "$on" "$off"
    done 3< <(grep $'^overlay\t' <<< "$KC_JOURNEY_TSV")
}

# journey_mail: step d, on port 587 and then on 465.
journey_mail() {
    local port
    grep -q $'^mail\t' <<< "$KC_JOURNEY_TSV" || return 0
    if [ -z "${KC_RELAY_FILE:-}" ]; then
        jrec fail mail.relay "not tested: no --relay names a test relay"
        return 0
    fi
    if [ "$(journey_sh 'keel mail --help > /dev/null 2>&1 && echo yes')" != yes ]; then
        jrec fail mail.spec "the keel of this node has no mail section in its spec (keel 0.23.176, decision 0092 of 2026-12-16)"
        return 0
    fi
    journey_sh "umask 077; mkdir -p /etc/keel/secrets; printf '%s' $(printf %q "$KC_RELAY_PASSWORD") > /etc/keel/secrets/mail_relay_password" > /dev/null
    for port in 587 465; do
        journey_mail_port "$port"
    done
}

# journey_mail_port PORT: the relay on PORT, the reset mail, and what the
# relay holds.
journey_mail_port() {
    local p="mail.$1" rcpt out s part detail used="" timeout reset
    rcpt="journey-$KC_VMID-$1-$(date +%s)@$KC_RELAY_DOMAIN"
    IFS=$'\t' read -r _ timeout reset < <(grep $'^mail\t' <<< "$KC_JOURNEY_TSV")
    if [ "$(journey_sh "timeout 10 bash -c 'exec 3<>/dev/tcp/$KC_RELAY_HOST/$1' && echo open")" != open ]; then
        jrec fail "$p.reach" "the node does not reach $KC_RELAY_HOST port $1"
        return 0
    fi
    jrec pass "$p.reach" "the node reaches $KC_RELAY_HOST port $1"
    out=$(journey_sh "python3 -I node.py mail /etc/keel/instance.yaml $KC_RELAY_HOST $1 $KC_RELAY_USER $KC_RELAY_SENDER")
    if [ "$out" != ok ]; then
        jrec fail "$p.spec" "${out:-no answer}"
        return 0
    fi
    journey_apply "$p.apply" || return 0
    out=$(journey_sh "cd tests && JOURNEY_MAIL_TO=$rcpt timeout $timeout bash -c $(printf %q "$reset")")
    while IFS=$'\t' read -r s part detail; do
        case "$s" in
            pass|fail) jrec "$s" "$p.reset.$part" "$detail" ;;
            recipient) used="$part" ;;
        esac
    done <<< "$out"
    if [ "$used" = "$rcpt" ]; then
        jrec pass "$p.recipient" "the application sent the reset mail to $rcpt"
    else
        jrec fail "$p.recipient" "the application used '${used:-no address}', the journey gave $rcpt"
    fi
    journey_relay_read "$p" "$rcpt"
}

# journey_relay_read NAME RCPT: the relay delivered a mail to RCPT (the
# X-Original-To of its header), its To: header is still RCPT (a rewrite of the
# recipient, as smtp_generic_maps does, changes it), and its envelope
# sender (Return-Path) is the allowed sender.
journey_relay_read() {
    local waited=0 out rp to
    until out=$(printf 'for f in %s/new/* %s/cur/*; do [ -f "$f" ] || continue; h=$(sed -n "/^\\r\\{0,1\\}$/q; p" "$f"); grep -q -x -F %q <<< "$h" || continue; grep -i -E "^(Return-Path|To):" <<< "$h"; exit 0; done; exit 1\n' \
        "$KC_RELAY_MAILDIR" "$KC_RELAY_MAILDIR" "X-Original-To: $2" | relay_sh 2> /dev/null); do
        if [ "$waited" -ge "$KC_RELAY_WAIT" ]; then
            jrec fail "$1.delivered" "the relay holds no mail to $2 after ${KC_RELAY_WAIT}s"
            return 0
        fi
        sleep "$KC_POLL"
        waited=$((waited + KC_POLL))
    done
    jrec pass "$1.delivered" "the relay delivered a mail to $2"
    to=$(grep -i -m 1 '^To:' <<< "$out" | sed 's/^To: *//I; s/.*<\(.*\)>.*/\1/; s/[[:space:]]*$//')
    if [ "$to" = "$2" ]; then
        jrec pass "$1.rcpt" "the To: header names $2"
    else
        jrec fail "$1.rcpt" "the recipient changed: $(grep -i -m 1 '^To:' <<< "$out")"
    fi
    rp=$(sed -n 's/^Return-Path: *<\(.*\)>.*/\1/Ip' <<< "$out" | head -n 1)
    if [ "$rp" = "$KC_RELAY_SENDER" ]; then
        jrec pass "$1.sender" "the envelope sender is $rp"
    else
        jrec fail "$1.sender" "the envelope sender is '$rp', not $KC_RELAY_SENDER"
    fi
}

# journey_checks: step e. The secret of the journey goes to the checks as
# JOURNEY_SECRET, in the script on stdin.
journey_checks() {
    local name secret="" out s detail n=0
    grep -q $'^checks\t' <<< "$KC_JOURNEY_TSV" || return 0
    name=$(sed -n 's/^secret\t//p' <<< "$KC_JOURNEY_TSV")
    [ -z "$name" ] || secret=$(secret_value "$name")
    out=$(journey_sh "$(printf 'export JOURNEY_SECRET=%q\ncd tests || exit 97\n' "$secret")
$(python3 -I "$KC_LIB/journey.py" script "$KC_JOURNEY")")
    while IFS=$'\t' read -r s name detail; do
        case "$s" in
            pass|fail) jrec "$s" "$name" "$detail"; n=$((n + 1)) ;;
        esac
    done <<< "$out"
    [ "$n" -gt 0 ] || jrec fail checks "the checks printed no result"
}

# journey_run: the stage, on the machine of the pass (the first node of a
# cloud pass).
journey_run() {
    [ -n "${KC_JOURNEY:-}" ] || return 0
    printf 'journey\t%s\n' "$(sha256sum < "$KC_JOURNEY" | cut -d' ' -f1)" >> "$KC_DIR/meta"
    if ! journey_push; then
        jrec fail copy "the tests and the packages did not go into the node"
        return 0
    fi
    [ -z "${KC_UPGRADE:-}" ] || journey_upgrade
    journey_diff firstboot
    journey_overlays
    journey_mail
    journey_checks
    journey_diff final
    check_system_running "" journey.
}
