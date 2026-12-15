#!/bin/sh
# discover-hosts.sh - read what a server carries and write the hosts.yml that
# describes it: IHS instances, WAS profiles (deployment manager, federated
# node), the cell, its nodes, its clusters and their members.
#
# HOW TO RUN IT
#
#   account    the account that owns WebSphere - the owner of
#              /usr/IBM/WebSphere9/AppServer/profiles (ls -ld shows it).
#              Not root: wsadmin run as root leaves files owned by root in
#              the profiles, which WebSphere then cannot write. As root, the
#              script stops and prints the su command to use.
#   directory  any directory that account can write. Put the script there;
#              its results go beside it, in inventory-discovery/.
#   command    sh discover-hosts.sh
#
#   sh discover-hosts.sh                      collect this server, then build
#   sh discover-hosts.sh -e <ENV> -u <user>   same, without the first questions
#   sh discover-hosts.sh --collect            collect only (<server>.facts)
#   sh discover-hosts.sh --build              hosts.yml from every .facts file
#                                             in inventory-discovery/
#   sh discover-hosts.sh --build -s <ENV>     the same, one environment only
#
#   -e ENV    the environment this server belongs to. Asked when absent. An
#             open answer: no list of environments lives here; the answers
#             already collected are shown as a reminder.
#   -u USER   the WebSphere administrative user. Asked when absent; the
#             password is always asked, never on the command line
#             (WAS_ADMIN_PASSWORD in the environment for an unattended run).
#   -o DIR    where the .facts files and hosts.yml go
#             (default: inventory-discovery/ beside the script)
#   -s ENV    --build only: keep that environment's servers
#   --password-stdin
#             read the password from the first line of standard input - for
#             a playbook, which then never puts it on a command line
#
# Paths, the site's, overridable from the environment:
#   IHS_HOME=/usr/IBM/IHS9  WAS_HOME=/usr/IBM/WebSphere9
#   WAS_PROFILE=$WAS_HOME/AppServer/profiles
#
# A whole environment: run it on each of its servers, gather the
# <server>.facts files in one inventory-discovery/ directory, then --build
# once: one hosts.yml with every server. The deployment manager's run already
# sees every node and cluster of the cell; the other servers add what only
# they know - their profile names and their IHS instances.
#
# How the cell is read: wsadmin, connected, with the user and password given
# (the running cell, and whether each server is started). When wsadmin cannot
# connect - process stopped, wrong password - the profile's configuration
# repository is read instead (config/cells/...): the same nodes, clusters and
# members, without the started/stopped state. The source is written in
# hosts.yml (was_cell_source).
#
# Started with sh, so that a copy that went through Windows still runs: the
# lines below - plain Bourne shell that the AIX ksh parses (if, backquotes,
# no nested $( ) inside a case) - each ending in a comment that swallows a
# carriage return, find
# bash (PATH, /usr/bin, /opt/freeware/bin), strip any carriage return into a
# temporary copy, check the copy against DISCOVER_SUM (the cksum of this file
# without that line: a truncated paste stops here with its size, instead of a
# syntax error 200 lines further), and run it with bash. No GNU option, no
# mktemp. After any change: sh ci/test-discover-hosts.sh prints the new sum.
if [ -z "${DISCOVER_BASH:-}" ]; then #
  b=`command -v bash 2>/dev/null` #
  for x in /usr/bin/bash /opt/freeware/bin/bash /bin/bash; do #
    if [ -z "$b" ] && [ -x "$x" ]; then b="$x"; fi #
  done #
  if [ -z "$b" ]; then echo "discover-hosts: bash not found (PATH, /usr/bin, /opt/freeware/bin)" >&2; exit 1; fi #
  d=`dirname "$0"` #
  DISCOVER_DIR=`cd "$d" && pwd` #
  s="$0" #
  c="${TMPDIR:-/tmp}/discover-hosts.lf.$$" #
  tr -d '\015' < "$0" > "$c" || exit 1 #
  DISCOVER_SUM="1365623610 26848" #
  sum=`grep -v '^  DISCOVER_SUM=' "$c" | cksum | awk '{print $1 " " $2}'` #
  if [ "$sum" != "$DISCOVER_SUM" ]; then #
    n=`wc -c < "$c" | awk '{print $1}'` #
    rm -f "$c" #
    echo "discover-hosts: this copy is incomplete or damaged: $n bytes instead of ${DISCOVER_SUM#* }." >&2 #
    echo "Transfer the file itself (scp, WinSCP, sftp) - a paste into vi or the terminal loses lines." >&2 #
    exit 1 #
  fi #
  if cmp -s "$0" "$c"; then rm -f "$c"; else s="$c"; DISCOVER_LF_COPY="$c"; export DISCOVER_LF_COPY; fi #
  DISCOVER_BASH="$b" #
  export DISCOVER_BASH DISCOVER_DIR #
  exec "$b" "$s" "$@" #
