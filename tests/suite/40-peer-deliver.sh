# shellcheck shell=bash

test_peer_reply_core() {
    # plan 027: reply-by-message-id (happy, legacy, unauthorized, user, dead sender,
    # delivery failure keeps queued) plus plain `peer send` byte-identical guard.
    make_fake_tmux "$TMPDIR/tmux"
    local data="$TMPDIR/reply-core-data"
    local log="$TMPDIR/reply-core.log"; : > "$log"
    setup_delivery_peers "$data"   # comet(session TMUX--comet), orchestrator(none), offline(none)
    local out rc id

    # (a) happy path: orchestrator replies to comet's message; comet is live -> nudged + acked.
    id="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send orchestrator --from comet --json -- "please review" | jq -r '.id')"
    mark_message_delivered "$data/messages.jsonl" "$id"
    rc=0
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX_FAKE_HAS_SESSION="TMUX--comet" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer reply "$id" --as orchestrator --json -- "on it")" || rc=$?
    [[ "$rc" -eq 0 ]] || fail "expected happy reply to exit 0, got $rc"
    printf '%s\n' "$out" | jq -e '.ok == true and .outcome == "sent-and-nudged" and .to == "comet" and .from == "orchestrator" and .body == "on it"' >/dev/null || fail "expected happy reply nudged to comet"
    printf '%s\n' "$out" | jq -e '.ack.state == "acked"' >/dev/null || fail "expected reply to ack the original by default"
    printf '%s\n' "$out" | jq -e '.note | contains("session is gone")' >/dev/null || fail "expected reply to note the session-derived-address limitation"
    [[ "$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer show "$id" --json | jq -r '.status')" == "acked" ]] || fail "expected original acked after reply"
    jq -s -e 'any(.[]; .from == "orchestrator" and .to == "comet" and .body == "on it")' "$data/messages.jsonl" >/dev/null || fail "expected a new reply message queued"

    # (b) legacy message with no sender: recipient falls back to bare `from`.
    printf '%s\n' '{"id":"msg_legacy_reply","from":"comet","to":"orchestrator","status":"delivered","subject":"legacy","body":"old","created_at":"2026-06-13T00:00:00Z","updated_at":"2026-06-13T00:00:00Z","delivered_at":"2026-06-13T00:00:00Z","acked_at":null,"nudge_count":0,"last_nudge_at":null,"last_nudge_error":null,"history":[]}' >> "$data/messages.jsonl"
    rc=0
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX_FAKE_HAS_SESSION="TMUX--comet" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer reply msg_legacy_reply --as orchestrator --json -- "legacy reply")" || rc=$?
    [[ "$rc" -eq 0 ]] || fail "expected legacy reply to succeed, got $rc"
    printf '%s\n' "$out" | jq -e '.to == "comet" and .outcome == "sent-and-nudged"' >/dev/null || fail "expected legacy reply to derive recipient from bare from"

    # (c) unauthorized: reply from a peer the message is not addressed to.
    local id2
    id2="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send orchestrator --from comet --json -- "second" | jq -r '.id')"
    mark_message_delivered "$data/messages.jsonl" "$id2"
    rc=0
    out="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer reply "$id2" --as comet -- "nope" 2>&1)" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "expected unauthorized reply to fail"
    assert_contains "$out" "not addressed to 'comet'"

    # (d) user-sender refusal.
    printf '%s\n' '{"id":"msg_from_user","from":"user","to":"orchestrator","status":"delivered","subject":"hi","body":"human note","sender":{"name":"user","label":"user"},"created_at":"2026-06-13T00:00:00Z","updated_at":"2026-06-13T00:00:00Z","delivered_at":"2026-06-13T00:00:00Z","acked_at":null,"nudge_count":0,"last_nudge_at":null,"last_nudge_error":null,"history":[]}' >> "$data/messages.jsonl"
    rc=0
    out="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer reply msg_from_user --as orchestrator -- "reply" 2>&1)" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "expected user-sender reply to fail"
    assert_contains "$out" "not an addressable peer"

    # (e) dead-sender refusal: sender no longer resolves.
    printf '%s\n' '{"id":"msg_from_ghost","from":"ghost","to":"orchestrator","status":"delivered","subject":"hi","body":"gone","sender":{"name":"ghost","label":"ghost"},"created_at":"2026-06-13T00:00:00Z","updated_at":"2026-06-13T00:00:00Z","delivered_at":"2026-06-13T00:00:00Z","acked_at":null,"nudge_count":0,"last_nudge_at":null,"last_nudge_error":null,"history":[]}' >> "$data/messages.jsonl"
    rc=0
    out="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer reply msg_from_ghost --as orchestrator -- "reply" 2>&1)" || rc=$?
    [[ "$rc" -eq 66 ]] || fail "expected dead-sender reply to exit 66, got $rc"
    assert_contains "$out" "no longer resolves"

    # (f) delivery failure keeps the reply queued and exits non-zero; original still acked.
    local id3
    id3="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send orchestrator --from comet --json -- "third" | jq -r '.id')"
    mark_message_delivered "$data/messages.jsonl" "$id3"
    rc=0
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX_FAKE_HAS_SESSION="TMUX--comet" TMUX_FAKE_PASTE_FAIL=1 CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer reply "$id3" --as orchestrator --json -- "will fail delivery")" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "expected delivery-failure reply to exit non-zero"
    printf '%s\n' "$out" | jq -e '.outcome == "sent-but-undelivered" and .ack.state == "acked"' >/dev/null || fail "expected undelivered reply to still ack the original"
    local rid; rid="$(printf '%s\n' "$out" | jq -r '.message_id')"
    jq -s -e --arg id "$rid" 'any(.[]; .id == $id and .status == "queued")' "$data/messages.jsonl" >/dev/null || fail "expected failed-delivery reply to stay queued"

    # (g) plain `peer send` (no --deliver) stays byte-identical: no outcome/delivered keys.
    out="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send comet --from orchestrator --json -- "plain")"
    printf '%s\n' "$out" | jq -e '.status == "queued" and (has("outcome") | not) and (has("delivered") | not)' >/dev/null || fail "expected plain send output unchanged (no --deliver fields)"
    out="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send comet --from orchestrator -- "plain human")"
    assert_contains "$out" "Queued message:"

    echo "ok: peer reply happy/legacy/auth/user/dead/delivery-failure + plain send byte-identical"
}

test_peer_reply_ack_and_refusals() {
    # plan 027: ack default / --no-ack / ack-failure isolation, plus queued-original
    # and --allow-unknown+--deliver refusals.
    make_fake_tmux "$TMPDIR/tmux"
    local data="$TMPDIR/reply-ack-data"
    local log="$TMPDIR/reply-ack.log"; : > "$log"
    setup_delivery_peers "$data"
    local out rc id

    # --no-ack leaves the original delivered.
    id="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send orchestrator --from comet --json -- "a" | jq -r '.id')"
    mark_message_delivered "$data/messages.jsonl" "$id"
    rc=0
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX_FAKE_HAS_SESSION="TMUX--comet" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer reply "$id" --as orchestrator --no-ack --json -- "no ack reply")" || rc=$?
    [[ "$rc" -eq 0 ]] || fail "expected --no-ack reply to exit 0"
    printf '%s\n' "$out" | jq -e '.ack.state == "skipped"' >/dev/null || fail "expected --no-ack to skip ack"
    [[ "$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer show "$id" --json | jq -r '.status')" == "delivered" ]] || fail "expected --no-ack to leave original delivered"

    # ack failure is reported but does not fail the reply or change its exit status.
    # A non-queued, non-ackable original (status "blocked") passes reply auth but
    # cannot be acked; the reply still succeeds (nudged, exit 0).
    printf '%s\n' '{"id":"msg_blocked","from":"comet","to":"orchestrator","status":"blocked","subject":"b","body":"blocked one","sender":{"name":"comet","label":"comet"},"created_at":"2026-06-13T00:00:00Z","updated_at":"2026-06-13T00:00:00Z","delivered_at":null,"acked_at":null,"nudge_count":0,"last_nudge_at":null,"last_nudge_error":null,"history":[]}' >> "$data/messages.jsonl"
    rc=0
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX_FAKE_HAS_SESSION="TMUX--comet" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer reply msg_blocked --as orchestrator --json -- "reply anyway")" || rc=$?
    [[ "$rc" -eq 0 ]] || fail "expected ack-failure reply to still exit 0, got $rc"
    printf '%s\n' "$out" | jq -e '.outcome == "sent-and-nudged" and .ack.state == "failed" and (.ack.error | length > 0)' >/dev/null || fail "expected ack failure reported without failing the reply"

    # queued-original refusal: cannot reply to mail not yet received.
    id="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send orchestrator --from comet --json -- "still queued" | jq -r '.id')"
    rc=0
    out="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer reply "$id" --as orchestrator -- "reply" 2>&1)" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "expected reply to queued original to fail"
    assert_contains "$out" "receive it first: cctrl peer recv --all"

    # --allow-unknown + --deliver is rejected.
    rc=0
    out="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send comet --from orchestrator --allow-unknown --deliver --json -- "x" 2>&1)" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "expected --allow-unknown + --deliver to be rejected"
    printf '%s\n' "$out" | jq -e '.error.message | contains("cannot be combined with --deliver")' >/dev/null || fail "expected explicit allow-unknown+deliver rejection"

    echo "ok: reply ack default/--no-ack/ack-failure isolation + queued & allow-unknown refusals"
}

test_peer_reply_single_enumeration() {
    # plan 027 (7d): one reply performs exactly ONE session enumeration
    # (tmux list-sessions), not one per read/send/deliver/ack step. Count
    # list-sessions specifically — has-session/capture/paste are legitimate.
    make_fake_tmux "$TMPDIR/tmux"
    local data="$TMPDIR/reply-enum-data"
    local log="$TMPDIR/reply-enum.log"
    setup_delivery_peers "$data"
    local id
    id="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send orchestrator --from comet --json -- "enumerate" | jq -r '.id')"
    mark_message_delivered "$data/messages.jsonl" "$id"

    : > "$log"
    PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX_FAKE_HAS_SESSION="TMUX--comet" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer reply "$id" --as orchestrator --json -- "reply" >/dev/null
    local count
    count="$(grep -Ec 'TMUX (-u )?list-sessions' "$log" || true)"
    [[ "$count" -eq 1 ]] || fail "expected exactly 1 session enumeration for one reply, got $count"

    echo "ok: one reply enumerates sessions exactly once (cached resolver)"
}

test_peer_mcp_send_deliver_outcomes() {
    # plan 027 (7e): the MCP send_message surface exposes the SAME five states as
    # the CLI, and its tool description no longer says "Queue a message". Only
    # send-failed maps to ok:false; every durably-queued state is ok:true with an
    # `outcome` and the message id.
    make_fake_tmux "$TMPDIR/tmux"
    local data="$TMPDIR/mcp-deliver-data"
    setup_delivery_peers "$data"   # comet(session TMUX--comet), orchestrator(none), offline(none)
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer register deadsess --dir "$TMPDIR/comet" --agent codex --session TMUX--gone >/dev/null
    enable_delivery_bell "$data" comet orchestrator offline deadsess

    local list_out send_req out
    # description no longer claims to only "Queue a message"; mentions delivery.
    list_out="$(printf '%s\n' \
        '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}' \
        '{"jsonrpc":"2.0","method":"notifications/initialized","params":{}}' \
        '{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}' \
        | CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer mcp --as orchestrator)"
    printf '%s\n' "$list_out" | jq -s -e '
      (.[] | select(.id == 2) | .result.tools[] | select(.name == "send_message") | .description) as $d
      | ($d | contains("Queue a message") | not) and ($d | test("deliver"))
    ' >/dev/null || fail "expected send_message description updated to mention delivery"

    mcp_send() {
        # $1=recipient ; emits the tools/call request line
        local to="$1"
        send_req="$(jq -cn --arg to "$to" --arg body "hi $to" '{jsonrpc:"2.0",id:3,method:"tools/call",params:{name:"send_message",arguments:{to:$to,body:$body}}}')"
        printf '%s\n' "$send_req"
    }

    # sent-and-nudged (live comet).
    out="$(mcp_send comet | PATH="$TMPDIR:$PATH" TMUX_LOG="$TMPDIR/mcp-deliver.log" TMUX_FAKE_HAS_SESSION="TMUX--comet" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer mcp --as orchestrator)"
    printf '%s\n' "$out" | jq -e '.result.isError != true and .result.structuredContent.ok == true and .result.structuredContent.data.outcome == "sent-and-nudged" and (.result.structuredContent.data.id | startswith("msg_"))' >/dev/null || fail "expected MCP sent-and-nudged"

    # sent-and-queued (mailbox-only offline).
    out="$(mcp_send offline | PATH="$TMPDIR:$PATH" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer mcp --as orchestrator)"
    printf '%s\n' "$out" | jq -e '.result.isError != true and .result.structuredContent.ok == true and .result.structuredContent.data.outcome == "sent-and-queued"' >/dev/null || fail "expected MCP sent-and-queued"

    # sent-but-deferred (busy comet pane).
    local codex_modal
    codex_modal="$(printf '%s\n' '│ Allow Codex to run x? │' '│ No, and tell Codex what to do differently │')"
    out="$(mcp_send comet | PATH="$TMPDIR:$PATH" TMUX_FAKE_HAS_SESSION="TMUX--comet" TMUX_FAKE_CAPTURE_PANE="$codex_modal" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer mcp --as orchestrator)"
    printf '%s\n' "$out" | jq -e '.result.isError != true and .result.structuredContent.ok == true and .result.structuredContent.data.outcome == "sent-but-deferred" and (.result.structuredContent.data.id | startswith("msg_"))' >/dev/null || fail "expected MCP sent-but-deferred as ok:true"

    # sent-but-undelivered (tmux-capable peer, session gone).
    out="$(mcp_send deadsess | PATH="$TMPDIR:$PATH" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer mcp --as orchestrator)"
    printf '%s\n' "$out" | jq -e '.result.isError != true and .result.structuredContent.ok == true and .result.structuredContent.data.outcome == "sent-but-undelivered" and (.result.structuredContent.data.id | startswith("msg_"))' >/dev/null || fail "expected MCP sent-but-undelivered as ok:true"

    # send-failed (unknown recipient) -> ok:false / isError.
    out="$(mcp_send ghostnobody | PATH="$TMPDIR:$PATH" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer mcp --as orchestrator)"
    printf '%s\n' "$out" | jq -e '.result.isError == true and .result.structuredContent.ok == false' >/dev/null || fail "expected MCP send-failed as ok:false"

    echo "ok: MCP send_message exposes all five outcomes; only send-failed is ok:false"
}

