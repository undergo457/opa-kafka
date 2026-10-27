# AKHQ "REST API claim provider" backend.
#
# AKHQ (akhq.security.rest.url = http://opa:8181/v0/data/akhq/claims) POSTs the raw ClaimRequest
#   {"providerType":"OIDC","providerName":"keycloak","username":"alice","groups":["/TENANT/ABC","/SEC/A1000"]}
# (OPA's v0 data API uses the body as `input` and returns the document unwrapped) and expects
#   {"groups": {"<name>": [{"role": "<akhq role>", "patterns": [regex...], "clusters": [regex...]}]}}
# `groups` must never be missing/null (AKHQ would fail the login), so the default is {"groups": {}}.
#
# Self-contained on purpose: group parsing is local to this package (does not use identity.rego).
package akhq

import rego.v1

# Everything is denied unless a rule below says otherwise.
default claims := {"groups": {}}

claims := {"groups": {"platform-admin": [{
	"role": "platform-admin",
	"patterns": [".*"],
	"clusters": [".*"],
}]}} if {
	is_platform_admin
} else := {"groups": tenant_groups} if {
	valid_tenant_user
}

# ---------------------------------------------------------------- group parsing

kc_groups := object.get(input, "groups", [])

tenants contains t if {
	some g in kc_groups
	m := regex.find_all_string_submatch_n(`^/TENANT/([A-Za-z0-9_-]+)$`, g, 1)
	t := m[0][1]
}

sec_levels contains l if {
	some g in kc_groups
	m := regex.find_all_string_submatch_n(`^/SEC/(A[0-9]{4})$`, g, 1)
	l := m[0][1]
}

roles contains r if {
	some g in kc_groups
	m := regex.find_all_string_submatch_n(`^/ROLE/([A-Z_]+)$`, g, 1)
	r := m[0][1]
}

is_platform_admin if "PLATFORM_ADMIN" in roles

# exactly one tenant and at least one security level
valid_tenant_user if {
	count(tenants) == 1
	count(sec_levels) > 0
}

# ---------------------------------------------------------------- tenant claims

some_tenant := t if some t in tenants

# e.g. ^ABC\.(A1000|A2000)\..*   (tenant/levels are regex-validated above, no escaping needed)
topic_pattern := sprintf(`^%s\.(%s)\..*`, [some_tenant, concat("|", sort(sec_levels))])

# consumer groups are namespaced by tenant only, e.g. ^ABC\..*
group_pattern := sprintf(`^%s\..*`, [some_tenant])

base_grants := [
	{"role": "topic-read-write", "patterns": [topic_pattern], "clusters": [".*"]},
	{"role": "group-read", "patterns": [group_pattern], "clusters": [".*"]},
]

admin_grants := [{"role": "topic-tenant-admin", "patterns": [topic_pattern], "clusters": [".*"]}] if {
	"TENANT_ADMIN" in roles
} else := []

tenant_groups := {sprintf("tenant-%s", [some_tenant]): array.concat(base_grants, admin_grants)}
