#!/bin/sh
# Stop or start WAS processes: application server JVMs a batch at a time, in
# parallel - and the node agent, and the deployment manager.
# Run as the account the JVMs run as (was) - never root: a kill reaches only
# that account's processes, which is exactly the set this script may touch.
#
#   jvm_batch.sh discover
#       one line per process of every profile under $WAS_PROFILES_DIR:
#       profile|cell|node|server|xmx_mb|state|pid|type
#       type: APPLICATION_SERVER, NODE_AGENT, DEPLOYMENT_MANAGER (xmx 0)
#   jvm_batch.sh stop  <profile>:<server> ...
#       the stop command of each, all at once - stopServer.sh <server>,
#       stopNode.sh for nodeagent, stopManager.sh for dmgr, the names WAS
#       itself gives those two; a process still alive after
#       $JVM_STOP_TIMEOUT seconds gets SIGTERM, then SIGKILL after
#       $JVM_KILL_GRACE seconds.  One line each:  server|stopped|killed|...
#   jvm_batch.sh start <profile>:<server> ...
#       startServer.sh for each, all at once, then each waited for until
#       its SystemOut.log says open for e-business (WSVR0001I/WSVR0002I),
#       at most $JVM_START_TIMEOUT seconds more.  One line each:
#       server|started|...  server|FAILED|...
#   jvm_batch.sh sweep <profile>:<server> ...
#       after a stop: every java still running for the server - the server
#       itself, or a stop command's client still waiting for its status -
#       is given $JVM_KILL_GRACE seconds to end, then gets SIGTERM, then
#       SIGKILL, and is waited for until gone from the process table.
#       One line each:  server|clean|  server|swept|pids  server|STILL-RUNNING|pids
#   jvm_batch.sh javas <profile> ...
#       every java still running whose arguments name the profile, whatever
#       its server: one line each, pid|args. Nothing: the profile is down.
#   jvm_batch.sh purge <profile> ...
#       every java of the profile ended as sweep ends a server's: waited
#       for, SIGTERM, SIGKILL, waited for.  One line each, as sweep's.
#
# Environment: WAS_PROFILES_DIR, WAS_LOG_ROOT (optional, a moved LOG_ROOT),
# JVM_XMX_UNSET_MB, JVM_STOP_TIMEOUT, JVM_KILL_GRACE, JVM_START_TIMEOUT,
# WAS_STOP_USER / WAS_STOP_PASSWORD (optional, for stopServer.sh when
# administrative security is on and soap.client.props holds no credentials).
#
# POSIX sh only: /bin/sh is ksh on AIX, bash is not in the base system.

WORK="${TMPDIR:-/tmp}/jvm_batch.$$"
mkdir -p "$WORK" && chmod 700 "$WORK"
trap 'rm -rf "$WORK"' 0

# The live pid of a server, or nothing. The pid file first - under the
# profile's logs/, or under a moved LOG_ROOT - and only if the pid inside is
# alive: a JVM that died leaves its file behind.
pid_of() {
    files="$1/logs/$2/$2.pid"
    [ -n "$WAS_LOG_ROOT" ] && files="$WAS_LOG_ROOT/$2/$2.pid $files"
    for f in $files; do
        if [ -f "$f" ]; then
            p=$(cat "$f" 2>/dev/null)
            if [ -n "$p" ] && kill -0 "$p" 2>/dev/null; then echo "$p"; return; fi
        fi
    done
    # No live pid file: the process list, by profile and server name.
    running | awk -v c="$1/config" -v s="$2" '{ sub("/*$", "", $2) } $2 == c && $5 == s { print $1; exit }'
}

# A process and every descendant of it, deepest first, get the signal $1.
# A stop command is a shell that starts a java: killing the shell alone
# leaves that java behind, still waiting for its status - and a fix pack
# then refuses, a java of the home running.
kill_tree() {
    for c in $(ps -eo pid,ppid 2>/dev/null | awk -v p="$2" 'NR > 1 && $2 == p { print $1 }'); do
        kill_tree "$1" "$c"
    done
    kill "-$1" "$2" 2>/dev/null
}

