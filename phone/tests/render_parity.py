"""Render a corpus with the relay's render.py, for phone/tests/direct.test.js to compare.

stdin:  {"names": {"users": {...}, "roles": {...}, "channels": {...}}, "inputs": [str, ...]}
stdout: [{"text": ..., "html": ..., "snippet": ...}, ...]
"""

import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "relay"))

from symrelay.render import Resolvers, snippet, to_html, to_text  # noqa: E402

data = json.load(sys.stdin)
n = data["names"]
r = Resolvers(
    user=lambda i: n["users"].get(str(i)),
    role=lambda i: n["roles"].get(str(i)),
    channel=lambda i: n["channels"].get(str(i)),
)
out = [{"text": to_text(s, r), "html": to_html(s, r), "snippet": snippet(s, 20)} for s in data["inputs"]]
json.dump(out, sys.stdout)
