"""Stuck-message sweep and alerts for the background app wake (plan 123 P1b).

A message to a chat the daemon does not host is queued in the chat's own Codex
queue and the running desktop app is asked, in the background, to take the chat.
If the app is not running, cctrl waits (it never starts the app). This module is
what keeps that wait from being silent:

  - one sweep per host, at most once per SWEEP_INTERVAL, run from a bridge daemon loop;
  - at most one retry wake per message (two wakes ever), only when the app is
    now running and the chat is not held (wake_app checks both);
  - one alert per message after `messaging.codex.appWakeAlertMinutes`
    (default: the queued-warning threshold), to the sender and the fleet-manager
    peer by mailbox only, never to the stuck chat's own peer.

An alert is a plain mailbox note. It is not a bridge ledger row and not an
app-queue receipt, so the sweep never sees it: an alert cannot raise an alert.

Everything with side effects is injected (queue reader, wake, mailbox send, peer
list, clock), so tests use fakes.
"""
from __future__ import annotations

import fcntl
import json
import os
import time
from typing import Any, Callable

SWEEP_INTERVAL = 60.0
RETRY_AFTER = 60.0
MAX_WAKES = 2
RECEIPT_MAX_AGE = 7 * 86400.0
ALERT_SUBJECT = "[cctrl alert] message still waiting for the desktop app"
LAUNCH_SUBJECT = "[cctrl alert] the app wake started the desktop app"
WHY = {
    "app-not-running": "the ChatGPT desktop app is not running (cctrl never starts it)",
    "no-gui-login": "nobody is logged in to the desktop on that Mac, so the app cannot be running",
    "failed": "the wake call failed",
    "requested": "the app was asked to open the chat but has not taken it",
    "wake-disabled": "the app wake is switched off",
    "already-open-in-app": "the chat is open in the desktop app but has not run the message yet (it may be busy)",
    "foreign-writer": "another Codex process (a CLI or tmux session) holds the chat",
    "holder-unknown": "cctrl cannot tell who holds the chat",
    "cooldown": "the app was woken a moment ago and has not taken the chat",
    "timeout": "the wake did not fit into the send",
}


def alert_minutes(config_value: Callable[..., Any], queued_warn_minutes: Callable[[], float]) -> float:
    value = config_value("messaging", "codex", "appWakeAlertMinutes", default=None)
    if isinstance(value, (int, float)) and not isinstance(value, bool) and value > 0:
        return float(value)
    return float(queued_warn_minutes())


def why_text(wake: dict[str, Any] | None) -> str:
    wake = wake or {}
    key = wake.get("reason") if wake.get("status") in {"skipped", "failed"} else wake.get("status")
    if wake.get("status") == "failed":
        key = "failed"
    return WHY.get(str(key), "the message is still in the chat's queue")


def latest_app_wake(store: Any, mid: str) -> dict[str, Any] | None:
    """Detail of the newest app-wake event of a ledger row, or None."""
    with store.db() as db:
        row = db.execute("SELECT detail,at FROM events WHERE id=? AND kind='app-wake' ORDER BY seq DESC", (mid,)).fetchone()
    if not row or not row[0]:
        return None
    try:
        value = json.loads(row[0])
    except ValueError:
        return None
    return {**value, "at": row[1]} if isinstance(value, dict) else None


def record_wake(store: Any, mid: str, wake: dict[str, Any], previous: dict[str, Any] | None = None) -> dict[str, Any]:
    """Append an app-wake event: the result and the running count of `open` calls."""
    count = int((previous or {}).get("count") or 0) + (1 if wake.get("opened") else 0)
    detail = {"status": wake.get("status"), "reason": wake.get("reason"), "count": count,
              **({"switched_off": True} if wake.get("switched_off") else {})}
    store.note(mid, "app-wake", detail)
    return detail


def _alerted_at(store: Any, mid: str) -> float | None:
    with store.db() as db:
        row = db.execute("SELECT at FROM events WHERE id=? AND kind='stuck-alert' ORDER BY seq LIMIT 1", (mid,)).fetchone()
    return row[0] if row else None


