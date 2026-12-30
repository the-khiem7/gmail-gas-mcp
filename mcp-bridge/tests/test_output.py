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


GMAIL = """Thanks, that works for me.

On Tue, Dec 29, 2026 at 12:36 PM Alice Example <alice@example.com>
wrote:

> Can we meet on Friday?
>
> Alice
"""

GMAIL_ONE_LINE = "Sounds good.\n\nOn Tue, 29 Dec 2026 at 12:36, Alice <alice@example.com> wrote:\n> older text\n"

OUTLOOK = """Please see my answer below.

Bob

________________________________
From: Alice Example <alice@example.com>
Sent: Tuesday, December 29, 2026 12:36 PM
To: Bob <bob@example.com>
Subject: RE: plan

older text
"""

OUTLOOK_MARKER = "Done.\n\n-----Original Message-----\nFrom: Alice\nSent: Monday\nolder text\n"

VIETNAMESE = "Cảm ơn bạn, mình đã nhận được.\n\nVào Th 3, 29 thg 12, 2026 vào lúc 12:36 Alice <alice@example.com> đã viết:\n\n> nội dung cũ\n"

INLINE = "Answer one.\n> quoted line\nAnswer two.\n"


@pytest.mark.parametrize("text,expected", [
    (GMAIL, "Thanks, that works for me."),
    (GMAIL_ONE_LINE, "Sounds good."),
    (OUTLOOK, "Please see my answer below.\n\nBob"),
    (OUTLOOK_MARKER, "Done."),
    (VIETNAMESE, "Cảm ơn bạn, mình đã nhận được."),
    (INLINE, "Answer one.\nAnswer two."),
])
def test_strip_quoted(text, expected):
    assert server.strip_quoted(text) == (expected, True)


@pytest.mark.parametrize("text", [
    "No quotes here.\nJust text.\n",
    "> only quoted\n> more quoted\n",
    "On Monday we agreed to meet.\nNothing wrote: here at the end of a header.\n",
    "From: Alice\nSent: Monday\nforwarded text only\n",
    "",
])
def test_strip_quoted_keeps_original(text):
    assert server.strip_quoted(text) == (text, False)


def test_strip_quoted_crlf_without_quotes_is_unchanged():
    text = "Hello.\r\nBye.\r\n"
    assert server.strip_quoted(text) == (text, False)


QUOTES_ONLY = "> only quoted\n> more quoted\n"


def _flags(monkeypatch, body, strip):
    msg = {"id": "m1", "body": body, "attachments": []}
    monkeypatch.setattr(server, "gas", fake_gas({"get": msg, "thread": {"id": "t1", "messages": [msg]}}))
    one = run(server.read_mail("m1", strip_quotes=strip))
    many = run(server.read_thread("t1", strip_quotes=strip))["messages"][0]
    return one, many


@pytest.mark.parametrize("body,expected", [
    (GMAIL, True),                       # quoted text removed
    ("Hello.\r\nBye.\r\n", False),       # nothing to remove (CRLF)
    ("Hello.\n", False),                 # nothing to remove
    (QUOTES_ONLY, False),                # would leave nothing: original kept
])
def test_quotes_stripped_reflects_removal(monkeypatch, body, expected):
    for out in _flags(monkeypatch, body, True):
        assert out["quotes_stripped"] is expected
        if not expected:
            assert out["body"] == body.replace("\r\n", "\n")


@pytest.mark.parametrize("body", [GMAIL, "Hello.\n", QUOTES_ONLY])
def test_quotes_stripped_absent_when_disabled(monkeypatch, body):
    for out in _flags(monkeypatch, body, False):
        assert "quotes_stripped" not in out and out["body"] == body.replace("\r\n", "\n")


@pytest.mark.parametrize("strip", [True, False])
def test_body_is_always_lf(monkeypatch, strip):
    body = "Hello.\r\nLine two.\rLine three.\r\n\r\nOn Tue, 29 Dec 2026, A <a@example.com> wrote:\r\n> quoted\r\n"
    for out in _flags(monkeypatch, body, strip):
        assert "\r" not in out["body"]
        assert out["body"].startswith("Hello.\nLine two.\nLine three.")
        assert out["quotes_stripped"] is True if strip else "quotes_stripped" not in out


