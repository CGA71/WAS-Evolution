#!/usr/bin/env bash
# Declare, in AWX, the cacerts job of the site:
#
#   inventory  WAS AIX cacerts      inventories/cacerts/hosts.yml, from the project
#   template   WAS AIX - cacerts: update
#              traditional_cacerts_update.yml - role was_cacerts: the candidate
#              built on the group's primary host, then deployed host by host
#              (serial 1), rollback per host (surveys/cacerts-update.json)
#
#   AWX_API=https://<awx>/api/v2 bash ci/awx/apply-cacerts.sh
#
# The inventory's vault.yml files hold cacerts_storepass: the template needs
# the Vault credential that opens them (AWX_CACERTS_VAULT_CRED), and the
# Machine credential of the account that reaches those hosts
# (AWX_CACERTS_MACHINE_CRED).
#
# The form: "Inventory group" becomes a list of the groups of hosts.yml, read
# here, so a launch cannot name a group that does not exist; "Deployment
# targets" takes hosts separated by commas, empty for the whole group.
#
# A weekly run, optional: AWX_CACERTS_SCHEDULE_GROUP=<group> creates the
# schedule "WAS AIX - cacerts: weekly <group>" (AWX_CACERTS_RRULE, Monday
# 06:00 Paris by default). A compliant group comes out ALREADY_COMPLIANT and
# nothing is touched; a host that drifted is put back. Without the variable,
# no schedule is created and an existing one is left as it is.
#
# Re-runnable: everything is patched by name.

set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
API="${AWX_API:-https://awx.example.internal/api/v2}"
AWX_USER="${AWX_USER:-admin}"
PROJECT="${AWX_PROJECT:-WAS Evolution}"
INVENTORY="${AWX_CACERTS_INVENTORY:-WAS AIX cacerts}"
INVENTORY_FILE="inventories/cacerts/hosts.yml"
MACHINE_CRED="${AWX_CACERTS_MACHINE_CRED:-${AWX_MACHINE_CRED:-ServeurAIX (ansible)}}"
VAULT_CRED="${AWX_CACERTS_VAULT_CRED:-WAS cacerts vault}"
EE_TEMPLATE="${AWX_EE_TEMPLATE:-WAS AIX - 2. Fix packs: Installation Manager}"
CACERTS_JT="WAS AIX - cacerts: update"
SCHEDULE_GROUP="${AWX_CACERTS_SCHEDULE_GROUP:-}"
SCHEDULE_RRULE="${AWX_CACERTS_RRULE:-DTSTART;TZID=Europe/Paris:20261221T060000 RRULE:FREQ=WEEKLY;BYDAY=MO;INTERVAL=1}"
COL=ansible_collections/wasevo/websphere/playbooks

say() { printf '\n== %s\n' "$*"; }
ok()  { printf '   ok    %s\n' "$*"; }
note(){ printf '   --    %s\n' "$*"; }
die() { printf '   FAIL  %s\n' "$*" >&2; exit 1; }

# The netrc and the request body live in a private temporary directory made
# by Python, removed on exit - as in apply-cell-workflow.sh.
WORKDIR="$(python3 -c 'import tempfile; print(tempfile.mkdtemp(prefix="awx-"))')"
[ -d "$WORKDIR" ] || die "could not create the temporary directory"
trap 'rm -rf "$WORKDIR"' EXIT
NETRC="$WORKDIR/netrc"
BODY="$WORKDIR/body"

# Authentication as apply-cell-workflow.sh: AWX_TOKEN_FILE, else
# AWX_NETRC_FILE, else AWX_USER's password typed at the prompt.
if [ -n "${AWX_TOKEN_FILE:-}" ]; then
    [ -r "$AWX_TOKEN_FILE" ] || die "cannot read AWX_TOKEN_FILE ($AWX_TOKEN_FILE)"
    ( umask 077
      printf 'Authorization: Bearer %s\n' "$(tr -d ' \r\n' < "$AWX_TOKEN_FILE")" > "$WORKDIR/auth.header" )
    AUTH=(-H "@$WORKDIR/auth.header")
