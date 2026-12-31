# organization-identity

An organization's own OpenID Connect provider, deployed beside the application it signs people
in to. Keycloak 26.1 (the vendored Bitnami chart, the image `conversational-analyst-identity`
was measured on), a PostgreSQL of its own, an Ingress on the issuer hostname, and a bootstrap
Job that converges one realm. Listing: `apps/organization-identity`.

## What a deployment gives an application

| | |
|---|---|
| Issuer | `https://<hostname>/realms/<realm>` |
| Discovery | `<issuer>/.well-known/openid-configuration` |
| Signing keys | `<issuer>/protocol/openid-connect/certs` (RS256) |
| Client | `client.id` (default `cohort-agent`), confidential, Authorization Code only, PKCE `S256` required, no implicit flow, no password grant, no service account |
| Redirects | `<origin>/*` for each of `client.origins`; also `http://localhost:*` and `http://127.0.0.1:*` when `client.allowLocalhost` |
| Roles | realm roles `officer`, `operator`, `viewer`, as a flat `roles` array in the ID token, the access token, userinfo and introspection |
| Audience | the access token's `aud` includes the client id |
| Test users | `officer`, `operator`, `viewer`, each holding the role of its name, email `<role>@<realm>.invalid` |

The `roles` claim also carries Keycloak's own defaults (`default-roles-<realm>`,
`offline_access`, `uma_authorization`). A resource server maps the three names it knows and
ignores the rest.

Realm policy: self-registration and password reset off, brute-force protection on (10 failures),
password policy `length(12) and notUsername`, access tokens 5 minutes, SSO idle 30 minutes and
max 10 hours, refresh tokens single-use.

## The bootstrap

`templates/bootstrap.yaml` runs `kcadm.sh` from the Keycloak image against the in-namespace
service. Every step is create-or-update, so a reconfigure that changes the origins, the display
name or the client secret re-runs it and converges the realm without touching what an
administrator added by hand. It finishes by reading the realm's discovery document and fails
unless the issuer is exactly `https://<hostname>/realms/<realm>`.

The script is a ConfigMap and is attested in full. Everything that differs per deployment —
realm name, hostname, origins, every password — reaches it from a Secret. The Job's name is a
hash of the non-secret inputs, and Jobs are not collected into evidence.

## Evidence

Two renders for two organizations differ only in Secrets, in the Job name, in the Ingress host
and in the vendored StatefulSet's `checksum/configmap-env-vars` (Helm hashes the env ConfigMap
with its namespace in it). The last two are excluded by `swarm.io/exclude-evidence-fields`
annotations and by the listing's `evidence.exclude`. The vendored chart's own Secrets are not
used — the admin password and the database password come from Secrets this chart renders — so
its `checksum/secrets` annotation is not emitted; and its distributed cache is off (one
replica), so no jgroups query naming the namespace is written into the env ConfigMap.

## Operations

**Backup.** The realm and every user live in PostgreSQL (`idp-postgresql`, volume `data`). A
published cluster space allows no exec, so a backup is taken either from Keycloak's admin API —
`POST <host>/admin/realms/<realm>/partial-export?exportClients=true&exportGroupsAndRoles=true`
with a master-realm admin token, which carries realm settings, roles, clients and mappers with
client secrets masked, and no users — or, for users and credentials, from the admin console's
user pages or a `kc.sh export` during an unpublished window. The bootstrap reproduces the realm,
roles, client and test users from the deployment's parameters on its own, so a lost volume
loses only what people did after the deployment.

**Restore.** A new deployment with the same hostname, realm and client secret is the same issuer
with new signing keys: tokens minted before it are refused, which is the right outcome. A
partial export is imported through the admin console (*Realm settings → Action → Partial import*).

**Rotation.** Signing keys: add a new RSA key provider in the realm with a higher priority, keep
the old one active until the last tokens it signed have expired (5 minutes for access tokens),
then disable it; JWKS publishes both while both are active. Client secret: reconfigure with a new
`clientSecret` — the bootstrap re-runs and updates it. Test-user and admin passwords: the admin
console, since a blank sensitive field on reconfigure means keep.