def test_max_chars_counts_lf_either_way(monkeypatch):
    msg = {"id": "m1", "body": "ab\r\ncd\r\nef", "attachments": []}
    monkeypatch.setattr(server, "gas", fake_gas({"get": msg}))
    for strip in (True, False):
        out = run(server.read_mail("m1", max_chars=5, strip_quotes=strip))
        assert out["body"] == "ab\ncd" and out["body_truncated"] is True


def test_strip_quotes_in_tools(monkeypatch):
    msg = {"id": "m1", "body": GMAIL, "attachments": []}
    plain = {"id": "m2", "body": "Hello.", "attachments": []}
    monkeypatch.setattr(server, "gas", fake_gas({"get": msg, "thread": {"id": "t1", "messages": [msg, plain]}}))
    default = run(server.read_mail("m1"))
    assert default["body"] == GMAIL and "quotes_stripped" not in default
    out = run(server.read_mail("m1", strip_quotes=True))
    assert out["body"] == "Thanks, that works for me." and out["quotes_stripped"] is True
    thread = run(server.read_thread("t1", strip_quotes=True))["messages"]
    assert [m["quotes_stripped"] for m in thread] == [True, False]
    assert thread[1]["body"] == "Hello."


SNIPPET_BODY = "Thanks, see you Friday. Best Regards, Sam"


@pytest.mark.parametrize("header", [
    "On Thu, Dec 24, 2026 at 8:38 AM Sam Example <sam@example.com> wrote: Hi all, old text",
    "Vào Th 5, 24 thg 12, 2026 vào lúc 08:38 Sam Example <sam@example.com> đã viết: Chào, old text",
    "-----Original Message----- From: Sam Example Sent: Thursday Subject: x old text",
    "From: Sam Example <sam@example.com> Sent: Thursday, December 24, 2026 8:38 AM To: Lee old text",
])
def test_list_mail_strip_quotes_cuts_each_header_style(monkeypatch, header):
    monkeypatch.setattr(server, "gas", fake_gas({"list": listing(f"{SNIPPET_BODY} {header}")}))
    msg = run(server.list_mail(strip_quotes=True))["messages"][0]
    assert msg["snippet"] == SNIPPET_BODY
    assert msg["quotes_stripped"] is True


def test_list_mail_strip_quotes_ignores_earlier_on_in_prose(monkeypatch):
    text = "On Monday we agreed. Thanks. On Thu, Dec 24, 2026 at 8:38 AM Sam <s@example.com> wrote: Hi"
    monkeypatch.setattr(server, "gas", fake_gas({"list": listing(text)}))
    msg = run(server.list_mail(strip_quotes=True))["messages"][0]
    assert msg["snippet"] == "On Monday we agreed. Thanks."


def test_list_mail_strip_quotes_no_header(monkeypatch):
    monkeypatch.setattr(server, "gas", fake_gas({"list": listing("Plain note. On Monday we meet.")}))
    msg = run(server.list_mail(strip_quotes=True))["messages"][0]
    assert msg["snippet"] == "Plain note. On Monday we meet."
    assert msg["quotes_stripped"] is False


def test_list_mail_strip_quotes_keeps_original_when_cut_would_empty(monkeypatch):
    text = "On Thu, Dec 24, 2026 at 8:38 AM Sam <s@example.com> wrote: Hi"
    monkeypatch.setattr(server, "gas", fake_gas({"list": listing(text)}))
    msg = run(server.list_mail(strip_quotes=True))["messages"][0]
    assert msg["snippet"] == text
    assert msg["quotes_stripped"] is False


def test_list_mail_strip_quotes_off_leaves_output_unchanged(monkeypatch):
    text = f"{SNIPPET_BODY} On Thu, Dec 24, 2026 at 8:38 AM Sam <s@example.com> wrote: Hi"
    monkeypatch.setattr(server, "gas", fake_gas({"list": listing(text)}))
    msg = run(server.list_mail())["messages"][0]
    assert msg["snippet"] == text
    assert "quotes_stripped" not in msg


@pytest.mark.parametrize("tail", ["On Sat", "On Thu, Dec 24, 2026 at 8:38 AM Sam <s@example.com>"])
def test_list_mail_strip_quotes_leaves_trailing_header_fragment(monkeypatch, tail):
    text = f"{SNIPPET_BODY} {tail}"
    monkeypatch.setattr(server, "gas", fake_gas({"list": listing(text)}))
    msg = run(server.list_mail(strip_quotes=True))["messages"][0]
    assert msg["snippet"] == text
    assert msg["quotes_stripped"] is False
