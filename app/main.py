"""
Message worker: receives ONE message from an Azure Service Bus queue and stores its
body in a Blob Storage container as `YYYY-MM-DD-HH-MM-SS.txt` (UTC).

Designed to run as a KEDA ScaledJob: one Job per message, the pod exits when done.

Auth modes
----------
* Azure (default): Entra ID via DefaultAzureCredential -> AKS Workload Identity
  needs: SERVICEBUS_NAMESPACE, STORAGE_ACCOUNT_URL
* Local (emulators): connection strings take precedence when set
  needs: SERVICEBUS_CONNECTION_STRING and/or STORAGE_CONNECTION_STRING

Common env: SERVICEBUS_QUEUE_NAME, STORAGE_CONTAINER_NAME
Optional:   RECEIVE_WAIT_SECONDS (default 30)
"""
import logging
import os
import sys
import time
from datetime import datetime, timezone

from azure.core.exceptions import ResourceExistsError
from azure.servicebus import ServiceBusClient
from azure.storage.blob import BlobServiceClient

logging.basicConfig(
    level=os.getenv("LOG_LEVEL", "INFO"),
    format="%(asctime)s - %(levelname)s - %(message)s",
)
log = logging.getLogger("message-worker")

FILENAME_FORMAT = "%Y-%m-%d-%H-%M-%S"
MAX_NAME_RETRIES = 5


def generate_filename(now=None):
    now = now or datetime.now(timezone.utc)
    return now.strftime(FILENAME_FORMAT) + ".txt"


def message_body_as_text(message):
    """Service Bus bodies arrive as an iterable of byte chunks."""
    body = message.body
    if isinstance(body, (bytes, bytearray)):
        return bytes(body).decode("utf-8")
    if isinstance(body, str):
        return body
    return b"".join(body).decode("utf-8")


def _credential():
    # Imported lazily so local/emulator runs don't need azure-identity to resolve anything.
    from azure.identity import DefaultAzureCredential
    return DefaultAzureCredential()


def create_servicebus_client():
    conn = os.getenv("SERVICEBUS_CONNECTION_STRING")
    if conn:
        return ServiceBusClient.from_connection_string(conn)
    namespace = os.environ["SERVICEBUS_NAMESPACE"]
    fqdn = namespace if "." in namespace else f"{namespace}.servicebus.windows.net"
    return ServiceBusClient(fully_qualified_namespace=fqdn, credential=_credential())


def create_blob_service_client():
    conn = os.getenv("STORAGE_CONNECTION_STRING")
    if conn:
        return BlobServiceClient.from_connection_string(conn)
    return BlobServiceClient(account_url=os.environ["STORAGE_ACCOUNT_URL"], credential=_credential())


def upload_with_timestamp(container_client, content, clock=None, sleep=time.sleep):
    """Upload `content` under a timestamp name. If two jobs land in the same second,
    wait and take the next second instead of overwriting someone else's file."""
    clock = clock or (lambda: datetime.now(timezone.utc))
    for attempt in range(1, MAX_NAME_RETRIES + 1):
        filename = generate_filename(clock())
        try:
            container_client.upload_blob(name=filename, data=content.encode("utf-8"), overwrite=False)
            return filename
        except ResourceExistsError:
            log.warning("Blob %s already exists (attempt %d), retrying", filename, attempt)
            sleep(1)
    raise RuntimeError("Could not find a free timestamp filename")


def process_one(receiver, container_client, wait_seconds=30, **kwargs):
    """Returns the blob name written, or None if the queue was empty."""
    messages = receiver.receive_messages(max_message_count=1, max_wait_time=wait_seconds)
    if not messages:
        log.info("No messages received within %ss", wait_seconds)
        return None

    message = messages[0]
    log.info("Message received (id=%s)", message.message_id)
    try:
        content = message_body_as_text(message)
        filename = upload_with_timestamp(container_client, content, **kwargs)
    except Exception:
        # Give the message back right away so another job can retry it
        # (after max_delivery_count it goes to the dead-letter queue).
        receiver.abandon_message(message)
        raise

    # Complete only after the blob is safely written -> at-least-once delivery.
    receiver.complete_message(message)
    log.info("Blob uploaded: %s; message completed", filename)
    return filename


def main():
    queue_name = os.environ["SERVICEBUS_QUEUE_NAME"]
    container_name = os.environ["STORAGE_CONTAINER_NAME"]
    wait_seconds = int(os.getenv("RECEIVE_WAIT_SECONDS", "30"))

    log.info("Starting message worker (queue=%s, container=%s)", queue_name, container_name)
    with create_servicebus_client() as sb_client, create_blob_service_client() as blob_service:
        container_client = blob_service.get_container_client(container_name)
        with sb_client.get_queue_receiver(queue_name=queue_name) as receiver:
            process_one(receiver, container_client, wait_seconds=wait_seconds)


if __name__ == "__main__":
    try:
        main()
    except Exception:
        log.exception("Message processing failed")
        sys.exit(1)
