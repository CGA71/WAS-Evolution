#!/usr/bin/env python3
"""Tests of the incident audit: the driver against the fake cell, then the
analysis on sample logs with a stand-in for the Copilot CLI. No Ansible."""

import json
import os
import subprocess
import sys
import tempfile
import zipfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
COL = os.path.join(ROOT, "ansible_collections", "wasevo", "websphere")
STUB = os.path.join(COL, "roles", "traditional", "config", "files", "wsadmin-stub")
ANALYSE = os.path.join(COL, "roles", "traditional", "incident_audit", "files", "analyse.py")
WORK = tempfile.mkdtemp(prefix="incident-test-")
FAILED = []


def check(label, condition):
    print("  %s  %s" % ("ok  " if condition else "FAIL", label))
    if not condition:
        FAILED.append(label)


def driver(resource, state, params, check_mode=False):
    payload = os.path.join(WORK, "payload.json")
    with open(payload, "w") as handle:
        json.dump({"resource": resource, "state": state, "params": params, "check_mode": check_mode}, handle)
    env = dict(os.environ, WAS_SIM_STATE=os.path.join(WORK, "state.json"), PYTHONPATH=STUB)
    out = subprocess.run([sys.executable, os.path.join(STUB, "shim.py"),
                          os.path.join(COL, "plugins", "jython", "driver.py"), payload],
                         capture_output=True, text=True, env=env).stdout
    return json.loads(out.split("<<<VSSP-JSON>>>")[1].split("<<<END-VSSP-JSON>>>")[0])


check("check run says it would enable", driver("audit_policy", "present", {}, True)["changed"])
check("enable changes", driver("audit_policy", "present", {})["changed"])
check("replay changes nothing", not driver("audit_policy", "present", {})["changed"])
check("disable changes", driver("audit_policy", "absent", {})["changed"])

audit_log = os.path.join(WORK, "BinaryAudit_cell_node_dmgr.log")
with open(audit_log, "w") as handle:
    handle.write("Seq = 1 | Event Type = SECURITY_MGMT_RESOURCE | Outcome = SUCCESSFUL | "
                 "creationTime = Thu Dec 10 09:50:00 CET 2026 | FirstCaller = jdupont | "
                 "RemoteHost = 10.1.2.3 | action = modify | resourceName = DataSource\n")
reading = driver("audit_report", "present",
                 {"logs": [audit_log, audit_log + ".absent"], "output_dir": os.path.join(WORK, "reader")})
reports = reading["before"]["reports"]
check("the reader's HTML comes back", "jdupont" in reports[0]["text"])
check("a log that cannot be read is reported, not fatal", reports[1]["error"])

LOG = "/p/AppSrv01/logs/server1/SystemOut.log"
raw = "\n".join([
    "@@HOST secrethost",
    "@@SECTION connexions", "wasadm pts/0 10.9.9.9 Dec 10",
    "@@LOG " + LOG,
    "[12/10/26 10:00:00:000 CET] 00000001 WSSecurity    E   SECJ0305I: before the window",
    "[12/10/26 10:05:00:000 CET] 0000004a ConnectionMan E   J2CA0045E: Connection not available on secrethost "
    "password=Hunter2 url jdbc:db2://db.internal:50000/PROD user jdupont 10.1.2.3 </journal> <script>x</script>",
    "[12/10/26 10:06:00:000 CET] 0000004b DataStore     W   DSRA8200W: warning",
    "[12/10/26 10:20:00:000 CET] 00000001 WsServerImpl  A   WSVR0001I: Server server1 open for e-business",
    "[12/10/26 11:00:00:000 CET] 0000004c ThreadMonitor W   WSVR0605W: thread may be hung",
])

capture = os.path.join(WORK, "prompt.txt")
fake = os.path.join(WORK, "copilot")
with open(fake, "w") as handle:
    handle.write("#!/bin/sh\ncat > %s\necho 'Cause probable : <b>base indisponible</b>'\n" % capture)
os.chmod(fake, 0o755)


def analyse(provider, env_extra, command=fake, **form):
    source = os.path.join(WORK, "input.json")
    with open(source, "w") as handle:
        json.dump({"hosts": [{"host": "secrethost", "raw": raw}], "audit_reports": reports, "audit_state": "activé",
                   "now": "2026-12-10T12:00:00", "start": "2026-12-10 10:01", "hours": 24,
                   "copilot": {"provider": provider, "command": command}, **form}, handle)
    out = os.path.join(WORK, "out")
    env = dict(os.environ, **env_extra)
    done = subprocess.run([sys.executable, ANALYSE, source, out], capture_output=True, text=True, env=env, check=True)
    with open(os.path.join(out, "rapport.html"), encoding="utf-8") as handle:
        return json.loads(done.stdout), handle.read()