fi #
# From here on: bash, with LF line endings.

set -u

# The clean copy goes whatever the exit: -h, a refusal, an error, the end.
trap '[ -n "${DISCOVER_LF_COPY:-}" ] && rm -f "$DISCOVER_LF_COPY"' 0

IHS_HOME="${IHS_HOME:-/usr/IBM/IHS9}"
WAS_HOME="${WAS_HOME:-/usr/IBM/WebSphere9}"
WAS_PROFILE="${WAS_PROFILE:-$WAS_HOME/AppServer/profiles}"

OUT_DIR="${DISCOVER_DIR:-.}/inventory-discovery"
ENV_CODE=""
SELECT_ENV=""
WAS_USER="${WAS_ADMIN_USER-}"
WAS_PASS="${WAS_ADMIN_PASSWORD-}"
USER_GIVEN=""; [ -n "${WAS_ADMIN_USER+x}" ] && USER_GIVEN=1
DO_COLLECT=1
DO_BUILD=1

usage() { awk 'NR == 1 { next } /^#/ { sub(/^# ?/, ""); print; next } { exit }' "$0" | sed '/^Started with sh/,$d'; exit "${1:-0}"; }
die()   { echo "discover-hosts: $*" >&2; exit 1; }
note()  { echo "  $*" >&2; }

while [ $# -gt 0 ]; do
    case "$1" in
        -e) ENV_CODE="${2-}"; shift 2 ;;
        -u) WAS_USER="${2-}"; USER_GIVEN=1; shift 2 ;;
        -o) OUT_DIR="${2-}"; shift 2 ;;
        -s) SELECT_ENV="${2-}"; shift 2 ;;
        --collect) DO_BUILD="" ; shift ;;
        --build)   DO_COLLECT=""; shift ;;
        --password-stdin) IFS= read -r WAS_PASS || true; WAS_ADMIN_PASSWORD="$WAS_PASS"; shift ;;
        -h|--help) usage 0 ;;
        *) echo "unknown option: $1" >&2; usage 1 ;;
    esac
done

upper() { printf '%s' "$1" | tr '[:lower:]' '[:upper:]'; }

# The shape of an environment answer: usable in a group name, a WAS object
# name and a path. Its membership of a list is not checked - there is none.
valid_env() { case "$1" in ''|[!A-Za-z]*|*[!A-Za-z0-9_]*) return 1 ;; esac; return 0; }

# Not root when the profiles belong to another account: wsadmin would leave
# root-owned files in them. The command to use instead is printed.
if [ -n "$DO_COLLECT" ] && [ "$(id -u)" = 0 ] && [ -d "$WAS_PROFILE" ]; then
    owner="$(ls -ld "$WAS_PROFILE" | awk '{print $3}')"
    if [ -n "$owner" ] && [ "$owner" != root ]; then
        die "run as $owner, the owner of $WAS_PROFILE, not root:
    chown -R $owner ${DISCOVER_DIR:-.}
    su - $owner -c \"cd ${DISCOVER_DIR:-.} && sh discover-hosts.sh\""
    fi
fi

mkdir -p "$OUT_DIR" || die "cannot create $OUT_DIR"

