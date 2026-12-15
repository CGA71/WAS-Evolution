#!/bin/sh
# inventories/discover/discover-hosts.sh against two fake servers - no WAS, no
# IHS, no server.
#
#   srva  a deployment manager profile whose wsadmin answers (a fake that
#         prints what the real one would), a federated node profile, and an
#         IHS home with two instances, one running
#   srvb  a federated node whose wsadmin fails: the cell is read from its
#         configuration repository instead
#
# Checks: both collections, the build, the groups and variables hosts.yml
# carries, the environment filter, and that the file parses as YAML (and as
# an inventory when ansible-inventory is there).
#
#   sh ci/test-discover-hosts.sh
set -eu

HERE=$(cd "$(dirname "$0")" && pwd)
D="$HERE/../inventories/discover/discover-hosts.sh"
T=$(mktemp -d)
cleanup() { [ -f "$T/httpd.pid" ] && kill "$(cat "$T/httpd.pid")" 2>/dev/null || true; rm -rf "$T"; }
trap cleanup 0
fail() { echo "FAIL: $*"; [ -f "$T/out/hosts.yml" ] && cat "$T/out/hosts.yml"; exit 1; }

# profile <root> <name> <cell> <node> <server type> <wsadmin body>
profile() {
    p="$1/WebSphere9/AppServer/profiles/$2"
    mkdir -p "$p/bin" "$p/config/cells/$3/nodes/$4"
    printf 'WAS_CELL=%s\nWAS_NODE=%s\n' "$3" "$4" > "$p/bin/setupCmdLine.sh"
    printf '%s\n' "$6" > "$p/bin/wsadmin.sh"; chmod +x "$p/bin/wsadmin.sh"
    cat > "$p/config/cells/$3/nodes/$4/serverindex.xml" <<XML
<?xml version="1.0" encoding="UTF-8"?>
<serverindex:ServerIndex xmi:version="2.0" xmi:id="ServerIndex_1" hostName="${1##*/}.example">
  <serverEntries xmi:id="ServerEntry_1" serverDisplayName="x" serverName="$5" serverType="$5"/>
</serverindex:ServerIndex>
XML
}

# The script carries its own cksum (DISCOVER_SUM), checked before it runs: a
# change without the new sum would refuse every copy.
sum=$(grep -v '^  DISCOVER_SUM=' "$D" | cksum | awk '{print $1 " " $2}')
grep -q "^  DISCOVER_SUM=\"$sum\" #\$" "$D" || fail "DISCOVER_SUM is stale: set   DISCOVER_SUM=\"$sum\" #   in $D"

# The role ships the same file: a run by hand and the AWX job read alike.
cmp -s "$D" "$HERE/../ansible_collections/wasevo/websphere/roles/traditional/inventory_discovery/files/discover-hosts.sh" \
    || fail "roles/traditional/inventory_discovery/files/discover-hosts.sh differs from $D: copy it there"

# A truncated copy - a paste that lost lines - stops with its size, before
# any syntax error.
head -300 "$D" > "$T/cut.sh"
if sh "$T/cut.sh" -h > /dev/null 2> "$T/cut.err"; then fail "a truncated copy ran"; fi
grep -q 'incomplete or damaged' "$T/cut.err" || { cat "$T/cut.err"; fail "truncated copy: no clear message"; }
ls "${TMPDIR:-/tmp}"/discover-hosts.lf.* > /dev/null 2>&1 && fail "a refused copy left its clean copy behind"

# --- srva: dmgr (wsadmin answers), node, IHS ---------------------------------
A="$T/srva"
mkdir -p "$A/WebSphere9/AppServer/bin" && : > "$A/WebSphere9/AppServer/bin/wsadmin.sh" && chmod +x "$A/WebSphere9/AppServer/bin/wsadmin.sh"
profile "$A" Dmgr01 CellT DmgrNodeT DEPLOYMENT_MANAGER '#!/bin/sh
echo "WASX7209I: Connected to process dmgr"
echo "@@CELL|CellT|wsadmin"
echo "@@NODE|CellT|DmgrNodeT|srva.example"
echo "@@SERVER|CellT|DmgrNodeT|dmgr|DEPLOYMENT_MANAGER|started"
echo "@@NODE|CellT|Node1T|srva.example"
echo "@@SERVER|CellT|Node1T|nodeagent|NODE_AGENT|started"
echo "@@SERVER|CellT|Node1T|ClT_Node1T_01|APPLICATION_SERVER|started"
echo "@@NODE|CellT|Node2T|srvb.example"
echo "@@SERVER|CellT|Node2T|nodeagent|NODE_AGENT|stopped"
echo "@@SERVER|CellT|Node2T|ClT_Node2T_01|APPLICATION_SERVER|stopped"
echo "@@NODE|CellT|WebNode|srvw.example"
echo "@@SERVER|CellT|WebNode|webserver1|WEB_SERVER|"
echo "@@CLUSTER|CellT|ClT"
echo "@@MEMBER|CellT|ClT|Node1T|ClT_Node1T_01"
echo "@@MEMBER|CellT|ClT|Node2T|ClT_Node2T_01"'
profile "$A" Node1T CellT Node1T NODE_AGENT '#!/bin/sh
exit 1'
# IHS as the site lays it out: /usr/IBM/IHS9 a parent, ordinary directories
# (logs, ssl) beside one binary installation per instance.
mkdir -p "$A/IHS9/logs" "$A/IHS9/ssl"
for i in SITEA SITEB; do
    mkdir -p "$A/IHS9/$i/bin" "$A/IHS9/$i/conf"
    : > "$A/IHS9/$i/bin/apachectl"
