package kafka.authz_test

import rego.v1

import data.kafka.authz

env_claims := {"IDENTITY_MODE": "token-claims"}

env_kc := {
	"IDENTITY_MODE": "keycloak-api",
	"KEYCLOAK_URL": "http://kc:8080",
	"KEYCLOAK_REALM": "corp",
	"OPA_READER_CLIENT_ID": "reader",
	"OPA_READER_CLIENT_SECRET": "s",
}

# Keycloak mock: alice -> ABC/A1000, bob -> ABC/A1000+A2000/TENANT_ADMIN
mock_kc(req) := {"status_code": 200, "body": {"access_token": "tok"}} if endswith(req.url, "/openid-connect/token")

mock_kc(req) := {"status_code": 200, "body": [{"id": "u1", "username": "alice"}]} if endswith(req.url, "/users?username=alice&exact=true")

mock_kc(req) := {"status_code": 200, "body": [{"path": "/TENANT/ABC"}, {"path": "/SEC/A1000"}]} if endswith(req.url, "/users/u1/groups?briefRepresentation=true")

mock_kc(req) := {"status_code": 200, "body": []} if {
	endswith(req.url, "&exact=true")
	not contains(req.url, "username=alice&")
}

mock_down(_) := {"status_code": 500, "body": {}}

mk(listener, name, claims, rtype, rname, ptype, operation) := {
	"action": {"operation": operation, "resourcePattern": {"resourceType": rtype, "name": rname, "patternType": ptype}},
	"requestContext": {"listenerName": listener, "principal": {"principalType": "User", "name": name, "claims": claims}},
}

oidc(groups, rtype, rname, operation) := mk("OIDC", "u", {"groups": groups}, rtype, rname, "LITERAL", operation)

topic(groups, rname, operation) := oidc(groups, "TOPIC", rname, operation)

alice := ["/TENANT/ABC", "/SEC/A1000"]

bob := ["/TENANT/ABC", "/SEC/A1000", "/SEC/A2000", "/ROLE/TENANT_ADMIN"]

test_read_write_allowed if {
	every o in ["READ", "WRITE", "DESCRIBE", "DESCRIBE_CONFIGS"] {
		authz.allow with input as topic(alice, "ABC.A1000.orders", o) with data.identity.env as env_claims
	}
}

test_dotted_name_allowed if authz.allow with input as topic(alice, "ABC.A1000.a.b.c", "READ") with data.identity.env as env_claims

test_wrong_level_denied if not authz.allow with input as topic(alice, "ABC.A2000.payments", "READ") with data.identity.env as env_claims

test_cross_tenant_denied if not authz.allow with input as topic(alice, "XYZ.A1000.orders", "READ") with data.identity.env as env_claims

test_tenant_prefix_not_substring if not authz.allow with input as topic(alice, "ABCD.A1000.orders", "READ") with data.identity.env as env_claims

test_malformed_denied if {
	every n in ["ABC.orders", "ABC.B1000.x", "ABC.A100.x", "ABC.A1000.", "ABC.A10000.x", "ABC.a1000.x", ".A1000.x", "ABC.A1000", "orders"] {
		not authz.allow with input as topic(alice, n, "READ") with data.identity.env as env_claims
		not authz.allow with input as topic(bob, n, "CREATE") with data.identity.env as env_claims
	}
}

test_non_admin_create_denied if {
	every o in ["CREATE", "DELETE", "ALTER", "ALTER_CONFIGS"] {
		not authz.allow with input as topic(alice, "ABC.A1000.orders", o) with data.identity.env as env_claims
	}
}

test_tenant_admin_manage_own if {
	every o in ["CREATE", "DELETE", "ALTER", "ALTER_CONFIGS"] {
		authz.allow with input as topic(bob, "ABC.A2000.new", o) with data.identity.env as env_claims
	}
}

test_tenant_admin_other_tenant_denied if not authz.allow with input as topic(bob, "XYZ.A1000.new", "CREATE") with data.identity.env as env_claims

test_tenant_admin_other_level_denied if not authz.allow with input as topic(bob, "ABC.A3000.new", "CREATE") with data.identity.env as env_claims

test_multi_tenant_denied if not authz.allow with input as topic(["/TENANT/ABC", "/TENANT/XYZ", "/SEC/A1000"], "ABC.A1000.orders", "READ") with data.identity.env as env_claims

test_no_tenant_denied if not authz.allow with input as topic(["/SEC/A1000"], "ABC.A1000.orders", "READ") with data.identity.env as env_claims

