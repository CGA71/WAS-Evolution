#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
Export AWX objects to a JSON file, and replay that file on another AWX.

    python3 ci/awx/awx-transfer.py export -o awx.json --project "WAS Evolution"
    python3 ci/awx/awx-transfer.py export -o awx.json --workflow "WAS AIX - cell on ServeurAIX"
    python3 ci/awx/awx-transfer.py export -o awx.json --all-workflows
    python3 ci/awx/awx-transfer.py import awx.json --dry-run
    python3 ci/awx/awx-transfer.py import awx.json --project-branch "WAS Evolution=fab"

EN - WHAT IS EXPORTED. What is asked (a project, workflows, job templates)
and everything it needs: the job templates and workflows a workflow runs
(nested ones too), their projects, inventories (their sources, and for an
inventory with no source its hosts and groups), execution environments,
custom credential types, labels, surveys, the workflow graph (nodes, links,
approvals) and the schedules. A project exported with --project brings every
job template that uses it.

Everything is written BY NAME, never by id: ids differ from one AWX to the
other. The import finds each object by name and patches it, or creates it, so
a replay changes nothing.

CREDENTIALS ARE NEVER EXPORTED: AWX does not give their secrets back. The file
lists the ones referenced (name and type); they must exist on the target AWX,
created by hand - the import says which are missing and attaches the others.
The same goes for organizations. Password defaults of a survey come back from
AWX as $encrypted$: they are emptied, with a warning.

The import makes the target equal to the file for what the file holds: a
workflow graph is rebuilt node by node (matched by their identifier), and
nodes the file does not have are REMOVED. Nothing outside the file is touched.
--dry-run reads only and says what would change.

FR - CE QUI EST EXPORTE. Ce qui est demande (un projet, des workflows, des
job templates) et tout ce dont il a besoin : templates et workflows lances
par un workflow (imbriques compris), projets, inventaires (leurs sources, et
pour un inventaire sans source ses hotes et groupes), environnements
d'execution, types de credential personnalises, labels, surveys, le graphe
des workflows (noeuds, liens, approbations) et les planifications.

Tout est ecrit PAR NOM, jamais par id. L'import retrouve chaque objet par son
nom et le met a jour, ou le cree : un rejeu ne change rien.

LES CREDENTIALS NE SONT JAMAIS EXPORTEES (AWX ne rend pas leurs secrets) :
elles doivent exister sur l'AWX cible, l'import dit lesquelles manquent. Idem
pour les organisations. Les noeuds d'un workflow absents du fichier sont
SUPPRIMES sur la cible. --dry-run ne fait que lire.

Connection, as the other scripts of ci/awx:
    AWX_API          https://<awx>/api/v2                    (required)
    AWX_TOKEN_FILE   file holding a personal access token    (preferred)
    AWX_USER         without a token, its password is asked  (default admin)
    AWX_NETRC_FILE   a netrc written by the caller (apply-all.sh): no prompt
    AWX_CA_FILE      CA certificate to verify AWX; without it, not verified
AWX is reached directly, never through the site's HTTP proxy (504).