done
mkdir -p "$A/IHS9/SITEA/properties/version"
printf '<product><id>IHS</id><version>9.0.5.21</version></product>\n' > "$A/IHS9/SITEA/properties/version/IHS.product"
printf '#!/bin/sh\necho "Name                  IBM HTTP Server"\necho "Version               9.0.5.14"\n' > "$A/IHS9/SITEB/bin/versioninfo.sh"
printf 'Listen 80\nListen 0.0.0.0:443\n' > "$A/IHS9/SITEA/conf/httpd.conf"
printf 'Listen 8080\n' > "$A/IHS9/SITEB/conf/httpd.conf"
# A process whose arguments look like SITEA's running httpd.
cp /bin/sleep "$A/IHS9/SITEA/bin/httpd"
"$A/IHS9/SITEA/bin/httpd" 600 -k start 2>/dev/null &
echo $! > "$T/httpd.pid"

# --- srvb: node, wsadmin fails -> configuration repository -------------------
B="$T/srvb"
profile "$B" Node2T CellT Node2T NODE_AGENT "#!/bin/sh
echo \"\$*\" > '$T/ws.args'
echo 'WASX7023E: Error creating SOAP connection'; exit 1"
mkdir -p "$B/WebSphere9/AppServer/profiles/Node2T/config/cells/CellT/clusters/ClT"
cat > "$B/WebSphere9/AppServer/profiles/Node2T/config/cells/CellT/clusters/ClT/cluster.xml" <<'XML'
<?xml version="1.0" encoding="UTF-8"?>
<topology.cluster:ServerCluster xmi:version="2.0" xmi:id="ServerCluster_1" name="ClT" nodeGroupName="DefaultNodeGroup">
  <members xmi:id="ClusterMember_1" memberName="ClT_Node1T_01" nodeName="Node1T"/>
  <members xmi:id="ClusterMember_2" memberName="ClT_Node2T_01" nodeName="Node2T"/>
</topology.cluster:ServerCluster>
XML

run() {   # run <root> <host> <env> <args...>
    r="$1"; h="$2"; e="$3"; shift 3
    IHS_HOME="$r/IHS9" WAS_HOME="$r/WebSphere9" DISCOVER_HOSTNAME="$h" \
    WAS_ADMIN_PASSWORD=secret sh "$D" -e "$e" -u wasadmin -o "$T/out" "$@"
}

run "$A" srva.example ENVONE --collect 2> "$T/a.err" || { cat "$T/a.err"; fail "collect srva"; }
# srvb as the playbook runs it: the password on standard input.
echo "fromstdin" | IHS_HOME="$B/IHS9" WAS_HOME="$B/WebSphere9" DISCOVER_HOSTNAME=srvb.example \
    sh "$D" -e envone -u wasadmin -o "$T/out" --password-stdin 2> "$T/b.err" || { cat "$T/b.err"; fail "collect+build srvb"; }
