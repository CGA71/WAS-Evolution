# -*- coding: utf-8 -*-
"""A fake WAS cell, persisted to disk, for the CI simulation.

It implements only the AdminConfig / AdminControl / AdminTask / AdminApp surface
the handlers actually call, and it keeps its state in a JSON file inside the
pod. Persistence is the point: it is what makes idempotency observable rather
than asserted. Run the same play twice and the second run must report
changed=false, because the fake cell remembers the first.

Deliberately strict. Where the real wsadmin would tolerate something odd, this
raises, so a handler bug surfaces in CI instead of on a cell. Three rules it
enforces that WAS enforces late or not at all:

* ``createCluster`` on a cluster that exists is a handler that failed to plan.
* ``createClusterMember`` must carry ``-firstMember`` on the first member of a
  cluster and must NOT carry it on any later one. The real API is just as
  strict; getting it wrong is the easiest way to write this handler.
* two servers on one node cannot claim the same port. WAS lets you save that
  configuration and the second server then fails to start, hours later, with
  an error about an address already in use. Here it raises at creation, which
  is the whole reason ``genUniquePorts`` defaults to true for a vertical
  cluster.
"""

import json
import os

STATE_PATH = os.environ.get("WAS_SIM_STATE", "/opt/exploit/was-sim-state.json")

# Where generated ports start. Far enough from the profile port bases that a
# collision in the simulation means a bug here, not an unlucky overlap.
FIRST_GENERATED_PORT = 9080

# The endpoints a server template carries that matter to this simulation.
# Keyed as serverindex.xml names them, because that is what the handler and
# the inventory both use.
TEMPLATE_ENDPOINTS = [
    "WC_defaulthost",
    "BOOTSTRAP_ADDRESS",
    "SOAP_CONNECTOR_ADDRESS",
]

# Types held by the generic store. Listed so AdminConfig.list can refuse a type
# no fake implements, rather than answering "none" and hiding a handler bug.
GENERIC_TYPES = (
    "JAASAuthData",
    "VariableMap",
    "VariableSubstitutionEntry",
    "JDBCProvider",
    "DataSource",
    "ConnectionPool",
    "J2EEResourcePropertySet",
    "J2EEResourceProperty",
    "Library",
    "SIBus",
    "SIBusMember",
    "SIBMessagingEngine",
    "SIBQueue",
    "SIBTopicSpace",
    "SIBJMSConnectionFactory",
    "SIBJMSQueue",
    "SIBJMSTopic",
    "SIBJMSActivationSpec",
    "MQConnectionFactory",
    "MQQueue",
    "MQTopic",
    "J2CActivationSpec",
    "ApplicationServer",
    "TransactionService",
    "EJBContainer",
    "EJBCache",
    "EJBTimer",
    "JavaPersistenceAPIService",
    "JavaVirtualMachine",
    "Property",
    "DynamicCache",
    "WebContainer",
    "RASLoggingService",
    "TraceService",
    "TraceLog",
    "HighPerformanceExtensibleLogging",
    "HPELLog",
    "HPELTrace",
    "HPELTextLog",
    "PMIService",
    "StreamRedirect",
    "OutputRedirect",
    "ServiceLog",
    "JavaProcessDef",
    "Security",
    "WIMUserRegistry",
    "LDAPUserRegistry",
    "LocalOSUserRegistry",
    "CustomUserRegistry",
    "EndPoint",
    "ManagementScope",
    "KeyStore",
    "SSLConfig",
    "SecureSocketLayer",
)

# The objects every application server carries from its creation, with the
# attributes this fake knows and WAS's defaults for them. AdminConfig.attributes
# answers from this table, so a handler asking for an attribute WAS does not
# have is refused here as it would be on a cell. The JPA service is not
# created with the server: IBM's procedure creates it on first use.
#
# The names: TransactionService and EJBTimer from IBM's scripting reference;
# enableHA from cluster.xml; the two JPA datasource names as server.xml spells
# them - which the first run against a real cell confirms, since the handler
# checks every name against the real AdminConfig.attributes before writing.
SERVER_COMPONENTS = {
    "TransactionService": {
        "totalTranLifetimeTimeout": "120",
        "clientInactivityTimeout": "60",
        "maximumTransactionTimeout": "300",
        "propogatedOrBMTTranLifetimeTimeout": "300",
        "heuristicRetryLimit": "0",
        "heuristicRetryWait": "0",
        "transactionLogDirectory": "",
        "enable": "true",
    },
    "EJBContainer": {
        "passivationDirectory": "${USER_INSTALL_ROOT}/temp",
        "inactivePoolCleanupInterval": "30000",
        "defaultDatasourceJNDIName": "",
        "enableSFSBFailover": "false",
    },
    "EJBCache": {
        "cacheSize": "2053",
        "cleanupInterval": "3000",
    },
    "EJBTimer": {
        "datasourceJNDIName": "",
        "datasourceAlias": "",
        "tablePrefix": "EJBTIMER_",
        "pollInterval": "300",
        "numAlarmThreads": "1",
        "schedulerJNDIName": "",
        "numNPTimerThreads": "1",
        "uniqueTimerManagerForNP": "false",
    },
    "JavaPersistenceAPIService": {
        "defaultPersistenceProvider": "",
        "defaultJtaDataSourceJndiName": "",
        "defaultNonJtaDataSourceJndiName": "",
    },
    "ServerCluster": {
        "name": "",
        "preferLocal": "true",
        "enableHA": "false",
    },
    # Family 5 and 6: the services every server carries, as server.xml
    # spells them. The HPEL names, startupTraceSpec among them, come from
    # server.xml rather than IBM's scripting reference - the handler checks
    # them against the real AdminConfig.attributes before writing.
    "DynamicCache": {
        "enable": "true",
        "cacheSize": "2000",
        "defaultPriority": "1",
        "enableDiskOffload": "false",
        "diskOffloadLocation": "",
        "flushToDiskOnStop": "false",
    },
    "WebContainer": {
        "enableServletCaching": "false",
        "defaultVirtualHostName": "default_host",
    },
    "RASLoggingService": {
        "enable": "true",
        "messageFilterLevel": "NONE",
    },
    "ServiceLog": {
        "name": "${LOG_ROOT}/activity.log",
        "size": "2",
        "enabled": "true",
    },
    "TraceService": {
        "enable": "true",
        "startupTraceSpecification": "*=info",
        "traceOutputType": "SPECIFIED_FILE",
        "traceFormat": "BASIC",
        "memoryBufferSize": "8",
    },
    # SystemOut.log and SystemErr.log - the fileName of each is set when the
    # server is materialised, the rest is what both start with.
    "StreamRedirect": {
        "fileName": "",
        "rolloverType": "SIZE",
        "rolloverSize": "1",
        "maxNumberOfBackupFiles": "5",
        "baseHour": "24",
        "rolloverPeriod": "24",
        "formatWrites": "true",
        "messageFormatKind": "BASIC",
        "suppressWrites": "false",
        "suppressStackTrace": "false",
    },
    "OutputRedirect": {
        "stdoutFilename": "${SERVER_LOG_ROOT}/native_stdout.log",
        "stderrFilename": "${SERVER_LOG_ROOT}/native_stderr.log",
    },
    "JavaProcessDef": {
        "environment": "",
    },
    "TraceLog": {
        "fileName": "${SERVER_LOG_ROOT}/trace.log",
        "rolloverSize": "20",
        "maxNumberOfBackupFiles": "1",
    },
    "HighPerformanceExtensibleLogging": {
        "enable": "false",
        "startupTraceSpec": "*=info",
    },
    "HPELLog": {
        "dataDirectory": "${SERVER_LOG_ROOT}",
        "purgeBySizeEnabled": "true",
        "purgeMaxSize": "50",
        "purgeByTimeEnabled": "false",
        "purgeMinTime": "168",
        "outOfSpaceAction": "PurgeOld",
        "bufferingEnabled": "true",
        "fileSwitchEnabled": "false",
        "fileSwitchTime": "0",
    },
    "HPELTrace": {
        "dataDirectory": "${SERVER_LOG_ROOT}",
        "purgeBySizeEnabled": "true",
        "purgeMaxSize": "50",
        "purgeByTimeEnabled": "false",
        "purgeMinTime": "168",
        "outOfSpaceAction": "PurgeOld",
        "bufferingEnabled": "true",
        "fileSwitchEnabled": "false",
        "fileSwitchTime": "0",
        "memoryBufferSize": "4",
        "storageType": "DIRECTORY",
    },
    "HPELTextLog": {
        "enabled": "true",
        "dataDirectory": "${SERVER_LOG_ROOT}",
        "purgeBySizeEnabled": "true",
        "purgeMaxSize": "50",
        "purgeByTimeEnabled": "false",
        "purgeMinTime": "168",
        "outOfSpaceAction": "PurgeOld",
        "bufferingEnabled": "true",
        "fileSwitchEnabled": "false",
        "fileSwitchTime": "0",
        "outputFormat": "BASIC",
        "includeTrace": "false",
    },
    "PMIService": {
        "enable": "true",
        "statisticSet": "basic",
        "synchronizedUpdate": "false",
        "initialSpecLevel": "",
    },
}
# Parents, as server.xml nests them.
# Listed parents first: _materialise_server creates them in this order.
COMPONENT_PARENTS = {
    "ApplicationServer": "server",
    "JavaVirtualMachine": "server",
    "JavaProcessDef": "server",
    "OutputRedirect": "JavaProcessDef",
    "TransactionService": "ApplicationServer",
    "EJBContainer": "ApplicationServer",
    "EJBCache": "EJBContainer",
    "EJBTimer": "EJBContainer",
    "DynamicCache": "ApplicationServer",
    "WebContainer": "ApplicationServer",
    "RASLoggingService": "server",
    "ServiceLog": "RASLoggingService",
    "TraceService": "server",
    "TraceLog": "TraceService",
    "HighPerformanceExtensibleLogging": "server",
    "HPELLog": "HighPerformanceExtensibleLogging",
    "HPELTrace": "HighPerformanceExtensibleLogging",
    "HPELTextLog": "HighPerformanceExtensibleLogging",
    "PMIService": "server",
}
COMPONENT_ORDER = (
    "ApplicationServer", "JavaVirtualMachine", "JavaProcessDef", "OutputRedirect",
    "TransactionService", "EJBContainer",
    "EJBCache", "EJBTimer", "DynamicCache", "WebContainer", "RASLoggingService",
    "ServiceLog", "TraceService", "TraceLog", "HighPerformanceExtensibleLogging", "HPELLog",
    "HPELTrace", "HPELTextLog", "PMIService",
)
# What a node agent has not: the ApplicationServer component and what nests
# in it. A node agent carries the logging services and the process, no more.
APPLICATION_SERVER_TREE = (
    "ApplicationServer", "TransactionService", "EJBContainer", "EJBCache",
    "EJBTimer", "DynamicCache", "WebContainer",
)
# The two StreamRedirect objects of a server, by the Server attribute that
# holds each.
STREAM_ATTRIBUTES = {
    "outputStreamRedirect": ("out", "SystemOut"),
    "errorStreamRedirect": ("err", "SystemErr"),
}

# security.xml of a new deployment manager profile created with administrative
# security on: federated repositories active, the other three registries
# configured empty. The fake's cell is TestCell, which AdminControl.getCell
# answers.
FAKE_CELL = "TestCell"
SECURITY_DEFAULTS = {
    "Security": {
        "enabled": "true",
        "appEnabled": "false",
        "enforceJava2Security": "false",
        "dynamicallyUpdateSSLConfig": "true",
    },
    "WIMUserRegistry": {"primaryAdminId": "wasadmin", "realm": "defaultWIMFileBasedRealm"},
    "LDAPUserRegistry": {
        "primaryAdminId": "", "type": "IBM_DIRECTORY_SERVER", "baseDN": "", "bindDN": "",
        "sslEnabled": "false", "sslConfig": "", "searchTimeout": "120",
        "reuseConnection": "true", "realm": "",
    },
    "LocalOSUserRegistry": {"primaryAdminId": "", "realm": ""},
    "CustomUserRegistry": {
        "primaryAdminId": "", "realm": "",
        "customRegistryClassName": "com.ibm.websphere.security.FileRegistrySample",
    },
}
REGISTRY_TYPES = ("WIMUserRegistry", "LDAPUserRegistry", "LocalOSUserRegistry", "CustomUserRegistry")
SECURITY_TYPES = ("Security",) + REGISTRY_TYPES + ("ManagementScope", "KeyStore", "SSLConfig",
                                                   "SecureSocketLayer", "EndPoint")