Python 3.6+, standard library only.
"""

import argparse
import base64
import datetime
import getpass
import json
import os
import ssl
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

FORMAT = "was-evolution-awx-export/1"

# kind -> API collection
COLL = {
    "organization": "organizations",
    "credential_type": "credential_types",
    "credential": "credentials",
    "execution_environment": "execution_environments",
    "project": "projects",
    "inventory": "inventories",
    "inventory_source": "inventory_sources",
    "job_template": "job_templates",
    "workflow_job_template": "workflow_job_templates",
}

# The reference fields of each kind: field -> kind it points to.
REFS = {
    "execution_environment": {"organization": "organization", "credential": "credential"},
    "project": {"organization": "organization", "credential": "credential",
                "default_environment": "execution_environment",
                "signature_validation_credential": "credential"},
    "inventory": {"organization": "organization"},
    "inventory_source": {"source_project": "project", "credential": "credential",
                         "execution_environment": "execution_environment"},
    "job_template": {"project": "project", "inventory": "inventory",
                     "execution_environment": "execution_environment",
                     "organization": "organization", "webhook_credential": "credential"},
    "workflow_job_template": {"organization": "organization", "inventory": "inventory",
                              "webhook_credential": "credential"},
    "node": {"inventory": "inventory", "execution_environment": "execution_environment"},
    "schedule": {"inventory": "inventory", "execution_environment": "execution_environment"},
}

# Never copied: identity, links, computed state, and what is handled apart.
DROP = {
    "id", "type", "url", "related", "summary_fields", "created", "modified",
    "status", "last_job_run", "last_job_failed", "next_job_run", "last_updated",
    "last_update_failed", "scm_revision", "local_path", "custom_virtualenv",
    "has_active_failures", "total_hosts", "hosts_with_active_failures",
    "total_groups", "has_inventory_sources", "total_inventory_sources",
    "inventory_sources_with_failures", "pending_deletion", "next_schedule",
    "workflow_job_template", "unified_job_template", "success_nodes",
    "failure_nodes", "always_nodes", "credentials", "labels", "inventory_source",
    "source_project_update", "dtstart", "dtend", "timezone", "until",
    "managed", "managed_by_tower", "webhook_key", "last_job",
    "last_job_host_summary", "ansible_facts_modified", "insights_system_id",
}

# ujt type in a workflow node's summary -> kind
UJT_KIND = {"job": "job_template", "workflow_job": "workflow_job_template",
            "project_update": "project", "inventory_update": "inventory_source",
            "workflow_approval": "approval"}
LINKS = ("success_nodes", "failure_nodes", "always_nodes")


def say(msg):
    print("\n== %s" % msg)


def ok(msg):
    print("   ok    %s" % msg)


def note(msg):
    print("   --    %s" % msg)


def warn(msg):
    print("   WARN  %s" % msg)


def die(msg):
    print("   FAIL  %s" % msg, file=sys.stderr)
    sys.exit(1)


# ---------------------------------------------------------------------------
# The API
# ---------------------------------------------------------------------------
class AWX(object):
    def __init__(self, api, dry_run=False):
        self.api = api.rstrip("/")
        self.dry = dry_run
        self.headers = {"Content-Type": "application/json", "Accept": "application/json"}
        token_file = os.environ.get("AWX_TOKEN_FILE")
        if token_file:
            try:
                with open(token_file) as f:
                    token = "".join(f.read().split())
            except OSError as e:
                die("cannot read AWX_TOKEN_FILE (%s): %s" % (token_file, e))
            self.headers["Authorization"] = "Bearer " + token
        else:
            user = os.environ.get("AWX_USER", "admin")
            pw = os.environ.get("AWX_PASSWORD")      # tests only
            netrc_file = os.environ.get("AWX_NETRC_FILE")
            if pw is None and netrc_file:
                # written by the calling script (apply-all.sh): the password
                # typed once for the whole run
                import netrc
                host = urllib.parse.urlsplit(self.api).hostname
                try:
                    auth = netrc.netrc(netrc_file).authenticators(host)
                except (OSError, netrc.NetrcParseError) as e:
                    die("cannot read AWX_NETRC_FILE (%s): %s" % (netrc_file, e))
                if auth:
                    user, pw = auth[0], auth[2]
            if pw is None:
                pw = getpass.getpass("AWX password for %s: " % user)
            raw = ("%s:%s" % (user, pw)).encode("utf-8")
            self.headers["Authorization"] = "Basic " + base64.b64encode(raw).decode("ascii")
        handlers = [urllib.request.ProxyHandler({})]          # direct, never the proxy
        if self.api.startswith("https"):
            ca = os.environ.get("AWX_CA_FILE")
            ctx = ssl.create_default_context(cafile=ca) if ca else ssl._create_unverified_context()
            handlers.append(urllib.request.HTTPSHandler(context=ctx))
        self.opener = urllib.request.build_opener(*handlers)
        self._options = {}
        self._fake = 0

    def url(self, path):
        if path.startswith("http"):
            return path
        if path.startswith("/api/v2"):
            path = path[len("/api/v2"):]
        return self.api + "/" + path.lstrip("/")

    def call(self, method, path, body=None, ok_codes=(200, 201, 202, 204)):
        data = json.dumps(body).encode("utf-8") if body is not None else None
        req = urllib.request.Request(self.url(path), data=data, method=method,
                                     headers=self.headers)
        try:
            resp = self.opener.open(req, timeout=120)
            raw = resp.read()
            code = resp.getcode()
        except urllib.error.HTTPError as e:
            raw, code = e.read(), e.code
        except urllib.error.URLError as e:
            die("cannot reach %s: %s" % (self.api, e.reason))
        text = raw.decode("utf-8", "replace") if raw else ""
        if code not in ok_codes:
            die("%s %s -> HTTP %s: %s" % (method, path, code, text[:600]))
        return json.loads(text) if text.strip() else {}

    def get(self, path):
        return self.call("GET", path)

    def write(self, method, path, body=None):
        """A change: not sent in dry run."""
        if self.dry:
            return {}
        return self.call(method, path, body)

    def fake_id(self):
        self._fake -= 1
        return self._fake

    def all(self, path, **query):
        query.setdefault("page_size", 200)
        sep = "&" if "?" in path else "?"
        nxt = path + sep + urllib.parse.urlencode(query)
        out = []
        while nxt:
            page = self.get(nxt)
            out.extend(page.get("results", []))
            nxt = page.get("next")
        return out

    def post_fields(self, collection):
        """The fields a POST on this collection accepts (OPTIONS)."""
        if collection not in self._options:
            opts = self.call("OPTIONS", collection + "/")
            fields = (opts.get("actions") or {}).get("POST") or {}
            self._options[collection] = set(k for k, v in fields.items()
                                            if not (isinstance(v, dict) and v.get("read_only")))
        return self._options[collection]


def ref_of(obj, field, kind):
    """{"type", "name"} of what obj.field points to, from its summary."""
    if not obj.get(field):
        return None
    s = (obj.get("summary_fields") or {}).get(field) or {}
    name = s.get("name")
    if name is None:
        return None
    r = {"type": kind, "name": name}
    if kind == "credential" and s.get("credential_type_id"):
        r["credential_type_id"] = s["credential_type_id"]
    return r


def strip(obj, kind):
    """The object's own fields, references turned into names."""
    out = {}
    refs = REFS.get(kind, {})
    for k, v in obj.items():
        if k in DROP:
            continue
        if k in refs:
            out[k] = ref_of(obj, k, refs[k])
        else:
            out[k] = v
    return out


