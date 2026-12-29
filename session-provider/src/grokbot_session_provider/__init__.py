"""Grok Bot Session Provider: store-and-forward seam alongside Muse.

Speaks the same /dispatch HTTP contract that CosmoHost.SessionProvider
already uses, delivers outbound work orders over HTTPS POST signed with
HMAC-SHA256, and accepts progress/final/failure/question updates back
over a loopback-only authenticated return path.
"""

CONTRACT_VERSION = "1.0.0"
PROVIDER_ID = "grokbot-session-provider"
PROVIDER_NAME = "grokbot"
VERSION = "1.0.0"
SIGNATURE_HEADER = "X-Cosmo-Signature-256"
WEBHOOK_SIGNATURE_HEADER = "X-Cosmo-Webhook-Signature"
DELIVERY_ID_HEADER = "X-Cosmo-Delivery-Id"
TIMESTAMP_HEADER = "X-Cosmo-Timestamp"

__all__ = [
    "CONTRACT_VERSION",
    "PROVIDER_ID",
    "PROVIDER_NAME",
    "VERSION",
    "SIGNATURE_HEADER",
    "WEBHOOK_SIGNATURE_HEADER",
    "DELIVERY_ID_HEADER",
    "TIMESTAMP_HEADER",
]