# What createSSLConfig accepts; the role refuses most of these, WAS does not.
# SSL_TLSv2 is what a profile's default configuration may hold; the rest is
# IBM's createSSLConfig list, with the TLS-only pair 9.0.5.11 accepts.
SSL_PROTOCOLS = ("SSL_TLS", "SSL", "SSLv2", "SSLv3", "TLS", "TLSv1", "TLSv1.1", "TLSv1.2",
                 "TLSv1.3", "TLSv1.2,TLSv1.3", "SSL_TLSv2")
SSL_LEVELS = ("HIGH", "MEDIUM", "LOW", "CUSTOM")
SSL_DEFAULT_CONFIGS = ("CellDefaultSSLSettings", "NodeDefaultSSLSettings")

# Who signed a certificate. The cell's root signs what the profile creates;
# a corporate CA signs what an application brought in.
CHAINED_ISSUER = "CN=sim.root, OU=Root Certificate, OU=%s, O=IBM, C=US" % FAKE_CELL
CORPORATE_ISSUER = "CN=Corp Issuing CA, O=Example"
MONTH_NAMES = ("Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec")


def _certificate(alias, subject, issuer, days, numeric=False):
    """A certificate as a key store holds it here: expiring `days` from today,
    so the inventory's statuses stay what the seed meant whatever the date."""
    import datetime
    return {"alias": alias, "issuedTo": subject, "issuedBy": issuer,
            "serial": str(abs(hash((alias, subject))) % 10 ** 12),
            "not_after": (datetime.date.today() + datetime.timedelta(days=days)).isoformat(),
            "numeric": numeric}


def _validity(cert):
    """The validity line as AdminTask prints it: month names on an English JVM,
    US numeric dates on another - the handler has to read both."""
    import datetime
    end = datetime.date(*[int(p) for p in cert["not_after"].split("-")])
    start = end - datetime.timedelta(days=365)
    if cert.get("numeric"):
        shown = ["%d/%d/%02d" % (d.month, d.day, d.year % 100) for d in (start, end)]
    else:
        shown = ["%s %d, %d" % (MONTH_NAMES[d.month - 1], d.day, d.year) for d in (start, end)]
    return "Valid from %s to %s." % tuple(shown)


def _cert_text(cert):
    if not isinstance(cert, dict):
        # A signer retrieved before signers carried dates: a year from now.
        cert = _certificate(cert, "CN=%s" % cert, "CN=%s CA" % cert, 365)
    return ("[ [alias %s] [version 3] [size 2048] [serialNumber %s] [issuedTo [%s]] "
            "[issuedBy [%s]] [fingerPrint 00:11:22] [signatureAlgorithm "
            "SHA256withRSA(1.2.840.113549.1.1.11)] [validity [%s]] ]"
            % (cert["alias"], cert["serial"], cert["issuedTo"], cert["issuedBy"], _validity(cert)))


def _alias_of(cert):
    return cert["alias"] if isinstance(cert, dict) else cert

# The default policy sets the product offers for import, with the policy
# types each holds. The attribute names are the fake's own: the handler
# compares only what a declaration names.
DEFAULT_POLICY_SETS = {
    "WSHTTPS default": {
        "description": "HTTPS transport security",
        "types": {"WSHTTPS": {"enabled": "true", "outRequestSSLenabled": "true",
                              "inRequestSSLenabled": "true"}},
    },
    "WSAddressing default": {
        "description": "WS-Addressing",
        "types": {"WSAddressing": {"enabled": "true", "usingAddressing": "true"}},
    },
    "Username WSSecurity default": {
        "description": "Username token and message protection",
        "types": {"WSSecurity": {"enabled": "true"}, "WSAddressing": {"enabled": "true"}},
    },
    "WSReliableMessaging default": {
        "description": "WS-ReliableMessaging 1.1",
        "types": {"WSReliableMessaging": {"enabled": "true", "specLevel": "RM1_1"},
                  "WSAddressing": {"enabled": "true"}},
    },
}
JPA_SPEC_LEVELS = ("2.0", "2.1")

# The JMS types of both providers, which share one JNDI namespace per scope.
JMS_TYPES = (
    "SIBJMSConnectionFactory", "SIBJMSQueue", "SIBJMSTopic", "SIBJMSActivationSpec",
    "MQConnectionFactory", "MQQueue", "MQTopic", "J2CActivationSpec",
)

# The reliability levels WAS accepts on a bus destination. Anything else is a
# handler or a declaration bug, and the fake refuses it rather than store it.
SIB_RELIABILITY = (
    "BEST_EFFORT_NONPERSISTENT",
    "EXPRESS_NONPERSISTENT",
    "RELIABLE_NONPERSISTENT",
    "RELIABLE_PERSISTENT",
    "ASSURED_PERSISTENT",
)

# The JDBC provider templates this fake cell offers, as AdminConfig.listTemplates
# names them. The four provider types of roles/model/vars/jdbc_vendors.yml are
# here, plus their XA variants, so the handler's "does the cell offer this
# type" check is exercised both ways: a known type passes, and a test asks for
# one that is not listed to see the refusal name the alternatives.
JDBC_TEMPLATES = (
    "DB2 UDB for iSeries (Toolbox)",
    "DB2 UDB for iSeries (Toolbox XA)",
    "DB2 Using IBM JCC Driver",
    "DB2 Using IBM JCC Driver (XA)",
    "Oracle JDBC Driver",
    "Oracle JDBC Driver (XA)",
    "Microsoft SQL Server JDBC Driver",
    "Microsoft SQL Server JDBC Driver (XA)",
)

# Attributes a type HAS, with what the real AdminConfig shows when nobody set
# them. An attribute listed here and unset reads as its default, as on a real
# cell; an attribute not listed raises, so a handler that asks for a misspelt
# attribute fails in CI rather than reading an empty string forever.
ATTRIBUTE_DEFAULTS = {
    "TransactionService": SERVER_COMPONENTS["TransactionService"],
    "EJBContainer": SERVER_COMPONENTS["EJBContainer"],
    "EJBCache": SERVER_COMPONENTS["EJBCache"],
    "EJBTimer": SERVER_COMPONENTS["EJBTimer"],
    "JavaPersistenceAPIService": SERVER_COMPONENTS["JavaPersistenceAPIService"],
    "JavaVirtualMachine": {"systemProperties": ""},
    "DynamicCache": SERVER_COMPONENTS["DynamicCache"],
    "WebContainer": SERVER_COMPONENTS["WebContainer"],
    "RASLoggingService": SERVER_COMPONENTS["RASLoggingService"],
    "TraceService": SERVER_COMPONENTS["TraceService"],
    "TraceLog": SERVER_COMPONENTS["TraceLog"],
    "HighPerformanceExtensibleLogging": SERVER_COMPONENTS["HighPerformanceExtensibleLogging"],
    "HPELLog": SERVER_COMPONENTS["HPELLog"],
    "HPELTrace": SERVER_COMPONENTS["HPELTrace"],
    "HPELTextLog": SERVER_COMPONENTS["HPELTextLog"],
    "PMIService": SERVER_COMPONENTS["PMIService"],
    "ServiceLog": SERVER_COMPONENTS["ServiceLog"],
    "StreamRedirect": SERVER_COMPONENTS["StreamRedirect"],
    "OutputRedirect": SERVER_COMPONENTS["OutputRedirect"],
    "JavaProcessDef": SERVER_COMPONENTS["JavaProcessDef"],
    "Library": {
        "classPath": "",
        "nativePath": "",
        "description": "",
        "isolatedClassLoader": "false",
    },
    "SIBus": {"description": ""},
    "SIBusMember": {"cluster": "", "node": "", "server": ""},
    "SIBMessagingEngine": {"fileStore": "", "dataStore": ""},
    "SIBQueue": {"exceptionDestination": "", "description": ""},
    "SIBTopicSpace": {"exceptionDestination": "", "description": ""},
    "VariableSubstitutionEntry": {"description": ""},
}

# What a new connection pool holds before anything is set: WAS's defaults, so a
# test can tell "set by the role" from "left at the default".
POOL_DEFAULTS = {
    "maxConnections": "10",
    "minConnections": "1",
    "connectionTimeout": "180",
    "reapTime": "180",
    "unusedTimeout": "1800",
    "agedTimeout": "0",
}

EMPTY = {
    "clusters": {},
    # Installed applications: name -> {archive, target, libraries, jndi}, and
    # what was started or stopped where, in order.
    "applications": {},
    "app_events": [],
    "members": {},
    "indexes": {},
    "entries": {},
    "specials": {},
    "ports": {},
    # Every resource type added after the cluster and its members lives here:
    # id -> {"type", "parent", "attrs"}. One store for J2C aliases, JDBC
    # providers, datasources, buses and the rest, so a new handler needs a
    # fake of its AdminTask verbs and nothing else.
    "objects": {},
    # JPA specification level per cluster or server config id; 2.1 when unset,
    # the default of a new WAS 9 profile.
    "jpa_levels": {},
    # Policy sets imported or copied into the cell: name -> {description,
    # default, types}, and the applications each is attached to.
    "policy_sets": {},
    "policy_attachments": {},
    "next_id": 1,
    "next_port": FIRST_GENERATED_PORT,
    "saved": True,
    "syncs": 0,
}


def _load():
    if not os.path.exists(STATE_PATH):
        return dict((key, _copy(value)) for key, value in EMPTY.items())
    with open(STATE_PATH) as handle:
        state = json.load(handle)
    # A state file written before the member handler existed has no member
    # keys. Filling them in beats refusing to run on it.
    for key, value in EMPTY.items():
        state.setdefault(key, _copy(value))
    return state


def _copy(value):
    return dict(value) if isinstance(value, dict) else value


def _store(state):
    directory = os.path.dirname(STATE_PATH)
    if directory and not os.path.isdir(directory):
        os.makedirs(directory)
    tmp = STATE_PATH + ".tmp"
    with open(tmp, "w") as handle:
        json.dump(state, handle, indent=2, sort_keys=True)
    # os.replace, not os.rename: rename refuses an existing destination on
    # Windows, so the first write succeeded and every later one raised. The CI
    # runs on Linux where rename would have worked, which is exactly the kind
    # of bug that only shows up once someone runs the simulation on a laptop.
    os.replace(tmp, STATE_PATH)


def scope_id(kind, name):
    """A stable config id for a node, server or cell scope.

    Stable, because a resource stores its scope as its parent, and the fake
    cell lives across many processes - one per driver run.
    """
    return "%s:%s(cells/TestCell|scope.xml#%s_%s)" % (
        kind, name, kind, name.replace("/", "_"),
    )


def _parse_triples(raw):
    """[[name type value] [name type value]] -> [(name, type, value), ...]."""
    import re
    return [tuple(group.split(None, 2)) for group in re.findall(r"\[([^\[\]]+)\]", raw or "")]


def _parse_step(raw):
    """Parse a wsadmin step: "[-flag value -flag value]" -> dict.

    AdminTask takes its arguments either as a bracketed flat string or as a
    list of them. The member handler uses the named-step form, which is what
    the WAS documentation uses for createClusterMember, so that is what this
    parses.
    """
    inner = (raw or "").strip()
    if inner.startswith("[") and inner.endswith("]"):
        inner = inner[1:-1]
    tokens = inner.split()
    parsed = {}
    index = 0
    while index < len(tokens):
        token = tokens[index]
        if not token.startswith("-"):
            raise ValueError("expected a -flag in %r, got %r" % (raw, token))
        if index + 1 < len(tokens) and not tokens[index + 1].startswith("-"):
            parsed[token] = tokens[index + 1]
            index += 2
        else:
            parsed[token] = "true"
            index += 1
    return parsed