def clean_survey(spec, where):
    if not spec or not spec.get("spec"):
        return None
    for q in spec.get("spec", []):
        if q.get("default") == "$encrypted$":
            warn("%s: the default of the password question \"%s\" is secret, emptied"
                 % (where, q.get("variable")))
            q["default"] = ""
    return spec


# ---------------------------------------------------------------------------
# Export
# ---------------------------------------------------------------------------
class Exporter(object):
    def __init__(self, awx):
        self.awx = awx
        self.cache = {}          # (kind, id) -> object
        self.order = {k: [] for k in COLL}
        self.cred_types = {}     # id -> object
        self.notes = []

    def obj(self, kind, oid):
        key = (kind, oid)
        if key not in self.cache:
            self.cache[key] = self.awx.get("%s/%s/" % (COLL[kind], oid))
        return self.cache[key]

    def find(self, kind, name):
        hits = [r for r in self.awx.all(COLL[kind] + "/", name=name) if r.get("name") == name]
        if not hits:
            die("no %s named \"%s\"" % (kind.replace("_", " "), name))
        if len(hits) > 1:
            warn("%d %ss named \"%s\": the first (id %s) is exported"
                 % (len(hits), kind.replace("_", " "), name, hits[0]["id"]))
        self.cache[(kind, hits[0]["id"])] = hits[0]
        return hits[0]["id"]

    def add(self, kind, oid):
        """Mark an object and, before it, what it needs."""
        if oid is None or oid in self.order[kind]:
            return
        o = self.obj(kind, oid)
        if kind in ("organization", "credential"):
            if kind == "credential":
                self.add_cred_type(o.get("credential_type"))
            self.order[kind].append(oid)
            return
        self.order[kind].append(oid)        # first: cycles stop here
        for field, rk in REFS.get(kind, {}).items():
            self.add(rk, o.get(field))
        if kind == "job_template":
            for c in self.awx.all("job_templates/%s/credentials/" % oid):
                self.cache[("credential", c["id"])] = c
                self.add("credential", c["id"])
        if kind == "inventory":
            for s in self.awx.all("inventories/%s/inventory_sources/" % oid):
                self.cache[("inventory_source", s["id"])] = s
                self.add("inventory_source", s["id"])
        if kind == "workflow_job_template":
            for n in self.awx.all("workflow_job_templates/%s/workflow_nodes/" % oid):
                u = (n.get("summary_fields") or {}).get("unified_job_template") or {}
                k = UJT_KIND.get(u.get("unified_job_type"))
                if k and k != "approval":
                    self.add(k, u.get("id"))
                for field, rk in REFS["node"].items():
                    self.add(rk, n.get(field))
                for c in self.awx.all("workflow_job_template_nodes/%s/credentials/" % n["id"]):
                    self.cache[("credential", c["id"])] = c
                    self.add("credential", c["id"])
        if kind == "inventory_source":
            self.add("inventory", o.get("inventory"))
        # the order of the file is the order of creation: what is needed first
        self.order[kind].remove(oid)
        self.order[kind].append(oid)

    def add_cred_type(self, tid):
        if tid and tid not in self.cred_types:
            self.cred_types[tid] = self.awx.get("credential_types/%s/" % tid)

    def project_users(self, pid):
        for jt in self.awx.all("job_templates/", project=pid):
            self.cache[("job_template", jt["id"])] = jt
            self.add("job_template", jt["id"])

    # -- serialise --------------------------------------------------------
    def cred_type_name(self, tid):
        self.add_cred_type(tid)
        t = self.cred_types.get(tid) or {}
        return t.get("name")

    def schedules(self, kind, oid, owner_ref):
        out = []
        for s in self.awx.all("schedules/", unified_job_template=oid):
            d = strip(s, "schedule")
            d["unified_job_template"] = owner_ref
            out.append(d)
        return out

    def build(self, with_schedules=True):
        doc = {"format": FORMAT,
               "exported_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
               "source": self.awx.api,
               "organizations": [], "credential_types": [], "credentials": [],
               "execution_environments": [], "projects": [], "inventories": [],
               "job_templates": [], "workflow_job_templates": [], "schedules": []}
        for oid in self.order["organization"]:
            doc["organizations"].append(self.obj("organization", oid)["name"])
        for oid in self.order["credential"]:
            c = self.obj("credential", oid)
            doc["credentials"].append({"name": c["name"],
                                       "credential_type": self.cred_type_name(c.get("credential_type")),
                                       "organization": ref_of(c, "organization", "organization")})
        for t in self.cred_types.values():
            if t.get("managed") or t.get("managed_by_tower"):
                continue
            doc["credential_types"].append({k: t.get(k) for k in
                                            ("name", "description", "kind", "inputs", "injectors")})
        for oid in self.order["execution_environment"]:
            doc["execution_environments"].append(strip(self.obj("execution_environment", oid),
                                                       "execution_environment"))
        for oid in self.order["project"]:
            p = self.obj("project", oid)
            d = strip(p, "project")
            if with_schedules:
                doc["schedules"] += self.schedules("project", oid, {"type": "project", "name": p["name"]})
            doc["projects"].append(d)
        for oid in self.order["inventory"]:
            inv = self.obj("inventory", oid)
            d = strip(inv, "inventory")
            sources = [self.obj("inventory_source", s) for s in self.order["inventory_source"]
                       if self.obj("inventory_source", s).get("inventory") == oid]
            d["sources"] = []
            for s in sources:
                sd = strip(s, "inventory_source")
                sd.pop("inventory", None)
                d["sources"].append(sd)
                if with_schedules:
                    doc["schedules"] += self.schedules(
                        "inventory_source", s["id"],
                        {"type": "inventory_source", "name": s["name"], "inventory": inv["name"]})
            if not sources and inv.get("kind", "") == "":
                d["hosts"], d["groups"] = self.static_content(oid)
            doc["inventories"].append(d)
        for oid in self.order["job_template"]:
            jt = self.obj("job_template", oid)
            d = strip(jt, "job_template")
            d["credentials"] = [{"name": c["name"],
                                 "credential_type": self.cred_type_name(c.get("credential_type"))}
                                for c in self.awx.all("job_templates/%s/credentials/" % oid)]
            d["labels"] = sorted(l["name"] for l in self.awx.all("job_templates/%s/labels/" % oid))
            d["survey_spec"] = clean_survey(self.awx.get("job_templates/%s/survey_spec/" % oid),
                                            "job template \"%s\"" % jt["name"])
            if with_schedules:
                doc["schedules"] += self.schedules("job_template", oid,
                                                   {"type": "job_template", "name": jt["name"]})
            doc["job_templates"].append(d)
        for oid in self.order["workflow_job_template"]:
            wf = self.obj("workflow_job_template", oid)
            d = strip(wf, "workflow_job_template")
            d["labels"] = sorted(l["name"] for l in
                                 self.awx.all("workflow_job_templates/%s/labels/" % oid))
            d["survey_spec"] = clean_survey(self.awx.get("workflow_job_templates/%s/survey_spec/" % oid),
                                            "workflow \"%s\"" % wf["name"])
            d["nodes"] = self.nodes(oid, wf["name"])
            if with_schedules:
                doc["schedules"] += self.schedules("workflow_job_template", oid,
                                                   {"type": "workflow_job_template", "name": wf["name"]})
            doc["workflow_job_templates"].append(d)
        return doc

    def static_content(self, inv_id):
        hosts = []
        for h in self.awx.all("inventories/%s/hosts/" % inv_id):
            hosts.append({k: h.get(k) for k in ("name", "description", "enabled", "variables")})
        groups = []
        for g in self.awx.all("inventories/%s/groups/" % inv_id):
            groups.append({
                "name": g["name"], "description": g.get("description", ""),
                "variables": g.get("variables", ""),
                "hosts": sorted(h["name"] for h in self.awx.all("groups/%s/hosts/" % g["id"])),
                "children": sorted(c["name"] for c in self.awx.all("groups/%s/children/" % g["id"])),
            })
        return hosts, groups

    def nodes(self, wf_id, wf_name):
        raw = self.awx.all("workflow_job_templates/%s/workflow_nodes/" % wf_id)
        ident = {n["id"]: n.get("identifier") or "node-%s" % n["id"] for n in raw}
        out = []
        for n in raw:
            u = (n.get("summary_fields") or {}).get("unified_job_template") or {}
            kind = UJT_KIND.get(u.get("unified_job_type"))
            d = strip(n, "node")
            d["identifier"] = ident[n["id"]]
            if kind == "approval":
                a = self.awx.get("workflow_approval_templates/%s/" % u["id"])
                d["approval"] = {"name": a.get("name"), "description": a.get("description", ""),
                                 "timeout": a.get("timeout", 0)}
            elif kind:
                r = {"type": kind, "name": u.get("name")}
                if kind == "inventory_source":
                    src = self.obj("inventory_source", u["id"])
                    r["inventory"] = self.obj("inventory", src["inventory"])["name"]
                d["unified_job_template"] = r
            else:
                warn("workflow \"%s\": node %s runs nothing (its template was deleted), exported empty"
                     % (wf_name, d["identifier"]))
                d["unified_job_template"] = None
            for link in LINKS:
                d[link] = sorted(ident[c] for c in n.get(link, []) if c in ident)
            d["credentials"] = [{"name": c["name"],
                                 "credential_type": self.cred_type_name(c.get("credential_type"))}
                                for c in self.awx.all("workflow_job_template_nodes/%s/credentials/" % n["id"])]
            out.append(d)
        out.sort(key=lambda x: x["identifier"])
        return out


