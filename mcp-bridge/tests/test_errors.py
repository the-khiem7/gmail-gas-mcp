"""Cause codes and sanitizing of tool errors. No real web app and no real gcloud: everything is mocked."""

from __future__ import annotations

import asyncio
import subprocess
import sys
from pathlib import Path
from types import SimpleNamespace

import httpx
import pytest
from mcp.server.mcpserver.exceptions import ToolError

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
import server  # noqa: E402

FAKE_URL = "https://script.google.com/macros/s/AKfycbFAKEFAKEFAKEFAKE/exec"
FAKE_TOKEN = "ya" + "29." + "a0" + "FAKE" * 8  # built at runtime so no token-shaped literal is in the file
LEAKS = ("script.google.com", "AKfycb", "ya29", "FAKEFAKE", "http", "Bearer", "@", "Users")


def assert_clean(message: str) -> None:
    for leak in LEAKS:
        assert leak not in message, f"{leak!r} leaked in {message!r}"


class FakeResponse:
    def __init__(self, status: int, body=None, text: str = "") -> None:
        self.status_code = status
        self._body = body
        self.text = text

    def json(self):
        if self._body is None:
            raise ValueError("not json")
        return self._body


class FakeClient:
    def __init__(self, outcome) -> None:
        self.outcome = outcome

    async def post(self, *args, **kwargs):
        if isinstance(self.outcome, Exception):
            raise self.outcome
        return self.outcome


@pytest.fixture(autouse=True)
def no_quota_delay(monkeypatch):
    monkeypatch.setattr(server, "QUOTA_RETRY_DELAYS", (0.0, 0.0))


@pytest.fixture
def web(monkeypatch):
    async def fake_get(force: bool = False) -> str:
        return FAKE_TOKEN

    monkeypatch.setattr(server, "setting", lambda key, env: FAKE_URL)
    monkeypatch.setattr(server._token, "get", fake_get)

    def set_outcome(outcome):
        monkeypatch.setattr(server, "_client", lambda: FakeClient(outcome))

    return set_outcome


def call_gas() -> ToolError:
    with pytest.raises(ToolError) as info:
        asyncio.run(server.gas("list"))
    return info.value


def test_gas_error_is_tool_error():
    assert issubclass(server.GasError, ToolError)


def test_gcloud_failure_is_login_expired(monkeypatch):
    monkeypatch.setattr(
        subprocess, "run",
        lambda *a, **k: SimpleNamespace(returncode=1, stdout="", stderr=f"ERROR {FAKE_TOKEN} {FAKE_URL}"),
    )
    with pytest.raises(server.GasError) as info:
        server.GcloudToken()._run()
    assert info.value.code == "gcloud_login_expired"
    assert "gcloud auth login --enable-gdrive-access" in str(info.value)
    assert_clean(str(info.value))


def test_gcloud_missing(monkeypatch):
    def boom(*a, **k):
        raise FileNotFoundError(r"C:\Users\someone\gcloud.cmd")

    monkeypatch.setattr(subprocess, "run", boom)
    with pytest.raises(server.GasError) as info:
        server.GcloudToken()._run()
    assert info.value.code == "gcloud_not_found"
    assert_clean(str(info.value))


@pytest.mark.parametrize("error", [
    "Exception: Service invoked too many times for one day: gmail.",
    "Quota exceeded for quota metric 'Queries' per minute per user",
    "User-rate limit exceeded",
])
def test_quota(web, error):
    web(FakeResponse(200, {"ok": False, "error": error}))
    err = call_gas()
    assert err.code == "gmail_quota_exceeded"
    assert "retry_after about 60 s" in str(err)


@pytest.mark.parametrize("status,error", [
    (200, "Unauthorized"),
    (200, "The caller does not have permission"),
    (403, None),
    (401, "x"),
])
def test_auth(web, status, error):
    web(FakeResponse(status, {"ok": False, "error": error}))
    assert call_gas().code == "webapp_auth_error"


def test_authorization_needed_page(web):
    web(FakeResponse(200, None, text="<html>Authorization needed</html>"))
    assert call_gas().code == "webapp_auth_error"


def test_non_json_403(web):
    web(FakeResponse(403, None, text="<html>forbidden</html>"))
    assert call_gas().code == "webapp_auth_error"


def test_non_json_500(web):
    web(FakeResponse(500, None, text="oops"))
    err = call_gas()
    assert err.code == "webapp_error"
    assert "500" in str(err)


def test_other_error_is_sanitized_and_capped(web):
    nasty = (
        f"Message not found at {FAKE_URL} for owner@example.com with Bearer {FAKE_TOKEN} "
        f"{FAKE_TOKEN} in C:\\Users\\kai\\secret.txt " + "x " * 400
    )
    web(FakeResponse(200, {"ok": False, "error": nasty}))
    err = call_gas()
    assert err.code == "webapp_error"
    assert "Message not found" in str(err)
    assert_clean(str(err))
    assert len(str(err)) < 400


def test_network_error_hides_url_and_text(web):
    web(httpx.ConnectError(f"connect failed for {FAKE_URL} using {FAKE_TOKEN}"))
    err = call_gas()
    assert err.code == "bridge_network_error"
    assert_clean(str(err))


def test_timeout_is_network_error(web):
    web(httpx.ReadTimeout(f"timed out {FAKE_URL}"))
    err = call_gas()
    assert err.code == "bridge_network_error"
    assert_clean(str(err))


def test_missing_url(monkeypatch):
    monkeypatch.setattr(server, "setting", lambda key, env: "")
    err = call_gas()
    assert err.code == "bridge_not_configured"


def test_relative_dest_dir():
    with pytest.raises(server.GasError) as info:
        server._target_dir("relative\\dir")
    assert info.value.code == "invalid_argument"


def test_sanitize_strips_everything():
    out = server.sanitize(f"see {FAKE_URL} Bearer {FAKE_TOKEN} {FAKE_TOKEN} a@b.com")
    assert_clean(out)
    assert len(server.sanitize("y " * 500)) <= server.REASON_MAX_CHARS


def test_not_found_code_and_hint(web):
    web(FakeResponse(200, {"ok": False, "error": "API call to gmail.users.messages.get failed with error: Requested entity was not found."}))
    err = call_gas()
    assert err.code == "not_found"
    assert "message or thread id is wrong, or the message was deleted" in str(err)
    assert_clean(str(err))


def test_not_found_by_status_404():
    err = server.classify_webapp_error("Not Found", 404)
    assert err.code == "not_found"
    assert server.classify_webapp_error("Message not found", 200).code == "webapp_error"


def test_sanitize_keeps_dotted_method_name():
    out = server.sanitize("API call to gmail.users.messages.get failed with error: Requested entity was not found.")
    assert "gmail.users.messages.get" in out and "[token]" not in out


def test_sanitize_still_masks_tokens_next_to_method_name():
    b64 = "Ab3" + "xY9_-" * 8  # url-safe, digits and symbols
    dotted = "eyJhbGciOi" + "." + "eyJzdWIiOiIx" + "." + "c2lnbmF0dXJl" + "9" * 4
    letters_long = "a" * 30  # no dots, letters only
    out = server.sanitize(f"gmail.users.messages.get {FAKE_TOKEN} Bearer {b64} {dotted} {letters_long} {'AKfycb' + 'Z' * 40}")
    assert "gmail.users.messages.get" in out
    for leak in (FAKE_TOKEN, b64, dotted, letters_long, "AKfycb", "Bearer"):
        assert leak not in out
