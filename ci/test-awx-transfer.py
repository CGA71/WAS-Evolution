#!/usr/bin/env python3
"""
ci/awx/awx-transfer.py against two fake AWX (standard library only):

  1. AWX A holds a project, an inventory with a source, a static inventory,
     job templates (survey with a password, credentials, labels), a nested
     workflow and a workflow with an approval, a project update, success,
     failure and always links, and a schedule.
  2. export from A; dry run on B changes nothing on B;
  3. import on B (another branch for the project, schedules replayed);
     exported back from B, the objects are A's;
  4. a replay on B changes nothing;
  5. a node added by hand on B is removed by the replay;
  6. --no-survey removes and disables the surveys.

    python3 ci/test-awx-transfer.py
"""

import json
import os
import re
import subprocess
import sys
import tempfile
import threading
import urllib.parse
from http.server import BaseHTTPRequestHandler, HTTPServer

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.path.join(HERE, "awx", "awx-transfer.py")

SCHEMA = {
    "organizations": ["name", "description"],
    "credential_types": ["name", "description", "kind", "inputs", "injectors"],
    "credentials": ["name", "credential_type", "organization", "inputs"],
    "execution_environments": ["name", "image", "pull", "description", "organization", "credential"],
    "projects": ["name", "description", "organization", "scm_type", "scm_url", "scm_branch",
                 "credential", "default_environment", "scm_update_on_launch", "allow_override"],
    "inventories": ["name", "description", "organization", "variables", "kind"],
    "inventory_sources": ["name", "inventory", "source", "source_project", "source_path",
                          "overwrite", "update_on_launch", "credential", "execution_environment"],
    "job_templates": ["name", "description", "job_type", "inventory", "project", "playbook",
                      "execution_environment", "extra_vars", "ask_variables_on_launch",
                      "ask_credential_on_launch", "ask_job_type_on_launch", "survey_enabled",
                      "become_enabled", "verbosity", "timeout"],
    "workflow_job_templates": ["name", "description", "organization", "inventory", "extra_vars",
                               "survey_enabled", "ask_variables_on_launch"],
    "workflow_job_template_nodes": ["workflow_job_template", "unified_job_template", "identifier",
                                    "extra_data", "inventory", "all_parents_must_converge",
                                    "job_type", "limit"],
    "workflow_approval_templates": ["name", "description", "timeout"],
    "hosts": ["name", "description", "enabled", "variables", "inventory"],
    "groups": ["name", "description", "variables", "inventory"],
    "schedules": ["name", "description", "rrule", "enabled", "extra_data", "unified_job_template"],
    "labels": ["name", "organization"],
    "project_updates": [],
}
REFS = {
    "credentials": {"credential_type": "credential_types", "organization": "organizations"},
    "execution_environments": {"organization": "organizations", "credential": "credentials"},
    "projects": {"organization": "organizations", "credential": "credentials",
                 "default_environment": "execution_environments"},
    "inventories": {"organization": "organizations"},
    "inventory_sources": {"inventory": "inventories", "source_project": "projects",
                          "credential": "credentials", "execution_environment": "execution_environments"},
    "job_templates": {"inventory": "inventories", "project": "projects",
                      "execution_environment": "execution_environments", "organization": "organizations"},
    "workflow_job_templates": {"organization": "organizations", "inventory": "inventories"},
    "workflow_job_template_nodes": {"inventory": "inventories"},
}
DEFAULTS = {
    "job_templates": {"job_type": "run", "extra_vars": "", "survey_enabled": False, "verbosity": 0,
                      "timeout": 0, "become_enabled": False, "ask_variables_on_launch": False,
                      "ask_credential_on_launch": False, "ask_job_type_on_launch": False},
    "workflow_job_templates": {"extra_vars": "", "survey_enabled": False,
                               "ask_variables_on_launch": False},
    "workflow_job_template_nodes": {"extra_data": {}, "all_parents_must_converge": False,
                                    "job_type": None, "limit": None, "inventory": None},
    "hosts": {"enabled": True, "variables": "", "description": ""},
    "groups": {"variables": "", "description": ""},
    "inventories": {"variables": "", "kind": "", "description": ""},
    "schedules": {"enabled": True, "extra_data": {}, "description": ""},
}
UJT_TYPE = {"job_templates": "job", "workflow_job_templates": "workflow_job",
            "projects": "project_update", "inventory_sources": "inventory_update",
            "workflow_approval_templates": "workflow_approval"}


