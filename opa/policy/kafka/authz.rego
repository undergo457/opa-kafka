package kafka.authz

import rego.v1

default allow := false

ctx := input.requestContext

res := input.action.resourcePattern

op := input.action.operation

# Undefined when the principal has no valid identity.
ident := data.identity.for_request(ctx)

is_platform_admin if "PLATFORM_ADMIN" in ident.roles

is_tenant_admin if "TENANT_ADMIN" in ident.roles

literal if res.patternType == "LITERAL"

# <tenant>.<A####>.<name>; name may contain dots (split on the first two only).
parse_topic(name) := {"tenant": m[0][1], "sec_level": m[0][2], "name": m[0][3]} if {
	m := regex.find_all_string_submatch_n(`^([^.]+)\.(A[0-9]{4})\.(.+)$`, name, 1)
}

topic_read_ops := {"READ", "WRITE", "DESCRIBE", "DESCRIBE_CONFIGS"}

topic_admin_ops := {"CREATE", "DELETE", "ALTER", "ALTER_CONFIGS"}

allow if is_platform_admin

allow if {
	literal
	res.resourceType == "TOPIC"
	t := parse_topic(res.name)
	t.tenant == ident.tenant
	t.sec_level in ident.sec_levels
	op in topic_read_ops
}

allow if {
	literal
	res.resourceType == "TOPIC"
	t := parse_topic(res.name)
	t.tenant == ident.tenant
	t.sec_level in ident.sec_levels
	op in topic_admin_ops
	is_tenant_admin
}

has_tenant_prefix(name) if {
	is_string(ident.tenant)
	startswith(name, concat("", [ident.tenant, "."]))
}

allow if {
	literal
	res.resourceType == "GROUP"
	op in {"READ", "DESCRIBE", "DELETE"}
	has_tenant_prefix(res.name)
}

allow if {
	literal
	res.resourceType == "TRANSACTIONAL_ID"
	op in {"WRITE", "DESCRIBE"}
	has_tenant_prefix(res.name)
}

# Cluster CREATE is deliberately not granted: Kafka falls back to TOPIC CREATE.
allow if {
	literal
	res.resourceType == "CLUSTER"
	op in {"DESCRIBE", "IDEMPOTENT_WRITE"}
	ident
}

# Debug helper (not used by Kafka): data.kafka.authz.decision
decision := {
	"allow": allow,
	"identity": identity_or_null,
	"reason": reason,
}

default identity_or_null := null

identity_or_null := ident

default reason := "no matching rule"

reason := "no valid identity" if not ident

reason := "platform admin" if {
	ident
	allow
	is_platform_admin
}

reason := "allowed by tenant rule" if {
	ident
	allow
	not is_platform_admin
}

reason := "identity valid but no matching rule" if {
	ident
	not allow
}
