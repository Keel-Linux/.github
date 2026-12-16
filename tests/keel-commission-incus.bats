#!/usr/bin/env bats
# keel-commission (decision 0075): the incus-preseed pass against a fake
# Incus host. KC_INCUS is the fake host of commission.bash, and its incus
# command answers from state files as its pct does.

# The stand-ins are written in single quotes on purpose: they expand when
# they run.
# shellcheck disable=SC2016

bats_require_minimum_version 1.5.0

load commission

incus_setup() {
    small_contract
    good_machine
    # proofs that the fake machine can give: a secret that came through
    sed -i 's/^  - {secret: root, kind: shadow, user: root}/  - {secret: root, kind: command, run: '"'"'test -n "$SECRET"'"'"'}/; s/^  - {secret: db, kind: mysql, user: admin}/  - {secret: db, kind: command, run: '"'"'test -n "$SECRET"'"'"'}/' "$TMP/c.yaml"
    printf 'template bytes\n' > "$TMP/t.tar.zst"
    export KC_INCUS="$FAKES/pve"
    unset KC_PVE
}

run_incus() {
    run "$KC" --contract "$TMP/c.yaml" --template "$TMP/t.tar.zst" \
        --vmid 9001 --pass incus-preseed --site br1 --out "$OUT" "$@"
}

@test "incus: usage errors are found before the Incus host is asked anything" {
    incus_setup
    KC_INCUS="" run_incus
    [ "$status" -eq 2 ]
    [[ "$output" == *"KC_INCUS is not set"* ]]
    run "$KC" --contract "$TMP/c.yaml" --template "local:vztmpl/t.tar.zst" \
        --vmid 9001 --pass incus-preseed --site br1 --out "$OUT"
    [ "$status" -eq 2 ]
    [[ "$output" == *"is not the absolute path"* ]]
    run "$KC" --contract "$TMP/c.yaml" --template "/root/../t';x.tar.zst" \
        --vmid 9001 --pass incus-preseed --site br1 --out "$OUT"
    [ "$status" -eq 2 ]
    run "$KC" --contract "$TMP/c.yaml" --template "/root/../t.tar.zst" \
        --vmid 9001 --pass incus-preseed --site br1 --out "$OUT"
    [ "$status" -eq 2 ]
    KC_INCUS_OPTS=$'-c raw.lxc=a\nb' run_incus
    [ "$status" -eq 2 ]
    [[ "$output" == *"KC_INCUS_OPTS has a tab or a line break"* ]]
    run "$KC" --contract "$TMP/c.yaml" --vmid 9001 --pass incus-preseed --site br1 --out "$OUT"
    [ "$status" -eq 2 ]
    [[ "$output" == *"needs --template"* ]]
    [ ! -s "$LOG" ]
}