# The java processes still running for a server: its program a java, its
# arguments naming the profile (a path under it) and the server, as a word.
# The server's own JVM and a stop or start command's client both match; a
# tail on one of its logs does not (its program is not a java).
leftovers() {
    ps -eo pid,args 2>/dev/null | awk -v prof="$1" -v srv="$2" -v me="$$" '
        NR > 1 && $1 != me && $2 ~ /\/java$/ {
            hp = 0; hs = 0
            for (i = 3; i <= NF; i++) {
                if ($i == srv) hs = 1
                if ($i == prof || index($i, prof "/") == 1) hp = 1
            }
            if (hp && hs) print $1
        }'
}

# Every java of a profile, whatever its server: pid|args.
javas() {
    ps -eo pid,args 2>/dev/null | awk -v prof="$1" -v me="$$" '
        NR > 1 && $1 != me && $2 ~ /\/java$/ {
            for (i = 3; i <= NF; i++)
                if ($i == prof || index($i, prof "/") == 1) { print $1 "|" substr($0, index($0, $2), 200); break }
        }'
}

# Waits until the pids "$2" (a command listing them) are gone, at most $1
# seconds. Gone: nothing listed any more.
wait_gone() {
    w=0
    while [ -n "$(eval "$2")" ] && [ "$w" -lt "$1" ]; do
        sleep 2; w=$((w + 2))
    done
}

# The javas listed by "$2" waited for, killed if they do not end, and waited
# for again: a process in its stop is given $JVM_KILL_GRACE seconds to end on
# its own, then SIGTERM, then SIGKILL - and only a process gone from the
# process table counts. One line: label|clean|  label|swept|pids
# label|STILL-RUNNING|pids
reap() {
    label="$1"; list="$2"
    pids=$(eval "$list" | tr '\n' ' ')
    if [ -z "$pids" ]; then echo "$label|clean|"; return; fi
    grace="${JVM_KILL_GRACE:-30}"
    wait_gone "$grace" "$list"
    for p in $(eval "$list"); do kill_tree 15 "$p"; done
    wait_gone "$grace" "$list"
    for p in $(eval "$list"); do kill_tree 9 "$p"; done
    wait_gone "$grace" "$list"
    left=$(eval "$list" | tr '\n' ' ')
    if [ -n "$left" ]; then
        echo "$label|STILL-RUNNING|$left|java still running after SIGTERM and SIGKILL"
    else
        echo "$label|swept|$pids"
    fi
}

sweep_one() {
    reap "$2" "leftovers '$1' '$2'"
}

# Every java of a profile, whatever its server, ended the same way.
purge_one() {
    reap "$1" "javas '$1' | cut -d'|' -f1"
}

# The maximum heap of a server, in MB: -Xmx in its generic JVM arguments
# wins, as it does at run time; else maximumHeapSize; else the unset value.
xmx_of() {
    sx="$1"
    gen=$(sed -n 's/.*genericJvmArguments="\([^"]*\)".*/\1/p' "$sx" | head -1)
    x=$(printf '%s\n' "$gen" | sed -n 's/.*-Xmx\([0-9][0-9]*\)\([kKmMgG]\{0,1\}\).*/\1 \2/p' | head -1)
    if [ -n "$x" ]; then
        set -- $x
        case "$2" in
            g|G) echo $(( $1 * 1024 )) ;;
            k|K) echo $(( $1 / 1024 )) ;;
            m|M) echo "$1" ;;
            *)   echo $(( $1 / 1048576 )) ;;
        esac
        return
    fi
    m=$(sed -n 's/.*maximumHeapSize="\([0-9][0-9]*\)".*/\1/p' "$sx" | head -1)
    echo "${m:-${JVM_XMX_UNSET_MB:-256}}"
}

