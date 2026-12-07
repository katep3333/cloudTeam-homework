import re
from datetime import datetime, timezone
from unittest.mock import MagicMock

import pytest
from azure.core.exceptions import ResourceExistsError

import main

MESSAGE = "I want to be in CloudTeam :)"
NAME_RE = re.compile(r"^\d{4}-\d{2}-\d{2}-\d{2}-\d{2}-\d{2}\.txt$")


def fake_message(body=MESSAGE):
    msg = MagicMock()
    msg.message_id = "abc"
    msg.body = iter([body.encode("utf-8")])  # SDK yields byte chunks
    return msg


def test_filename_format():
    ts = datetime(2026, 12, 7, 9, 5, 3, tzinfo=timezone.utc)
    assert main.generate_filename(ts) == "2026-12-07-09-05-03.txt"
    assert NAME_RE.match(main.generate_filename())


def test_body_decoding_variants():
    for body in (iter([b"I want ", b"to be in CloudTeam :)"]), MESSAGE.encode(), MESSAGE):
        m = MagicMock(body=body)
        assert main.message_body_as_text(m) == MESSAGE


def test_happy_path_uploads_then_completes():
    receiver, container = MagicMock(), MagicMock()
    msg = fake_message()
    receiver.receive_messages.return_value = [msg]

    name = main.process_one(receiver, container, wait_seconds=1)

    assert NAME_RE.match(name)
    container.upload_blob.assert_called_once()
    kwargs = container.upload_blob.call_args.kwargs
    assert kwargs["data"].decode() == MESSAGE
    assert kwargs["overwrite"] is False
    receiver.complete_message.assert_called_once_with(msg)
    receiver.abandon_message.assert_not_called()


def test_empty_queue_is_noop():
    receiver, container = MagicMock(), MagicMock()
    receiver.receive_messages.return_value = []
    assert main.process_one(receiver, container, wait_seconds=1) is None
    container.upload_blob.assert_not_called()


def test_upload_failure_abandons_message():
    receiver, container = MagicMock(), MagicMock()
    msg = fake_message()
    receiver.receive_messages.return_value = [msg]
    container.upload_blob.side_effect = RuntimeError("storage down")

    with pytest.raises(RuntimeError):
        main.process_one(receiver, container, wait_seconds=1)
    receiver.abandon_message.assert_called_once_with(msg)
    receiver.complete_message.assert_not_called()


def test_same_second_collision_moves_to_next_second():
    container = MagicMock()
    container.upload_blob.side_effect = [ResourceExistsError("exists"), None]
    times = iter([
        datetime(2026, 1, 1, 0, 0, 0, tzinfo=timezone.utc),
        datetime(2026, 1, 1, 0, 0, 1, tzinfo=timezone.utc),
    ])
    name = main.upload_with_timestamp(container, MESSAGE, clock=lambda: next(times), sleep=lambda _: None)
    assert name == "2026-01-01-00-00-01.txt"
