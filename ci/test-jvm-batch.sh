#!/bin/sh
# The JVM batch script, against a fake WAS profile - no WAS, no server.
#
# A profile with five servers: a node agent (stopNode.sh / startNode.sh), a JVM that stops
# when asked, one that ignores both the stop command and SIGTERM (it must be
# killed), one already stopped, and one whose -Xmx is in its generic JVM
# arguments. Checks: discovery and -Xmx reading, the stop / kill path, the
# start, and that a second start leaves a running JVM alone.
#
#   sh ci/test-jvm-batch.sh
set -eu

HERE=$(cd "$(dirname "$0")" && pwd)
J="$HERE/../ansible_collections/wasevo/websphere/roles/traditional/jvm_batch/files/jvm_batch.sh"
T=$(mktemp -d)
P="$T/profiles/Node1Test"
C="$P/config/cells/TEST90Cell/nodes/Node1Test"
# `|| true`: under set -e a kill of a process already gone would end the
# script with status 1 after every check had passed, and before the rm.
cleanup() {
    for f in "$P"/logs/*/*.pid; do [ -f "$f" ] && kill -9 "$(cat "$f")" 2>/dev/null || true; done
    rm -rf "$T"
}
trap cleanup 0
fail() { echo "FAIL: $*"; exit 1; }

mkdir -p "$P/bin" "$C/servers"
printf 'WAS_CELL=TEST90Cell\nWAS_NODE=Node1Test\n' > "$P/bin/setupCmdLine.sh"
cat > "$C/serverindex.xml" <<'EOF'
<serverindex:ServerIndex xmi:version="2.0">
  <serverEntries xmi:id="ServerEntry_1" serverName="nodeagent" serverType="NODE_AGENT">
  <serverEntries xmi:id="ServerEntry_2" serverDisplayName="APP512" serverName="APP512" serverType="APPLICATION_SERVER">
  <serverEntries xmi:id="ServerEntry_3" serverName="APP1024" serverType="APPLICATION_SERVER" serverUniqueId="y">
  <serverEntries xmi:id="ServerEntry_4" serverName="APPXMX" serverType="APPLICATION_SERVER">
  <serverEntries xmi:id="ServerEntry_5" serverName="APPHANG" serverType="APPLICATION_SERVER">
</serverindex:ServerIndex>
EOF
for s in APP512 APP1024 APPXMX APPHANG; do mkdir -p "$C/servers/$s" "$P/logs/$s"; done
mkdir -p "$P/logs/nodeagent"
echo '<jvmEntries xmi:id="J" initialHeapSize="256" maximumHeapSize="512" genericJvmArguments="">' > "$C/servers/APP512/server.xml"
echo '<jvmEntries xmi:id="J" maximumHeapSize="1024">' > "$C/servers/APP1024/server.xml"
echo '<jvmEntries xmi:id="J" maximumHeapSize="512" genericJvmArguments="-Xms1g -Xmx2g -Dx=y">' > "$C/servers/APPXMX/server.xml"
echo '<jvmEntries xmi:id="J">' > "$C/servers/APPHANG/server.xml"

# Fake JVMs: APP512 stops on request; APPHANG ignores the stop and SIGTERM.
#
# Not children of this script, as a real JVM is not: a child killed while
# this script waits in a $(...) stays a zombie until reaped, and kill -0 -
# what jvm_batch.sh asks - answers "alive" for a zombie. A wrapper shell
# starts each one, waits for it, reaps it when it dies.
spawn() { # spawn <pid file> <command...>
    f="$1"; shift
    sh -c '"$@" & echo $! > "$0"; wait' "$f" "$@" > /dev/null 2>&1 &
    while [ ! -s "$f" ]; do sleep 1; done
}
spawn "$P/logs/APP512/APP512.pid" sleep 600
spawn "$P/logs/nodeagent/nodeagent.pid" sleep 600
spawn "$P/logs/APPHANG/APPHANG.pid" sh -c 'trap "" TERM; while :; do sleep 1; done'
cat > "$P/bin/stopServer.sh" <<'EOF'
#!/bin/sh
[ "$1" = APPHANG ] && { sleep 600; exit 1; }
kill "$(cat "$(dirname "$0")/../logs/$1/$1.pid")"
EOF
# A started JVM writes "open for e-business" (WSVR0001I) in its SystemOut.log.
# APP1024 comes up but its start command ends rc=255, as startServer.sh of a
# managed server does when its node agent is down - and it is open for
# e-business only 3 seconds later: the start must wait for it. A server with
# a never.<name> file in logs/ runs but never opens.
cat > "$P/bin/startServer.sh" <<'EOF'
#!/bin/sh
L="$(dirname "$0")/../logs"
sleep 600 > /dev/null 2>&1 &
echo $! > "$L/$1/$1.pid"
[ -f "$L/never.$1" ] && exit 0
if [ "$1" = APP1024 ]; then
    ( sleep 3; echo "WSVR0001I: Server $1 open for e-business" >> "$L/$1/SystemOut.log" ) > /dev/null 2>&1 &
    exit 255
fi
echo "WSVR0001I: Server $1 open for e-business" >> "$L/$1/SystemOut.log"
exit 0
EOF
cat > "$P/bin/stopNode.sh" <<'EOF'
#!/bin/sh
kill "$(cat "$(dirname "$0")/../logs/nodeagent/nodeagent.pid")"
EOF
cat > "$P/bin/startNode.sh" <<'EOF'
#!/bin/sh
sleep 600 > /dev/null 2>&1 &
echo $! > "$(dirname "$0")/../logs/nodeagent/nodeagent.pid"
echo "WSVR0001I: Server nodeagent open for e-business" >> "$(dirname "$0")/../logs/nodeagent/SystemOut.log"
EOF
chmod +x "$P/bin/"*.sh

export WAS_PROFILES_DIR="$T/profiles" JVM_STOP_TIMEOUT=6 JVM_KILL_GRACE=4 JVM_START_TIMEOUT=10

echo "== discover"
out=$(sh "$J" discover | cut -d'|' -f4-6,8 | sort)
echo "$out"
echo "$out" | grep -qx 'APP512|512|running|APPLICATION_SERVER'   || fail "APP512 not read as 512 MB, running"
echo "$out" | grep -qx 'APP1024|1024|stopped|APPLICATION_SERVER' || fail "APP1024 not read as 1024 MB, stopped"
echo "$out" | grep -qx 'APPXMX|2048|stopped|APPLICATION_SERVER'  || fail "-Xmx2g in the generic arguments is not 2048 MB"
echo "$out" | grep -qx 'APPHANG|256|running|APPLICATION_SERVER'  || fail "an unset maximum heap is not counted at 256 MB"
echo "$out" | grep -qx 'nodeagent|0|running|NODE_AGENT'          || fail "the node agent was not read as a node agent"

echo "== stop"
out=$(sh "$J" stop "$P:APP512" "$P:APPHANG" "$P:APP1024")
echo "$out"
echo "$out" | grep -q '^APP512|stopped|'         || fail "APP512 was not stopped by its stop command"
echo "$out" | grep -q '^APPHANG|killed|'         || fail "APPHANG was not killed after the timeout"
echo "$out" | grep -q '^APP1024|already-stopped' || fail "APP1024 was not left alone"

echo "== start"
out=$(sh "$J" start "$P:APP512" "$P:APP1024")
echo "$out"
echo "$out" | grep -q '^APP512|started|'  || fail "APP512 did not start"
echo "$out" | grep -q '^APP1024|started|.*rc=255.*open for e-business' || fail "APP1024, open for e-business after a start rc=255, is not reported started"
touch "$P/logs/never.APPXMX"
out=$(JVM_START_TIMEOUT=4 sh "$J" start "$P:APPXMX")
echo "$out"
echo "$out" | grep -q '^APPXMX|FAILED|.*not open for e-business' || fail "a JVM up but never open for e-business is not FAILED"
kill "$(cat "$P/logs/APPXMX/APPXMX.pid")"; rm -f "$P/logs/APPXMX/APPXMX.pid" "$P/logs/never.APPXMX"
out=$(sh "$J" start "$P:APP512")
echo "$out" | grep -q '^APP512|already-running|' || fail "a running JVM was started again"

echo "== node agent"
out=$(sh "$J" stop "$P:nodeagent")
echo "$out"; echo "$out" | grep -q '^nodeagent|stopped|' || fail "stopNode.sh was not used for the node agent"
out=$(sh "$J" start "$P:nodeagent")
echo "$out"; echo "$out" | grep -q '^nodeagent|started|' || fail "startNode.sh was not used for the node agent"

echo "== sweep and purge"
# A java left behind for a server - a stop command's client still waiting
# for its status, with its parent shell already gone - must be found by its
# profile and its server, waited for, killed, and gone; javas must see it for
# the profile, and purge must end every java of the profile the same way.
# The process table is read with ps -eo: where this ps has no -o (a slim
# image without procps, Git Bash) there is nothing to read - skipped. AIX has it.
if ! ps -eo pid,args > /dev/null 2>&1; then
    echo "   skipped: this ps has no -o"
else
    mkdir -p "$T/jdk/bin"
    # A real binary named java (a copy of sh), so ps shows java as the program.
    cp "$(command -v sh)" "$T/jdk/bin/java"
    decoy() {
        "$T/jdk/bin/java" -c 'while :; do sleep 1; done' com.ibm.ws.management.tools.WsServerStop "$P/config" TEST90Cell Node1Test "$1" > /dev/null 2>&1 &
        sleep 1
    }
    decoy APP1024
    out=$(sh "$J" javas "$P")
    echo "$out"
    echo "$out" | grep -q 'WsServerStop' || fail "javas did not see the java left for the profile"
    out=$(JVM_KILL_GRACE=2 sh "$J" sweep "$P:APP1024" "$P:APPXMX")
    echo "$out"
    echo "$out" | grep -q '^APPXMX|clean|' || fail "a server with nothing left is not reported clean"
    echo "$out" | grep -q '^APP1024|swept|' || fail "the java left for APP1024 was not swept"
    [ -z "$(sh "$J" javas "$P" | grep WsServerStop)" ] || fail "the java left for APP1024 still runs after the sweep"
    decoy SOMEOTHER
    out=$(JVM_KILL_GRACE=2 sh "$J" purge "$P")
    echo "$out"
    echo "$out" | grep -q "^$P|swept|" || fail "purge did not end the java left for the profile"
    [ -z "$(sh "$J" javas "$P" | grep WsServerStop)" ] || fail "a java of the profile still runs after the purge"
    out=$(sh "$J" purge "$P")
    echo "$out" | grep -q "^$P|clean|" || fail "a profile with no java is not reported clean"
fi

echo "jvm_batch.sh: discover, stop, kill and start behave"
