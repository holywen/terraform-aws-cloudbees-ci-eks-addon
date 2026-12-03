"""Option A ingest: API Gateway HTTP API (payload v2) -> verify GitHub HMAC -> SQS.

The body is stored base64-encoded so the CI controller can re-verify the original HMAC byte-for-byte.
"""
import base64
import hashlib
import hmac
import ipaddress
import json
import logging
import os

import boto3

log = logging.getLogger()
log.setLevel(logging.INFO)

sqs = boto3.client("sqs")
secrets = boto3.client("secretsmanager")

QUEUE_URL = os.environ["QUEUE_URL"]
SECRET_ID = os.environ["SECRET_ID"]
ALLOWED = [ipaddress.ip_network(c) for c in json.loads(os.environ.get("ALLOWED_CIDRS", "[]"))]
# SQS message limit is 256 KiB including attributes (verify current limit); base64 adds ~33%.
MAX_B64_BYTES = 240_000

_secret = None


def _webhook_secret():
    global _secret
    if _secret is None:  # cached for the life of the execution environment
        _secret = secrets.get_secret_value(SecretId=SECRET_ID)["SecretString"].encode()
    return _secret


def _resp(code, msg):
    return {"statusCode": code, "body": msg}


def handler(event, context):
    if ALLOWED:
        ip = ipaddress.ip_address(event["requestContext"]["http"]["sourceIp"])
        if not any(ip in net for net in ALLOWED):
            log.warning("rejected: source IP not in GitHub hooks ranges")
            return _resp(403, "forbidden")

    headers = {k.lower(): v for k, v in (event.get("headers") or {}).items()}
    body = event.get("body") or ""
    raw = base64.b64decode(body) if event.get("isBase64Encoded") else body.encode()

    expected = "sha256=" + hmac.new(_webhook_secret(), raw, hashlib.sha256).hexdigest()
    if not hmac.compare_digest(headers.get("x-hub-signature-256", ""), expected):
        log.warning("rejected: bad signature")
        return _resp(401, "invalid signature")

    encoded = base64.b64encode(raw).decode()
    delivery = headers.get("x-github-delivery", "unknown")
    if len(encoded) > MAX_B64_BYTES:
        # Visible as a failed delivery in GitHub (can be redelivered); Option D scan is the backstop.
        log.error("payload too large for SQS: delivery=%s bytes=%d", delivery, len(raw))
        return _resp(413, "payload too large")

    def attr(v):
        return {"DataType": "String", "StringValue": v}

    # The controller's GitHub plugin may only check the legacy SHA-1 header (observed on this CBCI version),
    # so carry it along. GitHub sends both; if absent, derive it from the secret (the SHA-256 was verified above).
    sha1 = headers.get("x-hub-signature") or "sha1=" + hmac.new(_webhook_secret(), raw, hashlib.sha1).hexdigest()

    sqs.send_message(
        QueueUrl=QUEUE_URL,
        MessageBody=encoded,
        MessageAttributes={
            "event": attr(headers.get("x-github-event", "unknown")),
            "delivery": attr(delivery),
            "signature": attr(headers["x-hub-signature-256"]),
            "signature_sha1": attr(sha1),
            "content_type": attr(headers.get("content-type", "application/json")),
        },
    )
    log.info("queued delivery=%s event=%s", delivery, headers.get("x-github-event"))
    return _resp(202, "queued")
