#!/bin/sh
# Read-only collection for the incident audit. POSIX sh: AIX and Linux.
# usage: collect_system.sh DAYS MAX_LINES DIR...
# Command lines of processes are not copied: they can carry passwords.
DAYS=$1
MAX=$2
shift 2

section() { echo "@@SECTION $1"; }

echo "@@HOST $(hostname)"
section "date";    date
section "uptime";  uptime
section "systeme"; uname -a
section "disques"; df -k 2>/dev/null
section "memoire"
if command -v lsps >/dev/null 2>&1; then lsps -a; vmstat 1 2; else free -m 2>/dev/null; fi
section "processus_java"
ps -eo user,pid,etime,args 2>/dev/null | awk '/[j]ava/ {print $1, $2, $3, $NF}'
section "ports_ecoute"
netstat -an 2>/dev/null | grep LISTEN | head -60
section "erreurs_systeme"
if command -v errpt >/dev/null 2>&1; then
    errpt 2>/dev/null | head -80
elif command -v journalctl >/dev/null 2>&1; then
    journalctl -p err --since "$DAYS days ago" --no-pager -o short-iso 2>/dev/null | tail -80
fi
section "connexions"; last 2>/dev/null | head -40

for dir in "$@"; do
    [ -d "$dir" ] || continue
    find "$dir" -type f \( -name 'BinaryAudit*.log' \) -mtime "-$DAYS" 2>/dev/null |
        while IFS= read -r f; do echo "@@AUDITLOG $f"; done
    find "$dir" -type f \( -name 'SystemOut*.log' -o -name 'startServer.log' \
        -o -name 'stopServer.log' -o -name 'native_stderr.log' \) -mtime "-$DAYS" 2>/dev/null |
        while IFS= read -r f; do
            echo "@@LOG $f"
            grep -E ' [EFW] |[A-Z][A-Z0-9]{3,4}[0-9]{4}[EFW]:|WSVR0001I|WSVR0024I|WSVR0606W|ADMU3000I|ADMU4000I|OutOfMemory' "$f" 2>/dev/null |
                tail -n "$MAX" | cut -c 1-600
        done
done
exit 0
