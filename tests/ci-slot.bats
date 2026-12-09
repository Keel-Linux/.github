#!/usr/bin/env bats
# ci-slot: at most SLOTS jobs of one group run their commands at once on a
# runner host (Keel-Linux/keel#352: the netns jobs of two pull requests
# shared the CPUs of one VM, and a 3 s budget was missed by a CPU-bound
# step, 2.45 s against 0.9 s on a quiet runner).

bats_require_minimum_version 1.5.0

setup() {
    export KEEL_CI_SLOTS_DIR="$BATS_TEST_TMPDIR/slots"
    export KEEL_CI_SLOT_POLL=0.1
    SLOT="$BATS_TEST_DIRNAME/../bin/ci-slot"
}

@test "with no group the command runs at once and takes no slot" {
    run "$SLOT" "" 2 -- echo ran

    [ "$status" -eq 0 ]
    [ "$output" = "ran" ]
    [ ! -e "$KEEL_CI_SLOTS_DIR" ]
}

@test "a free slot is taken and said, and the command's status is kept" {
    run "$SLOT" netns 2 -- sh -c 'echo inside; exit 3'

    [ "$status" -eq 3 ]
    [[ "$output" == *"netns slot 0 of 2 taken after 0 s"* ]]
    [[ "$output" == *"inside"* ]]
    [ "$(stat -c %a "$KEEL_CI_SLOTS_DIR")" = "1777" ]
}

@test "with every slot held the job waits, says it, and runs when one frees" {
    mkdir -p "$KEEL_CI_SLOTS_DIR"
    : > "$KEEL_CI_SLOTS_DIR/netns.0"
    : > "$KEEL_CI_SLOTS_DIR/netns.1"
    flock "$KEEL_CI_SLOTS_DIR/netns.0" sleep 3 &
    flock "$KEEL_CI_SLOTS_DIR/netns.1" sleep 1 &
    sleep 0.3
    KEEL_CI_SLOT_SAY_EVERY=0 run "$SLOT" netns 2 -- echo ran
    wait

    [ "$status" -eq 0 ]
    [[ "$output" == *"waiting for a netns slot (2 at once on this host)"* ]]
    [[ "$output" == *"netns slot 1 of 2 taken after"* ]]
    [[ "$output" == *"ran"* ]]
}

@test "the slot is held while the command runs" {
    "$SLOT" netns 1 -- sleep 2 &
    sleep 0.5
    run flock -n "$KEEL_CI_SLOTS_DIR/netns.0" true
    wait

    [ "$status" -ne 0 ]
}

@test "a count of slots that is not a positive number is refused" {
    run "$SLOT" netns 0 -- true

    [ "$status" -eq 2 ]
    [[ "$output" == *"slots must be a positive number"* ]]
    run "$SLOT" netns x -- true
    [ "$status" -eq 2 ]
}

@test "a group name with other characters is refused" {
    run "$SLOT" "../x" 2 -- true

    [ "$status" -eq 2 ]
    [[ "$output" == *"group may only hold"* ]]
}

@test "without the separator and a command it says how to call it" {
    run "$SLOT" netns 2

    [ "$status" -eq 2 ]
    [[ "$output" == *"usage"* ]]
}