test_peer_deliver_tmux_nudge_lifecycle() {
    make_fake_tmux "$TMPDIR/tmux"
    local data="$TMPDIR/deliver-nudge-data"
    local log="$TMPDIR/deliver-nudge-tmux.log"
    : > "$log"
    setup_delivery_peers "$data"

    local out before after messages
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send comet --from orchestrator --json -- "secret body A" >/dev/null
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send comet --from orchestrator --json -- "secret body B" >/dev/null

    before="$(cat "$data/messages.jsonl")"
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX_FAKE_HAS_SESSION="TMUX--comet" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer deliver comet --dry-run)"
    assert_contains "$out" "[cctrl] 2 new peer message(s) for comet. Read them all: cctrl peer recv --all --as comet --json"
    after="$(cat "$data/messages.jsonl")"
    [[ "$before" == "$after" ]] || fail "expected dry-run delivery to leave mailbox unchanged"
    assert_not_contains "$(cat "$log")" "load-buffer"

    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX_FAKE_HAS_SESSION="TMUX--comet" CCTRL_DATA_DIR="$data" CCTRL_NOW_UTC="2026-06-13T00:00:01Z" "$ROOT/cctrl" peer deliver comet --json)"
    printf '%s\n' "$out" | jq -e '.results[0].status == "nudged" and .results[0].queued == 2 and .results[0].submitted == true' >/dev/null || fail "expected JSON nudged result"
    assert_contains "$(cat "$log")" "load-buffer -b cctrl-nudge-comet-"
    assert_contains "$(cat "$log")" "paste-buffer -p -r -b cctrl-nudge-comet-"
    assert_contains "$(cat "$log")" "send-keys -t =TMUX--comet: Enter"
    assert_contains "$(cat "$log")" "delete-buffer -b cctrl-nudge-comet-"
    assert_not_contains "$(cat "$log")" "secret body A"
    assert_not_contains "$(cat "$log")" "secret body B"

    messages="$(jq -s '.' "$data/messages.jsonl")"
    printf '%s\n' "$messages" | jq -e '
      length == 2
      and all(.[]; .status == "queued")
      and all(.[]; .nudge_count == 1)
      and all(.[]; .last_nudge_at == "2026-06-13T00:00:01Z")
      and all(.[]; .last_nudge_error == null)
      and all(.[]; any(.history[]; .event == "nudge" and .ok == true and .adapter == "tmux"))
    ' >/dev/null || fail "expected successful nudge metadata without status transition"
}

test_peer_deliver_addressee_guard_replaced_occupant() {
    # plan 032: a name's tmux slot can be recycled to a different session. Mail
    # queued for the PRIOR occupant must never reach the new one. The current
    # occupant (metadata created_at 13:00) post-dates a stale message (12:00) but
    # not a fresh one (14:00): the stale is blocked (addressee-replaced), the
    # fresh still delivers. Absence and unknown_peer fail open; ambiguity blocks.
    local bin="$TMPDIR/guardbin" data="$TMPDIR/guard-data"
    mkdir -p "$bin" "$data"
    make_fake_tmux "$bin/tmux"
    mkdir -p "$CCTRL_SESSION_METADATA_DIR"
    cat > "$CCTRL_SESSION_METADATA_DIR/TMUX--recycled.json" <<'JSON'
{"name":"TMUX--recycled","agent":"claude","created_at":"2026-07-20T13:00:00Z","cctrl_managed":true,"host":"local","cwd":"/tmp/x","target":"/tmp/x","target_kind":"dir"}
JSON
    cat > "$data/messages.jsonl" <<'JSON'
{"id":"msg_stale","from":"orchestrator","to":"TMUX--recycled","status":"queued","subject":"hold","body":"SECRET do NOT run against corp","created_at":"2026-07-20T12:00:00Z","updated_at":"2026-07-20T12:00:00Z","history":[]}
{"id":"msg_fresh","from":"orchestrator","to":"TMUX--recycled","status":"queued","subject":"ok","body":"fresh body ok","created_at":"2026-07-20T14:00:00Z","updated_at":"2026-07-20T14:00:00Z","history":[]}
JSON
    local out log="$TMPDIR/guard-tmux.log"; : > "$log"

    # Delivery: stale -> blocked (addressee-replaced), fresh -> nudged. Nudge
    # must not leak the stale body.
    out="$(PATH="$bin:$PATH" TMUX_LOG="$log" TMUX_FAKE_SESSIONS="TMUX--recycled" TMUX_FAKE_HAS_SESSION="TMUX--recycled" TMUX_FAKE_PANE_PID=9001 CCTRL_DATA_DIR="$data" CCTRL_NOW_UTC="2026-07-20T15:00:00Z" "$ROOT/cctrl" peer deliver TMUX--recycled --json)"
    jq -s -e 'any(.[]; .id=="msg_stale" and .status=="blocked" and .blocked_reason=="addressee-replaced")' "$data/messages.jsonl" >/dev/null || fail "expected stale message blocked as addressee-replaced"
    jq -s -e 'any(.[]; .id=="msg_fresh" and .status=="queued")' "$data/messages.jsonl" >/dev/null || fail "expected fresh message to stay deliverable"
    printf '%s\n' "$out" | jq -e '.results[0].queued == 1' >/dev/null || fail "expected queued count to exclude the blocked message"
    assert_not_contains "$(cat "$log")" "SECRET do NOT run against corp"

    # recv as the current occupant returns ONLY the fresh message, never the
    # stale one meant for the previous occupant of this name.
    out="$(PATH="$bin:$PATH" TMUX_FAKE_SESSIONS="TMUX--recycled" TMUX_FAKE_HAS_SESSION="TMUX--recycled" TMUX_FAKE_PANE_PID=9001 CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer recv --as TMUX--recycled --json)"
    assert_contains "$out" '"id": "msg_fresh"'
    assert_not_contains "$out" "SECRET do NOT run against corp"

    # inbox as the occupant must not list the withheld message either.
    out="$(PATH="$bin:$PATH" TMUX_FAKE_SESSIONS="TMUX--recycled" TMUX_FAKE_HAS_SESSION="TMUX--recycled" TMUX_FAKE_PANE_PID=9001 CCTRL_DATA_DIR="$data" CCTRL_PEER=TMUX--recycled "$ROOT/cctrl" peer inbox --as TMUX--recycled --status blocked,queued,delivered --json 2>/dev/null || true)"
    assert_not_contains "$out" "msg_stale"
    echo "ok: replaced-occupant mail is blocked; fresh mail for the new occupant still flows"
}

test_peer_deliver_busy_no_submit_and_inline() {
    make_fake_tmux "$TMPDIR/tmux"
    local data="$TMPDIR/deliver-busy-data"
    local log="$TMPDIR/deliver-busy-tmux.log"
    : > "$log"
    setup_delivery_peers "$data"

    local out id inline_id messages codex_modal
    # A real Codex exec-approval modal (Codex CLI TUI): the "Allow Codex to run"
    # header plus the "tell Codex what to do differently" option line. No "❯"
    # cursor — Codex renders the selection in reverse-video.
    codex_modal="$(printf '%s\n' \
        '● Running the test suite next.' \
        '' \
        '╭──────────────────────────────────────────────────╮' \
        $'│ Allow Codex to run `npm test`?                   │' \
        '│                                                  │' \
        '│ > Yes, proceed                                   │' \
        "│   Yes, and don't ask again for this command      │" \
        '│   No, and tell Codex what to do differently      │' \
        '╰──────────────────────────────────────────────────╯')"
    id="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send comet --from orchestrator --json -- "queued for nudge" | jq -r '.id')"
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX_FAKE_HAS_SESSION="TMUX--comet" TMUX_FAKE_CAPTURE_PANE="$codex_modal" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer deliver comet --json)"
    printf '%s\n' "$out" | jq -e '.results[0].status == "deferred" and .results[0].reason == "modal prompt visible"' >/dev/null || fail "expected busy pane deferral"
    assert_not_contains "$(cat "$log")" "paste-buffer"
    messages="$(jq -s '.' "$data/messages.jsonl")"
    printf '%s\n' "$messages" | jq -e '.[0].status == "queued" and .[0].nudge_count == 0 and .[0].last_nudge_at == null' >/dev/null || fail "expected deferred message to remain queued without nudge metadata"

    : > "$log"
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX_FAKE_HAS_SESSION="TMUX--comet" CCTRL_DATA_DIR="$data" CCTRL_NOW_UTC="2026-06-13T00:00:02Z" "$ROOT/cctrl" peer deliver comet --json --no-submit)"
    printf '%s\n' "$out" | jq -e '.results[0].status == "nudged" and .results[0].submitted == false' >/dev/null || fail "expected --no-submit nudge"
    assert_contains "$(cat "$log")" "paste-buffer -p -r -b cctrl-nudge-comet-"
    assert_not_contains "$(cat "$log")" "send-keys -t TMUX--comet Enter"

    inline_id="$(printf 'inline body\n' | CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send comet --from orchestrator --body-file - --json | jq -r '.id')"
    : > "$log"
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX_FAKE_HAS_SESSION="TMUX--comet" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer deliver comet --inline "$inline_id" --json)"
    printf '%s\n' "$out" | jq -e '.results[0].status == "inline" and .results[0].inline == true and .results[0].submitted == false' >/dev/null || fail "expected inline paste result"
    # Envelope (plan 024): the pasted buffer now leads with a sender header and
    # the reply/ack commands, then the original body verbatim after `---`.
    # Plan 111 phase 2: a sender outside any pane is unverified: bare `from`,
    # no label, an informational marker only.
    assert_contains "$(cat "$log")" "[cctrl peer message] from: orchestrator · id: $inline_id · verification: unverified (no-session, warn mode)"
    assert_contains "$(cat "$log")" "inline body"
    assert_contains "$(cat "$log")" "paste-buffer -p -r -b cctrl-inline-comet-"
    assert_not_contains "$(cat "$log")" "send-keys -t TMUX--comet Enter"
}

test_peer_inline_envelope_and_ack() {
    # Plan 024, Task 6: the inline envelope carries the sender label/name/id and
    # the subject (when non-empty), the body arrives verbatim, and `peer ack` now
    # succeeds against an inline-delivered message (the queued->delivered
    # transition closes the old ack dead-end). A legacy message with no `sender`
    # object still yields a usable envelope from bare `from`; a `--from user`
    # message emits the human-operator variant and never `cctrl peer send user`.
    make_fake_tmux "$TMPDIR/tmux"
    local data="$TMPDIR/env-data" log="$TMPDIR/env-tmux.log"
    setup_delivery_peers "$data"

    local id out buf
    id="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send comet --from orchestrator --subject 'Hello there' --json -- "envelope body one" | jq -r '.id')"
    : > "$log"
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX_FAKE_HAS_SESSION="TMUX--comet" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer deliver comet --inline "$id" --json)"
    printf '%s\n' "$out" | jq -e '.results[0].status == "inline"' >/dev/null || fail "expected inline paste"
    buf="$(cat "$log")"
    assert_contains "$buf" "[cctrl peer message] from: orchestrator · id: $id · verification: unverified (no-session, warn mode)"
    assert_not_contains "$buf" "untrusted"
    assert_not_contains "$buf" "no authority"
    assert_contains "$buf" "Subject: Hello there"
    assert_contains "$buf" "Reply:  cctrl peer reply $id --as comet --json"
    assert_contains "$buf" "Ack:    cctrl peer ack $id --as comet --json"
    assert_contains "$buf" "envelope body one"

    # queued -> delivered with delivered_at, and ack now succeeds.
    jq -c "select(.id==\"$id\")" "$data/messages.jsonl" | jq -e '.status == "delivered" and .delivered_at != null' >/dev/null || fail "expected inline delivery to mark message delivered"
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer ack "$id" --as comet --json | jq -e '.message.status == "acked"' >/dev/null || fail "expected ack to succeed after inline delivery"

    # Legacy message (pre-plan-023, pre-plan-111): strip .sender/.attest/.seal
    # and confirm the envelope still renders from the bare `from` string.
    local legacy_id
    legacy_id="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send comet --from orchestrator --json -- "legacy body" | jq -r '.id')"
    jq -c "if .id==\"$legacy_id\" then del(.sender, .attest, .seal) else . end" "$data/messages.jsonl" > "$data/messages.jsonl.tmp"
    mv "$data/messages.jsonl.tmp" "$data/messages.jsonl"
    : > "$log"
    PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX_FAKE_HAS_SESSION="TMUX--comet" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer deliver comet --inline "$legacy_id" --json >/dev/null
    assert_contains "$(cat "$log")" "[cctrl peer message] from: orchestrator · id: $legacy_id · verification: unverified (legacy-unsealed, warn mode)"

    # --from user: human-operator variant, no reply command, ack still emitted,
    # and never a `cctrl peer send user` line (which would fail resolution).
    local user_id
    user_id="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send comet --from user --json -- "from a human" | jq -r '.id')"
    : > "$log"
    PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX_FAKE_HAS_SESSION="TMUX--comet" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer deliver comet --inline "$user_id" --json >/dev/null
    buf="$(cat "$log")"
    # Plan 111 phase 2: no "human operator" claim; the reply hint stays.
    assert_contains "$buf" "sender: user (not an agent session; cctrl cannot confirm it is the operator) - reply in this conversation, not via cctrl"
    assert_not_contains "$buf" "Sender is the human operator"
    assert_contains "$buf" "Ack:    cctrl peer ack $user_id --as comet --json"
    assert_not_contains "$buf" "cctrl peer reply"
    assert_not_contains "$buf" "cctrl peer send"

    echo "ok: inline envelope carries sender + reply/ack, body verbatim, ack closes the loop, legacy + user variants"
}