test_platform_admin_everything if {
	pa := ["/ROLE/PLATFORM_ADMIN"]
	authz.allow with input as topic(pa, "XYZ.A3000.x", "DELETE") with data.identity.env as env_claims
	authz.allow with input as oidc(pa, "CLUSTER", "kafka-cluster", "CREATE") with data.identity.env as env_claims
	authz.allow with input as oidc(pa, "GROUP", "anything", "READ") with data.identity.env as env_claims
	authz.allow with input as mk("OIDC", "u", {"groups": pa}, "TOPIC", "ABC.", "PREFIXED", "READ") with data.identity.env as env_claims
}

test_prefixed_denied_for_tenant if {
	not authz.allow with input as mk("OIDC", "u", {"groups": alice}, "TOPIC", "ABC.A1000.", "PREFIXED", "READ") with data.identity.env as env_claims
}

test_groups if {
	authz.allow with input as oidc(alice, "GROUP", "ABC.my-group", "READ") with data.identity.env as env_claims
	authz.allow with input as oidc(alice, "GROUP", "ABC.my-group", "DESCRIBE") with data.identity.env as env_claims
	authz.allow with input as oidc(alice, "GROUP", "ABC.my-group", "DELETE") with data.identity.env as env_claims
	not authz.allow with input as oidc(alice, "GROUP", "XYZ.my-group", "READ") with data.identity.env as env_claims
	not authz.allow with input as oidc(alice, "GROUP", "ABCD.g", "READ") with data.identity.env as env_claims
	not authz.allow with input as oidc(alice, "GROUP", "my-group", "READ") with data.identity.env as env_claims
	not authz.allow with input as oidc(alice, "GROUP", "ABC.my-group", "ALTER") with data.identity.env as env_claims
}

test_transactional_ids if {
	authz.allow with input as oidc(alice, "TRANSACTIONAL_ID", "ABC.tx1", "WRITE") with data.identity.env as env_claims
	authz.allow with input as oidc(alice, "TRANSACTIONAL_ID", "ABC.tx1", "DESCRIBE") with data.identity.env as env_claims
	not authz.allow with input as oidc(alice, "TRANSACTIONAL_ID", "XYZ.tx1", "WRITE") with data.identity.env as env_claims
	not authz.allow with input as oidc(alice, "TRANSACTIONAL_ID", "ABC.tx1", "READ") with data.identity.env as env_claims
}

test_cluster if {
	authz.allow with input as oidc(alice, "CLUSTER", "kafka-cluster", "DESCRIBE") with data.identity.env as env_claims
	authz.allow with input as oidc(alice, "CLUSTER", "kafka-cluster", "IDEMPOTENT_WRITE") with data.identity.env as env_claims
	not authz.allow with input as oidc(bob, "CLUSTER", "kafka-cluster", "CREATE") with data.identity.env as env_claims
	not authz.allow with input as oidc(bob, "CLUSTER", "kafka-cluster", "ALTER") with data.identity.env as env_claims
	not authz.allow with input as oidc(["/SEC/A1000"], "CLUSTER", "kafka-cluster", "DESCRIBE") with data.identity.env as env_claims
}

test_other_resource_types_denied if {
	not authz.allow with input as oidc(bob, "USER", "x", "DESCRIBE") with data.identity.env as env_claims
	not authz.allow with input as oidc(bob, "DELEGATION_TOKEN", "x", "DESCRIBE") with data.identity.env as env_claims
}

test_local_uses_data_file if {
	authz.allow with input as mk("LOCAL", "local-abc-batch", {}, "TOPIC", "ABC.A2000.payments", "LITERAL", "WRITE")
	not authz.allow with input as mk("LOCAL", "local-abc-batch", {}, "TOPIC", "ABC.A3000.audit", "LITERAL", "WRITE")
	not authz.allow with input as mk("LOCAL", "local-abc-batch", {}, "TOPIC", "XYZ.A1000.orders", "LITERAL", "READ")
	not authz.allow with input as mk("LOCAL", "local-abc-batch", {}, "TOPIC", "ABC.A1000.orders", "LITERAL", "CREATE")
	authz.allow with input as mk("LOCAL", "local-xyz-etl", {}, "GROUP", "XYZ.etl", "LITERAL", "READ")
}

test_local_ignores_claims if {
	not authz.allow with input as mk("LOCAL", "local-xyz-etl", {"groups": ["/ROLE/PLATFORM_ADMIN"]}, "TOPIC", "ABC.A1000.orders", "LITERAL", "READ")
}

