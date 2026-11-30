#!/usr/bin/env python3
# Replays Ansible's quote tracking on every shell/command block of the
# collection: a quote left open across a whole block is what makes
# split_args fail with "unbalanced jinja2 block or quotes".
import glob
import sys

import yaml

BS = chr(92)
root = sys.argv[1]
bad = 0


def unbalanced(s):
    q = None
    for i, c in enumerate(s):
        if c in "\"'" and (i == 0 or s[i - 1] != BS):
            if q is None:
                q = c
            elif q == c:
                q = None
    return q is not None


def walk(o, f):
    global bad
    if isinstance(o, dict):
        for k, v in o.items():
            if k in ("ansible.builtin.shell", "ansible.builtin.command", "shell", "command"):
                s = v if isinstance(v, str) else (v.get("cmd") if isinstance(v, dict) else None)
                if isinstance(s, str) and unbalanced(s):
                    bad += 1
                    print(f, "->", s.splitlines()[0][:70])
            walk(v, f)
    elif isinstance(o, list):
        for x in o:
            walk(x, f)


for f in glob.glob(root + "/roles/**/*.yml", recursive=True) + glob.glob(root + "/playbooks/**/*.yml", recursive=True):
    try:
        docs = yaml.safe_load(open(f, encoding="utf-8"))
    except Exception:
        continue
    walk(docs, f)
print("unbalanced blocks:", bad, "- an apostrophe in a shell comment (AIX's) is enough")
sys.exit(1 if bad else 0)
