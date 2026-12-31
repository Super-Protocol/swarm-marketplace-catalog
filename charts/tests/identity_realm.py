#!/usr/bin/env python3
"""organization-identity: what the bootstrap makes of the client, read from the script as rendered.

    helm template … organization-identity | charts/tests/identity_realm.py

The access token is the bearer credential the Cohort Agent dashboard forwards to the node on
every console request, and ADR-010 §3.3 fixes what it may carry: the subject, the roles, the
audience, `auth_time` and the username the node records as the actor — no e-mail, no name. The
bootstrap script is a ConfigMap and attested in full, so this reads the bytes a deployment applies
and checks the five places that decide it:

1. the client is **not full-scope** (otherwise every role a person holds — `realm-management`
   for someone who also administers the realm — reaches the token), and the script maps exactly
   the chart's roles into its scope;
2. the script removes the `email` and `profile` default scopes and keeps exactly `basic`,
   `roles`, `acr` and `web-origins`;
3. of the client's own mappers, only `roles`, the audience and the username write into the
   access token; the e-mail goes to the ID token and userinfo only;
4. the OTP subflow's shape is read back and asserted on every run (ADR-010 §1.2);
5. every `$VAR` interpolated into a JSON string goes through `js()`.
"""
from __future__ import annotations

import json
import re
import sys

import yaml

ACCESS = {"roles": "oidc-usermodel-realm-role-mapper", "audience": "oidc-audience-mapper", "username": "oidc-usermodel-attribute-mapper"}


def main() -> int:
    script = None
    for doc in yaml.safe_load_all(sys.stdin.read()):
        if isinstance(doc, dict) and doc.get("kind") == "ConfigMap" and doc["metadata"]["name"] == "idp-bootstrap":
            script = doc["data"]["bootstrap.sh"]
    if script is None:
        print("the render carries no idp-bootstrap ConfigMap")
        return 1
    problems: list[str] = []

    if '"fullScopeAllowed": false' not in script:
        problems.append("the client is full-scope: every role a person holds reaches the token")
    if 'clients/$CID/scope-mappings/realm' not in script or '<<< "$ROLES"' not in script:
        problems.append("the script does not map the chart's roles into the client's scope")

    if not re.search(r"for S in email profile; do", script):
        problems.append("the script does not remove the email and profile default scopes")
    kept = re.search(r"for S in ([a-z -]+); do\n\s+if \[ -n \"\$\(scope_id \"clients/\$CID/default-client-scopes\"", script)
    if not kept or set(kept.group(1).split()) != {"basic", "roles", "acr", "web-origins"}:
        problems.append(f"the kept default scopes are {kept.group(1) if kept else 'not found'}, not basic roles acr web-origins")

    mappers = {}
    for name, body in re.findall(r'mapper (\w+) "\$\(cat <<JSON\n(.*?)\nJSON', script, re.S):
        mappers[name] = json.loads(re.sub(r'"\$\(js "\$\w+"\)"', '"x"', body))
    for name, m in mappers.items():
        cfg = m.get("config", {})
        if cfg.get("access.token.claim") == "true":
            if ACCESS.get(name) != m.get("protocolMapper"):
                problems.append(f"mapper {name!r} ({m.get('protocolMapper')}) writes into the access token")
            if name == "username" and (cfg.get("user.attribute"), cfg.get("claim.name")) != ("username", "preferred_username"):
                problems.append("the username mapper does not write preferred_username from the username")
    if set(ACCESS) - {n for n, m in mappers.items() if m.get("config", {}).get("access.token.claim") == "true"}:
        problems.append(f"the access token misses one of {sorted(ACCESS)}")
    email = mappers.get("email", {}).get("config", {})
    if (email.get("id.token.claim"), email.get("access.token.claim"), email.get("userinfo.token.claim")) != ("true", "false", "true"):
        problems.append("the e-mail is not ID-token and userinfo only")

    if "is not role condition + OTP Form, both required" not in script:
        problems.append("the OTP subflow's shape is not asserted after it is edited")

    for line in script.splitlines():
        for var in re.findall(r'(?<!js )"\$\{?([A-Z_]+)', line):
            if line.lstrip().startswith('"') and ":" in line and var not in {"REDIRECTS", "ORIGINS", "LOGOUT"}:
                problems.append(f"${var} is interpolated into JSON without js(): {line.strip()}")

    if problems:
        print("\n".join(problems))
        return 1
    print("  ok    client not full-scope, roles mapped; scopes basic acr roles web-origins; access token = roles + audience + preferred_username; OTP subflow asserted; JSON values escaped")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