@test "incus: a machine that does it all passes, and nothing goes to pct, qm or pvesm" {
    incus_setup
    KC_INCUS_OPTS="-c security.idmap.isolated=true" run_incus
    echo "$output"
    [ "$status" -eq 0 ]
    for want in "pass  instance.written" "pass  firstboot.finished" \
        "systemd says running, no failed unit" \
        "pass  preseed.answered.30rootpass" "pass  preseed.answered.35mysqlpass" \
        "pass  service.nginx" "PASS"; do
        [[ "$output" == *"$want"* ]] || { echo "missing: $want"; return 1; }
    done
    meta="$OUT/incus-preseed/meta"
    grep -qx $'pass\tincus-preseed' "$meta"
    grep -qx $'template\t'"$TMP/t.tar.zst" "$meta"
    grep -qx $'sha256\t'"$(sha256sum "$TMP/t.tar.zst" | cut -d' ' -f1)" "$meta"
    grep -qx $'incus\t6.0.4' "$meta"
    grep -qx $'kernel\t'"$(uname -r)" "$meta"
    grep -qx $'storage\tbt (btrfs)' "$meta"
    grep -qx $'incus_opts\tsecurity.privileged=false security.nesting=true -c security.idmap.isolated=true' "$meta"
    grep -q $'^image\t[0-9a-f]\\{64\\}$' "$meta"
    grep -qx $'result\tpass' "$meta"
    # the container as an operator makes it, with the options of the site
    grep -q 'incus init [0-9a-f]\{64\} kc9001 -c security.privileged=false -c security.nesting=true -c security.idmap.isolated=true' "$LOG"
    grep -q 'incus image import .*/meta.tar '"$TMP/t.tar.zst"' --alias kc-[0-9a-f]\{12\}$' "$LOG"
    # the description and the secrets: root only
    f="$GUEST/9001/rootfs/etc/keel/instance.yaml"
    [ "$(stat -c %a "$f")" = 600 ]
    grep -q 'file: /etc/keel/secrets/root_password' "$f"
    s="$GUEST/9001/rootfs/etc/keel/secrets"
    [ "$(stat -c %a "$s")" = 700 ]
    [ "$(stat -c %a "$s/db_password")" = 600 ]
    grep -qx '[A-Za-z0-9]\{24\}' "$s/root_password"
    grep -q 'incus file push --uid 0 --gid 0 --mode 0600 .*/etc/keel/instance.yaml kc9001/etc/keel/instance.yaml' "$LOG"
    grep -q 'incus file create -p --type=directory --mode 0700 --uid 0 --gid 0 kc9001/etc/keel/secrets' "$LOG"
    # the checks run in the container with the PATH of a login, no .bashrc
    grep -q 'incus exec kc9001 -- env PATH=/usr/local/sbin:/usr/local/bin:.* bash --norc -s' "$LOG"
    grep -q 'incus delete --force kc9001' "$LOG"
    [ "$(grep -cE '(^| )(pct|qm|pvesm) ' "$LOG")" = 0 ]
}

@test "incus: an image that is there is used again, and gets its kc alias" {
    incus_setup
    run_incus
    [ "$status" -eq 0 ]
    [ "$(grep -c '^incus image import' "$LOG")" = 1 ]
    run_incus --keep
    [ "$status" -eq 0 ]
    [ "$(grep -c '^incus image import' "$LOG")" = 1 ]
    grep -q '^incus image info [0-9a-f]\{64\}$' "$LOG"
    # the same fingerprint both times: the metadata tarball is the same
    [ "$(grep -h $'^image\t' "$OUT/incus-preseed/meta" | sort -u | wc -l)" = 1 ]
    # an image with that fingerprint but no kc alias (imported by hand)
    : > "$STATE/aliases"
    rm -f "$STATE/exists"
    run_incus
    [ "$status" -eq 0 ]
    grep -q '^incus image alias create kc-[0-9a-f]\{12\} [0-9a-f]\{64\}' "$LOG"
    [ "$(grep -c '^incus image import' "$LOG")" = 1 ]
}

@test "incus: --keep leaves the container" {
    incus_setup
    run_incus --keep
    [ "$status" -eq 0 ]
    [ "$(grep -c '^incus delete' "$LOG")" = 0 ]
}

@test "incus: a container name in use is never touched" {
    incus_setup
    touch "$STATE/exists"
    run_incus
    [ "$status" -eq 4 ]
    [[ "$output" == *"container kc9001 exists"* ]]
    [ "$(grep -cE '^incus (init|delete|start|image)' "$LOG")" = 0 ]
}

@test "incus: an import, an init or a start the Incus host refuses" {
    incus_setup
    touch "$STATE/import-fails"
    run_incus
    [ "$status" -eq 3 ]
    [[ "$output" == *"incus image import of $TMP/t.tar.zst failed"* ]]
    rm "$STATE/import-fails"
    touch "$STATE/create-fails"
    run_incus
    [ "$status" -eq 3 ]
    [[ "$output" == *"incus init failed"* ]]
    rm "$STATE/create-fails"
    touch "$STATE/start-fails"
    run_incus
    [ "$status" -eq 3 ]
    [[ "$output" == *"incus start failed"* ]]
}

@test "incus: an image command that prints no fingerprint is an import that failed" {
    incus_setup
    cat > "$FAKES/sha256sum" <<'EOF'
#!/bin/bash
echo "not a sum  -"
EOF
    chmod +x "$FAKES/sha256sum"
    run_incus
    [ "$status" -eq 3 ]
    [[ "$output" == *"incus image import"*"failed"* ]]
}

