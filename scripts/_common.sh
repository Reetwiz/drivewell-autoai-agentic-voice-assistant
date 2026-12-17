# shellcheck shell=bash
# Sourced by the other scripts. Not executable on its own.
set -euo pipefail

DW_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
INFRA_DIR="$DW_ROOT/terraform"
export AWS_REGION="${AWS_REGION:-ap-southeast-1}"
export AWS_DEFAULT_REGION="$AWS_REGION"
export AWS_PAGER=""

# Cloudflare WARP (or any TLS-inspecting proxy): the system bundle already trusts the WARP root CA.
_CA="${DW_CA_BUNDLE:-/etc/ssl/certs/ca-certificates.crt}"
if [[ -s "$_CA" ]]; then
  export AWS_CA_BUNDLE="${AWS_CA_BUNDLE:-$_CA}"
  export SSL_CERT_FILE="${SSL_CERT_FILE:-$_CA}"
  export REQUESTS_CA_BUNDLE="${REQUESTS_CA_BUNDLE:-$_CA}"
  export PIP_CERT="${PIP_CERT:-$_CA}"
fi

info() { printf '\033[1;34m[dw]\033[0m %s\n' "$*" >&2; }
warn() { printf '\033[1;33m[dw] WARN:\033[0m %s\n' "$*" >&2; }
die() { printf '\033[1;31m[dw] ERROR:\033[0m %s\n' "$*" >&2; exit 1; }

need() { command -v "$1" >/dev/null 2>&1 || die "'$1' is not installed or not on PATH"; }

require_assignment_context() {
  [[ "$AWS_REGION" == ap-southeast-1 ]] || die "Wrong region; refusing to change resources"
  [[ -n "${DRIVEWELL_ACCOUNT_ID:-}" ]] || die "Set DRIVEWELL_ACCOUNT_ID to the assignment account id"
  [[ "$(aws sts get-caller-identity --query Account --output text)" == "$DRIVEWELL_ACCOUNT_ID" ]] || die "Wrong AWS account"
  export TF_VAR_account_id="$DRIVEWELL_ACCOUNT_ID"
  [[ -z "${TF_DATA_DIR:-}" && -z "${TF_WORKSPACE:-}" && -z "$(compgen -A variable TF_CLI_ARGS)" ]] || die "Terraform context/argument overrides are not allowed"
  [[ "$(terraform -chdir="$INFRA_DIR" workspace show)" == default ]] || die "Expected the assignment's default workspace"
}

# Raw terraform output value (string). Fails if the stack is not deployed.
tf_out() { terraform -chdir="$INFRA_DIR" output -raw "$1"; }
# One key of a map output, e.g. tf_map lambda_names tools
tf_map() { terraform -chdir="$INFRA_DIR" output -json "$1" | python3 -c "import json,sys;print(json.load(sys.stdin)['$2'])"; }

confirm() {
  local reply
  read -r -p "$1 [type yes]: " reply
  [[ "$reply" == "yes" ]]
}

# Invoke a Lambda with a JSON payload; prints the function response body.
invoke_lambda() {
  local fn="$1" payload="$2" out
  out="$(mktemp)"
  aws lambda invoke --function-name "$fn" --cli-binary-format raw-in-base64-out \
    --cli-read-timeout 120 --payload "$payload" "$out" --query 'FunctionError' --output text >"$out.err" || {
    cat "$out.err" >&2
    rm -f "$out" "$out.err"
    return 1
  }
  if [[ "$(cat "$out.err")" != "None" ]]; then
    warn "Lambda $fn returned FunctionError=$(cat "$out.err")"
    cat "$out"
    echo
    rm -f "$out" "$out.err"
    return 1
  fi
  cat "$out"
  echo
  rm -f "$out" "$out.err"
}