class FakeAWX(object):
    def __init__(self):
        self.data = {k: {} for k in SCHEMA}
        self.next_id = 1
        self.rel = {}       # (coll, id, sub) -> set of ids
        self.surveys = {}   # (coll, id) -> spec
        self.lock = threading.Lock()

    def new(self, coll, **fields):
        oid = self.next_id
        self.next_id += 1
        obj = dict(DEFAULTS.get(coll, {}))
        obj.update(fields)
        obj.update({"id": oid, "created": "2026-01-01", "modified": "2026-01-01"})
        if coll == "workflow_job_template_nodes":
            for l in ("success_nodes", "failure_nodes", "always_nodes"):
                obj.setdefault(l, [])
        if coll == "job_templates" and obj.get("project"):
            obj["organization"] = self.data["projects"][obj["project"]].get("organization")
        self.data[coll][oid] = obj
        return obj

    def find(self, oid):
        for coll, objs in self.data.items():
            if oid in objs:
                return coll, objs[oid]
        return None, None

    def view(self, coll, obj):
        out = dict(obj)
        out["url"] = "/api/v2/%s/%s/" % (coll, obj["id"])
        out.setdefault("status", "never updated")
        sf = {}
        for f, rc in REFS.get(coll, {}).items():
            if obj.get(f):
                r = self.data[rc][obj[f]]
                sf[f] = {"id": r["id"], "name": r["name"]}
                if rc == "credentials":
                    sf[f]["credential_type_id"] = r["credential_type"]
        if coll == "workflow_job_template_nodes" and obj.get("unified_job_template"):
            uc, u = self.find(obj["unified_job_template"])
            sf["unified_job_template"] = {"id": u["id"], "name": u["name"],
                                          "unified_job_type": UJT_TYPE[uc]}
        out["summary_fields"] = sf
        return out


