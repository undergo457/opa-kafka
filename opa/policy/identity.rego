# Resolves the normalised identity {tenant, sec_levels, roles} of a principal.
#
# Public API:
#   identity.from_groups(groups)  -> {tenant, sec_levels, roles}  (undefined if invalid)
#   identity.for_request(ctx)     -> identity for an authorizer requestContext
#                                    (LOCAL: data file, OIDC: token claims or Keycloak API)
#   identity.keycloak_groups(username) -> array of group paths (keycloak-api mode)
package identity

import rego.v1

# Environment access is isolated in a rule so tests can override it with `with`.
env := opa.runtime().env

# tenant is null for a PLATFORM_ADMIN that has no (or more than one) tenant group.
from_groups(groups) := ident if {
	tenants := {t |
		some g in groups
		m := regex.find_all_string_submatch_n(`^/TENANT/([^/]+)$`, g, 1)
		t := m[0][1]
	}
	levels := {l |
		some g in groups
		m := regex.find_all_string_submatch_n(`^/SEC/(A[0-9]{4})$`, g, 1)
		l := m[0][1]
	}
	roles := {r |
		some g in groups
		m := regex.find_all_string_submatch_n(`^/ROLE/([^/]+)$`, g, 1)
		r := m[0][1]
	}
	valid_tenancy(count(tenants), roles)
	ident := {
		"tenant": single_tenant(tenants),
		"sec_levels": sort(levels),
		"roles": sort(roles),
	}
}

valid_tenancy(1, _)

valid_tenancy(_, roles) if "PLATFORM_ADMIN" in roles

single_tenant(tenants) := t if {
	count(tenants) == 1
	some t in tenants
}

single_tenant(tenants) := null if count(tenants) != 1

# ---- LOCAL listener: data file only ----

local_identity(name) := ident if {
	acct := data.local_accounts[name]
	roles := object.get(acct, "roles", [])
	tenant := object.get(acct, "tenant", null)
	valid_local(tenant, roles)
	ident := {
		"tenant": tenant,
		"sec_levels": object.get(acct, "sec_levels", []),
		"roles": roles,
	}
}

valid_local(tenant, _) if is_string(tenant)

valid_local(_, roles) if "PLATFORM_ADMIN" in roles

# ---- OIDC listener ----

oidc_groups(ctx) := ctx.principal.claims.groups if env.IDENTITY_MODE == "token-claims"

oidc_groups(ctx) := keycloak_groups(ctx.principal.name) if env.IDENTITY_MODE == "keycloak-api"

for_request(ctx) := local_identity(ctx.principal.name) if ctx.listenerName == "LOCAL"

for_request(ctx) := from_groups(oidc_groups(ctx)) if ctx.listenerName == "OIDC"

# Requests the broker forwards to the KRaft controller (CreateTopics, AlterConfigs,
# DescribeQuorum, ...) are re-authorized there with the original principal but
# listenerName CONTROLLER, so the source listener is unknown. Local account names
# take precedence; they must not collide with corporate usernames.
for_request(ctx) := local_identity(ctx.principal.name) if ctx.listenerName == "CONTROLLER"

for_request(ctx) := from_groups(oidc_groups(ctx)) if {
	ctx.listenerName == "CONTROLLER"
	not data.local_accounts[ctx.principal.name]
}

# ---- Keycloak Admin API lookups ----

kc_base := sprintf("%s/realms/%s", [env.KEYCLOAK_URL, env.KEYCLOAK_REALM])

kc_admin := sprintf("%s/admin/realms/%s", [env.KEYCLOAK_URL, env.KEYCLOAK_REALM])

kc_token := resp.body.access_token if {
	resp := http.send({
		"method": "POST",
		"url": sprintf("%s/protocol/openid-connect/token", [kc_base]),
		"headers": {"Content-Type": "application/x-www-form-urlencoded"},
		"raw_body": sprintf("grant_type=client_credentials&client_id=%s&client_secret=%s", [
			urlquery.encode(env.OPA_READER_CLIENT_ID),
			urlquery.encode(env.OPA_READER_CLIENT_SECRET),
		]),
		"force_cache": true,
		"force_cache_duration_seconds": 240,
		"raise_error": false,
		"timeout": "5s",
	})
	resp.status_code == 200
	is_string(resp.body.access_token)
}

kc_get(url, ttl) := resp.body if {
	resp := http.send({
		"method": "GET",
		"url": url,
		"headers": {"Authorization": sprintf("Bearer %s", [kc_token])},
		"force_cache": true,
		"force_cache_duration_seconds": ttl,
		"raise_error": false,
		"timeout": "5s",
	})
	resp.status_code == 200
}

keycloak_user_id(name) := id if {
	users := kc_get(sprintf("%s/users?username=%s&exact=true", [kc_admin, urlquery.encode(name)]), 30)
	some u in users
	lower(u.username) == lower(name)
	id := u.id
}

keycloak_groups(name) := paths if {
	id := keycloak_user_id(name)
	groups := kc_get(sprintf("%s/users/%s/groups?briefRepresentation=true", [kc_admin, urlquery.encode(id)]), 30)
	paths := [g.path | some g in groups]
}
