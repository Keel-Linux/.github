#!/usr/bin/python3 -I
"""Read and check the file of upgrade checks of an application (0090, 0102).

usage: upgrade.py check FILE    say if FILE is valid
       upgrade.py script FILE   print the bash script that runs the checks
                                inside one node

Exit 0 on success, 2 when the file is not valid (the reasons go to stderr,
one per line, and no script is printed).

The format, tests/upgrade-checks.yaml of each application repository:

    application: nextcloud       # the name of the appliance (0075 contract)
    mode: cloud_simple           # simple, cloud_simple or cloud_advanced:
                                 # the mode of the test node. Use a cloud
                                 # mode when the image offers one (0090)
    contract: true               # the default: the runner also does the
                                 # services, urls, proofs and forbidden
                                 # items of tests/commission.yaml
    checks:
      - name: dav                # [a-z0-9][a-z0-9-]*, used once
        covers: [login, write, upload]   # site, login, write, upload
        run: bash upgrade-checks.d/nc_check.sh
        output: lines            # exit (the default) or lines
        timeout: 300             # seconds, 1 to 3600, the default 300
    not_applicable:
      upload: Redis keeps no files of a user

Each of site, login, write and upload has at least one check that covers
it, or a reason under not_applicable, and not both.

A check runs inside the node as root, from a directory that holds a copy of
the tests/ directory of the repository: a path upgrade-checks.d/NAME is
tests/upgrade-checks.d/NAME, and --check makes sure that it exists. A check
reads its secrets on the node itself (/etc/keel/secrets/KEY) and never
prints them.

With output exit, the exit status of the command is the result. With output
lines, the command prints one line for each part, "pass|fail<TAB>PART<TAB>
DETAIL", and the check passes when it exits 0, prints at least one pass
line and no fail line. The script prints "pass|fail<TAB>CHECK<TAB>DETAIL"
for each check (a part as CHECK.PART), then a summary line, and exits 1
when one check fails.
"""

import os
import re
import shlex
import sys

import yaml

NAME = re.compile(r"^[a-z0-9][a-z0-9-]*$")
APPLICATION = re.compile(r"^[a-z0-9][a-z0-9-]*$")
MODES = ("simple", "cloud_simple", "cloud_advanced")
ITEMS = ("site", "login", "write", "upload")
OUTPUTS = ("exit", "lines")
KEYS = {"application", "mode", "contract", "checks", "not_applicable"}
CHECK_KEYS = {"name", "covers", "run", "output", "timeout"}
SCRIPT_PATH = re.compile(r"(?:^|\s)(upgrade-checks\.d/[A-Za-z0-9._-]+)")
DEFAULT_TIMEOUT = 300
MAX_TIMEOUT = 3600


def load(path):
    try:
        with open(path, encoding="utf-8") as handle:
            data = yaml.safe_load(handle)
    except (OSError, yaml.YAMLError) as error:
        return None, [f"cannot read {path}: {error}"]
    if not isinstance(data, dict):
        return None, [f"{path} is not a mapping"]
    return data, []


def check_one(index, check, base, names, items=ITEMS, paths=SCRIPT_PATH):
    """The errors of one check and the items it covers. ITEMS None takes
    any name as an item (the journey of 0109); PATHS finds the scripts of
    the repository that the run line names."""
    where = f"checks[{index}]"
    if not isinstance(check, dict):
        return [f"{where}: is not a mapping"], set()
    errors = [f"{where}: unknown key: {key}" for key in sorted(set(check) - CHECK_KEYS)]
    name = check.get("name")
    if not isinstance(name, str) or not NAME.match(name):
        errors.append(f"{where}.name: must match {NAME.pattern}")
    elif name in names:
        errors.append(f"{where}.name: {name} is used twice")
    else:
        names.add(name)
    covers = check.get("covers")
    covered = set()
    if not isinstance(covers, list):
        errors.append(f"{where}.covers: must be a list of " + (", ".join(items) if items else "names"))
    elif not covers:
        errors.append(f"{where}.covers: must name at least one item")
    else:
        for item in covers:
            if (item in items) if items else (isinstance(item, str) and bool(NAME.match(item))):
                covered.add(item)
            else:
                errors.append(f"{where}.covers: unknown item {item}")
    run = check.get("run")
    if not isinstance(run, str) or not run.strip() or "\t" in run or "\n" in run:
        errors.append(f"{where}.run: must be a command on one line")
    else:
        for path in paths.findall(run):
            if not os.path.isfile(os.path.join(base, path)):
                errors.append(f"{where}.run: {path} is not in the repository")
    if check.get("output", "exit") not in OUTPUTS:
        errors.append(f"{where}.output: must be exit or lines")
    timeout = check.get("timeout", DEFAULT_TIMEOUT)
    if isinstance(timeout, bool) or not isinstance(timeout, int) or not 1 <= timeout <= MAX_TIMEOUT:
        errors.append(f"{where}.timeout: must be a number of seconds from 1 to {MAX_TIMEOUT}")
    return errors, covered


