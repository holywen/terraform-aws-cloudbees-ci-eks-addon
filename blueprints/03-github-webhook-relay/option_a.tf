################################################################################
# Option A: API Gateway -> Lambda (HMAC check) -> SQS <- relay worker (in EKS, outbound only)
################################################################################

# Webhook shared secret. Single source of truth: random_string.github_webhook (main.k8s.tf) feeds the
# CasC secret (sec_githubWebhookSecret) read by the hkjc-demo controller. It is copied to Secrets
# Manager for the ingest Lambda and printed on demand for the GitHub webhook configuration.

resource "aws_secretsmanager_secret" "webhook" {
  name                    = "${local.name}/github-webhook-secret"
  recovery_window_in_days = 0 # demo: allow immediate delete/re-create
  tags                    = local.tags
}

resource "aws_secretsmanager_secret_version" "webhook" {
  secret_id     = aws_secretsmanager_secret.webhook.id
  secret_string = random_string.github_webhook.result
}

# Queue + DLQ

resource "aws_sqs_queue" "dlq" {
  name                      = "${local.name}-webhooks-dlq"
  message_retention_seconds = 1209600 # 14 days
  sqs_managed_sse_enabled   = true
  tags                      = local.tags
}

resource "aws_sqs_queue" "this" {
  name                       = "${local.name}-webhooks"
  visibility_timeout_seconds = 60
  message_retention_seconds  = 345600 # 4 days
  sqs_managed_sse_enabled    = true

  redrive_policy = jsonencode({
    deadLetterTargetArn = aws_sqs_queue.dlq.arn
    maxReceiveCount     = 5
  })

  tags = local.tags
}

resource "aws_cloudwatch_metric_alarm" "dlq_not_empty" {
  alarm_name          = "${local.name}-webhooks-dlq-not-empty"
  namespace           = "AWS/SQS"
  metric_name         = "ApproximateNumberOfMessagesVisible"
  dimensions          = { QueueName = aws_sqs_queue.dlq.name }
  statistic           = "Maximum"
  period              = 60
  evaluation_periods  = 1
  threshold           = 0
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  tags                = local.tags
  # No alarm_actions: wire to SNS/ChatOps for real use.
}

# Ingest Lambda

data "aws_iam_policy_document" "lambda_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "ingest" {
  name               = "${local.name}-ingest"
  assume_role_policy = data.aws_iam_policy_document.lambda_assume.json
  tags               = local.tags
}

