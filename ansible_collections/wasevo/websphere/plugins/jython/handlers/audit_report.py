# -*- coding: utf-8 -*-
"""Read the binary audit logs with binaryAuditLogReader. Changes nothing.

The command writes an HTML report; each log gets its own empty directory, and
what appears in it is returned, tail first kept, for the controller to parse.
The account needs the auditor role.
"""

import os

DEFAULT_LIMIT = 400000


def _ascii(text):
    out = []
    for ch in text:
        if ord(ch) < 128:
            out.append(ch)
        else:
            out.append("?")
    return "".join(out)


def _files(path):
    if os.path.isfile(path):
        return [path]
    found = []
    for name in sorted(os.listdir(path)):
        found.extend(_files(os.path.join(path, name)))
    return found


def read(admin, params):
    reports = []
    limit = int(params.get("limit") or DEFAULT_LIMIT)
    index = 0
    for log in params["logs"]:
        index += 1
        target = os.path.join(params["output_dir"], "report%d" % index)
        if not os.path.isdir(target):
            os.makedirs(target)
        args = ["-fileName", log, "-reportMode", params.get("report_mode") or "complete",
                "-outputLocation", target]
        if params.get("keystore_password"):
            args += ["-keyStorePassword", params["keystore_password"]]
        entry = {"log": log, "text": "", "error": ""}
        try:
            admin["AdminTask"].binaryAuditLogReader(args)
            parts = []
            for name in _files(target):
                handle = open(name, "r")
                try:
                    parts.append(handle.read())
                finally:
                    handle.close()
            entry["text"] = _ascii("\n".join(parts)[-limit:])
        except:  # noqa: E722 - a Java exception is not an Exception on Jython 2.1
            import sys
            entry["error"] = _ascii(str(sys.exc_info()[1]))[:600]
        reports.append(entry)
    return {"reports": reports}


def plan_present(admin, params, before):
    return False, before


def plan_absent(admin, params, before):
    raise ValueError("a report has no state absent")


def write_present(admin, params, before):
    pass


def write_absent(admin, params, before):
    pass
