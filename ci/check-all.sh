#!/usr/bin/env bash
# Every static check of the collection, in one job (the "checks" job of
# .gitlab-ci.yml). They used to be eight jobs, eight pods, eight installs:
#
#   yamllint  ansible-lint  syntax  jvm-batch  model-matrix  pilot-render
#   stub-unit  portal-unit
#
# Each step runs even when an earlier one failed, its output in
# check-logs/<step>.log; the job ends with a table and fails when one step
# did. ansible-lint is advisory, as it was: a failure shows, it does not fail
# the job (ANSIBLE_LINT_BLOCKING=1 makes it blocking).
#
#   bash ci/check-all.sh                    every step
#   bash ci/check-all.sh syntax stub-unit   some of them
#
# The toolchain comes from ci/offline (sh ci/offline/install.sh full). No
# server is reached and nothing is downloaded. The targets are AIX servers:
# nothing here tests the Linux container the job runs in.

set -uo pipefail

COLLECTION="${COLLECTION:-ansible_collections/wasevo/websphere}"
AIX_INVENTORY="${AIX_INVENTORY:-inventories/aix}"
LOGS="${CHECK_LOGS:-check-logs}"
export PATH="/opt/node/bin:$PATH"
mkdir -p "$LOGS"

# --- the steps ---------------------------------------------------------------

step_yamllint() {
    yamllint .
}

step_ansible_lint() {
    # --offline: ansible-lint would otherwise install requirements.yml from
    # galaxy.ansible.com itself; the collections are installed already.
    ansible-lint --offline "$COLLECTION"
}

# THE ENVIRONMENT HAS TO BE PASSED, EVEN HERE. Most playbooks take their host
# pattern from was_environment; Ansible renders `hosts` before it parses
# anything else, so a syntax check without it fails on "'was_environment' is
# undefined". The value is arbitrary: --syntax-check matches no host and
# contacts nothing. One line per playbook: inventory | playbook | extra vars.
SYNTAX_TABLE='
-                | pilot_render_matrix.yml               |
-                | model_validate.yml                    | -e was_environment=SYNTAX
was              | forge_preflight.yml                   | -e was_environment=SYNTAX
was              | traditional_config.yml                | -e was_environment=SYNTAX
was              | traditional_incident_audit.yml        | -e was_environment=SYNTAX
was              | traditional_cluster.yml               | -e was_environment=SYNTAX
was              | traditional_cluster_members.yml       | -e was_environment=SYNTAX
was              | traditional_j2c.yml                   | -e was_environment=SYNTAX
was              | traditional_jdbc.yml                  | -e was_environment=SYNTAX
was              | traditional_shared_libraries.yml      | -e was_environment=SYNTAX
was              | traditional_sibus.yml                 | -e was_environment=SYNTAX
was              | traditional_jms.yml                   | -e was_environment=SYNTAX
was              | traditional_transactions.yml          | -e was_environment=SYNTAX
was              | traditional_ejb_container.yml         | -e was_environment=SYNTAX
was              | traditional_cdi.yml                   | -e was_environment=SYNTAX
was              | traditional_jpa.yml                   | -e was_environment=SYNTAX
was              | traditional_ssl.yml                   | -e was_environment=SYNTAX
was              | traditional_security.yml              | -e was_environment=SYNTAX
was              | traditional_policy_sets.yml           | -e was_environment=SYNTAX
was              | traditional_dynamic_cache.yml         | -e was_environment=SYNTAX
was              | traditional_log_management.yml       | -e was_environment=SYNTAX
was              | traditional_log_cleanup.yml           | -e was_environment=SYNTAX
was              | traditional_pmi.yml                   | -e was_environment=SYNTAX
was              | guard_target.yml                      | -e was_environment=SYNTAX
was              | family_0_foundation.yml               | -e was_environment=SYNTAX
was              | family_1_web_services.yml             | -e was_environment=SYNTAX
was              | family_2_persistence.yml              | -e was_environment=SYNTAX
was              | family_3_enterprise.yml               | -e was_environment=SYNTAX
was              | family_4_messaging.yml                | -e was_environment=SYNTAX
was              | family_5_extended.yml                 | -e was_environment=SYNTAX
was              | family_6_management.yml               | -e was_environment=SYNTAX
was              | traditional_certificates.yml          | -e was_environment=SYNTAX
was              | traditional_certificate_renewal.yml   | -e was_environment=SYNTAX
aix              | traditional_cacerts_update.yml        | -e target_env_group=SYNTAX
aix              | traditional_inventory_discovery.yml   | -e was_environment=SYNTAX -e discover_servers=SYNTAX
aix              | binaries_mount.yml                    |
aix              | binaries_unmount.yml                  |
aix              | binaries_mount_check.yml              |
aix              | traditional_jvm_stop.yml              |
aix              | traditional_jvm_start.yml             |
aix              | traditional_fixpack_dmgr.yml          |
aix              | traditional_fixpack_ihs.yml           |
aix              | traditional_ihs_control.yml           |
aix              | lab_install_im.yml                    | -e was_environment=SYNTAX
aix              | lab_apply_fixpacks.yml                | -e was_environment=SYNTAX
aix              | lab_install_was.yml                   | -e was_environment=SYNTAX
aix              | lab_install_ihs.yml                   | -e was_environment=SYNTAX
aix              | lab_install_plugin.yml                | -e was_environment=SYNTAX
aix              | lab_create_profiles.yml               | -e was_environment=SYNTAX
aix              | traditional_start.yml                 | -e was_environment=SYNTAX
aix              | traditional_log_root.yml              | -e was_environment=SYNTAX
aix              | traditional_application_deploy.yml    | -e was_environment=SYNTAX
aix              | traditional_application_decommission.yml | -e was_environment=SYNTAX
aix              | traditional_application_remove_node.yml  | -e was_environment=SYNTAX
aix              | traditional_applications.yml          | -e was_environment=SYNTAX
aix              | platform_certificate_portal.yml       |
aix              | platform_application_portal.yml       |
'