elif [ -n "${AWX_NETRC_FILE:-}" ] && [ -s "$AWX_NETRC_FILE" ]; then
    NETRC="$AWX_NETRC_FILE"
    AUTH=(--netrc-file "$NETRC")
else
    IFS= read -rsp "AWX password for $AWX_USER: " _awx_pw </dev/tty \
        || die "could not read the AWX password from the terminal"
    printf '\n' >&2
    [ -n "$_awx_pw" ] || die "empty AWX password"
    _host="${API#*://}"; _host="${_host%%/*}"
    ( umask 077
      printf 'machine %s login %s password %s\n' \
          "$_host" "$AWX_USER" "$_awx_pw" > "$NETRC" )
    unset _awx_pw
    AUTH=(--netrc-file "$NETRC")
fi

if [ -n "${AWX_CA_FILE:-}" ]; then CURL_TLS=(--cacert "$AWX_CA_FILE"); else CURL_TLS=(-k); fi
api() {
    local method="$1" path="$2"
    shift 2
    curl -sS "${CURL_TLS[@]}" --noproxy '*' "${AUTH[@]}" -X "$method" \
        -H "Content-Type: application/json" "$API$path" "$@"
}

py() { python3 -c "$1" "${@:2}"; }
id_of() {
    api GET "/$1/?name=$(py 'import sys,urllib.parse;print(urllib.parse.quote(sys.argv[1]))' "$2")" \
      | py 'import sys,json
for r in json.load(sys.stdin).get("results", []):
    if r["name"] == sys.argv[1]:
        print(r["id"]); break' "$2"
}
upsert() {
    local kind="$1" name="$2" id
    id="$(id_of "$kind" "$name")"
    if [ -n "$id" ]; then
        api PATCH "/$kind/$id/" --data-binary "@$BODY" >/dev/null || die "could not update $name"
        ok "updated  $name (id $id)" >&2
    else
        id="$(api POST "/$kind/" --data-binary "@$BODY" | py 'import sys,json
d = json.load(sys.stdin)
if "id" not in d:
    raise SystemExit("refused: " + json.dumps(d)[:400])
print(d["id"])')" || die "could not create $name"
        ok "created  $name (id $id)" >&2
    fi
    printf '%s' "$id"
}

# ---------------------------------------------------------------------------
say "AWX objects"
# ---------------------------------------------------------------------------
api GET /ping/ >/dev/null || die "cannot reach $API"
ORG_ID="$(api GET "/organizations/" | py 'import sys,json;print(json.load(sys.stdin)["results"][0]["id"])')"
PROJECT_ID="$(id_of projects "$PROJECT")"
[ -n "$PROJECT_ID" ] || die "no project \"$PROJECT\""
MACHINE_CRED_ID="$(id_of credentials "$MACHINE_CRED")"
[ -n "$MACHINE_CRED_ID" ] || die "no credential \"$MACHINE_CRED\""
VAULT_CRED_ID="$(id_of credentials "$VAULT_CRED")"
[ -n "$VAULT_CRED_ID" ] || die "no credential \"$VAULT_CRED\": the vault.yml files of $INVENTORY_FILE hold cacerts_storepass"
EE_ID=""
EE_JT_ID="$(id_of job_templates "$EE_TEMPLATE")"
if [ -n "$EE_JT_ID" ]; then
    EE_ID="$(api GET "/job_templates/$EE_JT_ID/" | py 'import sys,json;print(json.load(sys.stdin).get("execution_environment") or "")')"
fi
[ -n "$EE_ID" ] || note "no execution environment found on \"$EE_TEMPLATE\": AWX's default one is used"

# The project first: a template naming a playbook pushed after the project's
# last update is refused as "Playbook not found".
UPDATE_ID="$(api POST "/projects/$PROJECT_ID/update/" | py 'import sys,json;print(json.load(sys.stdin).get("id",""))')"
for _ in $(seq 1 60); do
    st="$(api GET "/project_updates/$UPDATE_ID/" | py 'import sys,json;print(json.load(sys.stdin).get("status",""))')"
    case "$st" in successful) break ;; failed|error|canceled) die "project update $st" ;; *) sleep 2 ;; esac
