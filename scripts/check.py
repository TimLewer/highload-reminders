from decimal import Decimal
from pathlib import Path
import re

import yaml
from jsonschema import Draft202012Validator

ROOT = Path(__file__).resolve().parents[1]
requirements = (ROOT / "docs/1-requirements.md").read_text()
architecture = (ROOT / "docs/2-architecture.md").read_text()
sql = (ROOT / "db/reminders-db.sql").read_text()

D = Decimal
LIMITS = (D("0.5"), D("0.05"), D("0.01"), D("0.001"))


def rows(text):
    return [
        [value.strip() for value in line.strip().strip("|").split("|")]
        for line in text.splitlines()
        if line.startswith("|") and not all(c in "|:- " for c in line)
    ]


def section(text, title):
    return text.split(f"## {title}", 1)[1].split("\n## ", 1)[0]


def number(value):
    return D(value.strip().lstrip("≈ ").replace(" ", "").replace(",", "."))


def result(value):
    return number(re.split(r"=|≈", value)[-1])


def verify_local_refs(doc, value):
    if isinstance(value, dict):
        if "$ref" in value:
            ref = value["$ref"]
            assert ref.startswith("#/"), ref
            target = doc
            for item in ref[2:].split("/"):
                target = target[item.replace("~1", "/").replace("~0", "~")]
            assert target
        for item in value.values():
            verify_local_refs(doc, item)
    elif isinstance(value, list):
        for item in value:
            verify_local_refs(doc, item)


def verify_specs():
    try:
        from openapi_spec_validator import validate
    except ImportError:
        validate = None
    codes = {"400", "401", "403", "429", "500", "503", "504"}
    ids = {}
    for name in ("gateway", "reminders-api"):
        path = ROOT / "api" / f"{name}.openapi.yaml"
        doc = yaml.safe_load(path.read_text())
        assert doc["openapi"] == "3.1.1"
        assert doc["info"]["title"] == name
        assert doc["servers"]
        assert doc["security"]
        if name == "reminders-api":
            assert doc["components"]["securitySchemes"]["mtls"]["type"] == "mutualTLS"
        verify_local_refs(doc, doc)
        for schema in doc["components"]["schemas"].values():
            Draft202012Validator.check_schema(schema)
        ops = {}
        for path_name, methods in doc["paths"].items():
            for method, op in methods.items():
                op_id = op["operationId"]
                assert op_id not in ops
                assert codes <= set(op["responses"]), op_id
                assert op["x-scenarios"] in [["S1"], ["S2"], ["S3"], ["S4"]]
                for param in re.findall(r"\{([^}]+)\}", path_name):
                    assert any(p["name"] == param and p["in"] == "path" and p["required"]
                               for p in op["parameters"])
                if name == "reminders-api":
                    assert any(p["name"] == "X-User-Id" and p["required"]
                               for p in op["parameters"])
                if method == "put":
                    assert op["requestBody"]["required"] and "409" in op["responses"]
                if method == "delete":
                    assert "content" not in op["responses"]["204"]
                ops[op_id] = op["x-scenarios"][0]
        assert ops == {"pollInbox": "S1", "createReminder": "S2",
                       "cancelReminder": "S3", "listReminders": "S4"}
        if validate:
            validate(doc)
        ids[name] = set(ops)
        print(f"{path.name}: OK ({'full OAS validator' if validate else 'structure, refs and schema checks'})")
    if not validate:
        print("INFO: install scripts/requirements.txt for full OpenAPI validation.")
    return ids