step_syntax() {
    local rc=0 inv pb extra listed
    listed=" "
    while IFS='|' read -r inv pb extra; do
        inv="$(echo "$inv" | xargs)"; pb="$(echo "$pb" | xargs)"; extra="$(echo "$extra" | xargs)"
        [ -n "$pb" ] || continue
        listed="$listed$pb "
        case "$inv" in
            was) set -- -i inventories/was ;;
            aix) set -- -i "$AIX_INVENTORY" ;;
            *)   set -- ;;
        esac
        # shellcheck disable=SC2086
        if ansible-playbook "$@" --syntax-check "$COLLECTION/playbooks/$pb" $extra > /dev/null 2> "$LOGS/syntax-$pb.err"; then
            echo "   ok    $pb"
        else
            echo "   FAIL  $pb"; cat "$LOGS/syntax-$pb.err"; rc=1
        fi
    done <<< "$SYNTAX_TABLE"
    # A playbook added without a line above is named, not silently skipped.
    for f in "$COLLECTION"/playbooks/*.yml; do
        case "$listed" in *" $(basename "$f") "*) ;; *) echo "   --    not syntax-checked (no line in ci/check-all.sh): $(basename "$f")" ;; esac
    done
    return $rc
}

step_jvm_batch() {
    # The JVM batch script against a fake WAS profile, the batch asked for as
    # AWX hands it (a list, from a multiple select), the IHS control script
    # against fake Apache instances, the inventory discovery against two fake
    # servers.
    sh ci/test-jvm-batch.sh && sh ci/test-jvm-batch-request.sh \
        && sh ci/test-ihs-control.sh && sh ci/test-discover-hosts.sh
}

# The environment is a launch input, so it is passed as one - exactly as the
# AWX survey does. What is tested is the MECHANISM, on the environment group
# the template inventory declares; production through was_environment_tier.
step_model_matrix() {
    local mv="$COLLECTION/playbooks/model_validate.yml"
    set -e
    echo "=== the declared environment validates"
    ansible-playbook -i inventories/was "$mv" -e was_environment=ENVCODE

    echo "=== a prod tier must be refused unacknowledged"
    if ansible-playbook -i inventories/was "$mv" -e was_environment=ENVCODE -e was_environment_tier=prod; then
        echo "FAIL: production was accepted without acknowledgement"; return 1
    fi
    echo "=== and passes once acknowledged"
    ansible-playbook -i inventories/was "$mv" -e was_environment=ENVCODE -e was_environment_tier=prod \
        -e model_allow_production=true

    echo "=== blank survey names are derived, filled ones win"
    # Exactly what AWX sends for optional questions left blank: "" for each.
    ansible-playbook -i inventories/was "$mv" \
        -e '{"was_environment": "ENVCODE", "survey_was_cell_name": "", "survey_was_cluster_name": "",
             "survey_was_node_name": "", "survey_was_cluster_member_name": "",
             "survey_was_dmgr_profile_name": ""}' > "$LOGS/survey-blank.log"
    grep -q "_ENVCODE" "$LOGS/survey-blank.log" || { echo "FAIL: a blank survey cell name was not derived"; return 1; }
    ansible-playbook -i inventories/was "$mv" -e was_environment=ENVCODE -e survey_was_cell_name=ImposedCell \
        > "$LOGS/survey-filled.log"
    grep -q "ImposedCell" "$LOGS/survey-filled.log" || { echo "FAIL: a survey cell name filled in did not win"; return 1; }

    echo "=== an unusable code must be refused (its shape, not its name)"
    if ansible-playbook -i inventories/was "$mv" -e "was_environment=no pe"; then
        echo "FAIL: an unusable environment code was accepted"; return 1
    fi

    echo "=== environment families: a family and an instance"
    # Test families, never a real code. With families declared, the code must
    # be one of them, alone or with a two-digit instance; the family decides
    # the tier.
    local families='{"was_environment_families": {"ENVCODE": {"tier": "non_prod", "long_name": "Test"},
                     "PRDCODE": {"tier": "prod", "long_name": "Prod test"}}, "model_require_hosts": false}'
    ansible-playbook -i inventories/was "$mv" -e "$families" -e was_environment=ENVCODE01 > "$LOGS/family.log"
    grep -q "family ENVCODE, instance 01" "$LOGS/family.log" || { echo "FAIL: ENVCODE01 was not read as ENVCODE + 01"; return 1; }
    local refused
    for refused in ENVCODE1 OTHER01 ENVCODE01X; do
        if ansible-playbook -i inventories/was "$mv" -e "$families" -e "was_environment=$refused" > /dev/null 2>&1; then
            echo "FAIL: $refused was accepted although it is no family + instance"; return 1
        fi
    done
    echo "=== the family decides the tier"
    if ansible-playbook -i inventories/was "$mv" -e "$families" -e was_environment=PRDCODE02 > /dev/null 2>&1; then
        echo "FAIL: a production family ran without acknowledgement"; return 1
    fi
    if ansible-playbook -i inventories/was "$mv" -e "$families" -e was_environment=PRDCODE02 \
         -e was_environment_tier=non_prod -e model_allow_production=true > /dev/null 2>&1; then
        echo "FAIL: a production family answered as non_prod was accepted"; return 1
    fi
    ansible-playbook -i inventories/was "$mv" -e "$families" -e was_environment=PRDCODE02 \
        -e model_allow_production=true > /dev/null

    echo "=== an environment with no hosts must be refused"
    if ansible-playbook -i inventories/was "$mv" -e was_environment=NOSUCH; then
        echo "FAIL: an environment with no hosts was accepted"; return 1
    fi

    echo "=== the diagnostic JDK must be refused, and for that reason"
    if ansible-playbook "$COLLECTION/playbooks/pilot_render_matrix.yml" \
         -e was_environment=PILOT -e was_channel=Extranet \
         -e '{"pilot_targets": [{"file": "example_diagnostic_only.yml", "label": "the diagnostic JDK"}]}' \
         > "$LOGS/diagnostic.log" 2>&1; then
        echo "FAIL: the diagnostic JDK was accepted"; return 1
    fi
    grep -qi "diagnostic" "$LOGS/diagnostic.log" \
        || { echo "FAIL: it was refused, but not for the diagnostic JDK:"; tail -20 "$LOGS/diagnostic.log"; return 1; }
    echo "all refusals and acceptances as expected"
}

step_pilot_render() {
    # One declared datasource, rendered into the three trajectory couples
    # (rendered/, kept as the job's artifact).
    ansible-playbook "$COLLECTION/playbooks/pilot_render_matrix.yml" -e was_environment=PILOT -e was_channel=Extranet
}

step_stub_unit() {
    # The driver, the handlers and the fake cell; the incident audit and the
    # AWX transfer script against fakes. No server.
    bash ci/run-stub-tests.sh && python3 ci/test-incident-audit.py && python3 ci/test-awx-transfer.py
}

step_portal_unit() {
    # The portals' logic, without a browser and without AWX.
    node ci/portal-tests.js && node ci/application-portal-tests.js
}

# --- the run -----------------------------------------------------------------

ALL="yamllint ansible-lint syntax jvm-batch model-matrix pilot-render stub-unit portal-unit"
STEPS="${*:-$ALL}"
declare -A RESULT DURATION
failed=0

for s in $STEPS; do
    declare -F "step_${s//-/_}" > /dev/null || { echo "unknown step: $s (steps: $ALL)"; exit 2; }
done

for s in $STEPS; do
    fn="step_${s//-/_}"
    printf '\n\033[1m=============== %s ===============\033[0m\n' "$s"
    start=$(date +%s)
    ( "$fn" ) 2>&1 | tee "$LOGS/$s.log"
    rc=${PIPESTATUS[0]}
    DURATION[$s]=$(( $(date +%s) - start ))
    if [ "$rc" -eq 0 ]; then
        RESULT[$s]=passed
    elif [ "$s" = ansible-lint ] && [ "${ANSIBLE_LINT_BLOCKING:-0}" != 1 ]; then
        RESULT[$s]="failed (advisory)"
    else
        RESULT[$s]=FAILED; failed=1
    fi
done

printf '\n\033[1m=============== summary ===============\033[0m\n'
for s in $STEPS; do
    printf '   %-14s %-18s %4ss   %s\n' "$s" "${RESULT[$s]}" "${DURATION[$s]}" "$LOGS/$s.log"
done
exit $failed