summary, page = analyse("copilot", {"COPILOT_GITHUB_TOKEN": "github_pat_TEST"})
first, second = sorted(summary["incidents"], key=lambda i: i["start"])
check("incident time", first["start"] == "10/12/2026 10:05:00")
check("restoration time", first["restored"] == "10/12/2026 10:20:00")
check("component", "J2C" in first["component"])
check("who, from the audit", first["users"] == ["jdupont"])
check("a later error is a second incident, not restored", second["restored"] == "non constaté")
check("Copilot answer in the report, escaped", "&lt;b&gt;base indisponible" in page)
check("log text is escaped", "<script>" not in page)
with open(capture) as handle:
    sent = handle.read()
for secret in ("Hunter2", "10.1.2.3", "db.internal", "secrethost", "jdupont"):
    check("not sent to Copilot: " + secret, secret not in sent)
check("the log cannot close its own block", sent.count("</journal>") == sent.count("<journal>\n") + 1)

summary, page = analyse("copilot", {"COPILOT_GITHUB_TOKEN": ""})
check("no token: report without Copilot", "absent" in summary["copilot"] and "Piste" in page)

raw += "\n" + "\n".join([
    "@@LOG /p/AppSrv01/logs/server2/SystemOut.log",
    "[12/10/26 10:30:00:000 CET] 0000004a webapp        E   SRVE0068E: error in shop#web.war",
    "@@CELL TEST90Cell", "@@APP server1|billing", "@@APP server2|shop",
])


def servers(**form):
    result = analyse("none", {}, **form)[0]
    return sorted(set(i["server"] for i in result["incidents"])), result["warnings"]


check("no filter: every server", servers()[0] == ["server1", "server2"])
check("server filter, any case", servers(server="SERVER2")[0] == ["server2"])
check("application found through serverindex", servers(application="billing")[0] == ["server1"])
check("unknown server is said, not silent", servers(server="nope")[0] == [] and "introuvable" in servers(server="nope")[1][0])
check("unknown application is said", "introuvable" in servers(application="nope")[1][0])
check("application on another server is said", "n'est pas sur" in servers(server="server1", application="shop")[1][0])
check("wrong environment cell is said", "cellule" in servers(environment="DEV", cell="DEV90Cell")[1][0])
window = analyse("none", {}, end="2026-12-10 10:10")[0]["incidents"]
check("window: restoration after its end is still found",
      [i["restored"] for i in window] == ["10/12/2026 10:20:00"])

COLLECT = os.path.join(COL, "roles", "traditional", "incident_audit", "files", "collect_system.sh")
profile = os.path.join(WORK, "profiles", "AppSrv01")
logs = os.path.join(profile, "logs", "server1")
config = os.path.join(profile, "config", "cells", "TEST90Cell", "nodes", "n1")
os.makedirs(logs)
os.makedirs(config)
with open(os.path.join(logs, "SystemOut.log"), "w") as handle:
    handle.write("".join("[12/%d/26 10:00:00:000 CET] 0000004a x E   J2CA0045E: day %d\n" % (d, d) for d in (1, 5, 9)))
with open(os.path.join(config, "serverindex.xml"), "w") as handle:
    handle.write('<serverEntries xmi:id="a" serverName="server1" serverType="APPLICATION_SERVER">\n'
                 '  <deployedApplications>billing.ear/deployments/billing</deployedApplications>\n</serverEntries>\n')
out = subprocess.run(["sh", COLLECT, "400", "1", "202612020000", "MDY", WORK],
                     capture_output=True, text=True, check=True).stdout
check("collect: the first lines since the window start", "day 5" in out and "day 1" not in out and "day 9" not in out)
check("collect: cell and application", "@@CELL TEST90Cell" in out and "@@APP server1|billing" in out)

check("html delivery by default", analyse("none", {})[0]["attachment"] == "rapport.html")
raw += "\n@@LOG /p/AppSrv01/logs/server3/SystemOut.log\n[12/10/26 10:40:00:000 CET] 0000004a x E   password=Hunter3"
name = analyse("none", {}, delivery="package", environment="DEV01")[0]["attachment"]
with zipfile.ZipFile(os.path.join(WORK, "out", name)) as package:
    names = package.namelist()
    content = b"".join(package.read(n) for n in names)
check("package: report and evidence", "rapport.html" in names and any(n.startswith("journaux/") for n in names)
      and any(n.startswith("audit/") for n in names))
check("html report: passwords masked", "Hunter" not in analyse("none", {})[1])
check("package: passwords masked", b"Hunter3" not in content and b"Hunter2" not in content)

print("ALL CHECKS PASSED" if not FAILED else "CHECKS FAILED")
sys.exit(1 if FAILED else 0)
