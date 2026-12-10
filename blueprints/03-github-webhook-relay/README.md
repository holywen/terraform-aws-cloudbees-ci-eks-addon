# Blueprint 03: GitHub SaaS → private CloudBees CI webhook relay (workshop demo)

A **copy of [02-at-scale](../02-at-scale)** (blueprint 02 itself is unmodified) extended with the HKJC GitHub
integration demo. Everything 02 provides (EKS, Karpenter, CBCI operations center, CasC bundles) is kept;
resource names use `cbci-bp03[-suffix]`, so it can coexist with a real 02 deployment in the same account.
For the base architecture see the [02 README](../02-at-scale/README.md). The workshop narrative, tradeoffs and workflow diagrams (SVG, `docs/diagrams/`) are in `WORKSHOP.md` and `docs/`, kept outside this repo in the parent `GithubSaasIntegrationWorkshop` folder.

> **Status:** `terraform validate` passes. Nothing has been applied or run end to end. Items marked *(verify)* are unconfirmed.

## What was added to the 02 copy

| Path | Change |
|---|---|
| `k8s/cbci-values.yml`, `cbci/casc/oc-bp03/variables.yaml` | OC bundle retriever / `cascBranch` point at the fork branch `workshop-hkjc-github-webhook-relay` |
| `cbci/casc/oc-bp03/items.root.yaml`, `oc-bp03/bundle.yaml` | New managed controller `hkjc-demo` (created via CasC, not manually); OC bundle version bumped |
| `cbci/casc/mc/hkjc-demo/` | Controller bundle: GitHub plugin webhook secret, credential, multibranch job `github-demo` |
| `main.k8s.tf`, `k8s/secrets-values.yml` | `random_string.github_webhook` → CasC secret `sec_githubWebhookSecret` (single source of truth for the webhook secret) |
| `option_a.tf` … `option_c.tf`, `lambda/`, `relay/`, `demo/`, `build.sh` | The relay stack and demo assets |

| Option | What | Terraform |
|---|---|---|
| **A** (chosen) | API Gateway → Lambda (HMAC + GitHub IP check) → SQS → relay pod in EKS (outbound poll) → controller | `option_a.tf` (always on) |
| B | Cloudflare Tunnel (`cloudflared` dials out) | `option_b.tf`, `enable_option_b` |
| C | GitHub Actions self-hosted runners (ARC) call Jenkins in-cluster | `option_c.tf`, `enable_option_c`, workflow in `demo/` |
| D | SCM polling, no webhook | no infra; multibranch scan trigger on `github-demo` |

## Prerequisites