Y="$T/out/hosts.yml"
grep -q -- '-user wasadmin -password fromstdin' "$T/ws.args" || fail "the password read on stdin did not reach wsadmin"
grep -q 'fromstdin' "$T"/out/*.facts && fail "the stdin password was written"

has() { grep -q -- "$1" "$Y" || fail "hosts.yml lacks: $1"; }
has '^    envone:'
has '^        srva:'
has 'ihs_instances: ".*SITEA,.*SITEB"'
grep -A3 '"SITEA":' "$Y" | grep -q 'listen: "80,443"' || fail "SITEA ports"
grep -A5 '"SITEA":' "$Y" | grep -q 'version: "9.0.5.21"' || fail "SITEA version (IHS.product)"
grep -A5 '"SITEB":' "$Y" | grep -q 'version: "9.0.5.14"' || fail "SITEB version (versioninfo.sh)"
grep -q '"logs":\|"ssl":\|IHS9/logs\|IHS9/ssl' "$Y" && fail "logs or ssl taken for an instance"
# The running state needs ps -eo args (AIX, Linux; not Git Bash).
if ps -eo args > /dev/null 2>&1; then
    grep -A4 '"SITEA":' "$Y" | grep -q 'state: "started"' || fail "SITEA running"
fi
grep -A4 '"SITEB":' "$Y" | grep -q 'state: "stopped"'  || fail "SITEB stopped"
has '^        srva-Dmgr01:'
has 'was_dmgr_profile_name: "Dmgr01"'
has '^        srva-Node1T:'
has '^        srvb-Node2T:'
has 'was_cluster_name: "ClT"'
has '"ClT_Node2T_01"'
has 'was_cell_source: "wsadmin"'
has '"WebNode/webserver1"'
has '"ClT_Node1T_01": "started"'
for g in dmgr nodeagents ihs was_install cells clusters was_servers; do has "^    $g:"; done
has '^        cluster_clt:'
has '^        cell_cellt:'
# srvb's node was seen by the dmgr AND collected: one entry, not two.
[ "$(grep -c 'srvb-Node2T:' "$Y")" -eq 4 ] || fail "srvb-Node2T in env, nodeagents, cell, cluster groups"
grep -q 'not collected' "$Y" && fail "a collected node reported as not collected"
grep -q 'secret' "$T"/out/*.facts "$Y" && fail "the password was written"
grep -q 'read from profile Node2T' "$T/b.err" && grep -q 'configuration repository' "$T/b.err" || fail "srvb fallback not reported"

# A node only the cell knows (srvb's facts removed): named from the cell.
mkdir "$T/one" && cp "$T/out/srva.facts" "$T/one/"
sh "$D" --build -o "$T/one" 2>/dev/null || fail "build from srva only"
grep -q '^        srvb-Node2T:' "$T/one/hosts.yml" || fail "remote node from the cell"
grep -q 'not collected: run discover-hosts.sh on srvb.example' "$T/one/hosts.yml" || fail "remote node note"

# The environment filter.
sed 's/^HOST|srvb|srvb.example|ENVONE|/HOST|srvb|srvb.example|ENVTWO|/' "$T/out/srvb.facts" > "$T/out/srvb.facts.n" && mv "$T/out/srvb.facts.n" "$T/out/srvb.facts"
sh "$D" --build -o "$T/out" -s envtwo 2>/dev/null || fail "build -s"
grep -q '^    envone:' "$Y" && fail "-s kept another environment"
grep -q '^    envtwo:' "$Y" || fail "-s lost its environment"

# A copy that went through Windows (CRLF), run with sh as on the server:
# the bootstrap strips the carriage returns and runs bash on a clean copy.
mkdir "$T/crlf" && awk '{ printf "%s\r\n", $0 }' "$D" > "$T/crlf/discover-hosts.sh"
od -c "$T/crlf/discover-hosts.sh" | grep -q '\\r' || fail "the CRLF copy has no carriage return"
cp "$T/out/srva.facts" "$T/out/srvb.facts" "$T/crlf/" 2>/dev/null; mkdir "$T/crlf/inventory-discovery" && mv "$T"/crlf/*.facts "$T/crlf/inventory-discovery/"
(cd / && sh "$T/crlf/discover-hosts.sh" --build) 2> "$T/crlf.err" || { cat "$T/crlf.err"; fail "CRLF copy run with sh"; }
[ -f "$T/crlf/inventory-discovery/hosts.yml" ] || fail "results not beside the script"
od -c "$T/crlf/inventory-discovery/hosts.yml" | grep -q '\\r' && fail "carriage return in hosts.yml"
ls "${TMPDIR:-/tmp}"/discover-hosts.lf.* > /dev/null 2>&1 && fail "the clean copy was left behind"
sh "$T/crlf/discover-hosts.sh" -h | grep -q 'HOW TO RUN IT' || fail "-h"
ls "${TMPDIR:-/tmp}"/discover-hosts.lf.* > /dev/null 2>&1 && fail "-h left the clean copy behind"

# Parses, and as an inventory when Ansible is there.
sh "$D" --build -o "$T/out" 2>/dev/null
if command -v python3 > /dev/null && python3 -c 'import yaml' 2>/dev/null; then
    python3 -c 'import sys, yaml; d = yaml.safe_load(open(sys.argv[1])); assert "envone" in d["all"]["children"]' "$Y" || fail "YAML"
fi
if command -v ansible-inventory > /dev/null; then
    ansible-inventory -i "$Y" --list > "$T/inv.json" 2>"$T/inv.err" || { cat "$T/inv.err"; fail "ansible-inventory"; }
    grep -q '"was_cluster_member_names"' "$T/inv.json" || fail "inventory variables"
fi
echo "ok    discover-hosts.sh"