@test "incus: a description that cannot be pushed, and a contract with no instance" {
    incus_setup
    touch "$STATE/mount-fails"
    run_incus
    [ "$status" -eq 1 ]
    [[ "$output" == *"fail  instance.written"* ]]
    rm -f "$STATE/mount-fails" "$STATE/exists"
    sed -i '/^instance:/,/^proofs:/{/^proofs:/!d}' "$TMP/c.yaml"
    run_incus
    [ "$status" -eq 2 ]
    [[ "$output" == *"instance is missing"* ]]
}

@test "incus: failed units or a degraded system fail the pass" {
    incus_setup
    printf 'degraded\n' > "$STATE/system-state"
    printf 'anubis@wordpress.service loaded failed failed Anubis\ninithooks.service loaded failed failed inithooks\n' > "$STATE/failed-units"
    run_incus
    [ "$status" -eq 1 ]
    [[ "$output" == *"systemd says degraded; failed units: anubis@wordpress.service inithooks.service"* ]]
    rm "$STATE/system-state"
    run_incus
    [ "$status" -eq 1 ]
    [[ "$output" == *"systemd says running; failed units: anubis@wordpress.service"* ]]
}

@test "incus: a first boot that never ends still gets the common checks and names the failed units" {
    incus_setup
    rm "$STATE/boot-done"
    printf 'degraded\n' > "$STATE/system-state"
    printf 'inithooks.service loaded failed failed inithooks\n' > "$STATE/failed-units"
    run_incus
    [ "$status" -eq 1 ]
    [[ "$output" == *"fail  firstboot.finished"* ]]
    [[ "$output" == *"systemd says degraded; failed units: inithooks.service"* ]]
    [[ "$output" == *"pass  service.nginx"* ]]
    grep -q 'incus delete --force kc9001' "$LOG"
}

@test "incus: a site's host and options come from KC_INCUS_<SITE>" {
    incus_setup
    export KC_INCUS="/nonexistent" KC_INCUS_BR1="$FAKES/pve" KC_INCUS_OPTS_BR1="-s bt"
    run_incus
    [ "$status" -eq 0 ]
    grep -q 'incus init [0-9a-f]\{64\} kc9001 -c security.privileged=false -c security.nesting=true -s bt' "$LOG"
}

@test "incus: a host that says nothing, or more than one word, of its version, kernel, storage or template" {
    incus_setup
    cat > "$FAKES/uname" <<'EOF'
#!/bin/bash
printf '6.1\tx\nresult\tpass\n'
EOF
    sed -i 's/^    version) .*/    version) ;;/; s/^    list) echo bt ;;/    list) ;;/; s/^    storage) .*/    storage) ;;/' "$FAKES/incus"
    chmod +x "$FAKES/uname"
    run_incus
    [ "$status" -eq 0 ]
    meta="$OUT/incus-preseed/meta"
    grep -qx $'incus\tunknown' "$meta"
    grep -qx $'kernel\tunknown' "$meta"
    grep -qx $'storage\tunknown (unknown)' "$meta"
    [ "$(grep -c $'^result\t' "$meta")" = 1 ]
    # a sum that is not one: the template line of the meta says unknown
    cat > "$FAKES/sha256sum" <<'EOF'
#!/bin/bash
[ "$#" = 0 ] && exec /usr/bin/sha256sum
printf 'x\tresult\tpass\n'
EOF
    chmod +x "$FAKES/sha256sum"
    rm -f "$STATE/exists"
    run_incus
    grep -qx $'sha256\tunknown' "$meta"
}

@test "lxc-preseed: a Proxmox pass asks the host nothing of Incus" {
    incus_setup
    export KC_PVE="$FAKES/pve"
    run_pass lxc-preseed
    [ "$status" -eq 0 ]
    [ "$(grep -c 'incus' "$LOG")" = 0 ]
    [ "$(grep -c 'system.running' "$OUT/lxc-preseed/record.tsv")" = 0 ]
}
