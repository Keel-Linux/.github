#!/usr/bin/python3 -I
"""Read and check the operator journey of an application (decision 0109).

usage: journey.py check FILE    say if FILE is valid
       journey.py tsv FILE      print the overlays, the mail check and the
                                secret of the journey, one row a line
       journey.py script FILE   print the bash script that runs the checks
                                inside the node

Exit 0 on success, 2 when the file is not valid (the reasons go to stderr,
one per line, and nothing else is printed).

The format, tests/journey.yaml of each application repository:

    application: wordpress       # the name of the appliance (0075 contract)
    secret: app                  # optional: the secret of the contract that
                                 # a check gets as JOURNEY_SECRET, for a node
                                 # where /etc/keel/secrets has no file now
    instance:                    # optional: the description an operator
      version: 1                 # preseeds, in place of the contract's, for
      ...                        # lxc-preseed and incus-preseed (secret:NAME
                                 # as in the contract)
    overlays:                    # the overlays the stage turns off and on
      - coraza                   # a known overlay: its probe is the default
      - name: anubis
        unit: anubis@keel.service      # on: active, off: not active
      - name: waf
        url: http://127.0.0.1/?x=1     # on: on_status, off: off_status,
        on_status: 403                 # or any other status than
        off_status: 200                # on_status (YAML reads on as true)
    mail:
      reset: python3 -I journey.d/wp_journey.py reset
      timeout: 300               # seconds, 1 to 3600, the default 300
    checks:                      # as in tests/upgrade-checks.yaml (0090)
      - name: editor
        covers: [editor]         # names, at least one
        run: python3 -I journey.d/wp_journey.py editor
        output: lines
        timeout: 600

The known overlays and their probes: coraza (the WAF probe of its manifest
on port 80 answers 403), anubis (anubis@keel.service is active) and
crowdsec (crowdsec.service is active).

The mail reset command runs inside the node, from the copy of the tests/
directory, with JOURNEY_MAIL_TO set to an address of the test relay. It
makes the application send its own password reset mail to that address,
through the web front, and prints "recipient<TAB>ADDRESS" with the address
the application used, and "pass|fail<TAB>PART<TAB>DETAIL" lines as a check
with output lines. A run line names its scripts as journey.d/NAME or
upgrade-checks.d/NAME, and --check makes sure that they exist.
"""

import os
import re
import sys

import yaml

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import upgrade  # noqa: E402

KEYS = {"application", "secret", "instance", "overlays", "mail", "checks"}
OVERLAY_KEYS = {"name", "unit", "url", "on_status", "off_status"}
MAIL_KEYS = {"reset", "timeout"}
SCRIPT_PATH = re.compile(r"(?:^|\s)((?:journey|upgrade-checks)\.d/[A-Za-z0-9._-]+)")
UNIT = re.compile(r"^[A-Za-z0-9@._-]{1,100}\.(service|socket|timer)$")
URL = re.compile(r"^https?://[A-Za-z0-9.:\[\]-]+(/[A-Za-z0-9._~%/?=&+()-]*)?$")
KNOWN = {
    "coraza": {"url": "http://127.0.0.1/keel-health?keel-waf-probe=%3Cscript%3Ealert(1)%3C%2Fscript%3E",
               "on_status": 403},
    "anubis": {"unit": "anubis@keel.service"},
    "crowdsec": {"unit": "crowdsec.service"},
}


def status_ok(value):
    return not isinstance(value, bool) and isinstance(value, int) and 100 <= value <= 599


def overlay(index, item, names):
    """The overlay with its probe, and the errors of it"""
    where = f"overlays[{index}]"
    if isinstance(item, str):
        item = {"name": item}
    if not isinstance(item, dict):
        return None, [f"{where}: is not a name or a mapping"]
    errors = [f"{where}: unknown key: {key}" for key in sorted(set(item) - OVERLAY_KEYS)]
    name = item.get("name")
    if not isinstance(name, str) or not upgrade.NAME.fullmatch(name):
        return None, errors + [f"{where}.name: must match {upgrade.NAME.pattern}"]
    if name in names:
        errors.append(f"{where}.name: {name} is used twice")
    names.add(name)
    probe = {k: v for k, v in item.items() if k != "name"} or dict(KNOWN.get(name, {}))
    if not probe.get("unit") and not probe.get("url"):
        errors.append(f"{where}: {name} has no default probe: give unit or url")
    if "unit" in probe and not (isinstance(probe["unit"], str) and UNIT.fullmatch(probe["unit"])):
        errors.append(f"{where}.unit: must be a unit name such as anubis@keel.service")
    if "url" in probe:
        if not (isinstance(probe["url"], str) and URL.fullmatch(probe["url"])):
            errors.append(f"{where}.url: must be an http or https URL with no quote or space")
        if not status_ok(probe.get("on_status")):
            errors.append(f"{where}.on_status: must be the HTTP status when the overlay is on")
    elif "on_status" in probe:
        errors.append(f"{where}.on_status: only with url")
    if "off_status" in probe and not ("url" in probe and status_ok(probe["off_status"])):
        errors.append(f"{where}.off_status: must be an HTTP status, and only with url")
    return {"name": name, **probe}, errors


