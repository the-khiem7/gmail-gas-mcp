"""Gmail quota protection: list_mail clamp, retry on gmail_quota_exceeded only, serialized web app calls."""

from __future__ import annotations

import asyncio
import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
import server  # noqa: E402


@pytest.fixture(autouse=True)
def no_delay(monkeypatch):
    monkeypatch.setattr(server, "QUOTA_RETRY_DELAYS", (0.0, 0.0))


def quota() -> server.GasError:
    return server.GasError("gmail_quota_exceeded", "Gmail rate limit reached; wait about a minute and retry.")


@pytest.mark.parametrize("asked,sent", [(100, 25), (26, 25), (25, 25), (10, 10), (1, 1), (0, 1), (-5, 1)])
def test_list_mail_clamps_max_results(monkeypatch, asked, sent):
    seen = {}

    async def fake_gas(op, **params):
        seen.update(params)
        return {"messages": []}

    monkeypatch.setattr(server, "gas", fake_gas)
    asyncio.run(server.list_mail(max_results=asked))
    assert seen["maxResults"] == sent


def test_list_mail_default_is_25(monkeypatch):
    seen = {}

    async def fake_gas(op, **params):
        seen.update(params)
        return {"messages": []}

    monkeypatch.setattr(server, "gas", fake_gas)
    asyncio.run(server.list_mail())
    assert seen["maxResults"] == 25


def test_retry_succeeds_after_one_quota_error(monkeypatch):
    calls = []

    async def once(op, **params):
        calls.append(op)
        if len(calls) == 1:
            raise quota()
        return {"ok": True}

    monkeypatch.setattr(server, "_gas_once", once)
    assert asyncio.run(server.gas("list")) == {"ok": True}
    assert len(calls) == 2


def test_gives_up_after_two_retries_with_hint(monkeypatch):
    calls = []

    async def once(op, **params):
        calls.append(op)
        raise quota()

    monkeypatch.setattr(server, "_gas_once", once)
    with pytest.raises(server.GasError) as info:
        asyncio.run(server.gas("list"))
    assert len(calls) == 3
    assert info.value.code == "gmail_quota_exceeded"
    assert str(info.value).endswith("retry_after about 60 s.")


def test_backoff_delays_are_used(monkeypatch):
    slept = []

    async def fake_sleep(delay):
        slept.append(delay)

    async def once(op, **params):
        raise quota()

    monkeypatch.setattr(server, "QUOTA_RETRY_DELAYS", (15.0, 30.0))
    monkeypatch.setattr(server.asyncio, "sleep", fake_sleep)
    monkeypatch.setattr(server, "_gas_once", once)
    with pytest.raises(server.GasError):
        asyncio.run(server.gas("list"))
    assert slept == [15.0, 30.0]


@pytest.mark.parametrize("code", ["webapp_error", "webapp_auth_error", "bridge_network_error"])
def test_no_retry_for_other_codes(monkeypatch, code):
    calls = []

    async def once(op, **params):
        calls.append(op)
        raise server.GasError(code, "x")

    monkeypatch.setattr(server, "_gas_once", once)
    with pytest.raises(server.GasError) as info:
        asyncio.run(server.gas("list"))
    assert info.value.code == code
    assert len(calls) == 1


def test_parallel_calls_do_not_overlap(monkeypatch):
    state = {"active": 0, "peak": 0, "done": 0}

    async def once(op, **params):
        state["active"] += 1
        state["peak"] = max(state["peak"], state["active"])
        await asyncio.sleep(0.01)
        state["active"] -= 1
        state["done"] += 1
        return {}

    async def run():
        await asyncio.gather(*(server.gas("list") for _ in range(3)))

    monkeypatch.setattr(server, "_gas_once", once)
    asyncio.run(run())
    assert state["peak"] == 1
    assert state["done"] == 3
