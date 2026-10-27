package akhq_test

import data.akhq
import rego.v1

req(user, groups) := {"providerType": "OIDC", "providerName": "keycloak", "username": user, "groups": groups}

alice := req("alice", ["/TENANT/ABC", "/SEC/A1000"])

bob := req("bob", ["/TENANT/ABC", "/SEC/A1000", "/SEC/A2000", "/ROLE/TENANT_ADMIN"])

carol := req("carol", ["/TENANT/XYZ", "/SEC/A1000"])

admin := req("admin", ["/ROLE/PLATFORM_ADMIN"])

test_alice if {
	akhq.claims == {"groups": {"tenant-ABC": [
		{"role": "topic-read-write", "patterns": ["^ABC\\.(A1000)\\..*"], "clusters": [".*"]},
		{"role": "group-read", "patterns": ["^ABC\\..*"], "clusters": [".*"]},
	]}} with input as alice
}

test_bob_is_tenant_admin_with_two_levels if {
	akhq.claims == {"groups": {"tenant-ABC": [
		{"role": "topic-read-write", "patterns": ["^ABC\\.(A1000|A2000)\\..*"], "clusters": [".*"]},
		{"role": "group-read", "patterns": ["^ABC\\..*"], "clusters": [".*"]},
		{"role": "topic-tenant-admin", "patterns": ["^ABC\\.(A1000|A2000)\\..*"], "clusters": [".*"]},
	]}} with input as bob
}

test_carol_only_xyz if {
	akhq.claims == {"groups": {"tenant-XYZ": [
		{"role": "topic-read-write", "patterns": ["^XYZ\\.(A1000)\\..*"], "clusters": [".*"]},
		{"role": "group-read", "patterns": ["^XYZ\\..*"], "clusters": [".*"]},
	]}} with input as carol
}

test_alice_pattern_matches_only_own_topics if {
	p := akhq.claims.groups["tenant-ABC"][0].patterns[0] with input as alice
	regex.match(p, "ABC.A1000.orders")
	not regex.match(p, "ABC.A2000.payments")
	not regex.match(p, "ABC.A3000.audit")
	not regex.match(p, "XYZ.A1000.orders")
	not regex.match(p, "XABC.A1000.orders")
}

test_admin_full_access if {
	akhq.claims == {"groups": {"platform-admin": [{"role": "platform-admin", "patterns": [".*"], "clusters": [".*"]}]}} with input as admin
}

test_platform_admin_wins_even_with_tenant if {
	r := akhq.claims with input as req("x", ["/TENANT/ABC", "/ROLE/PLATFORM_ADMIN"])
	r.groups["platform-admin"]
}

test_invalid_no_groups if {
	akhq.claims == {"groups": {}} with input as req("nobody", [])
}

test_invalid_two_tenants if {
	akhq.claims == {"groups": {}} with input as req("dual", ["/TENANT/ABC", "/TENANT/XYZ", "/SEC/A1000"])
}

test_invalid_no_sec_level if {
	akhq.claims == {"groups": {}} with input as req("nosec", ["/TENANT/ABC"])
}

test_invalid_tenant_admin_alone if {
	akhq.claims == {"groups": {}} with input as req("ta", ["/ROLE/TENANT_ADMIN"])
}

test_malformed_group_ignored if {
	akhq.claims == {"groups": {}} with input as req("evil", ["/TENANT/ABC.*", "/SEC/A1000"])
}

test_missing_groups_field if {
	akhq.claims == {"groups": {}} with input as {"username": "x"}
}