def sweep_due(state_file: str, now: float, interval: float = SWEEP_INTERVAL) -> bool:
    """True for the one caller that may sweep now: takes the host-wide lock without waiting and
    records the time. Another daemon on the host (or a sweep a moment ago) gets False."""
    try:
        os.makedirs(os.path.dirname(state_file), mode=0o700, exist_ok=True)
        with open(state_file + ".lock", "a+") as lock:
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                return False
            try:
                with open(state_file, encoding="utf-8") as seen:
                    last = float(seen.read().strip() or 0)
            except (OSError, ValueError):
                last = 0.0
            if 0 <= now - last < interval:
                return False
            tmp = f"{state_file}.{os.getpid()}.tmp"
            with open(tmp, "w", encoding="utf-8") as handle:
                handle.write(repr(now))
            os.replace(tmp, state_file)
            return True
    except OSError:
        return False


class Alerter:
    """Sends stuck alerts by mailbox only.

    peers_fn() -> list of peer dicts (name, provider_task_id, role, orch_kind).
    send_fn(peer, subject, body) -> True when the mailbox accepted it.
    sender_peer_fn(actor) -> peer name for a bridge sender actor, or None.
    """

    def __init__(self, peers_fn: Callable[[], list[dict[str, Any]]],
                 send_fn: Callable[[str, str, str], bool],
                 sender_peer_fn: Callable[[str], str | None] | None = None):
        self._peers_fn, self._send, self._sender_peer = peers_fn, send_fn, sender_peer_fn
        self._peers: list[dict[str, Any]] | None = None

    def peers(self) -> list[dict[str, Any]]:
        if self._peers is None:
            try:
                self._peers = [p for p in self._peers_fn() if isinstance(p, dict) and isinstance(p.get("name"), str)]
            except Exception:
                self._peers = []
        return self._peers

    def fleet_managers(self) -> list[str]:
        return [p["name"] for p in self.peers()
                if p.get("role") == "orchestrator" and p.get("orch_kind") == "fleet" and p.get("host", "local") in {"local", None}]

    def peers_of_thread(self, thread_id: str) -> list[str]:
        return [p["name"] for p in self.peers() if p.get("provider_task_id") == thread_id]

    def targets(self, item: dict[str, Any]) -> list[str]:
        """Sender and fleet manager, never the stuck chat's own peer."""
        names: list[str] = []
        sender = item.get("sender_peer")
        if not sender and item.get("sender_actor") and self._sender_peer:
            try:
                sender = self._sender_peer(item["sender_actor"])
            except Exception:
                sender = None
        if sender:
            names.append(sender)
        names.extend(self.fleet_managers())
        own = set(self.peers_of_thread(item["thread"])) | ({item["recipient_peer"]} if item.get("recipient_peer") else set())
        out: list[str] = []
        for name in names:
            if name not in own and name not in out:
                out.append(name)
        return out

    def alert(self, items: list[dict[str, Any]], *, subject: str = ALERT_SUBJECT, intro: str | None = None) -> set[str]:
        """One mail per target listing the items it concerns. Returns ids of items at least one mail was accepted for."""
        per_target: dict[str, list[dict[str, Any]]] = {}
        for item in items:
            for name in self.targets(item):
                per_target.setdefault(name, []).append(item)
        delivered: set[str] = set()
        for name, listed in per_target.items():
            lines = [intro or "These messages are still waiting in a chat's queue. Do not resend them: that duplicates the message.", ""]
            for item in listed:
                lines.append(f"- message {item['id']} to {item['recipient']}, waiting {item['age_minutes']} min: {item['why']}")
            lines += ["", "To fix it: open the ChatGPT desktop app (or the chat in it); the queue then runs by itself."]
            try:
                ok = self._send(name, subject, "\n".join(lines))
            except Exception:
                ok = False
            if ok:
                delivered.update(item["id"] for item in listed)
        return delivered


