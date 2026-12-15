#!/usr/bin/env bash
# Run the apply-*.sh of ci/awx against one AWX, in the order of install.md:
# asked once - the phase, the AWX instance (awx-instances.properties), the AD
# account, its password - then each script in turn, none asking again.
#
#   bash ci/awx/apply-all.sh                    the phase asked from a menu
#   bash ci/awx/apply-all.sh install            a phase named (AWX_PHASE too)
#   bash ci/awx/apply-all.sh --from fixpack     resume at a step (after a failure)
#   bash ci/awx/apply-all.sh --only cacerts     one step, or several: --only survey,fixpack
#   bash ci/awx/apply-all.sh --list             the phases and the steps, nothing run
#
# Phases - a named set of steps, run in the order below:
#
#   install       EVERYTHING, cacerts included: an AWX set up from nothing,
#                 or brought back in line with the repository. The tools the
#                 scripts need are checked first (curl, python3, PyYAML).
#   cell          cell-workflow templates survey
#   cacerts       cacerts
#   fixpack       cacerts fixpack - the cacerts job first, so that
#                 AWX_FIXPACK_CACERTS_GROUP can wire it into the workflow
#   applications  application-workflows certificates
#   discover      discover - the inventory discovery job
#   export        awx-transfer.py export: the AWX chosen written to a JSON file
#   import        awx-transfer.py import of such a file into the AWX chosen:
#                 a dry run first, then applied once confirmed
#   transfer      export from one AWX, then import into another - the source
#                 and the target are each asked (instance, password)
#
#   AWX_TRANSFER_FILE  the export file (default awx-export-<instance>-<date>.json
#                      in the current directory; asked by import when unset)
#   AWX_EXPORT_ARGS    what to export (default: --project "WAS Evolution"
#                      --all-workflows), as on awx-transfer.py's command line
#   AWX_IMPORT_ARGS    import options, e.g. --project-branch "WAS Evolution=fab"
#                      --schedules (see install.md section 6)
#   AWX_IMPORT_YES=1   apply after the dry run without asking; without a
#                      terminal and without it, import stops after the dry run
#   AWX_TARGET_INSTANCE    transfer: the target instance, asked when unset
#   AWX_TARGET_TOKEN_FILE  transfer with tokens: the target AWX's token
#
# Without a terminal and without a phase, --from or --only: install.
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
#   discover               inventory discovery: hosts.yml read from a list of
#                          servers, delivered to the group discover_report
#
# Each script keeps its own variables (install.md section 4): set them before
# running this one and they reach it. The first failure stops the run and
# names the --from that resumes it. Every script is re-runnable, so running
# all of them again changes nothing that is already right.

set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

STEPS="promote cell-workflow templates survey cacerts fixpack application-workflows certificates discover"

PHASES="install cell cacerts fixpack applications discover export import transfer"
phase_steps() {
    case "$1" in
        install)      printf '%s' "$STEPS" ;;
        cell)         printf '%s' "cell-workflow templates survey" ;;
        cacerts)      printf '%s' "cacerts" ;;
        fixpack)      printf '%s' "cacerts fixpack" ;;
        applications) printf '%s' "application-workflows certificates" ;;
        discover)     printf '%s' "discover" ;;
        export)       printf '%s' "export" ;;
        import)       printf '%s' "import" ;;
        transfer)     printf '%s' "export import" ;;
    esac
}
phase_text() {
    case "$1" in
        install)      printf '%s' "everything, cacerts included (prerequisites checked first)" ;;
        cell)         printf '%s' "the cell: workflow, templates 0-23, forms" ;;
        cacerts)      printf '%s' "the cacerts job, on the WAS AIX inventory" ;;
        fixpack)      printf '%s' "cacerts, then the fix packs (JVM batches, IHS, come back, audit)" ;;
        applications) printf '%s' "application workflows, portal, certificates" ;;
        discover)     printf '%s' "the inventory discovery job: hosts.yml read from the servers" ;;
        export)       printf '%s' "awx-transfer.py: this AWX written to a JSON file" ;;
        import)       printf '%s' "awx-transfer.py: a JSON file replayed here (dry run, then confirm)" ;;
        transfer)     printf '%s' "export from one AWX, import into another" ;;
    esac
}

say() { printf '\n== %s\n' "$*"; }
die() { printf '   FAIL  %s\n' "$*" >&2; exit 1; }

