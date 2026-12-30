"""Output shaping of the read tools. The web app is mocked: no real mail, URL or token."""

from __future__ import annotations

import asyncio
import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
import server  # noqa: E402


def run(coro):
    return asyncio.run(coro)


def fake_gas(responses: dict, calls: list | None = None):
    async def _gas(op, **params):
        if calls is not None:
            calls.append((op, params))
        return responses[op]

    return _gas


def listing(snippet="x", date="Tue, 29 Dec 2026 00:36:38 -0500"):
    return {"messages": [{
        "id": "m1", "threadId": "t1", "date": date, "from": "a@example.com", "to": "b@example.com",
        "subject": "s", "snippet": snippet, "labelIds": ["INBOX"], "hasAttachments": False,
    }]}


def test_list_mail_unescapes_snippet(monkeypatch):
    monkeypatch.setattr(server, "gas", fake_gas({"list": listing("It&#39;s &lt;b&gt; &quot;ok&quot; &amp; done")}))
    out = run(server.list_mail())
    assert out["messages"][0]["snippet"] == 'It\'s <b> "ok" & done'


def test_read_mail_and_thread_unescape_snippet(monkeypatch):
    msg = {"id": "m1", "body": "hi", "snippet": "a &#39;b&#39;", "attachments": []}
    monkeypatch.setattr(server, "gas", fake_gas({"get": msg, "thread": {"id": "t1", "messages": [msg]}}))
    assert run(server.read_mail("m1"))["snippet"] == "a 'b'"
    assert run(server.read_thread("t1"))["messages"][0]["snippet"] == "a 'b'"


@pytest.mark.parametrize("raw,expected", [
    ("Tue, 29 Dec 2026 00:36:38 -0500", "2026-12-29T05:36:38Z"),
    ("Tue, 29 Dec 2026 12:36:38 +0700", "2026-12-29T05:36:38Z"),
    ("Tue, 29 Dec 2026 05:36:38 +0000", "2026-12-29T05:36:38Z"),
    ("Tue, 29 Dec 2026 05:36:38 GMT", "2026-12-29T05:36:38Z"),
    ("not a date", None),
    ("", None),
    (None, None),
])
def test_date_utc(raw, expected):
    assert server.date_utc(raw) == expected


def test_date_utc_in_all_tools(monkeypatch):
    msg = {"id": "m1", "body": "hi", "date": "Tue, 29 Dec 2026 12:36:38 +0700", "attachments": []}
    bad = {**msg, "date": "garbage"}
    monkeypatch.setattr(server, "gas", fake_gas({
        "list": listing(date="Tue, 29 Dec 2026 00:36:38 -0500"), "get": msg,
        "thread": {"id": "t1", "messages": [msg, bad]},
    }))
    listed = run(server.list_mail())["messages"][0]
    assert listed["date"] == "Tue, 29 Dec 2026 00:36:38 -0500" and listed["date_utc"] == "2026-12-29T05:36:38Z"
    read = run(server.read_mail("m1"))
    assert read["date"] == msg["date"] and read["date_utc"] == "2026-12-29T05:36:38Z"
    thread = run(server.read_thread("t1"))["messages"]
    assert [m["date_utc"] for m in thread] == ["2026-12-29T05:36:38Z", None]


def message_with_attachments():
    fake_id = "ANGjdJ" + "x" * 300  # built at runtime: long, token-like, fake
    return fake_id, {
        "id": "m1", "body": "hi", "attachments": [
            {"name": "a.txt", "mimeType": "text/plain", "size": 3, "attachmentId": fake_id},
        ],
    }


def test_attachment_ids_hidden_by_default(monkeypatch):
    fake_id, msg = message_with_attachments()
    monkeypatch.setattr(server, "gas", fake_gas({"get": msg, "thread": {"id": "t1", "messages": [msg]}}))
    expect = [{"name": "a.txt", "mimeType": "text/plain", "size": 3}]
    assert run(server.read_mail("m1"))["attachments"] == expect
    assert run(server.read_thread("t1"))["messages"][0]["attachments"] == expect
    assert fake_id not in str(run(server.read_mail("m1")))


def test_attachment_ids_on_request(monkeypatch):
    fake_id, msg = message_with_attachments()
    monkeypatch.setattr(server, "gas", fake_gas({"get": msg, "thread": {"id": "t1", "messages": [msg]}}))
    assert run(server.read_mail("m1", include_attachment_ids=True))["attachments"][0]["attachmentId"] == fake_id
    out = run(server.read_thread("t1", include_attachment_ids=True))
    assert out["messages"][0]["attachments"][0]["attachmentId"] == fake_id


def test_download_attachments_still_gets_ids_itself(monkeypatch, tmp_path):
    fake_id, msg = message_with_attachments()
    calls: list = []
    monkeypatch.setattr(server, "gas", fake_gas({"get": msg}, calls))

    async def fake_binary(op, **params):
        calls.append((op, params))
        return b"abc"

    monkeypatch.setattr(server, "gas_binary", fake_binary)
    out = run(server.download_attachments("m1", str(tmp_path), names=["a.txt"]))
    assert out["files"][0]["status"] == "saved"
    assert (tmp_path / "a.txt").read_bytes() == b"abc"
    assert ("attachment", {"messageId": "m1", "attachmentId": fake_id}) in calls
