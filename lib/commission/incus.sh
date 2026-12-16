# shellcheck shell=bash
# The Incus side of keel-commission: the pass incus-preseed. It makes the
# machine from the published LXC template (the same .tar.zst as on Proxmox)
# on an Incus host, as an operator does there.
#
# KC_INCUS is the command that reaches the Incus host, as KC_PVE is for a
# PVE host. For this pass keel-commission puts it in KC_PVE, so pve(), the
# probes and the SOCKS tunnel of the web screenshots go to the Incus host.
# --template is the path of the template file on the Incus host.
#
# The quoted strings are remote scripts: they expand on the Incus host.
# shellcheck disable=SC2016

# incus_name: the name of the container, kc and the vmid.
incus_name() {
    printf 'kc%s' "$KC_VMID"
}

# incus_template_ok PATH: an absolute path of a .tar.zst, .tar.xz or .tar.gz
# with no character that a shell reads. The path goes into the commands on
# the Incus host.
incus_template_ok() {
    [[ $1 =~ ^/[A-Za-z0-9._+/-]+\.tar\.(zst|xz|gz)$ ]] && [[ $1 != *..* ]]
}

# incus_opts_ok: KC_INCUS_OPTS has no tab and no line break, which would
# add rows to the meta of the pass. This is no shell check: the value is
# the operator's own shell text, as KC_CT_OPTS is, and goes as written to
# the incus init command on the Incus host.
incus_opts_ok() {
    [[ ${KC_INCUS_OPTS:-} != *[$'\t\n\r']* ]]
}

# incus_word TEXT: TEXT when it is one word of letters, digits and
# ._+~-, else "unknown". What the Incus host says goes to the meta of the
# pass only through this: a tab or a line break from the host would add a
# row to the meta, for example a result that the run did not get.
incus_word() {
    if [[ $1 =~ ^[A-Za-z0-9._+~-]{1,100}$ ]]; then
        printf '%s' "$1"
    else
        printf unknown
    fi
}

# incus_exists: the container is on the Incus host.
incus_exists() {
    pve "incus info $(incus_name) >/dev/null 2>&1"
}

# incus_template_sha PATH: the sha256 of the template file the pass boots.
incus_template_sha() {
    local sha
    sha=$(pve "sha256sum '$1'" | head -n 1 | cut -d' ' -f1)
    [[ $sha =~ ^[0-9a-f]{64}$ ]] || sha=unknown
    printf '%s\n' "$sha"
}

# incus_meta: the Incus host in the meta of the pass: its Incus version,
# its kernel, and the options the container gets.
incus_meta() {
    local version kernel
    version=$(pve "incus version" 2>/dev/null | sed -n 's/^Server version: //p')
    kernel=$(pve "uname -r" 2>/dev/null)
    printf 'incus\t%s\nkernel\t%s\nincus_opts\t%s\n' "$(incus_word "$version")" "$(incus_word "$kernel")" \
        "security.privileged=false security.nesting=true${KC_INCUS_OPTS:+ $KC_INCUS_OPTS}" >> "$KC_DIR/meta"
}

# incus_image PATH: the Incus image of the template, made once for each
# template file. An Incus split image is a metadata tarball and the root
# file system tarball, and its fingerprint is the sha256 of the two files
# one after the other. The metadata tarball is the same for each run of
# one template file (its creation date is the time the file was last
# changed: Incus refuses an image with no creation date, or 0), so an image that is already on the host has the same
# fingerprint: the pass uses it again and does not import it again. The
# alias is kc- and the first 12 digits of the fingerprint. Prints the
# fingerprint.
incus_image() {
    local fp s
    s="set -e; t='$1'; d=\$(mktemp -d); trap 'rm -rf \"\$d\"' EXIT; trap 'exit 1' HUP INT TERM PIPE; "
    s+="printf 'architecture: x86_64\\ncreation_date: %s\\nproperties:\\n  description: keel-commission %s\\n  os: debian\\n' \"\$(stat -c %Y \"\$t\")\" \"\${t##*/}\" > \"\$d/metadata.yaml\"; "
    s+="tar -C \"\$d\" --sort=name --owner=0 --group=0 --numeric-owner --mtime=@0 -cf \"\$d/meta.tar\" metadata.yaml; "
    s+="f=\$(cat \"\$d/meta.tar\" \"\$t\" | sha256sum | cut -d' ' -f1); a=kc-\$(printf %s \"\$f\" | cut -c1-12); "
    s+="incus image info \"\$f\" >/dev/null 2>&1 || incus image import \"\$d/meta.tar\" \"\$t\" --alias \"\$a\" >/dev/null; "
    s+="incus image alias list -f csv | grep -q \"^\$a,\" || incus image alias create \"\$a\" \"\$f\" >/dev/null; "
    s+="echo \"\$f\""
    fp=$(pve "$s") || return 1
    [[ $fp =~ ^[0-9a-f]{64}$ ]] || return 1
    printf '%s' "$fp"
}

