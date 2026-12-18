#!/usr/bin/env python3
"""
Every route the router API serves is either published by the chart's Ingress or
kept off it on purpose — and this file says which.

A controller is tested in-process and against a local container, where every
path answers. A marketplace deployment is reached through the chart's Ingress,
which routes a list of prefixes and answers 404 itself for anything else. So a
controller mounted under a prefix nobody added to `ingress.paths` passes every
test the router has and is unreachable on every deployment: the data
export/import (`/admin/data`) and the invitation codes CSV
(`/admin/invite-codes`) shipped that way in chart 0.11.0, with the screens and
the buttons in place and nothing behind them (SUP-275).

No golden can say that — the Ingress rendered exactly what the values asked
for. What was missing is the other side of the comparison, so it is written
down here: ROUTES is every route the API mounts at the build the chart pins,
and whether a client outside the cluster calls it. The check renders the chart
as the listing deploys it and requires that

  - every published route is matched by an Ingress path, the way ingress-nginx
    matches a `Prefix` path — element by element, so `/admin` carries
    `/admin/data/export` and does not carry `/administrator`;
  - no internal route is;
  - every Ingress path carries at least one route, so the list stays a decision
    rather than a leftover;
  - the listing does not replace the list, because then the chart's is not the
    one that deploys.

The router's source is not in this repository, so ROUTES is a copy and a copy
drifts. Bumping the API image is the moment it does: run this against a
checkout of the build being pinned, and a controller route ROUTES does not
name fails the check instead of shipping unrouted —

    charts/tests/api_routes.py
    ROUTER_SRC=../confidential-router charts/tests/api_routes.py

That scan reads the source as text, so what it can read is a limit worth
writing down. It understands a route decorator whose argument is empty, one
inline string, or an array of them, and a `const NAME = 'path'` a decorator
names instead of spelling out:

    @Controller()  @Get('export')  @Post([CONSOLE_EVENTS_PATH, 'v1/legacy'])

It does not evaluate anything else — a template literal, a concatenation, a
computed path, a name two files define differently, a function-local constant,
an argument carrying a nested call. None of those is skipped: every
`@Controller`/`@Get`/`@Post`/… it finds and cannot read is a failure naming the
file and line, because a route this file does not see reads as `ok`, and that is
the one answer it must never give wrongly. `@Post([A, B])` was exactly that miss
until SUP-482: the console ingest moved to `/v1/console-events` in SUP-463 and
the scan kept reporting every route named.

Routes are read from `*.controller.ts` under `apps/router-api/src`, which is
this repository's expectation and not Nest's requirement, so that name is
checked rather than trusted: a `@Controller` under any other name in that tree
is reported the same way. The directory is the scan's edge and not checked —
a controller in `libs/` that `router-api` imported would mount and would not be
read here. Nothing outside `apps/router-api/src` declares one in the build this
chart pins. Tests are left out throughout, since nothing a `*.spec.ts` declares
is mounted by a deployment.

Reporting a `@Controller` the route read would have missed is deliberately
blunt: prose that writes the decorator with its call — a JSDoc line in a file
that is not a controller — fails the scan too. A failure naming a file is the
cheap mistake to make here; the one this file exists to prevent is the silent
pass.
"""

import os
import pathlib
import re
import subprocess
import sys

import yaml

CHART = "confidential-router-api"
# What the listing renders with its form left as it arrives.
CASE = "api-external-only"
LISTING = "apps/confidential-router/app.yaml"

PUBLISHED, INTERNAL = "published", "internal"

