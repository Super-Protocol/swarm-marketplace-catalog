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
| Claims | default client scopes `basic` (`sub`, `auth_time`), `roles`, `acr`, `web-origins`; no `email` or `profile` scope. Client mappers: `preferred_username` (from the username) in every token and userinfo — the name the node records as the actor, and the display name; the e-mail in the ID token and userinfo only. No `name`, `given_name` or `family_name` anywhere (ADR-010 §3.3) |
| Scope | the client is not full-scope and maps exactly the three roles, so `roles` and `realm_access.roles` hold only `officer`, `operator`, `viewer` — no `default-roles-<realm>`, `offline_access`, `uma_authorization`, and no `resource_access` |
| Second factor | `officerSecondFactor` (default on): an officer signs in with a password and a TOTP code, and enrolls an authenticator at the first sign-in; operators and viewers use a password alone. **`acr` reads `"1"` after an OTP sign-in too** — the realm maps no levels of authentication in 0.1.2, so `acr` is not a second-factor signal (ADR-010 Q24) |
| First officer | `firstOfficer.{username,email,password}` (all or none): created once with the `officer` role, `UPDATE_PASSWORD` and `CONFIGURE_TOTP` required, the password temporary; a later run only re-grants the role |
| Test users | `officer`, `operator`, `viewer`, each holding the role of its name, email `<role>@<realm>.invalid`, when `testUsersEnabled` (default on) |

The `roles` claim and `realm_access.roles` hold only the three names: the client is not
full-scope and maps exactly the chart's roles, so Keycloak's own defaults (`default-roles-<realm>`,
`offline_access`, `uma_authorization`) and every client role stay out of the tokens. A resource
server still maps the three names it knows and ignores anything else.

Realm policy: self-registration and password reset off, brute-force protection on (10 failures),
password policy `length(12) and notUsername`, access tokens 5 minutes, SSO idle 30 minutes and
max 10 hours, refresh tokens single-use.

## The bootstrap

`templates/bootstrap.yaml` runs `kcadm.sh` from the Keycloak image against the in-namespace
service. Every step is create-or-update, so a reconfigure that changes the origins, the display
name or the client secret re-runs it and converges the realm without touching what an
administrator added by hand. It finishes by reading the realm's discovery document and fails
unless the issuer is exactly `https://<hostname>/realms/<realm>`.

**The officer's second factor.** The realm's browser flow is `browser-officer-otp`, a copy of
Keycloak's `browser` flow in which the *Browser - Conditional OTP* subflow is gated by
*Condition - user role* = `officer` (in place of *Condition - user configured*), with *OTP Form*
required. An officer who has no authenticator is therefore sent to *Mobile Authenticator Setup*
at the next sign-in, and asked for a code at every sign-in after that. The copy is made once;
each run restores the condition and the requirements if an administrator changed them, reads the
subflow back and fails unless it is exactly the role condition and the OTP Form, both required,
and binds
the flow — or Keycloak's own `browser` flow when `officerSecondFactor` is off. The switch lives in
the attested `idp-bootstrap-policy` ConfigMap, so a deployment with it off publishes a different
digest from the one the listing declares. What the evidence attests is what the bootstrap
converges to; a master-realm administrator can still change the realm afterwards until the next
run.

**Enrolling the test officer.** Sign in as `officer` with the password from the deployment's
credentials. Keycloak shows a QR code; scan it with any TOTP app (or open *Unable to scan?* and
type the key in), enter the six-digit code and a device name, and the sign-in completes. A
script does the same by reading the key from *Unable to scan?* and computing the code (RFC 6238,
SHA-1, 6 digits, 30 s). To start again, delete the officer's *OTP* credential under *Users →
officer → Credentials* in the admin console; the next sign-in enrolls anew.

The script is a ConfigMap and is attested in full. Everything that differs per deployment —
realm name, hostname, origins, every password — reaches it from a Secret. Jobs are not collected
into evidence.