TMP="${TMPDIR:-/tmp}/discover-hosts.$$"
( umask 077; mkdir "$TMP" ) || die "cannot create $TMP"
trap 'rm -rf "$TMP"; [ -n "${DISCOVER_LF_COPY:-}" ] && rm -f "$DISCOVER_LF_COPY"' 0  # replaces the one above
trap 'exit 130' INT TERM

# ---------------------------------------------------------------------------
# Collect
# ---------------------------------------------------------------------------

# The environments already answered in this directory: a reminder, not a list.
known_envs() {
    local f
    for f in "$OUT_DIR"/*.facts; do
        [ -f "$f" ] || continue
        awk -F'|' '$1=="HOST"{print $4; exit}' "$f"
    done | sort -u | tr '\n' ' '
}

ask_env() {
    local known
    [ -n "$ENV_CODE" ] && { valid_env "$ENV_CODE" || die "environment '$ENV_CODE': letters, digits, _ only, starting with a letter"; return; }
    known="$(known_envs)"
    [ -n "$known" ] && note "environments already collected here: $known"
    while :; do
        IFS= read -rp "Environment of this server: " ENV_CODE </dev/tty || die "no terminal to ask the environment; pass -e"
        valid_env "$ENV_CODE" && break
        note "letters, digits, _ only, starting with a letter"
    done
}

ask_credentials() {
    if [ -z "$USER_GIVEN" ]; then
        IFS= read -rp "WebSphere administrative user (empty: security off): " WAS_USER </dev/tty || die "no terminal; pass -u and WAS_ADMIN_PASSWORD"
    fi
    if [ -n "$WAS_USER" ] && [ -z "${WAS_ADMIN_PASSWORD+x}" ]; then
        IFS= read -rsp "Password of $WAS_USER: " WAS_PASS </dev/tty || die "no terminal; set WAS_ADMIN_PASSWORD"
        echo >&2
    fi
}

# The IHS instances. An instance is an IHS binary installation: a directory
# holding bin/versioninfo.sh (or bin/apachectl). IHS_HOME is looked at
# itself (a server with one installation in /usr/IBM/IHS9) and each directory
# directly under it (/usr/IBM/IHS9/<instance>, one installation each); the
# ordinary directories beside them - logs, ssl... - have no bin/ and are
# skipped. One line each: IHS|name|directory|conf|ports|state|version.
collect_ihs() {
    local d c name ports state version running found=""
    [ -d "$IHS_HOME" ] || return 0
    running="$(ps -eo args 2>/dev/null | grep '/bin/httpd' | grep -v grep)"
    for d in "$IHS_HOME" "$IHS_HOME"/*; do
        [ -d "$d" ] || continue
        [ -f "$d/bin/versioninfo.sh" ] || [ -f "$d/bin/apachectl" ] || continue
        [ -n "$found" ] || echo "IHS_HOME|$IHS_HOME"
        found=1
        name="${d##*/}"
        c="$d/conf/httpd.conf"
        ports=""
        if [ -f "$c" ]; then
            ports="$(awk 'tolower($1)=="listen"{p=$2; sub(/.*:/,"",p); printf "%s%s", s, p; s=","}' "$c")"
        else
            c=""
        fi
        state=stopped
        case "$running" in *"$d/bin/httpd"*) state=started ;; esac
        version="$(ihs_version "$d")"
        echo "IHS|$name|$d|$c|$ports|$state|$version"
    done
}

# The version of one installation: properties/version/IHS.product, else
# version.signature, else what bin/versioninfo.sh says.
ihs_version() {
    local v=""
    [ -f "$1/properties/version/IHS.product" ] &&
        v="$(sed -n 's/.*<version>\([^<]*\)<\/version>.*/\1/p' "$1/properties/version/IHS.product" | head -1)"
    [ -z "$v" ] && [ -f "$1/version.signature" ] &&
        v="$(sed -n '1s/^[^/]*\/\([^ ]*\).*/\1/p' "$1/version.signature")"
    [ -z "$v" ] && [ -f "$1/bin/versioninfo.sh" ] &&
        v="$(sh "$1/bin/versioninfo.sh" 2>/dev/null </dev/null | awk '$1=="Version" && $2 ~ /^[0-9]/ {print $2; exit}')"
    printf '%s' "$v"
}