# (method, route, audience, who calls it) — router-api at `main-334a319`, the
# build listing 0.21.0 pins.
# `:name` and `*name` are Nest's parameter and wildcard segments.
ROUTES = [
    # Not controllers: mounted in `bootstrap.ts` and by the GraphQL module.
    ("ALL", "/auth/*path", PUBLISHED, "Better Auth and the emailed-code sign-in, from the browser"),
    ("POST", "/graphql", PUBLISHED, "the console's data layer"),
    ("GET", "/docs", INTERNAL, "Swagger"),
    # Controllers.
    ("GET", "/health", INTERNAL, "the kubelet's probes"),
    ("POST", "/v1/chat/completions", PUBLISHED, "API clients"),
    ("POST", "/v1/completions", PUBLISHED, "API clients"),
    ("POST", "/v1/embeddings", PUBLISHED, "API clients"),
    # The fourth OpenAI route (SUP-1128), and the one `/v1` body that is not
    # JSON: `multipart/form-data` under its own 25 MiB ceiling, mounted ahead of
    # the `/v1` JSON parser. Published for the same reason the other three are —
    # an OpenAI SDK calls it directly — and it is why `proxy-body-size: 30m` on
    # the Ingress is load-bearing rather than generous: below the router's own
    # ceiling, nginx answers the oversized upload with its own 413 and the client
    # never sees the OpenAI error shape.
    ("POST", "/v1/audio/transcriptions", PUBLISHED, "API clients"),
    ("ALL", "/v1/*path", PUBLISHED, "API clients — the OpenAI-shaped 404"),
    ("GET", "/v1/models", PUBLISHED, "API clients"),
    ("GET", "/v1/models/*id", PUBLISHED, "API clients"),
    ("GET", "/v1/generation", PUBLISHED, "API clients"),
    ("GET", "/v1/evidence", PUBLISHED, "anyone verifying the deployment"),
    ("GET", "/v1/evidence/:endpoint", PUBLISHED, "anyone verifying the deployment"),
    ("GET", "/v1/invites/:code", PUBLISHED, "the landing page"),
    ("POST", "/v1/console-events", PUBLISHED, "the console and the landing page (SUP-463)"),
    # The path the ingest answered before SUP-463, kept by the pinned build for
    # one release so a console served from a cache still reaches it. It goes
    # when the build that stops serving it is pinned.
    ("POST", "/v1/analytics/events", PUBLISHED, "the console and the landing page — superseded by /v1/console-events"),
    ("POST", "/v1/webhooks/typeform", PUBLISHED, "Typeform"),
    # The mail provider's delivery notifications (SUP-551). The code has been in
    # every build since confidential-router#173 and the key that turns it on
    # arrived with chart 0.15.0 / listing 0.20.0; this list is where it should
    # have been named then, and was not.
    ("POST", "/v1/webhooks/resend", PUBLISHED, "the mail provider's delivery notifications"),
    ("POST", "/billing/stripe/webhook", PUBLISHED, "Stripe"),
    ("GET", "/billing/manual/complete", PUBLISHED, "the manual provider's checkout return link"),
    ("GET", "/activity/generations.csv", PUBLISHED, "the Logs screen's CSV download"),
    ("GET", "/exports/evidence.zip", PUBLISHED, "a signed link that may be handed on"),
    # The operator health document (SUP-479), which SUP-879 taught to say when a
    # deployment can serve no models at all. Published: an operator reads it
    # from outside the cluster, and a `401` without auth is how they know the
    # route is there. Named here from listing 0.21.0 — it has been mounted since
    # the build 0.19.6 pinned, and this copy did not say so.
    ("GET", "/admin/health", PUBLISHED, "an operator, and whoever is verifying a train"),
    ("GET", "/admin/data/export", PUBLISHED, "the console's Export & import screen (SUP-271)"),
    ("POST", "/admin/data/import", PUBLISHED, "the console's Export & import screen (SUP-271)"),
    ("GET", "/admin/invite-codes/export.csv", PUBLISHED, "the Codes tab's Export CSV (SUP-272)"),
    ("POST", "/admin/invite-codes/import", PUBLISHED, "the Codes tab's Import CSV (SUP-272)"),
]


def elements(path: str) -> list[str]:
    return [part for part in path.split("/") if part]


def concrete(route: str) -> str:
    """A request path the route answers: each parameter segment filled in."""
    return "/" + "/".join(part.lstrip(":*") if part[:1] in ":*" else part for part in elements(route))


def carries(prefix: str, path: str) -> bool:
    """Whether a `pathType: Prefix` Ingress path matches a request path."""
    want, have = elements(prefix), elements(path)
    return have[: len(want)] == want


def ingress_paths() -> list[str]:
    output = subprocess.run(
        ["helm", "template", "cr", f"charts/{CHART}", "--namespace", "confidential-router",
         "--values", f"charts/tests/cases/{CASE}.yaml"],
        capture_output=True, text=True, check=True,
    ).stdout
    ingresses = [d for d in yaml.safe_load_all(output)
                 if d and d["kind"] == "Ingress" and d["metadata"]["name"] == CHART]
    if len(ingresses) != 1:
        sys.exit(f"  FAIL  {CHART} renders {len(ingresses)} Ingress/{CHART}, expected one")
    paths = []
    for rule in ingresses[0]["spec"].get("rules") or []:
        for entry in (rule.get("http") or {}).get("paths") or []:
            if entry.get("pathType") != "Prefix":
                sys.exit(f"  FAIL  {entry['path']} is pathType {entry.get('pathType')}; this check reads Prefix")
            paths.append(entry["path"])
    return paths


