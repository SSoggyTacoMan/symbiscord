"""Event hub: a numbered, bounded event log that long-poll clients wait on.

Every event gets a monotonically increasing `seq`. A client asks for
"everything after seq N" and either gets it right away or waits until
something arrives (or the timeout passes). If N has fallen out of the
buffer, or the relay restarted (different `epoch`), the client is told to
`reset`, meaning: re-fetch state with /bootstrap and /messages.
"""

from __future__ import annotations

import asyncio
import secrets
import time
from collections import deque

# Event types that only matter to a client watching that channel.
CHANNEL_SCOPED = {"msg", "edit", "del", "typing"}


class Hub:
    def __init__(self, maxlen: int = 2000):
        self.epoch = secrets.token_hex(4)
        self.seq = 0
        self._log: deque[dict] = deque(maxlen=maxlen)
        self._changed = asyncio.Event()

    def publish(self, etype: str, **fields) -> dict:
        self.seq += 1
        event = {"seq": self.seq, "type": etype, **fields}
        self._log.append(event)
        # Wake every waiter, then arm a fresh Event for the next round.
        self._changed.set()
        self._changed = asyncio.Event()
        return event

    def _oldest_seq(self) -> int:
        return self._log[0]["seq"] if self._log else self.seq + 1

    def _collect(self, since: int, channel: str | None) -> list[dict]:
        out = []
        for ev in self._log:
            if ev["seq"] <= since:
                continue
            if ev["type"] in CHANNEL_SCOPED and ev.get("channel") != channel:
                continue
            out.append(ev)
        return out

    async def wait(
        self, since: int, epoch: str | None, channel: str | None, timeout: float
    ) -> dict:
        """Long-poll. Returns {"epoch", "seq", "events": [...]} or {"reset": True, ...}."""
        if epoch != self.epoch or since > self.seq or (since < self._oldest_seq() - 1 and self._log):
            return {"epoch": self.epoch, "seq": self.seq, "reset": True, "events": []}

        deadline = time.monotonic() + timeout
        while True:
            events = self._collect(since, channel)
            if events:
                return {"epoch": self.epoch, "seq": events[-1]["seq"], "events": events}
            # Nothing relevant: advance the cursor past filtered-out events so the
            # client does not re-scan them, then sleep until the next publish.
            since = self.seq
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                return {"epoch": self.epoch, "seq": since, "events": []}
            changed = self._changed
            try:
                await asyncio.wait_for(changed.wait(), remaining)
            except asyncio.TimeoutError:
                return {"epoch": self.epoch, "seq": since, "events": []}