resource "aws_iam_role_policy_attachment" "ingest_logs" {
  role       = aws_iam_role.ingest.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

data "aws_iam_policy_document" "ingest" {
  statement {
    actions   = ["sqs:SendMessage"]
    resources = [aws_sqs_queue.this.arn]
  }
  statement {
    actions   = ["secretsmanager:GetSecretValue"]
    resources = [aws_secretsmanager_secret.webhook.arn]
  }
}

resource "aws_iam_role_policy" "ingest" {
  name   = "ingest"
  role   = aws_iam_role.ingest.id
  policy = data.aws_iam_policy_document.ingest.json
}

resource "aws_cloudwatch_log_group" "ingest" {
  name              = "/aws/lambda/${local.name}-ingest"
  retention_in_days = 14
  tags              = local.tags
}

resource "aws_lambda_function" "ingest" {
  function_name    = "${local.name}-ingest"
  role             = aws_iam_role.ingest.arn
  runtime          = "python3.12"
  architectures    = ["arm64"]
  handler          = "ingest.handler"
  filename         = "${path.module}/lambda/ingest.zip" # created by ./build.sh
  source_code_hash = filebase64sha256("${path.module}/lambda/ingest.zip")
  timeout          = 10 # GitHub waits at most 10 s for a delivery response
  memory_size      = 128

  environment {
    variables = {
      QUEUE_URL     = aws_sqs_queue.this.url
      SECRET_ID     = aws_secretsmanager_secret.webhook.arn
      ALLOWED_CIDRS = jsonencode(var.github_hook_cidrs)
    }
  }

  depends_on = [aws_cloudwatch_log_group.ingest, aws_iam_role_policy_attachment.ingest_logs]
  tags       = local.tags
}

# Public endpoint. Note: AWS WAF cannot be attached to HTTP APIs; the GitHub IP check runs in the
# Lambda. For WAF-based controls use a REST API or CloudFront in front.

resource "aws_apigatewayv2_api" "this" {
  name          = "${local.name}-webhook"
  protocol_type = "HTTP"
  tags          = local.tags
}

resource "aws_apigatewayv2_integration" "ingest" {
  api_id                 = aws_apigatewayv2_api.this.id
  integration_type       = "AWS_PROXY"
  integration_uri        = aws_lambda_function.ingest.invoke_arn
  payload_format_version = "2.0"
}

resource "aws_apigatewayv2_route" "webhook" {
  api_id    = aws_apigatewayv2_api.this.id
  route_key = "POST /webhook"
  target    = "integrations/${aws_apigatewayv2_integration.ingest.id}"
}

resource "aws_apigatewayv2_stage" "default" {
  api_id      = aws_apigatewayv2_api.this.id
  name        = "$default"
  auto_deploy = true

  default_route_settings {
    throttling_rate_limit  = var.throttle_rate_limit
    throttling_burst_limit = var.throttle_burst_limit
  }

  tags = local.tags
}

resource "aws_lambda_permission" "apigw" {
  statement_id  = "AllowAPIGatewayInvoke"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.ingest.function_name
  principal     = "apigateway.amazonaws.com"
  source_arn    = "${aws_apigatewayv2_api.this.execution_arn}/*/*"
}

# Consume-only permissions, shared by the in-cluster IRSA role and the optional cross-cloud user

data "aws_iam_policy_document" "consume" {
  statement {
    actions = [
      "sqs:ReceiveMessage",
      "sqs:DeleteMessage",
      "sqs:ChangeMessageVisibility",
      "sqs:GetQueueAttributes",
    ]
    resources = [aws_sqs_queue.this.arn]
  }
}

resource "aws_iam_policy" "consume" {
  name   = "${local.name}-webhook-consume"
  policy = data.aws_iam_policy_document.consume.json
  tags   = local.tags
}

module "relay_irsa" {
  source  = "terraform-aws-modules/iam/aws//modules/iam-role-for-service-accounts-eks"
  version = "5.29.0" # same version as blueprint 02

  role_name        = "${local.name}-relay"
  role_policy_arns = { consume = aws_iam_policy.consume.arn }

  oidc_providers = {
    main = {
      provider_arn               = module.eks.oidc_provider_arn
      namespace_service_accounts = ["webhook-relay:webhook-relay"]
    }
  }

  tags = local.tags
}

# Optional: for a relay outside AWS (e.g. TKE). Create the access key out-of-band (not in state).

resource "aws_iam_user" "cross_cloud" {
  count = var.create_cross_cloud_consumer ? 1 : 0
  name  = "${local.name}-relay-cross-cloud"
  tags  = local.tags
}

resource "aws_iam_user_policy_attachment" "cross_cloud" {
  count      = var.create_cross_cloud_consumer ? 1 : 0
  user       = aws_iam_user.cross_cloud[0].name
  policy_arn = aws_iam_policy.consume.arn
}

# Relay worker in EKS. DEMO: the script is mounted from a ConfigMap and dependencies are
# pip-installed at start-up into an emptyDir. For production build and scan an image instead.

resource "kubernetes_namespace_v1" "relay" {
  metadata {
    name = "webhook-relay"
  }
}

resource "kubernetes_service_account_v1" "relay" {
  metadata {
    name      = "webhook-relay"
    namespace = kubernetes_namespace_v1.relay.metadata[0].name
    annotations = {
      "eks.amazonaws.com/role-arn" = module.relay_irsa.iam_role_arn
    }
  }
}

resource "kubernetes_config_map_v1" "relay" {
  metadata {
    name      = "webhook-relay-script"
    namespace = kubernetes_namespace_v1.relay.metadata[0].name
  }
  data = {
    "relay_worker.py" = file("${path.module}/relay/relay_worker.py")
  }
}

resource "kubernetes_deployment_v1" "relay" {
  metadata {
    name      = "webhook-relay"
    namespace = kubernetes_namespace_v1.relay.metadata[0].name
    labels    = { app = "webhook-relay" }
  }

  spec {
    replicas = var.relay_replicas
    selector {
      match_labels = { app = "webhook-relay" }
    }

    template {
      metadata {
        labels = { app = "webhook-relay" }
        annotations = {
          "script-hash" = sha256(kubernetes_config_map_v1.relay.data["relay_worker.py"])
        }
      }

      spec {
        service_account_name = kubernetes_service_account_v1.relay.metadata[0].name

        security_context {
          run_as_non_root = true
          run_as_user     = 10001
        }

        container {
          name    = "relay"
          image   = "python:3.12-slim"
          command = ["sh", "-c", "pip install --quiet --no-cache-dir --target /tmp/deps boto3 requests && PYTHONPATH=/tmp/deps exec python /app/relay_worker.py"]

          env {
            name  = "QUEUE_URL"
            value = aws_sqs_queue.this.url
          }
          env {
            name  = "TARGET_URL"
            value = var.jenkins_webhook_url
          }
          env {
            name  = "AWS_REGION"
            value = var.aws_region
          }
          env {
            name  = "AWS_DEFAULT_REGION" # boto3 does not read AWS_REGION
            value = var.aws_region
          }
          env {
            name  = "HOME"
            value = "/tmp"
          }

          security_context {
            allow_privilege_escalation = false
            read_only_root_filesystem  = true
            capabilities {
              drop = ["ALL"]
            }
          }

          resources {
            requests = { cpu = "50m", memory = "96Mi" }
            limits   = { memory = "256Mi" }
          }

          volume_mount {
            name       = "script"
            mount_path = "/app"
            read_only  = true
          }
          volume_mount {
            name       = "tmp"
            mount_path = "/tmp"
          }
        }

        volume {
          name = "script"
          config_map {
            name = kubernetes_config_map_v1.relay.metadata[0].name
          }
        }
        volume {
          name = "tmp"
          empty_dir {}
        }
      }
    }
  }
}