def verify_numbers():
    src = rows(section(requirements, "4. Модель нагрузки"))
    scenarios = {}
    for row in src:
        if re.fullmatch(r"S[1-5]", row[0]):
            n, r, p = number(row[1]), result(row[2]), number(row[3])
            assert n / 86400 == r
            assert p == 4 * r
            scenarios[row[0]] = (n, r, p)

    http = [scenarios[f"S{i}"] for i in range(1, 5)]
    expected = {}
    sizes = {}
    http_sizes = tuple(map(D, ("2.4", "1.3", "0.5", "3.4")))
    sql_sizes = tuple(map(D, ("1.95", "0.9", "0.15", "2.95")))
    for link in ("1", "2", "3"):
        for (n, r, p), suffix, size in zip(http, "abcd",
                                          sql_sizes if link == "3" else http_sizes):
            expected[link + suffix] = (r, p)
            sizes[link + suffix] = size
    expected.update({"4a": (D(8), D(8)), "4b": (D(8) / 86400, D(1)),
                     "4c": (D(8) / 60, D(1))})
    sizes.update({"4a": D("0.15"), "4b": D("0.25"), "4c": D("0.15")})
    assert scenarios["S5"][1] / D("2.5") == expected["4a"][0]
    assert scenarios["S5"][2] / 10 == expected["4a"][1]
    for link in ("1", "2", "3", "4"):
        entries = [v for k, v in expected.items() if k.startswith(link)]
        expected[link + " всего"] = tuple(sum(x[i] for x in entries) for i in (0, 1))

    loads = {r[0]: (result(r[1]), result(r[2]))
             for r in rows(section(architecture, "4. LOAD")) if r[0] in expected}
    assert loads.keys() == expected.keys()
    for key, rate in expected.items():
        for actual, target in zip(loads[key], rate):
            assert abs(actual - target) < D("0.00001"), (key, actual, target)

    expected_traffic = {k: tuple(v * sizes[k] / 1000 for v in expected[k]) for k in sizes}
    for link in ("1", "2", "3", "4"):
        entries = [v for k, v in expected_traffic.items() if k.startswith(link)]
        expected_traffic[link + " всего"] = tuple(sum(x[i] for x in entries) for i in (0, 1))
    traffic = {r[0]: (number(r[3]), number(r[4]))
               for r in rows(section(architecture, "5. TRAFFIC")) if r[0] in expected_traffic}
    assert traffic.keys() == expected_traffic.keys()
    for key, rate in expected_traffic.items():
        for actual, target in zip(traffic[key], rate):
            assert abs(actual - target) < D("0.00000001"), (key, actual, target)

    slo_rows = rows(section(architecture, "7. SLO"))
    for scenario, (n, _, _) in scenarios.items():
        matching = [row for row in slo_rows if row[0].startswith(scenario + " ")]
        assert len(matching) == 4, scenario
        for row, fraction in zip(matching, LIMITS):
            bad = row[-1].rsplit("/млн, ", 1)[1].split(" из ")[0]
            assert number(bad) == n * 30 * fraction, row
            if " из " in row[-1]:
                assert number(row[-1].split(" из ")[1]) == n * 30
    print("LOAD/TRAFFIC and 20 numeric SLO budgets: OK")
    return set(sizes)


def verify_contract_links(links, service_ops):
    contracts = [row for row in rows(section(architecture, "3. CONTRACTS")) if row[0] in links]
    assert {row[0] for row in contracts} == links
    sql_ops = set(re.findall(r"^PREPARE (\w+)\(", sql, re.M))
    for row in contracts:
        link, op = row[0], row[3]
        if link[0] == "1":
            assert op in service_ops["gateway"]
        elif link[0] == "2":
            assert op in service_ops["reminders-api"]
        else:
            assert op in sql_ops, op
    trace = section(architecture, "2. TRACE")
    for link in links:
        assert re.search(rf"\|\s*{link}\s*\|", trace), link
    for number_ in range(1, 5):
        assert re.search(rf'\|"(?<!\d){number_}\.', architecture), number_
    budget = section(architecture, "6. BUDGET")
    found = set()
    for row in rows(budget):
        match = re.match(r"([1-4][a-d])\b", row[0])
        if not match:
            continue
        link = match.group(1)
        found.add(link)
        n = int(re.search(r"n=(\d+)", row[2])[1])
        t = int(re.search(r"t=(\d+)", row[2])[1])
        pause_match = re.search(r"p≤(\d+)", row[2])
        pause = int(pause_match[1]) if pause_match else 0
        b = int(re.search(r"\d+", row[3])[0])
        assert n * t + (n - 1) * pause <= b, link
    assert found == links
    latency_goals = {r[0]: int(re.search(r"\d[\d ]*", r[3])[0].replace(" ", ""))
                     for r in rows(section(requirements, "6. Нефункциональные требования"))
                     if re.fullmatch(r"S[1-5]", r[0])}
    for scen, goal in latency_goals.items():
        sub = re.search(rf"### {scen} \(p99 ≤ [\d ]+ мс\)(.*?)(?=\n### |\Z)", budget, re.S)
        assert sub
        for group in re.split(r"\n(?:Внутри [^\n]+:|При неуспешном тике)", sub[1]):
            if "Итого" not in group:
                continue
            table = rows(group)
            work = [r for r in table if r[0] not in ("Участок", "Итого", "Итого внешний вызов")]
            total = sum(int(r[3]) for r in work)
            totals = [r for r in table if r[0].startswith("Итого")]
            assert len(totals) == 1 and total == int(totals[0][3]) and total <= goal
            bounds = re.findall(r"(\d+)\s*≤\s*(\d+)", totals[0][2])
            assert bounds and all(int(lhs) <= int(rhs) for lhs, rhs in bounds)
    for path in (ROOT / "README.md", ROOT / "docs/2-architecture.md"):
        for link in re.findall(r"\]\(([^)]+)\)", path.read_text()):
            if not link.startswith("https://"):
                assert (path.parent / link).is_file(), (path, link)
    print("TRACE/CONTRACTS/BUDGET, references and SQL operation names: OK")


if __name__ == "__main__":
    service_ops = verify_specs()
    links = verify_numbers()
    verify_contract_links(links, service_ops)
    print("PASS: static project checks. SQL execution is a separate Docker smoke test.")
