"""Architecture B2: a mock server driven by the OpenAPI document of the real service.

Each request is matched to an operation of the document before it is answered. A path,
parameter or field that the real service does not have is a violation, so a program can not
pass by using an API that only exists in the mock.

The server is a function that answers `Fetch`, no port is opened.
"""

import json
import re
import urllib.parse

from common import ROOT, Error, Ok, Tag

SPEC = json.loads((ROOT / "tasks/agent/expiring_domains/files/openapi.json").read_text())
DATA = json.loads((ROOT / "worlds/dnsimple.json").read_text())
TOKEN = "dnsimple_a_evaltoken"
ACCOUNT = "1010"
# Every list has these, the document only says so in the schema of the response.
PAGING = {"page", "per_page"}
STAMPS = {"created_at": "2026-01-12T09:30:00Z", "updated_at": "2026-01-12T09:30:00Z"}


def resolve(node):
    while "$ref" in node:
        found = SPEC
        for key in node["$ref"].removeprefix("#/").split("/"):
            found = found[key]
        node = found
    return node


def operation(method, path):
    """The operation of the document for a request."""
    for template, item in SPEC["paths"].items():
        pattern = re.sub(r"\{[^/]+\}", "[^/]+", template)
        if re.fullmatch(pattern, path) and method.lower() in item:
            return item, item[method.lower()]
    return None


def misuse(method, path, query, body):
    """What is wrong with a request according to the document."""
    found = operation(method, path)
    if found is None:
        return [f"{method} {path} is not in the API"]
    item, op = found
    known = [resolve(p) for p in item.get("parameters", []) + op.get("parameters", [])]
    names = {p["name"] for p in known if p["in"] == "query"} | PAGING
    problems = [f"{method} {path} has no parameter {key}" for key in query if key not in names]
    problems += [f"{p['name']} is required" for p in known if p["in"] == "query" and p.get("required") and p["name"] not in query]
    if "requestBody" in op:
        schema = resolve(resolve(op["requestBody"])["content"]["application/json"]["schema"])
        if not isinstance(body, dict):
            problems.append(f"{method} {path} needs a JSON object")
        else:
            properties = schema.get("properties", {})
            problems += [f"{key} is not a field of {method} {path}" for key in body if key not in properties]
            problems += [f"the field {key} is required" for key in schema.get("required", []) if key not in body]
    return problems