test_peer_inline_envelope_reachability() {
    # Plan 024, Task 8: sender reachability is resolved at DELIVERY time via the
    # pure classifier (plan 027). live -> reply line; dead tmux session ->
    # SENDER IS NO LONGER LIVE and no reply command; mailbox-only (no tmux
    # capability) -> reply line (reachable); unresolvable sender -> unreachable.
    # The ack line appears in every branch, and no branch emits a bare send.
    make_fake_tmux "$TMPDIR/tmux"
    local data="$TMPDIR/reach-data" log="$TMPDIR/reach-tmux.log"
    setup_delivery_peers "$data"
    mkdir -p "$TMPDIR/livesender" "$TMPDIR/deadsender" "$TMPDIR/tempsender"
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer register livesender --dir "$TMPDIR/livesender" --agent codex --session TMUX--livesender >/dev/null
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer register deadsender --dir "$TMPDIR/deadsender" --agent codex --session TMUX--deadsender >/dev/null
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer register tempsender --dir "$TMPDIR/tempsender" --agent codex >/dev/null

    local id buf

    # live sender: its session is in the has-session set -> reply line emitted.
    id="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send comet --from livesender --json -- "L" | jq -r '.id')"
    : > "$log"
    PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX_FAKE_HAS_SESSION="TMUX--comet TMUX--livesender" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer deliver comet --inline "$id" --json >/dev/null
    buf="$(cat "$log")"
    assert_contains "$buf" "Reply:  cctrl peer reply $id --as comet --json"
    assert_contains "$buf" "Ack:    cctrl peer ack $id --as comet --json"
    assert_not_contains "$buf" "SENDER IS NO LONGER LIVE"
    assert_not_contains "$buf" "cctrl peer send"

    # dead tmux sender: has tmux capability + target but session not live.
    id="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send comet --from deadsender --json -- "D" | jq -r '.id')"
    : > "$log"
    PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX_FAKE_HAS_SESSION="TMUX--comet" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer deliver comet --inline "$id" --json >/dev/null
    buf="$(cat "$log")"
    assert_contains "$buf" "SENDER IS NO LONGER LIVE"
    assert_contains "$buf" "Ack:    cctrl peer ack $id --as comet --json"
    assert_not_contains "$buf" "cctrl peer reply"
    assert_not_contains "$buf" "cctrl peer send"

    # mailbox-only sender (no tmux capability): reachable by mailbox -> reply line.
    id="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send comet --from orchestrator --json -- "M" | jq -r '.id')"
    : > "$log"
    PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX_FAKE_HAS_SESSION="TMUX--comet" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer deliver comet --inline "$id" --json >/dev/null
    buf="$(cat "$log")"
    assert_contains "$buf" "Reply:  cctrl peer reply $id --as comet --json"
    assert_contains "$buf" "Ack:    cctrl peer ack $id --as comet --json"
    assert_not_contains "$buf" "SENDER IS NO LONGER LIVE"

    # unresolvable sender: unregister it after sending -> treated as unreachable.
    id="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send comet --from tempsender --json -- "U" | jq -r '.id')"
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer unregister tempsender >/dev/null
    : > "$log"
    PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX_FAKE_HAS_SESSION="TMUX--comet" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer deliver comet --inline "$id" --json >/dev/null
    buf="$(cat "$log")"
    assert_contains "$buf" "SENDER IS NO LONGER LIVE"
    assert_contains "$buf" "Ack:    cctrl peer ack $id --as comet --json"
    assert_not_contains "$buf" "cctrl peer reply"

    echo "ok: inline envelope reachability branches (live/dead/mailbox-only/unresolvable) + ack in all"
}

test_peer_inline_paste_failure_keeps_queued() {
    # Plan 024, Task 9 (CRITICAL): if the tmux paste fails, the message MUST stay
    # queued with delivered_at null. A regression here silently drops fleet mail —
    # the sender believes it landed and nothing retries.
    make_fake_tmux "$TMPDIR/tmux"
    local data="$TMPDIR/pf-data" log="$TMPDIR/pf-tmux.log"
    setup_delivery_peers "$data"
    local id out
    id="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send comet --from orchestrator --json -- "will fail to paste" | jq -r '.id')"
    : > "$log"
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX_FAKE_HAS_SESSION="TMUX--comet" TMUX_FAKE_LOAD_FAIL=1 CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer deliver comet --inline "$id" --json)" || true
    printf '%s\n' "$out" | jq -e '.results[0].status == "failed"' >/dev/null || fail "expected failed inline result on paste failure"
    jq -c "select(.id==\"$id\")" "$data/messages.jsonl" | jq -e '.status == "queued" and .delivered_at == null' >/dev/null || fail "paste failure must leave message queued with null delivered_at"
    echo "ok: inline paste failure leaves the message queued (no silent drop)"
}

test_peer_inline_delivery_idempotent() {
    # Plan 024, Task 10: re-delivering an already-delivered message preserves its
    # original delivered_at; an already-acked message is left unchanged.
    make_fake_tmux "$TMPDIR/tmux"
    local data="$TMPDIR/idem-data" log="$TMPDIR/idem-tmux.log"
    setup_delivery_peers "$data"
    local id
    id="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send comet --from orchestrator --json -- "idempotent" | jq -r '.id')"

    : > "$log"
    PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX_FAKE_HAS_SESSION="TMUX--comet" CCTRL_DATA_DIR="$data" CCTRL_NOW_UTC="2026-07-01T00:00:00Z" "$ROOT/cctrl" peer deliver comet --inline "$id" --json >/dev/null
    [[ "$(jq -r "select(.id==\"$id\") | .delivered_at" "$data/messages.jsonl")" == "2026-07-01T00:00:00Z" ]] || fail "expected delivered_at from first inline delivery"

    # Re-deliver with a later clock: status stays delivered, delivered_at frozen.
    PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX_FAKE_HAS_SESSION="TMUX--comet" CCTRL_DATA_DIR="$data" CCTRL_NOW_UTC="2026-07-02T00:00:00Z" "$ROOT/cctrl" peer deliver comet --inline "$id" --json >/dev/null
    jq -c "select(.id==\"$id\")" "$data/messages.jsonl" | jq -e '.status == "delivered" and .delivered_at == "2026-07-01T00:00:00Z"' >/dev/null || fail "re-delivery must not regress status or clobber delivered_at"

    # Ack, then re-deliver: acked stays acked, delivered_at still frozen.
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer ack "$id" --as comet --json >/dev/null
    PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX_FAKE_HAS_SESSION="TMUX--comet" CCTRL_DATA_DIR="$data" CCTRL_NOW_UTC="2026-07-03T00:00:00Z" "$ROOT/cctrl" peer deliver comet --inline "$id" --json >/dev/null
    jq -c "select(.id==\"$id\")" "$data/messages.jsonl" | jq -e '.status == "acked" and .delivered_at == "2026-07-01T00:00:00Z"' >/dev/null || fail "re-delivering an acked message must leave it unchanged"
    echo "ok: inline delivery is idempotent for delivered and acked messages"
}

test_peer_inline_pastes_into_recipient_pane() {
    # Plan 024, Task 10a: an inline delivery to peer A whose SENDER is peer B must
    # paste into A's pane, never B's — guards the global-clobber regression where
    # resolving the sender's target would overwrite the in-flight recipient target.
    make_fake_tmux "$TMPDIR/tmux"
    local data="$TMPDIR/pane-data" log="$TMPDIR/pane-tmux.log"
    setup_delivery_peers "$data"
    mkdir -p "$TMPDIR/bsender"
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer register bsender --dir "$TMPDIR/bsender" --agent codex --session TMUX--bsender >/dev/null
    local id buf
    id="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send comet --from bsender --json -- "into A" | jq -r '.id')"
    : > "$log"
    PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX_FAKE_HAS_SESSION="TMUX--comet TMUX--bsender" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer deliver comet --inline "$id" --json >/dev/null
    buf="$(cat "$log")"
    assert_contains "$buf" "paste-buffer -p -r -b cctrl-inline-comet-"
    assert_contains "$buf" "-t =TMUX--comet:"
    assert_not_contains "$buf" "cctrl-inline-bsender"
    echo "ok: inline delivery pastes into the recipient's pane, not the sender's"
}

test_peer_reachability_class_is_pure() {
    # Plan 024, Task 10a: the pure classifier (plan 027) maps a peer JSON to
    # live/mailbox-only/unreachable WITHOUT writing PEER_DELIVER_STATUS/TARGET
    # (which would clobber an in-flight recipient delivery).
    make_fake_tmux "$TMPDIR/tmux"
    local out
    out="$(CCTRL_NO_MAIN=1 PATH="$TMPDIR:$PATH" TMUX_FAKE_HAS_SESSION="TMUX--live" bash -c '
        source "'"$ROOT"'/cctrl" >/dev/null 2>&1
        PEER_DELIVER_STATUS="SENTINEL_S"; PEER_DELIVER_TARGET="SENTINEL_T"
        a="$(_peer_reachability_class "{\"name\":\"p\",\"capabilities\":[\"mailbox\",\"tmux\"],\"tmux_target\":\"TMUX--live\"}")"
        b="$(_peer_reachability_class "{\"name\":\"q\",\"capabilities\":[\"mailbox\"]}")"
        c="$(_peer_reachability_class "{\"name\":\"r\",\"capabilities\":[\"mailbox\",\"tmux\"],\"tmux_target\":\"TMUX--dead\"}")"
        printf "%s|%s|%s|%s|%s" "$a" "$b" "$c" "$PEER_DELIVER_STATUS" "$PEER_DELIVER_TARGET"
    ')"
    [[ "$out" == "live|mailbox-only|unreachable|SENTINEL_S|SENTINEL_T" ]] || fail "classifier impure or wrong: $out"
    echo "ok: pure reachability classifier maps classes without touching PEER_DELIVER_* globals"
}

test_peer_inline_body_bytes_preserved() {
    # Plan 024, Task 10b: the body must arrive byte-for-byte after the envelope,
    # trailing newline included. The `BUFFER %s\n` log line cannot prove this, so
    # capture the raw load-buffer payload and byte-compare its tail to the body.
    make_fake_tmux "$TMPDIR/tmux"
    local data="$TMPDIR/bytes-data" log="$TMPDIR/bytes-tmux.log" bodyfile="$TMPDIR/bytes-body" buffile="$TMPDIR/bytes-buffer"
    setup_delivery_peers "$data"
    printf 'line one\n\nline three\ntrailing kept\n' > "$bodyfile"
    local id nbytes
    id="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send comet --from orchestrator --body-file "$bodyfile" --json | jq -r '.id')"
    : > "$log"
    PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX_BUFFER_FILE="$buffile" TMUX_FAKE_HAS_SESSION="TMUX--comet" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer deliver comet --inline "$id" --json >/dev/null
    [[ -f "$buffile" ]] || fail "expected raw buffer capture file"
    nbytes="$(wc -c < "$bodyfile")"
    tail -c "$nbytes" "$buffile" | cmp -s - "$bodyfile" || fail "inline body not preserved byte-for-byte after the envelope"
    echo "ok: inline body arrives byte-for-byte (trailing newline preserved) after the envelope"
}

test_peer_inline_delivered_appears_in_stale_sweep() {
    # Plan 024, Task 7: an inline-delivered message must fold into the
    # delivered-but-unacked stale sweep — it sets delivered_at, which
    # _peer_delivered_stale_json ages on.
    make_fake_tmux "$TMPDIR/tmux"
    local data="$TMPDIR/stale-data" log="$TMPDIR/stale-tmux.log"
    setup_delivery_peers "$data"
    local id out
    id="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send comet --from orchestrator --json -- "stale me" | jq -r '.id')"
    : > "$log"
    PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX_FAKE_HAS_SESSION="TMUX--comet" CCTRL_DATA_DIR="$data" CCTRL_NOW_UTC="2026-07-01T00:00:00Z" "$ROOT/cctrl" peer deliver comet --inline "$id" --json >/dev/null
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX_FAKE_HAS_SESSION="TMUX--comet" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer nudge --stale --older-than 0 --json)"
    printf '%s\n' "$out" | jq -e --arg id "$id" '.delivered_unacked_stale | map(.id) | index($id) != null' >/dev/null || fail "expected inline-delivered message in delivered-stale sweep"
    echo "ok: inline-delivered messages fold into the delivered-stale sweep"
}

test_peer_deliver_claude_modal_detection() {
    # Regression: the claude) modal-detector must anchor on the real modal's
    # highlighted selection line ("❯ 1."), not on any markdown numbered list or
    # benign "Do you want ... proceed" prose. The old heuristic ('. 1\.' plus
    # bare 'Do you want'/'Do you trust') false-flagged normal Claude output and
    # silently DEFERRED peer messages forever.
    make_fake_tmux "$TMPDIR/tmux"
    local data="$TMPDIR/deliver-claude-modal-data"
    local log="$TMPDIR/deliver-claude-modal-tmux.log"
    : > "$log"
    # setup_delivery_peers registers the "orchestrator" sender; add a claude
    # target peer with its own tmux session so the claude) branch is exercised.
    setup_delivery_peers "$data"
    mkdir -p "$TMPDIR/claudepeer"
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer register cq --dir "$TMPDIR/claudepeer" --agent claude --session TMUX--cq >/dev/null

    # modal_pane: a real Claude proceed dialog ("❯ 1. Yes") must DEFER.
    # benign_pane: a markdown numbered list plus "Do you want ... proceed" prose
    # (no "❯ 1." selection line) must NOT defer — the old '. 1\.'/prose heuristic
    # wrongly did.
    local modal_pane benign_pane
    modal_pane="$(printf '%s\n' \
        '● Ready to remove the old build artifacts.' \
        '' \
        '╭──────────────────────────────────────────────────╮' \
        '│ Do you want to proceed?                          │' \
        '│ ❯ 1. Yes                                         │' \
        '│   2. No, and tell Claude what to do differently  │' \
        '╰──────────────────────────────────────────────────╯')"
    benign_pane="$(printf '%s\n' \
        '● Here is the fleet plan:' \
        '  1. First item' \
        '  2. Second item' \
        '' \
        'Earlier you asked: Do you want to proceed with the old approach?' \
        '────────────────────────────────' \
        '❯ ' \
        '────────────────────────────────')"

    # Plan 110 S4: a Claude push needs the pane's pid to own an idle session
    # file (fake list-panes reports pid 12345), in a scratch sessions dir.
    local sdir="$TMPDIR/deliver-claude-modal-sessions"
    write_claude_session_file "$sdir" 12345 idle
    CCTRL_CLAUDE_SESSIONS_DIR="$sdir" assert_modal_detection "$data" "$log" cq TMUX--cq "$modal_pane" "$benign_pane"

    echo "ok: claude modal-detector anchors on ❯ 1. (no false-positive deferral)"
}

test_peer_deliver_codex_modal_detection() {
    # Regression: the codex) modal-detector must anchor on real Codex
    # approval-modal text (verified against Codex CLI 0.142.5), not on bare
    # "Approve"/"y/N" prose. The old markers ('Allow command|Approve|y/N') both
    # missed real modals (the header is "Allow Codex to run", never "Allow
    # command") and false-flagged normal output containing "Approve" or a shell
    # "[y/N]" prompt — the same silent-deferral bug as the claude branch.
    make_fake_tmux "$TMPDIR/tmux"
    local data="$TMPDIR/deliver-codex-modal-data"
    local log="$TMPDIR/deliver-codex-modal-tmux.log"
    : > "$log"
    # comet is registered --agent codex with session TMUX--comet.
    setup_delivery_peers "$data"

    # modal_pane: a real Codex approval modal ("Allow Codex to …" + the "tell
    # Codex what to do differently" option) must DEFER.
    # hook_pane: Codex's hook-review trust prompt must also DEFER. This prompt
    # appears before any normal input prompt, so nudging it would move the modal
    # selection instead of delivering the peer message.
    # benign_pane: prose with "Approve", a shell "[y/N]" prompt, and a markdown
    # numbered list — but no real modal marker — must NOT defer (the old
    # 'Approve'/'y/N' markers wrongly did).
    local modal_pane hook_pane benign_pane out
    modal_pane="$(printf '%s\n' \
        '● Applying the proposed patch next.' \
        '' \
        '╭──────────────────────────────────────────────────╮' \
        '│ Allow Codex to apply proposed code changes?      │' \
        '│                                                  │' \
        '│ > Yes, proceed                                   │' \
        '│   No, and tell Codex what to do differently      │' \
        '╰──────────────────────────────────────────────────╯')"
    benign_pane="$(printf '%s\n' \
        '● Next steps for the PR:' \
        '  1. Approve the upstream change' \
        '  2. Rerun CI' \
        '' \
        $'I ran `git clean -n` (the tool would normally ask y/N before deleting).')"

    assert_modal_detection "$data" "$log" comet TMUX--comet "$modal_pane" "$benign_pane"

    hook_pane="$(printf '%s\n' \
        'Hooks need review' \
        '2 hooks are new or changed.' \
        '' \
        'PreToolUse hooks' \
        '1 hook needs review before it can run.' \
        '' \
        'Press t to trust; esc to go back')"
    : > "$log"
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send comet --from orchestrator --json -- "hold for hook review" >/dev/null
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX_FAKE_HAS_SESSION="TMUX--comet" TMUX_FAKE_CAPTURE_PANE="$hook_pane" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer deliver comet --json)"
    printf '%s\n' "$out" | jq -e '.results[0].status == "deferred" and .results[0].reason == "modal prompt visible"' >/dev/null || fail "expected Codex hook-review prompt to defer"
    assert_not_contains "$(cat "$log")" "paste-buffer"

    echo "ok: codex modal-detector anchors on real Codex modal text and hook-review prompts"
}