def make_handler(awx):
    class H(BaseHTTPRequestHandler):
        def log_message(self, *a):
            pass

        def send(self, code, body=None):
            raw = json.dumps(body).encode() if body is not None else b""
            self.send_response(code)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(raw)))
            self.end_headers()
            self.wfile.write(raw)

        def body(self):
            n = int(self.headers.get("Content-Length") or 0)
            return json.loads(self.rfile.read(n)) if n else {}

        def parts(self):
            u = urllib.parse.urlparse(self.path)
            p = u.path[len("/api/v2/"):].strip("/").split("/") if u.path.startswith("/api/v2/") else []
            q = dict(urllib.parse.parse_qsl(u.query))
            return [x for x in p if x], q

        def listing(self, coll, objs, q):
            objs = list(objs)
            for k, v in q.items():
                if k in ("page_size", "page"):
                    continue
                objs = [o for o in objs if str(o.get(k)) == v]
            objs.sort(key=lambda o: o["id"])
            size = int(q.get("page_size", 25))
            page = int(q.get("page", 1))
            chunk = objs[(page - 1) * size:page * size]
            nxt = None
            if page * size < len(objs):
                qq = dict(q, page=str(page + 1))
                nxt = "/api/v2/%s/?%s" % ("/".join(self.parts()[0]), urllib.parse.urlencode(qq))
            return {"count": len(objs), "next": nxt,
                    "results": [awx.view(coll, o) for o in chunk]}

        def do_OPTIONS(self):
            p, _ = self.parts()
            post = {f: {"type": "field"} for f in SCHEMA.get(p[0], [])}
            post["id"] = {"read_only": True}
            self.send(200, {"actions": {"POST": post}})

        def do_GET(self):
            with awx.lock:
                self.get()

        def do_POST(self):
            with awx.lock:
                self.post()

        def do_PATCH(self):
            with awx.lock:
                p, _ = self.parts()
                obj = awx.data[p[0]][int(p[1])]
                for k, v in self.body().items():
                    if k in SCHEMA[p[0]]:
                        obj[k] = v
                self.send(200, awx.view(p[0], obj))

        def do_DELETE(self):
            with awx.lock:
                p, _ = self.parts()
                if p[-1] == "survey_spec":
                    awx.surveys.pop((p[0], int(p[1])), None)
                    return self.send(204)
                oid = int(p[1])
                del awx.data[p[0]][oid]
                for n in awx.data["workflow_job_template_nodes"].values():
                    for l in ("success_nodes", "failure_nodes", "always_nodes"):
                        if oid in n[l]:
                            n[l].remove(oid)
                self.send(204)

        def get(self):
            p, q = self.parts()
            if p == ["ping"]:
                return self.send(200, {"version": "fake"})
            coll = p[0]
            if len(p) == 1:
                return self.send(200, self.listing(coll, awx.data[coll].values(), q))
            oid = int(p[1])
            if len(p) == 2:
                if oid not in awx.data[coll]:
                    return self.send(404, {"detail": "Not found."})
                return self.send(200, awx.view(coll, awx.data[coll][oid]))
            sub = p[2]
            if sub == "survey_spec":
                return self.send(200, awx.surveys.get((coll, oid), {}))
            if sub == "workflow_nodes":
                objs = [n for n in awx.data["workflow_job_template_nodes"].values()
                        if n["workflow_job_template"] == oid]
                return self.send(200, self.listing("workflow_job_template_nodes", objs, q))
            child = {"credentials": "credentials", "labels": "labels",
                     "inventory_sources": "inventory_sources", "hosts": "hosts",
                     "groups": "groups", "children": "groups"}[sub]
            if coll == "inventories" and sub in ("inventory_sources", "hosts", "groups"):
                objs = [o for o in awx.data[child].values() if o.get("inventory") == oid]
            else:
                ids = awx.rel.get((coll, oid, sub), set())
                objs = [awx.data[child][i] for i in ids if i in awx.data[child]]
            return self.send(200, self.listing(child, objs, q))

        def post(self):
            p, _ = self.parts()
            b = self.body()
            coll = p[0]
            if len(p) == 1:
                obj = awx.new(coll, **{k: v for k, v in b.items() if k in SCHEMA[coll]})
                return self.send(201, awx.view(coll, obj))
            oid = int(p[1])
            sub = p[2]
            if sub == "survey_spec":
                awx.surveys[(coll, oid)] = b
                return self.send(200)
            if sub == "update":
                u = awx.new("project_updates", name="upd", status="successful")
                return self.send(202, {"project_update": u["id"], "id": u["id"]})
            if sub == "workflow_nodes":
                obj = awx.new("workflow_job_template_nodes", workflow_job_template=oid,
                              **{k: v for k, v in b.items()
                                 if k in SCHEMA["workflow_job_template_nodes"]})
                return self.send(201, awx.view("workflow_job_template_nodes", obj))
            if sub in ("hosts", "groups") and coll == "inventories":
                obj = awx.new(sub, inventory=oid, **{k: v for k, v in b.items() if k in SCHEMA[sub]})
                return self.send(201, awx.view(sub, obj))
            if sub == "schedules":
                obj = awx.new("schedules", unified_job_template=oid,
                              **{k: v for k, v in b.items() if k in SCHEMA["schedules"]})
                return self.send(201, awx.view("schedules", obj))
            if sub in ("success_nodes", "failure_nodes", "always_nodes"):
                n = awx.data[coll][oid]
                if b.get("disassociate"):
                    n[sub].remove(b["id"])
                elif b["id"] not in n[sub]:
                    n[sub].append(b["id"])
                return self.send(204)
            if sub == "create_approval_template":
                n = awx.data[coll][oid]
                cur = n.get("unified_job_template")
                if cur and cur in awx.data["workflow_approval_templates"]:
                    awx.data["workflow_approval_templates"][cur].update(b)
                else:
                    a = awx.new("workflow_approval_templates", **b)
                    n["unified_job_template"] = a["id"]
                return self.send(201, {})
            if sub == "labels" and "name" in b:
                hit = [l for l in awx.data["labels"].values()
                       if l["name"] == b["name"] and l["organization"] == b["organization"]]
                lab = hit[0] if hit else awx.new("labels", name=b["name"], organization=b["organization"])
                awx.rel.setdefault((coll, oid, sub), set()).add(lab["id"])
                return self.send(201, {})
            s = awx.rel.setdefault((coll, oid, sub), set())
            if b.get("disassociate"):
                s.discard(b["id"])
            else:
                s.add(b["id"])
            return self.send(204)
    return H