**When it runs again.** The Job's name is a hash of the chart version and the non-secret inputs
(hostname, realm, client id, origins, roles, which test users exist, the second-factor switch),
so changing any of them makes a new Job and the old one is pruned. Its pod template carries
`checksum/bootstrap-env`, a hash over the admin password, the client secret, the display name and
the test users' passwords — the generated admin password makes it a salted hash, so the
manifest, which travels in clear, carries no bare hash of any one secret. The cloud applies over
a completed Job with an unchanged template and leaves it alone; a changed template is refused as
immutable, and the cloud then deletes and re-creates the Job. So any reconfigure that changes
what the realm should look like re-runs the bootstrap, and one that changes nothing does not.

## Evidence

Two renders for two organizations differ only in Secrets, in the Job's name and
`checksum/bootstrap-env` annotation (Jobs are not collected), in the Ingress host
and in the vendored StatefulSet's `checksum/configmap-env-vars` (Helm hashes the env ConfigMap
with its namespace in it). The last two are excluded by `swarm.io/exclude-evidence-fields`
annotations and by the listing's `evidence.exclude`. The vendored chart's own Secrets are not
used — the admin password and the database password come from Secrets this chart renders — so
its `checksum/secrets` annotation is not emitted; and its distributed cache is off (one
replica), so no jgroups query naming the namespace is written into the env ConfigMap.

## Operations

**Backup.** The realm, its signing keys, every user and every credential live in PostgreSQL
(`idp-postgresql`, volume `data`), so the backup is a database dump, taken in an unpublished
window (a published cluster space allows no exec; an unpublished one hands its owner a
namespace kubeconfig through the cloud's `clusterSpace { kubeConfig }`):

    kubectl exec idp-postgresql-0 -- pg_dump -U keycloak -d keycloak -Fc > keycloak.dump

The dump holds the realm's private keys and every password hash, so it is a secret. A partial
export from the admin API (`POST <host>/admin/realms/<realm>/partial-export`) is not a backup: it
carries realm settings, roles, clients and mappers with secrets masked, and no users and no keys.

**Restore.** Measured on SUP-1397 (cohort-rec-a, 2026-12-31): a dump of a live deployment
restored onto a fresh deployment of this chart on the same cloud — Keycloak scaled to zero,
`pg_restore --clean --if-exists --no-owner`, Keycloak scaled back — published the source's JWKS
unchanged, the same RS256 and RSA-OAEP `kid`s, with the source's users; 139 s from scale-down to a
ready Keycloak. So a restored realm verifies every token the source signed, under the issuer of
whichever hostname the restored deployment answers on. The dump also brings the source's
master-realm `admin` password and the client secret: afterwards the target accepted the source's
admin password and refused its own. Create the target with the source's `adminPassword` and
`clientSecret` typed in rather than generated (or reconfigure it with them before the next
bootstrap run), or the next bootstrap cannot sign in. Without a dump, a new deployment with the
same hostname, realm and client secret is the same issuer with new signing keys: tokens minted
before it are refused, which is the right failure, and the bootstrap re-creates the realm, roles,
client and test users on its own.

**After a VM boot empties the volume, or to re-run the bootstrap.** `unpublish → reconfigure →
publish`. Unpublishing deletes the workloads — StatefulSets, pods, Jobs — and keeps the volumes;
the reconfigure (the same parameters will do) applies them again, so Keycloak, PostgreSQL and the
bootstrap Job come back and the Job converges the realm. Measured on SUP-1397: 285 s from the
reconfigure to a completed bootstrap. `unpublish → publish` alone does **not** do it on the
recording clouds' build: the space came back published with no pods and no endpoints, and the
issuer answered 404 until the reconfigure.

**Rotation.** Signing keys: add a new RSA key provider in the realm with a higher priority, keep
the old one active until the last tokens it signed have expired (5 minutes for access tokens),
then disable it; JWKS publishes both while both are active. Client secret, display name,
test-user passwords: reconfigure with the new value — the bootstrap re-runs (see *When it runs
again*) and updates the realm; a blank sensitive field on reconfigure means keep. The `admin`
password: change it in the admin console *and* reconfigure with the same value, since the
bootstrap signs in with the deployment's parameter (and Keycloak takes `KC_BOOTSTRAP_ADMIN_*`
only when the master realm is first created).