def check_mail(mail, base):
    if not isinstance(mail, dict):
        return ["mail: must be a mapping with reset"]
    errors = [f"mail: unknown key: {key}" for key in sorted(set(mail) - MAIL_KEYS)]
    reset = mail.get("reset")
    if not isinstance(reset, str) or not reset.strip() or "\t" in reset or "\n" in reset:
        errors.append("mail.reset: must be a command on one line")
    else:
        for path in SCRIPT_PATH.findall(reset):
            if not os.path.isfile(os.path.join(base, path)):
                errors.append(f"mail.reset: {path} is not in the repository")
    timeout = mail.get("timeout", upgrade.DEFAULT_TIMEOUT)
    if isinstance(timeout, bool) or not isinstance(timeout, int) or not 1 <= timeout <= upgrade.MAX_TIMEOUT:
        errors.append(f"mail.timeout: must be a number of seconds from 1 to {upgrade.MAX_TIMEOUT}")
    return errors


def validate(data, base):
    errors = [f"unknown key: {key}" for key in sorted(set(data) - KEYS)]
    application = data.get("application")
    if not isinstance(application, str) or not upgrade.APPLICATION.fullmatch(application):
        errors.append(f"application: is required and must match {upgrade.APPLICATION.pattern}")
    if "secret" in data and not (isinstance(data["secret"], str) and upgrade.NAME.fullmatch(data["secret"])):
        errors.append("secret: must be the name of a secret of the contract")
    if "instance" in data and not isinstance(data["instance"], dict):
        errors.append("instance: must be a mapping")
    overlays = data.get("overlays", [])
    if not isinstance(overlays, list):
        errors.append("overlays: must be a list")
        overlays = []
    names = set()
    for index, item in enumerate(overlays):
        errors += overlay(index, item, names)[1]
    if "mail" in data:
        errors += check_mail(data["mail"], base)
    checks = data.get("checks", [])
    if not isinstance(checks, list):
        errors.append("checks: must be a list")
        checks = []
    names = set()
    for index, check in enumerate(checks):
        errors += upgrade.check_one(index, check, base, names, None, SCRIPT_PATH)[0]
    if not overlays and "mail" not in data and not checks:
        errors.append("the journey has no overlay, no mail and no check")
    return errors


def tsv(data):
    rows = []
    if "secret" in data:
        rows.append(f"secret\t{data['secret']}")
    if "instance" in data:
        rows.append("instance\tyes")
    for index, item in enumerate(data.get("overlays", [])):
        probe = overlay(index, item, set())[0]
        rows.append("overlay\t%s\t%s\t%s\t%s\t%s" % (
            probe["name"], probe.get("unit", "-"), probe.get("url", "-"),
            probe.get("on_status", "-"), probe.get("off_status", "-")))
    if "mail" in data:
        rows.append("mail\t%s\t%s" % (data["mail"].get("timeout", upgrade.DEFAULT_TIMEOUT),
                                       data["mail"]["reset"]))
    if data.get("checks"):
        rows.append("checks\tyes")
    return "\n".join(rows)


def main():
    if len(sys.argv) != 3 or sys.argv[1] not in ("check", "tsv", "script"):
        print(__doc__, file=sys.stderr)
        sys.exit(2)
    path = sys.argv[2]
    data, errors = upgrade.load(path)
    if data is not None:
        errors = validate(data, os.path.dirname(os.path.abspath(path)))
    if errors:
        for error in errors:
            print("journey: " + error, file=sys.stderr)
        sys.exit(2)
    if sys.argv[1] == "check":
        print(f"{path} is a valid operator journey")
    elif sys.argv[1] == "tsv":
        print(tsv(data))
    else:
        print(upgrade.script(data, "journey checks", "0109"))


if __name__ == "__main__":
    main()
