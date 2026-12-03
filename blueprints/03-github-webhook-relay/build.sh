#!/usr/bin/env bash
# Builds lambda/ingest.zip and (optionally) snapshots GitHub's webhook source ranges.
# Run before `terraform plan/apply`. Needs: zip. For ranges: curl, jq.
set -euo pipefail
cd "$(dirname "$0")"

(cd lambda && rm -f ingest.zip && zip -q -j ingest.zip ingest.py)
echo "built lambda/ingest.zip"

if [[ "${SKIP_GITHUB_IPS:-}" != "1" ]]; then
  curl -fsS https://api.github.com/meta | jq '{github_hook_cidrs: .hooks}' > hooks.auto.tfvars.json
  echo "wrote hooks.auto.tfvars.json ($(jq '.github_hook_cidrs | length' hooks.auto.tfvars.json) ranges; set SKIP_GITHUB_IPS=1 to skip)"
fi
