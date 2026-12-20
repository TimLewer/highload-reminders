set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
tf="${TF_BIN:-terraform}"
for tool in "$tf" helm kubeconform; do
  command -v "$tool" >/dev/null || { printf 'Missing executable: %s\n' "$tool" >&2; exit 1; }
done

tmp="$(mktemp -d)"
trap 'rm -rf -- "$tmp"' EXIT
cp -R "$root/deploy" "$root/infra" "$tmp/"
platform="$tmp/infra/platform"
chart="$tmp/deploy/reminders"
k8s=1.34.0
schemas='https://raw.githubusercontent.com/datreeio/CRDs-catalog/main'
value() {
  awk -F '"' -v key="$1" '$1 ~ "^  " key " " { print $2 }' "$platform/main.tf"
}
render() {
  local release="$1" chart_name="$2" repository="$3" version="$4" namespace="$5" values="$6"
  helm template "$release" "$chart_name" --repo "$repository" --version "$version" \
    --namespace "$namespace" --kube-version "$k8s" --include-crds -f "$platform/$values"
}

istio_repo="$(value istio_repository)"
istio_version="$(value istio_version)"
monitoring_repo="$(value monitoring_repository)"
monitoring_version="$(value monitoring_version)"
helm dependency build "$chart"
render istio-base base "$istio_repo" "$istio_version" istio-system base-values.yaml > "$tmp/base.yaml"

for env in dev prod; do
  values="$chart/values-$env.yaml"
  helm lint "$chart" --kube-version "$k8s" -f "$values"
  helm template reminders "$chart" --namespace reminders --kube-version "$k8s" -f "$values" |
    kubeconform -strict -summary -kubernetes-version "$k8s" -schema-location default \
      -schema-location "$schemas/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json"
  render istiod istiod "$istio_repo" "$istio_version" istio-system "istiod-values-$env.yaml" > "$tmp/istiod-$env.yaml"
  render istio-ingressgateway gateway "$istio_repo" "$istio_version" istio-ingress "gateway-values-$env.yaml" > "$tmp/gateway-$env.yaml"
  monitor="$tmp/monitoring-$env.yaml"
  render monitoring kube-prometheus-stack "$monitoring_repo" "$monitoring_version" monitoring \
    "monitoring-values-$env.yaml" > "$monitor"
  for crd in prometheuses servicemonitors podmonitors prometheusrules; do
    grep -Eq "^[[:space:]]+name: ${crd}\.monitoring\.coreos\.com$" "$monitor"
  done
  grep -qx 'kind: Prometheus' "$monitor"
  awk '/^kind: Deployment$/ { deployment=1 } /^---$/ { deployment=0 } deployment && /^  name: .*operator$/ { found=1 } END { exit !found }' "$monitor"
done

for name in terraform platform; do
  "$tf" -chdir="$tmp/infra/$name" init -backend=false -input=false
  "$tf" -chdir="$tmp/infra/$name" validate
done

printf '%s\n' 'PASS: dev and prod manifests and both Terraform configurations'