class FakeAdminConfig(object):
    """The configuration repository."""

    def __init__(self):
        self.state = _load()

    # -- ids ---------------------------------------------------------------

    def _next(self, kind, name):
        config_id = "%s(cells/TestCell/%s|%s.xml#%s_%d)" % (
            name, kind, kind, kind, self.state["next_id"],
        )
        self.state["next_id"] += 1
        return config_id

    # -- reads ------------------------------------------------------------

    def list(self, config_type, scope=None):
        if config_type == "ServerCluster":
            return "\n".join(sorted(self.state["clusters"].keys()))
        if config_type == "ServerIndex":
            return "\n".join(sorted(self.state["indexes"].keys()))
        if config_type in SECURITY_TYPES:
            self._materialise_security()
        if config_type in GENERIC_TYPES:
            if scope is not None:
                self._materialise_server(scope)
            ids = [
                config_id for config_id, obj in self.state["objects"].items()
                if obj["type"] == config_type
                and (scope is None or self._within(config_id, scope))
            ]
            return "\n".join(sorted(ids))
        # Only what the handlers need is implemented. An unimplemented type is
        # a bug in the simulation, not something to paper over.
        raise NotImplementedError(
            "fake AdminConfig.list does not know type %r" % config_type
        )

    def _member_server(self, scope):
        """(node, server) when a scope id is a server the cell holds as a member."""
        prefix = "Server:"
        if not str(scope).startswith(prefix) or "|scope.xml#" not in str(scope):
            return None
        node_server = str(scope)[len(prefix):].split("(", 1)[0]
        node, _, server = node_server.partition("/")
        if server == "nodeagent":
            return self._has_nodeagent(node) and (node, server) or None
        for member in self.state["members"].values():
            if member["nodeName"] == node and member["memberName"] == server:
                return node, server
        return None

    def _has_nodeagent(self, node):
        """A node of the cell carries a node agent: every node holding a
        serverindex here, which is every node a member was created on."""
        return any(index["node"] == node for index in self.state["indexes"].values())

    def _materialise_server(self, scope):
        """Give a member server the objects a real one has from its creation.

        Created lazily, on the first read, because the member handler predates
        them; the result is the same as if createClusterMember had made them.
        """
        found = self._member_server(scope)
        if found is None:
            return
        nodeagent = found[1] == "nodeagent"
        # Each missing one, so a state written before a component existed in
        # this fake gains it too.
        held = {}
        streams = set()
        for config_id, obj in self.state["objects"].items():
            if obj["type"] in COMPONENT_PARENTS and self._within(config_id, scope):
                held[obj["type"]] = config_id
            if obj["type"] == "StreamRedirect" and obj["parent"] == scope:
                streams.add(obj["attrs"].get("_role"))
        for config_type in COMPONENT_ORDER:
            if config_type in held or (nodeagent and config_type in APPLICATION_SERVER_TREE):
                continue
            parent_type = COMPONENT_PARENTS[config_type]
            parent = scope if parent_type == "server" else held[parent_type]
            attrs = {}
            if config_type == "JavaVirtualMachine":
                attrs = {"systemProperties": []}
            if config_type == "JavaProcessDef":
                attrs = {"environment": []}
            held[config_type] = self._create_object(config_type, config_type, attrs, parent)
        for role, name in sorted(STREAM_ATTRIBUTES.values()):
            if role not in streams:
                self._create_object("StreamRedirect", name, {
                    "_role": role, "fileName": "${SERVER_LOG_ROOT}/%s.log" % name}, scope)

    def _materialise_security(self):
        """security.xml as a new profile has it, and a key store pair and a
        default SSL configuration for the cell and for every node."""
        objs = self.state["objects"]
        if not [o for o in objs.values() if o["type"] == "Security"]:
            registries = {}
            for config_type in REGISTRY_TYPES:
                attrs = dict(SECURITY_DEFAULTS[config_type])
                if config_type == "LDAPUserRegistry":
                    attrs["hosts"] = []
                if config_type == "CustomUserRegistry":
                    attrs["properties"] = []
                registries[config_type] = self._create_object(config_type, config_type, attrs)
            attrs = dict(SECURITY_DEFAULTS["Security"])
            attrs["activeUserRegistry"] = registries["WIMUserRegistry"]
            self._create_object("Security", "Security", attrs)
        scopes = [("(cell):%s" % FAKE_CELL, "Cell")]
        for index in self.state["indexes"].values():
            scopes.append(("(cell):%s:(node):%s" % (FAKE_CELL, index["node"]), "Node"))
        for scope_name, prefix in scopes:
            if self._find("ManagementScope", scopeName=scope_name):
                continue
            scope = self._create_object("ManagementScope", "ManagementScope",
                                        {"scopeName": scope_name, "scopeType": prefix.lower()})
            # The certificates a profile is created with, at expiries that put
            # one of each status in front of the inventory: the cell's own
            # comfortable, the first node's within a month, the others within
            # three. A node's certificate is printed with US numeric dates,
            # the cell's with month names - both shapes WAS prints.
            node_days = 20 if prefix == "Node" and not self._find(
                "KeyStore", name="NodeDefaultKeyStore") else 75
            key = self._create_object("KeyStore", prefix + "DefaultKeyStore", {
                "name": prefix + "DefaultKeyStore", "managementScope": scope, "usage": "SSLKeys",
                "_signers": [], "_requests": [],
                "_personal": [_certificate("default", "CN=%s.sim, OU=%s" % (prefix.lower(), scope_name),
                                           CHAINED_ISSUER, 400 if prefix == "Cell" else node_days,
                                           numeric=prefix == "Node")]})
            trust = self._create_object("KeyStore", prefix + "DefaultTrustStore",
                                        {"name": prefix + "DefaultTrustStore", "usage": "SSLKeys",
                                         "managementScope": scope, "_signers": [], "_personal": [],
                                         "_requests": []})
            if prefix == "Cell":
                # The root that signs the chained certificates, and what an
                # application brought: its own key store with a certificate
                # a corporate CA signed, and the signer of a partner it calls.
                self._create_object("KeyStore", "DefaultRootStore", {
                    "name": "DefaultRootStore", "managementScope": scope, "usage": "RootKeys",
                    "_signers": [], "_requests": [],
                    "_personal": [_certificate("root", CHAINED_ISSUER, CHAINED_ISSUER, 5000)]})
                self._create_object("KeyStore", "CellLTPAKeys", {
                    "name": "CellLTPAKeys", "managementScope": scope, "usage": "KeySetKeys",
                    "_signers": [], "_personal": [], "_requests": []})
                extranet = self._create_object("KeyStore", "ExtranetKeyStore", {
                    "name": "ExtranetKeyStore", "managementScope": scope, "usage": "SSLKeys",
                    "_signers": [], "_requests": [],
                    "_personal": [_certificate("extranet-web", "CN=extranet.sim, O=Example",
                                               CORPORATE_ISSUER, 45)]})
                self.state["objects"][trust]["attrs"]["_signers"].append(
                    _certificate("partner-api", "CN=api.partner.sim, O=Partner",
                                 "CN=Partner CA, O=Partner", 10))
                config = self._ssl_config("ExtranetSSLSettings", scope, extranet, trust,
                                          "TLSv1.2", "HIGH", "false", "false")
                setting = self.state["objects"][config]["attrs"]["setting"]
                self.state["objects"][setting]["attrs"]["serverKeyAlias"] = "extranet-web"
            self._ssl_config(prefix + "DefaultSSLSettings", scope, key, trust,
                             "SSL_TLSv2", "HIGH", "false", "false")

    def _ssl_config(self, alias, scope, key, trust, protocol, level, auth, supported):
        setting = self._create_object("SecureSocketLayer", "SecureSocketLayer", {
            "sslProtocol": protocol, "securityLevel": level, "clientAuthentication": auth,
            "clientAuthenticationSupported": supported, "keyStore": key, "trustStore": trust,
            "jsseProvider": "IBMJSSE2"})
        config = self._create_object("SSLConfig", alias, {
            "alias": alias, "type": "JSSE", "managementScope": scope, "setting": setting})
        self.state["objects"][setting]["parent"] = config
        return config

    def _drop_server_objects(self, node, server):
        scope = scope_id("Server", "%s/%s" % (node, server))
        for config_id in [c for c, o in self.state["objects"].items()
                          if o["parent"] == scope
                          and (o["type"] in COMPONENT_PARENTS or o["type"] == "StreamRedirect")]:
            self.remove(config_id)
        self.state["jpa_levels"].pop(scope, None)

    def attributes(self, config_type):
        """AdminConfig.attributes: one "name type" line per attribute."""
        if config_type not in SERVER_COMPONENTS:
            raise NotImplementedError("fake AdminConfig.attributes does not know %r" % config_type)
        return "\n".join("%s String" % name for name in sorted(SERVER_COMPONENTS[config_type]))

    def _within(self, config_id, scope):
        """Whether an object sits under a scope, following parents up."""
        current = config_id
        while current:
            if current == scope:
                return True
            obj = self.state["objects"].get(current)
            current = obj["parent"] if obj else None
        return False

    def getid(self, pattern):
        """Containment path lookup, for the paths the handlers use.

        /Node:<n>/ServerIndex:/   the node's serverindex, or ""
        /ServerCluster:<c>/       the cluster, or "" when it does not exist
        /Node:<n>/  /Node:<n>/Server:<s>/  /Cell:<c>/
                                  scopes. A real cell has these objects once
                                  the node is federated; this fake answers for
                                  any name, with an id that is stable across
                                  runs so a resource's parent survives them.
        The real getid returns "" for a path that matches nothing, and the
        handlers treat that as "absent" - so does this one.
        """
        parts = [p for p in pattern.strip("/").split("/") if p]
        if len(parts) == 2 and parts[0].startswith("Node:") and parts[1] == "ServerIndex:":
            node = parts[0].split(":", 1)[1]
            for index_id, index in self.state["indexes"].items():
                if index["node"] == node:
                    return index_id
            return ""
        if len(parts) == 1 and parts[0].startswith("ServerCluster:"):
            name = parts[0].split(":", 1)[1]
            for config_id, cluster in self.state["clusters"].items():
                if cluster["name"] == name:
                    return config_id
            return ""
        if len(parts) == 1 and parts[0].split(":", 1)[0] in ("Node", "Cell"):
            kind, name = parts[0].split(":", 1)
            return scope_id(kind, name)
        if len(parts) == 2 and parts[0].startswith("Node:") and parts[1].startswith("Server:"):
            # A node agent exists on the nodes the cell knows, and only there:
            # the deployment manager's node has none, and getid says "".
            if parts[1][7:] == "nodeagent" and not self._has_nodeagent(parts[0][5:]):
                return ""
            return scope_id("Server", "%s/%s" % (parts[0][5:], parts[1][7:]))
        raise NotImplementedError(
            "fake AdminConfig.getid does not know pattern %r" % pattern
        )

    def listTemplates(self, config_type):
        if config_type != "JDBCProvider":
            raise NotImplementedError("fake listTemplates does not know %r" % config_type)
        return "\n".join(
            "%s(templates/system|jdbc-resource-provider-templates.xml#JDBCProvider_%d)"
            % (name, index) for index, name in enumerate(JDBC_TEMPLATES, 1)
        )

    def unsetAttributes(self, config_id, attributes):
        obj = self.state["objects"].get(config_id)
        if obj is None:
            raise KeyError("no such config id: %r" % config_id)
        for attribute in attributes:
            obj["attrs"][attribute] = ""
        self.state["saved"] = False
        _store(self.state)

    def create(self, config_type, parent, attributes, parent_attribute=None):
        """AdminConfig.create for generic objects.

        A J2EEResourceProperty is also appended to its property set's list,
        which is how the real repository links them.
        """
        if config_type not in GENERIC_TYPES:
            raise NotImplementedError("fake AdminConfig.create does not know %r" % config_type)
        # A parent is another object, or a scope: an existing cluster, or the
        # stable id getid hands out for a node, a server or a cell.
        is_scope = parent in self.state["clusters"] or "|scope.xml#" in str(parent)
        if parent not in self.state["objects"] and not is_scope:
            raise KeyError("no such parent: %r" % parent)
        attrs = dict((pair[0], pair[1]) for pair in attributes)
        config_id = self._create_object(config_type, attrs.get("name", config_type), attrs, parent)
        if config_type == "J2EEResourceProperty":
            self.state["objects"][parent]["attrs"].setdefault("resourceProperties", []).append(config_id)
            _store(self.state)
        if config_type == "EndPoint":
            if self.state["objects"][parent]["type"] != "LDAPUserRegistry" or parent_attribute != "hosts":
                raise ValueError("this fake creates an EndPoint in an LDAP registry's hosts only")
            self.state["objects"][parent]["attrs"].setdefault("hosts", []).append(config_id)
            _store(self.state)
        if config_type == "Property" and self.state["objects"][parent]["type"] == "CustomUserRegistry":
            if parent_attribute != "properties":
                raise ValueError("a custom registry's Property goes in its properties")
            self.state["objects"][parent]["attrs"].setdefault("properties", []).append(config_id)
            _store(self.state)
            return config_id
        if config_type == "Property":
            owner_type = self.state["objects"][parent]["type"]
            lists = {"JavaVirtualMachine": "systemProperties", "JavaProcessDef": "environment"}
            if owner_type not in lists:
                raise ValueError("this fake creates a Property under a JavaVirtualMachine, "
                                 "a JavaProcessDef or a custom registry only")
            if parent_attribute not in (None, lists[owner_type]):
                raise ValueError("a %s's Property goes in its %s, not %r"
                                 % (owner_type, lists[owner_type], parent_attribute))
            props = self.state["objects"][parent]["attrs"].setdefault(lists[owner_type], [])
            if any(self.state["objects"][p]["attrs"]["name"] == attrs.get("name") for p in props):
                raise RuntimeError("property %r already exists - the handler should have "
                                   "modified it" % attrs.get("name"))
            props.append(config_id)
            _store(self.state)
        if config_type == "JavaPersistenceAPIService":
            if self.state["objects"][parent]["type"] != "ApplicationServer":
                raise ValueError("a JavaPersistenceAPIService goes under an ApplicationServer")
            self._check_component_attrs(config_type, attrs)
        return config_id

    def showAttribute(self, config_id, attribute):
        # A server's SystemOut and SystemErr: the StreamRedirect each of its
        # two attributes holds.
        if str(config_id).startswith("Server:") and attribute in STREAM_ATTRIBUTES:
            self._materialise_server(config_id)
            role = STREAM_ATTRIBUTES[attribute][0]
            for stream_id, obj in self.state["objects"].items():
                if obj["type"] == "StreamRedirect" and obj["parent"] == config_id \
                        and obj["attrs"].get("_role") == role:
                    return stream_id
            return None
        for store, reader in (
            ("clusters", self._show_cluster),
            ("members", self._show_member),
            ("indexes", self._show_index),
            ("entries", self._show_entry),
            ("specials", self._show_special),
            ("ports", self._show_port),
        ):
            if config_id in self.state[store]:
                return reader(self.state[store][config_id], attribute, config_id)
        obj = self.state["objects"].get(config_id)
        if obj is not None:
            if attribute not in obj["attrs"]:
                defaults = ATTRIBUTE_DEFAULTS.get(obj["type"], {})
                if attribute in defaults:
                    return defaults[attribute]
                raise KeyError("no attribute %r on %r" % (attribute, config_id))
            value = obj["attrs"][attribute]
            # A list attribute is a list of config ids, rendered the way the
            # real AdminConfig renders it, so handler parsing is exercised.
            if isinstance(value, list):
                return "[%s]" % " ".join(value)
            return value if value is None else str(value)
        raise KeyError("no such config id: %r" % config_id)

    @staticmethod
    def _attribute(obj, attribute, config_id):
        if attribute not in obj:
            raise KeyError("no attribute %r on %r" % (attribute, config_id))
        return obj[attribute]

    def _show_cluster(self, cluster, attribute, config_id):
        if attribute == "members":
            # The real AdminConfig returns a bracketed, space-separated list of
            # config ids. Reproduced so the handler parsing is exercised.
            return "[%s]" % " ".join(cluster.get("member_ids", []))
        if attribute not in cluster and attribute in SERVER_COMPONENTS["ServerCluster"]:
            return SERVER_COMPONENTS["ServerCluster"][attribute]
        return self._attribute(cluster, attribute, config_id)

    def _show_member(self, member, attribute, config_id):
        value = self._attribute(member, attribute, config_id)
        # Every AdminConfig read returns a string, including a numeric one.
        # The handler is what has to int() it, so the fake must not hand back
        # an integer and hide a missing cast.
        return str(value) if attribute == "weight" else value

    def _show_index(self, index, attribute, config_id):
        if attribute == "serverEntries":
            return "[%s]" % " ".join(index.get("entry_ids", []))
        if attribute == "hostName":
            # One host per node: the fake's cell spans several machines.
            return index.get("hostName", "%s.sim" % index["node"].lower())
        return self._attribute(index, attribute, config_id)

    def _show_entry(self, entry, attribute, config_id):
        if attribute == "specialEndpoints":
            return "[%s]" % " ".join(entry.get("special_ids", []))
        return self._attribute(entry, attribute, config_id)

    def _show_special(self, special, attribute, config_id):
        return self._attribute(special, attribute, config_id)

    def _show_port(self, port, attribute, config_id):
        value = self._attribute(port, attribute, config_id)
        return str(value) if attribute == "port" else value

    # -- writes -----------------------------------------------------------

    def _check_component_attrs(self, config_type, attrs):
        known = SERVER_COMPONENTS.get(config_type)
        if known is None:
            return
        unknown = [a for a in attrs if a not in known]
        if unknown:
            raise ValueError("%s has no attribute %s" % (config_type, ", ".join(sorted(unknown))))

    def modify(self, config_id, attributes):
        obj = self.state["objects"].get(config_id)
        if obj is not None:
            self._check_component_attrs(obj["type"], [pair[0] for pair in attributes])
            for pair in attributes:
                obj["attrs"][pair[0]] = pair[1]
            self.state["saved"] = False
            _store(self.state)
            return
        for store in ("clusters", "members", "ports"):
            obj = self.state[store].get(config_id)
            if obj is None:
                continue
            if store == "clusters":
                self._check_component_attrs("ServerCluster", [pair[0] for pair in attributes])
            for pair in attributes:
                key, value = pair[0], pair[1]
                obj[key] = value
            self.state["saved"] = False
            _store(self.state)
            return
        raise KeyError("no such config id: %r" % config_id)

    def save(self):
        self.state = _load()
        self.state["saved"] = True
        _store(self.state)

    # -- the generic store ------------------------------------------------

    def _create_object(self, config_type, name, attrs, parent=None):
        config_id = self._next(config_type, name)
        self.state["objects"][config_id] = {
            "type": config_type, "parent": parent, "attrs": dict(attrs),
        }
        self.state["saved"] = False
        _store(self.state)
        return config_id

    def _find(self, config_type, **match):
        """The id of the first object of a type whose attributes match."""
        for config_id, obj in self.state["objects"].items():
            if obj["type"] != config_type:
                continue
            if all(obj["attrs"].get(k) == v for k, v in match.items()):
                return config_id
        return None

    def remove(self, config_id):
        """AdminConfig.remove, for generic objects. Children go with it."""
        if config_id not in self.state["objects"]:
            raise KeyError("no such config id: %r" % config_id)
        children = [c for c, o in self.state["objects"].items() if o["parent"] == config_id]
        for child in children:
            self.remove(child)
        del self.state["objects"][config_id]
        # Out of any list that held it, as the repository unlinks it.
        for obj in self.state["objects"].values():
            for value in obj["attrs"].values():
                if isinstance(value, list) and config_id in value:
                    value.remove(config_id)
        self.state["saved"] = False
        _store(self.state)

    # -- used by AdminTask ------------------------------------------------

    def _create_cluster(self, name, prefer_local):
        config_id = "%s(cells/TestCell/clusters/%s|cluster.xml#ServerCluster_%d)" % (
            name, name, self.state["next_id"],
        )
        self.state["next_id"] += 1
        self.state["clusters"][config_id] = {
            "name": name,
            "preferLocal": str(prefer_local).lower(),
            "member_ids": [],
        }
        self.state["saved"] = False
        _store(self.state)
        return config_id

    def _delete_cluster(self, name):
        for config_id, cluster in list(self.state["clusters"].items()):
            if cluster["name"] == name:
                for member_id in cluster.get("member_ids", []):
                    member = self.state["members"].pop(member_id, None)
                    if member:
                        self._drop_server_entry(member["nodeName"], member["memberName"])
                        self._drop_server_objects(member["nodeName"], member["memberName"])
                self.state["jpa_levels"].pop(config_id, None)
                del self.state["clusters"][config_id]
                self.state["saved"] = False
                _store(self.state)
                return
        raise KeyError("no cluster named %r to delete" % name)

    def _cluster_by_name(self, name):
        for config_id, cluster in self.state["clusters"].items():
            if cluster["name"] == name:
                return config_id, cluster
        raise KeyError("no cluster named %r" % name)

    # -- the node's serverindex ------------------------------------------

    def _index_for(self, node):
        for index_id, index in self.state["indexes"].items():
            if index["node"] == node:
                return index_id
        index_id = self._next("serverindex", node)
        self.state["indexes"][index_id] = {"node": node, "entry_ids": []}
        return index_id

    def _ports_in_use(self, node):
        used = {}
        index = self.state["indexes"].get(self._index_for(node), {})
        for entry_id in index.get("entry_ids", []):
            entry = self.state["entries"][entry_id]
            for special_id in entry.get("special_ids", []):
                special = self.state["specials"][special_id]
                port = self.state["ports"][special["endPoint"]]
                used[int(port["port"])] = (entry["serverName"], special["endPointName"])
        return used

    def _add_server_entry(self, node, server, gen_unique_ports):
        """Create the serverindex entry for a new server, with its endpoints."""
        index_id = self._index_for(node)
        used = self._ports_in_use(node)

        if gen_unique_ports:
            base = self.state["next_port"]
            while any((base + offset) in used for offset in range(len(TEMPLATE_ENDPOINTS))):
                base += 10
            self.state["next_port"] = base + 10
        else:
            # Copying the template's ports is exactly what WAS does when
            # genUniquePorts is false, and on a second member of the same node
            # that is a collision.
            base = FIRST_GENERATED_PORT

        entry_id = self._next("serverentry", server)
        special_ids = []
        for offset, endpoint_name in enumerate(TEMPLATE_ENDPOINTS):
            port = base + offset
            if port in used:
                other_server, other_endpoint = used[port]
                raise RuntimeError(
                    "server %s on node %s claims port %d, which %s already "
                    "uses for %s. Two JVMs on one node cannot share a port: "
                    "WAS saves this configuration and the second server then "
                    "fails to start with an address-already-in-use error. "
                    "This is what genUniquePorts=true prevents."
                    % (server, node, port, other_server, other_endpoint)
                )
            port_id = self._next("endpoint", "%s_%s" % (server, endpoint_name))
            self.state["ports"][port_id] = {"host": "*", "port": port}
            special_id = self._next("specialendpoint", endpoint_name)
            self.state["specials"][special_id] = {
                "endPointName": endpoint_name,
                "endPoint": port_id,
            }
            special_ids.append(special_id)

        self.state["entries"][entry_id] = {
            "serverName": server,
            "nodeName": node,
            "special_ids": special_ids,
        }
        self.state["indexes"][index_id]["entry_ids"].append(entry_id)
        return entry_id

    def _drop_server_entry(self, node, server):
        index_id = self._index_for(node)
        index = self.state["indexes"][index_id]
        for entry_id in list(index["entry_ids"]):
            entry = self.state["entries"][entry_id]
            if entry["serverName"] != server:
                continue
            for special_id in entry["special_ids"]:
                special = self.state["specials"].pop(special_id)
                self.state["ports"].pop(special["endPoint"], None)
            del self.state["entries"][entry_id]
            index["entry_ids"].remove(entry_id)

    def _set_port(self, node, server, endpoint_name, port):
        index = self.state["indexes"][self._index_for(node)]
        for entry_id in index["entry_ids"]:
            entry = self.state["entries"][entry_id]
            if entry["serverName"] != server:
                continue
            for special_id in entry["special_ids"]:
                special = self.state["specials"][special_id]
                if special["endPointName"] != endpoint_name:
                    continue
                for other, (other_server, _) in self._ports_in_use(node).items():
                    if other == int(port) and other_server != server:
                        raise RuntimeError(
                            "port %s on node %s is already used by %s"
                            % (port, node, other_server)
                        )
                self.state["ports"][special["endPoint"]]["port"] = int(port)
                self.state["saved"] = False
                _store(self.state)
                return
        raise KeyError(
            "no endpoint %r on server %r of node %r" % (endpoint_name, server, node)
        )

    def _create_member(self, cluster_name, config, first_member):
        cluster_id, cluster = self._cluster_by_name(cluster_name)
        node = config["-memberNode"]
        name = config["-memberName"]

        for member_id in cluster["member_ids"]:
            member = self.state["members"][member_id]
            if member["memberName"] == name and member["nodeName"] == node:
                raise RuntimeError(
                    "member %r already exists on node %r - the handler should "
                    "have planned no change" % (name, node)
                )

        # The API rule, enforced: -firstMember exactly once per cluster.
        if cluster["member_ids"] and first_member is not None:
            raise RuntimeError(
                "-firstMember was passed for %r, but cluster %r already has "
                "%d member(s). The real createClusterMember rejects this: the "
                "template is fixed by the first member and every later one is "
                "copied from it." % (name, cluster_name, len(cluster["member_ids"]))
            )
        if not cluster["member_ids"] and first_member is None:
            raise RuntimeError(
                "-firstMember is required when creating the first member of "
                "cluster %r: that call is what fixes the server template."
                % cluster_name
            )

        gen_unique = str(config.get("-genUniquePorts", "true")).lower() == "true"
        self._add_server_entry(node, name, gen_unique)

        member_id = self._next("clustermember", name)
        self.state["members"][member_id] = {
            "memberName": name,
            "nodeName": node,
            "weight": int(config.get("-memberWeight", 2)),
            "cluster": cluster_name,
        }
        cluster["member_ids"].append(member_id)
        self.state["saved"] = False
        _store(self.state)
        return member_id

    def _delete_member(self, cluster_name, node, name):
        cluster_id, cluster = self._cluster_by_name(cluster_name)
        for member_id in list(cluster["member_ids"]):
            member = self.state["members"][member_id]
            if member["memberName"] == name and member["nodeName"] == node:
                del self.state["members"][member_id]
                cluster["member_ids"].remove(member_id)
                self._drop_server_entry(node, name)
                self._drop_server_objects(node, name)
                self.state["saved"] = False
                _store(self.state)
                return
        raise KeyError(
            "no member %r on node %r of cluster %r" % (name, node, cluster_name)
        )


