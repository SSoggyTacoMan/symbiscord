# -*- coding: utf-8 -*-
# Symbiscord pipe test for PyS60 2.0 (Python 2.5). Milestone M0/M1-lite:
# proves phone -> WLAN -> relay -> Discord works before you touch the Qt SDK.
#
# Copy to E:\Python\ (or E:\data\python\) and run it from the Python script shell.
# Flow: pick access point -> enter relay + key -> /health -> pick server ->
#       pick channel -> read the last messages, send, refresh.

import appuifw
import e32
import httplib
import btsocket

SETTINGS = u"E:\\Data\\symbiscord_pipe.txt"


# --- tiny JSON decoder (Python 2.5 has no json module) -------------------------
class _J(object):
    def __init__(self, s):
        self.s, self.i = s, 0

    def ws(self):
        while self.i < len(self.s) and self.s[self.i] in " \t\r\n":
            self.i += 1

    def value(self):
        self.ws()
        c = self.s[self.i]
        if c == "{":
            return self.obj()
        if c == "[":
            return self.arr()
        if c == '"':
            return self.string()
        for lit, val in (("true", True), ("false", False), ("null", None)):
            if self.s.startswith(lit, self.i):
                self.i += len(lit)
                return val
        return self.number()

    def obj(self):
        self.i += 1
        out = {}
        self.ws()
        if self.s[self.i] == "}":
            self.i += 1
            return out
        while 1:
            self.ws()
            k = self.string()
            self.ws()
            self.i += 1  # ':'
            out[k] = self.value()
            self.ws()
            c = self.s[self.i]
            self.i += 1
            if c == "}":
                return out

    def arr(self):
        self.i += 1
        out = []
        self.ws()
        if self.s[self.i] == "]":
            self.i += 1
            return out
        while 1:
            out.append(self.value())
            self.ws()
            c = self.s[self.i]
            self.i += 1
            if c == "]":
                return out

    def string(self):
        self.i += 1
        buf = []
        while 1:
            c = self.s[self.i]
            if c == '"':
                self.i += 1
                return u"".join(buf)
            if c == "\\":
                n = self.s[self.i + 1]
                if n == "u":
                    buf.append(unichr(int(self.s[self.i + 2:self.i + 6], 16)))
                    self.i += 6
                    continue
                buf.append({"n": u"\n", "t": u"\t", "r": u"\r", "b": u"\b", "f": u"\f"}.get(n, n))
                self.i += 2
                continue
            buf.append(c)
            self.i += 1

    def number(self):
        j = self.i
        while self.i < len(self.s) and self.s[self.i] in "+-0123456789.eE":
            self.i += 1
        t = self.s[j:self.i]
        if "." in t or "e" in t or "E" in t:
            return float(t)
        return int(t)


def jdecode(s):
    return _J(s).value()


def jstr(u):
    # The relay accepts form-encoded bodies, so no JSON encoder is needed for sending.
    return u.encode("utf-8")


# --- relay client ----------------------------------------------------------
class Relay(object):
    def __init__(self, host, port, key):
        self.host, self.port, self.key = host, port, key

    def call(self, method, path, form=None):
        import urllib
        conn = httplib.HTTPConnection(self.host, self.port)
        headers = {"X-Relay-Key": self.key}
        body = None
        if form is not None:
            body = urllib.urlencode(form)
            headers["Content-Type"] = "application/x-www-form-urlencoded"
        conn.request(method, path, body, headers)
        r = conn.getresponse()
        data = r.read()
        conn.close()
        return r.status, jdecode(data)


def load_settings():
    try:
        f = open(SETTINGS)
        host, port = f.read().split("\n")[:2]
        f.close()
        return host, int(port)
    except Exception:
        return "192.168.1.", 8080


def save_settings(host, port):
    # Host and port only: E:\ is readable by every app, so the relay key is never saved.
    try:
        f = open(SETTINGS, "w")
        f.write("%s\n%d\n" % (host, port))
        f.close()
    except Exception:
        pass


def choose_access_point():
    apid = btsocket.select_access_point()
    if apid is None:
        return False
    btsocket.set_default_access_point(btsocket.access_point(apid))
    return True


def fmt(messages):
    lines = []
    for m in messages:
        mark = u""
        if m.get("highlight"):
            mark = u"(!) "
        lines.append(u"%s%s: %s" % (mark, m["author"]["name"], m["text"] or u"[attachment]"))
    return u"\n\n".join(lines)


class App(object):
    def __init__(self):
        self.lock = e32.Ao_lock()
        self.text = appuifw.Text()
        self.channel = None
        self.last_id = None

    def run(self):
        appuifw.app.title = u"Symbiscord pipe"
        appuifw.app.exit_key_handler = self.lock.signal
        if not choose_access_point():
            return
        host, port = load_settings()
        host = appuifw.query(u"Relay IP or host", "text", unicode(host))
        if not host:
            return
        port = appuifw.query(u"Relay port", "number", port) or 8080
        key = appuifw.query(u"Relay key (blank if none)", "text") or u""
        host, key = str(host), str(key)
        save_settings(host, port)
        self.relay = Relay(host, port, key)

        try:
            status, health = self.relay.call("GET", "/health")
        except Exception, e:
            appuifw.note(u"Can't reach relay: %s" % e, "error")
            return
        if not health.get("authed"):
            appuifw.note(u"Relay says: wrong key", "error")
            return
        appuifw.note(u"Pipe OK! Bot: %s" % health["me"]["name"], "conf")

        status, boot = self.relay.call("GET", "/bootstrap")
        guilds = boot["guilds"]
        gi = appuifw.selection_list([g["name"] for g in guilds], search_field=1)
        if gi is None:
            return
        chans = guilds[gi]["channels"]
        ci = appuifw.selection_list([u"#" + c["name"] for c in chans], search_field=1)
        if ci is None:
            return
        self.channel = chans[ci]["id"]
        appuifw.app.title = u"#" + chans[ci]["name"]

        appuifw.app.body = self.text
        appuifw.app.menu = [(u"Refresh", self.refresh), (u"Send", self.send), (u"Exit", self.lock.signal)]
        self.refresh()
        self.lock.wait()

    def refresh(self):
        try:
            status, d = self.relay.call("GET", "/messages?channel=%s&limit=20" % self.channel)
        except Exception, e:
            appuifw.note(u"Network error: %s" % e, "error")
            return
        self.text.set(fmt(d["messages"]))
        self.text.set_pos(self.text.len())

    def send(self):
        msg = appuifw.query(u"Message", "text")
        if not msg:
            return
        try:
            status, d = self.relay.call("POST", "/messages", {"channel": self.channel, "content": jstr(msg)})
        except Exception, e:
            appuifw.note(u"Network error: %s" % e, "error")
            return
        if status == 429:
            appuifw.note(u"Slow down: retry in %.0f s" % d["retry_after"], "info")
        elif status != 200:
            appuifw.note(u"Not sent: %s" % d.get("detail", d.get("error")), "error")
        self.refresh()


App().run()