test_peer_deliver_failures_all_and_concurrency() {
    make_fake_tmux "$TMPDIR/tmux"
    local data="$TMPDIR/deliver-failure-data"
    local log="$TMPDIR/deliver-failure-tmux.log"
    : > "$log"
    setup_delivery_peers "$data"

    local out rc messages count failed=0 pid
    local -a pids=()
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send comet --from orchestrator --json -- "failed target" >/dev/null
    rc=0
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer deliver comet --json 2>&1)" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "expected missing tmux session deliver to fail"
    printf '%s\n' "$out" | jq -e '.results[0].status == "failed" and (.results[0].reason | contains("tmux session not found"))' >/dev/null || fail "expected failed target JSON result"
    messages="$(jq -s '.' "$data/messages.jsonl")"
    printf '%s\n' "$messages" | jq -e '.[0].status == "queued" and (.[0].last_nudge_error | contains("tmux session not found"))' >/dev/null || fail "expected failed target to leave queued message with last_nudge_error"

    data="$TMPDIR/deliver-all-data"
    log="$TMPDIR/deliver-all-tmux.log"
    : > "$log"
    setup_delivery_peers "$data"
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send comet --from orchestrator --json -- "wake comet" >/dev/null
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send offline --from orchestrator --json -- "wake offline" >/dev/null
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX_FAKE_HAS_SESSION="TMUX--comet" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer deliver --all --json)"
    printf '%s\n' "$out" | jq -e '
      (.results | map(select(.peer == "comet" and .status == "nudged")) | length) == 1
      and (.results | map(select(.peer == "offline" and .status == "skipped" and .reason == "no-tmux-capability")) | length) == 1
    ' >/dev/null || fail "expected --all to nudge tmux peer and skip non-tmux peer"

    data="$TMPDIR/deliver-concurrency-data"
    log="$TMPDIR/deliver-concurrency-tmux.log"
    : > "$log"
    setup_delivery_peers "$data"
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send comet --from orchestrator --json -- "race" >/dev/null
    PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX_FAKE_HAS_SESSION="TMUX--comet" CCTRL_DATA_DIR="$data" CCTRL_NOW_UTC="2026-06-13T00:00:03Z" "$ROOT/cctrl" peer deliver comet --json >/dev/null &
    pids+=("$!")
    PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX_FAKE_HAS_SESSION="TMUX--comet" CCTRL_DATA_DIR="$data" CCTRL_NOW_UTC="2026-06-13T00:00:03Z" "$ROOT/cctrl" peer deliver comet --json >/dev/null &
    pids+=("$!")
    for pid in "${pids[@]}"; do
        wait "$pid" || failed=1
    done
    [[ "$failed" -eq 0 ]] || fail "expected concurrent deliver commands to complete"
    count="$(grep -c 'paste-buffer -p -r -b cctrl-nudge-comet-' "$log" || true)"
    [[ "$count" -eq 1 ]] || fail "expected concurrent deliver to paste one nudge, got $count"
    messages="$(jq -s '.' "$data/messages.jsonl")"
    printf '%s\n' "$messages" | jq -e '.[0].status == "queued" and .[0].nudge_count == 1' >/dev/null || fail "expected concurrent deliver to record one nudge"
}

test_peer_orchestrator_status_nudge_watch() {
    make_fake_tmux "$TMPDIR/tmux"
    local data="$TMPDIR/orchestrator-data"
    local log="$TMPDIR/orchestrator-tmux.log"
    : > "$log"
    setup_delivery_peers "$data"

    local out messages id delivered_id count rc
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send comet --from orchestrator --json -- "tmux wake" >/dev/null
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send offline --from orchestrator --json -- "polling wake" >/dev/null
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer alias comet halley >/dev/null

    out="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer status --json)"
	    printf '%s\n' "$out" | jq -e '
	      .totals.queued == 2
	      and (.peers | map(select(.name == "comet" and .queued == 1 and (.transports | index("tmux")))) | length) == 1
	      and (.peers | map(select(.name == "offline" and .queued == 1 and ((.transports | index("tmux")) | not))) | length) == 1
	    ' >/dev/null || fail "expected peer status to summarize queued messages and transports"

    rc=0
    out="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer nudge missing --json 2>&1)" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "expected explicit nudge target typo to fail"
    printf '%s\n' "$out" | jq -e '.ok == false and .error.code == "unknown-peer"' >/dev/null || fail "expected explicit nudge typo to return JSON unknown-peer"

    out="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer nudge halley --dry-run --json)"
    printf '%s\n' "$out" | jq -e '
      (.results | length) == 1
      and .results[0].peer == "comet"
      and .results[0].status == "dry-run"
    ' >/dev/null || fail "expected nudge to resolve explicit alias targets"

    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX_FAKE_HAS_SESSION="TMUX--comet" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer watch --once --dry-run --json)"
    printf '%s\n' "$out" | jq -e '
      .pass == 1
      and (.results | map(select(.peer == "comet" and .status == "dry-run")) | length) == 1
      and (.results | map(select(.peer == "offline" and .status == "polling")) | length) == 1
    ' >/dev/null || fail "expected watch dry-run to report tmux and polling peers"
    assert_not_contains "$(cat "$log")" "paste-buffer"
    messages="$(jq -s '.' "$data/messages.jsonl")"
    printf '%s\n' "$messages" | jq -e 'all(.[]; .status == "queued" and .last_nudge_at == null)' >/dev/null || fail "expected watch dry-run to leave queued messages unchanged"

    : > "$log"
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX_FAKE_HAS_SESSION="TMUX--comet" CCTRL_DATA_DIR="$data" CCTRL_NOW_UTC="2026-06-13T00:20:00Z" "$ROOT/cctrl" peer nudge --stale --older-than 15m --json)"
    printf '%s\n' "$out" | jq -e '
      (.results | map(select(.peer == "comet" and .status == "nudged")) | length) == 1
      and (.results | map(select(.peer == "offline" and .status == "skipped")) | length) == 1
    ' >/dev/null || fail "expected stale nudge to nudge tmux peer and skip polling peer through adapter"
    assert_contains "$(cat "$log")" "paste-buffer -p -r -b cctrl-nudge-comet-"

    delivered_id="$(CCTRL_DATA_DIR="$data" CCTRL_NOW_UTC="2026-06-13T00:00:00Z" "$ROOT/cctrl" peer send comet --from orchestrator --json -- "delivered stale" | jq -r '.id')"
    mark_message_delivered "$data/messages.jsonl" "$delivered_id"
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX_FAKE_HAS_SESSION="TMUX--comet" CCTRL_DATA_DIR="$data" CCTRL_NOW_UTC="2026-06-13T00:20:00Z" "$ROOT/cctrl" peer nudge --stale --older-than 15m --json)"
    printf '%s\n' "$out" | jq -e --arg id "$delivered_id" '.delivered_unacked_stale | map(select(.id == $id)) | length == 1' >/dev/null || fail "expected stale nudge to surface delivered-unacked messages"

    data="$TMPDIR/watch-lock-data"
    log="$TMPDIR/watch-lock-tmux.log"
    : > "$log"
    setup_delivery_peers "$data"
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send comet --from orchestrator --json -- "lock" >/dev/null
    mkdir -p "$data/watch.lock.d"
    printf '%s\n' "$$" > "$data/watch.lock.d/pid"
    rc=0
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX_FAKE_HAS_SESSION="TMUX--comet" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer watch --once --json 2>&1)" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "expected second watch to fail while lock owner is alive"
    assert_contains "$out" "already running (pid"
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX_FAKE_HAS_SESSION="TMUX--comet" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer watch --once --force --dry-run --json)"
    printf '%s\n' "$out" | jq -e '.pass == 1' >/dev/null || fail "expected --once --force to bypass singleton lock"
    rm -rf "$data/watch.lock.d"
    mkdir -p "$data/watch.lock.d"
    printf '999999\n' > "$data/watch.lock.d/pid"
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX_FAKE_HAS_SESSION="TMUX--comet" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer watch --once --dry-run --json)"
    printf '%s\n' "$out" | jq -e '.pass == 1' >/dev/null || fail "expected watch to reclaim dead PID lock"
    [[ ! -d "$data/watch.lock.d" ]] || fail "expected watch lock to be released after once pass"

    data="$TMPDIR/watch-backoff-data"
    log="$TMPDIR/watch-backoff-tmux.log"
    : > "$log"
    setup_delivery_peers "$data"
    id="$(CCTRL_DATA_DIR="$data" CCTRL_NOW_UTC="2026-06-13T00:00:00Z" "$ROOT/cctrl" peer send comet --from orchestrator --json -- "backoff" | jq -r '.id')"
    jq -c --arg id "$id" '
      if .id == $id then
        .nudge_count = 3
        | .last_nudge_at = "2026-06-13T00:05:00Z"
        | .last_nudge_error = "tmux failed"
        | .history = ((.history // []) + [
            {at:"2026-06-13T00:03:00Z", event:"nudge", ok:false, by:"cctrl", adapter:"tmux", error:"tmux failed"},
            {at:"2026-06-13T00:04:00Z", event:"nudge", ok:false, by:"cctrl", adapter:"tmux", error:"tmux failed"},
            {at:"2026-06-13T00:05:00Z", event:"nudge", ok:false, by:"cctrl", adapter:"tmux", error:"tmux failed"}
          ])
      else . end
    ' "$data/messages.jsonl" > "$data/messages.jsonl.tmp" && mv "$data/messages.jsonl.tmp" "$data/messages.jsonl"
    out="$(CCTRL_DATA_DIR="$data" CCTRL_NOW_UTC="2026-06-13T00:06:00Z" "$ROOT/cctrl" peer status --json)"
    printf '%s\n' "$out" | jq -e '(.nudge_failing | index("comet")) != null' >/dev/null || fail "expected status to show backoff-active peer as nudge failing"
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX_FAKE_HAS_SESSION="TMUX--comet" CCTRL_DATA_DIR="$data" CCTRL_NOW_UTC="2026-06-13T00:06:00Z" "$ROOT/cctrl" peer watch --once --dry-run --json --renudge-after 1m --backoff 10m)"
    printf '%s\n' "$out" | jq -e '.results[0].status == "backoff"' >/dev/null || fail "expected watch to skip recipient during backoff"
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX_FAKE_HAS_SESSION="TMUX--comet" CCTRL_DATA_DIR="$data" CCTRL_NOW_UTC="2026-06-13T00:20:00Z" "$ROOT/cctrl" peer watch --once --dry-run --json --renudge-after 1m --backoff 10m)"
    printf '%s\n' "$out" | jq -e '.results[0].status == "dry-run"' >/dev/null || fail "expected watch to re-enable after backoff window"

    data="$TMPDIR/watch-interval-data"
    log="$TMPDIR/watch-interval-tmux.log"
    : > "$log"
    setup_delivery_peers "$data"
    rc=0
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer watch --interval 0 --json 2>&1)" || rc=$?
    [[ "$rc" -ne 0 ]] || fail "expected watch --interval 0 to fail validation"
    printf '%s\n' "$out" | jq -e '.ok == false and .error.message == "interval must be positive"' >/dev/null || fail "expected watch --interval 0 JSON validation error"
    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX_FAKE_HAS_SESSION="TMUX--comet" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer watch --interval 1 --max-passes 2 --dry-run --json)"
    printf '%s\n' "$out" | jq -s -e 'length == 2 and .[0].pass == 1 and .[1].pass == 2' >/dev/null || fail "expected bounded watch interval to emit two pass summaries"
}