# incus_create FINGERPRINT: make the container as an operator makes it:
# unprivileged, nesting on, nothing started. KC_INCUS_OPTS adds options
# such as "-c security.idmap.isolated=true" or "-s POOL".
incus_create() {
    pve_retry "incus init $1 $(incus_name) -c security.privileged=false -c security.nesting=true $KC_INCUS_OPTS >/dev/null"
}

# incus_storage: "POOL (DRIVER)", the storage pool of the container's root
# disk and the driver of that pool.
incus_storage() {
    local pool driver
    pool=$(pve "incus list '^$(incus_name)\$' -f csv -c b" 2>/dev/null)
    driver=$(pve "incus storage list -f csv" 2>/dev/null | awk -F, -v p="$pool" '$1 == p { print $2 }')
    printf '%s (%s)' "$(incus_word "$pool")" "$(incus_word "$driver")"
}

# incus_write_instance DIR: put DIR/etc/keel/instance.yaml and the secret
# files of DIR/etc/keel/secrets into the stopped container before its first
# boot: owned by its root, the files 0600 and the secrets directory 0700.
# /etc/keel of the image keeps its own owner and mode. The files go
# through a directory on the Incus host that only root can read, and that
# directory is removed on each exit.
incus_write_instance() {
    local n
    n=$(incus_name)
    tar -C "$1" -cf - etc/keel/instance.yaml etc/keel/secrets \
        | pve "set -e; umask 077; d=\$(mktemp -d); trap 'rm -rf \"\$d\"' EXIT; trap 'exit 1' HUP INT TERM PIPE; tar -x -C \"\$d\" --no-same-owner -f -; incus file create -p --type=directory --mode 0700 --uid 0 --gid 0 $n/etc/keel/secrets; incus file push --uid 0 --gid 0 --mode 0600 \"\$d/etc/keel/instance.yaml\" $n/etc/keel/instance.yaml >/dev/null; for f in \"\$d\"/etc/keel/secrets/*; do [ -f \"\$f\" ] || continue; incus file push --uid 0 --gid 0 --mode 0600 \"\$f\" $n/etc/keel/secrets/ >/dev/null; done"
}

incus_start() {
    pve "incus start $(incus_name)"
}

# incus_destroy: remove the container, unless --keep was given. The image
# stays on the host for the next run. A container that is not there is not
# an error.
incus_destroy() {
    [ "$KC_KEEP" = 1 ] && return 0
    pve "incus delete --force $(incus_name) >/dev/null 2>&1; true"
}

# pass_incus: the pass incus-preseed.
pass_incus() {
    local root="$KC_WORK/root" fp rc=0
    (umask 077; python3 -I "$KC_LIB/contract.py" instance "${KC_INSTANCE_FROM:-$KC_CONTRACT}" "$root") || rc=$?
    [ "$rc" = 0 ] || exit "$rc"
    fp=$(incus_image "$KC_IMAGE") || die 3 "incus image import of $KC_IMAGE failed"
    printf 'image\t%s\n' "$fp" >> "$KC_DIR/meta"
    incus_create "$fp" || die 3 "incus init failed"
    printf 'storage\t%s\n' "$(incus_storage)" >> "$KC_DIR/meta"
    if incus_write_instance "$root"; then
        record pass instance.written /etc/keel/instance.yaml
    else
        record fail instance.written "could not write /etc/keel/instance.yaml"
    fi
    incus_start || die 3 "incus start failed"
    # a first boot that does not end has a failed unit in most cases (no
    # /dev/tty1 for inithooks, an AppArmor denial): the record names it.
    # The boot timeout is spent: wait one more minute at most
    if ! boot_or_fail; then
        check_system_running 60
        return 1
    fi
    check_system_running
    preseed_checks
}
