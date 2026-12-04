############
# Required
############

variable "hosted_zone" {
  description = "Amazon Route 53 hosted zone. CloudBees CI applications are configured to use subdomains in this hosted zone."
  type        = string
}

variable "trial_license" {
  description = "CloudBees CI trial license details for evaluation."
  type        = map(string)
}

variable "dh_reg_secret_auth" {
  description = "Docker Hub registry server authentication details for cbci-sec-reg secret."
  type        = map(string)
  default = {
    username = "foo"
    password = "changeme1234"
    email    = "foo.bar@acme.com"
  }
}

############
# Optional
############

variable "suffix" {
  description = "Unique suffix to assign to all resources. When adding the suffix, changes are required in CloudBees CI for the validation phase."
  default     = ""
  type        = string
  validation {
    condition     = length(var.suffix) <= 10
    error_message = "The suffix can contain 10 characters or less."
  }
}

#Check number of AZ: aws ec2 describe-availability-zones --region var.aws_region
variable "aws_region" {
  description = "AWS region to deploy resources to. It requires a minimum of three availability zones."
  type        = string
  default     = "us-west-2"
}

variable "tags" {
  description = "Tags to apply to resources."
  default     = {}
  type        = map(string)
}

############
# Others. Hidden
############

variable "ci" {
  description = "Running in a CI service versus running locally. False when running locally, true when running in a CI service."
  default     = false
  type        = bool
}

################################################################################
# GitHub webhook relay demo (blueprint 03 additions)
################################################################################

variable "jenkins_webhook_url" {
  description = <<-EOT
    In-cluster URL of the hkjc-demo managed controller's GitHub webhook endpoint (created by this blueprint's
    CasC bundle). Used by the Option A relay. Verified on this blueprint: the controller Service (port 80) serves Jenkins at the root, so the in-cluster path is
    http://<controller>.<namespace>.svc/github-webhook/ (the /<controller>/ prefix exists only on the public Ingress).
  EOT
  type        = string
  default     = "http://hkjc-demo.cbci.svc/github-webhook/"
}

################################################################################
# Option A: queue relay
################################################################################

variable "github_hook_cidrs" {
  description = "GitHub webhook source ranges (the 'hooks' list from https://api.github.com/meta). Empty disables the source-IP check. Generate with ./build.sh, which writes hooks.auto.tfvars.json; re-run periodically as ranges change."
  type        = list(string)
  default     = []
}

variable "throttle_rate_limit" {
  description = "API Gateway steady-state requests/second for the webhook route."
  type        = number
  default     = 20
}

variable "throttle_burst_limit" {
  description = "API Gateway burst limit for the webhook route."
  type        = number
  default     = 40
}

variable "relay_replicas" {
  description = "Number of relay worker replicas (competing consumers on the same queue)."
  type        = number
  default     = 2
}

variable "create_cross_cloud_consumer" {
  description = "Create an IAM user with consume-only access to the queue, for a relay running outside AWS (e.g. Tencent TKE). No access key is created by Terraform (keys would land in state); create one out-of-band, or prefer IAM Roles Anywhere."
  type        = bool
  default     = false
}

################################################################################
# Option B: commercial relay (Cloudflare Tunnel)
################################################################################

variable "enable_option_b" {
  description = "Deploy cloudflared in the cluster (Option B). Requires a Cloudflare account and a remotely-managed tunnel."
  type        = bool
  default     = false
}

variable "cloudflare_tunnel_token" {
  description = "Token of a remotely-managed Cloudflare tunnel. Stored in Terraform state and a Kubernetes Secret."
  type        = string
  default     = ""
  sensitive   = true
}

variable "cloudflare_tunnel_token_path" {
  description = "Path to a file containing the tunnel token (alternative to cloudflare_tunnel_token; .tfvars cannot call file()). Keep the file outside the repo, mode 600."
  type        = string
  default     = ""
}

variable "cloudflared_image" {
  description = "cloudflared image, pinned to a tag that exists on Docker Hub (checked 2026-12-03)."
  type        = string
  default     = "cloudflare/cloudflared:2026.11.2"
}

################################################################################
# GitHub App (required): used by the hkjc-demo controller for outbound GitHub API calls (CasC
# credential "github-app"). Read-only permissions. Option C uses a separate App (arc_* variables).
################################################################################

variable "github_app_id" {
  description = "GitHub App ID."
  type        = string
  validation {
    condition     = can(regex("^[0-9]+$", var.github_app_id))
    error_message = "github_app_id must be the numeric App ID."
  }
}

variable "github_app_private_key_path" {
  description = "Path to the PEM private key of the App in PKCS#8 form (header 'BEGIN PRIVATE KEY'). GitHub issues PKCS#1 ('BEGIN RSA PRIVATE KEY'); convert with: openssl pkcs8 -topk8 -inform PEM -outform PEM -nocrypt -in app.pem -out app-pkcs8.pem. The content is stored in Terraform state and a Kubernetes Secret. (A path, because .tfvars files cannot call file().)"
  type        = string
}

################################################################################
# Option C: GitHub Actions as the bridge (self-hosted runners via ARC)
################################################################################

variable "enable_option_c" {
  description = "Deploy Actions Runner Controller and a runner scale set (Option C)."
  type        = bool
  default     = false
}

variable "github_config_url" {
  description = "Repository or organization URL the runner scale set registers to, e.g. https://github.com/example-org/example-repo."
  type        = string
  default     = ""
}

variable "arc_github_app_id" {
  description = "App ID of the separate GitHub App used by ARC to register runners (needs repository Administration write; keep it apart from the read-only Jenkins App)."
  type        = string
  default     = ""
}

variable "arc_github_app_installation_id" {
  description = "Installation ID of the ARC GitHub App."
  type        = string
  default     = ""
}

variable "arc_github_app_private_key_path" {
  description = "Path to the PEM private key of the ARC GitHub App, as downloaded from GitHub (no conversion). Content is stored in Terraform state and a Kubernetes Secret."
  type        = string
  default     = ""
}

variable "runner_scale_set_name" {
  description = "Name of the runner scale set; this is the value used in 'runs-on:' in workflows."
  type        = string
  default     = "hkjc-arc"
}

variable "runner_max" {
  description = "Maximum concurrent runners."
  type        = number
  default     = 2
}

variable "arc_chart_version" {
  description = "ARC Helm chart version for both charts. Empty uses the latest; pin it for repeatable demos."
  type        = string
  default     = ""
}