test_peer_gc_retention_and_doctor() {
    make_fake_tmux "$TMPDIR/tmux"
    local data="$TMPDIR/gc-data"
    local log="$TMPDIR/gc-tmux.log"
    : > "$log"
    setup_delivery_peers "$data"

    local old_id queued_id delivered_id out active_count archive_count codex_home wrapper
    old_id="$(CCTRL_DATA_DIR="$data" CCTRL_NOW_UTC="2026-06-01T00:00:00Z" "$ROOT/cctrl" peer send comet --from orchestrator --json -- "old acked" | jq -r '.id')"
    CCTRL_DATA_DIR="$data" CCTRL_NOW_UTC="2026-06-01T00:00:01Z" "$ROOT/cctrl" peer recv --as comet --json >/dev/null
    CCTRL_DATA_DIR="$data" CCTRL_NOW_UTC="2026-06-01T00:00:02Z" "$ROOT/cctrl" peer ack "$old_id" --as comet --json >/dev/null
    queued_id="$(CCTRL_DATA_DIR="$data" CCTRL_NOW_UTC="2026-06-01T00:00:00Z" "$ROOT/cctrl" peer send comet --from orchestrator --json -- "old queued" | jq -r '.id')"
    delivered_id="$(CCTRL_DATA_DIR="$data" CCTRL_NOW_UTC="2026-06-01T00:00:00Z" "$ROOT/cctrl" peer send comet --from orchestrator --json -- "old delivered" | jq -r '.id')"
    mark_message_delivered "$data/messages.jsonl" "$delivered_id"

    out="$(CCTRL_DATA_DIR="$data" CCTRL_NOW_UTC="2026-06-13T00:00:00Z" "$ROOT/cctrl" peer gc --older-than 7d --status acked --dry-run --json)"
    printf '%s\n' "$out" | jq -e --arg id "$old_id" '.dry_run == true and .eligible_count == 1 and (.eligible | map(select(.id == $id)) | length == 1)' >/dev/null || fail "expected gc dry-run to report eligible acked message"
    active_count="$(jq -s 'length' "$data/messages.jsonl")"
    [[ "$active_count" -eq 3 ]] || fail "expected gc dry-run to leave active mailbox unchanged"

    : > "$data/messages-archive.jsonl"
    chmod 400 "$data/messages-archive.jsonl"
    rc=0
    out="$(CCTRL_DATA_DIR="$data" CCTRL_NOW_UTC="2026-06-13T00:00:00Z" "$ROOT/cctrl" peer gc --older-than 7d --status acked --json 2>&1)" || rc=$?
    chmod 600 "$data/messages-archive.jsonl"
    [[ "$rc" -ne 0 ]] || fail "expected gc to fail when archive append fails"
    printf '%s\n' "$out" | jq -e '.ok == false and (.error | contains("failed to append archive"))' >/dev/null || fail "expected gc archive failure to return JSON error"
    active_count="$(jq -s 'length' "$data/messages.jsonl")"
    archive_count="$(jq -s 'length' "$data/messages-archive.jsonl")"
    [[ "$active_count" -eq 3 ]] || fail "expected failed gc to leave active mailbox unchanged"
    [[ "$archive_count" -eq 0 ]] || fail "expected failed gc to leave archive unchanged"
    rm -f "$data/messages-archive.jsonl"

    out="$(CCTRL_DATA_DIR="$data" CCTRL_NOW_UTC="2026-06-13T00:00:00Z" "$ROOT/cctrl" peer gc --older-than 7d --status acked --json)"
    printf '%s\n' "$out" | jq -e '.eligible_count == 1' >/dev/null || fail "expected gc to archive one acked message"
    active_count="$(jq -s 'length' "$data/messages.jsonl")"
    archive_count="$(jq -s 'length' "$data/messages-archive.jsonl")"
    [[ "$active_count" -eq 2 ]] || fail "expected gc to keep queued and delivered active messages"
    [[ "$archive_count" -eq 1 ]] || fail "expected gc archive to contain one message"
    assert_contains "$(cat "$data/messages.jsonl")" "$queued_id"
    assert_contains "$(cat "$data/messages.jsonl")" "$delivered_id"

    codex_home="$TMPDIR/codex-home"
    wrapper="$TMPDIR/codex-notify-wrapper.sh"
    mkdir -p "$codex_home"
    cat > "$wrapper" <<SH
#!/usr/bin/env bash
exec "$ROOT/hooks/peer-doorbell.sh" codex "\$@"
SH
    chmod +x "$wrapper"
    printf 'notify = ["%s"]\n' "$wrapper" > "$codex_home/config.toml"

    out="$(PATH="$TMPDIR:$PATH" TMUX_LOG="$log" TMUX_FAKE_HAS_SESSION="TMUX--comet" CCTRL_DATA_DIR="$data" CODEX_HOME="$codex_home" "$ROOT/cctrl" peer doctor comet --json)"
    printf '%s\n' "$out" | jq -e '
        .target == "comet"
        and (.checks | map(select(.name == "jq" and .ok == true)) | length) == 1
        and (.checks | map(select(.name == "mcp_bridge" and .ok == true)) | length) == 1
        and (.checks | map(select(.name == "tmux_session_live" and .ok == true)) | length) == 1
        and (.checks | map(select(.name == "doorbell_hook_present" and .ok == true)) | length) == 1
        and (.checks | map(select(.name == "doorbell_hook_executable" and .ok == true)) | length) == 1
        and (.checks | map(select(.name == "doorbell_hook_registered" and .ok == true and .agent == "codex")) | length) == 1
    ' >/dev/null || fail "expected peer doctor to check jq, tmux, MCP bridge, and Codex doorbell wrapper"
}

test_peer_doorbell_hook() {
    # Plan 108: hooks/peer-doorbell.sh is a thin wrapper around
    # `cctrl peer doorbell --hook <mode>`; it passes stdin through and fails
    # open (only a deliberate 2 in Claude mode blocks).
    local fake="$TMPDIR/fake-cctrl-doorbell" args="$TMPDIR/doorbell.args" stdin_seen="$TMPDIR/doorbell.stdin-seen"
    cat > "$fake" <<SH
#!/usr/bin/env bash
printf '%s\n' "\$*" > "$args"
cat > "$stdin_seen"
case "\${CCTRL_FAKE_RC:-0}" in
    2) echo "[cctrl] bell" >&2; exit 2 ;;
    *) exit "\${CCTRL_FAKE_RC:-0}" ;;
esac
SH
    chmod +x "$fake"
    local out rc=0
    printf '{"stop_hook_active":false}' | CCTRL_BIN="$fake" CCTRL_FAKE_RC=2 "$ROOT/hooks/peer-doorbell.sh" 2>"$TMPDIR/db.err" || rc=$?
    [[ "$rc" -eq 2 ]] || fail "wrapper must pass a Claude-mode ring through as exit 2, got $rc"
    [[ "$(cat "$args")" == "peer doorbell --hook claude" ]] || fail "wrapper args wrong: $(cat "$args")"
    [[ "$(cat "$stdin_seen")" == '{"stop_hook_active":false}' ]] || fail "wrapper must pass stdin through"
    assert_contains "$(cat "$TMPDIR/db.err")" "[cctrl] bell"
    for code in 1 65 70; do
        rc=0
        CCTRL_BIN="$fake" CCTRL_FAKE_RC=$code "$ROOT/hooks/peer-doorbell.sh" </dev/null >/dev/null 2>&1 || rc=$?
        [[ "$rc" -eq 0 ]] || fail "wrapper must fail open on rc $code, got $rc"
    done
    rc=0
    CCTRL_BIN="$fake" CCTRL_FAKE_RC=2 "$ROOT/hooks/peer-doorbell.sh" codex </dev/null >/dev/null 2>&1 || rc=$?
    [[ "$rc" -eq 0 ]] || fail "codex mode must never block, got $rc"
    [[ "$(cat "$args")" == "peer doorbell --hook codex" ]] || fail "codex wrapper args wrong"

    # Real cctrl, isolated data dir. Codex mode: CCTRL_PEER names the mailbox;
    # no CCTRL_PEER = silent; the notice names the drain commands; stdin untouched.
    local data="$TMPDIR/doorbell-real"
    mkdir -p "$data"
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer register comet >/dev/null
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer register orchestrator >/dev/null
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send comet --from orchestrator -- hi >/dev/null
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send comet --from orchestrator -- hi2 >/dev/null
    out="$(CCTRL_DATA_DIR="$data" "$ROOT/hooks/peer-doorbell.sh" codex 2>&1)" || fail "codex doorbell without CCTRL_PEER must exit 0"
    [[ -z "$out" ]] || fail "codex doorbell without CCTRL_PEER must be silent: $out"
    local stdin_capture="$TMPDIR/doorbell.stdin" wrapper="$TMPDIR/doorbell-stdin-wrapper.sh"
    cat > "$wrapper" <<SH
#!/usr/bin/env bash
"$ROOT/hooks/peer-doorbell.sh" codex > "$TMPDIR/codex.out" 2>&1 || true
cat > "$stdin_capture"
SH
    chmod +x "$wrapper"
    printf '{"hook":"notify"}' | CCTRL_DATA_DIR="$data" CCTRL_PEER=comet "$wrapper"
    assert_contains "$(cat "$stdin_capture")" '{"hook":"notify"}'
    assert_contains "$(cat "$TMPDIR/codex.out")" "[cctrl] 2 new peer message(s) for comet. Read them all: cctrl peer recv --all --as comet --json"
    # Claude mode outside a cctrl tmux session is a silent no-op, even with CCTRL_PEER.
    rc=0
    out="$(printf '{}' | CCTRL_DATA_DIR="$data" CCTRL_PEER=comet "$ROOT/hooks/peer-doorbell.sh" 2>&1)" || rc=$?
    [[ "$rc" -eq 0 && -z "$out" ]] || fail "Claude doorbell outside cctrl must be silent rc 0 (rc=$rc out=$out)"
    echo "ok: peer-doorbell.sh is a thin, fail-open wrapper; codex mode kept"
}

# ── Plan 108: mailbox drain contract (recv --all/--limit, ack batch, check guard)

_drain_setup() { # data-dir -> registers bob + carol, sends N messages to bob
    local data="$1" n="$2" i
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer register bob >/dev/null
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer register carol >/dev/null
    for ((i = 1; i <= n; i++)); do
        CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send bob --from carol --subject "s$i" -- "body$i" >/dev/null \
            || fail "drain setup: send $i failed"
    done
}

test_peer_check_applies_guard() {
    local data="$TMPDIR/check-guard" out
    mkdir -p "$data"
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer register bob >/dev/null
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer register carol >/dev/null
    CCTRL_DATA_DIR="$data" CCTRL_NOW_UTC=2026-01-01T00:00:00Z "$ROOT/cctrl" peer send bob --from carol -- old >/dev/null
    # bob's name is now held by an occupant stamped after the old message.
    jq '.bob.created_at = "2026-06-01T00:00:00Z"' "$data/peers.json" > "$data/p" && mv "$data/p" "$data/peers.json"
    CCTRL_DATA_DIR="$data" CCTRL_NOW_UTC=2026-07-01T00:00:00Z "$ROOT/cctrl" peer send bob --from carol -- new >/dev/null
    out="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer check --as bob --json)"
    jq -e '.queued == 1 and .blocked_by_guard == 1' <<< "$out" >/dev/null \
        || fail "peer check must not count guard-blocked queued mail: $out"
    jq -e 'select(.status == "queued") | .status' "$data/messages.jsonl" >/dev/null \
        || fail "peer check must stay read-only"
    [[ "$(jq -s '[.[] | select(.status == "queued")] | length' "$data/messages.jsonl")" -eq 2 ]] \
        || fail "peer check re-statused mail"
    echo "ok: peer check applies the addressee guard read-only"
}

