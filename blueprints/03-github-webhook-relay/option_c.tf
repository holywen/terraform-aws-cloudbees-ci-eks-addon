################################################################################
# Option C: GitHub Actions as the bridge. Self-hosted runners (Actions Runner Controller, ARC)
# run in the cluster; they connect OUTBOUND to GitHub. A workflow triggers the Jenkins job via
# the in-cluster Service (see demo/option-c-github-bridge.yml).
#
# Security: self-hosted runners execute workflow code. Use only with private repos you trust,
# keep runners ephemeral (ARC default), and give them no production secrets.
################################################################################

resource "kubernetes_namespace_v1" "arc_systems" {
  count = var.enable_option_c ? 1 : 0
  metadata {
    name = "arc-systems"
  }
}

resource "kubernetes_namespace_v1" "arc_runners" {
  count = var.enable_option_c ? 1 : 0
  metadata {
    name = "arc-runners"
  }
}

resource "kubernetes_secret_v1" "arc_github_app" {
  count = var.enable_option_c ? 1 : 0
  metadata {
    name      = "arc-github-app"
    namespace = kubernetes_namespace_v1.arc_runners[0].metadata[0].name
  }
  data = {
    github_app_id              = var.arc_github_app_id
    github_app_installation_id = var.arc_github_app_installation_id
    github_app_private_key     = local.arc_github_app_private_key
  }

  lifecycle {
    precondition {
      condition     = var.github_config_url != "" && var.arc_github_app_id != "" && var.arc_github_app_installation_id != "" && local.arc_github_app_private_key != ""
      error_message = "github_config_url, arc_github_app_id, arc_github_app_installation_id and arc_github_app_private_key_path are required when enable_option_c is true."
    }
  }
}

resource "helm_release" "arc_controller" {
  count = var.enable_option_c ? 1 : 0

  name       = "arc"
  namespace  = kubernetes_namespace_v1.arc_systems[0].metadata[0].name
  repository = "oci://ghcr.io/actions/actions-runner-controller-charts"
  chart      = "gha-runner-scale-set-controller"
  version    = var.arc_chart_version == "" ? null : var.arc_chart_version
}

resource "helm_release" "arc_runner_set" {
  count = var.enable_option_c ? 1 : 0

  name       = var.runner_scale_set_name
  namespace  = kubernetes_namespace_v1.arc_runners[0].metadata[0].name
  repository = "oci://ghcr.io/actions/actions-runner-controller-charts"
  chart      = "gha-runner-scale-set"
  version    = var.arc_chart_version == "" ? null : var.arc_chart_version

  values = [yamlencode({
    githubConfigUrl    = var.github_config_url
    githubConfigSecret = kubernetes_secret_v1.arc_github_app[0].metadata[0].name
    minRunners         = 0
    maxRunners         = var.runner_max
    controllerServiceAccount = {
      namespace = kubernetes_namespace_v1.arc_systems[0].metadata[0].name
      name      = "arc-gha-rs-controller" # <controller release name>-gha-rs-controller
    }
  })]

  depends_on = [helm_release.arc_controller]
}