# The running WAS processes, as ps shows them: every one is a java whose
# arguments end with  com.ibm.ws.runtime.WsServer <profile>/config <cell>
# <node> <server>.  One line each:  pid profile_config cell node server
running() {
    ps -eo pid,args 2>/dev/null | awk '{
        for (i = 2; i < NF; i++) if ($i == "com.ibm.ws.runtime.WsServer") {
            print $1, $(i+1), $(i+2), $(i+3), $(i+4); break
        }
    }'
}

# Every profile on this machine, each path once: first the ones a running
# process belongs to (nothing to declare), then the ones WAS registered
# ($WAS_HOME/properties/profileRegistry.xml), then any directory under
# $WAS_PROFILES_DIR - so a stopped process is found too.
# A machine may carry one installation per profile (AppServerDmgr,
# AppServerNode1...) side by side: the registries and profiles/ of every
# installation next to $WAS_HOME are read too, so a stopped process whose
# profile lives in a sibling installation is still found.
profiles() {
    base=""; [ -n "$WAS_HOME" ] && base=$(dirname "$WAS_HOME")
    {
        running | awk '{ sub("/config/*$", "", $2); print $2 }'
        for reg in ${WAS_HOME:+"$WAS_HOME/properties/profileRegistry.xml"} \
                   ${base:+"$base"/*/properties/profileRegistry.xml}; do
            [ -f "$reg" ] && grep '<profile ' "$reg" | sed -n 's/.* path="\([^"]*\)".*/\1/p'
        done
        for d in "$WAS_PROFILES_DIR"/* ${base:+"$base"/*/profiles/*}; do
            [ -d "$d" ] && echo "$d"
        done
    } | awk '!seen[$0]++'
}

# A value of setupCmdLine.sh: VAR=value, VAR="value" or export VAR=value.
setup_value() {
    sed -n "s/^[ 	]*\(export[ 	]*\)\{0,1\}$2=[\"']\{0,1\}\([^\"' 	]*\).*/\2/p" "$1" | head -1
}

# A profile that yields nothing says why, on a line with no "|", so the
# playbook can show it without taking it for a process.
discover() {
    found=no
    for prof in $(profiles); do
        found=yes
        setup="$prof/bin/setupCmdLine.sh"
        if [ ! -f "$setup" ]; then echo "skip: $prof - no bin/setupCmdLine.sh"; continue; fi
        cell=$(setup_value "$setup" WAS_CELL)
        node=$(setup_value "$setup" WAS_NODE)
        idx="$prof/config/cells/$cell/nodes/$node/serverindex.xml"
        if [ ! -r "$idx" ]; then echo "skip: $prof - cannot read $idx"; continue; fi
        # serverEntries are one line each; their attributes in any order.
        grep '<serverEntries' "$idx" | while read -r entry; do
            srv=$(printf '%s\n' "$entry" | sed -n 's/.*serverName="\([^"]*\)".*/\1/p')
            typ=$(printf '%s\n' "$entry" | sed -n 's/.*serverType="\([^"]*\)".*/\1/p')
            case "$typ" in
                APPLICATION_SERVER|NODE_AGENT|DEPLOYMENT_MANAGER) ;;
                *) continue ;;
            esac
            xmx=0
            if [ "$typ" = APPLICATION_SERVER ]; then
                sx="$prof/config/cells/$cell/nodes/$node/servers/$srv/server.xml"
                [ -f "$sx" ] || continue
                xmx=$(xmx_of "$sx")
            fi
            pid=$(pid_of "$prof" "$srv")
            state=stopped; [ -n "$pid" ] && state=running
            echo "$prof|$cell|$node|$srv|$xmx|$state|$pid|$typ"
        done
    done
    [ "$found" = yes ] || echo "skip: no profile in $WAS_HOME/properties/profileRegistry.xml nor under $WAS_PROFILES_DIR"
}

