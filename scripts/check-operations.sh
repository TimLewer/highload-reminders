#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
tf="${TF_BIN:-terraform}"
for tool in helm kubeconform promtool python3 curl "$tf"; do
  command -v "$tool" >/dev/null || { printf 'Missing executable: %s\n' "$tool" >&2; exit 1; }
done
python3 -c 'import yaml'
tmp="$(mktemp -d)"
trap 'rm -rf -- "$tmp"' EXIT
cp -R "$root/deploy" "$root/infra" "$root/monitoring" "$tmp/"
platform="$tmp/infra/platform"
chart="$tmp/deploy/reminders"
k8s=1.34.0
schemas="${CRD_SCHEMA_URL:-https://raw.githubusercontent.com/datreeio/CRDs-catalog/main}"
cache="${CHART_CACHE:-$tmp/charts}"
mkdir -p "$cache" "$tmp/schema/apiextensions.k8s.io" "$tmp/schema-cache"
curl -fsSL --retry 2 "https://raw.githubusercontent.com/kubernetes/kubernetes/v$k8s/api/openapi-spec/v3/apis__apiextensions.k8s.io__v1_openapi.json" \
  -o "$tmp/crd-openapi.json"
python3 - "$tmp/crd-openapi.json" "$tmp/schema/apiextensions.k8s.io/customresourcedefinition_v1.json" <<'PY_SCHEMA'
import json
import sys

with open(sys.argv[1]) as f:
    schemas = json.load(f)["components"]["schemas"]

def strict(schema):
    if isinstance(schema, dict):
        if schema.get("type") == "object" and "properties" in schema and not schema.get("x-kubernetes-preserve-unknown-fields"):
            schema.setdefault("additionalProperties", False)
        for value in schema.values():
            strict(value)
    elif isinstance(schema, list):
        for value in schema:
            strict(value)

strict(schemas)
root = "io.k8s.apiextensions-apiserver.pkg.apis.apiextensions.v1.CustomResourceDefinition"
with open(sys.argv[2], "w") as f:
    json.dump({"$schema": "http://json-schema.org/draft-07/schema#", "$ref": "#/components/schemas/" + root,
               "components": {"schemas": schemas}}, f)
PY_SCHEMA

value() {
  awk -F '"' -v key="$1" '$1 ~ "^  " key " " { print $2 }' "$platform/main.tf"
}

validate() {
  kubeconform -strict -summary -cache "$tmp/schema-cache" -kubernetes-version "$k8s" \
    -schema-location "$tmp/schema/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json" -schema-location default \
    -schema-location "$schemas/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json" "$@"
}

download() {
  local name="$1" repo="$2" version="$3"
  if ! tar -tzf "$cache/$name-$version.tgz" >/dev/null 2>&1; then
    helm pull "$name" --repo "$repo" --version "$version" -d "$cache" >&2
  fi
  printf '%s\n' "$cache/$name-$version.tgz"
}

render() {
  local release="$1" archive="$2" namespace="$3" values="$4" output="$5"
  helm lint "$archive" --kube-version "$k8s" --namespace "$namespace" -f "$values"
  helm template "$release" "$archive" --namespace "$namespace" --kube-version "$k8s" \
    --include-crds -f "$values" > "$output"
  validate "$output"
}

istio_repo="$(value istio_repository)"
istio_version="$(value istio_version)"
monitoring_repo="$(value monitoring_repository)"
monitoring_version="$(value monitoring_version)"
base="$(download base "$istio_repo" "$istio_version")"
istiod="$(download istiod "$istio_repo" "$istio_version")"
gateway="$(download gateway "$istio_repo" "$istio_version")"
monitoring="$(download kube-prometheus-stack "$monitoring_repo" "$monitoring_version")"

helm dependency build "$chart"

for env in dev prod; do
  values="$chart/values-$env.yaml"
  helm lint "$chart" --namespace reminders --kube-version "$k8s" -f "$values"
  helm template "reminders-$env" "$chart" --namespace reminders --kube-version "$k8s" \
    -f "$values" > "$tmp/reminders-$env.yaml"
  validate "$tmp/reminders-$env.yaml"
  render istio-base "$base" istio-system "$platform/base-values.yaml" "$tmp/base-$env.yaml"
  render istiod "$istiod" istio-system "$platform/istiod-values-$env.yaml" "$tmp/istiod-$env.yaml"
  render istio-ingressgateway "$gateway" istio-ingress "$platform/gateway-values-$env.yaml" "$tmp/gateway-$env.yaml"
  monitor="$tmp/monitoring-$env.yaml"
  render monitoring "$monitoring" monitoring "$platform/monitoring-values-$env.yaml" "$monitor"
  for crd in prometheuses servicemonitors podmonitors prometheusrules; do
    grep -Eq "^[[:space:]]+name: ${crd}\.monitoring\.coreos\.com$" "$monitor"
  done
  grep -qx 'kind: Prometheus' "$monitor"
  awk '/^kind: Deployment$/ { deployment=1 } /^---$/ { deployment=0 } deployment && /^  name: .*operator$/ { found=1 } END { exit !found }' "$monitor"
done

validate "$root/deploy/argocd/" "$root/monitoring/"
python3 - "$root/monitoring" "$tmp/prometheus-rules" <<'PY'
import pathlib
import sys
import yaml

source, dest = map(pathlib.Path, sys.argv[1:])
dest.mkdir()
count = 0
for path in sorted(source.rglob("*.yaml")):
    for resource in yaml.safe_load_all(path.read_text()):
        if resource and resource.get("kind") == "PrometheusRule":
            count += 1
            (dest / f"rules-{count}.yaml").write_text(
                yaml.safe_dump({"groups": resource["spec"]["groups"]}, sort_keys=False)
            )
if not count:
    raise SystemExit("No PrometheusRule resources found")
PY
promtool check rules "$tmp/prometheus-rules/"*.yaml

for name in terraform platform; do
  "$tf" -chdir="$tmp/infra/$name" init -backend=false -input=false
  "$tf" -chdir="$tmp/infra/$name" validate
done

printf '%s\n' 'PASS: Helm dev/prod, Istio, Argo CD, monitoring, Prometheus rules and Terraform'