from="" only="" phase="${AWX_PHASE:-}"
while [ $# -gt 0 ]; do
    case "$1" in
        --from) from="${2:-}"; shift 2 || die "--from needs a step" ;;
        --only) only="${2:-}"; shift 2 || die "--only needs a step" ;;
        --list)
            printf 'phases:\n'
            for p in $PHASES; do printf '   %-13s %s\n                 = %s\n' "$p" "$(phase_text "$p")" "$(phase_steps "$p")"; done
            printf 'steps:\n'
            for s in $STEPS; do printf '   %s\n' "$s"; done
            exit 0 ;;
        -h|--help) sed -n '2,65p' "$0"; exit 0 ;;
        -*) die "unknown argument \"$1\" (<phase>, --from <step>, --only <step>[,<step>], --list)" ;;
        *)  phase="$1"; shift ;;
    esac
done
if [ -n "$phase" ]; then
    case " $PHASES " in *" $phase "*) ;; *) die "unknown phase \"$phase\": one of $PHASES" ;; esac
elif [ -z "$from" ] && [ -z "$only" ]; then
    if { : </dev/tty; } 2>/dev/null; then
        printf 'Phases:\n' >&2
        n=0
        for p in $PHASES; do n=$((n + 1)); printf '   %d  %-13s %s\n' "$n" "$p" "$(phase_text "$p")" >&2; done
        IFS= read -rp "Phase [1-$n or name, Enter = install]: " phase </dev/tty || die "could not read the phase"
        phase="${phase:-install}"
        case "$phase" in
            *[!0-9]*) ;;
            *) [ "$phase" -ge 1 ] && [ "$phase" -le "$n" ] || die "no phase $phase"
               phase="$(printf '%s\n' $PHASES | sed -n "${phase}p")" ;;
        esac
        case " $PHASES " in *" $phase "*) ;; *) die "unknown phase \"$phase\": one of $PHASES" ;; esac
    else
        phase=install
    fi
fi
known() { case " $STEPS " in *" $1 "*) return 0 ;; esac; return 1; }
[ -z "$from" ] || known "$from" || die "unknown step \"$from\": one of $STEPS"
for s in ${only//,/ }; do known "$s" || die "unknown step \"$s\": one of $STEPS"; done

# The steps to run, in order: the phase's, from --from, limited to --only.
pool="$STEPS"
[ -z "$phase" ] || pool="$(phase_steps "$phase")"
[ -z "$from" ] || case " $pool " in *" $from "*) ;; *) die "step \"$from\" is not in phase $phase ($pool)" ;; esac
run=""
started=$([ -z "$from" ] && echo 1 || echo 0)
for s in $pool; do
    [ "$s" = "$from" ] && started=1
    [ "$started" = 1 ] || continue
    if [ -n "$only" ]; then
        case ",$only," in *",$s,"*) ;; *) continue ;; esac
    fi
    run="$run $s"
done
[ -n "$run" ] || die "no step to run"
[ -z "$phase" ] || printf '   phase %s:%s\n' "$phase" "$run" >&2