def do_export(args):
    awx = AWX(os.environ.get("AWX_API") or die("AWX_API is not set"))
    say("AWX %s" % awx.api)
    awx.get("ping/")
    ex = Exporter(awx)
    if not (args.project or args.workflow or args.job_template or args.all_workflows):
        die("nothing asked: --project, --workflow, --job-template or --all-workflows")
    for name in args.project:
        pid = ex.find("project", name)
        ex.add("project", pid)
        if not args.project_only:
            ex.project_users(pid)
    for name in args.job_template:
        ex.add("job_template", ex.find("job_template", name))
    for name in args.workflow:
        ex.add("workflow_job_template", ex.find("workflow_job_template", name))
    if args.all_workflows:
        for wf in awx.all("workflow_job_templates/"):
            ex.cache[("workflow_job_template", wf["id"])] = wf
            ex.add("workflow_job_template", wf["id"])
    doc = ex.build(with_schedules=not args.no_schedules)
    with open(args.output, "w", encoding="utf-8") as f:
        json.dump(doc, f, indent=2, ensure_ascii=False, sort_keys=True)
        f.write("\n")
    say("Exported to %s" % args.output)
    for key in ("projects", "inventories", "execution_environments", "credential_types",
                "job_templates", "workflow_job_templates", "schedules"):
        ok("%-24s %d" % (key, len(doc[key])))
    note("credentials to create by hand on the target, if missing: %d"
         % len(doc["credentials"]))
    for c in doc["credentials"]:
        print("            %s  (%s)" % (c["name"], c["credential_type"]))