# The command that stops or starts a process: the node agent and the
# deployment manager have their own, under the names WAS gives them.
control() {
    case "$2" in
        nodeagent) echo "$1/bin/${3}Node.sh" ;;
        dmgr)      echo "$1/bin/${3}Manager.sh" ;;
        *)         echo "$1/bin/${3}Server.sh $2" ;;
    esac
}

stop_one() {
    prof="$1"; srv="$2"
    pid=$(pid_of "$prof" "$srv")
    if [ -z "$pid" ]; then echo "$srv|already-stopped|"; return; fi
    cmd=$(control "$prof" "$srv" stop)
    if [ -n "$WAS_STOP_USER" ]; then
        $cmd -username "$WAS_STOP_USER" -password "$WAS_STOP_PASSWORD" < /dev/null > "$WORK/$srv.stop.log" 2>&1 &
    else
        # stdin closed: a stop command asking for a login fails at once
        # instead of waiting for an answer that never comes.
        $cmd < /dev/null > "$WORK/$srv.stop.log" 2>&1 &
    fi
    client=$!
    t=0; rc=""
    while kill -0 "$pid" 2>/dev/null && [ "$t" -lt "${JVM_STOP_TIMEOUT:-300}" ]; do
        # The stop command ended but the JVM lives on: it failed - waiting
        # for the timeout would only lose time. The JVM gets the kill grace
        # to finish going down, then the kill.
        if [ -z "$rc" ] && ! kill -0 "$client" 2>/dev/null; then
            wait "$client" 2>/dev/null; rc=$?
            e=0
            while kill -0 "$pid" 2>/dev/null && [ "$e" -lt "${JVM_KILL_GRACE:-30}" ]; do
                sleep 2; e=$((e + 2))
            done
            t=$((t + e))
            break
        fi
        sleep 5; t=$((t + 5))
    done
    if ! kill -0 "$pid" 2>/dev/null; then
        # The JVM is down: its stop command gets the kill grace to report
        # and end, then it goes, its java with it.
        e=0
        while [ -z "$rc" ] && kill -0 "$client" 2>/dev/null && [ "$e" -lt "${JVM_KILL_GRACE:-30}" ]; do
            sleep 2; e=$((e + 2))
        done
        kill_tree 9 "$client"
        wait "$client" 2>/dev/null
        echo "$srv|stopped|$pid|${t}s"
        return
    fi
    # Why the stop command did not stop it, kept for the result line.
    why=$(tail -3 "$WORK/$srv.stop.log" 2>/dev/null | tr '\n' ' ' | tr '|' '/')
    if [ -n "$rc" ]; then
        why="stop command ended rc=$rc after ${t}s, JVM still alive: $why"
    else
        why="stop exceeded ${JVM_STOP_TIMEOUT:-300}s: $why"
    fi
    # The JVM is killed - TERM first, so it can still write its last logs,
    # then KILL.
    # The stop command goes first, its java with it: left behind, it waits
    # for a status that never comes, and a fix pack sees a java of the home.
    kill_tree 9 "$client"
    kill -15 "$pid" 2>/dev/null
    g=0
    while kill -0 "$pid" 2>/dev/null && [ "$g" -lt "${JVM_KILL_GRACE:-30}" ]; do
        sleep 2; g=$((g + 2))
    done
    if kill -0 "$pid" 2>/dev/null; then
        kill -9 "$pid" 2>/dev/null
        sleep 2
    fi
    if kill -0 "$pid" 2>/dev/null; then
        echo "$srv|STILL-RUNNING|$pid|stop and kill both failed - $why"
    else
        echo "$srv|killed|$pid|$why"
    fi
}

