#!/usr/bin/env bash
# Fresh directory only. File-backed Compose secrets keep the host file mode.
set -euo pipefail
: "${LAB_SECRETS:?Choose a new absolute directory outside the repository}"
root=$(cd "$(dirname "$0")/.." && pwd -P)
dir=$(realpath -m "$LAB_SECRETS")
[[ "$LAB_SECRETS" = /* && "$dir/" != "$root/"* ]] || exit 2
umask 077
mkdir -m 700 -- "$dir"
for name in grafana_password webhook_token; do
  openssl rand -hex 32 > "$dir/$name"
  chmod 444 "$dir/$name"
done
