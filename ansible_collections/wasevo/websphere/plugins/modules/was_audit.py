#!/usr/bin/python
# -*- coding: utf-8 -*-
# Copyright (c) 2026, CGA
# Apache License 2.0 (see LICENSE or https://www.apache.org/licenses/LICENSE-2.0)

from __future__ import absolute_import, division, print_function

__metaclass__ = type

DOCUMENTATION = r"""
---
module: was_audit
short_description: Turn the security auditing of a WAS cell on or off, and read its audit logs
version_added: "0.6.0"
description:
  - C(enable) and C(disable) drive C(modifyAuditPolicy) and C(disableAudit).
  - C(status) says whether auditing is enabled.
  - C(report) runs C(binaryAuditLogReader) on the given binary audit logs.
  - A change applies at restart; the module restarts nothing.
options:
  action:
    description: What to do.
    type: str
    choices: [enable, disable, status, report]
    default: status
  auditor_id:
    description: The user given the auditor role when auditing is enabled.
    type: str
  auditor_password:
    description: Its password.
    type: str
  logs:
    description: Binary audit log files, for C(report).
    type: list
    elements: path
    default: []
  output_dir:
    description: Empty writable directory for the reader's HTML, for C(report).
    type: path
  keystore_password:
    description: Keystore password, when the audit records are encrypted.
    type: str
  report_mode:
    description: binaryAuditLogReader report mode.
    type: str
    choices: [basic, complete]
    default: complete
  profile_path:
    description: Path to the deployment manager profile.
    type: path
    required: true
  admin_user:
    description: Administrative user for C(wsadmin).
    type: str
    required: true
  admin_password:
    description: Password for I(admin_user).
    type: str
    required: true
  conntype:
    description: C(wsadmin) connection type.
    type: str
    choices: [SOAP, RMI, JSR160RMI, IPC, NONE]
    default: SOAP
  host:
    description: Deployment manager host.
    type: str
  port:
    description: Deployment manager SOAP port.
    type: int
  jython_dir:
    description: Directory on the target holding the staged Jython driver.
    type: path
    default: /opt/exploit/scripts/jython-ansible
  save_config:
    description: Save the configuration after a change.
    type: bool
    default: true
  sync_nodes:
    description: Synchronise the nodes after a change.
    type: bool
    default: true
author:
  - neo
"""

EXAMPLES = r"""
- name: Enable security auditing
  wasevo.websphere.was_audit:
    action: enable
    profile_path: /app/profiles/Dmgr01
    admin_user: "{{ was_admin_user }}"
    admin_password: "{{ was_admin_password }}"
"""

RETURN = r"""
audit:
  description: C(enabled) for the policy actions, C(reports) for C(report).
  returned: always
  type: dict
restart_required:
  description: Whether a restart of the cell is needed for the change to apply.
  returned: always
  type: bool
"""

from ansible.module_utils.basic import AnsibleModule
from ansible_collections.wasevo.websphere.plugins.module_utils.wsadmin import (
    WSADMIN_COMMON_ARGS,
    WsadminFailure,
    WsadminRunner,
)


def main():
    argument_spec = dict(WSADMIN_COMMON_ARGS)
    argument_spec.update(
        action=dict(type="str", default="status", choices=["enable", "disable", "status", "report"]),
        auditor_id=dict(type="str"),
        auditor_password=dict(type="str", no_log=True),
        logs=dict(type="list", elements="path", default=[]),
        output_dir=dict(type="path"),
        keystore_password=dict(type="str", no_log=True),
        report_mode=dict(type="str", default="complete", choices=["basic", "complete"]),
    )
    module = AnsibleModule(argument_spec=argument_spec, supports_check_mode=True,
                           required_if=[("action", "report", ["output_dir"])])
    p = module.params
    action = p["action"]

    if action == "report":
        resource, state = "audit_report", "present"
        params = dict(logs=p["logs"], output_dir=p["output_dir"], report_mode=p["report_mode"])
        if p["keystore_password"]:
            params["keystore_password"] = p["keystore_password"]
    else:
        resource, state = "audit_policy", "absent" if action == "disable" else "present"
        params = {}
        if p["auditor_id"]:
            params.update(auditor_id=p["auditor_id"], auditor_password=p["auditor_password"])
        # Reading is a plan that is never written.
        if action == "status":
            module.check_mode = True

    try:
        answer = WsadminRunner(module).run(resource, state, params)
    except WsadminFailure as exc:
        module.fail_json(msg=str(exc))

    changed = bool(answer["changed"]) and action in ("enable", "disable")
    audit = answer.get("before") if action in ("status", "report") else answer.get("after")
    if changed:
        module.warn("security auditing applies at restart: restart the deployment manager, "
                    "the node agents and the servers")
    module.exit_json(changed=changed, audit=audit or {}, restart_required=changed)


if __name__ == "__main__":
    main()