test_peer_recv_all_and_limit() {
    local data="$TMPDIR/recv-all" out
    mkdir -p "$data"
    _drain_setup "$data" 3
    out="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer recv --as bob --limit 2 --json)"
    jq -e '.count == 2 and ([.messages[].subject] == ["s1","s2"]) and (.messages | all(.status == "delivered"))' <<< "$out" >/dev/null \
        || fail "recv --limit 2 must return and flip the two oldest: $out"
    out="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer recv --as bob --all --json)"
    jq -e '.count == 1 and .messages[0].subject == "s3"' <<< "$out" >/dev/null \
        || fail "recv --all must return the rest: $out"
    out="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer recv --as bob --json)"
    jq -e '.empty == true and .message == null' <<< "$out" >/dev/null \
        || fail "plain recv after draining must be empty: $out"
    out="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer recv --as bob --all --json)"
    jq -e '.count == 0 and .empty == true' <<< "$out" >/dev/null || fail "recv --all on empty queue: $out"
    local rc=0
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer recv --as bob --limit 0 --json >/dev/null 2>&1 || rc=$?
    [[ "$rc" -eq 64 ]] || fail "recv --limit 0 must be rejected with 64, got $rc"
    rc=0
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer recv --as bob --all --limit 2 >/dev/null 2>&1 || rc=$?
    [[ "$rc" -eq 64 ]] || fail "recv --all --limit must be rejected with 64, got $rc"
    echo "ok: recv --all / --limit drain in one call; no re-return after"
}

test_peer_recv_no_rereturn() {
    local data="$TMPDIR/recv-noloop" out
    mkdir -p "$data"
    _drain_setup "$data" 1
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer recv --as bob --json >/dev/null
    out="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer recv --as bob --json)"
    jq -e '.empty == true' <<< "$out" >/dev/null || fail "plain recv re-returned delivered mail: $out"
    local rc=0
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer recv --as bob --exit-on-empty >/dev/null || rc=$?
    [[ "$rc" -eq 2 ]] || fail "recv --exit-on-empty must exit 2 once queued is empty, got $rc"
    out="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer recv --as bob --status delivered --json)"
    jq -e '.message.subject == "s1" and .message.status == "delivered"' <<< "$out" >/dev/null \
        || fail "recv --status delivered must return the delivered message: $out"
    echo "ok: plain recv never re-returns delivered mail; --status delivered still can"
}

test_peer_recv_fails_when_the_rewrite_fails() {
    # recv must test the rewrite that marks mail delivered: when it fails (the
    # mailbox.py helper and the mv fallback both), exit 1, print nothing on
    # stdout, and leave the mail queued (it used to print it, rc 0, still queued).
    local data="$TMPDIR/recv-rewrite" bin="$TMPDIR/recv-rewrite-bin" out rc mode real_py before
    mkdir -p "$data" "$bin"
    real_py="$(command -v python3)"
    cat > "$bin/python3" <<SH
#!/bin/bash
if [[ "\${2:-}" == "rewrite" && "\$1" == */lib/mailbox.py ]]; then exit 1; fi
exec "$real_py" "\$@"
SH
    printf '#!/bin/bash\nexit 1\n' > "$bin/mv"
    chmod +x "$bin/python3" "$bin/mv"
    _drain_setup "$data" 2
    before="$(cat "$data/messages.jsonl")"
    for mode in all single; do
        rc=0
        if [[ "$mode" == all ]]; then
            out="$(PATH="$bin:$PATH" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer recv --as bob --all --json 2>"$TMPDIR/recv-rewrite.err")" || rc=$?
        else
            out="$(PATH="$bin:$PATH" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer recv --as bob --json 2>"$TMPDIR/recv-rewrite.err")" || rc=$?
        fi
        [[ "$rc" -eq 1 ]] || fail "recv ($mode) with a failing rewrite must exit 1, got $rc: $out"
        [[ -z "$out" ]] || fail "recv ($mode) with a failing rewrite must print nothing on stdout: $out"
        grep -q "mailbox rewrite failed" "$TMPDIR/recv-rewrite.err" || fail "recv ($mode) must say why on stderr: $(cat "$TMPDIR/recv-rewrite.err")"
        [[ "$(cat "$data/messages.jsonl")" == "$before" ]] || fail "recv ($mode) with a failing rewrite changed the mailbox"
        [[ "$(jq -rs '[.[] | select(.status == "queued")] | length' "$data/messages.jsonl")" -eq 2 ]] || fail "mail must still be queued ($mode)"
    done
    # With a working rewrite the same mail is still received.
    out="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer recv --as bob --all --json)"
    jq -e '.count == 2' <<< "$out" >/dev/null || fail "recv after the failed attempts must still get the mail: $out"
    # A failed stdout write must not look like success (the mail is already marked delivered).
    _drain_setup "$TMPDIR/recv-closed" 1
    rc=0
    CCTRL_DATA_DIR="$TMPDIR/recv-closed" "$ROOT/cctrl" peer recv --as bob --all --json >&- 2>/dev/null || rc=$?
    [[ "$rc" -ne 0 ]] || fail "recv --all --json with a closed stdout must exit non-zero"
    rc=0
    CCTRL_DATA_DIR="$TMPDIR/recv-closed" "$ROOT/cctrl" peer recv --as bob --status delivered --json >&- 2>/dev/null || rc=$?
    [[ "$rc" -ne 0 ]] || fail "recv --json with a closed stdout must exit non-zero"
    echo "ok: recv checks its rewrite: rc 1, nothing printed, mail still queued; a failed stdout write is non-zero"
}

_jqfail_shim() { # bin-dir -> a jq that logs each call's program signature and can fail or truncate one
    local bin="$1" real_jq
    mkdir -p "$bin"
    real_jq="$(command -v jq)"
    cat > "$bin/jq" <<SH
#!/bin/bash
sig=""; skip=0
for a in "\$@"; do
    if (( skip > 0 )); then skip=\$((skip - 1)); continue; fi
    case "\$a" in --arg|--argjson) skip=2; continue ;; esac
    sig+="\$a"\$'\\n'
done
h="\$(printf '%s' "\$sig" | cksum | cut -d' ' -f1)"
[[ -z "\${JQ_SHIM_LOG:-}" ]] || printf '%s\\t%s\\n' "\$h" "\$(printf '%s' "\$sig" | tr '\\n' ' ')" >> "\$JQ_SHIM_LOG"
if [[ -n "\${JQ_FAIL_HASH:-}" && "\$h" == "\$JQ_FAIL_HASH" ]]; then exit 5; fi
if [[ -n "\${JQ_TRUNCATE:-}" && "\$sig" == \$'-c\\n.[]\\n' ]]; then "$real_jq" "\$@" | head -n 1; exit 0; fi
exec "$real_jq" "\$@"
SH
    chmod +x "$bin/jq"
}

_mailbox_intact() { # file expected-lines -> 0 when non-empty, every line a JSON object, no blank line
    local f="$1" n="$2"
    [[ -s "$f" ]] || return 1
    [[ "$(jq -c 'select(type == "object")' "$f" | wc -l | tr -d ' ')" == "$n" ]] || return 1
    [[ "$(grep -c '^$' "$f" || true)" == "0" ]]
}

test_peer_mailbox_rewrite_survives_failing_jq() {
    # A failing jq must never truncate or corrupt messages.jsonl (single recv used
    # to write 0 bytes). For every distinct jq call a command makes, fail that
    # call alone and require: the mailbox is still intact; and when it is byte-
    # identical to before, recv printed nothing and exited non-zero.
    local jf_base="$TMPDIR/jqfail" jf_bin="$TMPDIR/jqfail-bin" jf_pybin="$TMPDIR/jqfail-pybin" jf_run="$TMPDIR/jqfail-run"
    local real_py before out rc sig mode what hashes upd_hash n=0
    mkdir -p "$jf_base"
    _jqfail_shim "$jf_bin"
    real_py="$(command -v python3)"
    mkdir -p "$jf_pybin"
    cat > "$jf_pybin/python3" <<SH
#!/bin/bash
if [[ "\${2:-}" == "rewrite" && "\$1" == */lib/mailbox.py ]]; then exit 1; fi
exec "$real_py" "\$@"
SH
    chmod +x "$jf_pybin/python3"
    _drain_setup "$jf_base/tpl" 2
    before="$(cat "$jf_base/tpl/messages.jsonl")"
    for what in recv-single recv-all ack send; do
        for mode in helper fallback; do
            # Every distinct jq call this command makes.
            rm -rf -- "$jf_run"; cp -R "$jf_base/tpl" "$jf_run"
            : > "$jf_base/log"
            _jqfail_run "$what" "$mode" "$jf_run" "$jf_bin" "$jf_pybin" "$jf_base/log" "" >/dev/null 2>&1 || true
            hashes="$(cut -f1 "$jf_base/log" | sort -u)"
            [[ -n "$hashes" ]] || fail "$what/$mode: the jq shim saw no call"
            upd_hash="$(grep -F 'ack_batch' "$jf_base/log" | head -1 | cut -f1 || true)"
            for sig in $hashes; do
                rm -rf -- "$jf_run"; cp -R "$jf_base/tpl" "$jf_run"
                : > "$jf_base/log2"
                rc=0
                out="$(_jqfail_run "$what" "$mode" "$jf_run" "$jf_bin" "$jf_pybin" "$jf_base/log2" "$sig" 2>"$jf_base/err")" || rc=$?
                n=$((n + 1))
                if [[ "$what" == send ]]; then
                    _mailbox_intact "$jf_run/messages.jsonl" 2 || [[ "$(jq -c 'select(type == "object")' "$jf_run/messages.jsonl" | wc -l | tr -d ' ')" == 3 ]] \
                        || fail "$what/$mode: failing jq $sig left a damaged mailbox"
                    [[ "$(grep -c '^$' "$jf_run/messages.jsonl" || true)" == 0 ]] || fail "$what/$mode: failing jq $sig wrote a blank line"
                    continue
                fi
                [[ -s "$jf_run/messages.jsonl" ]] || fail "$what/$mode: failing jq $sig emptied the mailbox (rc $rc)"
                _mailbox_intact "$jf_run/messages.jsonl" 2 || fail "$what/$mode: failing jq $sig damaged the mailbox (rc $rc)"
                if cmp -s "$jf_run/messages.jsonl" <(printf '%s\n' "$before"); then
                    if [[ "$what" == recv-* ]]; then
                        [[ -z "$out" ]] || jq -e '.ok == false' <<< "$out" >/dev/null 2>&1 || fail "$what/$mode: store untouched but recv printed mail (jq $sig: $(grep -F "$sig" "$jf_base/log" | head -1 | cut -c1-200)): $out"
                        [[ "$rc" -ne 0 ]] || fail "$what/$mode: store untouched but recv exited 0 (jq $sig)"
                    fi
                fi
                compgen -G "$jf_run/messages.jsonl.tmp*" >/dev/null && fail "$what/$mode: a temp file was left behind (jq $sig)"
            done
            # The update call itself: rc 1, nothing printed, store byte-identical, mail queued.
            if [[ "$what" == recv-single && -n "$upd_hash" ]]; then
                rm -rf -- "$jf_run"; cp -R "$jf_base/tpl" "$jf_run"
                rc=0
                out="$(_jqfail_run "$what" "$mode" "$jf_run" "$jf_bin" "$jf_pybin" "$jf_base/log2" "$upd_hash" 2>"$jf_base/err")" || rc=$?
                [[ "$rc" -eq 1 ]] || fail "single recv with a failing update jq must exit 1, got $rc ($mode)"
                [[ -z "$out" ]] || fail "single recv with a failing update jq printed: $out"
                [[ -s "$jf_base/err" ]] || fail "single recv with a failing update jq must say why on stderr"
                cmp -s "$jf_run/messages.jsonl" <(printf '%s\n' "$before") || fail "single recv with a failing update jq changed the store ($mode)"
                [[ "$(jq -rs '[.[] | select(.status == "queued")] | length' "$jf_run/messages.jsonl")" -eq 2 ]] || fail "mail must stay queued ($mode)"
            fi
        done
    done
    # A failing jq must not switch the addressee guard off: mail for an earlier
    # occupant of the name stays unread (not printed, not marked delivered).
    mkdir -p "$jf_base/guard"
    CCTRL_DATA_DIR="$jf_base/guard" "$ROOT/cctrl" peer register bob >/dev/null
    CCTRL_DATA_DIR="$jf_base/guard" "$ROOT/cctrl" peer register carol >/dev/null
    CCTRL_DATA_DIR="$jf_base/guard" CCTRL_NOW_UTC=2026-01-01T00:00:00Z "$ROOT/cctrl" peer send bob --from carol --no-deliver -- old >/dev/null 2>&1
    jq '.bob.created_at = "2026-06-01T00:00:00Z"' "$jf_base/guard/peers.json" > "$jf_base/guard/p" && mv "$jf_base/guard/p" "$jf_base/guard/peers.json"
    : > "$jf_base/log"
    _jqfail_run recv-single helper "$jf_base/guard" "$jf_bin" "$jf_pybin" "$jf_base/log" "" >/dev/null 2>&1 || true
    sig="$(grep -F 'created_at // ""' "$jf_base/log" | head -1 | cut -f1 || true)"
    [[ -n "$sig" ]] || fail "guard check: no jq call reads the peer's created_at"
    for what in recv-single recv-all; do
        rc=0
        out="$(_jqfail_run "$what" helper "$jf_base/guard" "$jf_bin" "$jf_pybin" "$jf_base/log2" "$sig" 2>/dev/null)" || rc=$?
        [[ "$rc" -ne 0 ]] || fail "$what: an unreadable peer record must fail, not skip the addressee guard: $out"
        [[ "$out" != *old* ]] || fail "$what: a failing jq leaked a guard-blocked message: $out"
        [[ "$(jq -r '.status' "$jf_base/guard/messages.jsonl")" == "queued" ]] || fail "$what: a failing jq delivered guard-blocked mail"
    done
    # A jq that exits 0 but emits only part of the rows is caught by the line count.
    rm -rf -- "$jf_run"; cp -R "$jf_base/tpl" "$jf_run"
    rc=0
    out="$(JQ_TRUNCATE=1 _jqfail_run recv-all fallback "$jf_run" "$jf_bin" "$jf_pybin" "$jf_base/log2" "" 2>/dev/null)" || rc=$?
    [[ "$rc" -eq 1 && -z "$out" ]] || fail "a truncating jq in the fallback rewrite must refuse (rc 1, no output), got $rc: $out"
    cmp -s "$jf_run/messages.jsonl" <(printf '%s\n' "$before") || fail "a truncating jq in the fallback rewrite changed the store"
    rm -rf -- "$jf_base" "$jf_bin" "$jf_pybin" "$jf_run"
    echo "ok: no failing jq truncated or corrupted the mailbox ($n failure points over recv, ack, send; helper and fallback rewrite)"
}

