#!/usr/bin/env python3
"""Single-attempt mailbox wakeup through the existing desktop App Server."""
from __future__ import annotations
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import signal
import time
from contextlib import contextmanager
import sys
import app_host as app_host_registry
from codex_app_server import AppServerClient, Timeouts, discover_runtime, AdapterError



class OperationTimeout(TimeoutError):
    """The entire helper operation exhausted its bounded mailbox-lock budget."""


@contextmanager
def operation_deadline(seconds):
    if not isinstance(seconds, (int, float)) or not 0 < seconds <= 4:
        raise ValueError('overall timeout must be positive and at most 4 seconds')
    previous_handler = signal.getsignal(signal.SIGALRM)
    previous_timer = signal.getitimer(signal.ITIMER_REAL)
    def expired(signum, frame):
        raise OperationTimeout('overall desktop delivery operation timed out')
    signal.signal(signal.SIGALRM, expired)
    signal.setitimer(signal.ITIMER_REAL, seconds)
    try:
        yield
    finally:
        signal.setitimer(signal.ITIMER_REAL, 0)
        signal.signal(signal.SIGALRM, previous_handler)
        if previous_timer[0] or previous_timer[1]:
            signal.setitimer(signal.ITIMER_REAL, *previous_timer)


def error_detail(exc):
    if isinstance(exc, AdapterError):
        return exc.as_dict()
    if isinstance(exc, OperationTimeout):
        return {'phase': 'overall-operation', 'reason': str(exc)}
    return None


def save_receipt(path, value):
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary = path.with_name(path.name + f'.{os.getpid()}.tmp')
    with temporary.open('x') as handle:
        json.dump(value, handle)
        handle.flush()
        os.fsync(handle.fileno())
    os.replace(temporary, path)


def checked_thread(response, thread_id, cwd):
    thread = response.get('thread') if isinstance(response, dict) else None
    if not isinstance(thread, dict) or thread.get('id') != thread_id:
        raise ValueError('thread/read returned a different or malformed thread')
    if not isinstance(thread.get('cwd'), str) or os.path.realpath(thread['cwd']) != os.path.realpath(cwd):
        raise ValueError('thread cwd does not match registered peer')
    # The Codex Thread object has no `archived` field; the archive check is archived_state().
    return thread


ARCHIVED_REASON = 'thread is archived'


def archived_state(thread_id, path, codex_home):
    """True / False / None (unknown) from the Codex state db (read-only), else the rollout path.

    Archive fix (a), Matthew 2026-12-04: the same source bridge_codex uses. Imported
    lazily: bridge_codex imports codex_app_server and app_host.
    """
    try:
        import bridge_codex
        return bridge_codex._archived(thread_id, path, codex_home)
    except Exception:
        return None


def archived_result():
    return {'status': 'failed', 'reason': ARCHIVED_REASON, 'archived': True}


def marker_present(value, marker):
    # Only user message text is evidence of submission; agent echoes are not.
    for turn in value.get('turns', []):
        if not isinstance(turn, dict):
            raise ValueError('malformed turn history')
        for item in turn.get('items', []):
            if isinstance(item, dict) and item.get('type') == 'userMessage':
                for content in item.get('content', []):
                    if isinstance(content, dict) and content.get('type') == 'text' and marker in content.get('text', ''):
                        return True
    return False


def _int_or_none(value):
    return value if type(value) is int else None


def deliver(client, **kwargs):
    # Open question 6 (2026-12-07): an unknown archive state still fails open (a state db
    # schema drift must not block all mail), but the result says so.
    seen = {}
    result = _deliver(client, archive_seen=seen, **kwargs)
    if seen.get('state', 'unchecked') is None and isinstance(result, dict) and not result.get('archived'):
        result['archive_state'] = 'unknown'
    return result


