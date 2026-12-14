#!/bin/sh
# Read-only collection for the incident audit. POSIX sh: AIX and Linux.
# usage: collect_system.sh DAYS MAX_LINES FROM ORDER DIR...
# FROM is yyyymmddHHMM or "-"; ORDER is the logs' date order, MDY or DMY.
# With FROM, the first MAX_LINES lines since then; without, the last ones.
# Command lines of processes are not copied: they can carry passwords.
DAYS=$1
MAX=$2
FROM=$3
ORDER=$4
shift 4

since() {
    if [ "$FROM" = "-" ]; then
        tail -n "$MAX"
    else
        awk -v from="$FROM" -v order="$ORDER" '/^\[/ {
            split(substr($1, 2), d, "/"); split($2, h, ":")
            y = d[3] + 0; if (y < 100) y += 2000
            m = (order == "DMY") ? d[2] : d[1]; day = (order == "DMY") ? d[1] : d[2]
            if (y * 100000000 + m * 1000000 + day * 10000 + h[1] * 100 + h[2] >= from + 0) print
        }' | head -n "$MAX"
    fi
}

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
            grep -E ' [EFW] |[A-Z][A-Z0-9]{3,4}[0-9]{4}[EFW]:|WSVR0001I|WSVR0024I|WSVR0606W|WSVR0200I|WSVR0221I|ADMU3000I|ADMU4000I|OutOfMemory' "$f" 2>/dev/null |
                since | cut -c 1-600
        done
    # The cells of this machine, and which server carries which application.
    find "$dir" -type f -name serverindex.xml 2>/dev/null |
        while IFS= read -r f; do
            cell=${f#*/config/cells/}
            echo "@@CELL ${cell%%/*}"
            awk '/<serverEntries / { s = ""; if (match($0, /serverName="[^"]*"/)) s = substr($0, RSTART + 12, RLENGTH - 13) }
                 /<deployedApplications>/ && s != "" {
                     a = $0; sub(/.*<deployedApplications>/, "", a); sub(/<.*/, "", a); sub(/.*\//, "", a)
                     print "@@APP " s "|" a }' "$f"
        done
done
exit 0