# The SystemOut.log a start of the server writes to: under a moved LOG_ROOT
# when the server has a directory there, else under the profile's logs/.
out_log() {
    if [ -n "$WAS_LOG_ROOT" ] && [ -d "$WAS_LOG_ROOT/$2" ]; then
        echo "$WAS_LOG_ROOT/$2/SystemOut.log"
    else
        echo "$1/logs/$2/SystemOut.log"
    fi
}

lines_of() {
    if [ -f "$1" ]; then wc -l < "$1" | tr -d ' '; else echo 0; fi
}

# The server opened for e-business since line $2 of its log $1:
# WSVR0001I, or WSVR0002I (open, problems during the startup). A log shorter
# than it was has been rotated: read whole.
opened() {
    [ -f "$1" ] || return 1
    from="$2"; [ "$(lines_of "$1")" -lt "$from" ] && from=0
    tail -n "+$((from + 1))" "$1" | grep -q 'WSVR000[12]I'
}

# A JVM is started when it is open for e-business, not when its process
# exists: startServer.sh of a managed server ends rc=255 when its node agent
# is down, the JVM still loading its applications. The start waits for the
# server's log to say so - the lines written since the start command - at
# most $JVM_START_TIMEOUT seconds after that command; a JVM that dies first,
# or is not open by then, is FAILED. A SystemOut.log not there yet (a first
# start, logs purged) is waited for as well. A server logging with HPEL (a
# logdata directory, no SystemOut.log) has nothing to read: its running
# process is taken as started.
start_one() {
    prof="$1"; srv="$2"
    pid=$(pid_of "$prof" "$srv")
    if [ -n "$pid" ]; then echo "$srv|already-running|$pid"; return; fi
    log=$(out_log "$prof" "$srv")
    before=$(lines_of "$log")
    $(control "$prof" "$srv" start) -timeout "${JVM_START_TIMEOUT:-600}" < /dev/null > "$WORK/$srv.start.log" 2>&1
    rc=$?
    pid=$(pid_of "$prof" "$srv")
    if [ -z "$pid" ]; then
        echo "$srv|FAILED|rc=$rc|$(tail -3 "$WORK/$srv.start.log" 2>/dev/null | tr '\n' ' ')"
        return
    fi
    note=""; [ "$rc" -ne 0 ] && note="start command rc=$rc, "
    if [ ! -f "$log" ] && [ -d "$(dirname "$log")/logdata" ]; then
        echo "$srv|started|$pid|${note}process up, HPEL log - no SystemOut.log to read"
        return
    fi
    w=0
    while ! opened "$log" "$before" && kill -0 "$pid" 2>/dev/null && [ "$w" -lt "${JVM_START_TIMEOUT:-600}" ]; do
        sleep 2; w=$((w + 2))
    done
    if opened "$log" "$before"; then
        if [ -z "$note" ]; then echo "$srv|started|$pid"
        else echo "$srv|started|$pid|${note}open for e-business after ${w}s more"; fi
    elif ! kill -0 "$pid" 2>/dev/null; then
        echo "$srv|FAILED|rc=$rc|pid $pid died before it was open for e-business - $log"
    else
        echo "$srv|FAILED|rc=$rc|pid $pid up but not open for e-business after ${w}s more - $log"
    fi
}

mode="$1"; shift
case "$mode" in
    discover) discover ;;
    javas) for prof in "$@"; do javas "$prof"; done ;;
    purge) for prof in "$@"; do purge_one "$prof"; done ;;
    stop|start|sweep)
        n=0
        for ps in "$@"; do
            n=$((n + 1))
            # <profile>:<server>, cut at the LAST colon: a server name has
            # none, a path might.
            ( "${mode}_one" "${ps%:*}" "${ps##*:}" > "$WORK/result.$n" ) &
        done
        wait
        cat "$WORK"/result.* 2>/dev/null
        ;;
    *) echo "usage: $0 discover | stop|start|sweep <profile>:<server>... | javas|purge <profile>..." >&2; exit 2 ;;
esac