def serve(awx):
    srv = HTTPServer(("127.0.0.1", 0), make_handler(awx))
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    return srv, "http://127.0.0.1:%d/api/v2" % srv.server_address[1]


def seed_common(a):
    org = a.new("organizations", name="Default")
    machine = a.new("credential_types", name="Machine", kind="ssh", managed=True, inputs={}, injectors={})
    a.new("credentials", name="ServeurAIX (ansible)", credential_type=machine["id"],
          organization=org["id"])
    return org


def seed_a(a):
    org = seed_common(a)
    wasct = a.new("credential_types", name="WAS administrative user", kind="cloud",
                  description="wsadmin", inputs={"fields": [{"id": "was_admin_user"}]},
                  injectors={"extra_vars": {"was_admin_user": "{{ was_admin_user }}"}})
    wascred = a.new("credentials", name="WAS admin", credential_type=wasct["id"], organization=org["id"])
    machine = [c for c in a.data["credentials"].values() if c["name"] == "ServeurAIX (ansible)"][0]
    ee = a.new("execution_environments", name="AWX EE", image="quay.io/ansible/awx-ee:24.6.1",
               pull="missing")
    prj = a.new("projects", name="WAS Evolution", organization=org["id"], scm_type="git",
                scm_url="https://github.com/CGA71/WAS-Evolution.git", scm_branch="features",
                default_environment=ee["id"], scm_update_on_launch=False, allow_override=False)
    inv = a.new("inventories", name="WAS AIX", organization=org["id"])
    a.new("inventory_sources", name="WAS AIX from the project", inventory=inv["id"], source="scm",
          source_project=prj["id"], source_path="inventories/aix", overwrite=True, update_on_launch=True)
    st = a.new("inventories", name="Static", organization=org["id"], variables="---\na: 1\n")
    h1 = a.new("hosts", name="h1", inventory=st["id"], variables="ip: 1")
    h2 = a.new("hosts", name="h2", inventory=st["id"])
    g1 = a.new("groups", name="dmgr", inventory=st["id"])
    g2 = a.new("groups", name="all_was", inventory=st["id"])
    a.rel[("groups", g1["id"], "hosts")] = {h1["id"]}
    a.rel[("groups", g2["id"], "hosts")] = {h2["id"]}
    a.rel[("groups", g2["id"], "children")] = {g1["id"]}

    def jt(name, playbook, **kw):
        o = a.new("job_templates", name=name, project=prj["id"], inventory=inv["id"],
                  playbook=playbook, execution_environment=ee["id"], **kw)
        a.rel[("job_templates", o["id"], "credentials")] = {machine["id"]}
        return o
    j1 = jt("WAS AIX - 1. Install", "a.yml", extra_vars="---\nx: 1\n", survey_enabled=True,
            ask_job_type_on_launch=True)
    a.rel[("job_templates", j1["id"], "credentials")].add(wascred["id"])
    lab = a.new("labels", name="was", organization=org["id"])
    a.rel[("job_templates", j1["id"], "labels")] = {lab["id"]}
    a.surveys[("job_templates", j1["id"])] = {"name": "f", "description": "", "spec": [
        {"variable": "was_environment", "type": "text", "default": "DEV01", "required": True},
        {"variable": "pw", "type": "password", "default": "$encrypted$", "required": False}]}
    j2 = jt("WAS AIX - 2. Config", "b.yml")
    jt("WAS AIX - Log cleanup", "c.yml")              # only through --project
    a.new("job_templates", name="On the static inventory", project=prj["id"],
          inventory=st["id"], playbook="d.yml")
    a.new("inventories", name="Unused", organization=org["id"])
    inner = a.new("workflow_job_templates", name="Inner", organization=org["id"])
    a.new("workflow_job_template_nodes", workflow_job_template=inner["id"],
          unified_job_template=j2["id"], identifier="inner-1")
    outer = a.new("workflow_job_templates", name="Outer", organization=org["id"],
                  inventory=inv["id"], survey_enabled=True)
    a.surveys[("workflow_job_templates", outer["id"])] = {"name": "w", "description": "", "spec": [
        {"variable": "was_environment", "type": "text", "default": "", "required": True}]}
    N = lambda ident, ujt=None, **kw: a.new("workflow_job_template_nodes",
                                            workflow_job_template=outer["id"],
                                            unified_job_template=ujt, identifier=ident, **kw)
    n1 = N("n1-sync", prj["id"])
    n2 = N("n2-install", j1["id"], extra_data={"k": "v"}, limit="dmgr")
    n3 = N("n3-inner", inner["id"])
    appr = a.new("workflow_approval_templates", name="Go?", description="ok", timeout=600)
    n4 = N("n4-approve", appr["id"])
    n5 = N("n5-on-failure", j2["id"])
    n1["success_nodes"] = [n2["id"]]
    n2["success_nodes"] = [n3["id"]]
    n2["failure_nodes"] = [n5["id"]]
    n3["always_nodes"] = [n4["id"]]
    a.new("schedules", name="nightly", rrule="DTSTART:20260101T010000Z RRULE:FREQ=DAILY",
          unified_job_template=j1["id"], extra_data={"was_environment": "DEV01"})


