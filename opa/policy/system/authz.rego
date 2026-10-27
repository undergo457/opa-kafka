# OPA server API authorization (--authorization=basic). Only the decision endpoints
# used by Kafka and AKHQ are reachable; everything else (data, policies, env with the
# Keycloak client secret) is denied.
package system.authz

import rego.v1

default allow := false

allow if {
	input.method == "POST"
	input.path in [
		["v1", "data", "kafka", "authz", "allow"],
		["v1", "data", "kafka", "authz", "decision"],
		["v0", "data", "akhq", "claims"],
	]
}

allow if {
	input.method == "GET"
	input.path[0] == "health"
}
