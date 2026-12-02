"""Token bucket for outgoing messages. The phone must never be able to spam Discord."""

from __future__ import annotations

import time


class TokenBucket:
    def __init__(self, burst: int, interval: float, clock=time.monotonic):
        self.capacity = float(burst)
        self.interval = interval  # seconds per token
        self.tokens = float(burst)
        self.clock = clock
        self.updated = clock()

    def _refill(self) -> None:
        now = self.clock()
        self.tokens = min(self.capacity, self.tokens + (now - self.updated) / self.interval)
        self.updated = now

    def take(self) -> float:
        """Consume a token. Returns 0 on success, else seconds until one is available."""
        self._refill()
        if self.tokens >= 1:
            self.tokens -= 1
            return 0.0
        return round((1 - self.tokens) * self.interval, 2)