LAUNCH_WHY = "the wake started the desktop app, which cctrl never does on purpose"
LAUNCH_INTRO = ("The app wake launched the ChatGPT desktop app (it quit between cctrl's check and the wake). "
                "The message is queued and will run.")


def _launch_alert(alerter: Alerter, item: dict[str, Any]) -> bool:
    item = {**item, "age_minutes": 0, "why": LAUNCH_WHY}
    return item["id"] in alerter.alert([item], subject=LAUNCH_SUBJECT, intro=LAUNCH_INTRO)


def alert_launch_ledger(store: Any, alerter: Alerter, mid: str, thread: str, sender_actor: str | None) -> bool:
    """At-once alert that a wake launched the app: once per bridge message, recorded only when someone was told."""
    try:
        if store.has_event(mid, "app-launched-alert"):
            return False
        item = {"id": mid, "kind": "ledger", "thread": thread, "recipient": "codex:" + thread, "sender_actor": sender_actor}
        if not _launch_alert(alerter, item):
            return False
        store.note_once(mid, "app-launched-alert", {"why": LAUNCH_WHY})
        return True
    except Exception:
        return False


def alert_launch_receipt(path: str, alerter: Alerter) -> bool:
    """Same for a mailbox app-queue receipt: once per receipt (launch_alerted_at)."""
    try:
        with open(path, encoding="utf-8") as handle:
            receipt = json.load(handle)
        if not isinstance(receipt, dict) or receipt.get("launch_alerted_at"):
            return False
        item = {"id": receipt["attempt_id"], "kind": "mailbox", "thread": receipt["thread_id"],
                "recipient": receipt.get("recipient") or "codex:" + receipt["thread_id"],
                "recipient_peer": receipt.get("recipient"), "sender_peer": receipt.get("sender")}
        if not _launch_alert(alerter, item):
            return False
        _write_receipt(path, {**receipt, "launch_alerted_at": time.time()})
        return True
    except Exception:
        return False


def _ledger_items(store: Any, queued_ids: Callable[[str], set[str] | None], now: float) -> tuple[list[dict[str, Any]], int]:
    with store.db() as db:
        rows = [dict(r) for r in db.execute(
            "SELECT m.id,m.sender,m.recipient,m.created FROM messages m WHERE m.kind='message' AND m.status='queued' "
            "AND m.received IS NULL AND m.replied IS NULL AND m.recipient LIKE 'codex:%' "
            "AND EXISTS (SELECT 1 FROM events e WHERE e.id=m.id AND e.kind='app-wake') "
            "AND NOT EXISTS (SELECT 1 FROM events a WHERE a.id=m.id AND a.kind='stuck-alert') ORDER BY m.created LIMIT 200")]
    by_thread: dict[str, list[dict[str, Any]]] = {}
    for row in rows:
        by_thread.setdefault(row["recipient"].split(":", 1)[1], []).append(row)
    items, unchecked = [], 0
    for thread, group in by_thread.items():
        ids = queued_ids(thread)
        if ids is None:
            unchecked += len(group)
            continue
        for row in group:
            if row["id"] in ids:
                items.append({"id": row["id"], "kind": "ledger", "thread": thread, "recipient": row["recipient"],
                              "sender_actor": row["sender"], "created": row["created"],
                              "age_minutes": round((now - row["created"]) / 60, 1)})
    return items, unchecked


def receipt_files(receipts_dir: str | None, now: float, include_alerted: bool = False) -> list[tuple[str, dict[str, Any]]]:
    out = []
    if not receipts_dir or not os.path.isdir(receipts_dir):
        return out
    for name in sorted(os.listdir(receipts_dir)):
        if not name.endswith(".json") or name.endswith(".tmp"):
            continue
        path = os.path.join(receipts_dir, name)
        try:
            with open(path, encoding="utf-8") as handle:
                receipt = json.load(handle)
        except (OSError, ValueError):
            continue
        if (isinstance(receipt, dict) and receipt.get("app_queue") is True and receipt.get("outcome") == "queued"
                and not receipt.get("drained") and (include_alerted or not receipt.get("alerted_at"))
                and isinstance(receipt.get("thread_id"), str) and isinstance(receipt.get("attempt_id"), str)
                and isinstance(receipt.get("queued_at"), (int, float)) and now - receipt["queued_at"] < RECEIPT_MAX_AGE):
            out.append((path, receipt))
    return out