# The profiles: PROFILE|name|path|DMGR|NODEAGENT|STANDALONE|OTHER|cell|node.
# Cell and node come from bin/setupCmdLine.sh, the type from the node's
# serverindex.xml - files every profile has, whatever runs.
collect_profiles() {
    local p s name cell node idx type
    for p in "$WAS_PROFILE"/*; do
        s="$p/bin/setupCmdLine.sh"
        [ -f "$s" ] || continue
        name="${p##*/}"
        cell="$(sed -n 's/^WAS_CELL=//p' "$s" | head -1 | tr -d "\"'")"
        node="$(sed -n 's/^WAS_NODE=//p' "$s" | head -1 | tr -d "\"'")"
        idx="$p/config/cells/$cell/nodes/$node/serverindex.xml"
        if   grep -q 'serverType="DEPLOYMENT_MANAGER"' "$idx" 2>/dev/null; then type=DMGR
        elif grep -q 'serverType="NODE_AGENT"' "$idx" 2>/dev/null;         then type=NODEAGENT
        elif grep -q 'serverType="APPLICATION_SERVER"' "$idx" 2>/dev/null; then type=STANDALONE
        else type=OTHER; fi
        echo "PROFILE|$name|$p|$type|$cell|$node"
    done
}

# The cell as wsadmin sees it. Lines prefixed @@ so that wsadmin's own
# messages are told apart.
write_jython() {
    cat > "$TMP/cell.py" <<'PY'
def L(s):
    return [x.strip() for x in s.splitlines() if x.strip()]
def A(o, a):
    v = AdminConfig.showAttribute(o, a)
    if v is None:
        return ''
    return v
def state(node, server):
    try:
        if AdminControl.completeObjectName('type=Server,node=%s,process=%s,*' % (node, server)):
            return 'started'
        return 'stopped'
    except:
        return ''
cell = A(L(AdminConfig.list('Cell'))[0], 'name')
print '@@CELL|%s|wsadmin' % cell
for n in L(AdminConfig.list('Node')):
    nn = A(n, 'name')
    print '@@NODE|%s|%s|%s' % (cell, nn, A(n, 'hostName'))
    for e in L(AdminConfig.list('ServerEntry', n)):
        sn = A(e, 'serverName')
        print '@@SERVER|%s|%s|%s|%s|%s' % (cell, nn, sn, A(e, 'serverType'), state(nn, sn))
for c in L(AdminConfig.list('ServerCluster')):
    cn = A(c, 'name')
    print '@@CLUSTER|%s|%s' % (cell, cn)
    for m in L(AdminConfig.list('ClusterMember', c)):
        print '@@MEMBER|%s|%s|%s|%s' % (cell, cn, A(m, 'nodeName'), A(m, 'memberName'))
PY
}

cell_by_wsadmin() {   # cell_by_wsadmin <profile path>
    local ws="$1/bin/wsadmin.sh" out="$TMP/wsadmin.out"
    [ -f "$ws" ] || return 1
    [ -f "$TMP/cell.py" ] || write_jython
    if [ -n "$WAS_USER" ]; then
        "$ws" -lang jython -conntype SOAP -user "$WAS_USER" -password "$WAS_PASS" -f "$TMP/cell.py" > "$out" 2>&1 </dev/null
    else
        "$ws" -lang jython -conntype SOAP -f "$TMP/cell.py" > "$out" 2>&1 </dev/null
    fi
    if grep -q '^@@CELL|' "$out"; then
        sed -n 's/^@@//p' "$out"
        return 0
    fi
    note "wsadmin from ${1##*/} did not answer:"
    grep -E 'WASX|ADMN|Exception' "$out" | head -3 | sed 's/^/    /' >&2
    return 1
}