done
ok "project updated"

# ---------------------------------------------------------------------------
say "Inventory"
# ---------------------------------------------------------------------------
py 'import json,sys
print(json.dumps({"name": sys.argv[1], "organization": int(sys.argv[2]),
  "description": "The hosts of the cacerts job - inventories/cacerts"}))' \
  "$INVENTORY" "$ORG_ID" > "$BODY"
INV_ID="$(upsert inventories "$INVENTORY")"

py 'import json,sys
b = {"name": sys.argv[1] + " from project", "inventory": int(sys.argv[2]),
     "source": "scm", "source_project": int(sys.argv[3]), "source_path": sys.argv[4],
     "overwrite": True, "update_on_launch": True}
if sys.argv[5]:
    b["execution_environment"] = int(sys.argv[5])
print(json.dumps(b))' "$INVENTORY" "$INV_ID" "$PROJECT_ID" "$INVENTORY_FILE" "$EE_ID" > "$BODY"
upsert inventory_sources "$INVENTORY from project" >/dev/null

# The source reads group_vars beside hosts.yml, vault.yml included: the
# import needs the Vault credential too.
SRC_ID="$(id_of inventory_sources "$INVENTORY from project")"
api POST "/inventory_sources/$SRC_ID/credentials/" -d "{\"id\": $VAULT_CRED_ID}" >/dev/null || true

# ---------------------------------------------------------------------------
say "Job template"
# ---------------------------------------------------------------------------
# Attach a credential, then read the template's credentials back: AWX answers a
# refused attach with a JSON body, not an HTTP failure curl would see. Without
# its Machine credential a job connects as the execution environment's own
# account - "ssh root@<host>: Permission denied" - so a missing one stops the
# script, with AWX's reason.
attach_cred() {
    local jt="$1" cred="$2" answer
    [ -n "$cred" ] || return 0
    answer="$(api POST "/job_templates/$jt/credentials/" -d "{\"id\": $cred}")" || true
    if ! api GET "/job_templates/$jt/credentials/?page_size=200" | py 'import sys,json
sys.exit(0 if any(str(c["id"]) == sys.argv[1] for c in json.load(sys.stdin).get("results", [])) else 1)' "$cred"; then
        printf '   FAIL  credential %s not attached to template %s - AWX said: %s\n' \
            "$cred" "$jt" "${answer:0:400}" >&2
        return 1
    fi
}
# spec: a form file, or several joined by "+" - their questions merged, in
# that order, under the first one's name. A name without a directory is one of
# surveys/.
form() {
    local path="$1" spec="$2" label="$3" merged="$WORKDIR/form.json" names
    names="$(py 'import json,os,sys
merged, spec, here = sys.argv[1:4]
files = [f if os.path.dirname(f) else os.path.join(here, "surveys", f) for f in spec.split("+")]
out = json.load(open(files[0], encoding="utf-8"))
for f in files[1:]:
    out["spec"] += json.load(open(f, encoding="utf-8"))["spec"]
json.dump(out, open(merged, "w", encoding="utf-8"))
print("+".join(os.path.basename(f) for f in files))' "$merged" "$spec" "$HERE")" \
        || die "could not read the form $spec"
    api POST "/$path/survey_spec/" --data-binary "@$merged" >/dev/null || die "could not post the form to $label"
    api PATCH "/$path/" -d '{"survey_enabled": true}' >/dev/null || die "could not enable the form on $label"
    ok "$label: form $names"
}

py 'import json,sys
name, playbook, inv, proj, ee = sys.argv[1:6]
b = {"name": name, "job_type": "run", "inventory": int(inv), "project": int(proj),
     "playbook": playbook, "become_enabled": True, "verbosity": 1, "timeout": 7200,
     "ask_job_type_on_launch": True, "ask_variables_on_launch": True,
     "ask_limit_on_launch": True,
     "description": "WebSphere cacerts: built on the group primary host, deployed host by host with rollback."}