def _write_receipt(path: str, receipt: dict[str, Any]) -> None:
    tmp = f"{path}.{os.getpid()}.tmp"
    with open(tmp, "w", encoding="utf-8") as handle:
        json.dump(receipt, handle)
    os.replace(tmp, path)


def sweep(store: Any, *, now: float, queued_ids: Callable[[str], set[str] | None],
          wake: Callable[..., dict[str, Any]], alerter: Alerter, alert_after_minutes: float,
          receipts_dir: str | None = None) -> dict[str, Any]:
    """One pass over messages queued for chats the daemon does not host. Never raises."""
    summary: dict[str, Any] = {"stuck": 0, "retried": 0, "alerted": 0, "unchecked": 0}
    try:
        items, summary["unchecked"] = _ledger_items(store, queued_ids, now)
        for item in items:
            item["state"] = latest_app_wake(store, item["id"]) or {}
        receipts = receipt_files(receipts_dir, now)
        by_thread: dict[str, set[str] | None] = {}
        for path, receipt in receipts:
            thread = receipt["thread_id"]
            if thread not in by_thread:
                by_thread[thread] = queued_ids(thread)
            ids = by_thread[thread]
            if ids is None:
                summary["unchecked"] += 1
                continue
            if receipt["attempt_id"] not in ids:
                _write_receipt(path, {**receipt, "drained": True})
                continue
            items.append({"id": receipt["attempt_id"], "kind": "mailbox", "thread": thread, "path": path, "receipt": receipt,
                          "recipient": receipt.get("recipient") or "codex:" + thread, "recipient_peer": receipt.get("recipient"),
                          "sender_peer": receipt.get("sender"), "created": receipt["queued_at"],
                          "age_minutes": round((now - receipt["queued_at"]) / 60, 1),
                          "state": {"count": receipt.get("wake_count") or 0, **(receipt.get("wake") or {})}})
        summary["stuck"] = len(items)
        for item in items:
            state = item["state"]
            age = now - item["created"]
            if (not state.get("switched_off") and int(state.get("count") or 0) < MAX_WAKES and age >= RETRY_AFTER):
                result = wake(item["thread"])
                summary["retried"] += 1 if result.get("opened") else 0
                if item["kind"] == "ledger":
                    changed = result.get("opened") or (result.get("status"), result.get("reason")) != (state.get("status"), state.get("reason"))
                    if changed:
                        state = record_wake(store, item["id"], result, state)
                    if result.get("status") == "app-launched-by-wake":
                        alert_launch_ledger(store, alerter, item["id"], item["thread"], item.get("sender_actor"))
                else:
                    receipt = item["receipt"]
                    receipt["wake"] = {k: result[k] for k in ("status", "reason", "switched_off") if k in result}
                    receipt["wake_count"] = int(receipt.get("wake_count") or 0) + (1 if result.get("opened") else 0)
                    receipt["wake_at"] = now
                    _write_receipt(item["path"], receipt)
                    state = {"count": receipt["wake_count"], **receipt["wake"]}
                    if result.get("status") == "app-launched-by-wake":
                        alert_launch_receipt(item["path"], alerter)
                item["state"] = state
            item["why"] = why_text(state)
        due = [i for i in items if i["age_minutes"] >= alert_after_minutes]
        if due:
            delivered = alerter.alert(due)
            for item in due:
                if item["id"] not in delivered:
                    continue  # nobody could be told: try again next sweep, never silent
                summary["alerted"] += 1
                if item["kind"] == "ledger":
                    store.note_once(item["id"], "stuck-alert", {"why": item["why"]})
                else:
                    _write_receipt(item["path"], {**item["receipt"], "alerted_at": now})
    except Exception as exc:  # the sweep must never take the bridge down
        summary["error"] = str(exc) or exc.__class__.__name__
    return summary
