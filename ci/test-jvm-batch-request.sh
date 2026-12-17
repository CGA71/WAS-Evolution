#!/bin/sh
# The JVM batch asked for, as AWX hands it over.
#
# A multiple select question gives a list - {"jvm_batch": ["DMGR"]} - where the
# collection's own form gives a value. The list used to read as the text
# "['DMGR']": the play went to the nodeagents group instead of dmgr, and the
# role's request check refused a batch it did not know. A one-answer list is
# that answer; several answers stay refused, one batch per launch.
#
# ansible-playbook --list-hosts resolves the play's hosts with the extra vars,
# contacting nothing.
#
#   sh ci/test-jvm-batch-request.sh        (from the repository root)

set -eu
PB_DIR="ansible_collections/wasevo/websphere/playbooks"
fail=0

# hosts <playbook> <extra vars JSON> <expected host, the only one listed>
hosts() {
    got="$(ansible-playbook -i inventories/aix "$PB_DIR/$1" --list-hosts -e "$2" 2>/dev/null \
        | sed -n '/hosts (/,$p' | sed 1d | awk 'NF {print $1}' | sort | tr '\n' ' ' | sed 's/ $//')"
    if [ "$got" = "$3" ]; then
        echo "ok    $1 $2 -> $got"
    else
        echo "FAIL  $1 $2 -> $got (expected $3)"
        fail=1
    fi
}

# value <extra vars JSON> <expected _jvm_batch> - the role's expression, vars/main.yml
value() {
    expr="$(sed -n 's/^_jvm_batch: "\(.*\)"$/\1/p' \
        ansible_collections/wasevo/websphere/roles/traditional/jvm_batch/vars/main.yml)"
    got="$(ANSIBLE_LOAD_CALLBACK_PLUGINS=1 ANSIBLE_STDOUT_CALLBACK=json \
        ansible localhost -c local -m ansible.builtin.debug -a "msg=$expr" -e "$1" 2>/dev/null \
        | python3 -c 'import json,sys
d = json.load(sys.stdin)
print(d["plays"][0]["tasks"][0]["hosts"]["localhost"]["msg"])')"
    if [ "$got" = "$2" ]; then
        echo "ok    _jvm_batch $1 = $got"
    else
        echo "FAIL  _jvm_batch $1 = $got (expected $2)"
        fail=1
    fi
}

for pb in traditional_jvm_stop.yml traditional_jvm_start.yml; do
    hosts "$pb" '{"jvm_batch": "DMGR"}'   ServeurAIX-dmgr
    hosts "$pb" '{"jvm_batch": ["DMGR"]}' ServeurAIX-dmgr
    hosts "$pb" '{"jvm_batch": ["1024"]}' ServeurAIX-node
done

value '{"jvm_batch": "DMGR"}'           DMGR
value '{"jvm_batch": ["DMGR"]}'         DMGR
value '{"jvm_batch": 1024}'             1024
value '{"jvm_batch": ["512", "1024"]}'  512,1024

exit $fail