class FakeAdminTask(object):

    # A missing argument is a handler bug, so _named raises by default. An
    # argument that is genuinely optional - -firstMember - asks for None
    # explicitly, which keeps "optional" visible at the call site.
    REQUIRED = object()

    def __init__(self, config):
        self.config = config

    def listNodes(self, *args):
        """The node names of the cell, one per line: every node holding a
        serverindex, and the deployment manager's, which has no node agent."""
        nodes = set(index["node"] for index in self.config.state["indexes"].values())
        return "\n".join(sorted(nodes) + ["STUBCellManager01"])

    @classmethod
    def _named(cls, args, flag, default=REQUIRED):
        """Pull a value out of the wsadmin-style flat argument list."""
        for index, item in enumerate(args):
            if item == flag:
                return args[index + 1]
        if default is cls.REQUIRED:
            raise ValueError("expected %s in %r" % (flag, args))
        return default

    def createCluster(self, args):
        # -clusterConfig "[[<name> <preferLocal> false]]"
        raw = self._named(args, "-clusterConfig")
        inner = raw.strip().strip("[]").strip()
        parts = inner.split()
        if len(parts) < 2:
            raise ValueError("malformed -clusterConfig: %r" % raw)
        name, prefer_local = parts[0], parts[1]
        for cluster in self.config.state["clusters"].values():
            if cluster["name"] == name:
                raise RuntimeError(
                    "cluster %r already exists - the handler should have "
                    "planned no change" % name
                )
        return self.config._create_cluster(name, prefer_local)

    def deleteCluster(self, args):
        return self.config._delete_cluster(self._named(args, "-clusterName"))

    def createClusterMember(self, args):
        cluster_name = self._named(args, "-clusterName")
        config = _parse_step(self._named(args, "-memberConfig"))
        for required in ("-memberNode", "-memberName"):
            if required not in config:
                raise ValueError(
                    "expected %s inside -memberConfig %r" % (required, member_config)
                )

        raw_first = self._named(args, "-firstMember", None)
        first_member = _parse_step(raw_first) if raw_first is not None else None
        if first_member is not None and "-templateName" not in first_member \
                and "-templateServerName" not in first_member:
            raise ValueError(
                "-firstMember must name a template, either -templateName or "
                "-templateServerNode plus -templateServerName: %r" % raw_first
            )

        return self.config._create_member(cluster_name, config, first_member)

    def deleteClusterMember(self, args):
        return self.config._delete_member(
            self._named(args, "-clusterName"),
            self._named(args, "-memberNode"),
            self._named(args, "-memberName"),
        )

    # -- J2C authentication aliases ---------------------------------------
    #
    # The password is kept, so a test can assert it was or was not written.
    # The handler must never READ it back: the real AdminConfig returns it
    # encoded, so a handler that compared it would work here and nowhere else.
    # showAttribute on "password" therefore raises, as a guard.

    def createAuthDataEntry(self, args):
        alias = self._named(args, "-alias")
        if self.config._find("JAASAuthData", alias=alias):
            raise RuntimeError(
                "alias %r already exists - the handler should have planned "
                "an update, not a creation" % alias
            )
        return self.config._create_object("JAASAuthData", alias, {
            "alias": alias,
            "userId": self._named(args, "-user"),
            "_password": self._named(args, "-password"),
            "description": self._named(args, "-description", ""),
            "_password_writes": 1,
        })

    def modifyAuthDataEntry(self, args):
        alias = self._named(args, "-alias")
        config_id = self.config._find("JAASAuthData", alias=alias)
        if config_id is None:
            raise KeyError("no alias %r to modify" % alias)
        attrs = self.config.state["objects"][config_id]["attrs"]
        user = self._named(args, "-user", None)
        if user is not None:
            attrs["userId"] = user
        description = self._named(args, "-description", None)
        if description is not None:
            attrs["description"] = description
        password = self._named(args, "-password", None)
        if password is not None:
            attrs["_password"] = password
            attrs["_password_writes"] = attrs.get("_password_writes", 0) + 1
        self.config.state["saved"] = False
        _store(self.config.state)

    def deleteAuthDataEntry(self, args):
        alias = self._named(args, "-alias")
        config_id = self.config._find("JAASAuthData", alias=alias)
        if config_id is None:
            raise KeyError("no alias %r to delete" % alias)
        self.config.remove(config_id)

    # -- JDBC providers and datasources -------------------------------------

    def _scope_parent(self, raw):
        """-scope Cluster=X | Node=X | Node=X,Server=Y | Cell=X -> parent id."""
        fields = dict(part.split("=", 1) for part in raw.split(","))
        if "Cluster" in fields:
            found = self.config.getid("/ServerCluster:%s/" % fields["Cluster"])
            if not found:
                raise RuntimeError("no cluster %r for -scope %r" % (fields["Cluster"], raw))
            return found
        if "Server" in fields:
            return scope_id("Server", "%s/%s" % (fields["Node"], fields["Server"]))
        if "Node" in fields:
            return scope_id("Node", fields["Node"])
        if "Cell" in fields:
            return scope_id("Cell", fields["Cell"])
        raise ValueError("unreadable -scope %r" % raw)

    def createJDBCProvider(self, args):
        parent = self._scope_parent(self._named(args, "-scope"))
        provider_type = self._named(args, "-providerType")
        # WAS refuses a provider type it has no template for. The handler is
        # supposed to have checked first; if it did not, this is where CI says so.
        if provider_type not in JDBC_TEMPLATES:
            raise RuntimeError(
                "no JDBC provider template %r - the handler should have "
                "refused before creating" % provider_type
            )
        name = self._named(args, "-name")
        for config_id in self.config.list("JDBCProvider", parent).splitlines():
            if self.config.showAttribute(config_id, "name") == name:
                raise RuntimeError(
                    "JDBC provider %r already exists in that scope - the "
                    "handler should have planned an update" % name
                )
        return self.config._create_object("JDBCProvider", name, {
            "name": name,
            "providerType": provider_type,
            "databaseType": self._named(args, "-databaseType"),
            "implementationType": self._named(args, "-implementationType"),
            "classpath": self._named(args, "-classpath", ""),
            "nativepath": self._named(args, "-nativePath", ""),
            "description": self._named(args, "-description", ""),
        }, parent)

    def createDatasource(self, provider_id, args):
        provider = self.config.state["objects"].get(provider_id)
        if provider is None or provider["type"] != "JDBCProvider":
            raise KeyError("no JDBC provider %r" % provider_id)
        name = self._named(args, "-name")
        for config_id in self.config.list("DataSource", provider["parent"]).splitlines():
            if self.config.showAttribute(config_id, "name") == name:
                raise RuntimeError(
                    "datasource %r already exists in that scope - the handler "
                    "should have planned an update" % name
                )
        alias = self._named(args, "-componentManagedAuthenticationAlias", "")
        # Stricter than WAS, on purpose: WAS accepts an alias that does not
        # exist and the datasource fails at its first connection. The handler
        # is meant to refuse it first, so reaching this point is its bug.
        if alias and not self.config._find("JAASAuthData", alias=alias):
            raise RuntimeError(
                "J2C alias %r does not exist - the handler should have "
                "refused the datasource before creating it" % alias
            )
        ds_id = self.config._create_object("DataSource", name, {
            "name": name,
            "jndiName": self._named(args, "-jndiName"),
            "datasourceHelperClassname": self._named(args, "-dataStoreHelperClassName"),
            "authDataAlias": alias,
            "statementCacheSize": "10",
            "provider": provider_id,
        }, provider_id)
        pool_id = self.config._create_object("ConnectionPool", name + "Pool", POOL_DEFAULTS, ds_id)
        set_id = self.config._create_object(
            "J2EEResourcePropertySet", name + "Props", {"resourceProperties": []}, ds_id,
        )
        self.config.state["objects"][ds_id]["attrs"]["connectionPool"] = pool_id
        self.config.state["objects"][ds_id]["attrs"]["propertySet"] = set_id
        _store(self.config.state)
        for prop_name, prop_type, prop_value in _parse_triples(
                self._named(args, "-configureResourceProperties", "")):
            self.config.create("J2EEResourceProperty", set_id, [
                ["name", prop_name], ["type", prop_type], ["value", prop_value],
            ])
        return ds_id

    # -- service integration bus ------------------------------------------

    def _bus(self, name):
        bus_id = self.config._find("SIBus", name=name)
        if bus_id is None:
            raise KeyError("no bus %r" % name)
        return bus_id

    def _children(self, parent, config_type):
        return [i for i, o in self.config.state["objects"].items()
                if o["parent"] == parent and o["type"] == config_type]

    def createSIBus(self, args):
        name = self._named(args, "-bus")
        if self.config._find("SIBus", name=name):
            raise RuntimeError("bus %r already exists - the handler should have planned an update" % name)
        return self.config._create_object("SIBus", name, {
            "name": name,
            "description": self._named(args, "-description", ""),
            "busSecurity": self._named(args, "-busSecurity", "false"),
        })

    def modifySIBus(self, args):
        bus_id = self._bus(self._named(args, "-bus"))
        description = self._named(args, "-description", None)
        if description is not None:
            self.config.state["objects"][bus_id]["attrs"]["description"] = description
        _store(self.config.state)

    def deleteSIBus(self, args):
        self.config.remove(self._bus(self._named(args, "-bus")))

    def _member_match(self, member_id, cluster, node, server):
        attrs = self.config.state["objects"][member_id]["attrs"]
        if cluster:
            return attrs.get("cluster") == cluster
        return attrs.get("node") == node and attrs.get("server") == server

    def addSIBusMember(self, args):
        bus_id = self._bus(self._named(args, "-bus"))
        cluster = self._named(args, "-cluster", None)
        node = self._named(args, "-node", None)
        server = self._named(args, "-server", None)
        if cluster:
            if not self.config.getid("/ServerCluster:%s/" % cluster):
                raise RuntimeError("no cluster %r to add to the bus" % cluster)
        elif not (node and server):
            raise ValueError("a bus member is a -cluster, or a -node and a -server")
        file_store = "-fileStore" in args
        data_store = "-dataStore" in args
        # Exactly one store. WAS picks a default when neither is given, and the
        # handler is supposed to say which it means.
        if file_store == data_store:
            raise RuntimeError("a bus member needs exactly one of -fileStore and -dataStore")
        if "-policyName" in args and not cluster:
            raise RuntimeError("-policyName applies to a cluster bus member, not a server")
        for member_id in self._children(bus_id, "SIBusMember"):
            if self._member_match(member_id, cluster, node, server):
                raise RuntimeError("that bus member already exists - the handler should have planned no change")
        attrs = {"cluster": cluster or "", "node": node or "", "server": server or ""}
        member_id = self.config._create_object("SIBusMember", cluster or server, attrs, bus_id)
        engine = dict(attrs)
        engine["fileStore"] = file_store and "store" or ""
        engine["dataStore"] = data_store and "store" or ""
        self.config._create_object("SIBMessagingEngine", (cluster or server) + "-ME", engine, member_id)
        return member_id

    def listSIBusMembers(self, args):
        bus_id = self._bus(self._named(args, "-bus"))
        return "\n".join(sorted(self._children(bus_id, "SIBusMember")))

    def listSIBEngines(self, args):
        bus_id = self._bus(self._named(args, "-bus"))
        cluster = self._named(args, "-cluster", None)
        node = self._named(args, "-node", None)
        server = self._named(args, "-server", None)
        engines = []
        for member_id in self._children(bus_id, "SIBusMember"):
            if self._member_match(member_id, cluster, node, server):
                engines += self._children(member_id, "SIBMessagingEngine")
        return "\n".join(sorted(engines))

    def _destination(self, bus_id, name):
        for config_type in ("SIBQueue", "SIBTopicSpace"):
            for dest_id in self._children(bus_id, config_type):
                if self.config.state["objects"][dest_id]["attrs"]["identifier"] == name:
                    return dest_id
        return None

    def _destination_attrs(self, args, attrs):
        reliability = self._named(args, "-reliability", None)
        if reliability is not None:
            if reliability not in SIB_RELIABILITY:
                raise ValueError("reliability %r is not a WAS level" % reliability)
            attrs["reliability"] = reliability
        for flag, key in (("-maxFailedDeliveries", "maxFailedDeliveries"),
                          ("-exceptionDestination", "exceptionDestination"),
                          ("-description", "description")):
            value = self._named(args, flag, None)
            if value is not None:
                attrs[key] = value
        return attrs

    def createSIBDestination(self, args):
        bus_id = self._bus(self._named(args, "-bus"))
        name = self._named(args, "-name")
        kind = self._named(args, "-type")
        if kind not in ("Queue", "TopicSpace"):
            raise NotImplementedError("fake createSIBDestination does not know -type %r" % kind)
        if self._destination(bus_id, name):
            raise RuntimeError("destination %r already exists - the handler should have planned an update" % name)
        if kind == "Queue":
            cluster = self._named(args, "-cluster", None)
            node = self._named(args, "-node", None)
            server = self._named(args, "-server", None)
            # A queue point lives on a bus member. WAS refuses a queue
            # localised anywhere else.
            if not any(self._member_match(m, cluster, node, server)
                       for m in self._children(bus_id, "SIBusMember")):
                raise RuntimeError("queue %r is localised on something that is not a member of the bus" % name)
        attrs = self._destination_attrs(args, {
            "identifier": name, "reliability": "ASSURED_PERSISTENT", "maxFailedDeliveries": "5",
        })
        config_type = kind == "Queue" and "SIBQueue" or "SIBTopicSpace"
        return self.config._create_object(config_type, name, attrs, bus_id)

    def modifySIBDestination(self, args):
        bus_id = self._bus(self._named(args, "-bus"))
        dest_id = self._destination(bus_id, self._named(args, "-name"))
        if dest_id is None:
            raise KeyError("no destination %r to modify" % self._named(args, "-name"))
        self._destination_attrs(args, self.config.state["objects"][dest_id]["attrs"])
        self.config.state["saved"] = False
        _store(self.config.state)

    def listSIBDestinations(self, args):
        bus_id = self._bus(self._named(args, "-bus"))
        kind = self._named(args, "-type", None)
        types = {"Queue": ["SIBQueue"], "TopicSpace": ["SIBTopicSpace"]}.get(kind, ["SIBQueue", "SIBTopicSpace"])
        ids = []
        for config_type in types:
            ids += self._children(bus_id, config_type)
        return "\n".join(sorted(ids))

    # -- JMS on the default messaging provider ----------------------------
    #
    # One mechanism for the four kinds. Attributes are stored under their WAS
    # keys and shown the way the real show* verbs flatten a JMS resource:
    # "{name=X, jndiName=jms/x, busName=B}".

    _JMS_ENUMS = {
        "type": ("queue", "topic"),
        "deliveryMode": ("Application", "NonPersistent", "Persistent"),
        "destinationType": ("javax.jms.Queue", "javax.jms.Topic"),
    }

    # The values the WMQAdminCommands accept - case-sensitive, as in WAS.
    _WMQ_ENUMS = {
        "type": ("CF", "QCF", "TCF"),
        "wmqTransportType": ("BINDINGS", "BINDINGS_THEN_CLIENT", "CLIENT"),
        "persistence": ("APP", "QDEF", "PERS", "NON", "HIGH"),
        "destinationType": ("javax.jms.Queue", "javax.jms.Topic"),
    }
    _WMQ_REQUIRED = {
        "MQConnectionFactory": ("name", "jndiName"),
        "MQQueue": ("name", "jndiName", "queueName"),
        "MQTopic": ("name", "jndiName", "topicName"),
        "J2CActivationSpec": ("name", "jndiName", "destinationJndiName", "destinationType"),
    }

    def _jms_scope_ids(self, scope_id):
        return [i for i, o in self.config.state["objects"].items()
                if o["parent"] == scope_id and o["type"] in JMS_TYPES]

    def _jms_create(self, config_type, scope_id, args):
        attrs = {}
        index = 0
        while index < len(args):
            flag = args[index]
            if not flag.startswith("-") or index + 1 >= len(args):
                raise ValueError("unreadable JMS arguments %r" % (args,))
            attrs[flag[1:]] = args[index + 1]
            index += 2
        wmq = not config_type.startswith("SIBJMS")
        for key, allowed in (wmq and self._WMQ_ENUMS or self._JMS_ENUMS).items():
            if key in attrs and attrs[key] not in allowed:
                raise ValueError("%s %r is not one of %s" % (key, attrs[key], ", ".join(allowed)))
        if wmq:
            for key in self._WMQ_REQUIRED[config_type]:
                if not attrs.get(key):
                    raise ValueError("%s needs -%s" % (config_type, key))
            if attrs.get("busName"):
                raise ValueError("an IBM MQ resource takes no -busName")
            # A CLIENT connection with nowhere to go: WAS saves it, the first
            # connection fails. The handler refuses it first.
            if (attrs.get("wmqTransportType") == "CLIENT" and not attrs.get("qmgrHostname")
                    and not attrs.get("connectionNameList")):
                raise RuntimeError("%s %r is CLIENT with no host - the handler should have "
                                   "refused it" % (config_type, attrs["name"]))
            # WAS fills the connection attributes nobody set, and shows them.
            # A handler comparing them against an undeclared field would
            # report a change on every replay; this is what proves it does not.
            if config_type in ("MQConnectionFactory", "J2CActivationSpec"):
                attrs.setdefault("qmgrHostname", "localhost")
                attrs.setdefault("qmgrPortNumber", "1414")
                attrs.setdefault("qmgrSvrconnChannel", "SYSTEM.DEF.SVRCONN")
                attrs.setdefault("wmqTransportType", "BINDINGS_THEN_CLIENT")
        for other in self._jms_scope_ids(scope_id):
            o = self.config.state["objects"][other]["attrs"]
            if self.config.state["objects"][other]["type"] == config_type and o["name"] == attrs["name"]:
                raise RuntimeError("%s %r already exists in that scope - the handler should "
                                   "have planned an update" % (config_type, attrs["name"]))
            if o.get("jndiName") == attrs.get("jndiName"):
                raise RuntimeError("JNDI name %r is already bound to %r - the handler should "
                                   "have refused it" % (attrs.get("jndiName"), o["name"]))
        # A SIB JMS queue on a bus destination that is not a queue is a
        # mistake WAS saves and the application meets at its first send.
        if config_type == "SIBJMSQueue" and attrs.get("busName"):
            bus_id = self._bus(attrs["busName"])
            dest = self._destination(bus_id, attrs.get("queueName"))
            if dest is None or self.config.state["objects"][dest]["type"] != "SIBQueue":
                raise RuntimeError("JMS queue %r points at %r, not a queue of bus %r - the handler "
                                   "should have refused it" % (attrs["name"], attrs.get("queueName"), attrs["busName"]))
        return self.config._create_object(config_type, attrs["name"], attrs, scope_id)

    def _jms_list(self, config_type, scope_id):
        return "\n".join(sorted(
            i for i in self._jms_scope_ids(scope_id)
            if self.config.state["objects"][i]["type"] == config_type
        ))

    def _jms_show(self, config_id):
        attrs = self.config.state["objects"][config_id]["attrs"]
        keys = ["name"] + sorted(k for k in attrs if k != "name")
        return "{%s}" % ", ".join("%s=%s" % (k, attrs[k]) for k in keys)

    def _jms_modify(self, config_id, args):
        attrs = self.config.state["objects"][config_id]["attrs"]
        for index in range(0, len(args), 2):
            attrs[args[index][1:]] = args[index + 1]
        self.config.state["saved"] = False
        _store(self.config.state)

    def createSIBJMSConnectionFactory(self, scope_id, args):
        return self._jms_create("SIBJMSConnectionFactory", scope_id, args)

    def listSIBJMSConnectionFactories(self, scope_id):
        return self._jms_list("SIBJMSConnectionFactory", scope_id)

    def showSIBJMSConnectionFactory(self, config_id):
        return self._jms_show(config_id)

    def modifySIBJMSConnectionFactory(self, config_id, args):
        return self._jms_modify(config_id, args)

    def deleteSIBJMSConnectionFactory(self, config_id):
        self.config.remove(config_id)

    def createSIBJMSQueue(self, scope_id, args):
        return self._jms_create("SIBJMSQueue", scope_id, args)

    def listSIBJMSQueues(self, scope_id):
        return self._jms_list("SIBJMSQueue", scope_id)

    def showSIBJMSQueue(self, config_id):
        return self._jms_show(config_id)

    def modifySIBJMSQueue(self, config_id, args):
        return self._jms_modify(config_id, args)

    def deleteSIBJMSQueue(self, config_id):
        self.config.remove(config_id)

    def createSIBJMSTopic(self, scope_id, args):
        return self._jms_create("SIBJMSTopic", scope_id, args)

    def listSIBJMSTopics(self, scope_id):
        return self._jms_list("SIBJMSTopic", scope_id)

    def showSIBJMSTopic(self, config_id):
        return self._jms_show(config_id)

    def modifySIBJMSTopic(self, config_id, args):
        return self._jms_modify(config_id, args)

    def deleteSIBJMSTopic(self, config_id):
        self.config.remove(config_id)

    def createSIBJMSActivationSpec(self, scope_id, args):
        return self._jms_create("SIBJMSActivationSpec", scope_id, args)

    def listSIBJMSActivationSpecs(self, scope_id):
        return self._jms_list("SIBJMSActivationSpec", scope_id)

    def showSIBJMSActivationSpec(self, config_id):
        return self._jms_show(config_id)

    def modifySIBJMSActivationSpec(self, config_id, args):
        return self._jms_modify(config_id, args)

    def deleteSIBJMSActivationSpec(self, config_id):
        self.config.remove(config_id)

    # -- JMS on IBM MQ ------------------------------------------------------
    #
    # The WMQAdminCommands group. The same store, the same show format.

    def createWMQConnectionFactory(self, scope_id, args):
        return self._jms_create("MQConnectionFactory", scope_id, args)

    def listWMQConnectionFactories(self, scope_id):
        return self._jms_list("MQConnectionFactory", scope_id)

    def showWMQConnectionFactory(self, config_id):
        return self._jms_show(config_id)

    def modifyWMQConnectionFactory(self, config_id, args):
        return self._jms_modify(config_id, args)

    def deleteWMQConnectionFactory(self, config_id):
        self.config.remove(config_id)

    def createWMQQueue(self, scope_id, args):
        return self._jms_create("MQQueue", scope_id, args)

    def listWMQQueues(self, scope_id):
        return self._jms_list("MQQueue", scope_id)

    def showWMQQueue(self, config_id):
        return self._jms_show(config_id)

    def modifyWMQQueue(self, config_id, args):
        return self._jms_modify(config_id, args)

    def deleteWMQQueue(self, config_id):
        self.config.remove(config_id)

    def createWMQTopic(self, scope_id, args):
        return self._jms_create("MQTopic", scope_id, args)

    def listWMQTopics(self, scope_id):
        return self._jms_list("MQTopic", scope_id)

    def showWMQTopic(self, config_id):
        return self._jms_show(config_id)

    def modifyWMQTopic(self, config_id, args):
        return self._jms_modify(config_id, args)

    def deleteWMQTopic(self, config_id):
        self.config.remove(config_id)

    def createWMQActivationSpec(self, scope_id, args):
        return self._jms_create("J2CActivationSpec", scope_id, args)

    def listWMQActivationSpecs(self, scope_id):
        return self._jms_list("J2CActivationSpec", scope_id)

    def showWMQActivationSpec(self, config_id):
        return self._jms_show(config_id)

    def modifyWMQActivationSpec(self, config_id, args):
        return self._jms_modify(config_id, args)

    def deleteWMQActivationSpec(self, config_id):
        self.config.remove(config_id)

    # -- JPA specification level -----------------------------------------

    def _jpa_target(self, target):
        if target in self.config.state["clusters"] or "|scope.xml#" in str(target):
            return target
        raise ValueError("showJPASpecLevel/modifyJPASpecLevel take a cluster or a server, got %r" % (target,))

    def showJPASpecLevel(self, target):
        return self.config.state["jpa_levels"].get(self._jpa_target(target), "2.1")

    def modifyJPASpecLevel(self, target, args):
        level = self._named(args, "-specLevel")
        if level not in JPA_SPEC_LEVELS:
            raise ValueError("specLevel %r is not one of %s" % (level, ", ".join(JPA_SPEC_LEVELS)))
        self.config.state["jpa_levels"][self._jpa_target(target)] = level
        self.config.state["saved"] = False
        _store(self.config.state)
        return "CWWJP8813I: The JPA specification level is changed to %s." % level

    # -- security: the four registries and the active one ------------------

    def _registry(self, config_type):
        self.config._materialise_security()
        return self.config._find(config_type)

    def _configure_registry(self, config_type, args, mapping):
        registry = self._registry(config_type)
        attrs = self.config.state["objects"][registry]["attrs"]
        for flag, attribute in mapping:
            value = self._named(args, flag, None)
            if value is not None:
                attrs[attribute] = value
        if self._named(args, "-verifyRegistry", "false") == "true" and not attrs["primaryAdminId"]:
            raise RuntimeError("CWSIA0001E: the primary administrative user is not in the registry")
        self.config.state["saved"] = False
        _store(self.config.state)
        return registry

    def configureAdminWIMUserRegistry(self, args):
        self._configure_registry("WIMUserRegistry", args,
                                 (("-realmName", "realm"), ("-primaryAdminId", "primaryAdminId")))
        return "true"

    def configureAdminLocalOSUserRegistry(self, args):
        self._configure_registry("LocalOSUserRegistry", args, (("-primaryAdminId", "primaryAdminId"),))
        return "true"

    def configureAdminCustomUserRegistry(self, args):
        self._configure_registry("CustomUserRegistry", args, (
            ("-customRegClass", "customRegistryClassName"), ("-primaryAdminId", "primaryAdminId")))
        return "true"

    def configureAdminLDAPUserRegistry(self, args):
        registry = self._configure_registry("LDAPUserRegistry", args, (
            ("-primaryAdminId", "primaryAdminId"), ("-ldapServerType", "type"),
            ("-baseDN", "baseDN"), ("-bindDN", "bindDN"), ("-sslEnabled", "sslEnabled"),
            ("-sslConfig", "sslConfig"), ("-searchTimeout", "searchTimeout"),
            ("-reuseConnection", "reuseConnection")))
        attrs = self.config.state["objects"][registry]["attrs"]
        password = self._named(args, "-bindPassword", None)
        if password is not None:
            # Kept where only the tests look, as a J2C alias password is, and
            # counted, so "written once" can be asserted.
            attrs["_bind_password"] = password
            attrs["_password_writes"] = attrs.get("_password_writes", 0) + 1
        # The verb sets the first host; the failover hosts are the handler's.
        for endpoint in list(attrs.get("hosts", [])):
            self.config.remove(endpoint)
        attrs = self.config.state["objects"][registry]["attrs"]
        endpoint = self.config._create_object("EndPoint", "EndPoint", {
            "host": self._named(args, "-ldapHost"), "port": self._named(args, "-ldapPort")}, registry)
        attrs.setdefault("hosts", []).append(endpoint)
        _store(self.config.state)
        return "true"

    # -- security auditing -----------------------------------------------

    def getAuditPolicy(self):
        return "[[auditEnabled %s] [auditPolicy NOWARN]]" % self.config.state.get("audit_enabled", "false")

    def modifyAuditPolicy(self, args):
        value = self._named(args, "-auditEnabled", None)
        if value not in ("true", "false"):
            raise ValueError("-auditEnabled takes true or false, got %r" % value)
        self.config.state["audit_enabled"] = value
        self.config.state["saved"] = False
        _store(self.config.state)
        return "true"

    def disableAudit(self):
        self.config.state["audit_enabled"] = "false"
        self.config.state["saved"] = False
        _store(self.config.state)
        return "true"

    def binaryAuditLogReader(self, args):
        log = self._named(args, "-fileName")
        if not os.path.isfile(log):
            raise RuntimeError("SECJ_STUB: no audit log %s" % log)
        with open(log) as source:
            body = source.read()
        with open(os.path.join(self._named(args, "-outputLocation"), "report.html"), "w") as report:
            report.write("<html><body><pre>%s</pre></body></html>" % body)
        return "true"

    def setAdminActiveSecuritySettings(self, args):
        self.config._materialise_security()
        security = self.config._find("Security")
        attrs = self.config.state["objects"][security]["attrs"]
        for flag, attribute in (("-enableGlobalSecurity", "enabled"),
                                ("-appSecurityEnabled", "appEnabled"),
                                ("-enforceJava2Security", "enforceJava2Security")):
            value = self._named(args, flag, None)
            if value is not None:
                if value not in ("true", "false"):
                    raise ValueError("%s takes true or false, got %r" % (flag, value))
                attrs[attribute] = value
        active = self._named(args, "-activeUserRegistry", None)
        if active is not None:
            if active not in REGISTRY_TYPES:
                raise ValueError("-activeUserRegistry %r is not one of %s" % (active, ", ".join(REGISTRY_TYPES)))
            registry = self._registry(active)
            if not self.config.state["objects"][registry]["attrs"].get("primaryAdminId"):
                raise RuntimeError("%s has no primary administrative user: activating it "
                                   "would lock every administrator out" % active)
            attrs["activeUserRegistry"] = registry
        self.config.state["saved"] = False
        _store(self.config.state)
        return "true"

    # -- SSL: configurations and signers ---------------------------------

    def _scope(self, scope_name):
        self.config._materialise_security()
        scope = self.config._find("ManagementScope", scopeName=scope_name)
        if scope is None:
            raise RuntimeError("CWPKI0001E: no management scope %s" % scope_name)
        return scope

    def _keystore(self, name, scope_name):
        scope = self._scope(scope_name)
        store = self.config._find("KeyStore", name=name, managementScope=scope)
        if store is None:
            raise RuntimeError("CWPKI0002E: no key store %s at %s" % (name, scope_name))
        return store

    def _ssl_find(self, args):
        scope = self._scope(self._named(args, "-scopeName"))
        return self.config._find("SSLConfig", alias=self._named(args, "-alias"), managementScope=scope)

    def _ssl_values(self, args, setting):
        for flag, attribute, allowed in (
                ("-sslProtocol", "sslProtocol", SSL_PROTOCOLS),
                ("-securityLevel", "securityLevel", SSL_LEVELS),
                ("-clientAuthentication", "clientAuthentication", ("true", "false")),
                ("-clientAuthenticationSupported", "clientAuthenticationSupported", ("true", "false"))):
            value = self._named(args, flag, None)
            if value is None:
                continue
            if value not in allowed:
                raise ValueError("%s %r is not one of %s" % (flag, value, ", ".join(allowed)))
            setting[attribute] = value
        for flag, attribute in (("-keyStoreName", "keyStore"), ("-trustStoreName", "trustStore")):
            name = self._named(args, flag, None)
            if name is not None:
                scope_flag = flag.replace("Name", "ScopeName")
                setting[attribute] = self._keystore(name, self._named(args, scope_flag))

    def createSSLConfig(self, args):
        if self._ssl_find(args):
            raise RuntimeError("SSL configuration %s exists at %s - the handler should "
                               "have modified it" % (self._named(args, "-alias"), self._named(args, "-scopeName")))
        values = {}
        self._ssl_values(args, values)
        for required in ("sslProtocol", "securityLevel", "keyStore", "trustStore"):
            if required not in values:
                raise ValueError("createSSLConfig without the argument that sets %s" % required)
        return self.config._ssl_config(
            self._named(args, "-alias"), self._scope(self._named(args, "-scopeName")),
            values["keyStore"], values["trustStore"], values["sslProtocol"], values["securityLevel"],
            values.get("clientAuthentication", "false"), values.get("clientAuthenticationSupported", "false"))

    def modifySSLConfig(self, args):
        config = self._ssl_find(args)
        if config is None:
            raise RuntimeError("no SSL configuration %s at %s" % (self._named(args, "-alias"), self._named(args, "-scopeName")))
        setting = self.config.state["objects"][config]["attrs"]["setting"]
        self._ssl_values(args, self.config.state["objects"][setting]["attrs"])
        self.config.state["saved"] = False
        _store(self.config.state)
        return "true"

    def deleteSSLConfig(self, args):
        config = self._ssl_find(args)
        if config is None:
            raise RuntimeError("no SSL configuration %s" % self._named(args, "-alias"))
        if self._named(args, "-alias") in SSL_DEFAULT_CONFIGS:
            raise RuntimeError("CWPKI0003E: %s is in use" % self._named(args, "-alias"))
        self.config.remove(config)
        return "true"

    def _signer_store(self, args):
        store = self._keystore(self._named(args, "-keyStoreName"), self._named(args, "-keyStoreScope"))
        return self.config.state["objects"][store]["attrs"].setdefault("_signers", [])

    def listSignerCertificates(self, args):
        return "\n".join(_cert_text(c) for c in self._signer_store(args))

    def retrieveSignerFromPort(self, args):
        signers = self._signer_store(args)
        alias = self._named(args, "-certificateAlias")
        host = self._named(args, "-host")
        self._named(args, "-port")
        if alias in [_alias_of(c) for c in signers]:
            raise RuntimeError("CWPKI0004E: alias %s already exists in the key store" % alias)
        # What the peer presents today: a certificate it renewed, valid a year.
        signers.append(_certificate(alias, "CN=%s" % host, "CN=%s CA" % host, 365))
        self.config.state["saved"] = False
        _store(self.config.state)
        return "true"

    def deleteSignerCertificate(self, args):
        signers = self._signer_store(args)
        alias = self._named(args, "-certificateAlias")
        held = [c for c in signers if _alias_of(c) == alias]
        if not held:
            raise RuntimeError("CWPKI0005E: no signer %s" % alias)
        signers.remove(held[0])
        self.config.state["saved"] = False
        _store(self.config.state)
        return "true"

    # -- certificates: personal, requests, renewal -----------------------

    def _store_attrs(self, args):
        store = self._keystore(self._named(args, "-keyStoreName"), self._named(args, "-keyStoreScope"))
        attrs = self.config.state["objects"][store]["attrs"]
        for key in ("_personal", "_requests", "_signers"):
            attrs.setdefault(key, [])
        return store, attrs

    def _personal(self, attrs, alias):
        for cert in attrs["_personal"]:
            if cert["alias"] == alias:
                return cert
        raise RuntimeError("CWPKI0006E: no personal certificate %s" % alias)

    def listPersonalCertificates(self, args):
        _, attrs = self._store_attrs(args)
        if attrs.get("usage") == "KeySetKeys":
            raise RuntimeError("CWPKI0007E: %s holds key sets, not certificates"
                               % self._named(args, "-keyStoreName"))
        return "\n".join(_cert_text(c) for c in attrs["_personal"])

    def renewCertificate(self, args):
        _, attrs = self._store_attrs(args)
        cert = self._personal(attrs, self._named(args, "-certificateAlias"))
        # Stricter than WAS, which would issue a cell-signed replacement for a
        # certificate a corporate CA signed: no client trusts that one, so a
        # handler that gets here has failed to refuse.
        if cert["issuedBy"] not in (cert["issuedTo"], CHAINED_ISSUER):
            raise RuntimeError("renewCertificate on %s, signed by %s: the cell would replace a "
                               "CA-signed certificate with its own" % (cert["alias"], cert["issuedBy"]))
        cert.update(_certificate(cert["alias"], cert["issuedTo"], cert["issuedBy"], 365,
                                 numeric=cert.get("numeric", False)))
        self.config.state["saved"] = False
        _store(self.config.state)
        return "true"

    def _request_text(self, alias, subject):
        return ("-----BEGIN NEW CERTIFICATE REQUEST-----\nSIMULATED %s %s\n"
                "-----END NEW CERTIFICATE REQUEST-----\n" % (alias, subject))

    def createCertificateRequest(self, args):
        _, attrs = self._store_attrs(args)
        alias = self._named(args, "-certificateAlias")
        if alias in [c["alias"] for c in attrs["_personal"] + attrs["_requests"]]:
            raise RuntimeError("CWPKI0008E: alias %s already exists in the key store" % alias)
        subject = self._named(args, "-subjectDN")
        self._named(args, "-keySize")
        self._named(args, "-signatureAlgorithm")
        path = self._named(args, "-certificateRequestFilePath")
        attrs["_requests"].append({"alias": alias, "subject": subject})
        with open(path, "w") as handle:
            handle.write(self._request_text(alias, subject))
        self.config.state["saved"] = False
        _store(self.config.state)
        return "true"

    def listCertificateRequests(self, args):
        _, attrs = self._store_attrs(args)
        return "\n".join("[ [alias %s] [subjectDN [%s]] ]" % (r["alias"], r["subject"])
                         for r in attrs["_requests"])

    def extractCertificateRequest(self, args):
        _, attrs = self._store_attrs(args)
        alias = self._named(args, "-certificateAlias")
        held = [r for r in attrs["_requests"] if r["alias"] == alias]
        if not held:
            raise RuntimeError("CWPKI0009E: no certificate request %s" % alias)
        with open(self._named(args, "-certificateRequestFilePath"), "w") as handle:
            handle.write(self._request_text(alias, held[0]["subject"]))
        return "true"

    def _read_pem(self, path):
        if not os.path.exists(path):
            raise RuntimeError("CWPKI0010E: no file %s" % path)
        with open(path) as handle:
            text = handle.read()
        if "-----BEGIN CERTIFICATE-----" not in text:
            raise RuntimeError("CWPKI0011E: %s is not a base64 certificate" % path)
        return text

    def addSignerCertificate(self, args):
        _, attrs = self._store_attrs(args)
        alias = self._named(args, "-certificateAlias")
        self._read_pem(self._named(args, "-certificateFilePath"))
        if alias in [_alias_of(c) for c in attrs["_signers"]]:
            raise RuntimeError("CWPKI0004E: alias %s already exists in the key store" % alias)
        attrs["_signers"].append(_certificate(alias, CORPORATE_ISSUER, CORPORATE_ISSUER, 3650))
        self.config.state["saved"] = False
        _store(self.config.state)
        return "true"

    def receiveCertificate(self, args):
        _, attrs = self._store_attrs(args)
        self._read_pem(self._named(args, "-certificateFilePath"))
        if self._named(args, "-isBase64Encoded") != "true":
            raise ValueError("the simulation receives base64 certificates only")
        # WAS matches the answer to its request by public key. The simulation
        # has no keys, so it insists on there being exactly one to match.
        if len(attrs["_requests"]) != 1:
            raise RuntimeError("CWPKI0012E: %d certificate requests wait in this key store; the "
                               "simulation matches an answer to exactly one" % len(attrs["_requests"]))
        request = attrs["_requests"].pop()
        attrs["_personal"].append(_certificate(request["alias"], request["subject"],
                                               CORPORATE_ISSUER, 365))
        self.config.state["saved"] = False
        _store(self.config.state)
        return "true"

    def replaceCertificate(self, args):
        store, attrs = self._store_attrs(args)
        old = self._personal(attrs, self._named(args, "-certificateAlias"))
        new = self._personal(attrs, self._named(args, "-replacementCertificateAlias"))
        self._named(args, "-deleteOldSigners")
        # Every SSL configuration presenting the old certificate - by name, or
        # as the store's "default" when it names none - presents the new one.
        for obj in self.config.state["objects"].values():
            if obj["type"] != "SecureSocketLayer" or obj["attrs"].get("keyStore") != store:
                continue
            for attribute in ("serverKeyAlias", "clientKeyAlias"):
                held = obj["attrs"].get(attribute, "")
                if held == old["alias"] or (not held and old["alias"] == "default"):
                    obj["attrs"][attribute] = new["alias"]
        if self._named(args, "-deleteOldCert") == "true":
            attrs["_personal"].remove(old)
        self.config.state["saved"] = False
        _store(self.config.state)
        return "true"

    # -- web services policy sets ----------------------------------------

    def _policy_set(self, args, flag="-policySet"):
        name = self._named(args, flag)
        found = self.config.state["policy_sets"].get(name)
        if found is None:
            # The real verb fails with a ScriptingException, not a ValueError.
            raise RuntimeError("CWPST0001E: policy set %s does not exist" % name)
        return name, found

    def _changed(self):
        self.config.state["saved"] = False
        _store(self.config.state)

    def getPolicySet(self, args):
        name, found = self._policy_set(args)
        return "{default=%s, description=%s, name=%s, type=application}" % (
            found["default"], found["description"], name)

    def listPolicyTypes(self, args):
        return "\n".join(sorted(self._policy_set(args)[1]["types"]))

    def getPolicyType(self, args):
        found = self._policy_set(args)[1]
        policy_type = self._named(args, "-policyType")
        if policy_type not in found["types"]:
            raise RuntimeError("CWPST0002E: policy type %s is not in the policy set" % policy_type)
        keys = self._named(args, "-attributes").strip("[]").split()
        values = found["types"][policy_type]
        return "{%s}" % ", ".join("%s=%s" % (k, values[k]) for k in keys if k in values)

    @staticmethod
    def _pairs(text):
        import re
        return [(m.group(1), m.group(3) if m.group(3) is not None else m.group(2))
                for m in re.finditer(r'\[([^\s\[\]]+) ("([^"]*)"|[^\]\[]*)\]', text)]

    def _not_default(self, name, found):
        if found["default"] == "true":
            raise RuntimeError("policy set %s is a product default; WAS would let it be "
                               "edited until the next import puts the original back. "
                               "The handler should have refused" % name)

    def setPolicyType(self, args):
        name, found = self._policy_set(args)
        self._not_default(name, found)
        policy_type = self._named(args, "-policyType")
        if policy_type not in found["types"]:
            raise RuntimeError("CWPST0002E: policy type %s is not in the policy set" % policy_type)
        for key, value in self._pairs(self._named(args, "-attributes")):
            found["types"][policy_type][key] = value
        self._changed()
        return "true"

    def addPolicyType(self, args):
        name, found = self._policy_set(args)
        self._not_default(name, found)
        policy_type = self._named(args, "-policyType")
        if policy_type in found["types"]:
            raise RuntimeError("policy type %s is already in %s" % (policy_type, name))
        found["types"][policy_type] = {"enabled": self._named(args, "-enabled", "true")}
        self._changed()
        return "true"

    def updatePolicySet(self, args):
        name, found = self._policy_set(args)
        for key, value in self._pairs(self._named(args, "-attributes")):
            if key != "description":
                raise ValueError("updatePolicySet: this fake updates the description only")
            found["description"] = value
        self._changed()
        return "true"

    def importPolicySet(self, args):
        name = self._named(args, "-defaultPolicySet")
        if name not in DEFAULT_POLICY_SETS:
            raise RuntimeError("CWPST0003E: %s is not a default policy set. Defaults: %s"
                               % (name, ", ".join(sorted(DEFAULT_POLICY_SETS))))
        if name in self.config.state["policy_sets"]:
            raise RuntimeError("policy set %s is already in the cell" % name)
        source = DEFAULT_POLICY_SETS[name]
        self.config.state["policy_sets"][name] = {
            "description": source["description"], "default": "true",
            "types": json.loads(json.dumps(source["types"]))}
        self._changed()
        return name

    def copyPolicySet(self, args):
        source_name, source = self._policy_set(args, "-sourcePolicySet")
        name = self._named(args, "-newPolicySet")
        if name in self.config.state["policy_sets"]:
            raise RuntimeError("policy set %s is already in the cell" % name)
        self.config.state["policy_sets"][name] = {
            "description": self._named(args, "-newDescription", ""), "default": "false",
            "types": json.loads(json.dumps(source["types"]))}
        self._changed()
        return name

    def listAttachmentsForPolicySet(self, args):
        name = self._policy_set(args)[0]
        return "\n".join(self.config.state["policy_attachments"].get(name, []))

    def deletePolicySet(self, args):
        name = self._policy_set(args)[0]
        if self.config.state["policy_attachments"].get(name):
            raise RuntimeError("policy set %s is attached" % name)
        del self.config.state["policy_sets"][name]
        self._changed()
        return "true"

    def modifyServerPort(self, args):
        # modifyServerPort(<server>, '-nodeName n -endPointName e -host * -port p')
        # The handler passes it as one flat list, server name first.
        if not args or args[0].startswith("-"):
            raise ValueError("modifyServerPort expects the server name first: %r" % (args,))
        return self.config._set_port(
            self._named(args, "-nodeName"),
            args[0],
            self._named(args, "-endPointName"),
            self._named(args, "-port"),
        )


