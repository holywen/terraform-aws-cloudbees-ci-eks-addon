"""Option A relay: long-poll SQS (outbound only) and POST to the in-cluster CI webhook endpoint.

Messages are deleted only after a 2xx from the CI; otherwise SQS redelivers and, after
maxReceiveCount, moves the message to the DLQ. The target URL comes from the environment only,
never from the message (SSRF).
"""
import base64
import logging
import os
import time

import boto3
import requests

logging.basicConfig(level=logging.INFO, format="%(asctime)s %(message)s")
QUEUE_URL = os.environ["QUEUE_URL"]
TARGET_URL = os.environ["TARGET_URL"]
sqs = boto3.client("sqs")


def forward(msg):
    a = msg["MessageAttributes"]
    headers = {
        "Content-Type": a["content_type"]["StringValue"],
        "X-GitHub-Event": a["event"]["StringValue"],
        "X-GitHub-Delivery": a["delivery"]["StringValue"],
        # Original signature: the controller re-verifies with its own copy of the secret.
        "X-Hub-Signature-256": a["signature"]["StringValue"],
    }
    if "signature_sha1" in a:  # legacy header, still the only one some GitHub plugin versions check
        headers["X-Hub-Signature"] = a["signature_sha1"]["StringValue"]
    r = requests.post(TARGET_URL, data=base64.b64decode(msg["Body"]), headers=headers, timeout=10)
    logging.info("delivery=%s event=%s -> HTTP %s", headers["X-GitHub-Delivery"], headers["X-GitHub-Event"], r.status_code)
    return r.ok


while True:
    try:
        resp = sqs.receive_message(
            QueueUrl=QUEUE_URL, MaxNumberOfMessages=10, WaitTimeSeconds=20, MessageAttributeNames=["All"]
        )
    except Exception as e:  # network/credentials hiccup: back off, keep running
        logging.warning("receive failed: %s", e)
        time.sleep(5)
        continue
    for m in resp.get("Messages", []):
        try:
            ok = forward(m)
        except requests.RequestException as e:
            logging.warning("forward failed: %s", e)
            ok = False
        if ok:
            sqs.delete_message(QueueUrl=QUEUE_URL, ReceiptHandle=m["ReceiptHandle"])
