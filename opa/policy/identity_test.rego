package identity_test

import rego.v1

import data.identity

env_claims := {"IDENTITY_MODE": "token-claims"}

env_kc := {
	"IDENTITY_MODE": "keycloak-api",
	"KEYCLOAK_URL": "http://kc:8080",
	"KEYCLOAK_REALM": "corp",
	"OPA_READER_CLIENT_ID": "reader",
	"OPA_READER_CLIENT_SECRET": "s3cr&t",
}

kc_users := {"http://kc:8080/admin/realms/corp/users?username=alice&exact=true": [
	{"id": "u0", "username": "alice2"},
	{"id": "u1", "username": "alice"},
]}

kc_groups := {"http://kc:8080/admin/realms/corp/users/u1/groups?briefRepresentation=true": [
	{"id": "g1", "name": "ABC", "path": "/TENANT/ABC"},
	{"id": "g2", "name": "A1000", "path": "/SEC/A1000"},
]}

token_url := "http://kc:8080/realms/corp/protocol/openid-connect/token"

mock_kc(req) := {"status_code": 200, "body": {"access_token": "tok"}} if {
	req.url == token_url
	req.method == "POST"
	req.raw_body == "grant_type=client_credentials&client_id=reader&client_secret=s3cr%26t"
	req.force_cache_duration_seconds == 240
}

mock_kc(req) := {"status_code": 200, "body": kc_users[req.url]} if {
	req.headers.Authorization == "Bearer tok"
	kc_users[req.url]
}

mock_kc(req) := {"status_code": 200, "body": kc_groups[req.url]} if {
	req.headers.Authorization == "Bearer tok"
	kc_groups[req.url]
}

mock_kc(req) := {"status_code": 200, "body": []} if {
	startswith(req.url, "http://kc:8080/admin/realms/corp/users?")
	not kc_users[req.url]
}

mock_token_fail(_) := {"status_code": 401, "body": {"error": "unauthorized_client"}}

mock_transport_fail(_) := {"status_code": 0, "error": {"code": "request_error"}}

test_from_groups_basic if {
	identity.from_groups(["/TENANT/ABC", "/SEC/A2000", "/SEC/A1000", "/ROLE/TENANT_ADMIN"]) == {
		"tenant": "ABC",
		"sec_levels": ["A1000", "A2000"],
		"roles": ["TENANT_ADMIN"],
	}
}

test_from_groups_ignores_garbage if {
	identity.from_groups(["/TENANT/ABC", "/SEC/A100", "/SEC/B1000", "/other"]).sec_levels == []
}

test_from_groups_no_tenant_invalid if not identity.from_groups(["/SEC/A1000"])

test_from_groups_two_tenants_invalid if not identity.from_groups(["/TENANT/ABC", "/TENANT/XYZ"])

test_from_groups_platform_admin_no_tenant if {
	identity.from_groups(["/ROLE/PLATFORM_ADMIN"]) == {"tenant": null, "sec_levels": [], "roles": ["PLATFORM_ADMIN"]}
}

test_from_groups_platform_admin_two_tenants if {
	identity.from_groups(["/TENANT/ABC", "/TENANT/XYZ", "/ROLE/PLATFORM_ADMIN"]).tenant == null
}

test_local_account if {
	i := identity.for_request({"listenerName": "LOCAL", "principal": {"name": "local-abc-batch"}})
	i == {"tenant": "ABC", "sec_levels": ["A1000", "A2000"], "roles": []}
}

test_local_unknown if not identity.for_request({"listenerName": "LOCAL", "principal": {"name": "nobody"}})

test_local_ignores_claims if {
	not identity.for_request({"listenerName": "LOCAL", "principal": {"name": "alice", "claims": {"groups": ["/TENANT/ABC"]}}})
}

test_internal_no_identity if {
	not identity.for_request({"listenerName": "INTERNAL", "principal": {"name": "admin"}})
}

test_oidc_token_claims if {
	i := identity.for_request({"listenerName": "OIDC", "principal": {"name": "alice", "claims": {"groups": ["/TENANT/ABC", "/SEC/A1000"]}}}) with data.identity.env as env_claims
	i.tenant == "ABC"
}

test_oidc_token_claims_missing if {
	not identity.for_request({"listenerName": "OIDC", "principal": {"name": "alice"}}) with data.identity.env as env_claims
}

test_oidc_keycloak_api if {
	i := identity.for_request({"listenerName": "OIDC", "principal": {"name": "alice"}}) with data.identity.env as env_kc
		with http.send as mock_kc
	i == {"tenant": "ABC", "sec_levels": ["A1000"], "roles": []}
}

test_oidc_keycloak_ignores_claims if {
	not identity.for_request({"listenerName": "OIDC", "principal": {"name": "ghost", "claims": {"groups": ["/TENANT/ABC", "/SEC/A1000"]}}}) with data.identity.env as env_kc
		with http.send as mock_kc
}

test_oidc_keycloak_user_not_found if {
	not identity.for_request({"listenerName": "OIDC", "principal": {"name": "ghost"}}) with data.identity.env as env_kc
		with http.send as mock_kc
}

test_oidc_keycloak_token_failure if {
	not identity.for_request({"listenerName": "OIDC", "principal": {"name": "alice"}}) with data.identity.env as env_kc
		with http.send as mock_token_fail
}

test_oidc_keycloak_transport_failure if {
	not identity.for_request({"listenerName": "OIDC", "principal": {"name": "alice"}}) with data.identity.env as env_kc
		with http.send as mock_transport_fail
}

test_oidc_unknown_mode if {
	not identity.for_request({"listenerName": "OIDC", "principal": {"name": "alice", "claims": {"groups": ["/TENANT/ABC"]}}}) with data.identity.env as {"IDENTITY_MODE": "bogus"}
}