def run(api, *args, expect=0):
    env = dict(os.environ, AWX_API=api, AWX_PASSWORD="x", AWX_USER="admin")
    env.pop("AWX_TOKEN_FILE", None)
    r = subprocess.run([sys.executable, SCRIPT] + list(args), env=env,
                       stdout=subprocess.PIPE, stderr=subprocess.STDOUT, universal_newlines=True)
    if r.returncode != expect:
        print(r.stdout)
        raise SystemExit("exit %s, expected %s: %s" % (r.returncode, expect, " ".join(args)))
    return r.stdout


def comparable(doc):
    d = json.loads(json.dumps(doc))
    for k in ("source", "exported_at"):
        d.pop(k)
    for p in d["projects"]:
        p.pop("scm_branch")
    for jt in d["job_templates"]:
        jt["credentials"] = [c for c in jt["credentials"] if c["name"] != "WAS admin"]
        if jt.get("survey_spec"):
            for q in jt["survey_spec"]["spec"]:
                if q["variable"] == "pw":
                    q["default"] = ""
    d["credentials"] = [c for c in d["credentials"] if c["name"] != "WAS admin"]
    # its type is exported only through a credential of that type, and the
    # credential is not on B: checked apart
    d["credential_types"] = []
    return d


def counts(out):
    m = re.search(r"created (\d+), updated (\d+), unchanged (\d+), nodes removed (\d+)", out)
    return tuple(int(x) for x in m.groups())