if ee:
    b["execution_environment"] = int(ee)
print(json.dumps(b))' "$CACERTS_JT" "$COL/traditional_cacerts_update.yml" "$INV_ID" "$PROJECT_ID" "$EE_ID" > "$BODY"
JT_ID="$(upsert job_templates "$CACERTS_JT")"
attach_cred "$JT_ID" "$MACHINE_CRED_ID" || die "$CACERTS_JT has no Machine credential: its jobs would ssh as root"
attach_cred "$JT_ID" "$VAULT_CRED_ID" || die "$CACERTS_JT has no Vault credential: cacerts_storepass cannot be read"
ok "$CACERTS_JT: credentials $(api GET "/job_templates/$JT_ID/credentials/" | py 'import sys,json
print(", ".join(c["name"] for c in json.load(sys.stdin).get("results", [])))')"

# The groups of the inventory, read from hosts.yml, become the choices of
# "Inventory group". Without PyYAML the question stays a free text.
SURVEY="$WORKDIR/cacerts-update.json"
py 'import json,sys
src, out, inv = sys.argv[1:4]
spec = json.load(open(src, encoding="utf-8"))
try:
    import yaml
    data = yaml.safe_load(open(inv, encoding="utf-8"))
except Exception as e:
    print("   --    inventory groups not read (%s): Inventory group stays a text" % e, file=sys.stderr)
    data = None
groups = []
def walk(node):
    for name, sub in ((node or {}).get("children") or {}).items():
        if name not in ("local", "ungrouped") and name not in groups:
            groups.append(name)
        walk(sub)
if data:
    walk(data.get("all") or {})
if groups:
    q = spec["spec"][0]
    q["type"] = "multiplechoice"
    q["choices"] = "\n".join(groups)
    q["default"] = ""
json.dump(spec, open(out, "w", encoding="utf-8"))' \
    "$HERE/surveys/cacerts-update.json" "$SURVEY" "$HERE/../../$INVENTORY_FILE"
form "job_templates/$JT_ID" "$SURVEY" "$CACERTS_JT"

if [ -n "$SCHEDULE_GROUP" ]; then
    say "Schedule"
    SCHED_NAME="WAS AIX - cacerts: weekly $SCHEDULE_GROUP"
    py 'import json,sys
print(json.dumps({"name": sys.argv[1], "rrule": sys.argv[2], "enabled": True, "job_type": "run",
                  "extra_data": {"target_env_group": sys.argv[3], "deployment_targets": ""}}))' \
        "$SCHED_NAME" "$SCHEDULE_RRULE" "$SCHEDULE_GROUP" > "$BODY"
    SCHED_ID="$(api GET "/job_templates/$JT_ID/schedules/?name=$(py 'import sys,urllib.parse;print(urllib.parse.quote(sys.argv[1]))' "$SCHED_NAME")" \
        | py 'import sys,json
r = json.load(sys.stdin).get("results", [])
print(r[0]["id"] if r else "")')"
    if [ -n "$SCHED_ID" ]; then
        api PATCH "/schedules/$SCHED_ID/" --data-binary "@$BODY" >/dev/null || die "could not update the schedule"
        ok "updated  $SCHED_NAME (id $SCHED_ID)"
    else
        SCHED_ID="$(api POST "/job_templates/$JT_ID/schedules/" --data-binary "@$BODY" | py 'import sys,json
d = json.load(sys.stdin)
if "id" not in d:
    raise SystemExit("refused: " + json.dumps(d)[:400])
print(d["id"])')" || die "could not create the schedule"
        ok "created  $SCHED_NAME (id $SCHED_ID)"
    fi
fi

say "Done"
printf '   Launch it in AWX:\n     %s\n' \
    "$(printf '%s' "$API" | sed 's#/api/v2##')/#/templates/job_template/$JT_ID/details"