- AWS credentials for the target account; Route 53 hosted zone; CBCI trial license; Docker Hub credentials (same as 02). Cost is that of blueprint 02 (EKS, NAT, Karpenter nodes, EFS, Vault, observability) plus small SQS/Lambda/API Gateway charges.
- `.auto.tfvars` in this directory (git-ignored; start from `.auto.tfvars.example`; same required keys as 02). Do not commit it.
- `terraform`, `kubectl`, `aws`, `zip`, `jq`, `curl`. The local Terraform CLI may use a filesystem provider mirror; check `terraform init` succeeds.
- A **GitHub App** installed on the demo repo owner/repo. Permissions (repository, *verify* against current docs): Contents read, Metadata read, Pull requests read; add Commit statuses/Checks write if you want status reporting. Put `github_app_id` and `github_app_private_key_path` (a path: `.tfvars` files cannot call `file()`) in `.auto.tfvars` (required; the key must be **PKCS#8**, convert with `openssl pkcs8 -topk8 -inform PEM -outform PEM -nocrypt -in app.pem -out app-pkcs8.pem`; keep the key file outside the repo). Flow: tfvars → `cbci-sec-casc` Secret → mounted in `hkjc-demo` → CasC credential `github-app` used by the `github-demo` job.
- A **demo GitHub repo** (private is fine) containing `demo/Jenkinsfile` at its root. Currently `holywen/sdlc-metrics-cijenkins-tutorial` (private fork) via `githubDemoOwner` / `githubDemoRepo` in `cbci/casc/mc/hkjc-demo/variables.yaml`. Its own `Jenkinsfile` is a full SDLC pipeline (k8s agent with trivy/sonar containers) and may fail for unrelated reasons; `demo/Jenkinsfile` is a minimal alternative.
- **The branch must be pushed to the fork before apply**: the operations center pulls the CasC bundles from `https://github.com/holywen/terraform-aws-cloudbees-ci-eks-addon.git`, branch `workshop-hkjc-github-webhook-relay`. Make **all** bundle edits before the first apply: files added later under an already-checked-out sparse prefix may not be fetched (see the `cbci-casc-troubleshooting` skill; fix is deleting the retriever cache under `/var/jenkins_home/core-casc-retrievers/` and restarting `cjoc-0`).
- Option B only: Cloudflare account and a remotely-managed tunnel token. Option C only: a **second, separate** GitHub App (repository Administration: write, Metadata: read *(verify per ARC docs)*) installed on the demo repo, so the Jenkins credential keeps read-only permissions: `arc_github_app_id`, `arc_github_app_installation_id`, `arc_github_app_private_key_path` (key used as downloaded, no PKCS#8 conversion).

## Deploy

```sh
cd blueprints/03-github-webhook-relay
cp .auto.tfvars.example .auto.tfvars   # edit (region, suffix, hosted zone, license, ...)
./build.sh                              # builds lambda/ingest.zip, snapshots GitHub hook IP ranges
terraform init
# Staged apply, same order as ../helpers.sh `tf-apply` (02's flow):
terraform apply -target=module.vpc
terraform apply -target=module.eks
terraform apply
# or: (cd .. && ROOT=03-github-webhook-relay make deploy)   # auto-approves; retries
```

Then:

1. Wait for the `hkjc-demo` controller to be provisioned by the operations center (CasC) and check that its bundle loaded.
2. **GitHub webhook** (demo repo → Settings → Webhooks): payload URL = `terraform output -raw github_webhook_url`, content type `application/json`, secret = `$(terraform output -raw github_webhook_secret_cmd)`. The same secret is already configured in the controller by the bundle.
3. Verify the relay: `kubectl -n webhook-relay get pods`, then the `relay_logs_cmd` output.

## Demo script

**A:** push a commit → GitHub *Recent Deliveries* shows 202 → relay log shows `HTTP 200` → `github-demo` builds. Failure drills:
- scale relay to 0 (`kubectl -n webhook-relay scale deploy/webhook-relay --replicas=0`), push twice, scale back: queued events drain.
- wrong secret in GitHub → 401 at the edge.
- break `jenkins_webhook_url` → messages retry 5× and land in the DLQ; the CloudWatch alarm `*-dlq-not-empty` fires.
- request from a non-GitHub IP (`curl -X POST <url>`) → 403.
- Hibernation: 02 enables controller hibernation; if `hkjc-demo` is hibernated the in-cluster call may fail or wake it *(verify)*. Disable hibernation for this controller if it interferes.

**B:** set `enable_option_b`/token, create the tunnel public hostname restricted to the controller's webhook path, point a second GitHub webhook at it. Discuss: public hostname into the cluster, third party in the data path.

**C:** set `enable_option_c`, `github_config_url` and the `arc_*` App values, add `demo/option-c-github-bridge.yml` to the repo as `.github/workflows/jenkins-bridge.yml` (branch `option-c-demo`) with the repo secret `JENKINS_WEBHOOK_SECRET` (same value as the webhook secret). Push → runner pod appears in `arc-runners` → the workflow forwards the signed push event to `http://hkjc-demo.cbci.svc/github-webhook/` → the controller builds. Tested. Discuss: runner executes repo code, limited to events that trigger workflows. Runner image on Graviton nodes *(verify arm64 support)*.

**D:** in `github-demo` enable periodic scan (e.g. 2 min) with `./demo/option-d-scan-trigger.sh on 2` (`PeriodicFolderTrigger` has no CasC symbol in this version, so it is written into the job's `config.xml`), keep the webhooks off, push → build starts within the interval. Discuss: latency and API rate limits; it is also the backstop for A (GitHub does not auto-retry failed deliveries).

## Cross-cloud (Option X, TKE relay)

`create_cross_cloud_consumer = true` creates an IAM user with consume-only access to the one queue. **No access key is created by Terraform** (it would be stored in state): create it out-of-band, or use IAM Roles Anywhere *(verify)*. The TKE relay runs the same `relay/relay_worker.py` with `QUEUE_URL`, `TARGET_URL`, `AWS_REGION` and credentials supplied via a Secret.

## Known gaps (demo vs production)

- Relay script is mounted from a ConfigMap and `pip install`s at start: build and scan an image for production.
- HTTP API cannot use AWS WAF; source-IP filtering is done in the Lambda from a snapshot of GitHub's ranges (re-run `./build.sh` and apply periodically).
- Payloads over ~240 KB (after base64) are rejected with 413 (SQS size limit, *verify current limit*); GitHub shows the failure and it can be redelivered.
- DLQ alarm has no notification action. No NetworkPolicy for the relay namespace.
- The webhook secret is generated by Terraform and is in state; Option B/C secrets (tunnel token, App private key) are too: use an encrypted remote backend or external secrets beyond a demo.
- GitHub App JCasC fields and `credentialsId` on the branch source were verified: the controller boots and the multibranch job indexes the demo repo (fresh rebuild tested on CBCI 2.580.3).

## Destroy

Use `(cd .. && DESTROY_WL_ONLY=false ROOT=03-github-webhook-relay make destroy)`, which follows 02's ordered teardown (`helpers.sh` `tf-destroy`); see the 02 README for the Prometheus cleanup note (`kube-prometheus-destroy.sh`). A plain `terraform destroy` is not enough for 02-style stacks.

> **Bundle directory names carry a `-bp03` suffix** (`oc-bp03`, `mc-parent-bp03`, `mc-ha-bp03`, `mc-none-ha-bp03`). The OC's duplicate-bundle scan keys on folder name across the whole branch, so reusing 02's names (`oc`, `mc-*`) in the same branch fails with "Duplicated bundles found".