# The same picture from the profile's configuration repository, which a
# federated node keeps synchronised with the cell's.
cell_by_xml() {   # cell_by_xml <profile path> <cell>
    local root="$1/config/cells/$2" f
    [ -d "$root" ] || return 1
    echo "CELL|$2|xml"
    # One record per XML tag: RS="<". at() reads one attribute of the tag.
    for f in "$root"/nodes/*/serverindex.xml; do
        [ -f "$f" ] || continue
        f="${f%/serverindex.xml}"
        awk -v cell="$2" -v node="${f##*/}" '
            function at(r, n) {
                if (match(r, "[ \t\r\n]" n "=\"[^\"]*\"")) return substr(r, RSTART + length(n) + 3, RLENGTH - length(n) - 4)
                return ""
            }
            BEGIN { RS = "<" }
            /^[A-Za-z.]*:ServerIndex[ \t\r\n]/ { print "NODE|" cell "|" node "|" at($0, "hostName") }
            /^serverEntries[ \t\r\n]/ { print "SERVER|" cell "|" node "|" at($0, "serverName") "|" at($0, "serverType") "|" }
        ' "$f/serverindex.xml"
    done
    for f in "$root"/clusters/*/cluster.xml; do
        [ -f "$f" ] || continue
        awk -v cell="$2" '
            function at(r, n) {
                if (match(r, "[ \t\r\n]" n "=\"[^\"]*\"")) return substr(r, RSTART + length(n) + 3, RLENGTH - length(n) - 4)
                return ""
            }
            BEGIN { RS = "<" }
            /^[A-Za-z.]*:ServerCluster[ \t\r\n]/ { c = at($0, "name"); print "CLUSTER|" cell "|" c }
            /^members[ \t\r\n]/ { print "MEMBER|" cell "|" c "|" at($0, "nodeName") "|" at($0, "memberName") }
        ' "$f"
    done
}

collect() {
    local host short facts profiles p name path type cell node done_cells=" "
    host="${DISCOVER_HOSTNAME:-$(hostname)}"
    short="${host%%.*}"
    facts="$OUT_DIR/$short.facts"

    ask_env
    ENV_CODE="$(upper "$ENV_CODE")"
    profiles="$(collect_profiles)"
    [ -n "$profiles" ] && ask_credentials

    {
        echo "HOST|$short|$host|$ENV_CODE|$(date '+%Y-%m-%d %H:%M')"
        [ -f "$WAS_HOME/AppServer/bin/wsadmin.sh" ] && echo "WAS|$WAS_HOME"
        collect_ihs
        [ -n "$profiles" ] && printf '%s\n' "$profiles"
        # One reading per cell, from the deployment manager when this server
        # carries it - it sees the whole cell.
        printf '%s\n' "$profiles" | awk -F'|' 'NF{print ($4=="DMGR" ? 0 : 1) "|" $0}' | sort |
        while IFS='|' read -r _ _ name path type cell node; do
            case "$done_cells" in *" $cell "*) continue ;; esac
            [ "$type" = OTHER ] && continue
            note "cell $cell, read from profile $name"
            if cell_by_wsadmin "$path" || { note "reading the configuration repository instead"; cell_by_xml "$path" "$cell"; }; then
                done_cells="$done_cells$cell "
            fi
        done
    } > "$TMP/facts" || die "collection failed"
    mv "$TMP/facts" "$facts" || die "cannot write $facts"
    note "collected: $facts"
}

# ---------------------------------------------------------------------------
# Build
# ---------------------------------------------------------------------------

build() {
    local out="$OUT_DIR/hosts.yml" sel=""
    set -- "$OUT_DIR"/*.facts
    [ -f "$1" ] || die "no .facts file in $OUT_DIR - collect first"
    [ -n "$SELECT_ENV" ] && sel="$(upper "$SELECT_ENV")"

    awk -F'|' -v sel="$sel" -v summary="$TMP/summary" -v when="$(date '+%Y-%m-%d %H:%M')" '
    function q(s)     { gsub(/\\/, "\\\\", s); gsub(/"/, "\\\"", s); return "\"" s "\"" }
    function gname(s) { s = tolower(s); gsub(/[^a-z0-9_]/, "_", s); return s }
    function shortn(h){ sub(/\..*/, "", h); return h }
    function isort(a, n,   i, j, t) { for (i = 2; i <= n; i++) { t = a[i]; for (j = i - 1; j >= 1 && a[j] > t; j--) a[j + 1] = a[j]; a[j + 1] = t } }
    # a comma list, sorted, into a[1..n]
    function slist(s, a,   n) { n = split(s, a, ","); isort(a, n); return n }
    function addl(s, x) { return (s == "" ? x : s "," x) }
    function entry(e, env) { if (!(e in ent)) { ent[e] = 1; entN++; entL[entN] = e; ingroup(gname(env), e); envOf[gname(env)] = env } }
    function ingroup(g, e) { if (!((g, e) in inG)) { inG[g, e] = 1; if (!(g in grp)) { grp[g] = 1; grpL[++grpN] = g } } }
    function hv(e, line) { hvar[e] = hvar[e] line "\n" }
    function gv(g, line) { if (!(g in grp)) { grp[g] = 1; grpL[++grpN] = g } gvar[g] = gvar[g] line "\n" }
    function child(p, c) { if (!(p in grp)) { grp[p] = 1; grpL[++grpN] = p } if (!((p, c) in inC)) { inC[p, c] = 1; kids[p] = addl(kids[p], c) } }
    function say(s) { print s > summary }

    FNR == 1 { h = ""; skip = 0 }
    $1 == "HOST" { h = $2; if (sel != "" && toupper($4) != sel) { skip = 1; next } ahost[h] = $3; henv[h] = toupper($4); hwhen[h] = $5; hosts = addl(hosts, h); next }
    skip || h == "" { next }
    $1 == "WAS"      { washome[h] = $2 }
    $1 == "IHS_HOME" { ihshome[h] = $2 }
    $1 == "IHS"      { n = ++ihsN[h]; iname[h, n] = $2; idir[h, n] = $3; iconf[h, n] = $4; iports[h, n] = $5; istate[h, n] = $6; iver[h, n] = $7 }
    $1 == "PROFILE"  { n = ++prN[h]; pname[h, n] = $2; ppath[h, n] = $3; ptype[h, n] = $4; pcell[h, n] = $5; pnode[h, n] = $6 }
    $1 == "CELL"     { if (!($2 in cenv)) { cenv[$2] = henv[h]; csrc[$2] = $3; cells = addl(cells, $2) } else if ($3 == "wsadmin") csrc[$2] = $3 }
    $1 == "NODE"     { k = $2 SUBSEP $3; if (!(k in nhost)) { nhost[k] = $4; nodes[$2] = addl(nodes[$2], $3) } }
    $1 == "SERVER"   { k = $2 SUBSEP $3 SUBSEP $4
                       if (!(k in stype)) { stype[k] = $5; srvs[$2, $3] = addl(srvs[$2, $3], $4) }
                       if ($6 != "") sstate[k] = $6
                       if ($5 == "DEPLOYMENT_MANAGER") nkind[$2, $3] = "dmgr"
                       else if ($5 == "NODE_AGENT") nkind[$2, $3] = "nodeagents"
                       else if ($5 == "WEB_SERVER" && !(($2, $3) in nkind)) nkind[$2, $3] = "web" }
    $1 == "CLUSTER"  { k = $2 SUBSEP $3; if (!(k in clu)) { clu[k] = 1; clus[$2] = addl(clus[$2], $3) } }
    $1 == "MEMBER"   { k = $2 SUBSEP $3 SUBSEP $4 SUBSEP $5
                       if (!(k in mem)) { mem[k] = 1; mems[$2, $3] = addl(mems[$2, $3], $4 "/" $5)
                         nm[$2, $4, $3] = addl(nm[$2, $4, $3], $5)
                         if (!(($2, $4, $3) in ncs)) { ncs[$2, $4, $3] = 1; ncl[$2, $4] = addl(ncl[$2, $4], $3) } } }

    # the entry of a node: its cell, node, clusters and members
    function node_vars(e, c, nd,   a, n, i, b, m, j, cg) {
        hv(e, "was_cell_name: " q(c))
        hv(e, "was_node_name: " q(nd))
        ingroup("cell_" gname(c), e)
        n = slist(ncl[c, nd], a)
        if (n == 1) {
            hv(e, "was_cluster_name: " q(a[1]))
            hv(e, "was_cluster_member_names:")
            m = slist(nm[c, nd, a[1]], b); for (j = 1; j <= m; j++) hv(e, "  - " q(b[j]))
        }
        if (n > 0) hv(e, "was_clusters:")
        for (i = 1; i <= n; i++) {
            hv(e, "  " q(a[i]) ":")
            m = slist(nm[c, nd, a[i]], b); for (j = 1; j <= m; j++) hv(e, "    - " q(b[j]))
            cg = "cluster_" gname(a[i]); ingroup(cg, e); child("clusters", cg)
        }
        m = slist(srvs[c, nd], b); n = 0
        for (j = 1; j <= m; j++) if (stype[c, nd, b[j]] == "APPLICATION_SERVER") {
            if (!n++) hv(e, "was_node_servers:")
            hv(e, "  " q(b[j]) ": " q(sstate[c, nd, b[j]] == "" ? "unknown" : sstate[c, nd, b[j]]))
        }
        covered[c, nd] = 1
    }

    END {
        nh = slist(hosts, H)
        for (x = 1; x <= nh; x++) {
            h = H[x]; env = henv[h]
            say(env " / " h)
            # the machine: installation and IHS
            entry(h, env); hv(h, "ansible_host: " q(ahost[h]))
            if (h in washome) { ingroup("was_install", h); hv(h, "was_binaries_base_dir: " q(washome[h])) }
            if (h in ihshome) {
                ingroup("ihs", h); hv(h, "ihs_home: " q(ihshome[h]))
                dirs = ""
                for (i = 1; i <= ihsN[h]; i++) if (!((h, idir[h, i]) in dseen)) { dseen[h, idir[h, i]] = 1; dirs = addl(dirs, idir[h, i]) }
                hv(h, "ihs_instances: " q(dirs))
                if (ihsN[h] > 0) hv(h, "ihs_instance_details:")
                for (i = 1; i <= ihsN[h]; i++) {
                    hv(h, "  " q(iname[h, i]) ":")
                    hv(h, "    dir: " q(idir[h, i])); hv(h, "    conf: " q(iconf[h, i]))
                    hv(h, "    listen: " q(iports[h, i])); hv(h, "    state: " q(istate[h, i])); hv(h, "    version: " q(iver[h, i]))
                    say("  IHS        " iname[h, i] "  " iver[h, i] "  (" idir[h, i] ", listen " iports[h, i] ", " istate[h, i] ")")
                }
                if (ihsN[h] == 0) say("  IHS        no instance in " ihshome[h])
            }
            # the profiles
            for (i = 1; i <= prN[h]; i++) {
                e = h "-" pname[h, i]; c = pcell[h, i]; nd = pnode[h, i]
                entry(e, env); hv(e, "ansible_host: " q(ahost[h])); hv(e, "was_profile_name: " q(pname[h, i]))
                if (ptype[h, i] == "DMGR") { ingroup("dmgr", e); hv(e, "was_dmgr_profile_name: " q(pname[h, i])) }
                else if (ptype[h, i] == "NODEAGENT") ingroup("nodeagents", e)
                else if (ptype[h, i] == "STANDALONE") ingroup("standalone", e)
                node_vars(e, c, nd)
                say("  profile    " pname[h, i] "  " ptype[h, i] "  cell " c "  node " nd)
            }
        }
        # nodes the cell knows on servers that were not collected
        nc = slist(cells, C)
        for (x = 1; x <= nc; x++) {
            c = C[x]; m = slist(nodes[c], N)
            for (j = 1; j <= m; j++) {
                nd = N[j]; if ((c, nd) in covered) continue
                k = nkind[c, nd]; if (k != "dmgr" && k != "nodeagents") continue
                e = shortn(nhost[c, nd]) "-" nd
                entry(e, cenv[c]); ingroup(k, e)
                hv(e, "# not collected: run discover-hosts.sh on " nhost[c, nd] " for its profile name")
                hv(e, "ansible_host: " q(nhost[c, nd]))
                node_vars(e, c, nd)
            }
            # the cell group: its picture, for a survey or a limit
            g = "cell_" gname(c)
            gv(g, "was_cell_name: " q(c)); gv(g, "was_cell_source: " q(csrc[c]))
            gv(g, "was_cell_nodes:")
            for (j = 1; j <= m; j++) gv(g, "  " q(N[j]) ": " q(nhost[c, N[j]]))
            n = slist(clus[c], K)
            if (n) gv(g, "was_cell_clusters:")
            say("CELL " c " (" cenv[c] ", read by " csrc[c] ")")
            for (i = 1; i <= n; i++) {
                gv(g, "  " q(K[i]) ":"); p = slist(mems[c, K[i]], b)
                for (y = 1; y <= p; y++) gv(g, "    - " q(b[y]))
                say("  cluster    " K[i] ": " mems[c, K[i]])
            }
            w = 0
            for (j = 1; j <= m; j++) { p = slist(srvs[c, N[j]], b); for (y = 1; y <= p; y++) if (stype[c, N[j], b[y]] == "WEB_SERVER") {
                if (!w++) gv(g, "was_cell_webservers:")
                gv(g, "  - " q(N[j] "/" b[y])) } }
            child("cells", g)
        }
        for (i = 1; i <= grpN; i++) if (grpL[i] in envOf) envg = addl(envg, grpL[i])
        child("was_servers", "was_install"); child("was_servers", "dmgr"); child("was_servers", "nodeagents")

        print "---"
        print "# Written by inventories/discover/discover-hosts.sh on " when "."
        print "# Read from the servers themselves - re-run it rather than editing by hand."
        print "#"
        print "# Groups: one per environment (lowercase), then what each entry is:"
        print "#   was_install  ihs  dmgr  nodeagents  standalone"
        print "#   cells/cell_<cell>  clusters/cluster_<cluster>  was_servers"
        print "# In AWX: limit a job to <env>:&dmgr, cluster_<cluster>, ihs..."
        print "# Entries: <server> the machine, <server>-<profile> each profile."
        print ""
        print "all:"
        print "  children:"
        # environments first, with every host variable; the other groups only name hosts
        isort(entL, entN)
        ne = slist(envg, G); printed_n = 0
        for (x = 1; x <= ne; x++) order[++printed_n] = G[x]
        split("was_install,ihs,dmgr,nodeagents,standalone,was_servers,cells,clusters", fixed, ",")
        for (x = 1; x <= 8; x++) if (fixed[x] in grp) order[++printed_n] = fixed[x]
        for (x = 1; x <= printed_n; x++) top[order[x]] = 1
        for (x = 1; x <= printed_n; x++) {
            g = order[x]; print ""; print "    " g ":"
            if (g in envOf) print "      # environment " envOf[g]
            if (g in kids) { print "      children:"; k = slist(kids[g], b)
                for (y = 1; y <= k; y++) { cg = b[y]; print "        " cg ":"
                    if (cg in top) continue
                    if (cg in gvar) { print "          vars:"; n = split(gvar[cg], L, "\n"); for (i = 1; i < n; i++) print "            " L[i] }
                    hs = 0; for (j = 1; j <= entN; j++) if ((cg, entL[j]) in inG) { if (!hs++) print "          hosts:"; print "            " entL[j] ":" } } }
            hs = 0
            for (j = 1; j <= entN; j++) {
                e = entL[j]; if (!((g, e) in inG)) continue
                if (!hs++) print "      hosts:"
                if ((g in envOf) && (e in hvar)) { print "        " e ":"; n = split(hvar[e], L, "\n"); for (i = 1; i < n; i++) print "          " L[i] }
                else print "        " e ":"
            }
        }
    }' "$@" > "$TMP/hosts.yml" || die "build failed"
    mv "$TMP/hosts.yml" "$out" || die "cannot write $out"
    echo >&2
    cat "$TMP/summary" >&2 2>/dev/null
    echo >&2
    note "written: $out"
}

[ -n "$DO_COLLECT" ] && collect
[ -n "$DO_BUILD" ] && build
exit 0
