#!/usr/bin/env bash
# Exercise the traditional-plane chain with no cluster and no Ansible.
#
# This runs the real driver.py and the real cluster handler against the fake
# cell. It is the cheapest gate in the pipeline and it catches most regressions
# before anything is deployed: dispatch, payload parsing, the read/plan/write
# split, JSON encoding, sentinel framing, and whether changed is honest.
#
# What it does NOT prove: that the wsadmin calls in the handlers are correct
# WAS API usage. Only a real cell proves that.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
COLLECTION="$ROOT/ansible_collections/wasevo/websphere"
STUB="$COLLECTION/roles/traditional/config/files/wsadmin-stub"
DRIVER="$COLLECTION/plugins/jython/driver.py"
HANDLERS="$COLLECTION/plugins/jython/handlers"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

export WAS_SIM_STATE="$WORK/state.json"
export PYTHONPATH="$STUB:$HANDLERS"

PY="${PYTHON:-python3}"
fail=0

payload() {
    cat > "$WORK/$1.json"
}

payload present <<'JSON'
{"resource":"cluster","state":"present",
 "params":{"name":"ClusterEXT","cell_name":"Extranet_STUB","prefer_local":"true"},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON

payload drift_check <<'JSON'
{"resource":"cluster","state":"present",
 "params":{"name":"ClusterEXT","cell_name":"Extranet_STUB","prefer_local":"false"},
 "check_mode":true,"save_config":true,"sync_nodes":true}
JSON

payload absent <<'JSON'
{"resource":"cluster","state":"absent",
 "params":{"name":"ClusterEXT","cell_name":"Extranet_STUB"},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON

# --------------------------------------------------------------------------
# Cluster members: the application servers
# --------------------------------------------------------------------------
# One call carries the whole member list, because a wsadmin JVM start costs 30
# to 60 seconds. This payload is a VERTICAL and HORIZONTAL cluster at once -
# two members on STUBNode01, one on STUBNode02 - which is the shape an estate
# actually has, and the shape that catches the -firstMember rule: the fake cell
# refuses the call if the handler sends -firstMember for anything but the first
# member of the cluster.
payload members <<'JSON'
{"resource":"cluster_member","state":"present",
 "params":{"cluster_name":"ClusterEXT","cell_name":"Extranet_STUB",
           "template_name":"default",
           "members":[{"node":"STUBNode01","name":"ClusterEXT_STUBNode01_01","weight":2,"gen_unique_ports":true},
                      {"node":"STUBNode01","name":"ClusterEXT_STUBNode01_02","weight":2,"gen_unique_ports":true},
                      {"node":"STUBNode02","name":"ClusterEXT_STUBNode02_01","weight":2,"gen_unique_ports":true}]},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON

# A pinned port. Only the endpoints named here are read back, so this also
# exercises the serverindex read path that a member with no pinned port skips.
payload member_pin <<'JSON'
{"resource":"cluster_member","state":"present",
 "params":{"cluster_name":"ClusterEXT","cell_name":"Extranet_STUB",
           "members":[{"node":"STUBNode01","name":"ClusterEXT_STUBNode01_02",
                       "ports":{"WC_defaulthost":9382}}]},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON

# Weight 0 drains a member without deleting it.
payload member_drain <<'JSON'
{"resource":"cluster_member","state":"present",
 "params":{"cluster_name":"ClusterEXT","cell_name":"Extranet_STUB",
           "members":[{"node":"STUBNode02","name":"ClusterEXT_STUBNode02_01","weight":0}]},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON

payload member_new_check <<'JSON'
{"resource":"cluster_member","state":"present",
 "params":{"cluster_name":"ClusterEXT","cell_name":"Extranet_STUB",
           "members":[{"node":"STUBNode03","name":"ClusterEXT_STUBNode03_01"}]},
 "check_mode":true,"save_config":true,"sync_nodes":true}
JSON

payload member_absent <<'JSON'
{"resource":"cluster_member","state":"absent",
 "params":{"cluster_name":"ClusterEXT","cell_name":"Extranet_STUB",
           "members":[{"node":"STUBNode02","name":"ClusterEXT_STUBNode02_01"}]},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON

# Members asked for in a cell that has no such cluster. A refusal, not a crash:
# the handler raises ValueError, the driver reports the sentence alone.
payload member_no_cluster <<'JSON'
{"resource":"cluster_member","state":"present",
 "params":{"cluster_name":"ClusterNOPE","cell_name":"Extranet_STUB",
           "members":[{"node":"STUBNode01","name":"whatever"}]},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON

# A check run on a cell that has no such cluster. NOT a refusal: under --check
# the cluster is a future, created by the step before this one in the same run,
# and a dry run of a first build is the run most worth rehearsing.
payload member_future_check <<'JSON'
{"resource":"cluster_member","state":"present",
 "params":{"cluster_name":"ClusterNOTYET","cell_name":"Extranet_STUB",
           "members":[{"node":"STUBNode01","name":"ClusterNOTYET_STUBNode01_01"}]},
 "check_mode":true,"save_config":true,"sync_nodes":true}
JSON

# Two members on ONE node with genUniquePorts off. They both copy the
# template's ports, which is a collision - and the reason the module defaults
# it to true. WAS saves this configuration happily and the second server fails
# to start hours later; the fake cell refuses it at creation.
payload member_port_clash <<'JSON'
{"resource":"cluster_member","state":"present",
 "params":{"cluster_name":"ClusterEXT","cell_name":"Extranet_STUB",
           "members":[{"node":"STUBNode09","name":"Clash01","gen_unique_ports":false},
                      {"node":"STUBNode09","name":"Clash02","gen_unique_ports":false}]},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON

# --------------------------------------------------------------------------
# J2C authentication aliases
# --------------------------------------------------------------------------
# The password used here is a marker, searched for in every driver answer
# below: it must never come back out. The real AdminConfig returns a stored
# password encoded, so a handler that read it back would work in this fake and
# leak or break on a real cell - the fake refuses to serve it at all.
payload j2c_create <<'JSON'
{"resource":"j2c_alias","state":"present",
 "params":{"password_policy":"on_create",
           "aliases":[{"name":"stubDbAlias","user":"app","password":"MARKER-pw-1","description":"stub db"}]},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON

payload j2c_user_check <<'JSON'
{"resource":"j2c_alias","state":"present",
 "params":{"password_policy":"on_create",
           "aliases":[{"name":"stubDbAlias","user":"app2","password":"MARKER-pw-1","description":"stub db"}]},
 "check_mode":true,"save_config":true,"sync_nodes":true}
JSON

# A new password under on_create: nothing to compare, so nothing written.
payload j2c_new_pw_on_create <<'JSON'
{"resource":"j2c_alias","state":"present",
 "params":{"password_policy":"on_create",
           "aliases":[{"name":"stubDbAlias","user":"app","password":"MARKER-pw-2","description":"stub db"}]},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON

# The same under always: the rotation.
payload j2c_rotate <<'JSON'
{"resource":"j2c_alias","state":"present",
 "params":{"password_policy":"always",
           "aliases":[{"name":"stubDbAlias","user":"app","password":"MARKER-pw-2","description":"stub db"}]},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON

payload j2c_absent <<'JSON'
{"resource":"j2c_alias","state":"absent",
 "params":{"aliases":[{"name":"stubDbAlias","user":"app"}]},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON

# --------------------------------------------------------------------------
# JDBC providers and datasources, at the cluster's scope
# --------------------------------------------------------------------------
# Arguments as the role renders them from the shared model - the vendor table
# already applied, the pool already in WAS attributes and seconds.
payload jdbc_prov_unknown <<'JSON'
{"resource":"jdbc_provider","state":"present",
 "params":{"scope":{"type":"cluster","cluster":"ClusterEXT"},
           "providers":[{"name":"stubProv","database_type":"DB2","provider_type":"DB2 For Mainframes On Mars",
                         "implementation_type":"Connection pool data source","classpath":"/drv/jt400.jar","native_path":"","description":""}]},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON

payload jdbc_prov <<'JSON'
{"resource":"jdbc_provider","state":"present",
 "params":{"scope":{"type":"cluster","cluster":"ClusterEXT"},
           "providers":[{"name":"stubProv","database_type":"DB2","provider_type":"DB2 UDB for iSeries (Toolbox)",
                         "implementation_type":"Connection pool data source","classpath":"/drv/jt400.jar","native_path":"","description":"stub"}]},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON

# A new driver jar. modify on a list attribute APPENDS in WAS, so a handler
# that did not unset first would leave the old jar ahead of the new one.
payload jdbc_prov_newjar <<'JSON'
{"resource":"jdbc_provider","state":"present",
 "params":{"scope":{"type":"cluster","cluster":"ClusterEXT"},
           "providers":[{"name":"stubProv","database_type":"DB2","provider_type":"DB2 UDB for iSeries (Toolbox)",
                         "implementation_type":"Connection pool data source","classpath":"/drv/jt400-11.jar","native_path":"","description":"stub"}]},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON

payload jdbc_prov_absent <<'JSON'
{"resource":"jdbc_provider","state":"absent",
 "params":{"scope":{"type":"cluster","cluster":"ClusterEXT"},
           "providers":[{"name":"stubProv","database_type":"DB2","provider_type":"DB2 UDB for iSeries (Toolbox)",
                         "implementation_type":"Connection pool data source"}]},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON

payload ds_alias <<'JSON'
{"resource":"j2c_alias","state":"present",
 "params":{"password_policy":"on_create",
           "aliases":[{"name":"stubDsAlias","user":"app","password":"MARKER-pw-3","description":""}]},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON

payload ds_alias_absent <<'JSON'
{"resource":"j2c_alias","state":"absent",
 "params":{"aliases":[{"name":"stubDsAlias","user":"app"}]},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON

payload ds <<'JSON'
{"resource":"datasource","state":"present",
 "params":{"scope":{"type":"cluster","cluster":"ClusterEXT"},
           "datasources":[{"name":"stubDs","provider":"stubProv","jndi_name":"jdbc/stub",
                           "helper":"com.ibm.websphere.rsadapter.DB2AS400DataStoreHelper","auth_alias":"stubDsAlias",
                           "statement_cache_size":20,
                           "properties":{"databaseName":"STUB","serverName":"as400.stub"},
                           "pool":{"maxConnections":30,"minConnections":5,"connectionTimeout":30,"unusedTimeout":1800}}]},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON

payload ds_pool <<'JSON'
{"resource":"datasource","state":"present",
 "params":{"scope":{"type":"cluster","cluster":"ClusterEXT"},
           "datasources":[{"name":"stubDs","provider":"stubProv","jndi_name":"jdbc/stub",
                           "helper":"com.ibm.websphere.rsadapter.DB2AS400DataStoreHelper","auth_alias":"stubDsAlias",
                           "statement_cache_size":20,
                           "properties":{"databaseName":"STUB","serverName":"as400.stub"},
                           "pool":{"maxConnections":50,"minConnections":5,"connectionTimeout":30,"unusedTimeout":1800}}]},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON

payload ds_check_new <<'JSON'
{"resource":"datasource","state":"present",
 "params":{"scope":{"type":"cluster","cluster":"ClusterEXT"},
           "datasources":[{"name":"stubDs2","provider":"stubProv","jndi_name":"jdbc/stub2",
                           "helper":"com.ibm.websphere.rsadapter.DB2AS400DataStoreHelper","auth_alias":"stubDsAlias"}]},
 "check_mode":true,"save_config":true,"sync_nodes":true}
JSON

payload lib <<'JSON'
{"resource":"shared_library","state":"present",
 "params":{"scope":{"type":"cluster","cluster":"ClusterEXT"},
           "libraries":[{"name":"stubLib","class_path":["/s/a.jar","/s/b.jar"],"native_path":[],
                         "description":"stub","isolated":false}]},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON

# A jar dropped into the library directory: the role expands the pattern again
# and hands over one more entry. Unset-then-write, as for a JDBC classpath.
payload lib_more <<'JSON'
{"resource":"shared_library","state":"present",
 "params":{"scope":{"type":"cluster","cluster":"ClusterEXT"},
           "libraries":[{"name":"stubLib","class_path":["/s/a.jar","/s/b.jar","/s/c.jar"],"native_path":[],
                         "description":"stub","isolated":false}]},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON

payload lib_absent <<'JSON'
{"resource":"shared_library","state":"absent",
 "params":{"scope":{"type":"cluster","cluster":"ClusterEXT"},
           "libraries":[{"name":"stubLib","class_path":[]}]},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON

# --------------------------------------------------------------------------
# WebSphere variables and applications
# --------------------------------------------------------------------------
payload var_create <<'JSON'
{"resource":"variable","state":"present",
 "params":{"scope":{"type":"cluster","cluster":"ClusterEXT"},
           "variables":[{"name":"ORDERS_HOME","value":"/app/data/orders","description":""},
                        {"name":"ORDERS_URL","value":"https://orders.example","description":"backend"}]},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON

payload var_change <<'JSON'
{"resource":"variable","state":"present",
 "params":{"scope":{"type":"cluster","cluster":"ClusterEXT"},
           "variables":[{"name":"ORDERS_HOME","value":"/app/data/orders2","description":""},
                        {"name":"ORDERS_URL","value":"https://orders.example","description":"backend"}]},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON

payload var_absent <<'JSON'
{"resource":"variable","state":"absent",
 "params":{"scope":{"type":"cluster","cluster":"ClusterEXT"},
           "variables":[{"name":"ORDERS_HOME"},{"name":"ORDERS_URL"}]},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON

payload app_lib <<'JSON'
{"resource":"shared_library","state":"present",
 "params":{"scope":{"type":"cluster","cluster":"ClusterEXT"},
           "libraries":[{"name":"appLib","class_path":["/s/app.jar"],"native_path":[],
                         "description":"","isolated":false}]},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON

payload app_lib_absent <<'JSON'
{"resource":"shared_library","state":"absent",
 "params":{"scope":{"type":"cluster","cluster":"ClusterEXT"},
           "libraries":[{"name":"appLib","class_path":[]}]},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON

# The resource reference is what a real EAR carries in its deployment
# descriptor; the fake takes it as an install option so a binding exists.
payload app_install <<'JSON'
{"resource":"application","state":"present",
 "params":{"name":"StubApp","archive":"/s/StubApp-1.0.ear",
           "target":{"type":"cluster","cluster":"ClusterEXT"},
           "virtual_host":"default_host","map_web_modules":true,"shared_libraries":["appLib"],
           "install_options":["-MapResRefToEJB",[["web","","web.war","jdbc/ref","javax.sql.DataSource","jdbc/stubDS"]]],
           "reinstall":false,"start":true,"ready_timeout":5},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON

payload app_reinstall <<'JSON'
{"resource":"application","state":"present",
 "params":{"name":"StubApp","archive":"/s/StubApp-1.1.ear",
           "target":{"type":"cluster","cluster":"ClusterEXT"},
           "virtual_host":"default_host","map_web_modules":true,"shared_libraries":["appLib"],
           "install_options":[],"reinstall":true,"start":true,"ready_timeout":5},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON

payload app_other <<'JSON'
{"resource":"application","state":"present",
 "params":{"name":"OtherApp","archive":"/s/other.war","context_root":"/other",
           "target":{"type":"server","node":"STUBNode01","server":"ClusterEXT_STUBNode01_01"},
           "virtual_host":"default_host","map_web_modules":true,"shared_libraries":["appLib"],
           "install_options":["-MapResRefToEJB",[["web","","web.war","jdbc/ref","javax.sql.DataSource","jdbc/sharedDS"]]],
           "reinstall":false,"start":true,"ready_timeout":5},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON

payload app_refs <<'JSON'
{"resource":"application_refs","state":"present",
 "params":{"exclude":["StubApp"]},
 "check_mode":false,"save_config":false,"sync_nodes":false}
JSON

payload app_absent <<'JSON'
{"resource":"application","state":"absent",
 "params":{"name":"StubApp","start":true},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON

payload app_other_absent <<'JSON'
{"resource":"application","state":"absent",
 "params":{"name":"OtherApp","start":true},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON

payload app_no_cluster <<'JSON'
{"resource":"application","state":"present",
 "params":{"name":"NopeApp","archive":"/s/nope.ear",
           "target":{"type":"cluster","cluster":"ClusterNOPE"},
           "shared_libraries":[],"install_options":[],"reinstall":false,"start":true},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON

payload sib <<'JSON'
{"resource":"sibus","state":"present",
 "params":{"bus":"StubBus","description":"stub","security":false,
           "members":[{"cluster":"ClusterEXT","store":"file","policy":"HA"}],
           "destinations":[{"name":"StubQ","type":"queue","reliability":"ASSURED_PERSISTENT","max_failed_deliveries":5,
                            "exception_destination":"StubDLQ","description":""},
                           {"name":"StubDLQ","type":"queue","reliability":"ASSURED_PERSISTENT","max_failed_deliveries":5,
                            "exception_destination":"","description":""},
                           {"name":"StubT","type":"topic_space","reliability":"RELIABLE_NONPERSISTENT","max_failed_deliveries":5,
                            "exception_destination":"","description":""}]},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON

payload sib_redelivery <<'JSON'
{"resource":"sibus","state":"present",
 "params":{"bus":"StubBus","description":"stub","security":false,
           "members":[{"cluster":"ClusterEXT","store":"file","policy":"HA"}],
           "destinations":[{"name":"StubQ","type":"queue","reliability":"ASSURED_PERSISTENT","max_failed_deliveries":10,
                            "exception_destination":"StubDLQ","description":""},
                           {"name":"StubDLQ","type":"queue","reliability":"ASSURED_PERSISTENT","max_failed_deliveries":5,
                            "exception_destination":"","description":""},
                           {"name":"StubT","type":"topic_space","reliability":"RELIABLE_NONPERSISTENT","max_failed_deliveries":5,
                            "exception_destination":"","description":""}]},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON

# The member declared with a data store while its engine has a file store.
# Changing it recreates the engine and discards its messages, so the run must
# report it and change nothing.
payload sib_store_drift <<'JSON'
{"resource":"sibus","state":"present",
 "params":{"bus":"StubBus","description":"stub","security":false,
           "members":[{"cluster":"ClusterEXT","store":"data","policy":"HA"}],
           "destinations":[{"name":"StubQ","type":"queue","reliability":"ASSURED_PERSISTENT","max_failed_deliveries":10,
                            "exception_destination":"StubDLQ","description":""},
                           {"name":"StubDLQ","type":"queue","reliability":"ASSURED_PERSISTENT","max_failed_deliveries":5,
                            "exception_destination":"","description":""},
                           {"name":"StubT","type":"topic_space","reliability":"RELIABLE_NONPERSISTENT","max_failed_deliveries":5,
                            "exception_destination":"","description":""}]},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON

payload sib_bad_exception <<'JSON'
{"resource":"sibus","state":"present",
 "params":{"bus":"StubBus","description":"stub","security":false,
           "members":[{"cluster":"ClusterEXT","store":"file","policy":"HA"}],
           "destinations":[{"name":"StubQ","type":"queue","reliability":"ASSURED_PERSISTENT","max_failed_deliveries":10,
                            "exception_destination":"Nowhere","description":""}]},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON

# JMS on StubBus, while it exists: the four kinds a message-driven bean needs.
payload jms <<'JSON'
{"resource":"jms","state":"present",
 "params":{"scope":{"type":"cluster","cluster":"ClusterEXT"},"provider":"sib","known_destinations":{},
           "connection_factories":[{"name":"StubCF","jndi_name":"jms/stubCF","bus":"StubBus"}],
           "queues":[{"name":"StubJmsQ","jndi_name":"jms/stubQ","queue":"StubQ","bus":"StubBus"}],
           "topics":[{"name":"StubJmsT","jndi_name":"jms/stubT","topic_space":"StubT","topic_name":"eur","bus":"StubBus"}],
           "activation_specs":[{"name":"StubAS","jndi_name":"jms/stubAS","destination_jndi":"jms/stubQ","bus":"StubBus"}]},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON

payload jms_cf_change <<'JSON'
{"resource":"jms","state":"present",
 "params":{"scope":{"type":"cluster","cluster":"ClusterEXT"},"provider":"sib","known_destinations":{},
           "connection_factories":[{"name":"StubCF","jndi_name":"jms/stubCF","bus":"StubBus","description":"orders"}],
           "queues":[{"name":"StubJmsQ","jndi_name":"jms/stubQ","queue":"StubQ","bus":"StubBus"}],
           "topics":[{"name":"StubJmsT","jndi_name":"jms/stubT","topic_space":"StubT","topic_name":"eur","bus":"StubBus"}],
           "activation_specs":[{"name":"StubAS","jndi_name":"jms/stubAS","destination_jndi":"jms/stubQ","bus":"StubBus"}]},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON

# A JMS queue on a topic space: WAS saves it, the first send fails.
payload jms_queue_on_topic <<'JSON'
{"resource":"jms","state":"present",
 "params":{"scope":{"type":"cluster","cluster":"ClusterEXT"},"provider":"sib","known_destinations":{},
           "queues":[{"name":"WrongQ","jndi_name":"jms/wrongQ","queue":"StubT","bus":"StubBus"}]},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON

# An activation spec on a JNDI nothing carries: the bean deploys and starves.
payload jms_as_unknown <<'JSON'
{"resource":"jms","state":"present",
 "params":{"scope":{"type":"cluster","cluster":"ClusterEXT"},"provider":"sib","known_destinations":{},
           "activation_specs":[{"name":"LostAS","jndi_name":"jms/lostAS","destination_jndi":"jms/nowhere","bus":"StubBus"}]},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON

# The same activation spec, its queue declared at ANOTHER scope: WAS resolves
# JNDI names through the scopes, so this is valid and must not be refused.
payload jms_as_other_scope <<'JSON'
{"resource":"jms","state":"present",
 "params":{"scope":{"type":"cluster","cluster":"ClusterEXT"},"provider":"sib",
           "known_destinations":{"jms/cellQueue":"javax.jms.Queue"},
           "activation_specs":[{"name":"CellAS","jndi_name":"jms/cellAS","destination_jndi":"jms/cellQueue","bus":"StubBus"}]},
 "check_mode":true,"save_config":true,"sync_nodes":true}
JSON

payload jms_absent <<'JSON'
{"resource":"jms","state":"absent",
 "params":{"scope":{"type":"cluster","cluster":"ClusterEXT"},"provider":"sib","known_destinations":{},
           "connection_factories":[{"name":"StubCF","jndi_name":"jms/stubCF"}],
           "queues":[{"name":"StubJmsQ","jndi_name":"jms/stubQ"}],
           "topics":[{"name":"StubJmsT","jndi_name":"jms/stubT"}],
           "activation_specs":[{"name":"StubAS","jndi_name":"jms/stubAS","destination_jndi":"jms/stubQ"}]},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON

# JMS on IBM MQ, at the same scope: the queue manager declared on the factory
# and the spec, its port and channel left to WAS - which fills them in and
# shows them, and a replay must not read that as a change.
payload mq <<'JSON'
{"resource":"jms","state":"present",
 "params":{"scope":{"type":"cluster","cluster":"ClusterEXT"},"provider":"mq","known_destinations":{},
           "connection_factories":[{"name":"PayCF","jndi_name":"jms/payCF","qmgr":"QM1","type":"QCF"}],
           "queues":[{"name":"PayQ","jndi_name":"jms/payQ","queue":"PAYMENTS.IN"}],
           "topics":[{"name":"RatesT","jndi_name":"jms/ratesT","topic_name":"rates/eur"}],
           "activation_specs":[{"name":"PayAS","jndi_name":"jms/payAS","destination_jndi":"jms/payQ","qmgr":"QM1"}]},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON

payload mq_client <<'JSON'
{"resource":"jms","state":"present",
 "params":{"scope":{"type":"cluster","cluster":"ClusterEXT"},"provider":"mq","known_destinations":{},
           "connection_factories":[{"name":"PayCF","jndi_name":"jms/payCF","qmgr":"QM1","type":"QCF",
                                    "transport":"CLIENT","host":"mq.sim","port":1415,"channel":"APP.SVRCONN"}],
           "queues":[{"name":"PayQ","jndi_name":"jms/payQ","queue":"PAYMENTS.IN"}],
           "topics":[{"name":"RatesT","jndi_name":"jms/ratesT","topic_name":"rates/eur"}],
           "activation_specs":[{"name":"PayAS","jndi_name":"jms/payAS","destination_jndi":"jms/payQ","qmgr":"QM1"}]},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON

# CLIENT with nowhere to go: WAS saves it, the first connection fails.
payload mq_client_nowhere <<'JSON'
{"resource":"jms","state":"present",
 "params":{"scope":{"type":"cluster","cluster":"ClusterEXT"},"provider":"mq","known_destinations":{},
           "connection_factories":[{"name":"LostCF","jndi_name":"jms/lostCF","qmgr":"QM1","transport":"CLIENT"}]},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON

payload mq_absent <<'JSON'
{"resource":"jms","state":"absent",
 "params":{"scope":{"type":"cluster","cluster":"ClusterEXT"},"provider":"mq","known_destinations":{},
           "connection_factories":[{"name":"PayCF","jndi_name":"jms/payCF"}],
           "queues":[{"name":"PayQ","jndi_name":"jms/payQ"}],
           "topics":[{"name":"RatesT","jndi_name":"jms/ratesT"}],
           "activation_specs":[{"name":"PayAS","jndi_name":"jms/payAS","destination_jndi":"jms/payQ"}]},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON

# Server settings - transactions, EJB container, CDI, JPA - on every member of
# ClusterEXT, read from the cell: three by now, the port-clash test having
# added one, and the settings must reach all of them. {node} and {server} are replaced per server.
payload tx <<'JSON'
{"resource":"server_settings","state":"present",
 "params":{"target":{"cluster":"ClusterEXT"},"components":{"TransactionService":{"totalTranLifetimeTimeout":"300","transactionLogDirectory":"/shared/tranlog/TestCell/{node}/{server}"}},"jvm_properties":{},"cluster_attributes":{"enableHA":"true"},"jpa_spec_level":null,"requires_datasources":[]},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON

# A misspelt attribute: refused with the valid names, before any write.
payload tx_misspelt <<'JSON'
{"resource":"server_settings","state":"present",
 "params":{"target":{"cluster":"ClusterEXT"},"components":{"TransactionService":{"totalTranLifeTimeout":"300"}},"jvm_properties":{},"cluster_attributes":{},"jpa_spec_level":null,"requires_datasources":[]},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON

# Persistent timers on several members with no shared database: each member
# would fire every timer once.
payload ejb_local_timers <<'JSON'
{"resource":"server_settings","state":"present",
 "params":{"target":{"cluster":"ClusterEXT"},"components":{"EJBTimer":{"pollInterval":"60"}},"jvm_properties":{},"cluster_attributes":{},"jpa_spec_level":null,"requires_datasources":[]},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON
payload ejb <<'JSON'
{"resource":"server_settings","state":"present",
 "params":{"target":{"cluster":"ClusterEXT"},"components":{"EJBCache":{"cacheSize":"3000"},"EJBTimer":{"datasourceJNDIName":"jdbc/stub","pollInterval":"60"}},"jvm_properties":{},"cluster_attributes":{},"jpa_spec_level":null,"requires_datasources":["jdbc/stub"]},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON
payload ejb_missing_ds <<'JSON'
{"resource":"server_settings","state":"present",
 "params":{"target":{"cluster":"ClusterEXT"},"components":{"EJBTimer":{"datasourceJNDIName":"jdbc/nowhere"}},"jvm_properties":{},"cluster_attributes":{},"jpa_spec_level":null,"requires_datasources":["jdbc/nowhere"]},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON
payload cdi <<'JSON'
{"resource":"server_settings","state":"present",
 "params":{"target":{"cluster":"ClusterEXT"},"components":{},"jvm_properties":{"com.ibm.ws.cdi.enableImplicitBeanArchives":"false"},"cluster_attributes":{},"jpa_spec_level":null,"requires_datasources":[]},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON
payload cdi_flip <<'JSON'
{"resource":"server_settings","state":"present",
 "params":{"target":{"cluster":"ClusterEXT"},"components":{},"jvm_properties":{"com.ibm.ws.cdi.enableImplicitBeanArchives":"true"},"cluster_attributes":{},"jpa_spec_level":null,"requires_datasources":[]},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON

# JPA: the service does not exist until first used, so this creates it.
payload jpa <<'JSON'
{"resource":"server_settings","state":"present",
 "params":{"target":{"cluster":"ClusterEXT"},"components":{"JavaPersistenceAPIService":{"defaultPersistenceProvider":"com.ibm.websphere.persistence.PersistenceProviderImpl","defaultJtaDataSourceJndiName":"jdbc/stub"}},"jvm_properties":{},"cluster_attributes":{},"jpa_spec_level":"2.0","requires_datasources":["jdbc/stub"]},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON
payload settings_no_cluster <<'JSON'
{"resource":"server_settings","state":"present",
 "params":{"target":{"cluster":"NoSuchCluster"},"components":{"TransactionService":{"totalTranLifetimeTimeout":"300"}},"jvm_properties":{},"cluster_attributes":{},"jpa_spec_level":null,"requires_datasources":[]},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON
payload settings_future_check <<'JSON'
{"resource":"server_settings","state":"present",
 "params":{"target":{"cluster":"NoSuchCluster"},"components":{"TransactionService":{"totalTranLifetimeTimeout":"300"}},"jvm_properties":{},"cluster_attributes":{},"jpa_spec_level":null,"requires_datasources":[]},
 "check_mode":true,"save_config":true,"sync_nodes":true}
JSON
payload settings_absent <<'JSON'
{"resource":"server_settings","state":"absent",
 "params":{"target":{"cluster":"ClusterEXT"},"components":{"TransactionService":{"totalTranLifetimeTimeout":"300"}},"jvm_properties":{},"cluster_attributes":{},"jpa_spec_level":null,"requires_datasources":[]},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON

# --------------------------------------------------------------------------
# Families 5 and 6 on the server: dynamic cache, logging, PMI
# --------------------------------------------------------------------------
payload dynacache <<'JSON'
{"resource":"server_settings","state":"present",
 "params":{"target":{"cluster":"ClusterEXT"},"components":{"DynamicCache":{"enable":"true","cacheSize":"3000","enableDiskOffload":"true","diskOffloadLocation":"/dc/{node}/{server}"},"WebContainer":{"enableServletCaching":"true"}},"jvm_properties":{},"cluster_attributes":{},"jpa_spec_level":null,"requires_datasources":[]},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON

# HPEL on, basic logging off - both flags in one change, as IBM's procedure.
payload hpel <<'JSON'
{"resource":"server_settings","state":"present",
 "params":{"target":{"cluster":"ClusterEXT"},"components":{"HighPerformanceExtensibleLogging":{"enable":"true","startupTraceSpec":"*=info:com.stub.*=fine"},"RASLoggingService":{"enable":"false"},"HPELLog":{"dataDirectory":"/logs/{node}/{server}","purgeBySizeEnabled":"true","purgeMaxSize":"500"}},"jvm_properties":{},"cluster_attributes":{},"jpa_spec_level":null,"requires_datasources":[]},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON
payload pmi <<'JSON'
{"resource":"server_settings","state":"present",
 "params":{"target":{"cluster":"ClusterEXT"},"components":{"PMIService":{"enable":"true","statisticSet":"extended"}},"jvm_properties":{},"cluster_attributes":{},"jpa_spec_level":null,"requires_datasources":[]},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON

# --------------------------------------------------------------------------
# Log management: by cluster, by server, by node agent
# --------------------------------------------------------------------------
# The cluster's configuration, less the member that has one of its own:
# SystemOut and SystemErr rotation, the native logs, activity.log, and where
# the JVM writes its dumps - an environment entry of the process.
payload logs_cluster <<'JSON'
{"resource":"server_settings","state":"present",
 "params":{"target":{"cluster":"ClusterEXT","exclude":["STUBNode01/ClusterEXT_STUBNode01_02"]},"components":{"HighPerformanceExtensibleLogging":{"enable":"false"},"RASLoggingService":{"enable":"true"},"SystemOut":{"rolloverType":"BOTH","rolloverSize":"50","maxNumberOfBackupFiles":"10"},"SystemErr":{"rolloverType":"SIZE","rolloverSize":"50","maxNumberOfBackupFiles":"10"},"OutputRedirect":{"stdoutFilename":"/logs/{server}/native_stdout.log"},"ServiceLog":{"size":"5"}},"jvm_properties":{},"process_env":{"IBM_JAVACOREDIR":"/dumps/{node}/{server}"},"cluster_attributes":{},"jpa_spec_level":null,"requires_datasources":[]},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON
# The member with its own: a time rotation.
payload logs_server <<'JSON'
{"resource":"server_settings","state":"present",
 "params":{"target":{"node":"STUBNode01","server":"ClusterEXT_STUBNode01_02"},"components":{"SystemOut":{"rolloverType":"TIME","baseHour":"1","rolloverPeriod":"12"}},"jvm_properties":{},"process_env":{},"cluster_attributes":{},"jpa_spec_level":null,"requires_datasources":[]},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON
# Every node agent, less STUBNode01's, which has its own. The deployment
# manager's node, listed by the cell, has none and is passed over.
payload logs_nodeagents <<'JSON'
{"resource":"server_settings","state":"present",
 "params":{"target":{"nodeagent":"*","exclude":["STUBNode01/nodeagent"]},"components":{"SystemOut":{"maxNumberOfBackupFiles":"20"}},"jvm_properties":{},"process_env":{"IBM_JAVACOREDIR":"/dumps/{node}/nodeagent"},"cluster_attributes":{},"jpa_spec_level":null,"requires_datasources":[]},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON
payload logs_nodeagent_one <<'JSON'
{"resource":"server_settings","state":"present",
 "params":{"target":{"nodeagent":"STUBNode01"},"components":{"SystemOut":{"maxNumberOfBackupFiles":"3"}},"jvm_properties":{},"process_env":{},"cluster_attributes":{},"jpa_spec_level":null,"requires_datasources":[]},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON
payload logs_nodeagent_tx <<'JSON'
{"resource":"server_settings","state":"present",
 "params":{"target":{"nodeagent":"STUBNode01"},"components":{"TransactionService":{"totalTranLifetimeTimeout":"300"}},"jvm_properties":{},"process_env":{},"cluster_attributes":{},"jpa_spec_level":null,"requires_datasources":[]},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON
payload logs_nodeagent_none <<'JSON'
{"resource":"server_settings","state":"present",
 "params":{"target":{"nodeagent":"STUBCellManager01"},"components":{"SystemOut":{"maxNumberOfBackupFiles":"3"}},"jvm_properties":{},"process_env":{},"cluster_attributes":{},"jpa_spec_level":null,"requires_datasources":[]},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON
payload logs_stream_misspelt <<'JSON'
{"resource":"server_settings","state":"present",
 "params":{"target":{"cluster":"ClusterEXT"},"components":{"SystemOut":{"rolloverSise":"5"}},"jvm_properties":{},"process_env":{},"cluster_attributes":{},"jpa_spec_level":null,"requires_datasources":[]},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON

# --------------------------------------------------------------------------
# Security: the four registries
# --------------------------------------------------------------------------
# The bind password is a marker, searched for in every answer below.
payload sec_federated <<'JSON'
{"resource":"security","state":"present",
 "params":{"admin_security":"true","app_security":"true","registry":{"type":"WIMUserRegistry","attributes":{"primaryAdminId":"wasadmin","realm":"defaultWIMFileBasedRealm"}}},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON
payload sec_ldap <<'JSON'
{"resource":"security","state":"present",
 "params":{"admin_security":"true","app_security":"true","password_policy":"on_create","bind_password":"MARKER-ldap-1","verify_registry":true,"registry":{"type":"LDAPUserRegistry","attributes":{"primaryAdminId":"wasadm","type":"ACTIVE_DIRECTORY","baseDN":"dc=stub","bindDN":"cn=bind,dc=stub","sslEnabled":"true"},"hosts":[{"host":"ad1.stub","port":"636"},{"host":"ad2.stub","port":"636"}]}},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON
payload sec_ldap_rotate <<'JSON'
{"resource":"security","state":"present",
 "params":{"admin_security":"true","app_security":"true","password_policy":"always","bind_password":"MARKER-ldap-1","verify_registry":true,"registry":{"type":"LDAPUserRegistry","attributes":{"primaryAdminId":"wasadm","type":"ACTIVE_DIRECTORY","baseDN":"dc=stub","bindDN":"cn=bind,dc=stub","sslEnabled":"true"},"hosts":[{"host":"ad1.stub","port":"636"},{"host":"ad2.stub","port":"636"}]}},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON

# The local OS registry on a cell whose nodes run on several hosts.
payload sec_localos <<'JSON'
{"resource":"security","state":"present",
 "params":{"admin_security":"true","registry":{"type":"LocalOSUserRegistry","attributes":{"primaryAdminId":"root"}}},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON
payload sec_custom <<'JSON'
{"resource":"security","state":"present",
 "params":{"admin_security":"true","registry":{"type":"CustomUserRegistry","attributes":{"primaryAdminId":"admin","customRegistryClassName":"com.stub.Registry"},"properties":{"usersFile":"/etc/stub/users","groupsFile":"/etc/stub/groups"}}},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON
payload sec_absent <<'JSON'
{"resource":"security","state":"absent",
 "params":{"registry":{"type":"WIMUserRegistry","attributes":{"primaryAdminId":"wasadmin"}}},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON

# --------------------------------------------------------------------------
# SSL: a cell default tightened, a node configuration, a signer
# --------------------------------------------------------------------------
payload ssl <<'JSON'
{"resource":"ssl_config","state":"present",
 "params":{"configs":[{"alias":"CellDefaultSSLSettings","scope":{"type":"cell"},"state":"present","keystore":"CellDefaultKeyStore","truststore":"CellDefaultTrustStore","protocol":"TLSv1.2","security_level":"HIGH","client_auth":"false","client_auth_supported":"false"},{"alias":"ExtranetSSL","scope":{"type":"node","node":"STUBNode01"},"state":"present","keystore":"NodeDefaultKeyStore","truststore":"NodeDefaultTrustStore","protocol":"TLSv1.2","security_level":"HIGH","client_auth":"false","client_auth_supported":"true"}],"signers":[{"alias":"adca","scope":{"type":"cell"},"state":"present","truststore":"CellDefaultTrustStore","host":"ad1.stub","port":"636"}]},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON
payload ssl_missing_store <<'JSON'
{"resource":"ssl_config","state":"present",
 "params":{"configs":[{"alias":"Orphan","scope":{"type":"cell"},"state":"present","keystore":"NoSuchKeyStore","truststore":"CellDefaultTrustStore","protocol":"TLSv1.2","security_level":"HIGH","client_auth":"false","client_auth_supported":"false"}],"signers":[]},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON
payload ssl_absent <<'JSON'
{"resource":"ssl_config","state":"present",
 "params":{"configs":[{"alias":"ExtranetSSL","scope":{"type":"node","node":"STUBNode01"},"state":"absent"}],"signers":[{"alias":"adca","scope":{"type":"cell"},"state":"absent","truststore":"CellDefaultTrustStore"}]},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON

# --------------------------------------------------------------------------
# Certificates: the inventory, and each way a certificate is renewed
# --------------------------------------------------------------------------
# The fake cell seeds a certificate of each kind at an expiry relative to
# today: the cell's own, comfortable; the first node's, within a month; the
# other nodes', within three; the root; an application's certificate a
# corporate CA signed, within three months; a partner's signer, within ten
# days. Files go through a native path, so the simulation also runs from Git
# Bash on Windows, where a Python started from bash does not read /tmp.
CERT_DIR="$(cygpath -m "$WORK" 2>/dev/null || echo "$WORK")"
CELL_SCOPE='"scope":"(cell):TestCell"'
NODE1_SCOPE='"scope":"(cell):TestCell:(node):STUBNode01"'
cert_payload() {
    local name="$1" params="$2" check="${3:-false}"
    printf '{"resource":"certificates","state":"present","params":%s,"check_mode":%s,"save_config":true,"sync_nodes":true}\n' \
        "$params" "$check" > "$WORK/$name.json"
}
cert_payload cert_inv '{"action":"inventory"}'
cert_payload cert_renew_ca '{"action":"renew","keystore":"ExtranetKeyStore",'"$CELL_SCOPE"',"alias":"extranet-web"}'
cert_payload cert_renew_root '{"action":"renew","keystore":"DefaultRootStore",'"$CELL_SCOPE"',"alias":"root"}'
cert_payload cert_renew_far '{"action":"renew","keystore":"CellDefaultKeyStore",'"$CELL_SCOPE"',"alias":"default"}'
cert_payload cert_renew_node_check '{"action":"renew","keystore":"NodeDefaultKeyStore",'"$NODE1_SCOPE"',"alias":"default"}' true
cert_payload cert_renew_node '{"action":"renew","keystore":"NodeDefaultKeyStore",'"$NODE1_SCOPE"',"alias":"default"}'
cert_payload cert_request '{"action":"request","keystore":"ExtranetKeyStore",'"$CELL_SCOPE"',"alias":"extranet-web","request_file":"'"$CERT_DIR"'/extranet.csr"}'
cert_payload cert_receive_unknown '{"action":"receive","keystore":"ExtranetKeyStore",'"$CELL_SCOPE"',"alias":"extranet-web","request_alias":"nothing_waits","certificate_file":"'"$CERT_DIR"'/signed.pem"}'
cert_payload cert_signer_nohost '{"action":"refresh_signer","keystore":"CellDefaultTrustStore",'"$CELL_SCOPE"',"alias":"partner-api"}'
cert_payload cert_signer '{"action":"refresh_signer","keystore":"CellDefaultTrustStore",'"$CELL_SCOPE"',"alias":"partner-api","host":"api.partner.sim","port":443}'
printf -- '-----BEGIN CERTIFICATE-----\nSIMULATED\n-----END CERTIFICATE-----\n' > "$WORK/signed.pem"
cp "$WORK/signed.pem" "$WORK/ca.pem"

# --------------------------------------------------------------------------
# Web services policy sets: a default imported, a copy adjusted
# --------------------------------------------------------------------------
payload ps <<'JSON'
{"resource":"policy_set","state":"present",
 "params":{"policy_sets":[{"name":"WSHTTPS default","state":"present","from_default":"WSHTTPS default","policies":{}},{"name":"Corp HTTPS","state":"present","copy_of":"WSHTTPS default","description":"corporate HTTPS","policies":{"WSHTTPS":{"inRequestSSLenabled":"false"},"WSAddressing":{"enabled":"true"}}}]},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON
payload ps_change <<'JSON'
{"resource":"policy_set","state":"present",
 "params":{"policy_sets":[{"name":"WSHTTPS default","state":"present","from_default":"WSHTTPS default","policies":{}},{"name":"Corp HTTPS","state":"present","copy_of":"WSHTTPS default","description":"corporate HTTPS","policies":{"WSHTTPS":{"inRequestSSLenabled":"true"},"WSAddressing":{"enabled":"true"}}}]},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON
payload ps_copy_missing <<'JSON'
{"resource":"policy_set","state":"present",
 "params":{"policy_sets":[{"name":"Orphan copy","state":"present","copy_of":"No such set","policies":{}}]},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON
payload ps_absent <<'JSON'
{"resource":"policy_set","state":"present",
 "params":{"policy_sets":[{"name":"Corp HTTPS","state":"absent"}]},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON

payload sib_absent <<'JSON'
{"resource":"sibus","state":"absent",
 "params":{"bus":"StubBus","members":[],"destinations":[]},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON

payload ds_absent <<'JSON'
{"resource":"datasource","state":"absent",
 "params":{"scope":{"type":"cluster","cluster":"ClusterEXT"},
           "datasources":[{"name":"stubDs","provider":"stubProv","jndi_name":"jdbc/stub","helper":"x"}]},
 "check_mode":false,"save_config":true,"sync_nodes":true}
JSON

# Run one payload through the driver and print the resulting `changed`, or an
# error. Deliberately goes through the sentinel extraction the module uses, so
# a change to the framing breaks here too.
#
# The raw output of every run is appended to $WORK/<payload>.raw, so a check
# that inspects what the driver said - the password-leak guard - reads the
# answers of the runs that actually happened, all of them, instead of running
# the payload again, which would write twice and skew every count after it.
run_one() {
    "$PY" "$STUB/shim.py" "$DRIVER" "$WORK/$1.json" 2>&1 \
      | tee -a "$WORK/$1.raw" \
      | sed -n '/<<<VSSP-JSON>>>/,/<<<END-VSSP-JSON>>>/p' \
      | sed '1d;$d' \
      | "$PY" -c '
import json, sys
answer = json.load(sys.stdin)
if answer.get("failed"):
    print("ERROR " + (answer.get("msg") or "")[:400])
else:
    print(str(answer.get("changed")).lower())
'
}

expect() {
    local label="$1" pl="$2" want="$3"
    local got
    got="$(run_one "$pl")"
    if [ "$got" = "$want" ]; then
        printf '  ok     %-48s changed=%s\n' "$label" "$got"
    else
        printf '  FAIL   %-48s expected %s, got: %s\n' "$label" "$want" "$got"
        fail=1
    fi
}

# The whole message, for the checks that are about what a refusal SAYS.
# A refusal an operator cannot act on is a crash with better manners.
msg_of() {
    "$PY" "$STUB/shim.py" "$DRIVER" "$WORK/$1.json" 2>&1 \
      | sed -n '/<<<VSSP-JSON>>>/,/<<<END-VSSP-JSON>>>/p' \
      | sed '1d;$d' \
      | "$PY" -c '
import json, sys
print((json.load(sys.stdin).get("msg") or "").replace("\n", " "))
'
}

expect_refusal() {
    local label="$1" pl="$2" needle="$3"
    local got
    got="$(msg_of "$pl")"
    case "$got" in
        *"$needle"*)
            printf '  ok     %-48s refused, and says why\n' "$label" ;;
        *)
            printf '  FAIL   %-48s expected a refusal naming "%s", got: %s\n' \
                "$label" "$needle" "${got:-<no message>}"
            fail=1 ;;
    esac
}

# How many members the fake cell holds, and the port of one of them. Asserted
# rather than described: "check mode writes nothing" is only worth claiming if
# something looks.
cell_members() {
    "$PY" -c '
import json, os
state = json.load(open(os.environ["WAS_SIM_STATE"]))
print(len(state.get("members", {})))
'
}

member_port() {
    "$PY" -c '
import json, os, sys
state = json.load(open(os.environ["WAS_SIM_STATE"]))
server, endpoint = sys.argv[1], sys.argv[2]
for entry in state.get("entries", {}).values():
    if entry["serverName"] != server:
        continue
    for special_id in entry["special_ids"]:
        special = state["specials"][special_id]
        if special["endPointName"] == endpoint:
            print(state["ports"][special["endPoint"]]["port"])
            sys.exit(0)
print("absent")
' "$1" "$2"
}

expect_value() {
    local label="$1" got="$2" want="$3"
    if [ "$got" = "$want" ]; then
        printf '  ok     %-48s %s\n' "$label" "$got"
    else
        printf '  FAIL   %-48s expected %s, got %s\n' "$label" "$want" "$got"
        fail=1
    fi
}

# One list field of the driver's answer ("before", which is what a read-only
# handler read), space-separated.
answer_field() {
    "$PY" "$STUB/shim.py" "$DRIVER" "$WORK/$1.json" 2>&1 \
      | sed -n '/<<<VSSP-JSON>>>/,/<<<END-VSSP-JSON>>>/p' \
      | sed '1d;$d' \
      | "$PY" -c '
import json, sys
print(" ".join((json.load(sys.stdin).get("before") or {}).get(sys.argv[1]) or []))
' "$2"
}

# How many times an application was started or stopped, from the fake cell.
app_events() {
    "$PY" -c '
import json, os, sys
events = json.load(open(os.environ["WAS_SIM_STATE"])).get("app_events", [])
print(sum(1 for e in events if e.startswith(sys.argv[1] + " " + sys.argv[2] + " ")))
' "$1" "$2"
}

# Members of one cluster, as the cluster object lists them.
cluster_size() {
    "$PY" -c '
import json, os, sys
for cluster in json.load(open(os.environ["WAS_SIM_STATE"]))["clusters"].values():
    if cluster["name"] == sys.argv[1]:
        print(len(cluster.get("member_ids", []))); sys.exit(0)
print(0)
' "$1"
}

app_value() {
    "$PY" -c '
import json, os, sys
apps = json.load(open(os.environ["WAS_SIM_STATE"])).get("applications", {})
print(apps.get(sys.argv[1], {}).get(sys.argv[2], "absent"))
' "$1" "$2"
}


echo "=== module -> driver -> handler -> fake cell ==="
expect "create"                             present     true
expect "replay (idempotency)"               present     false
expect "--check on a real gap"              drift_check true
expect "replay after --check (nothing written)" present false

echo
echo "=== cluster members: the application servers ==="
# Vertical and horizontal in one call: 2 JVMs on STUBNode01, 1 on STUBNode02.
expect "create 3 members in one wsadmin call"  members          true
expect "replay (idempotency)"                  members          false
expect_value "members in the cell" "$(cell_members)" "3"
expect_value "vertical members got distinct ports" \
    "$([ "$(member_port ClusterEXT_STUBNode01_01 WC_defaulthost)" \
       != "$(member_port ClusterEXT_STUBNode01_02 WC_defaulthost)" ] && echo distinct)" \
    "distinct"

expect "pin an endpoint port"                  member_pin       true
expect_value "the pinned port was applied" \
    "$(member_port ClusterEXT_STUBNode01_02 WC_defaulthost)" "9382"
# The regression this guards: planning a port change used to mutate the state
# it was comparing against - a shallow dict copy - so the write was skipped and
# the diff claimed a change that never happened. Convergence is the proof.
expect "replay the pinned port (convergence)"  member_pin       false

expect "drain a member with weight 0"          member_drain     true
expect "replay the drain"                      member_drain     false

expect "--check a new member"                  member_new_check true
expect_value "check mode created nothing" "$(cell_members)" "3"

expect "delete one member"                     member_absent    true
expect "replay the delete"                     member_absent    false
expect_value "members left in the cell" "$(cell_members)" "2"

expect_refusal "members in a cluster that does not exist" \
    member_no_cluster "does not exist in this cell"
# The same request under --check is a plan, not a refusal: the cluster is a
# future, and a dry run of a first build has to be possible.
expect "--check on a cluster not created yet"   member_future_check true
expect_value "and it still created nothing" "$(cell_members)" "2"
expect_refusal "two JVMs on one node claiming one port" \
    member_port_clash "cannot share a port"

echo
echo "=== J2C authentication aliases ==="
# The stored password, and how many times it was written - read from the fake
# cell's state, which is the only place it exists.
j2c_pw() {
    "$PY" -c '
import json, os, sys
for o in json.load(open(os.environ["WAS_SIM_STATE"])).get("objects", {}).values():
    if o["type"] == "JAASAuthData" and o["attrs"]["alias"] == sys.argv[1]:
        print("%s/%s" % (o["attrs"]["_password"], o["attrs"]["_password_writes"]))
        sys.exit(0)
print("absent")
' "$1"
}

expect "create an alias"                        j2c_create           true
expect "replay (idempotency)"                   j2c_create           false
expect "--check a new user"                     j2c_user_check       true
expect_value "the check wrote nothing" "$(j2c_pw stubDbAlias)" "MARKER-pw-1/1"
expect "new password, on_create: left alone"    j2c_new_pw_on_create false
expect_value "and it was not written" "$(j2c_pw stubDbAlias)" "MARKER-pw-1/1"
expect "new password, always: rotated"          j2c_rotate           true
expect_value "and it was written once more" "$(j2c_pw stubDbAlias)" "MARKER-pw-2/2"

# The guard that matters most for this resource. Every answer the driver gave
# about an alias is searched for the password markers - including the rotation,
# where the new password was in the request and must not be in the answer.
leak=""
for pl in j2c_create j2c_user_check j2c_new_pw_on_create j2c_rotate; do
    if grep -q "MARKER-pw" "$WORK/$pl.raw"; then
        leak="$leak $pl"
    fi
done
expect_value "no password in any driver answer" "${leak:-none}" "none"

expect "delete"                                 j2c_absent           true
expect "replay delete"                          j2c_absent           false

echo
echo "=== JDBC providers and datasources ==="
# Read a value back from the fake cell: a provider's classpath, a datasource's
# pool attribute or custom property, how many datasources exist.
cell_value() {
    "$PY" -c '
import json, os, sys
objs = json.load(open(os.environ["WAS_SIM_STATE"])).get("objects", {})
kind, name, key = sys.argv[1], sys.argv[2], sys.argv[3]
def find(t, n):
    for i, o in objs.items():
        if o["type"] == t and o["attrs"].get("name") == n:
            return i, o
    return None, None
if kind == "count":
    print(sum(1 for o in objs.values() if o["type"] == name)); sys.exit(0)
if kind == "provider":
    _, o = find("JDBCProvider", name); print(o["attrs"][key] if o else "absent"); sys.exit(0)
if kind == "library":
    _, o = find("Library", name); print(o["attrs"].get(key, "") if o else "absent"); sys.exit(0)
_, ds = find("DataSource", name)
if ds is None:
    print("absent"); sys.exit(0)
if kind == "pool":
    print(objs[ds["attrs"]["connectionPool"]]["attrs"][key]); sys.exit(0)
if kind == "property":
    for p in objs[ds["attrs"]["propertySet"]]["attrs"]["resourceProperties"]:
        if objs[p]["attrs"]["name"] == key:
            print(objs[p]["attrs"]["value"]); sys.exit(0)
    print("absent")
' "$1" "$2" "$3"
}

expect_refusal "a provider type the cell does not offer" \
    jdbc_prov_unknown "is not offered by this cell"
expect "create a provider"                      jdbc_prov            true
expect "replay (idempotency)"                   jdbc_prov            false
expect "a new driver jar"                       jdbc_prov_newjar     true
expect_value "the jar was replaced, not appended" \
    "$(cell_value provider stubProv classpath)" "/drv/jt400-11.jar"

expect_refusal "a datasource whose J2C alias does not exist" \
    ds "does not exist in the cell"
expect "the alias it needs"                     ds_alias             true
expect "create a datasource"                    ds                   true
expect "replay (idempotency)"                   ds                   false
expect_value "pool maxConnections set"      "$(cell_value pool stubDs maxConnections)" "30"
expect_value "pool reapTime left at default" "$(cell_value pool stubDs reapTime)" "180"
expect_value "custom property set"          "$(cell_value property stubDs databaseName)" "STUB"
expect "pool maxConnections 30 -> 50"           ds_pool              true
expect "replay (idempotency)"                   ds_pool              false
expect "--check a new datasource"               ds_check_new         true
expect_value "the check created nothing" "$(cell_value count DataSource -)" "1"

echo
echo "=== server settings: transactions, EJB container, CDI, JPA ==="
# Read every member's value of one attribute, the way the handler sets it.
server_values() {
    "$PY" -c '
import json, os, sys
state = json.load(open(os.environ["WAS_SIM_STATE"]))
objs = state["objects"]
kind, key = sys.argv[1], sys.argv[2]
if kind == "jpa_level":
    print(",".join(sorted(state.get("jpa_levels", {}).values()))); sys.exit(0)
if kind == "enableHA":
    print(",".join(c.get("enableHA", "false") for c in state["clusters"].values())); sys.exit(0)
def server_of(i):
    while i in objs:
        i = objs[i]["parent"]
    return i.split("(", 1)[0][len("Server:"):]
out = []
for i, o in sorted(objs.items()):
    if kind == "property" and o["type"] == "Property" and o["attrs"]["name"] == key:
        out.append(o["attrs"]["value"])
    elif o["type"] == kind:
        out.append(o["attrs"].get(key, "default"))
if kind == "logdir":
    for i, o in objs.items():
        if o["type"] == "TransactionService":
            out.append(str(o["attrs"].get("transactionLogDirectory", "").endswith(server_of(i))))
print(",".join(sorted(out)))
' "$1" "$2"
}
expect "timeouts, log directory, peer recovery"   tx                   true
expect "replay (idempotency)"                     tx                   false
expect_value "one log directory per member, its own" "$(server_values logdir -)" "True,True,True"
expect_value "peer recovery on the cluster"       "$(server_values enableHA -)" "true"
expect_refusal "a misspelt attribute" \
    tx_misspelt "has no attribute totalTranLifeTimeout"
expect_refusal "local persistent timers on three members" \
    ejb_local_timers "fire once per member"
expect "cache size and shared timer database"     ejb                  true
expect "replay (idempotency)"                     ejb                  false
expect_value "every member, the shared database" "$(server_values EJBTimer datasourceJNDIName)" "jdbc/stub,jdbc/stub,jdbc/stub"
expect_refusal "a timer database the cell does not have" \
    ejb_missing_ds "is not a datasource of this cell"
expect "CDI implicit archives off"                cdi                  true
expect "replay (idempotency)"                     cdi                  false
expect "CDI implicit archives back on"            cdi_flip             true
expect_value "one property per member, modified not duplicated" \
    "$(server_values property com.ibm.ws.cdi.enableImplicitBeanArchives)" "true,true,true"
expect "JPA 2.0, its provider, a JTA default"     jpa                  true
expect "replay (idempotency)"                     jpa                  false
expect_value "the JPA level of the cluster"       "$(server_values jpa_level -)" "2.0"
expect_refusal "settings for a cluster that does not exist" \
    settings_no_cluster "does not exist in this cell"
expect "--check on a cluster not created yet"     settings_future_check true
expect_refusal "state absent" \
    settings_absent "no state absent"

echo
echo "=== dynamic cache, logging and PMI, on every member ==="
expect "dynamic cache, disk offload, servlet cache" dynacache          true
expect "replay (idempotency)"                     dynacache            false
expect_value "each member offloads to its own directory" \
    "$(server_values DynamicCache diskOffloadLocation | tr ',' '\n' | sort -u | wc -l | tr -d ' ')" "3"
expect "HPEL on, basic logging off"               hpel                 true
expect "replay (idempotency)"                     hpel                 false
expect_value "HPEL on the three members"          "$(server_values HighPerformanceExtensibleLogging enable)" "true,true,true"
expect_value "basic logging off on the three"     "$(server_values RASLoggingService enable)" "false,false,false"
expect "PMI extended"                             pmi                  true
expect "replay (idempotency)"                     pmi                  false

echo
echo "=== log management: by cluster, by server, by node agent ==="
# node/server=value for every object of a type - a StreamRedirect of one role
# (out, err), or a process environment entry by name.
log_values() {
    "$PY" -c '
import json, os, sys
objs = json.load(open(os.environ["WAS_SIM_STATE"]))["objects"]
kind, key = sys.argv[1], sys.argv[2]
role = sys.argv[3] if len(sys.argv) > 3 else None
def server_of(i):
    while i in objs:
        i = objs[i]["parent"]
    return i.split("(", 1)[0][len("Server:"):]
out = []
for i, o in objs.items():
    if o["type"] != kind or (role and o["attrs"].get("_role") != role):
        continue
    if kind == "Property":
        if o["attrs"]["name"] != key or objs[o["parent"]]["type"] != "JavaProcessDef":
            continue
        out.append("%s=%s" % (server_of(i), o["attrs"]["value"]))
    else:
        out.append("%s=%s" % (server_of(i), o["attrs"].get(key, "default")))
print(",".join(sorted(out)))
' "$@"
}
only() { tr ',' '\n' | grep -- "$1" | paste -sd, -; }
expect "cluster: rotation, native logs, dumps"    logs_cluster         true
expect "replay (idempotency)"                     logs_cluster         false
expect_value "the excluded member is left alone" \
    "$(log_values StreamRedirect maxNumberOfBackupFiles out | only ClusterEXT_STUBNode01_0)" \
    "STUBNode01/ClusterEXT_STUBNode01_01=10,STUBNode01/ClusterEXT_STUBNode01_02=default"
expect_value "SystemErr, its own object" \
    "$(log_values StreamRedirect rolloverSize err | only ClusterEXT_STUBNode01_01)" \
    "STUBNode01/ClusterEXT_STUBNode01_01=50"
expect_value "SystemOut keeps its own file name" \
    "$(log_values StreamRedirect fileName out | only ClusterEXT_STUBNode01_01)" \
    'STUBNode01/ClusterEXT_STUBNode01_01=${SERVER_LOG_ROOT}/SystemOut.log'
expect_value "each member its own dump directory" \
    "$(log_values Property IBM_JAVACOREDIR | only ClusterEXT_STUBNode01_01)" \
    "STUBNode01/ClusterEXT_STUBNode01_01=/dumps/STUBNode01/ClusterEXT_STUBNode01_01"
expect "server: its own, a time rotation"         logs_server          true
expect "replay (idempotency)"                     logs_server          false
expect "replay the cluster after it: no fight"    logs_cluster         false
expect_value "time rotation on that member only" \
    "$(log_values StreamRedirect rolloverType out | only ClusterEXT_STUBNode01_0)" \
    "STUBNode01/ClusterEXT_STUBNode01_01=BOTH,STUBNode01/ClusterEXT_STUBNode01_02=TIME"
expect "every node agent, but one"                logs_nodeagents      true
expect "replay (idempotency)"                     logs_nodeagents      false
expect_value "no node agent on the manager's node, none on the excluded" \
    "$(log_values StreamRedirect maxNumberOfBackupFiles out | only nodeagent | tr ',' '\n' | grep -c 'STUBNode01/\|STUBCellManager01' || true)" "0"
expect_value "every other node agent: 20 backups" \
    "$(log_values StreamRedirect maxNumberOfBackupFiles out | only nodeagent | tr ',' '\n' | grep -vc '=20$' || true)" "0"
expect "one node agent, its own"                  logs_nodeagent_one   true
expect "replay the node agents after it"          logs_nodeagents      false
expect_value "that one: 3 backups" \
    "$(log_values StreamRedirect maxNumberOfBackupFiles out | only STUBNode01/nodeagent)" \
    "STUBNode01/nodeagent=3"
expect_refusal "a transaction service on a node agent" \
    logs_nodeagent_tx "is a node agent"
expect_refusal "a node with no node agent" \
    logs_nodeagent_none "does not exist in this cell"
expect_refusal "a misspelt rotation attribute" \
    logs_stream_misspelt "has no attribute rolloverSise"

echo
echo "=== security: the four registries ==="
# The active registry and the LDAP state, read from the fake cell.
security_state() {
    "$PY" -c '
import json, os
objs = json.load(open(os.environ["WAS_SIM_STATE"]))["objects"]
sec = [o for o in objs.values() if o["type"] == "Security"][0]["attrs"]
ldap = [o for o in objs.values() if o["type"] == "LDAPUserRegistry"][0]["attrs"]
print("%s|%s|%d|%s" % (objs[sec["activeUserRegistry"]]["type"], sec["appEnabled"],
                       len(ldap.get("hosts", [])), ldap.get("_password_writes", 0)))
'
}
expect "federated, application security on"       sec_federated        true
expect "replay (idempotency)"                     sec_federated        false
expect "LDAP over TLS, two hosts, made active"    sec_ldap             true
expect "replay, password on_create: left alone"   sec_ldap             false
expect_value "LDAP active, two hosts, password once" "$(security_state)" "LDAPUserRegistry|true|2|1"
expect "password always: rotated"                 sec_ldap_rotate      true
expect_value "and written once more"              "$(security_state)" "LDAPUserRegistry|true|2|2"
leak=""
for pl in sec_ldap sec_ldap_rotate; do
    if grep -q "MARKER-ldap" "$WORK/$pl.raw"; then leak="$leak $pl"; fi
done
expect_value "no bind password in any driver answer" "${leak:-none}" "none"
expect_refusal "the local OS registry across several hosts" \
    sec_localos "own operating system"
expect "custom registry with its properties"      sec_custom           true
expect "replay (idempotency)"                     sec_custom           false
expect_refusal "state absent" \
    sec_absent "no state absent"

echo
echo "=== SSL: configurations and signers ==="
expect "cell default to TLS 1.2, node config, signer" ssl              true
expect "replay (idempotency)"                     ssl                  false
expect_refusal "a key store the cell does not have" \
    ssl_missing_store "no key store NoSuchKeyStore"
expect "node config and signer removed"           ssl_absent           true
expect "replay delete"                            ssl_absent           false

echo
echo "=== certificates: the inventory, and each way of renewing ==="
# status=count pairs, and one certificate's expiry and users, read through the
# driver as the inventory role reads them.
cert_inventory() {
    "$PY" "$STUB/shim.py" "$DRIVER" "$WORK/cert_inv.json" 2>&1 \
      | sed -n '/<<<VSSP-JSON>>>/,/<<<END-VSSP-JSON>>>/p' | sed '1d;$d' \
      | "$PY" -c '
import json, sys
found = json.load(sys.stdin)["before"]
query = sys.argv[1]
if query == "summary":
    print(" ".join("%s=%d" % (k, found["summary"][k]) for k in sorted(found["summary"])))
elif query == "methods":
    print(" ".join(sorted("%s:%s" % (c["alias"], c["method"]) for c in found["certificates"]
                          if c["keystore"] in ("ExtranetKeyStore", "DefaultRootStore", "CellDefaultTrustStore"))))
else:
    keystore, alias = query.split("/")
    for c in found["certificates"]:
        held = c["alias"].startswith(alias[:-1]) if alias.endswith("*") else c["alias"] == alias
        if c["keystore"] == keystore and held:
            print("%s %s %s %s" % (c["alias"], c["status"], ",".join(c["used_by"]) or "-",
                                   ",".join(c.get("pending_requests", [])) or "-"))
' "$1"
}
expect "inventory: read only"                     cert_inv             false
# Three nodes: the first one's within a month, the other two within three.
expect_value "one of each status, LTPA keys skipped" "$(cert_inventory summary)" "critical=2 ok=2 warning=3"
expect_value "each renewed the way its issuer allows" "$(cert_inventory methods)" \
    "extranet-web:request partner-api:refresh_signer root:manual"
expect_value "who presents the application's certificate" \
    "$(cert_inventory ExtranetKeyStore/extranet-web)" "extranet-web warning ExtranetSSLSettings -"
expect_refusal "renew a CA-signed certificate" \
    cert_renew_ca "a CA outside the cell"
expect_refusal "renew the cell's root" \
    cert_renew_root "the cell's root"
expect "renew: far from expiry, nothing to do"    cert_renew_far       false
expect "renew --check: due, would renew"          cert_renew_node_check true
expect_value "the check run renewed nothing" \
    "$(cert_inventory NodeDefaultKeyStore/default | head -1)" "default critical NodeDefaultSSLSettings -"
expect "renew the first node's certificate"       cert_renew_node      true
expect "replay (idempotency)"                     cert_renew_node      false
expect "request: a CSR for the corporate CA"      cert_request         true
expect_value "the request waits, the CSR is written" \
    "$(cert_inventory ExtranetKeyStore/extranet-web | cut -d' ' -f1,4)-$(grep -c 'BEGIN NEW CERTIFICATE REQUEST' "$WORK/extranet.csr")" \
    "extranet-web extranet-web_$("$PY" -c 'import datetime;print((datetime.date.today()+datetime.timedelta(days=45)).strftime("%Y%m%d"))')-1"
rm -f "$WORK/extranet.csr"
expect "replay (idempotency)"                     cert_request         false
expect_value "and the CSR is extracted again for the CA" \
    "$(grep -c 'BEGIN NEW CERTIFICATE REQUEST' "$WORK/extranet.csr" 2>/dev/null || echo 0)" "1"
expect_refusal "receive an answer nobody asked for" \
    cert_receive_unknown "run action request first"
REQUEST_ALIAS="$(cert_inventory ExtranetKeyStore/extranet-web | cut -d' ' -f4)"
cert_payload cert_receive '{"action":"receive","keystore":"ExtranetKeyStore",'"$CELL_SCOPE"',"alias":"extranet-web","request_alias":"'"$REQUEST_ALIAS"'","certificate_file":"'"$CERT_DIR"'/signed.pem","ca_file":"'"$CERT_DIR"'/ca.pem"}'
expect "receive the answer, replace the old one"  cert_receive         true
expect "replay (idempotency)"                     cert_receive         false
expect_value "the SSL configuration presents the new certificate" \
    "$(cert_inventory "ExtranetKeyStore/$REQUEST_ALIAS")" "$REQUEST_ALIAS ok ExtranetSSLSettings -"
expect_refusal "a signer without its peer" \
    cert_signer_nohost "the peer's host and port"
expect "retrieve the partner's signer again"      cert_signer          true
expect "replay (idempotency)"                     cert_signer          false
expect_value "what is left: the two other nodes', within three months" \
    "$(cert_inventory summary)" "ok=6 warning=2"

echo
echo "=== web services policy sets ==="
expect "a default imported, a copy adjusted"      ps                   true
expect "replay (idempotency)"                     ps                   false
expect "one attribute of the copy changed"        ps_change            true
expect "replay (idempotency)"                     ps_change            false
expect_refusal "a copy of a set nobody imports" \
    ps_copy_missing "does not hold"
"$PY" -c '
import json, os
path = os.environ["WAS_SIM_STATE"]
state = json.load(open(path))
state["policy_attachments"]["Corp HTTPS"] = ["OrdersApp"]
json.dump(state, open(path, "w"))
'
expect_refusal "deleting a set an application uses" \
    ps_absent "attached to OrdersApp"
"$PY" -c '
import json, os
path = os.environ["WAS_SIM_STATE"]
state = json.load(open(path))
state["policy_attachments"] = {}
json.dump(state, open(path, "w"))
'
expect "delete the copy"                          ps_absent            true
expect "replay delete"                            ps_absent            false

echo
echo "=== JDBC, removed ==="
expect "delete the datasource"                  ds_absent            true
expect "replay the delete"                      ds_absent            false
expect "delete the provider"                    jdbc_prov_absent     true
expect "replay the delete"                      jdbc_prov_absent     false
expect "delete the alias"                       ds_alias_absent      true

echo
echo "=== shared libraries ==="
expect "create a library"                       lib                  true
expect "replay (idempotency)"                   lib                  false
expect "a jar added to its directory"           lib_more             true
expect_value "the class path was replaced, not appended" \
    "$(cell_value library stubLib classPath)" "/s/a.jar;/s/b.jar;/s/c.jar"
expect "replay (idempotency)"                   lib_more             false
expect "delete"                                 lib_absent           true
expect "replay delete"                          lib_absent           false

echo
echo "=== WebSphere variables ==="
expect "create two variables"                   var_create           true
expect "replay (idempotency)"                   var_create           false
expect "a value changed"                        var_change           true
expect "replay (idempotency)"                   var_change           false
expect "delete"                                 var_absent           true
expect "replay delete"                          var_absent           false

echo
echo "=== applications: install, reinstall, references, uninstall ==="
expect "the library the applications bind to"  app_lib              true
expect "install on the cluster"                 app_install          true
expect "replay (idempotency)"                   app_install          false
expect_value "started on each member of the cluster" \
    "$(app_events start StubApp)" "$(cluster_size ClusterEXT)"
expect "a second application, on one server"    app_other            true
expect_value "what OtherApp still uses, StubApp left out" \
    "$(answer_field app_refs jndi) $(answer_field app_refs libraries)" "jdbc/sharedDS appLib"
expect "a changed archive is reinstalled"       app_reinstall        true
expect_value "stopped on each member before the uninstall" \
    "$(app_events stop StubApp)" "$(cluster_size ClusterEXT)"
expect_value "the new archive is the one installed" \
    "$(app_value StubApp archive)" "/s/StubApp-1.1.ear"
expect "uninstall"                              app_absent           true
expect "replay uninstall"                       app_absent           false
expect "uninstall the second"                   app_other_absent     true
expect "the library, once nothing uses it"      app_lib_absent       true
expect_refusal "a cluster that does not exist"  app_no_cluster       "does not exist"

echo
echo "=== service integration bus ==="
engine_store() {
    "$PY" -c '
import json, os
for o in json.load(open(os.environ["WAS_SIM_STATE"])).get("objects", {}).values():
    if o["type"] == "SIBMessagingEngine":
        print("data" if o["attrs"]["dataStore"] else "file")
' | head -1
}
expect "create bus, member and destinations"    sib                  true
expect "replay (idempotency)"                   sib                  false
expect_value "three destinations" "$(cell_value count SIBQueue -)/$(cell_value count SIBTopicSpace -)" "2/1"
expect "redelivery limit 5 -> 10"               sib_redelivery       true
expect "replay (idempotency)"                   sib_redelivery       false
# The safety property of this resource: a store change is reported, never done.
expect "declared store data, engine has file"   sib_store_drift      false
expect_value "the engine was not recreated" "$(engine_store)" "file"
expect_refusal "an exception destination that is not on the bus" \
    sib_bad_exception "is not a destination of bus"

echo
echo "=== JMS on the default messaging provider ==="
expect "create factory, queue, topic, spec"     jms                  true
expect "replay (idempotency)"                   jms                  false
expect_value "four JMS resources" \
    "$(cell_value count SIBJMSConnectionFactory -)$(cell_value count SIBJMSQueue -)$(cell_value count SIBJMSTopic -)$(cell_value count SIBJMSActivationSpec -)" "1111"
expect "connection factory description"         jms_cf_change        true
expect "replay (idempotency)"                   jms_cf_change        false
expect_refusal "a JMS queue on a topic space" \
    jms_queue_on_topic "which is a topic space"
expect_refusal "an activation spec on a JNDI nothing carries" \
    jms_as_unknown "never receive a message"
expect "an activation spec on another scope's queue" \
                                                jms_as_other_scope   true
expect "delete the four"                        jms_absent           true
expect "replay delete"                          jms_absent           false

echo
echo "=== JMS on IBM MQ ==="
expect "create factory, queue, topic, spec"     mq                   true
expect "replay, WAS defaults not declared"      mq                   false
expect_value "four MQ resources" \
    "$(cell_value count MQConnectionFactory -)$(cell_value count MQQueue -)$(cell_value count MQTopic -)$(cell_value count J2CActivationSpec -)" "1111"
expect "factory moved to CLIENT on a host"      mq_client            true
expect "replay (idempotency)"                   mq_client            false
expect_refusal "a CLIENT factory with no host" \
    mq_client_nowhere "neither a host nor a connection_list"
expect "delete the four"                        mq_absent            true
expect "replay delete"                          mq_absent            false

echo
echo "=== the bus, deleted ==="
expect "delete the bus"                         sib_absent           true
expect "replay delete"                          sib_absent           false
expect_value "it took its members and destinations" \
    "$(cell_value count SIBusMember -)/$(cell_value count SIBQueue -)/$(cell_value count SIBMessagingEngine -)" "0/0/0"

echo
echo "=== the shared model, rendered for WAS traditional ==="
# The bus rendering's rules: no member means the run's cluster, and a value WAS
# constrains is checked before any session - here a misspelt reliability.
buses="$("$PY" -c '
import sys
sys.path.insert(0, sys.argv[1])
import traditional as T
r = T.sibus_specs([
    {"name": "A", "destinations": [{"name": "Q"}]},
    {"name": "B", "destinations": [{"name": "Q", "reliability": "VERY_RELIABLE"}]}], "ClusterEXT01")
print("|".join([str(len(r["errors"])), ",".join(b["bus"] for b in r["buses"]),
                r["buses"][0]["members"][0]["cluster"]]))
' "$COLLECTION/plugins/filter")"
expect_value "bus rendering rules" "$buses" "1|A|ClusterEXT01"
# The JMS grouping: one group per scope and provider, every group told about
# every declared destination (an activation spec may listen across scopes),
# and a default messaging resource with no bus refused.
groups="$("$PY" -c '
import sys
sys.path.insert(0, sys.argv[1])
import traditional as T
r = T.jms_groups({
    "queues": [{"name": "Q", "jndi_name": "jms/q", "queue": "Q", "bus": "B", "scope": "cell"}],
    "activation_specs": [{"name": "AS", "jndi_name": "jms/as", "destination_jndi": "jms/q", "bus": "B"},
                         {"name": "NoBus", "jndi_name": "jms/nb", "destination_jndi": "jms/q"}]},
    {"type": "cluster"}, "C", "Cell")
print("|".join([str(len(r["errors"])), str(len(r["groups"])),
                ",".join(sorted(g["scope"]["type"] for g in r["groups"])),
                str(all("jms/q" in g["known_destinations"] for g in r["groups"]))]))
' "$COLLECTION/plugins/filter")"
expect_value "JMS grouping rules" "$groups" "1|2|cell,cluster|True"
# The IBM MQ side of the grouping: the shared connection is merged into the
# factory and the spec - the resource keeping its own keys - not into a queue;
# a bus on an MQ resource, and an MQ queue naming no queue, refused.
mqgroups="$("$PY" -c '
import sys
sys.path.insert(0, sys.argv[1])
import traditional as T
r = T.jms_groups({
    "mq_connection": {"qmgr": "QM1", "transport": "CLIENT", "host": "mq", "port": 1414},
    "connection_factories": [{"name": "CF", "jndi_name": "jms/cf", "provider": "mq", "port": 1415}],
    "queues": [{"name": "Q", "jndi_name": "jms/q", "provider": "mq", "queue": "Q.IN"},
               {"name": "NoQ", "jndi_name": "jms/nq", "provider": "mq"},
               {"name": "Bus", "jndi_name": "jms/bq", "provider": "mq", "queue": "B", "bus": "B"}]},
    {"type": "cluster"}, "C", "Cell")
g = r["groups"][0]
cf = g["connection_factories"][0]
print("|".join([str(len(r["errors"])), g["provider"], cf["qmgr"], cf["host"], str(cf["port"]),
                str("qmgr" in g["queues"][0])]))
' "$COLLECTION/plugins/filter")"
expect_value "JMS grouping rules, IBM MQ" "$mqgroups" "2|mq|QM1|mq|1415|False"

# The server settings intents: what WAS would accept and should not, refused
# by the model before any session - a lifetime above the maximum, peer
# recovery with the logs under each profile, a JPA provider of the wrong
# level, a JTA default on a non-transactional datasource, a custom scheduler
# with a datasource WAS would ignore - and the per-server log directory.
settings="$("$PY" -c '
import sys
sys.path.insert(0, sys.argv[1])
import traditional as T
a = T.transaction_settings({"total_timeout": "10m", "maximum_timeout": "5m", "peer_recovery": True}, "C", True)
b = T.transaction_settings({"total_timeout": "2m", "log_root": "/shared/tx", "peer_recovery": True}, "C", True)
c = T.jpa_settings({"spec_level": "2.0", "provider": "eclipselink", "jta_datasource": "jdbc/r"},
                   [{"jndi_name": "jdbc/r", "transactional": "false"}])
d = T.ejb_container_settings({"timers": {"scheduler_jndi": "s", "datasource_jndi": "jdbc/t"}, "cache_cleanup_interval": "3s"})
e = T.cdi_settings({"implicit_bean_archives": False})
print("|".join([str(len(a["errors"])), b["settings"]["components"]["TransactionService"]["transactionLogDirectory"],
                b["settings"]["cluster_attributes"]["enableHA"], str(len(c["errors"])), str(len(d["errors"])),
                d["settings"]["components"]["EJBCache"]["cleanupInterval"],
                e["settings"]["jvm_properties"]["com.ibm.ws.cdi.enableImplicitBeanArchives"]]))
' "$COLLECTION/plugins/filter")"
expect_value "server settings rules" "$settings" "2|/shared/tx/C/{node}/{server}|true|2|1|3000|false"

# Families 5, 6 and 1: the rules each intent refuses before any session.
family5="$("$PY" -c '
import sys
sys.path.insert(0, sys.argv[1])
import traditional as T
a = T.dynacache_settings({"disk_offload": True, "disk_offload_root": "/dc"})
b = T.log_management_plan([{"scope": {"cluster": "C"}, "mode": "basic", "hpel": {"log": {"max_size_mb": 5}}}])
c = T.pmi_settings({"statistic_set": "custom"})
d = T.security_settings({"registry": {"type": "ldap", "primary_admin_id": "a",
                         "ldap": {"server_type": "ACTIVE_DIRECTORY", "hosts": ["h"], "base_dn": "dc=x"}}})
e = T.ssl_settings({"configs": [{"alias": "A", "keystore": "k", "truststore": "t", "protocol": "SSL_TLS"},
                                {"alias": "CellDefaultSSLSettings", "state": "absent"}]})
f = T.policy_set_settings([{"name": "WSHTTPS default", "from_default": "WSHTTPS default",
                            "policies": {"WSHTTPS": {"x": 1}}}])
print("|".join([a["settings"]["components"]["DynamicCache"]["diskOffloadLocation"],
                str(len(b["errors"])), str(len(c["errors"])), str(len(d["errors"])),
                d["settings"]["registry"]["hosts"][0]["port"], str(len(e["errors"])), str(len(f["errors"]))]))
' "$COLLECTION/plugins/filter")"
expect_value "families 5, 6 and 1 rules" "$family5" "/dc/{node}/{server}|1|1|1|389|2|1"

# Log management: the defaults under every configuration, the most precise
# scope winning, what one mode or one rollover type does not use - dropped
# when inherited, refused when declared - and the paths servers would share.
logplan="$("$PY" -c '
import sys
sys.path.insert(0, sys.argv[1])
import traditional as T
p = T.log_management_plan([
    {"name": "c", "scope": {"cluster": "C"}, "system_out": {"rollover": "time", "start_hour": 2}},
    {"name": "s", "scope": {"node": "N", "server": "S"}, "mode": "hpel",
     "hpel": {"log": {"max_age": "72h", "max_size_mb": False, "file_switch_hour": 0}}},
    {"name": "all", "scope": {"nodeagent": "*"}},
    {"name": "one", "scope": {"nodeagent": "N"}}],
    {"mode": "basic", "system_out": {"rollover": "size", "max_size_mb": 50, "backups": 10},
     "dumps": {"directory": "/d/{node}/{server}"}})
c, s, a, o = p["configs"]
q = T.log_management_plan([
    {"scope": {"cluster": "C"}, "mode": "hpel", "system_out": {"backups": 1}},
    {"scope": {"cluster": "D"}, "mode": "basic", "system_out": {"rollover": "time", "max_size_mb": 5}},
    {"scope": {"cluster": "E"}, "mode": "basic", "trace": {"file": "/logs/trace.log"}},
    {"scope": {"nodeagent": "*"}, "mode": "basic", "native_logs": {"stdout": "/l/{server}/o.log"}},
    {"scope": {"cluster": "C"}, "mode": "basic"},
    {"scope": {"node": "N", "server": "nodeagent"}, "mode": "basic"}])
so = c["settings"]["components"]["SystemOut"]
hl = s["settings"]["components"]["HPELLog"]
print("|".join([str(len(p["errors"])), ",".join(c["target"]["exclude"]),
                so["rolloverType"], so["baseHour"], str("rolloverSize" in so),
                str("SystemOut" in s["settings"]["components"]),
                hl["purgeMinTime"], hl["purgeBySizeEnabled"], hl["fileSwitchTime"],
                ",".join(a["target"]["exclude"]), str("exclude" in o["target"]),
                c["settings"]["process_env"]["IBM_HEAPDUMPDIR"], ",".join(c["dump_dirs"]),
                str(len(q["errors"]))]))
' "$COLLECTION/plugins/filter")"
expect_value "log management plan" "$logplan" \
    "0|N/S|TIME|2|False|False|72|false|0|N/nodeagent|False|/d/{node}/{server}|/d/{node}/{server}|6"
# The library rendering's rules, on their own: a pattern that matched nothing
# is refused, an explicit list is kept in its order, an expansion is sorted -
# find returns files in filesystem order, and a class path that reshuffles
# between runs would read as a change every time.
libs="$("$PY" -c '
import sys
sys.path.insert(0, sys.argv[1])
import traditional as T
r = T.library_groups(
    [{"name": "empty", "dir": "/nowhere"},
     {"name": "explicit", "jars": ["/z/zz.jar", "/a/aa.jar"]},
     {"name": "pattern", "dir": "/s"}],
    {"empty": [], "pattern": ["/s/b.jar", "/s/a.jar"]},
    {"type": "cluster"}, "C", "Cell")
libs = dict((l["name"], l["class_path"]) for g in r["groups"] for l in g["libraries"])
print("|".join([str(len(r["errors"])), "empty" if "empty" not in libs else "kept",
                ",".join(libs["explicit"]), ",".join(libs["pattern"])]))
' "$COLLECTION/plugins/filter")"
expect_value "library rendering rules" "$libs" \
    "1|empty|/z/zz.jar,/a/aa.jar|/s/a.jar,/s/b.jar"
# plugins/filter/traditional.py turns the layer-1 declaration into the module
# arguments above. Asserted against the real example model, so a change to the
# vendor table or the pool translation shows up here, not on a cell.
render="$("$PY" -c '
import io, json, sys, yaml
sys.path.insert(0, sys.argv[1])
import traditional as T
model = yaml.safe_load(io.open(sys.argv[2]))
vendors = yaml.safe_load(io.open(sys.argv[3]))["jdbc_vendors"]
r = T.jdbc_groups(model["datasources"], vendors, {"type": "cluster"}, "ClusterEXT01", "Cell")
g = r["groups"][0]
p, d = g["providers"][0], g["datasources"][0]
print("|".join([str(len(r["errors"])), g["scope"]["cluster"], p["provider_type"],
                d["helper"].rsplit(".", 1)[1], str(d["pool"]["unusedTimeout"]),
                str(d["pool"]["connectionTimeout"]), p["name"]]))
' "$COLLECTION/plugins/filter" "$ROOT/model/example/common.yml" \
  "$COLLECTION/roles/model/vars/jdbc_vendors.yml")"
expect_value "example model -> WAS arguments" "$render" \
    "0|ClusterEXT01|DB2 UDB for iSeries (Toolbox)|DB2AS400DataStoreHelper|1800|30|as400ExtranetProvider"

echo
echo "=== the cluster, deleted with its members ==="
expect "delete"                             absent      true
expect "replay delete"                      absent      false
expect_value "deleting the cluster took its members" "$(cell_members)" "0"
expect_value "and their server objects" "$(cell_value count TransactionService -)" "0"

echo
echo "=== guard: credentials on the command line must be refused ==="
# This is the regression that matters most. Anything on a wsadmin command line
# is visible in ps and lands in the Ansible log.
set +e
sh "$STUB/wsadmin.sh" -lang jython -username wsadmin -password secret \
   -f "$DRIVER" "$WORK/present.json" >"$WORK/guard.out" 2>&1
rc=$?
set -e
if [ "$rc" -eq 93 ]; then
    echo "  ok     refused with exit 93"
else
    echo "  FAIL   expected exit 93, got $rc"
    sed 's/^/         /' "$WORK/guard.out" | head -4
    fail=1
fi

echo
echo "=== guard: the properties file must be 0600 ==="
install -m 0644 /dev/null "$WORK/loose.props"
set +e
sh "$STUB/wsadmin.sh" -lang jython -wsadmin_properties "$WORK/loose.props" \
   -f "$DRIVER" "$WORK/present.json" >"$WORK/mode.out" 2>&1
rc=$?
set -e
if [ "$rc" -eq 98 ]; then
    echo "  ok     refused with exit 98"
else
    echo "  FAIL   expected exit 98, got $rc"
    sed 's/^/         /' "$WORK/mode.out" | head -4
    fail=1
fi

echo
echo "=== sync only on real change ==="
# "No change, no ripple" is the property a truthful `changed` buys. The fake
# cell counts syncs, so it can be asserted rather than described.
syncs="$("$PY" -c '
import json, os
print(json.load(open(os.environ["WAS_SIM_STATE"])).get("syncs", 0))
')"
# Sixty-four effective changes above. The cluster: created, members created,
# a port pinned, a member drained, a member deleted, the cluster deleted (6).
# The aliases: created, password rotated, deleted (3). JDBC: provider created,
# its jar replaced, an alias created, a datasource created, its pool changed,
# the datasource deleted, the provider deleted, the alias deleted (8).
# Libraries: created, a jar added, deleted (3). The bus: created, a redelivery
# limit changed, deleted (3). JMS: created, a factory changed, deleted (3).
# JMS on IBM MQ: created, a factory moved to CLIENT, deleted (3).
# Server settings: transactions, EJB, CDI on then back, JPA (5).
# Dynamic cache, HPEL, PMI (3). Log management: a cluster, a server of it,
# every node agent, one node agent (4). Security: federated, LDAP, the password
# rotated, custom (4). SSL: created, removed (2). Certificates: a node's
# renewed, a request made, its answer received, a signer retrieved again (4).
# Policy sets: created, an attribute changed, the copy deleted (3).
# Variables: created, changed, deleted (3). Applications: a library, an
# install, a second install, a reinstall, two uninstalls, the library deleted (7).
# Every replay, every check run, the password left alone under on_create, the
# store drift left alone and every refusal must add none - a node
# synchronisation on a cell that did not change is a ripple through the estate
# for nothing.
if [ "$syncs" = "64" ]; then
    echo "  ok     64 syncs for 64 effective changes, none for the replays, the"
    echo "         check runs, the untouched password, the drift or the refusals"
else
    echo "  FAIL   expected 64 syncs, state reports $syncs"
    fail=1
fi

echo
if [ "$fail" -eq 0 ]; then
    echo "ALL CHECKS PASSED"
else
    echo "CHECKS FAILED"
fi
exit "$fail"
