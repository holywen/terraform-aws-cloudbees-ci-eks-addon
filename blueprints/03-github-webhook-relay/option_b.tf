################################################################################
# Option B: commercial relay, Cloudflare Tunnel (cloudflared dials out; no inbound firewall rule)
#
# Create a remotely-managed tunnel in the Cloudflare dashboard and add a public hostname whose
# service is the controller Service, restricted to the webhook path only, e.g.
#   hostname: hooks.example.com   service: http://hkjc-demo.cbci.svc:80
#   path:     ^/github-webhook/   (in-cluster Service serves Jenkins at the root; no /hkjc-demo prefix)
# Then use https://hooks.example.com/github-webhook/ as the GitHub webhook URL.
# Security note: this is still a public hostname that proxies into the cluster; limit the path,
# and add Cloudflare WAF/Access rules. Signature validation happens on the controller.
################################################################################

resource "kubernetes_namespace_v1" "cloudflared" {
  count = var.enable_option_b ? 1 : 0
  metadata {
    name = "cloudflared"
  }
}

resource "kubernetes_secret_v1" "cloudflared" {
  count = var.enable_option_b ? 1 : 0
  metadata {
    name      = "cloudflared-token"
    namespace = kubernetes_namespace_v1.cloudflared[0].metadata[0].name
  }
  data = {
    token = local.cloudflare_tunnel_token
  }

  lifecycle {
    precondition {
      condition     = local.cloudflare_tunnel_token != ""
      error_message = "cloudflare_tunnel_token or cloudflare_tunnel_token_path is required when enable_option_b is true."
    }
  }
}

resource "kubernetes_deployment_v1" "cloudflared" {
  count = var.enable_option_b ? 1 : 0

  metadata {
    name      = "cloudflared"
    namespace = kubernetes_namespace_v1.cloudflared[0].metadata[0].name
    labels    = { app = "cloudflared" }
  }

  spec {
    replicas = 2
    selector {
      match_labels = { app = "cloudflared" }
    }
    template {
      metadata {
        labels = { app = "cloudflared" }
      }
      spec {
        security_context {
          run_as_non_root = true
          run_as_user     = 65532
        }
        container {
          name  = "cloudflared"
          image = var.cloudflared_image
          args  = ["tunnel", "--no-autoupdate", "--metrics", "0.0.0.0:2000", "run"]

          env {
            name = "TUNNEL_TOKEN"
            value_from {
              secret_key_ref {
                name = kubernetes_secret_v1.cloudflared[0].metadata[0].name
                key  = "token"
              }
            }
          }

          security_context {
            allow_privilege_escalation = false
            read_only_root_filesystem  = true
            capabilities {
              drop = ["ALL"]
            }
          }

          resources {
            requests = { cpu = "50m", memory = "64Mi" }
            limits   = { memory = "128Mi" }
          }
        }
      }
    }
  }
}