class FakeAdminControl(object):
    def __init__(self, config):
        self.config = config

    def completeObjectName(self, query):
        return ""

    def getCell(self):
        return FAKE_CELL

    def queryNames(self, query):
        if "NodeSync" in query:
            return "WebSphere:name=nodeSync,type=NodeSync,node=TestNode,*"
        if "type=ApplicationManager" in query:
            # Every member of the fake cell runs: its application manager
            # answers, so starting and stopping are observable.
            fields = dict(part.split("=", 1) for part in query.split(",") if "=" in part)
            node, process = fields.get("node", ""), fields.get("process", "")
            for member in _load()["members"].values():
                if member["nodeName"] == node and member["memberName"] == process:
                    return "WebSphere:type=ApplicationManager,node=%s,process=%s" % (node, process)
            return ""
        return ""

    def invoke(self, mbean, operation, *args):
        if operation == "sync":
            state = _load()
            state["syncs"] = state.get("syncs", 0) + 1
            _store(state)
            return "true"
        if operation in ("startApplication", "stopApplication"):
            fields = dict(part.split("=", 1) for part in mbean.split(":", 1)[1].split(",") if "=" in part)
            state = _load()
            if operation == "startApplication" and args[0] not in state["applications"]:
                raise RuntimeError("cannot start %s: it is not installed" % args[0])
            state["app_events"] = list(state.get("app_events", [])) + [
                "%s %s on %s/%s" % (operation[:-len("Application")], args[0],
                                    fields.get("node"), fields.get("process"))]
            _store(state)
            # Mirrored into the configuration's copy: an uninstall that follows
            # in the same session stores that copy, and would erase the event.
            self.config.state["app_events"] = list(state["app_events"])
            return ""
        raise NotImplementedError("fake AdminControl.invoke: %r" % operation)