# ---------------------------------------------------------------------------
# Import
# ---------------------------------------------------------------------------
class Importer(object):
    def __init__(self, awx, doc, args):
        self.awx = awx
        self.doc = doc
        self.args = args
        self.maps = {}
        for m in args.map:
            try:
                kind, rest = m.split(":", 1)
                old, new = rest.split("=", 1)
            except ValueError:
                die("--map %s: expected KIND:OLD=NEW" % m)
            self.maps.setdefault(kind, {})[old] = new
        self.branch = dict(self.pair(x, "--project-branch") for x in args.project_branch)
        self.scm_url = dict(self.pair(x, "--project-url") for x in args.project_url)
        self.ids = {}                    # (kind, name[, inventory]) -> id
        self.count = {"created": 0, "updated": 0, "unchanged": 0, "removed": 0}
        self.missing = set()

    @staticmethod
    def pair(x, opt):
        if "=" not in x:
            die("%s %s: expected NAME=VALUE" % (opt, x))
        return x.split("=", 1)

    def name(self, kind, name):
        return self.maps.get(kind, {}).get(name, name)

    # -- lookups ---------------------------------------------------------
    def lookup(self, kind, name, **query):
        key = (kind, name) + tuple(sorted(query.items()))
        if key in self.ids:
            return self.ids[key]
        hits = [r for r in self.awx.all(COLL[kind] + "/", name=name, **query)
                if r.get("name") == name]
        oid = hits[0]["id"] if hits else None
        if oid is not None:
            self.ids[key] = oid
        return oid

    def remember(self, kind, name, oid, **query):
        self.ids[(kind, name) + tuple(sorted(query.items()))] = oid

    def resolve(self, ref, where):
        """The id on the target of a {"type", "name"} reference."""
        if not ref:
            return None
        kind = ref["type"]
        name = self.name(kind, ref["name"])
        if kind == "inventory_source":
            inv = self.resolve({"type": "inventory", "name": ref["inventory"]}, where)
            if inv is None:
                return None
            return self.lookup(kind, name, inventory=inv)
        oid = self.lookup(kind, name)
        if oid is None and kind in ("credential", "organization"):
            if (kind, name) not in self.missing:
                warn("%s \"%s\" does not exist on the target (needed by %s)"
                     % (kind, name, where))
            self.missing.add((kind, name))
        return oid

    # -- create or patch -------------------------------------------------
    def payload(self, collection, d, kind, where):
        fields = self.awx.post_fields(collection)
        body = {}
        refs = REFS.get(kind, {})
        for k, v in d.items():
            if k not in fields:
                continue
            if k in refs:
                v = self.resolve(v, where)
                if v is None and d.get(k):
                    continue          # missing on the target: left as AWX has it
            body[k] = v
        return body

    def upsert(self, kind, d, collection, create_path=None, label=None, **query):
        name = d["name"]
        label = label or "%s \"%s\"" % (kind.replace("_", " "), name)
        body = self.payload(collection, d, kind, label)
        body["name"] = name
        oid = self.lookup(kind, name, **query)
        if oid is None:
            if self.awx.dry:
                oid = self.awx.fake_id()
            else:
                oid = self.awx.write("POST", (create_path or collection) + "/", body)["id"]
            self.remember(kind, name, oid, **query)
            self.count["created"] += 1
            ok("created    %s" % label)
            return oid, True
        cur = self.awx.get("%s/%s/" % (collection, oid))
        diff = {k: v for k, v in body.items() if cur.get(k) != v}
        if diff:
            self.awx.write("PATCH", "%s/%s/" % (collection, oid), diff)
            self.count["updated"] += 1
            ok("updated    %s  (%s)" % (label, ", ".join(sorted(diff))))
            return oid, True
        self.count["unchanged"] += 1
        note("unchanged  %s" % label)
        return oid, False

    def live(self, oid):
        return oid is not None and oid > 0

    # -- the sub-resources -----------------------------------------------
    def survey(self, path, spec, label):
        if self.args.no_survey:
            spec = None
        if not self.live_path(path):
            return
        cur = self.awx.get(path + "survey_spec/")
        cur = cur if cur.get("spec") else None
        if spec and cur:
            # A password default AWX keeps secret comes back as $encrypted$:
            # sent back as is, AWX keeps it; an empty one would erase it.
            secret = set(q.get("variable") for q in cur["spec"]
                         if q.get("default") == "$encrypted$")
            spec = json.loads(json.dumps(spec))
            for q in spec["spec"]:
                if q.get("variable") in secret and q.get("default", "") == "":
                    q["default"] = "$encrypted$"
        if cur == spec:
            return
        if spec:
            self.awx.write("POST", path + "survey_spec/", spec)
            ok("survey     %s: %d questions" % (label, len(spec["spec"])))
        else:
            self.awx.write("DELETE", path + "survey_spec/")
            ok("survey     %s: removed" % label)

    def live_path(self, path):
        return "/-" not in path

    def sync_set(self, path, wanted_ids, label, what):
        """Associate/disassociate so that the set behind path is wanted_ids."""
        if not self.live_path(path):
            return
        cur = set(x["id"] for x in self.awx.all(path))
        for i in sorted(set(wanted_ids) - cur):
            self.awx.write("POST", path, {"id": i})
            ok("%-10s %s: + %s" % (what, label, i))
        for i in sorted(cur - set(wanted_ids)):
            self.awx.write("POST", path, {"id": i, "disassociate": True})
            ok("%-10s %s: - %s" % (what, label, i))

    def credentials(self, path, creds, label):
        ids = []
        for c in creds:
            oid = self.resolve({"type": "credential", "name": c["name"]}, label)
            if oid is not None:
                ids.append(oid)
        self.sync_set(path, ids, label, "credential")

    def labels(self, path, names, org_id, label):
        if not self.live_path(path) or not names:
            return
        have = set(l["name"] for l in self.awx.all(path))
        for n in names:
            if n not in have:
                if org_id is None:
                    warn("%s: label \"%s\" needs an organization, skipped" % (label, n))
                    continue
                self.awx.write("POST", path, {"name": n, "organization": org_id})
                ok("label      %s: %s" % (label, n))

    # -- the kinds, in order ---------------------------------------------
    def run(self):
        d = self.doc
        say("Organizations and credentials (never created here)")
        for name in d.get("organizations", []):
            if self.resolve({"type": "organization", "name": name}, "the export") is not None:
                note("present    organization \"%s\"" % self.name("organization", name))
        for c in d.get("credentials", []):
            if self.resolve({"type": "credential", "name": c["name"]}, "the export") is not None:
                note("present    credential \"%s\"" % self.name("credential", c["name"]))

        say("Credential types")
        for t in d.get("credential_types", []):
            self.upsert("credential_type", t, "credential_types")

        say("Execution environments")
        for e in d.get("execution_environments", []):
            e = dict(e, name=self.name("execution_environment", e["name"]))
            self.upsert("execution_environment", e, "execution_environments")

        say("Projects")
        for p in d.get("projects", []):
            p = dict(p, name=self.name("project", p["name"]))
            if p["name"] in self.branch:
                p["scm_branch"] = self.branch[p["name"]]
            if p["name"] in self.scm_url:
                p["scm_url"] = self.scm_url[p["name"]]
            oid, _ = self.upsert("project", p, "projects")
            if (self.live(oid) and not self.awx.dry and not self.args.skip_project_update
                    and p.get("scm_type")):
                self.project_update(oid, p["name"])

        say("Inventories")
        for inv in d.get("inventories", []):
            self.inventory(inv)

        say("Job templates")
        for jt in d.get("job_templates", []):
            jt = dict(jt, name=self.name("job_template", jt["name"]))
            if self.args.no_survey:
                jt["survey_enabled"] = False
            oid, _ = self.upsert("job_template", jt, "job_templates")
            path = "job_templates/%s/" % oid
            label = "job template \"%s\"" % jt["name"]
            self.survey(path, jt.get("survey_spec"), label)
            self.credentials(path + "credentials/", jt.get("credentials", []), label)
            org = self.resolve(jt.get("organization"), label) if jt.get("organization") else \
                self.org_of_project(jt.get("project"), label)
            self.labels(path + "labels/", jt.get("labels", []), org, label)

        say("Workflows")
        wf_ids = []
        for wf in d.get("workflow_job_templates", []):
            wf = dict(wf, name=self.name("workflow_job_template", wf["name"]))
            if self.args.no_survey:
                wf["survey_enabled"] = False
            oid, _ = self.upsert("workflow_job_template", wf, "workflow_job_templates")
            path = "workflow_job_templates/%s/" % oid
            label = "workflow \"%s\"" % wf["name"]
            self.survey(path, wf.get("survey_spec"), label)
            self.labels(path + "labels/", wf.get("labels", []),
                        self.resolve(wf.get("organization"), label), label)
            wf_ids.append((oid, wf))
        say("Workflow graphs")
        for oid, wf in wf_ids:
            self.graph(oid, wf)

        if self.args.schedules:
            say("Schedules")
            for s in d.get("schedules", []):
                self.schedule(s)
        elif d.get("schedules"):
            say("Schedules")
            note("%d in the file, not replayed (--schedules to replay them)" % len(d["schedules"]))

        say("Done%s" % (" (dry run: nothing was changed)" if self.awx.dry else ""))
        ok("created %(created)d, updated %(updated)d, unchanged %(unchanged)d, "
           "nodes removed %(removed)d" % self.count)
        if self.missing:
            warn("missing on the target, to create by hand then replay:")
            for kind, name in sorted(self.missing):
                print("            %s  %s" % (kind, name))

    def org_of_project(self, ref, label):
        if not ref:
            return None
        pid = self.resolve(ref, label)
        if not self.live(pid):
            return None
        return self.awx.get("projects/%s/" % pid).get("organization")

    def project_update(self, pid, name):
        r = self.awx.write("POST", "projects/%s/update/" % pid)
        uid = r.get("project_update") or r.get("id")
        if not uid:
            note("project \"%s\": no update started" % name)
            return
        for _ in range(150):
            st = self.awx.get("project_updates/%s/" % uid).get("status")
            if st == "successful":
                ok("synced     project \"%s\"" % name)
                return
            if st in ("failed", "error", "canceled"):
                die("project \"%s\": its update ended as %s - check its SCM settings "
                    "(job templates are refused while the playbooks are not there)" % (name, st))
            time.sleep(2)
        die("project \"%s\": the update did not finish in 300s" % name)

    def inventory(self, inv):
        inv = dict(inv, name=self.name("inventory", inv["name"]))
        oid, _ = self.upsert("inventory", inv, "inventories")
        for s in inv.get("sources", []):
            s = dict(s, inventory=oid)
            body_label = "source \"%s\" of inventory \"%s\"" % (s["name"], inv["name"])
            if self.live(oid):
                self.upsert("inventory_source", s, "inventory_sources", label=body_label, inventory=oid)
            else:
                ok("created    %s" % body_label)
        hosts = inv.get("hosts") or []
        groups = inv.get("groups") or []
        if not (hosts or groups):
            return
        host_ids, group_ids = {}, {}
        for h in hosts:
            hid, _ = self.upsert("host", dict(h), "hosts", create_path="inventories/%s/hosts" % oid,
                                 label="host \"%s\" (%s)" % (h["name"], inv["name"]), inventory=oid) \
                if self.live(oid) else (self.awx.fake_id(), True)
            host_ids[h["name"]] = hid
        for g in groups:
            body = {k: g[k] for k in ("name", "description", "variables")}
            gid, _ = self.upsert("group", body, "groups", create_path="inventories/%s/groups" % oid,
                                 label="group \"%s\" (%s)" % (g["name"], inv["name"]), inventory=oid) \
                if self.live(oid) else (self.awx.fake_id(), True)
            group_ids[g["name"]] = gid
        for g in groups:
            gid = group_ids[g["name"]]
            if not self.live(gid):
                continue
            label = "group \"%s\"" % g["name"]
            self.add_only("groups/%s/hosts/" % gid, [host_ids[h] for h in g["hosts"] if h in host_ids],
                          label, "host")
            self.add_only("groups/%s/children/" % gid,
                          [group_ids[c] for c in g["children"] if c in group_ids], label, "child")

    def add_only(self, path, ids, label, what):
        cur = set(x["id"] for x in self.awx.all(path))
        for i in ids:
            if i not in cur and self.live(i):
                self.awx.write("POST", path, {"id": i})
                ok("%-10s %s: + %s" % (what, label, i))

    def graph(self, wf_id, wf):
        label = "workflow \"%s\"" % wf["name"]
        want = wf.get("nodes", [])
        cur = self.awx.all("workflow_job_templates/%s/workflow_nodes/" % wf_id) if self.live(wf_id) else []
        by_ident = {n.get("identifier"): n for n in cur}
        coll = "workflow_job_template_nodes"
        ids = {}
        changed = 0
        for n in want:
            ident = n["identifier"]
            body = self.payload(coll, n, "node", "%s, node %s" % (label, ident))
            body["identifier"] = ident
            ujt = n.get("unified_job_template")
            if ujt:
                body["unified_job_template"] = self.resolve(
                    dict(ujt, name=ujt["name"]), "%s, node %s" % (label, ident))
                if body["unified_job_template"] is None:
                    warn("%s, node %s: %s \"%s\" not found, the node is left empty"
                         % (label, ident, ujt["type"], ujt["name"]))
                    body.pop("unified_job_template")
            existing = by_ident.get(ident)
            if existing is None:
                if self.live(wf_id):
                    nid = self.awx.write("POST", "workflow_job_templates/%s/workflow_nodes/" % wf_id,
                                         body).get("id") or self.awx.fake_id()
                else:
                    nid = self.awx.fake_id()
                changed += 1
                ok("node +     %s: %s" % (label, self.node_label(n)))
            else:
                nid = existing["id"]
                diff = {k: v for k, v in body.items() if existing.get(k) != v}
                if diff:
                    self.awx.write("PATCH", "%s/%s/" % (coll, nid), diff)
                    changed += 1
                    ok("node ~     %s: %s (%s)" % (label, self.node_label(n), ", ".join(sorted(diff))))
            ids[ident] = nid
            if n.get("approval") and self.live(nid):
                a = n["approval"]
                u = ((existing or {}).get("summary_fields") or {}).get("unified_job_template") or {}
                same = existing is not None and u.get("name") == a["name"]
                if same:
                    tmpl = self.awx.get("workflow_approval_templates/%s/" % u["id"])
                    same = (tmpl.get("description", "") == a["description"]
                            and tmpl.get("timeout", 0) == a["timeout"])
                if not same:
                    self.awx.write("POST", "%s/%s/create_approval_template/" % (coll, nid), a)
                    changed += 1
                    ok("approval   %s: %s" % (label, a["name"]))
            if self.live(nid):
                self.credentials("%s/%s/credentials/" % (coll, nid), n.get("credentials", []),
                                 "%s, node %s" % (label, ident))
        for ident, n in by_ident.items():
            if ident not in ids:
                self.awx.write("DELETE", "%s/%s/" % (coll, n["id"]))
                self.count["removed"] += 1
                changed += 1
                ok("node -     %s: %s" % (label, ident))
        # the links, once every node exists
        for n in want:
            nid = ids[n["identifier"]]
            if not self.live(nid):
                continue
            cur_node = by_ident.get(n["identifier"]) or {}
            for link in LINKS:
                wanted = set(ids[c] for c in n.get(link, []) if c in ids)
                have = set(cur_node.get(link, []))
                for c in sorted(wanted - have):
                    self.awx.write("POST", "%s/%s/%s/" % (coll, nid, link), {"id": c})
                    changed += 1
                for c in sorted(have - wanted):
                    if c in ids.values():
                        self.awx.write("POST", "%s/%s/%s/" % (coll, nid, link),
                                       {"id": c, "disassociate": True})
                        changed += 1
        if changed:
            ok("graph      %s: %d nodes, %d changes" % (label, len(want), changed))
        else:
            note("graph      %s: %d nodes, unchanged" % (label, len(want)))

    @staticmethod
    def node_label(n):
        if n.get("approval"):
            return "approval \"%s\"" % n["approval"]["name"]
        u = n.get("unified_job_template")
        return "%s \"%s\"" % (u["type"], u["name"]) if u else n["identifier"]

    def schedule(self, s):
        owner = dict(s["unified_job_template"])
        owner["name"] = self.name(owner["type"], owner["name"])
        oid = self.resolve(owner, "schedule \"%s\"" % s["name"])
        label = "schedule \"%s\" (%s \"%s\")" % (s["name"], owner["type"], owner["name"])
        if oid is None:
            warn("%s: its template does not exist on the target, skipped" % label)
            return
        s = dict(s)
        s.pop("unified_job_template", None)
        if self.args.disable_schedules:
            s["enabled"] = False
        if not self.live(oid):
            ok("created    %s" % label)
            return
        self.upsert("schedule", s, "schedules",
                    create_path="%s/%s/schedules" % (COLL[owner["type"]], oid),
                    label=label, unified_job_template=oid)