# The tools the scripts use, checked before anything is asked or changed -
# always for install, which runs them all.
if [ "$phase" = install ]; then
    say "prerequisites"
    for t in bash curl python3; do
        command -v "$t" >/dev/null 2>&1 || die "$t is missing: the AWX scripts need it"
        printf '   ok    %s\n' "$t"
    done
    if python3 -c 'import yaml' 2>/dev/null; then
        printf '   ok    PyYAML (cacerts: the inventory groups become a list in the form)\n'
    else
        printf '   --    PyYAML missing: the cacerts form asks the group as free text\n'
    fi
    for f in "$HERE"/surveys/*.json; do
        python3 -c 'import json,sys; json.load(open(sys.argv[1], encoding="utf-8"))' "$f" 2>/dev/null \
            || die "$f is not valid JSON"
    done
    printf '   ok    %s forms (surveys/*.json) parse\n' "$(ls "$HERE"/surveys/*.json | wc -l | tr -d ' ')"
    [ -n "${AWX_FIXPACK_CACERTS_GROUP:-}" ] \
        && printf '   ok    the fix pack workflow will chain cacerts on group %s\n' "$AWX_FIXPACK_CACERTS_GROUP" \
        || printf '   --    AWX_FIXPACK_CACERTS_GROUP unset: the cacerts job is created, not chained after the fix pack\n'
fi

WORKDIR="$(python3 -c 'import tempfile; print(tempfile.mkdtemp(prefix="awx-"))')"
[ -d "$WORKDIR" ] || die "could not create the temporary directory"
trap 'rm -rf "$WORKDIR"' EXIT
if [ -n "${AWX_CA_FILE:-}" ]; then CURL_TLS=(--cacert "$AWX_CA_FILE"); else CURL_TLS=(-k); fi

# Which AWX, as whom, password checked: asked once, exported to every script.
# Called again by transfer for the target AWX.
awx_login() {
. "$HERE/awx-target.sh"

if [ -z "${AWX_TOKEN_FILE:-}" ]; then
    # The password typed once, into a 0600 netrc every script reuses
    # (AWX_NETRC_FILE); it never reaches a command line or the environment.
    IFS= read -rsp "AWX password for $AWX_USER: " _awx_pw </dev/tty \
        || die "could not read the AWX password from the terminal"
    printf '\n' >&2
    [ -n "$_awx_pw" ] || die "empty AWX password"
    _host="${API#*://}"; _host="${_host%%/*}"
    ( umask 077
      printf 'machine %s login %s password %s\n' "$_host" "$AWX_USER" "$_awx_pw" >> "$WORKDIR/netrc" )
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
local code
code="$(curl -sS -o /dev/null -w '%{http_code}' "${CURL_TLS[@]}" --noproxy '*' "${AUTH[@]}" "${API%/}/me/")" \
    || die "AWX does not answer at $API"
case "$code" in
    200) ;;
    401|403) die "AWX refuses $AWX_USER (HTTP $code): account or password" ;;
    *) die "AWX answered HTTP $code at ${API%/}/me/" ;;
esac
}

# Arguments given as one string (AWX_EXPORT_ARGS...), split as a shell would,
# quotes included, into the array ARGS.
split_args() {
    ARGS=()
    local a
    while IFS= read -r -d '' a; do ARGS+=("$a"); done < <(python3 -c '
import shlex, sys
for a in shlex.split(sys.argv[1]):
    sys.stdout.write(a + "\0")' "$1")
}

awx_login
SOURCE_API="$API"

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
        export)
            [ -n "${AWX_TRANSFER_FILE:-}" ] \
                || AWX_TRANSFER_FILE="$PWD/awx-export-${AWX_INSTANCE:-awx}-$(date +%Y%m%d-%H%M).json"
            split_args "${AWX_EXPORT_ARGS:---project \"${AWX_PROJECT:-WAS Evolution}\" --all-workflows}"
            cmd=(python3 "$HERE/awx-transfer.py" export -o "$AWX_TRANSFER_FILE" "${ARGS[@]}") ;;
        import)
            if [ "$phase" = transfer ] && [ -n "$done_steps" ]; then
                say "target AWX"
                unset AWX_API AWX_INSTANCE API
                [ -z "${AWX_TARGET_INSTANCE:-}" ] || export AWX_INSTANCE="$AWX_TARGET_INSTANCE"
                [ -z "${AWX_TARGET_TOKEN_FILE:-}" ] || export AWX_TOKEN_FILE="$AWX_TARGET_TOKEN_FILE"
                awx_login
                [ "$API" != "$SOURCE_API" ] || die "the target is the source ($API): nothing to transfer"
            fi
            if [ -z "${AWX_TRANSFER_FILE:-}" ]; then
                IFS= read -rp "Export file to import: " AWX_TRANSFER_FILE </dev/tty \
                    || die "set AWX_TRANSFER_FILE (the file to import)"
            fi
            [ -r "$AWX_TRANSFER_FILE" ] || die "cannot read $AWX_TRANSFER_FILE"
            split_args "${AWX_IMPORT_ARGS:-}"
            python3 "$HERE/awx-transfer.py" import "$AWX_TRANSFER_FILE" --dry-run "${ARGS[@]}" \
                || { printf '\n   FAIL  import dry run on %s\n' "$API" >&2; exit 1; }
            if [ "${AWX_IMPORT_YES:-0}" != 1 ]; then
                answer=""
                IFS= read -rp "Apply this import on ${AWX_INSTANCE:-$API}? [y/N] " answer </dev/tty 2>/dev/null \
                    || { printf '   --    no terminal and AWX_IMPORT_YES unset: dry run only\n'; continue; }
                case "$answer" in y|Y|yes|o|O|oui) ;; *) printf '   --    not applied\n'; continue ;; esac
            fi
            cmd=(python3 "$HERE/awx-transfer.py" import "$AWX_TRANSFER_FILE" "${ARGS[@]}") ;;
        *)  cmd=(bash "$HERE/apply-$s.sh") ;;
    esac
    if ! "${cmd[@]}"; then
        printf '\n   FAIL  %s - done before it:%s\n' "$s" "${done_steps:- none}" >&2
        printf '         fix, then resume: bash ci/awx/apply-all.sh %s--from %s\n' "${phase:+$phase }" "$s" >&2
        exit 1
    fi
    done_steps="$done_steps $s"
    [ "$s" != export ] || printf '   ok    written: %s\n' "$AWX_TRANSFER_FILE"
done

say "done on ${AWX_INSTANCE:-$API}${phase:+, phase $phase}:$done_steps"