def main():
    fails = []

    def check(cond, msg):
        print(("   ok    " if cond else "   FAIL  ") + msg)
        if not cond:
            fails.append(msg)

    A, B = FakeAWX(), FakeAWX()
    seed_a(A)
    seed_common(B)
    sa, api_a = serve(A)
    sb, api_b = serve(B)
    tmp = tempfile.mkdtemp()
    f1, f2 = os.path.join(tmp, "a.json"), os.path.join(tmp, "b.json")
    sel = ["--project", "WAS Evolution", "--workflow", "Outer"]

    out = run(api_a, "export", "-o", f1, *sel)
    doc = json.load(open(f1))
    check(len(doc["job_templates"]) == 4, "export: the 4 job templates of the project")
    check([w["name"] for w in doc["workflow_job_templates"]] == ["Inner", "Outer"],
          "export: the nested workflow comes before the one that runs it")
    check(len(doc["workflow_job_templates"][1]["nodes"]) == 5, "export: the 5 nodes of Outer")
    check(doc["credential_types"][0]["name"] == "WAS administrative user"
          and len(doc["credential_types"]) == 1, "export: the custom credential type, not Machine")
    check(not any(i["name"] == "Unused" for i in doc["inventories"]),
          "export: an inventory nothing uses is not exported")
    check("$encrypted$" not in json.dumps(doc), "export: no $encrypted$ in the file")
    check("WARN" in out, "export: the secret survey default is reported")
    objs = [o for k in ("projects", "inventories", "job_templates", "workflow_job_templates",
                        "execution_environments", "schedules") for o in doc[k]]
    objs += [n for w in doc["workflow_job_templates"] for n in w["nodes"]]
    check(objs and not any(set(o) & {"id", "created", "summary_fields", "related"} for o in objs),
          "export: no id, no created, no summary_fields")

    before = json.dumps(B.data, sort_keys=True)
    out = run(api_b, "import", f1, "--dry-run", "--schedules")
    check(json.dumps(B.data, sort_keys=True) == before, "dry run: B unchanged")
    check("would" not in out and "created" in out, "dry run: says what it would create")

    out = run(api_b, "import", f1, "--project-branch", "WAS Evolution=fab", "--schedules")
    check("WAS admin" in out and "does not exist on the target" in out,
          "import: the missing credential is reported")
    prj = [p for p in B.data["projects"].values() if p["name"] == "WAS Evolution"][0]
    check(prj["scm_branch"] == "fab", "import: the project on the branch asked")
    check(len(B.data["project_updates"]) == 1, "import: the project synced")
    check(len(B.data["schedules"]) == 1, "import: the schedule replayed")
    g = {x["name"]: x for x in B.data["groups"].values()}
    hn = {x["id"]: x["name"] for x in B.data["hosts"].values()}
    check(set(hn.values()) == {"h1", "h2"}
          and {hn[i] for i in B.rel.get(("groups", g["dmgr"]["id"], "hosts"), ())} == {"h1"}
          and B.rel.get(("groups", g["all_was"]["id"], "children")) == {g["dmgr"]["id"]},
          "import: the static inventory's hosts, groups and children")
    ct = [t for t in B.data["credential_types"].values() if t["name"] == "WAS administrative user"]
    check(ct and ct[0]["injectors"] == doc["credential_types"][0]["injectors"],
          "import: the custom credential type created")
    out = run(api_b, "export", "-o", f2, *sel)
    da, db = comparable(json.load(open(f1))), comparable(json.load(open(f2)))
    if da != db:
        for k in da:
            if da[k] != db.get(k):
                print("   diff in", k)
                print("   A", json.dumps(da[k], sort_keys=True)[:1500])
                print("   B", json.dumps(db.get(k), sort_keys=True)[:1500])
    check(da == db, "round trip: exported back from B, the objects are A's")

    out = run(api_b, "import", f1, "--project-branch", "WAS Evolution=fab", "--schedules")
    c = counts(out)
    check(c[0] == 0 and c[1] == 0 and c[3] == 0 and "node +" not in out
          and "survey  " not in out and "credential +" not in out,
          "replay: nothing changes (created %d, updated %d, removed %d)" % (c[0], c[1], c[3]))

    outer = [w for w in B.data["workflow_job_templates"].values() if w["name"] == "Outer"][0]
    B.new("workflow_job_template_nodes", workflow_job_template=outer["id"], identifier="by-hand")
    out = run(api_b, "import", f1, "--project-branch", "WAS Evolution=fab")
    check(counts(out)[3] == 1 and not any(n.get("identifier") == "by-hand" for n in
                                          B.data["workflow_job_template_nodes"].values()),
          "replay: a node added by hand is removed")

    out = run(api_b, "import", f1, "--project-branch", "WAS Evolution=fab", "--no-survey")
    jts = [j for j in B.data["job_templates"].values() if j["name"] == "WAS AIX - 1. Install"]
    check(not jts[0]["survey_enabled"] and ("job_templates", jts[0]["id"]) not in B.surveys
          and ("workflow_job_templates", outer["id"]) not in B.surveys,
          "--no-survey: surveys removed and disabled")

    run(api_b, "import", f1, "--map", "project:WAS Evolution=WAS Evolution fab",
        "--project-branch", "WAS Evolution fab=fab")
    renamed = [p for p in B.data["projects"].values() if p["name"] == "WAS Evolution fab"]
    jt = [j for j in B.data["job_templates"].values() if j["name"] == "WAS AIX - 2. Config"][0]
    check(renamed and jt["project"] == renamed[0]["id"],
          "--map: the project renamed, the job templates point to it")

    out = run(api_a, "export", "-o", f1, expect=1)
    check("nothing asked" in out, "export: refused when nothing is asked")
    sa.shutdown()
    sb.shutdown()
    print()
    if fails:
        print("%d check(s) failed" % len(fails))
        sys.exit(1)
    print("all checks passed")


if __name__ == "__main__":
    main()
