package system.authz_test

import rego.v1

import data.system.authz

test_decision_endpoints_allowed if {
	authz.allow with input as {"method": "POST", "path": ["v1", "data", "kafka", "authz", "allow"]}
	authz.allow with input as {"method": "POST", "path": ["v0", "data", "akhq", "claims"]}
	authz.allow with input as {"method": "GET", "path": ["health"]}
}

test_everything_else_denied if {
	not authz.allow with input as {"method": "GET", "path": ["v1", "data", "identity", "env"]}
	not authz.allow with input as {"method": "POST", "path": ["v1", "data"]}
	not authz.allow with input as {"method": "GET", "path": ["v1", "policies"]}
	not authz.allow with input as {"method": "PUT", "path": ["v1", "data", "local_accounts"]}
}
