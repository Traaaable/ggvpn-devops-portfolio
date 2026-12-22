#!/usr/bin/env bash
# Keep backend metadata, plans and state separate per environment.
set -euo pipefail
cd "$(dirname "$0")"
umask 077
env_name=${1:?dev or stage}
[[ "$env_name" == dev || "$env_name" == stage ]] || exit 2
state="${XDG_STATE_HOME:-$HOME/.local/state}/ggvpn-lab/$env_name"
[[ "$state" == /* ]] || exit 2
mkdir -p "$state"
export TF_DATA_DIR="$state/.terraform"
export TF_VAR_environment="$env_name"
terraform init -input=false -backend-config="path=$state/terraform.tfstate" >&2
case "${2:-plan}" in
  plan) terraform plan -var="environment=$env_name" -out="$state/plan.tfplan" ;;
  show) terraform show "$state/plan.tfplan" ;;
  apply) terraform apply "$state/plan.tfplan" && rm "$state/plan.tfplan" ;;
  output) terraform output -raw private_ip ;;
  destroy) terraform destroy -var="environment=$env_name" ;;
  *) exit 2 ;;
esac