def listing_overrides() -> list[str]:
    """Where the listing sets `ingress.paths` itself, if anywhere."""
    with open(LISTING, encoding="utf-8") as handle:
        definition = yaml.safe_load(handle)
    found = []
    for component in definition["components"]:
        if component["source"].get("chart") != CHART:
            continue
        values = (component.get("deployment") or {}).get("values") or {}
        if "paths" in ((values.get("base") or {}).get("ingress") or {}):
            found.append("values.base.ingress.paths")
        for patch in values.get("patches") or []:
            if patch.get("path", "").startswith("/ingress/paths"):
                found.append(f"a patch on {patch['path']}")
    return found


# Every route decorator, with its argument captured whole rather than matched.
# `[^)]*` stops at the first `)`, so an argument this scan does not expect — a
# nested call, anything multi-line that closes elsewhere — arrives here
# unparsed and is reported, instead of the decorator matching nothing and the
# route disappearing.
DECORATOR = re.compile(r"@(Controller|Get|Post|Put|Patch|Delete|All|Head|Options|Search)\(([^)]*)\)")
# A path a decorator names by identifier: `export const CONSOLE_EVENTS_PATH = 'v1/console-events'`.
# Anchored at the left margin, because a `const` a decorator can name is one at
# the top of a module and nothing indented is: a function-local name that
# collided with a real one would make the real one ambiguous.
CONSTANT = re.compile(
    r"^(?:export\s+)?const\s+([A-Za-z_$][\w$]*)\s*(?::[^=]+)?=\s*(['\"])([^'\"\n]*)\2\s*(?:as\s+const\s*)?;?\s*$",
    re.MULTILINE,
)
STRING = re.compile(r"^(['\"])([^'\"]*)\1$")
# A controller this scan would not read, because routes are read from
# `*.controller.ts` and Nest does not require that name. The call is in the
# pattern because `@Controller` is a decorator factory and a real one always has
# it — not as a filter on prose, which it is not: a JSDoc line writing
# `@Controller()` fails this too. That is the accepted cost, and the cheaper
# mistake: the report names the file, where the failure this guards against
# names nothing at all.
CONTROLLER = re.compile(r"@Controller\s*\(")

# Routes are read from these; the rest of the checkout is read for the two
# things that would otherwise pass unseen — a constant a decorator names, and a
# controller under another name.
CONTROLLERS, TESTS = "*.controller.ts", ".spec.ts"


def router_sources(source: pathlib.Path) -> list[pathlib.Path]:
    """Every file in a router checkout this scan reads.

    Tests are left out throughout: a fixture is free to declare a controller of
    its own and to reuse a name a route's path happens to have, and nothing a
    test declares is mounted by the deployment.
    """
    return sorted(path for path in source.rglob("*.ts") if not path.name.endswith(TESTS))


def string_constants(source: pathlib.Path) -> dict[str, str | None]:
    """Module-level string constants in a router checkout, by name.

    A name two files define differently maps to None: which one a decorator
    meant is not a question a text scan may answer by picking.
    """
    values: dict[str, str | None] = {}
    for file in router_sources(source):
        for name, _, value in CONSTANT.findall(file.read_text(encoding="utf-8")):
            if name in values and values[name] != value:
                values[name] = None
            else:
                values.setdefault(name, value)
    return values


def declared_paths(argument: str, constants: dict[str, str | None]) -> list[str] | None:
    """The paths one route decorator declares, or None if it cannot be read.

    Nest takes a single path or an array of them, written inline or named by a
    constant: `()`, `('v1/models')`, `([CONSOLE_EVENTS_PATH, 'v1/legacy'])`.
    """
    text = argument.strip().rstrip(",").strip()
    if not text:
        return [""]
    if text.startswith("[") and text.endswith("]"):
        items = [item.strip() for item in text[1:-1].split(",")]
    else:
        items = [text]
    paths = []
    for item in items:
        if not item:
            continue
        literal = STRING.match(item)
        value = literal.group(2) if literal else constants.get(item)
        if value is None:
            return None
        paths.append(value)
    return paths or None


