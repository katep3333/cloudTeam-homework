#!/usr/bin/env python3
"""
End-to-end test: send a message to the Service Bus queue, then wait until the worker
writes a NEW blob named YYYY-MM-DD-HH-MM-SS.txt whose content equals the message.

Use --count N to send N messages at once and watch KEDA run N Jobs in parallel.

Azure (Jenkins):  uses DefaultAzureCredential (AZURE_CLIENT_ID/SECRET/TENANT_ID env from the SP)
    python scripts/e2e_test.py --namespace homeworkbus-test --queue homeworkqueue-test \
        --account-url https://homeworkstoragetest.blob.core.windows.net/ --container homeworkcon-test

Local (emulators): pass connection strings instead (see local/README section in README.md)
    python scripts/e2e_test.py --sb-conn "$SB_CONN" --storage-conn "$ST_CONN" \
        --queue homeworkqueue --container homeworkcon --create-container --timeout 120 \
        --trigger-cmd "docker compose -f local/docker-compose.yml --profile job run --rm worker"
"""
import argparse
import re
import subprocess
import sys
import time
import uuid

from azure.servicebus import ServiceBusClient, ServiceBusMessage
from azure.storage.blob import BlobServiceClient

NAME_RE = re.compile(r"^\d{4}-\d{2}-\d{2}-\d{2}-\d{2}-\d{2}\.txt$")
DEFAULT_MESSAGE = "I want to be in CloudTeam :)"


def credential():
    from azure.identity import DefaultAzureCredential
    return DefaultAzureCredential(exclude_interactive_browser_credential=True)


def sb_client(args):
    if args.sb_conn:
        return ServiceBusClient.from_connection_string(args.sb_conn)
    fqdn = args.namespace if "." in args.namespace else f"{args.namespace}.servicebus.windows.net"
    return ServiceBusClient(fully_qualified_namespace=fqdn, credential=credential())


def blob_client(args):
    if args.storage_conn:
        return BlobServiceClient.from_connection_string(args.storage_conn)
    return BlobServiceClient(account_url=args.account_url, credential=credential())


def retry(fn, what, attempts=10, delay=15):
    """Fresh RBAC role assignments can take a few minutes to propagate."""
    for i in range(1, attempts + 1):
        try:
            return fn()
        except Exception as exc:  # noqa: BLE001
            if i == attempts:
                raise
            print(f"   {what} failed ({type(exc).__name__}: {exc}); retry {i}/{attempts} in {delay}s")
            time.sleep(delay)


def build_messages(base, count):
    """count == 1 -> the exact assignment message.
    count  > 1 -> unique suffix per message so every blob can be matched to its message,
                  plus a run id so leftovers from earlier runs are never counted."""
    if count == 1:
        return [base]
    run_id = uuid.uuid4().hex[:6]
    return [f"{base} #{i}/{count} (run {run_id})" for i in range(1, count + 1)]


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--namespace", help="Service Bus namespace (name or FQDN)")
    p.add_argument("--sb-conn", help="Service Bus connection string (local emulator)")
    p.add_argument("--queue", required=True)
    p.add_argument("--account-url", help="https://<account>.blob.core.windows.net/")
    p.add_argument("--storage-conn", help="Storage connection string (Azurite)")
    p.add_argument("--container", required=True)
    p.add_argument("--message", default=DEFAULT_MESSAGE)
    p.add_argument("--count", type=int, default=1,
                   help="number of messages to send; >1 adds a unique suffix to each (default 1)")
    p.add_argument("--timeout", type=int, default=900, help="seconds to wait for the blobs (spot node cold start!)")
    p.add_argument("--create-container", action="store_true", help="create the container if missing (local only)")
    p.add_argument("--send-only", action="store_true")
    p.add_argument("--trigger-cmd", help="local only: command that plays KEDA's role after sending, "
                                         "e.g. 'docker compose -f local/docker-compose.yml run --rm worker'. "
                                         "Run once per message.")
    args = p.parse_args()

    if not (args.namespace or args.sb_conn) or not (args.account_url or args.storage_conn):
        p.error("need --namespace or --sb-conn, and --account-url or --storage-conn")
    if args.count < 1:
        p.error("--count must be >= 1")

    expected = build_messages(args.message, args.count)

    with blob_client(args) as bsc:
        container = bsc.get_container_client(args.container)
        if args.create_container and not container.exists():
            container.create_container()

        before = set(retry(lambda: [b.name for b in container.list_blobs()], "list blobs"))
        print(f">> {len(before)} blobs already in '{args.container}'")

        def send():
            with sb_client(args) as sbc, sbc.get_queue_sender(args.queue) as sender:
                sender.send_messages([ServiceBusMessage(m) for m in expected])

        retry(send, "send messages")
        print(f">> sent {len(expected)} message(s) to '{args.queue}':")
        for m in expected:
            print(f"     {m!r}")
        if args.send_only:
            return 0
        if args.trigger_cmd:
            for i in range(len(expected)):
                print(f">> running worker locally ({i + 1}/{len(expected)}): {args.trigger_cmd}")
                subprocess.run(args.trigger_cmd, shell=True, check=True)

        pending = set(expected)      # messages still waiting for their blob
        found = {}                   # message -> blob name
        seen = set(before)           # blobs already inspected
        deadline = time.time() + args.timeout
        while pending and time.time() < deadline:
            for b in container.list_blobs():
                if b.name in seen:
                    continue
                seen.add(b.name)
                content = container.download_blob(b.name).readall().decode("utf-8")
                if content not in pending:
                    continue  # unrelated blob (another run / another sender)
                if not NAME_RE.match(b.name):
                    print(f"FAIL: blob '{b.name}' has the right content but a wrong name format")
                    return 1
                pending.discard(content)
                found[content] = b.name
                print(f"   ok  {b.name}  <-  {content!r}")
            if pending:
                print(f"   waiting for {len(pending)}/{len(expected)} blob(s)... ({int(deadline - time.time())}s left)")
                time.sleep(10)

    if pending:
        print(f"FAIL: {len(pending)} of {len(expected)} message(s) produced no blob within {args.timeout}s "
              "(check: kubectl -n cloudteam get scaledjob,jobs,pods; kubectl get nodeclaims)")
        return 1
    print(f"PASS: {len(found)}/{len(expected)} message(s) stored as correctly named blobs")
    return 0


if __name__ == "__main__":
    sys.exit(main())