COLL["host"] = "hosts"
COLL["group"] = "groups"
COLL["schedule"] = "schedules"


def do_import(args):
    with open(args.file, encoding="utf-8") as f:
        doc = json.load(f)
    if doc.get("format") != FORMAT:
        die("%s is not an export of this script (format %s)" % (args.file, doc.get("format")))
    awx = AWX(os.environ.get("AWX_API") or die("AWX_API is not set"), dry_run=args.dry_run)
    say("AWX %s%s" % (awx.api, "  - DRY RUN, nothing is changed" if args.dry_run else ""))
    awx.get("ping/")
    note("file exported from %s on %s" % (doc.get("source"), doc.get("exported_at")))
    Importer(awx, doc, args).run()


def main(argv=None):
    p = argparse.ArgumentParser(
        description="Export AWX objects (project, workflows, job templates and what they need) "
                    "to JSON, and replay them on another AWX.")
    sub = p.add_subparsers(dest="cmd")

    e = sub.add_parser("export", help="read AWX, write a JSON file")
    e.add_argument("-o", "--output", default="awx-export.json")
    e.add_argument("--project", action="append", default=[],
                   help="a project and every job template using it (repeatable)")
    e.add_argument("--project-only", action="store_true",
                   help="with --project: the project alone, not its job templates")
    e.add_argument("--workflow", action="append", default=[],
                   help="a workflow and everything it runs (repeatable)")
    e.add_argument("--job-template", action="append", default=[], help="repeatable")
    e.add_argument("--all-workflows", action="store_true")
    e.add_argument("--no-schedules", action="store_true", help="do not export the schedules")

    i = sub.add_parser("import", help="replay a JSON file on AWX")
    i.add_argument("file")
    i.add_argument("--dry-run", action="store_true", help="read only, say what would change")
    i.add_argument("--map", action="append", default=[], metavar="KIND:OLD=NEW",
                   help="rename on the way in, e.g. credential:'ServeurAIX (ansible)'='AIX prod'; "
                        "KIND: organization, credential, project, inventory, "
                        "execution_environment, job_template, workflow_job_template")
    i.add_argument("--project-branch", action="append", default=[], metavar="PROJECT=BRANCH",
                   help="the SCM branch or tag of a project on the target (its name on the target)")
    i.add_argument("--project-url", action="append", default=[], metavar="PROJECT=URL",
                   help="the SCM URL of a project on the target, e.g. the internal GitLab")
    i.add_argument("--skip-project-update", action="store_true",
                   help="do not sync the projects (job templates may then be refused)")
    i.add_argument("--no-survey", action="store_true",
                   help="replay no survey: they are removed and disabled on the target")
    i.add_argument("--schedules", action="store_true", help="replay the schedules too")
    i.add_argument("--disable-schedules", action="store_true",
                   help="with --schedules: create them disabled")

    args = p.parse_args(argv)
    if args.cmd == "export":
        do_export(args)
    elif args.cmd == "import":
        do_import(args)
    else:
        p.print_help()
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main())
