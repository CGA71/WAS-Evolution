# Sourced by every script in ci/awx: which AWX, as whom. Sets API (the AWX
# API URL) and AWX_USER (the AD account), then exports AWX_API, AWX_USER and
# AWX_INSTANCE so that a script run by another (apply-cell-workflow.sh runs
# apply-survey.sh) targets the same AWX without asking again.
#
#   AWX_INSTANCE   an instance name from awx-instances.properties; asked from
#                  a menu when absent
#   AWX_API        an API URL, used as is: skips the menu (another AWX than
#                  the ones listed, or a nested run)
#   AWX_USER       the AD account; asked when absent
#
# The password is asked afterwards by the script itself (or AWX_TOKEN_FILE
# replaces it): see README.md in this directory.
#
# bash only, no sed -E, no GNU options: it runs on AIX as well.

_awx_props="${AWX_INSTANCES_FILE:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/awx-instances.properties}"

# _awx_prop <key>: the value of <key> in the properties file, empty if none.
_awx_prop() {
    local k v
    while IFS='=' read -r k v; do
        k="${k%$'\r'}"; v="${v%$'\r'}"
        case "$k" in ''|'#'*) continue ;; esac
        [ "$k" = "$1" ] && { printf '%s' "$v"; return 0; }
    done < "$_awx_props"
    return 0
}

# _awx_instances: the instance names, in the file's order.
_awx_instances() {
    local k v
    while IFS='=' read -r k v; do
        k="${k%$'\r'}"
        case "$k" in *.url) printf '%s\n' "${k%.url}" ;; esac
    done < "$_awx_props"
}

_awx_ask() {   # _awx_ask <prompt> <variable>
    IFS= read -rp "$1" "$2" </dev/tty || {
        printf '   FAIL  cannot ask "%s" without a terminal: set %s\n' "$1" "$3" >&2
        exit 1
    }
}

if [ -n "${AWX_API:-}" ]; then
    API="$AWX_API"
else
    [ -r "$_awx_props" ] || {
        printf '   FAIL  cannot read %s (the list of AWX instances)\n' "$_awx_props" >&2
        exit 1
    }
    _awx_list="$(_awx_instances)"
    [ -n "$_awx_list" ] || {
        printf '   FAIL  no <name>.url in %s\n' "$_awx_props" >&2
        exit 1
    }
    if [ -z "${AWX_INSTANCE:-}" ]; then
        printf 'AWX instances (%s):\n' "$_awx_props" >&2
        for _i in $_awx_list; do
            printf '   %-6s %s\n' "$_i" "$(_awx_prop "$_i.serves")" >&2
        done
        _awx_ask "AWX instance [$(printf '%s' "$_awx_list" | tr '\n' '/')]: " AWX_INSTANCE AWX_INSTANCE
    fi
    case "
$_awx_list
" in
        *"
$AWX_INSTANCE
"*) ;;
        *) printf '   FAIL  unknown AWX instance "%s": one of %s\n' "$AWX_INSTANCE" \
               "$(printf '%s' "$_awx_list" | tr '\n' ' ')" >&2
           exit 1 ;;
    esac
    API="$(_awx_prop "$AWX_INSTANCE.url")"
    [ -n "$API" ] || { printf '   FAIL  %s.url is empty in %s\n' "$AWX_INSTANCE" "$_awx_props" >&2; exit 1; }
fi

if [ -z "${AWX_USER:-}" ]; then
    _awx_ask "AD account: " AWX_USER AWX_USER
fi
[ -n "$AWX_USER" ] || { printf '   FAIL  empty AD account\n' >&2; exit 1; }

printf '   AWX   %s%s, as %s\n' "${AWX_INSTANCE:+$AWX_INSTANCE - }" "$API" "$AWX_USER" >&2
export AWX_API="$API" AWX_USER AWX_INSTANCE
unset _awx_list _i
