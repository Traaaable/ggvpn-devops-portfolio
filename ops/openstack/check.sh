#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
tf=(docker run --rm -v "$PWD:/repo:ro" -w /repo/ops/openstack -e TF_DATA_DIR=/tmp/tf
    --entrypoint sh hashicorp/terraform:1.12.2)
"${tf[@]}" -ec '
  cp -r /repo /tmp/check
  cd /tmp/check/ops/openstack
  terraform fmt -check -diff
  terraform init -backend=false -input=false
  terraform validate
  terraform test
'
