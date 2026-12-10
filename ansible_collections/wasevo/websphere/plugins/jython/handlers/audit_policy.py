# -*- coding: utf-8 -*-
"""Handler for the security auditing subsystem (audit.xml): on or off.

modifyAuditPolicy -auditEnabled true, with the primary auditor when one is
given; disableAudit to turn it off. The settings of the audit policy are kept
by WAS across the two. Auditing needs global security, and applies when the
deployment manager, the node agents and the servers restart.

Same five callables as every other handler - see cluster.py.
"""

import re


def read(admin, params):
    text = str(admin["AdminTask"].getAuditPolicy())
    found = re.search(r"auditEnabled\W+(true|false)", text)
    if not found:
        raise ValueError("getAuditPolicy did not say whether auditing is enabled: %s" % text[:400])
    return {"enabled": found.group(1)}


def plan_present(admin, params, before):
    return before["enabled"] != "true", {"enabled": "true"}


def plan_absent(admin, params, before):
    return before["enabled"] != "false", {"enabled": "false"}


def write_present(admin, params, before):
    args = ["-auditEnabled", "true"]
    if params.get("auditor_id"):
        if not params.get("auditor_password"):
            raise ValueError("an auditor id needs its password")
        args += ["-auditorId", params["auditor_id"], "-auditorPwd", params["auditor_password"]]
    admin["AdminTask"].modifyAuditPolicy(args)


def write_absent(admin, params, before):
    admin["AdminTask"].disableAudit()


def sync(admin, params):
    AdminControl = admin["AdminControl"]
    for mbean in AdminControl.queryNames("type=NodeSync,*").splitlines():
        mbean = mbean.strip()
        if mbean:
            AdminControl.invoke(mbean, "sync")