test_local_ignores_keycloak if {
	authz.allow with input as mk("LOCAL", "local-abc-batch", {}, "TOPIC", "ABC.A1000.orders", "LITERAL", "READ")
		with data.identity.env as env_kc
		with http.send as mock_down
}

test_local_name_does_not_borrow_oidc_rights if {
	# "alice" has rights in Keycloak but is not a local account
	not authz.allow with input as mk("LOCAL", "alice", {"groups": alice}, "TOPIC", "ABC.A1000.orders", "LITERAL", "READ")
		with data.identity.env as env_kc
		with http.send as mock_kc
}

test_internal_denied if {
	not authz.allow with input as mk("INTERNAL", "admin", {"groups": ["/ROLE/PLATFORM_ADMIN"]}, "TOPIC", "ABC.A1000.orders", "LITERAL", "READ") with data.identity.env as env_claims
}

test_unknown_listener_denied if {
	not authz.allow with input as mk("OTHER", "local-abc-batch", {}, "TOPIC", "ABC.A1000.orders", "LITERAL", "READ")
}

test_oidc_token_claims_missing_denied if {
	i := {
		"action": {"operation": "READ", "resourcePattern": {"resourceType": "TOPIC", "name": "ABC.A1000.orders", "patternType": "LITERAL"}},
		"requestContext": {"listenerName": "OIDC", "principal": {"principalType": "User", "name": "alice"}},
	}
	not authz.allow with input as i with data.identity.env as env_claims
}

test_keycloak_api_mode if {
	authz.allow with input as mk("OIDC", "alice", {}, "TOPIC", "ABC.A1000.orders", "LITERAL", "READ")
		with data.identity.env as env_kc
		with http.send as mock_kc
	not authz.allow with input as mk("OIDC", "alice", {}, "TOPIC", "ABC.A2000.orders", "LITERAL", "READ")
		with data.identity.env as env_kc
		with http.send as mock_kc
}

test_keycloak_api_user_not_found if {
	not authz.allow with input as mk("OIDC", "ghost", {}, "TOPIC", "ABC.A1000.orders", "LITERAL", "READ")
		with data.identity.env as env_kc
		with http.send as mock_kc
}

test_keycloak_api_token_failure if {
	not authz.allow with input as mk("OIDC", "alice", {}, "TOPIC", "ABC.A1000.orders", "LITERAL", "READ")
		with data.identity.env as env_kc
		with http.send as mock_down
}

test_decision_helper if {
	d := authz.decision with input as topic(alice, "ABC.A1000.orders", "READ") with data.identity.env as env_claims
	d.allow
	d.identity.tenant == "ABC"
	d2 := authz.decision with input as topic(alice, "XYZ.A1000.orders", "READ") with data.identity.env as env_claims
	not d2.allow
	d3 := authz.decision with input as topic(["/SEC/A1000"], "XYZ.A1000.orders", "READ") with data.identity.env as env_claims
	d3.reason == "no valid identity"
}

# ---- requests forwarded to the KRaft controller ----

test_controller_forwarded_local_account if {
	authz.allow with input as mk("CONTROLLER", "local-abc-batch", {}, "TOPIC", "ABC.A2000.payments", "LITERAL", "DESCRIBE") with data.identity.env as env_claims
	not authz.allow with input as mk("CONTROLLER", "local-abc-batch", {}, "TOPIC", "XYZ.A1000.orders", "LITERAL", "DESCRIBE") with data.identity.env as env_claims
}

test_controller_forwarded_oidc_claims if {
	bob := ["/TENANT/ABC", "/SEC/A1000", "/ROLE/TENANT_ADMIN"]
	authz.allow with input as mk("CONTROLLER", "bob", {"groups": bob}, "TOPIC", "ABC.A1000.new", "LITERAL", "CREATE") with data.identity.env as env_claims
	not authz.allow with input as mk("CONTROLLER", "bob", {"groups": bob}, "TOPIC", "XYZ.A1000.new", "LITERAL", "CREATE") with data.identity.env as env_claims
}

test_controller_forwarded_oidc_keycloak if {
	authz.allow with input as mk("CONTROLLER", "alice", {}, "TOPIC", "ABC.A1000.orders", "LITERAL", "DESCRIBE") with data.identity.env as env_kc with http.send as mock_kc
}

test_controller_local_name_wins_over_claims if {
	not authz.allow with input as mk("CONTROLLER", "local-abc-batch", {"groups": ["/ROLE/PLATFORM_ADMIN"]}, "TOPIC", "XYZ.A1000.orders", "LITERAL", "READ") with data.identity.env as env_claims
}
