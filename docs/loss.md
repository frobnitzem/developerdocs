# Data-loss tests (`integration/loss.sh`)

**Status: Draft. Not implemented.** Nothing below exists yet; the behaviors
described as risks have not been tested. Written 2026-12-17 as a follow-on to
[integration-testing.md](integration-testing.md).

## Why

Two behaviors that appeared once psik callbacks started working (see "Findings"
in integration-testing.md) could lose events, and `smoke.sh` cannot see them
because its consumer is prompt and its data is small:

1. **Forwarder cancel.** When the producer job reaches a final state,
   `Transfer.transition` cancels the forwarder (the code's comment says it
   "*should* shut down on its own"). If the consumer is behind, the events still
   queued in the cache are lost when fastcache is killed.
2. **Idle timer vs. a late consumer.** fastcache ends a stream when no message has
   *arrived* for `timeout` ms (the profiles set 5000). If the consumer connects
   late, the cache queue fills, lclstreamer blocks, the receiver sees no messages,
   and the cache exits after 5 s with the rest of the events unsent. Seen once by
   accident (a pull delayed by 25 s). The timeout must exceed the longest
   expected consumer start-up delay.

## Where it goes

A separate front-end, `integration/loss.sh`, in step 4 of the script sequence in
`integration/README.md` (its own row: same dependencies as `smoke.sh`, writes
`results/loss-<UTC timestamp>/`).

- Not in `smoke.sh`: smoke stays short (about 40 s) and green; this needs more data
  and deliberate waiting, and part of it will fail until the behavior is decided.
- Not in `timing.sh`: that is a performance suite (owned by another session); this
  checks correctness.

It uses the `smoke` profile (mTLS only) and reuses `it_stack` and `it_pull` from
`lib/common.sh` unchanged.

## New pieces

- `profiles/lclstreamer-large.yaml`: a transfer request with more data than the
  cache can hold. The cache queue is about 100 messages (`hwm` 10), so a few
  hundred events of about 1 MB each.
- A throttled consumer: pipe the pull into a slow reader, for example
  `lclstream pull -d URL | (sleep N; cat)`. The full pipe stalls the pull, the
  queue fills, and lclstreamer blocks, so a backlog is still in the cache when the
  producer finishes.

## Scenarios

Each asserts that the number of entries pulled equals the number of events the
request generates.

| scenario | consumer | tests | expected today |
|---|---|---|---|
| `control` | prompt, fast, on the large request | that a failure below comes from the slowness and not from the request size | pass |
| `slow` | starts at once, reads slowly | forwarder cancel: producer finishes with a backlog in the cache | unknown; this is the risk, not yet observed |
| `late` | connects after more than `timeout` (5 s) | idle timer vs. a late consumer | loses events |

## Open decision

Should `late` fail the suite until the semantics change, or be reported as a known
failure that does not affect the exit code? Until decided, the plan is the second:
print the loss and the reason ("fastcache idle timer fired before the consumer
connected"), record it in `checks.tsv` as `xfail`, and exit 0.

Whatever the answer for `late`, `slow` should fail the suite if it loses data, since
that would be the API cancelling a forwarder that still holds data.

## Related decisions that this test informs

- The fastcache developers prefer idle timers to counting connect/disconnect events.
  This test shows what an idle timer must tolerate: it should measure consumer
  inactivity as well as producer inactivity, or be long enough for the slowest
  consumer start-up. It does not argue for connect counting.
- If `slow` loses data, the fix is in lclstream_api (do not cancel the forwarder on
  producer completion, or wait for the cache to drain or time out), not in fastcache.