def _app_options(options):
    """AdminApp options, as the handler passes them: a flat list of flags,
    each followed by its value - a string or a list of rows - when it has one."""
    parsed = {}
    index = 0
    while index < len(options):
        flag = options[index]
        if not str(flag).startswith("-"):
            raise ValueError("expected an option flag, got %r in %r" % (flag, options))
        following = options[index + 1] if index + 1 < len(options) else None
        if following is not None and not (isinstance(following, str) and following.startswith("-")):
            parsed[flag] = following
            index += 2
        else:
            parsed[flag] = True
            index += 1
    return parsed


class FakeAdminApp(object):
    """Installed applications, strict like the rest of the fake cell: an
    install over an installed name, a target cluster or a shared library that
    does not exist, are refused instead of tolerated."""

    def __init__(self, config):
        self.config = config

    def _apps(self):
        return self.config.state.setdefault("applications", {})

    def _app(self, name):
        if name not in self._apps():
            raise RuntimeError("WASX7280E: An application with name %s does not exist." % name)
        return self._apps()[name]

    def _libraries(self, options):
        rows = options.get("-MapSharedLibForMod") or []
        names = []
        for row in rows:
            names.extend([n for n in str(row[-1]).split("+") if n])
        known = [o["attrs"].get("name") for o in self.config.state["objects"].values() if o["type"] == "Library"]
        missing = [n for n in names if n not in known]
        if missing:
            raise RuntimeError("shared library %s does not exist in the cell" % ", ".join(missing))
        return names

    def list(self, *args):
        return "\n".join(sorted(self._apps().keys()))

    def install(self, archive, options):
        options = _app_options(options)
        name = options.get("-appname")
        if not name:
            raise ValueError("the fake requires -appname")
        if name in self._apps():
            raise RuntimeError("ADMA5016E: %s is already installed - the handler should have "
                               "uninstalled it first" % name)
        if "-cluster" in options:
            try:
                self.config._cluster_by_name(options["-cluster"])
            except KeyError:
                raise RuntimeError("cluster %s does not exist" % options["-cluster"])
            target = "WebSphere:cell=%s,cluster=%s" % (FAKE_CELL, options["-cluster"])
        elif "-node" in options and "-server" in options:
            target = "WebSphere:cell=%s,node=%s,server=%s" % (FAKE_CELL, options["-node"], options["-server"])
        else:
            raise ValueError("the fake requires -cluster, or -node and -server")
        jndi = [str(row[-1]) for row in (options.get("-MapResRefToEJB") or [])]
        self._apps()[name] = {
            "archive": archive,
            "target": target,
            "libraries": self._libraries(options),
            "jndi": jndi,
            "context_root": options.get("-contextroot", ""),
        }
        self.config.state["saved"] = False
        _store(self.config.state)
        return ""

    def uninstall(self, name, *args):
        self._app(name)
        del self._apps()[name]
        self.config.state["saved"] = False
        _store(self.config.state)
        return ""

    def edit(self, name, options):
        app = self._app(name)
        app["libraries"] = self._libraries(_app_options(options))
        self.config.state["saved"] = False
        _store(self.config.state)
        return ""

    def view(self, name, tasks):
        app = self._app(name)
        task = tasks[0]
        if task == "-MapModulesToServers":
            return "Module:  web\nURI:  web.war,WEB-INF/web.xml\nServer:  %s\n" % app["target"]
        if task == "-MapSharedLibForMod":
            return "Module:  web\nURI:  web.war,WEB-INF/web.xml\nShared Libraries:  %s\n" % "+".join(app["libraries"])
        if task == "-MapResRefToEJB" and app["jndi"]:
            return "".join("Module:  web\nResource Reference:  ref%d\nTarget Resource JNDI Name:  %s\n" % (i, j)
                           for i, j in enumerate(app["jndi"]))
        # What wsadmin says for a task the application has nothing for.
        raise RuntimeError("WASX7015E: task %s is not applicable to %s" % (task, name))

    def isAppReady(self, name, *args):
        self._app(name)
        return "true"


def build():
    """Return the four globals wsadmin injects into a script."""
    config = FakeAdminConfig()
    return {
        "AdminConfig": config,
        "AdminTask": FakeAdminTask(config),
        "AdminControl": FakeAdminControl(config),
        "AdminApp": FakeAdminApp(config),
    }