def strayed_controllers(source: pathlib.Path, root: pathlib.Path) -> list[str]:
    """Every `@Controller` this scan would not have read, by file and line.

    Routes are read from `*.controller.ts`, and that name is this repository's
    expectation rather than Nest's requirement: a controller under any other
    name is a route the scan does not see, and a route it does not see reads as
    `ok` — the one answer it must never give wrongly, and SUP-275's failure one
    filename away. The glob is therefore checked rather than trusted, within
    `source`: a controller outside that directory is outside this scan, which
    the module docstring says and nothing here detects.
    """
    strayed = []
    for file in router_sources(source):
        if file.match(CONTROLLERS):
            continue
        text = file.read_text(encoding="utf-8")
        for match in CONTROLLER.finditer(text):
            line = text.count("\n", 0, match.start()) + 1
            strayed.append(
                f"{file.relative_to(root)}:{line} declares @Controller, and routes are read"
                f" from {CONTROLLERS} only — rename the file or widen the scan"
            )
    return strayed


def source_routes(root: pathlib.Path) -> tuple[set[tuple[str, str]], list[str]]:
    """Every (method, route) a controller in a router checkout declares, and
    everything in it this scan could not read: a decorator argument it does not
    understand, and a controller outside the files it reads."""
    routes = set()
    source = root / "apps" / "router-api" / "src"
    if not source.is_dir():
        sys.exit(f"  FAIL  ROUTER_SRC={root} has no apps/router-api/src")
    constants = string_constants(source)
    unreadable = strayed_controllers(source, root)
    for file in sorted(source.rglob(CONTROLLERS)):
        where, prefixes = file.relative_to(root), None
        text = file.read_text(encoding="utf-8")
        for match in DECORATOR.finditer(text):
            kind, argument = match.group(1), match.group(2)
            line = text.count("\n", 0, match.start()) + 1
            paths = declared_paths(argument, constants)
            if paths is None:
                unreadable.append(
                    f"{where}:{line} declares @{kind}({' '.join(argument.split())}),"
                    " a route this scan cannot read"
                )
                if kind == "Controller":
                    prefixes = None
            elif kind == "Controller":
                prefixes = paths
            elif prefixes is None:
                unreadable.append(f"{where}:{line} declares @{kind} under no prefix this scan could read")
            else:
                routes.update(
                    (kind.upper(), "/" + "/".join(elements(f"{prefix}/{path}")))
                    for prefix in prefixes
                    for path in paths
                )
    return routes, unreadable


def main() -> int:
    failures = []
    paths = ingress_paths()

    for method, route, audience, caller in ROUTES:
        matched = [prefix for prefix in paths if carries(prefix, concrete(route))]
        if audience == PUBLISHED and not matched:
            failures.append(f"{method} {route} — {caller} — is not routed: the Ingress answers 404 for it")
        if audience == INTERNAL and matched:
            failures.append(f"{method} {route} — {caller} — is published by {matched[0]}")

    for prefix in paths:
        if not any(carries(prefix, concrete(route)) for _, route, _, _ in ROUTES):
            failures.append(f"the Ingress routes {prefix}, which no route in ROUTES is under")

    for where in listing_overrides():
        failures.append(f"{LISTING} sets the list itself ({where}), so the chart's is not what deploys")

    scanned = ""
    if os.environ.get("ROUTER_SRC"):
        declared, unreadable = source_routes(pathlib.Path(os.environ["ROUTER_SRC"]))
        failures.extend(unreadable)
        known = {(method, route) for method, route, _, _ in ROUTES}
        for method, route in sorted(declared - known):
            failures.append(f"{method} {route} is a controller route ROUTES does not name — published or internal?")
        scanned = f"; all {len(declared)} controller routes in ROUTER_SRC are named"

    if failures:
        for failure in failures:
            print(f"  FAIL  {failure}")
        return 1

    published = sum(1 for _, _, audience, _ in ROUTES if audience == PUBLISHED)
    print(f"  ok    {published} published routes reach the API through {', '.join(paths)}")
    print(f"  ok    {len(ROUTES) - published} internal routes stay off the Ingress{scanned}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
