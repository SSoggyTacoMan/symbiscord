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

def run(text):
    p = subprocess.run([BIN] + KEYS, input=text.encode(), capture_output=True)
    return p.stdout.decode()

random.seed(7)
for i in range(3000):
    doc = gen()
    indent = random.choice([None, 1, "\t"])
    text = json.dumps(doc, indent=indent, ensure_ascii=random.random() < 0.5)
    out = run(text)
    if out == "ERR" or json.loads(out) != drop(json.loads(text)):
        print("MISMATCH", text[:300], "->", out[:300]); sys.exit(1)
for bad in ['{"a":1', '{"a" 1}', '[1,]x', '"unterminated', '{"a":1}}', '', '{,}']:
    if run(bad) != "ERR":
        print("accepted bad input", repr(bad)); sys.exit(1)
print("slim OK (3000 fuzz docs + bad inputs)")
