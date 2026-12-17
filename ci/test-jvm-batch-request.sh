#!/bin/sh
# The JVM batch asked for, as AWX hands it over, and the hosts that act on it.
#
# A multiple select question gives a list - {"jvm_batch": ["DMGR"]} - where the
# collection's own form gives a value. A one-answer list is that answer;
# several answers stay refused, one batch per launch.
#
# The play runs on was_install (the machine's own entry, the name every other
# job of a workflow runs under) and on the asked group; tasks/jvm_machine.yml
# keeps one host per machine carrying what is asked. A workflow limited to the
# machine name used to end "skipping: no hosts matched": the play took only
# the group's entries, under their own names, outside the limit.
#
# The inventory below is fictitious, shaped like a site's: three machines, a
# deployment manager on the first, a node on each of the two others - each
# role an entry of its own on the same ansible_host. The selection is run for
# real, on localhost (ansible_connection local), with the playbook's own hosts
# line and tasks file; the role is not run.
#
#   sh ci/test-jvm-batch-request.sh        (from the repository root)

set -eu
PB_DIR="ansible_collections/wasevo/websphere/playbooks"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
fail=0

cat > "$T/hosts.yml" <<'EOF'
all:
  vars:
    ansible_connection: local
    ansible_python_interpreter: "{{ ansible_playbook_python }}"
  children:
    was_install:
      hosts:
        m1: {ansible_host: m1}
        m2: {ansible_host: m2}
        m3: {ansible_host: m3}
    dmgr:
      hosts:
        m1-dmgr: {ansible_host: m1}
    nodeagents:
      hosts:
        m2-node: {ansible_host: m2}
        m3-node: {ansible_host: m3}
EOF

# The stop playbook's hosts line, the role replaced by a marker task.
python3 - "$PB_DIR/traditional_jvm_stop.yml" "$T/play.yml" "$(pwd)/$PB_DIR/tasks/jvm_machine.yml" <<'EOF'
import sys, yaml
src, out, tasks = sys.argv[1:4]
play = yaml.safe_load(open(src, encoding="utf-8"))[0]
yaml.safe_dump([{
    "name": "selection", "hosts": play["hosts"], "gather_facts": False,
    "pre_tasks": [{"ansible.builtin.import_tasks": tasks}],
    "tasks": [{"name": "ACTS", "ansible.builtin.debug": {"msg": "ACTS"}}],
}], open(out, "w", encoding="utf-8"), sort_keys=False)
EOF

# acting <extra vars JSON> <expected hosts, space separated> [limit]
acting() {
    got="$(ANSIBLE_LOAD_CALLBACK_PLUGINS=1 ANSIBLE_STDOUT_CALLBACK=json \
        ansible-playbook -i "$T/hosts.yml" "$T/play.yml" -e "$1" ${3:+--limit "$3"} 2>/dev/null \
        | python3 -c 'import json,sys
d = json.load(sys.stdin)
acts = [t for p in d["plays"] for t in p["tasks"] if t["task"]["name"] == "ACTS"]
print(" ".join(sorted(h for t in acts for h, r in t["hosts"].items() if not r.get("skipped"))))' \
        || echo "<no run>")"
    if [ "$got" = "$2" ]; then
        echo "ok    $1 ${3:+limit $3 }-> ${got:-nobody}"
    else
        echo "FAIL  $1 ${3:+limit $3 }-> ${got:-nobody} (expected ${2:-nobody})"
        fail=1
    fi
}

# The deployment manager: its machine, under the machine's name.
acting '{"jvm_batch": "DMGR"}'           "m1"
acting '{"jvm_batch": ["DMGR"]}'         "m1"
acting '{"jvm_batch": "DMGR"}'           "m1"      m1
acting '{"jvm_batch": "DMGR"}'           "m1-dmgr" m1-dmgr
acting '{"jvm_batch": "DMGR"}'           ""        m2
# The nodes: every node's machine, or the one the limit names.
acting '{"jvm_batch": "NODEAGENT"}'      "m2 m3"
acting '{"jvm_batch": ["1024"]}'         "m2 m3"
acting '{"jvm_batch": "512"}'            "m2"      m2
acting '{"jvm_batch": "512"}'            "m3"      m3-node
acting '{"jvm_batch": "512"}'            ""        m1
# jvm_hosts names the hosts itself.
acting '{"jvm_batch": "DMGR", "jvm_hosts": "dmgr"}' "m1-dmgr"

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

value '{"jvm_batch": "DMGR"}'           DMGR
value '{"jvm_batch": ["DMGR"]}'         DMGR
value '{"jvm_batch": 1024}'             1024
value '{"jvm_batch": ["512", "1024"]}'  512,1024

exit $fail
