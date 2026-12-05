"""Fuzz json_drop_keys against Python's json: output must parse and equal the expected tree."""
import json, random, subprocess, sys
BIN = sys.argv[1]
KEYS = ["presences", "members", "emojis", "x"]
WORDS = ["presences", "members", "emojis", "x", "id", "name", "d", "t", "é", "a\"b", "back\\slash", "☃", "😀"]

def gen(depth=0):
    r = random.random()
    if depth > 6 or r < 0.3:
        return random.choice([0, -1.5e10, 3.25, True, False, None, "", "s\"q", "\\n\\t", "ünï", "😀 \u0001", 12345678901234567890])
    if r < 0.65:
        return {random.choice(WORDS): gen(depth + 1) for _ in range(random.randint(0, 5))}
    return [gen(depth + 1) for _ in range(random.randint(0, 5))]

def drop(v):
    if isinstance(v, dict):
        return {k: drop(x) for k, x in v.items() if k not in KEYS}
    if isinstance(v, list):
        return [drop(x) for x in v]
    return v

def canonical(v):
    return json.dumps(v, sort_keys=True)

def run(text):
    p = subprocess.run([BIN] + KEYS, input=text.encode(), capture_output=True)
    return p.returncode, p.stdout.decode()

random.seed(7)
for i in range(3000):
    doc = gen()
    indent = random.choice([None, 1, "\t"])
    text = json.dumps(doc, indent=indent, ensure_ascii=random.random() < 0.5)
    code, out = run(text)
    if code != 0 or out == "ERR" or canonical(json.loads(out)) != canonical(drop(json.loads(text))):
        print("MISMATCH", text[:300], "->", out[:300], "exit", code); sys.exit(1)
# Invalid documents: the driver's designated failure is exit 1 with "ERR".
for bad in ['{"a":1', '{"a" 1}', '[1,]x', '"unterminated', '{"a":1}}', '', '{,}',
            '{"x":bogus,"ok":true}', '{"a":"\\q"}', '{"a":01}', '{"a":1.}']:
    code, out = run(bad)
    if code != 1 or out != "ERR":
        print("accepted bad input", repr(bad), "exit", code, "->", repr(out)); sys.exit(1)
# Escaped spellings of a drop key must be dropped too.
code, out = run('{"\\u0070resences":1,"ok":true}')
if code != 0 or canonical(json.loads(out)) != canonical({"ok": True}):
    print("escaped drop key survived", code, out); sys.exit(1)
print("slim OK (3000 fuzz docs + bad inputs)")

# Exercise the production size gate and drop list called by DirectSocket.
ready = {"op": 0, "t": "READY", "d": {
    "user_settings_proto": "Wg0KCwoJaW52aXNpYmxl",
    "presences": [{"blob": "x" * (65 * 1024)}],
}}
p = subprocess.run([BIN], input=json.dumps(ready).encode(), capture_output=True, check=True)
del ready["d"]["presences"]
assert json.loads(p.stdout) == ready, "the trimmed READY must still carry Invisible"
print("gateway READY slimming OK")