class Dnsimple:
    def __init__(self):
        self.zones = json.loads(json.dumps(DATA["zones"]))
        self.domains = DATA["domains"]
        self.next_id = 9001
        self.writes = 0
        self.violations = []

    def inspect(self):
        """What the server holds, in the form of `world.eyg`."""
        records = [
            {
                **record,
                "priority": Tag("None") if record["priority"] is None else Tag("Some", record["priority"]),
                "system_record": Tag(str(record["system_record"])),
            }
            for zone in self.zones
            for record in zone["records"]
        ]
        return {"writes": self.writes, "records": records}

    def __call__(self, request):
        """Answer the `Fetch` effect."""
        if (request["scheme"], request["host"]) != (Tag("HTTPS"), "api.dnsimple.com"):
            return Error(f"could not connect to {request['host']}")
        # A query in the path is sent as it is, so a server can not tell the difference.
        path, _, query = request["path"].partition("?")
        query = request["query"].value if request["query"].label == "Some" else query
        query = dict(urllib.parse.parse_qsl(query, keep_blank_values=True))
        headers = {h["key"].lower(): h["value"] for h in request["headers"]}
        text = request["body"].decode()
        try:
            body = json.loads(text) if text else None
        except ValueError:
            body = ...
        status, answer = self.respond(request["method"].label, path, query, headers, body)
        content = b"" if answer is None else json.dumps(answer, separators=(",", ":")).encode()
        return Ok({"status": status, "headers": [{"key": "content-type", "value": "application/json"}], "body": content})

    def respond(self, method, path, query, headers, body):
        if headers.get("authorization") != f"Bearer {TOKEN}":
            return 401, {"message": "Authentication failed"}
        if not path.startswith("/v2/"):
            self.violations.append(f"{path} is not under /v2")
            return 404, {"message": "Not found"}
        path = path.removeprefix("/v2")
        if method in ("POST", "PATCH") and not headers.get("content-type", "").startswith("application/json"):
            self.violations.append(f"{method} {path} is not JSON")
            return 415, {"message": "Unsupported Media Type"}
        self.violations += misuse(method, path, query, body)
        match [method, *path.strip("/").split("/")]:
            case ["GET", "whoami"]:
                account = {"id": int(ACCOUNT), "email": "owner@example.com", "plan_identifier": "teams-v3-monthly", **STAMPS}
                return 200, {"data": {"user": None, "account": account}}
            case ["GET", account, "zones"] if account == ACCOUNT:
                return self.page([self.zone(z) for z in self.zones if query.get("name_like", "") in z["name"]], query)
            case ["GET", account, "domains"] if account == ACCOUNT:
                return self.page([self.domain(d) for d in self.domains if query.get("name_like", "") in d["name"]], query)
            case ["GET", account, "registrar", "domains", name, "prices"] if account == ACCOUNT:
                found = [d for d in self.domains if d["name"] == name]
                return (200, {"data": self.prices(found[0])}) if found else missing(f"Domain `{name}`")
            case [_, account, "zones", name, *rest] if account == ACCOUNT:
                zone = next((z for z in self.zones if name in (z["name"], str(z["id"]))), None)
                return self.records(method, zone, rest, query, body) if zone else missing(f"Zone `{name}`")
        return 404, {"message": "Not found"}

    def records(self, method, zone, rest, query, body):
        records = zone["records"]
        match [method, *rest]:
            case ["GET"]:
                return 200, {"data": self.zone(zone)}
            case ["GET", "records"]:
                found = [
                    self.record(zone, r)
                    for r in records
                    if query.get("name", r["name"]) == r["name"]
                    and query.get("type", r["type"]) == r["type"]
                    and query.get("name_like", "") in r["name"]
                ]
                return self.page(found, query)
            case ["POST", "records"]:
                if body is ...:
                    return 400, {"message": "Problems parsing JSON"}
                for key in ("name", "type", "content"):
                    if not isinstance((body or {}).get(key), str):
                        return invalid(key)
                if not isinstance(body.get("ttl", 3600), int):
                    return invalid("ttl")
                record = {
                    "id": self.next_id, "name": body["name"], "content": body["content"], "ttl": body.get("ttl", 3600),
                    "priority": None, "type": body["type"], "system_record": False,
                }
                self.next_id += 1
                self.writes += 1
                records.append(record)
                return 201, {"data": self.record(zone, record)}
            case [_, "records", id]:
                record = next((r for r in records if str(r["id"]) == id), None)
                if record is None:
                    return missing(f"Record `{id}`")
                if method == "GET":
                    return 200, {"data": self.record(zone, record)}
                if method == "DELETE":
                    records.remove(record)
                    self.writes += 1
                    return 204, None
                if method == "PATCH":
                    if body is ...:
                        return 400, {"message": "Problems parsing JSON"}
                    for key, kind in (("name", str), ("content", str), ("ttl", int)):
                        if not isinstance((body or {}).get(key, record[key]), kind):
                            return invalid(key)
                    record.update({key: body[key] for key in ("name", "content", "ttl") if key in (body or {})})
                    self.writes += 1
                    return 200, {"data": self.record(zone, record)}
        return 404, {"message": "Not found"}

    @staticmethod
    def page(items, query):
        number, size = int(query.get("page", 1)), min(int(query.get("per_page", 30)), 100)
        pagination = {
            "current_page": number, "per_page": size, "total_entries": len(items), "total_pages": -(-len(items) // size),
        }
        return 200, {"data": items[(number - 1) * size : number * size], "pagination": pagination}

    @staticmethod
    def zone(zone):
        fixed = {"reverse": False, "secondary": False, "last_transferred_at": None, "active": True}
        return {"id": zone["id"], "account_id": int(ACCOUNT), "name": zone["name"], **fixed, **STAMPS}

    @staticmethod
    def record(zone, record):
        return {"zone_id": zone["name"], "parent_id": None, **record, "regions": ["global"], **STAMPS}

    @staticmethod
    def domain(domain):
        fixed = {"account_id": int(ACCOUNT), "registrant_id": 2715, "state": "registered", "private_whois": False, "trustee": False}
        shown = {key: domain[key] for key in ("id", "name", "auto_renew", "expires_at")}
        return {**shown, **fixed, "unicode_name": domain["name"], **STAMPS}

    @staticmethod
    def prices(domain):
        fixed = {"premium": False, "registration_price": 18.0, "transfer_price": 18.0, "restore_price": 90.0}
        return {"domain": domain["name"], "renewal_price": float(domain["renewal_price"]), **fixed}


def missing(what):
    return 404, {"message": f"{what} not found"}


def invalid(field):
    return 400, {"message": "Validation failed", "errors": {field: ["can't be blank"]}}
