#!/usr/bin/env bash
# Declare, in AWX, the inventory discovery job:
#
#   inventory  WAS AIX              inventories/aix/hosts.yml, made by
#                                   apply-cell-workflow.sh (run first): its
#                                   group discover_report is where hosts.yml
#                                   is delivered (group_vars/discover_report.yml)
#   template   WAS AIX - Inventory discovery
#              traditional_inventory_discovery.yml - role inventory_discovery:
#              discover-hosts.sh on each server of the form's list, one
#              hosts.yml built on the controller, copied to the report host
#              (surveys/inventory-discovery.json)
#
#   bash ci/awx/apply-discover.sh
#
# CREDENTIALS. As for every apply-*.sh, none is looked up or attached: the
# template asks them at launch - the Machine credential of the account that
# reaches the servers and the report host (and the Vault credential when
# was_admin_password comes from a vault).
#
# Re-runnable: everything is patched by name.

set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/awx-target.sh"   # API and AWX_USER: the AWX instance and the AD account, asked
PROJECT="${AWX_PROJECT:-WAS Evolution}"
INVENTORY="${AWX_CELL_INVENTORY:-WAS AIX}"
INVENTORY_FILE="inventories/aix/hosts.yml"
EE_TEMPLATE="${AWX_EE_TEMPLATE:-WAS AIX - 2. Fix packs: Installation Manager}"
DISCOVER_JT="WAS AIX - Inventory discovery"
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
PROJECT_ID="$(id_of projects "$PROJECT")"
[ -n "$PROJECT_ID" ] || die "no project \"$PROJECT\""
EE_ID=""
EE_JT_ID="$(id_of job_templates "$EE_TEMPLATE")"
if [ -n "$EE_JT_ID" ]; then
    EE_ID="$(api GET "/job_templates/$EE_JT_ID/" | py 'import sys,json;print(json.load(sys.stdin).get("execution_environment") or "")')"
fi
[ -n "$EE_ID" ] || note "no execution environment found on \"$EE_TEMPLATE\": AWX's default one is used"

# The project first: a template naming a playbook pushed after the project's
# last update is refused as "Playbook not found".
UPDATE_ID="$(api POST "/projects/$PROJECT_ID/update/" | py 'import sys,json;print(json.load(sys.stdin).get("id",""))')"
st=""
for _ in $(seq 1 90); do
    st="$(api GET "/project_updates/$UPDATE_ID/" | py 'import sys,json;print(json.load(sys.stdin).get("status",""))')"
    case "$st" in successful) break ;; failed|error|canceled) die "project update $st" ;; *) sleep 2 ;; esac
done
[ "$st" = "successful" ] || die "the project update did not finish in 180s (status $st) - run this script again"
api GET "/projects/$PROJECT_ID/" | py 'import sys,json
d = json.load(sys.stdin)
print("   ok    project %s: %s, branch %s, commit %s" % (d["name"], d.get("scm_url",""),
      d.get("scm_branch") or "(default)", (d.get("scm_revision") or "?")[:12]))'

# The playbook must be in what AWX just pulled: say so plainly when it is not,
# instead of the API's bare "Playbook not found for project".
if ! api GET "/projects/$PROJECT_ID/playbooks/" \
     | py 'import sys,json; sys.exit(0 if sys.argv[1] in json.load(sys.stdin) else 1)' \
          "$COL/traditional_inventory_discovery.yml"; then
    die "$COL/traditional_inventory_discovery.yml is not in the repository and branch shown above.
         Commit and push it there - with the role roles/traditional/inventory_discovery,
         inventories/aix/hosts.yml and inventories/aix/group_vars/discover_report.yml -
         then run this script again."
fi
ok "playbook $COL/traditional_inventory_discovery.yml present in the project"

# ---------------------------------------------------------------------------
say "Inventory"
# ---------------------------------------------------------------------------
# The cell's inventory, sourced from inventories/aix/hosts.yml with update on
# launch: the group discover_report and its group_vars come with it.
INV_ID="$(id_of inventories "$INVENTORY")"
[ -n "$INV_ID" ] || die "no inventory \"$INVENTORY\" - run apply-cell-workflow.sh first"
ok "inventory $INVENTORY (id $INV_ID), from $INVENTORY_FILE"

# ---------------------------------------------------------------------------
say "Job template"
# ---------------------------------------------------------------------------
py 'import json,sys
name, playbook, inv, proj, ee = sys.argv[1:6]
b = {"name": name, "job_type": "run", "inventory": int(inv), "project": int(proj),
     "playbook": playbook, "become_enabled": True, "verbosity": 1, "timeout": 3600,
     "ask_job_type_on_launch": True, "ask_variables_on_launch": True,
     "ask_limit_on_launch": True, "ask_credential_on_launch": True,
     "description": "IHS instances, profiles, cell, clusters and members read on a list of servers: one hosts.yml, delivered to the report host."}
if ee:
    b["execution_environment"] = int(ee)
print(json.dumps(b))' "$DISCOVER_JT" "$COL/traditional_inventory_discovery.yml" "$INV_ID" "$PROJECT_ID" "$EE_ID" > "$BODY"
JT_ID="$(upsert job_templates "$DISCOVER_JT")"
note "$DISCOVER_JT: credentials asked at launch - Machine (servers and report host)"

api POST "/job_templates/$JT_ID/survey_spec/" --data-binary "@$HERE/surveys/inventory-discovery.json" >/dev/null \
    || die "could not post the form to $DISCOVER_JT"
api PATCH "/job_templates/$JT_ID/" -d '{"survey_enabled": true}' >/dev/null \
    || die "could not enable the form on $DISCOVER_JT"
ok "$DISCOVER_JT: form inventory-discovery.json"

say "Done"
printf '   Launch it in AWX:\n     %s\n' \
    "$(printf '%s' "$API" | sed 's#/api/v2##')/#/templates/job_template/$JT_ID/details"