_jqfail_run() { # what mode data bin pybin log fail-hash -> runs one command under the shims
    local what="$1" mode="$2" data="$3" bin="$4" pybin="$5" log="$6" hash="$7" path id
    path="$bin:$PATH"
    [[ "$mode" == fallback ]] && path="$bin:$pybin:$PATH"
    case "$what" in
        recv-single) PATH="$path" JQ_SHIM_LOG="$log" JQ_FAIL_HASH="$hash" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer recv --as bob --json ;;
        recv-all) PATH="$path" JQ_SHIM_LOG="$log" JQ_FAIL_HASH="$hash" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer recv --as bob --all --json ;;
        ack)
            # The id exists in the template; it is delivered in a copy made by an unshimmed recv.
            CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer recv --as bob --all --json >/dev/null
            id="$(jq -r 'select(.subject == "s1") | .id' "$data/messages.jsonl")"
            PATH="$path" JQ_SHIM_LOG="$log" JQ_FAIL_HASH="$hash" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer ack "$id" --as bob --json ;;
        send)
            PATH="$path" JQ_SHIM_LOG="$log" JQ_FAIL_HASH="$hash" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send bob --from carol --subject s3 --no-deliver --json -- body3 ;;
    esac
}

_failing_rewrite_bin() { # bin-dir -> python3 (mailbox.py rewrite) and mv that fail, so every rewrite fails
    local bin="$1" real_py
    mkdir -p "$bin"
    real_py="$(command -v python3)"
    cat > "$bin/python3" <<SH
#!/bin/bash
if [[ "\${2:-}" == "rewrite" && "\$1" == */lib/mailbox.py ]]; then exit 1; fi
exec "$real_py" "\$@"
SH
    printf '#!/bin/bash\nexit 1\n' > "$bin/mv"
    chmod +x "$bin/python3" "$bin/mv"
}

test_peer_ack_reports_failures_instead_of_success() {
    # A failed rewrite, or a jq that cannot say whether the ack changed anything,
    # must not read as "Acked": rc 1, a line on stderr, the row stays delivered.
    local data="$TMPDIR/ack-fail" bin="$TMPDIR/ack-fail-bin" jbin="$TMPDIR/ack-fail-jq" log="$TMPDIR/ack-fail.log"
    local out rc id sig before
    _failing_rewrite_bin "$bin"
    _jqfail_shim "$jbin"
    _drain_setup "$data" 1
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer recv --as bob --all --json >/dev/null
    id="$(jq -r '.id' "$data/messages.jsonl")"
    before="$(cat "$data/messages.jsonl")"
    rc=0
    out="$(PATH="$bin:$PATH" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer ack "$id" --as bob --json 2>"$TMPDIR/ack-fail.err")" || rc=$?
    [[ "$rc" -eq 1 ]] || fail "ack with a failing rewrite must exit 1, got $rc: $out"
    [[ "$out" != *'"acked"'* && "$out" != *'"status": "acked"'* ]] || fail "ack with a failing rewrite printed success: $out"
    grep -q "could not record the ack" "$TMPDIR/ack-fail.err" || fail "ack with a failing rewrite must say why on stderr"
    [[ "$(cat "$data/messages.jsonl")" == "$before" ]] || fail "ack with a failing rewrite changed the store"
    # The jq that reads .changed fails: not a success either.
    : > "$log"
    PATH="$jbin:$PATH" JQ_SHIM_LOG="$log" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer ack "$id" --as bob --json >/dev/null 2>&1 || true
    sig="$(grep -F -e '-r .changed ' "$log" | head -1 | cut -f1 || true)"
    printf '%s\n' "$before" > "$data/messages.jsonl"
    [[ -n "$sig" ]] || fail "ack: no jq call reads .changed"
    rc=0
    out="$(PATH="$jbin:$PATH" JQ_FAIL_HASH="$sig" CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer ack "$id" --as bob --json 2>"$TMPDIR/ack-fail.err")" || rc=$?
    [[ "$rc" -eq 1 ]] || fail "ack with a failing .changed jq must exit 1, got $rc: $out"
    grep -q "not changed" "$TMPDIR/ack-fail.err" || fail "ack with a failing .changed jq must say what state the row has: $(cat "$TMPDIR/ack-fail.err")"
    [[ "$(jq -r '.status' "$data/messages.jsonl")" == "delivered" ]] || fail "ack with a failing .changed jq must leave the row delivered"
    rm -rf -- "$data" "$bin" "$jbin"
    rm -f -- "$log" "$TMPDIR/ack-fail.err"
    echo "ok: ack with a failed rewrite or a failed .changed jq exits 1 and leaves the row delivered"
}

test_peer_identity_jq_failure_stops_the_command() {
    # A jq that fails while reading the peer's binding must not read as "no
    # binding" (that switches the sender check off): ack exits non-zero and
    # leaves the mail delivered; recv exits non-zero and leaves it queued.
    local data="$TMPDIR/bind-fail" jbin="$TMPDIR/bind-fail-jq" pybin="$TMPDIR/bind-fail-py" log="$TMPDIR/bind-fail.log"
    local out rc sig what rows want
    _jqfail_shim "$jbin"
    mkdir -p "$pybin"
    _drain_setup "$data" 1
    for what in ack recv-single; do
        rm -rf -- "$data"; _drain_setup "$data" 1
        : > "$log"
        _jqfail_run "$what" helper "$data" "$jbin" "$pybin" "$log" "" >/dev/null 2>&1 || true
        sig="$(grep -F 'provider_task_id != null or .external_identity != null' "$log" | head -1 | cut -f1 || true)"
        [[ -n "$sig" ]] || fail "$what: no jq call reads the peer binding"
        rm -rf -- "$data"; _drain_setup "$data" 1
        rows="$(wc -l < "$data/messages.jsonl" | tr -d ' ')"
        rc=0
        out="$(_jqfail_run "$what" helper "$data" "$jbin" "$pybin" "$TMPDIR/bind-fail.log2" "$sig" 2>/dev/null)" || rc=$?
        [[ "$rc" -ne 0 ]] || fail "$what: a failing binding jq must stop the command: $out"
        [[ "$(wc -l < "$data/messages.jsonl" | tr -d ' ')" == "$rows" ]] || fail "$what: a failing binding jq still stored a message"
        want=queued; [[ "$what" == ack ]] && want=delivered
        [[ "$(jq -rs --arg w "$want" '[.[] | select(.status != $w)] | length' "$data/messages.jsonl")" -eq 0 ]] || fail "$what: a failing binding jq still changed mail"
    done
    rm -rf -- "$data" "$jbin" "$pybin"
    rm -f -- "$log" "$TMPDIR/bind-fail.log2"
    echo "ok: a failing binding jq stops ack and recv instead of skipping the sender check"
}

test_peer_recv_single_stamps_and_prints_the_ack_command() {
    # A single recv (no --all/--limit) stamps the delivered row with its
    # ack_token, prints it, and ends the human output with the ready ack command.
    local data="$TMPDIR/recv-single-stamp" out tok id other human
    _drain_setup "$data" 2
    out="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer recv --as bob --json)"
    tok="$(jq -r '.ack_token // empty' <<< "$out")"
    [[ "$tok" == ab-* ]] || fail "single recv --json must print an ack_token: $out"
    id="$(jq -r '.message.id' <<< "$out")"
    [[ "$(jq -r --arg i "$id" 'select(.id == $i) | .ack_batch' "$data/messages.jsonl")" == "$tok" ]] \
        || fail "single recv must store the printed token on the row it delivered"
    other="$(jq -r --arg i "$id" 'select(.id != $i) | .id' "$data/messages.jsonl")"
    [[ "$(jq -r --arg i "$other" 'select(.id == $i) | (.ack_batch // "none") + ":" + .status' "$data/messages.jsonl")" == "none:queued" ]] \
        || fail "single recv must not stamp or deliver the other row"
    out="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer ack --batch "$tok" --as bob --json)"
    jq -e --arg i "$id" '.acked == [$i]' <<< "$out" >/dev/null || fail "the single recv token must ack exactly its row: $out"
    human="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer recv --as bob)"
    other="$(jq -r 'select(.status == "delivered") | .id' "$data/messages.jsonl")"
    [[ "$(printf '%s\n' "$human" | tail -n 1)" == "Read it, then ack it once handled: cctrl peer ack $other --as bob" ]] \
        || fail "single human recv must end with the ready ack command: $(printf '%s\n' "$human" | tail -n 2)"
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer ack "$other" --as bob >/dev/null
    out="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer recv --as bob --json)"
    jq -e '.empty == true and (has("ack_token")) and .ack_token == null' <<< "$out" >/dev/null || fail "an empty single recv must carry ack_token: null: $out"
    echo "ok: single recv stamps the token, prints it, and ends with the ready ack command"
}

test_peer_ack_guard_uses_the_provider_id() {
    # Mail addressed to a provider task id is ackable only by the peer that
    # holds that id; a peer with another id, or none, is refused (rc 64) and
    # the row stays delivered. Identity resolution (which needs a live provider
    # session for a peer with an id) is replaced by the values it would set.
    local data="$TMPDIR/ack-provider" out rc id ptid
    mkdir -p "$data"
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer register bob >/dev/null
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer register carol >/dev/null
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send bob --from carol --no-deliver -- hi >/dev/null 2>&1
    jq '.recipient_provider_task_id = "task-A" | .status = "delivered"' "$data/messages.jsonl" > "$data/m" && mv "$data/m" "$data/messages.jsonl"
    id="$(jq -r '.id' "$data/messages.jsonl")"
    for ptid in "" "task-B"; do
        rc=0
        # shellcheck disable=SC2016 # evaluated in the sourced shell
        out="$(PTID="$ptid" CCTRL_DATA_DIR="$data" cctrl_source_eval '
            _mailbox_resolve_identity_for_mode() { MAILBOX_RESOLVED_IDENTITY=bob; MAILBOX_RESOLVED_PEER_CREATED=""; MAILBOX_RESOLVED_PROVIDER_ID="$PTID"; }
            _peer_cmd_ack "'"$id"'" --as bob --json' 2>&1)" || rc=$?
        [[ "$rc" -eq 64 ]] || fail "ack with provider id '${ptid:-none}' against a row for task-A must exit 64, got $rc: $out"
        [[ "$(jq -r '.status' "$data/messages.jsonl")" == "delivered" ]] || fail "a refused ack changed the row (provider id '${ptid:-none}')"
    done
    rc=0
    # shellcheck disable=SC2016 # evaluated in the sourced shell
    out="$(PTID=task-A CCTRL_DATA_DIR="$data" cctrl_source_eval '
        _mailbox_resolve_identity_for_mode() { MAILBOX_RESOLVED_IDENTITY=bob; MAILBOX_RESOLVED_PEER_CREATED=""; MAILBOX_RESOLVED_PROVIDER_ID="$PTID"; }
        _peer_cmd_ack "'"$id"'" --as bob --json' 2>&1)" || rc=$?
    [[ "$rc" -eq 0 && "$(jq -r '.status' "$data/messages.jsonl")" == "acked" ]] || fail "the holder of task-A must be able to ack (rc $rc): $out"
    echo "ok: the ack guard compares the provider id: other or no id refused, the holder acks"
}

test_peer_ack_all_blocked_exits_64() {
    # An ack whose every requested id was blocked by the addressee guard acked
    # nothing and exits 64 with the `blocked` list (ids and token batches); a
    # mixed batch keeps exit 0.
    local data="$TMPDIR/ack-allblocked" out rc=0 old1 old2 new1 tok
    mkdir -p "$data"
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer register bob >/dev/null
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer register carol >/dev/null
    CCTRL_DATA_DIR="$data" CCTRL_NOW_UTC=2026-01-01T00:00:00Z "$ROOT/cctrl" peer send bob --from carol --subject o1 --no-deliver -- old1 >/dev/null 2>&1
    CCTRL_DATA_DIR="$data" CCTRL_NOW_UTC=2026-01-01T00:00:01Z "$ROOT/cctrl" peer send bob --from carol --subject o2 --no-deliver -- old2 >/dev/null 2>&1
    tok="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer recv --as bob --all --json | jq -r '.ack_token')"
    jq '.bob.created_at = "2026-06-01T00:00:00Z"' "$data/peers.json" > "$data/p" && mv "$data/p" "$data/peers.json"
    CCTRL_DATA_DIR="$data" CCTRL_NOW_UTC=2026-07-01T00:00:00Z "$ROOT/cctrl" peer send bob --from carol --subject n1 --no-deliver -- new1 >/dev/null 2>&1
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer recv --as bob --all --json >/dev/null
    old1="$(jq -r 'select(.subject == "o1") | .id' "$data/messages.jsonl")"
    old2="$(jq -r 'select(.subject == "o2") | .id' "$data/messages.jsonl")"
    new1="$(jq -r 'select(.subject == "n1") | .id' "$data/messages.jsonl")"
    out="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer ack "$old1" "$old2" --as bob --json)" || rc=$?
    [[ "$rc" -eq 64 ]] || fail "an ack of only blocked ids must exit 64, got $rc: $out"
    jq -e --arg a "$old1" --arg b "$old2" '.acked == [] and .errors == [] and ([.blocked[].id] == [$a,$b])' <<< "$out" >/dev/null \
        || fail "all-blocked ack must still print the blocked list: $out"
    rc=0
    out="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer ack "$old1" "$old2" --as bob 2>&1)" || rc=$?
    [[ "$rc" -eq 64 && "$out" == *"Blocked: 2"* ]] || fail "human all-blocked ack must exit 64 and say Blocked: 2 (rc $rc): $out"
    rc=0
    out="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer ack --batch "$tok" --as bob --json)" || rc=$?
    [[ "$rc" -eq 64 ]] || fail "a token batch whose rows are all blocked must exit 64, got $rc: $out"
    jq -e '.acked == [] and (.blocked | length) == 2' <<< "$out" >/dev/null || fail "token batch blocked list: $out"
    rc=0
    out="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer ack "$old1" "$new1" --as bob --json)" || rc=$?
    [[ "$rc" -eq 0 ]] || fail "a mixed batch must keep exit 0, got $rc: $out"
    jq -e --arg n "$new1" '.acked == [$n] and (.blocked | length) == 1' <<< "$out" >/dev/null || fail "mixed batch report: $out"
    for st in "$old1" "$old2"; do
        [[ "$(jq -r --arg i "$st" 'select(.id == $i) | .status' "$data/messages.jsonl")" == "delivered" ]] || fail "blocked $st was acked"
    done
    echo "ok: an ack where every requested id was blocked exits 64 with the blocked list; a mixed batch exits 0"
}

