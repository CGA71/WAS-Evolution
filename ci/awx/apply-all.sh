#!/usr/bin/env bash
# Run every apply-*.sh of ci/awx against one AWX, in the order of install.md:
# asked once - the AWX instance (awx-instances.properties), the AD account,
# its password - then each script in turn, none asking again.
#
#   bash ci/awx/apply-all.sh                    everything
#   bash ci/awx/apply-all.sh --from fixpack     resume at a step (after a failure)
#   bash ci/awx/apply-all.sh --only cacerts     one step, or several: --only survey,fixpack
#   bash ci/awx/apply-all.sh --list             the steps, nothing run
#
# Steps, in order (the name is the script's, without apply- and .sh):
#
#   promote                promote.sh $AWX_PROMOTE - only when AWX_PROMOTE is
#                          set (a tag vX.Y.Z): the project's version first, so
#                          the templates find the playbooks of that version
#   cell-workflow          inventory "WAS AIX", templates 0-8, the workflow
#   templates              configuration templates 9-23
#   survey                 forms and Job type prompt - again after templates,
#                          to cover the templates it added
#   cacerts                before fixpack: AWX_FIXPACK_CACERTS_GROUP wires it
#                          into the fix pack workflow
#   fixpack                fix pack templates and workflow
#   application-workflows  application deploy / decommission, portal
#   certificates           certificate templates of one organisation:
#                          AWX_INVENTORY is "WAS AIX" here unless
#                          AWX_CERT_INVENTORY or AWX_PORTAL_INVENTORY says
#                          otherwise
#
# Each script keeps its own variables (install.md section 4): set them before
# running this one and they reach it. The first failure stops the run and
# names the --from that resumes it. Every script is re-runnable, so running
# all of them again changes nothing that is already right.

set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

STEPS="promote cell-workflow templates survey cacerts fixpack application-workflows certificates"

say() { printf '\n== %s\n' "$*"; }
die() { printf '   FAIL  %s\n' "$*" >&2; exit 1; }

from="" only=""
while [ $# -gt 0 ]; do
    case "$1" in
        --from) from="${2:-}"; shift 2 || die "--from needs a step" ;;
        --only) only="${2:-}"; shift 2 || die "--only needs a step" ;;
        --list) for s in $STEPS; do printf '%s\n' "$s"; done; exit 0 ;;
        -h|--help) sed -n '2,30p' "$0"; exit 0 ;;
        *) die "unknown argument \"$1\" (--from <step>, --only <step>[,<step>], --list)" ;;
    esac
done
known() { case " $STEPS " in *" $1 "*) return 0 ;; esac; return 1; }
[ -z "$from" ] || known "$from" || die "unknown step \"$from\": one of $STEPS"
for s in ${only//,/ }; do known "$s" || die "unknown step \"$s\": one of $STEPS"; done

# The steps to run, in order.
run=""
started=$([ -z "$from" ] && echo 1 || echo 0)
for s in $STEPS; do
    [ "$s" = "$from" ] && started=1
    [ "$started" = 1 ] || continue
    if [ -n "$only" ]; then
        case ",$only," in *",$s,"*) ;; *) continue ;; esac
    fi
    run="$run $s"
done
[ -n "$run" ] || die "no step to run"

# Which AWX, as whom: asked once, exported to every script.
. "$HERE/awx-target.sh"

WORKDIR="$(python3 -c 'import tempfile; print(tempfile.mkdtemp(prefix="awx-"))')"
[ -d "$WORKDIR" ] || die "could not create the temporary directory"
trap 'rm -rf "$WORKDIR"' EXIT

if [ -z "${AWX_TOKEN_FILE:-}" ]; then
    # The password typed once, into a 0600 netrc every script reuses
    # (AWX_NETRC_FILE); it never reaches a command line or the environment.
    IFS= read -rsp "AWX password for $AWX_USER: " _awx_pw </dev/tty \
        || die "could not read the AWX password from the terminal"
    printf '\n' >&2
    [ -n "$_awx_pw" ] || die "empty AWX password"
    _host="${API#*://}"; _host="${_host%%/*}"
    ( umask 077
      printf 'machine %s login %s password %s\n' "$_host" "$AWX_USER" "$_awx_pw" > "$WORKDIR/netrc" )
    unset _awx_pw
    export AWX_NETRC_FILE="$WORKDIR/netrc"
    AUTH=(--netrc-file "$AWX_NETRC_FILE")
else
    [ -r "$AWX_TOKEN_FILE" ] || die "cannot read AWX_TOKEN_FILE ($AWX_TOKEN_FILE)"
    ( umask 077
      printf 'Authorization: Bearer %s\n' "$(tr -d ' \r\n' < "$AWX_TOKEN_FILE")" > "$WORKDIR/auth.header" )
    AUTH=(-H "@$WORKDIR/auth.header")
fi

# A wrong password stops here, before the first script, not in the middle.
if [ -n "${AWX_CA_FILE:-}" ]; then CURL_TLS=(--cacert "$AWX_CA_FILE"); else CURL_TLS=(-k); fi
code="$(curl -sS -o /dev/null -w '%{http_code}' "${CURL_TLS[@]}" --noproxy '*' "${AUTH[@]}" "${API%/}/me/")" \
    || die "AWX does not answer at $API"
case "$code" in
    200) ;;
    401|403) die "AWX refuses $AWX_USER (HTTP $code): account or password" ;;
    *) die "AWX answered HTTP $code at ${API%/}/me/" ;;
esac

done_steps=""
for s in $run; do
    say "$s"
    case "$s" in
        promote)
            if [ -z "${AWX_PROMOTE:-}" ]; then
                printf '   --    skipped: AWX_PROMOTE is not set (a tag vX.Y.Z)\n'
                continue
            fi
            cmd=(bash "$HERE/promote.sh" "$AWX_PROMOTE") ;;
        certificates)
            if [ -n "${AWX_CERT_INVENTORY:-}" ]; then
                cmd=(env AWX_INVENTORY="$AWX_CERT_INVENTORY" bash "$HERE/apply-certificates.sh")
            elif [ -n "${AWX_PORTAL_INVENTORY:-}" ]; then
                cmd=(bash "$HERE/apply-certificates.sh")
            else
                cmd=(env AWX_INVENTORY="${AWX_CELL_INVENTORY:-WAS AIX}" bash "$HERE/apply-certificates.sh")
            fi ;;
        *)  cmd=(bash "$HERE/apply-$s.sh") ;;
    esac
    if ! "${cmd[@]}"; then
        printf '\n   FAIL  %s - done before it:%s\n' "$s" "${done_steps:- none}" >&2
        printf '         fix, then resume: bash ci/awx/apply-all.sh --from %s\n' "$s" >&2
        exit 1
    fi
    done_steps="$done_steps $s"
done

say "done on ${AWX_INSTANCE:-$API}:$done_steps"