def check_items(covered, absent):
    errors = []
    if not isinstance(absent, dict):
        return ["not_applicable: must be a mapping of item to reason"]
    for item, reason in absent.items():
        if item not in ITEMS:
            errors.append(f"not_applicable: unknown item {item}")
        elif not isinstance(reason, str) or not reason.strip():
            errors.append(f"not_applicable.{item}: must give the reason")
        elif item in covered:
            errors.append(f"not_applicable.{item}: {item} has a check")
    for item in ITEMS:
        if item not in covered and item not in absent:
            errors.append(f"{item}: no check and no reason in not_applicable")
    return errors


def validate(data, base):
    errors = [f"unknown key: {key}" for key in sorted(set(data) - KEYS)]
    application = data.get("application")
    if application is None:
        errors.append("application: is required")
    elif not isinstance(application, str) or not APPLICATION.match(application):
        errors.append(f"application: must match {APPLICATION.pattern}")
    mode = data.get("mode")
    if mode is None:
        errors.append("mode: is required")
    elif mode not in MODES:
        errors.append(f"mode: must be one of {', '.join(MODES)}")
    if not isinstance(data.get("contract", True), bool):
        errors.append("contract: must be true or false")
    checks = data.get("checks")
    covered = set()
    if not isinstance(checks, list) or not checks:
        errors.append("checks: must be a list with at least one check")
    else:
        names = set()
        for index, check in enumerate(checks):
            more, items = check_one(index, check, base, names)
            errors += more
            covered |= items
    errors += check_items(covered, data.get("not_applicable", {}))
    return errors


def script(data, what="upgrade checks", decision="0090"):
    out = [
        "#!/bin/bash",
        f"# the {what} of {data['application']} (decision {decision}), run",
        "# inside the node from the copy of the tests/ directory",
        "r() { printf '%s\\t%s\\t%s\\n' \"$1\" \"$2\" \"$3\"; }",
        "np=0; nf=0",
        "ok() { r pass \"$1\" \"$2\"; np=$((np + 1)); }",
        "ko() { r fail \"$1\" \"$2\"; nf=$((nf + 1)); }",
    ]
    for check in data["checks"]:
        name = check["name"]
        command = f"timeout {check.get('timeout', DEFAULT_TIMEOUT)} bash -c {shlex.quote(check['run'])}"
        if check.get("output", "exit") == "exit":
            out.append(f"{command} > /dev/null 2>&1; rc=$?")
            out.append(f"if [ \"$rc\" -eq 0 ]; then ok {name} \"exit $rc\"; else ko {name} \"exit $rc\"; fi")
        else:
            out.append(f"lines=$({command} 2> /dev/null); rc=$?")
            out.append("p=0; f=0")
            out.append("while IFS=$'\\t' read -r s part detail; do case \"$s\" in")
            out.append(f"  pass) p=$((p + 1)); r pass \"{name}.$part\" \"$detail\" ;;")
            out.append(f"  fail) f=$((f + 1)); r fail \"{name}.$part\" \"$detail\" ;;")
            out.append("esac; done <<< \"$lines\"")
            out.append("detail=\"exit $rc, $p pass, $f fail\"")
            out.append(f"if [ \"$rc\" -eq 0 ] && [ \"$p\" -gt 0 ] && [ \"$f\" -eq 0 ]; then ok {name} \"$detail\";"
                       f" else ko {name} \"$detail\"; fi")
    out.append("echo \"summary: $np pass, $nf fail\"")
    out.append("[ \"$nf\" -eq 0 ]")
    return "\n".join(out)


def main():
    if len(sys.argv) != 3 or sys.argv[1] not in ("check", "script"):
        print(__doc__, file=sys.stderr)
        sys.exit(2)
    path = sys.argv[2]
    data, errors = load(path)
    if data is not None:
        errors = validate(data, os.path.dirname(os.path.abspath(path)))
    if errors:
        for error in errors:
            print("upgrade-checks: " + error, file=sys.stderr)
        sys.exit(2)
    if sys.argv[1] == "check":
        print(f"{path} is a valid file of upgrade checks")
    else:
        print(script(data))


if __name__ == "__main__":
    main()
