#!/usr/bin/env bash
# Installs only into a fresh namespace, then removes that namespace.
set -euo pipefail
cd "$(dirname "$0")/.."
: "${KUBE_CONTEXT:?Set KUBE_CONTEXT to an explicit test cluster context}"
namespace="portfolio-check-$(date +%s)-$$"
created=0
k=(kubectl --context "$KUBE_CONTEXT" -n "$namespace")
h=(helm --kube-context "$KUBE_CONTEXT" -n "$namespace")
cleanup() {
  status=$?
  if (( created )); then
    if (( status != 0 )); then
      "${k[@]}" get pods || true
      "${k[@]}" get events --sort-by=.lastTimestamp | tail -20 || true
    fi
    if [[ "${KEEP_NAMESPACE:-0}" != 1 ]]; then
      kubectl --context "$KUBE_CONTEXT" delete namespace "$namespace" --wait=false
    else
      echo "Kept namespace: $namespace"
    fi
  fi
  exit "$status"
}
trap cleanup EXIT
kubectl --context "$KUBE_CONTEXT" create namespace "$namespace"
created=1
kubectl --context "$KUBE_CONTEXT" label namespace "$namespace" \
  pod-security.kubernetes.io/enforce=restricted \
  pod-security.kubernetes.io/enforce-version=v1.27

"${h[@]}" install review-a charts/ggvpn-web -f values-dev.yaml --set-string pageContent=review-a-v1 --wait --timeout 180s
"${h[@]}" test review-a --logs --timeout 90s
"${h[@]}" install review-b charts/ggvpn-web -f values-dev.yaml --set-string pageContent=review-b-v1 --wait --timeout 180s
"${h[@]}" test review-b --logs --timeout 90s

test "$("${k[@]}" exec deploy/review-a-ggvpn-web -- id -u)" = 101
"${k[@]}" exec -i deploy/review-a-ggvpn-web -- sh -s < scripts/check-rootfs.sh

old_checksum=$("${k[@]}" get deploy review-a-ggvpn-web -o 'go-template={{index .spec.template.metadata.annotations "checksum/content"}}')
v2=(-f values-dev.yaml --set-string pageContent=release-v2 --set service.port=8081)
"${h[@]}" upgrade review-a charts/ggvpn-web "${v2[@]}" --wait --timeout 180s
new_checksum=$("${k[@]}" get deploy review-a-ggvpn-web -o 'go-template={{index .spec.template.metadata.annotations "checksum/content"}}')
test "$old_checksum" != "$new_checksum"
"${h[@]}" test review-a --logs --timeout 90s
"${h[@]}" test review-b --logs --timeout 90s

# Save the verified revision before changing only the image.
good_revision=$("${h[@]}" history review-a --max 1 -o json |
  python3 -c 'import json, sys; print(json.load(sys.stdin)[-1]["revision"])')
[[ "$good_revision" =~ ^[1-9][0-9]*$ ]]

bad_tag=portfolio-deliberately-missing
if "${h[@]}" upgrade review-a charts/ggvpn-web "${v2[@]}" \
  --set "image.tag=$bad_tag" --set-string image.digest= \
  --wait --timeout 35s; then
  echo "ERROR: deliberate bad-image upgrade unexpectedly succeeded" >&2
  exit 1
fi

# An arbitrary Helm failure is not evidence that the kubelet tried the bad image.
"${k[@]}" get pods -l app.kubernetes.io/instance=review-a -o json |
  python3 -c '
import json, sys
for pod in json.load(sys.stdin)["items"]:
    for container in pod.get("status", {}).get("containerStatuses", []):
        reason = container.get("state", {}).get("waiting", {}).get("reason")
        if (container["name"] == "web" and container["image"].endswith(":" + sys.argv[1])
                and reason in {"ErrImagePull", "ImagePullBackOff"}):
            print("Expected failure:", pod["metadata"]["name"], reason)
            sys.exit(0)
sys.exit("ERROR: missing expected image pull failure")
' "$bad_tag"

"${h[@]}" rollback review-a "$good_revision" --wait --timeout 180s
"${k[@]}" rollout status deploy/review-a-ggvpn-web --timeout=180s
test "$("${k[@]}" get svc review-a-ggvpn-web -o jsonpath='{.spec.ports[0].port}')" = 8081
restored_checksum=$("${k[@]}" get deploy review-a-ggvpn-web -o 'go-template={{index .spec.template.metadata.annotations "checksum/content"}}')
test "$restored_checksum" = "$new_checksum"
"${h[@]}" test review-a --logs --timeout 90s
"${h[@]}" test review-b --logs --timeout 90s
"${h[@]}" history review-a
echo "PASS: independent releases, restricted runtime, upgrade, failed image pull and rollback to verified revision $good_revision."
