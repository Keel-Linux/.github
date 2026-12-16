#!/usr/bin/python3 -I
"""The edits of the operator journey (decision 0109), inside the node.

usage: journey_node.py spec FILE
           say "complete" when the spec declares appliance and overlays,
           else what it leaves out
       journey_node.py overlay FILE NAME enabled|disabled
           change the one word of NAME under overlays, as an operator does
       journey_node.py mail FILE HOST PORT USER SEND_AS
           put the mail section of a relay with a password file in the
           spec (keel 0.23.176, decision 0092 amendment of 2026-12-16)

keel-commission copies this file into the node beside the tests. Each edit
keeps every other byte of the file, and its owner and mode, and prints "ok"
or the reason it did nothing. The exit code is 0 for "ok" and "complete",
else 1, and 2 for a wrong usage.
"""

import os
import re
import sys
import tempfile

# a line at column 0 that is no comment starts the next top level key
TOP = re.compile(r"^[^\s#]")
PASSWORD_FILE = "/etc/keel/secrets/mail_relay_password"


def read(path):
    with open(path, encoding="utf-8") as handle:
        return handle.read()


def write(path, text):
    """Replace PATH whole, with its owner and its mode"""
    info = os.stat(path)
    fd, tmp = tempfile.mkstemp(dir=os.path.dirname(path), prefix=".journey.")
    try:
        os.fchmod(fd, info.st_mode & 0o7777)
        os.fchown(fd, info.st_uid, info.st_gid)
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            handle.write(text)
        os.replace(tmp, path)
    except OSError:
        os.unlink(tmp)
        raise


def block(lines, key):
    """The first and the end index of the top level key KEY with its block,
    or None"""
    start = next((i for i, line in enumerate(lines) if re.match(rf"^{key}\s*:", line)), None)
    if start is None:
        return None
    end = start + 1
    while end < len(lines) and not TOP.match(lines[end]):
        end += 1
    # a comment or a blank line at column 0 before the next key is not
    # part of the block
    while end > start + 1 and re.match(r"^(#.*)?\s*$", lines[end - 1]):
        end -= 1
    return start, end


def spec(path):
    lines = read(path).splitlines(keepends=True)
    missing = [key for key in ("appliance", "overlays") if block(lines, key) is None]
    if missing:
        return "the spec has no " + " and no ".join(missing) + " section"
    return "complete"


def overlay(path, name, state):
    lines = read(path).splitlines(keepends=True)
    found = block(lines, "overlays")
    if found is None or not re.match(r"^overlays\s*:\s*(#.*)?$", lines[found[0]].rstrip("\n")):
        return "the spec has no overlays section in block style"
    # the keys of the overlays: the indent of the first of them
    indent = next((re.match(r"^(\s+)\S", line).group(1) for line in lines[found[0] + 1:found[1]]
                   if line.strip() and not line.strip().startswith("#")), " ")
    word = re.compile(rf"^({indent}{re.escape(name)}\s*:\s*)(enabled|disabled)(\s*(#.*)?\n?)$")
    for index in range(found[0] + 1, found[1]):
        match = word.match(lines[index])
        if match:
            lines[index] = match.group(1) + state + match.group(3)
            write(path, "".join(lines))
            return "ok"
    return f"the overlays section has no line {name}: enabled or disabled"


def mail(path, host, port, user, send_as):
    lines = read(path).splitlines(keepends=True)
    found = block(lines, "mail")
    if found is not None:
        del lines[found[0]:found[1]]
    if lines and not lines[-1].endswith("\n"):
        lines[-1] += "\n"
    lines.append(
        "mail:\n  relay:\n"
        f"    host: '{host}'\n    port: {int(port)}\n    user: '{user}'\n"
        f"    password: {{file: {PASSWORD_FILE}}}\n    tls: encrypt\n"
        f"    send_as: '{send_as}'\n")
    write(path, "".join(lines))
    return "ok"


def main(argv):
    calls = {("spec", 3): spec, ("overlay", 5): overlay, ("mail", 7): mail}
    call = calls.get((argv[1] if len(argv) > 1 else "", len(argv)))
    if call is None or (call is overlay and argv[4] not in ("enabled", "disabled")):
        print(__doc__.split("\n\n")[1], file=sys.stderr)
        return 2
    try:
        said = call(*argv[2:])
    except (OSError, UnicodeDecodeError, ValueError) as error:
        said = f"cannot edit {argv[2]}: {error}"
    print(said)
    return 0 if said in ("ok", "complete") else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv))