def _deliver(client, *, thread_id, cwd, body, attempt_id, receipt_file, app_owned, dry_run=False, verify_only=False, codex_home=None, app_host=None, lock_runner=None, archive_seen=None):
    archive_seen = {} if archive_seen is None else archive_seen
    # app_host is the cctrl record's value for this chat: only 'daemon' may be resumed on the
    # daemon. Every other value (desktop, unset, none, unknown, None) gets the desktop-app
    # ownership check, is queued (notLoaded) or deferred (idle), and is never resumed or sent
    # a turn here (fail closed).
    if not app_owned:
        return {'status': 'failed', 'reason': 'verified app ownership assertion required'}
    if not re.fullmatch(r'[A-Za-z0-9_-]{1,160}', thread_id):
        return {'status': 'failed', 'reason': 'invalid thread ID'}
    if not re.fullmatch(r'[A-Za-z0-9_-]{1,160}', attempt_id):
        return {'status': 'failed', 'reason': 'invalid attempt ID'}
    marker = f'[cctrl-delivery:{attempt_id}]'
    receipt = {'thread_id': thread_id, 'attempt_id': attempt_id, 'body_sha256': hashlib.sha256(body.encode()).hexdigest()}
    submitted = False
    extra = {}
    try:
        old = None
        if receipt_file and Path(receipt_file).exists():
            old = json.loads(Path(receipt_file).read_text())
            if any(old.get(key) != value for key, value in receipt.items()):
                raise ValueError('receipt identity or body mismatch')
        if codex_home is not None:
            if not isinstance(codex_home, str) or not os.path.isabs(codex_home):
                raise ValueError('connected server returned invalid codexHome')
            # Archive fix (a): an archived chat is refused before any lock check, read,
            # resume or queue, in every mode (delivery, dry run, verify).
            archive_seen['state'] = archived_state(thread_id, None, codex_home)
            if archive_seen['state'] is True:
                return archived_result()
            lock = Path(codex_home) / 'thread-writer-locks' / (thread_id + '.lock')
            if app_host != 'daemon':
                # Any chat the daemon does not host (desktop, untagged, no record) is the desktop app's
                # to hold: it holds the lock and the daemon has not loaded it. Pass on "no lock" (app
                # closed) or "the app holds it"; fail on
                # anything else. Never the daemon loaded-thread check below.
                own = tuple(pid for pid in (os.getpid(), _int_or_none(getattr(client, 'pid', None))) if pid is not None)
                version = getattr(client, 'daemon_version', None)
                holder = app_host_registry.classify_lock_holder(
                    str(lock), daemon_pid=_int_or_none(version.get('pid')) if isinstance(version, dict) else None,
                    own_pids=own, run=lock_runner)
                if holder['status'] not in {'none', 'app'}:
                    raise ValueError('app-hosted chat is held by something other than the desktop app: ' + holder['reason'])
            elif lock.exists():
                cursor = None
                seen = set()
                found = False
                for _ in range(100):
                    params = {'limit': 1000}
                    if cursor is not None:
                        params['cursor'] = cursor
                    loaded = client.request('thread/loaded/list', params)
                    ids = loaded.get('data') if isinstance(loaded, dict) else None
                    if not isinstance(ids, list) or any(not isinstance(item, str) for item in ids):
                        raise ValueError('malformed loaded-thread ownership response')
                    if thread_id in ids:
                        found = True
                        break
                    cursor = loaded.get('nextCursor')
                    if cursor is None:
                        break
                    if not isinstance(cursor, str) or not cursor or cursor in seen:
                        raise ValueError('invalid loaded-thread pagination cursor')
                    seen.add(cursor)
                if not found:
                    raise ValueError('writer lock belongs to a thread not loaded by connected desktop server')
        thread = checked_thread(client.thread_read(thread_id, include_turns=False), thread_id, cwd)
        # Second look with the rollout path thread/read reports (covers a state db that cannot be read).
        archive_seen['state'] = archived_state(thread_id, thread.get('path'), codex_home)
        if archive_seen['state'] is True:
            return archived_result()
        if old and old.get('outcome') == 'accepted' and isinstance(old.get('turn_id'), str) and old['turn_id']:
            return {'status': 'accepted', 'turn_id': old['turn_id'], 'reason': 'previous submission receipt confirmed'}
        if old and old.get('outcome') in {'submitted', 'ambiguous', 'accepted', 'queued'}:
            try:
                history = checked_thread(client.thread_read(thread_id, include_turns=True), thread_id, cwd)
                if marker_present(history, marker):
                    if not dry_run and receipt_file:
                        save_receipt(receipt_file, {**receipt, 'outcome': 'accepted'})
                    return {'status': 'accepted', 'reason': 'submission reconciled from user-message history'}
            except Exception as exc:
                result = {'status': 'ambiguous', 'reason': 'cannot reconcile previous submission; automatic retry prohibited: ' + str(exc)}
                if error_detail(exc) is not None:
                    result['error'] = error_detail(exc)
                return result
            return {'status': 'ambiguous', 'reason': 'previous submission is not yet visible; automatic retry prohibited'}
        status = thread.get('status')
        kind = status.get('type') if isinstance(status, dict) else None
        if verify_only:
            return {'status': 'verified' if kind in {'idle', 'notLoaded', 'active'} else 'failed', 'reason': 'exact thread and cwd checked'}
        if kind not in {'idle', 'notLoaded'}:
            return {'status': 'deferred', 'reason': f'thread status is {kind or "unknown"}'}
        if kind == 'notLoaded' and app_host != 'daemon':
            # Plan 123 P1b: a chat the daemon does not host (app-hosted, untagged, made in the app) is never
            # resumed here. The message goes into the chat's own Codex queue; the caller then asks the running
            # app, in the background, to take the chat. No thread/resume, no turn/start.
            if dry_run:
                return {'status': 'deferred', 'reason': 'dry run; ready to queue for the desktop app'}
            if not receipt_file:
                raise ValueError('receipt file required')
            extra = {'app_queue': True, 'queued_at': time.time()}
            # Persist the attempt before the only mutation; any failure after this point is ambiguous.
            save_receipt(receipt_file, {**receipt, 'outcome': 'queued', **extra})
            submitted = True
            response = client.request('thread/queue/add', {
                'threadId': thread_id, 'clientUserMessageId': attempt_id,
                'input': [{'type': 'text', 'text': marker + '\n' + body}]})
            item = response.get('queuedSubmission') if isinstance(response, dict) else None
            if not isinstance(item, dict) or not isinstance(item.get('id'), str) or not item['id']:
                raise ValueError('malformed thread/queue/add response')
            save_receipt(receipt_file, {**receipt, 'outcome': 'queued', **extra, 'queued_submission_id': item['id']})
            submitted = False
            return {'status': 'queued-app', 'queued_submission_id': item['id'],
                    'reason': 'queued in the desktop app chat; the app is asked to take it'}
        if app_host != 'daemon':
            return {'status': 'deferred', 'reason': 'app-hosted and loaded on the daemon: the message stays queued and is never sent by resuming the chat'}
        if any(isinstance(turn, dict) and turn.get('status') == 'inProgress' for turn in thread.get('turns', [])):
            return {'status': 'deferred', 'reason': 'thread has an active turn'}
        if dry_run:
            return {'status': 'deferred', 'reason': 'dry run; ready for submission'}
        if not receipt_file:
            raise ValueError('receipt file required')
        if kind == 'notLoaded':
            checked_thread(client.request('thread/resume', {'threadId': thread_id, 'excludeTurns': True}), thread_id, cwd)
            thread = checked_thread(client.thread_read(thread_id, include_turns=False), thread_id, cwd)
            if thread.get('status', {}).get('type') != 'idle':
                return {'status': 'deferred', 'reason': 'resumed thread is not idle'}
        # Persist uncertainty before the only delivery mutation. Never retry here.
        save_receipt(receipt_file, {**receipt, 'outcome': 'submitted'})
        submitted = True
        response = client.turn_start(thread_id, [{'type': 'text', 'text': marker + '\n' + body}])
        turn = response.get('turn') if isinstance(response, dict) else None
        if not isinstance(turn, dict) or not isinstance(turn.get('id'), str) or not turn['id']:
            raise ValueError('malformed turn/start response')
        save_receipt(receipt_file, {**receipt, 'outcome': 'accepted', 'turn_id': turn['id']})
        return {'status': 'accepted', 'turn_id': turn['id']}
    except Exception as exc:
        if submitted:
            try:
                save_receipt(receipt_file, {**receipt, 'outcome': 'ambiguous', **extra})
            except OSError:
                pass
        result = {'status': 'ambiguous' if submitted else 'failed', 'reason': str(exc)}
        if error_detail(exc) is not None:
            result['error'] = error_detail(exc)
        return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ('thread-id', 'expected-cwd'):
        parser.add_argument('--' + name, required=True)
    for name in ('body-file', 'receipt-file', 'codex'):
        parser.add_argument('--' + name)
    parser.add_argument('--attempt-id', default='verify')
    parser.add_argument('--app-host', choices=('daemon', 'desktop', 'unset', 'none', 'unknown'),
                        help="the cctrl record's app_host for this chat; without it the registry is read here")
    for name in ('app-owned', 'dry-run', 'verify-only'):
        parser.add_argument('--' + name, action='store_true')
    parser.add_argument('--overall-timeout', type=float, default=4.0)
    args = parser.parse_args()
    result = None
    try:
        with operation_deadline(args.overall_timeout):
            if not args.verify_only and not args.dry_run and (not args.body_file or not args.receipt_file):
                raise ValueError('--body-file and --receipt-file required for delivery')
            body = Path(args.body_file).read_text() if args.body_file else ''
            host_value = args.app_host or app_host_registry.read_app_host(args.thread_id)[0]
            runtime = discover_runtime(args.codex or os.environ.get('CCTRL_CODEX_BIN'))
            with AppServerClient(runtime, socket_path=os.environ.get('CCTRL_CODEX_APP_SERVER_SOCKET') or None, timeouts=Timeouts(terminate=0.05)) as client:
                facts = client.initialize()
                if not isinstance(facts.get('codexHome'), str) or not os.path.isabs(facts['codexHome']):
                    raise ValueError('connected server returned invalid codexHome')
                from codex_app_server import _extract_version
                if _extract_version(facts.get('userAgent', '')) != runtime.cli_version:
                    raise ValueError('Codex executable does not match connected desktop daemon')
                result = deliver(client, thread_id=args.thread_id, cwd=args.expected_cwd, body=body, attempt_id=args.attempt_id, receipt_file=args.receipt_file, app_owned=args.app_owned, dry_run=args.dry_run, verify_only=args.verify_only, codex_home=facts.get("codexHome"), app_host=host_value)
    except Exception as exc:
        # Cleanup cannot revoke a persisted submission receipt. Preserve uncertainty
        # so callers never clear its attempt identity and submit a duplicate.
        if result is not None and result.get('status') in {'accepted', 'ambiguous'}:
            result['cleanup_error'] = error_detail(exc) or {'reason': str(exc)}
        else:
            result = {'status': 'failed', 'reason': str(exc)}
            if error_detail(exc) is not None:
                result['error'] = error_detail(exc)
    if args.dry_run and result.get('status') == 'deferred' and str(result.get('reason', '')).startswith('dry run'):
        # Archive fix (c): a dry run that passed every check (owner, archived, lock) says so.
        result = {**result, 'status': 'dry-run'}
    print(json.dumps(result))
    return 0 if result['status'] in {'accepted', 'verified', 'deferred', 'ambiguous', 'queued-app', 'dry-run'} else 1

if __name__ == '__main__':
    sys.exit(main())