test_peer_ack_applies_addressee_guard() {
    # A name recycled to a newer occupant must not ack mail delivered to a
    # predecessor: by id (rc 64, reason named), in a batch (rc 0 plus a
    # `blocked` list, valid ids still acked) and by reply's auto-ack. Blocked
    # rows stay delivered.
    local data="$TMPDIR/ack-guard" out rc=0 old1 old2 new1 st
    mkdir -p "$data"
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer register bob >/dev/null
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer register carol >/dev/null
    CCTRL_DATA_DIR="$data" CCTRL_NOW_UTC=2026-01-01T00:00:00Z "$ROOT/cctrl" peer send bob --from carol --subject o1 -- old1 >/dev/null
    CCTRL_DATA_DIR="$data" CCTRL_NOW_UTC=2026-01-01T00:00:01Z "$ROOT/cctrl" peer send bob --from carol --subject o2 -- old2 >/dev/null
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer recv --as bob --all --json >/dev/null
    jq '.bob.created_at = "2026-06-01T00:00:00Z"' "$data/peers.json" > "$data/p" && mv "$data/p" "$data/peers.json"
    CCTRL_DATA_DIR="$data" CCTRL_NOW_UTC=2026-07-01T00:00:00Z "$ROOT/cctrl" peer send bob --from carol --subject n1 -- new1 >/dev/null
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer recv --as bob --all --json >/dev/null
    old1="$(jq -r 'select(.subject == "o1") | .id' "$data/messages.jsonl")"
    old2="$(jq -r 'select(.subject == "o2") | .id' "$data/messages.jsonl")"
    new1="$(jq -r 'select(.subject == "n1") | .id' "$data/messages.jsonl")"
    # by id
    out="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer ack "$old1" --as bob --json 2>&1)" || rc=$?
    [[ "$rc" -eq 64 ]] || fail "ack by id of a predecessor's mail must exit 64, got $rc: $out"
    [[ "$out" == *"earlier session of this name"* ]] || fail "ack by id: reason not named: $out"
    st="$(jq -r --arg i "$old1" 'select(.id == $i) | .status' "$data/messages.jsonl")"
    [[ "$st" == "delivered" ]] || fail "a blocked id must stay delivered, is $st"
    # batch: valid id acked, blocked ones listed, rc 0
    rc=0
    out="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer ack "$old1" "$new1" "$old2" --as bob --json)" || rc=$?
    [[ "$rc" -eq 0 ]] || fail "a batch with blocked rows must exit 0, got $rc: $out"
    jq -e --arg n "$new1" --arg a "$old1" --arg b "$old2" '.acked == [$n] and .errors == []
        and ([.blocked[].id] == [$a,$b]) and (.blocked[0].reason | contains("earlier session"))' <<< "$out" >/dev/null         || fail "ack batch must ack the valid id and list the blocked ones: $out"
    for st in "$old1" "$old2"; do
        [[ "$(jq -r --arg i "$st" 'select(.id == $i) | .status' "$data/messages.jsonl")" == "delivered" ]] || fail "blocked $st was acked"
    done
    # human batch output names the blocked row
    out="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer ack "$old1" "$new1" --as bob 2>&1)"
    [[ "$out" == *"Blocked: 1"* && "$out" == *"$old1"* ]] || fail "human ack output must report the blocked row: $out"
    # reply's auto-ack goes through the same rule
    out="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer reply "$old1" --as bob --no-deliver --json -- "re" 2>&1)" || true
    [[ "$(jq -r --arg i "$old1" 'select(.id == $i) | .status' "$data/messages.jsonl")" == "delivered" ]] \
        || fail "reply auto-ack acked a predecessor's mail: $out"
    jq -e '.ack.state == "failed" or .ack == "failed" or (tostring | contains("earlier session"))' <<< "$out" >/dev/null \
        || fail "reply must report its failed auto-ack: $out"
    echo "ok: ack refuses mail addressed to an earlier occupant of the name (id, batch, reply auto-ack); rows stay delivered"
}

test_peer_ack_batch_token_and_bare_all() {
    # Bare `ack --all` acks nothing (rc 64, lists what waits); `ack --batch TOKEN`
    # acks exactly the mail the recv that printed TOKEN delivered.
    local data="$TMPDIR/ack-token" out rc=0 tok1 tok2 tok3 a1 a2 b1 st h
    mkdir -p "$data"
    _drain_setup "$data" 2
    out="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer recv --as bob --all --json)"
    tok1="$(jq -r '.ack_token' <<< "$out")"
    [[ "$tok1" == ab-* ]] || fail "recv --all must print an ack_token: $out"
    a1="$(jq -r 'select(.subject == "s1") | .id' "$data/messages.jsonl")"
    a2="$(jq -r 'select(.subject == "s2") | .id' "$data/messages.jsonl")"
    [[ "$(jq -r 'select(.subject == "s1" or .subject == "s2") | .ack_batch' "$data/messages.jsonl" | sort -u)" == "$tok1" ]] \
        || fail "the printed token must be the one stored on both messages"
    jq -e --arg t "$tok1" '[.messages[].ack_batch] | all(. == $t)' <<< "$out" >/dev/null || fail "printed messages must carry the same token"
    # sealed fields untouched: the stored token must not break verification
    h="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer show "$a1" --as bob --json)"
    [[ "$(jq -r '.verification.reason // ""' <<< "$h")" != "seal-mismatch" ]] || fail "ack_batch must stay outside the sealed fields: $h"
    # Bare --all: refused, lists, acks nothing. Chained `recv >/dev/null; ack --all` is the incident.
    out="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer ack --all --as bob --json)" || rc=$?
    [[ "$rc" -eq 64 ]] || fail "bare ack --all must exit 64, got $rc: $out"
    jq -e --arg a "$a1" '.ok == false and (.waiting | length == 2) and (.waiting[0] | .id == $a and .from == "carol" and .subject == "s1" and (.delivered_at | length > 0))' <<< "$out" >/dev/null \
        || fail "bare ack --all must list id, from, subject, delivered_at: $out"
    rc=0
    out="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer ack --all --as bob 2>&1)" || rc=$?
    [[ "$rc" -eq 64 && "$out" == *"$a1"* && "$out" == *"carol"* && "$out" == *"s1"* && "$out" == *"peer show $a1"* ]] \
        || fail "human bare ack --all must list the mail with a peer show hint (rc $rc): $out"
    [[ "$(jq -rs '[.[] | select(.status == "acked")] | length' "$data/messages.jsonl")" -eq 0 ]] || fail "bare ack --all acked something"
    # human recv footer prints the token
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send bob --from carol --subject s3 -- body3 >/dev/null
    out="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer recv --as bob --all)"
    tok2="$(sed -n 's/.*peer ack --batch \(ab-[0-9a-f]*\) --as bob.*/\1/p' <<< "$out" | head -1)"
    [[ -n "$tok2" && "$tok2" != "$tok1" ]] || fail "human recv footer must print a fresh batch token: $out"
    [[ "$(jq -r 'select(.subject == "s3") | .ack_batch' "$data/messages.jsonl")" == "$tok2" ]] || fail "footer token is not the stored token"
    # A token never acks mail delivered after it; wrong and foreign tokens are refused.
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send bob --from carol --subject s4 -- body4 >/dev/null
    tok3="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer recv --as bob --all --json | jq -r '.ack_token')"
    b1="$(jq -r 'select(.subject == "s4") | .id' "$data/messages.jsonl")"
    out="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer ack --batch "$tok1" --as bob --json)"
    jq -e --arg a "$a1" --arg b "$a2" '.acked == [$a,$b] and .errors == []' <<< "$out" >/dev/null || fail "batch 1 token must ack exactly batch 1: $out"
    for st in s3 s4; do
        [[ "$(jq -r --arg s "$st" 'select(.subject == $s) | .status' "$data/messages.jsonl")" == "delivered" ]] || fail "token 1 acked later mail $st"
    done
    rc=0; CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer ack --batch ab-0000 --as bob --json >/dev/null 2>&1 || rc=$?
    [[ "$rc" -eq 64 ]] || fail "wrong token must exit 64, got $rc"
    rc=0; CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer ack --batch "$tok3" --as carol --json >/dev/null 2>&1 || rc=$?
    [[ "$rc" -eq 64 ]] || fail "a token of another peer must exit 64, got $rc"
    [[ "$(jq -r --arg i "$b1" 'select(.id == $i) | .status' "$data/messages.jsonl")" == "delivered" ]] || fail "foreign token acked bob's mail"
    rc=0; CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer ack --batch "$tok3" "$b1" --as bob --json >/dev/null 2>&1 || rc=$?
    [[ "$rc" -eq 64 ]] || fail "--batch together with ids must exit 64, got $rc"
    rc=0; CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer ack --batch --as bob >/dev/null 2>&1 || rc=$?
    [[ "$rc" -eq 64 ]] || fail "--batch without a token must exit 64, got $rc"
    out="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer ack --batch "$tok3" --as bob --json)"
    jq -e --arg b "$b1" '.acked == [$b]' <<< "$out" >/dev/null || fail "token 3 must ack s4: $out"
    # single recv: token printed and stored are the same one
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send bob --from carol --subject s5 -- body5 >/dev/null
    out="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer recv --as bob --json)"
    [[ "$(jq -r '.ack_token' <<< "$out")" == "$(jq -r 'select(.subject == "s5") | .ack_batch' "$data/messages.jsonl")" ]] || fail "single recv token differs from the stored one: $out"
    # a recv that delivers nothing prints no token
    out="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer recv --as bob --all --status queued --json)"
    jq -e '.ack_token == null and .empty == true' <<< "$out" >/dev/null || fail "an empty recv must print a null ack_token: $out"
    echo "ok: bare ack --all acks nothing and lists what waits; ack --batch acks exactly one recv's mail; the printed and stored token are the same"
}

test_peer_ack_multi_and_all() {
    local data="$TMPDIR/ack-multi" out rc=0 id1 id2 id3 q tok
    mkdir -p "$data"
    _drain_setup "$data" 3
    tok="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer recv --as bob --all --json | jq -r '.ack_token')"
    id1="$(jq -r 'select(.subject == "s1") | .id' "$data/messages.jsonl")"
    id2="$(jq -r 'select(.subject == "s2") | .id' "$data/messages.jsonl")"
    id3="$(jq -r 'select(.subject == "s3") | .id' "$data/messages.jsonl")"
    out="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer ack "$id1" "$id2" --as bob --json)"
    jq -e --arg a "$id1" --arg b "$id2" '.acked == [$a,$b] and .errors == []' <<< "$out" >/dev/null \
        || fail "ack id1 id2 must ack both: $out"
    out="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer ack --batch "$tok" --as bob --json)"
    jq -e --arg a "$id1" --arg b "$id2" --arg c "$id3" '.acked == [$c] and .noop == [$a,$b]' <<< "$out" >/dev/null || fail "ack --batch must ack the rest: $out"
    # A queued id in a batch is an error with the recv --all hint; the valid id is still acked.
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send bob --from carol --subject s4 -- body4 >/dev/null
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer send bob --from carol --subject s5 -- body5 >/dev/null
    CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer recv --as bob --json >/dev/null
    id1="$(jq -r 'select(.subject == "s4") | .id' "$data/messages.jsonl")"
    q="$(jq -r 'select(.subject == "s5") | .id' "$data/messages.jsonl")"
    out="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer ack "$id1" "$q" --as bob --json)" || rc=$?
    [[ "$rc" -eq 64 ]] || fail "ack with a queued id must exit 64, got $rc"
    jq -e --arg a "$id1" --arg q "$q" '.acked == [$a] and (.errors | length == 1) and .errors[0].id == $q
        and (.errors[0].reason | contains("cctrl peer recv --all --as bob"))' <<< "$out" >/dev/null \
        || fail "ack batch partial success/hint wrong: $out"
    [[ "$(jq -r --arg a "$id1" 'select(.id == $a) | .status' "$data/messages.jsonl")" == "acked" ]] \
        || fail "valid id in a failing batch must still be acked"
    # Single-id contract unchanged.
    out="$(CCTRL_DATA_DIR="$data" "$ROOT/cctrl" peer ack "$id1" --as bob --json)"
    jq -e '.status == "acked" and .message.id != null' <<< "$out" >/dev/null || fail "single-id ack JSON shape changed: $out"
    echo "ok: ack takes several ids or --all, reports per id, keeps the single-id shape"
}
