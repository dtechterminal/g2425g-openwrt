#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
"""Minimal SIP UDP probe for the G-2425G LAN softphone account.

Standard library only; no audio. Reads the password from the environment
(SIP_PASSWORD) so it never appears in a process list or a log.

  SIP_PASSWORD=... ./sip_probe.py register 192.168.1.254 softphone
  SIP_PASSWORD=... ./sip_probe.py invite   192.168.1.254 softphone 200
      INVITE with digest auth; prints every response code; CANCELs after
      180 Ringing (or after --ring seconds), or ACK+BYE after 200 OK.

Exit status 0 when the expected final answer came back (200 for REGISTER;
180 then 487 for an INVITE to a ringing line, or 200 for an answered one).
"""
import argparse
import hashlib
import os
import random
import re
import socket
import sys
import time


def md5(s):
    return hashlib.md5(s.encode()).hexdigest()


class Dialog:
    def __init__(self, server, port, user, password, local_ip):
        self.server, self.port = server, port
        self.user, self.password = user, password
        self.sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.sock.bind((local_ip, 0))
        self.sock.settimeout(1.0)
        self.lip, self.lport = self.sock.getsockname()
        self.call_id = f"{random.getrandbits(64):x}@{self.lip}"
        self.tag = f"{random.getrandbits(32):x}"
        self.cseq = 0

    def via(self, branch):
        return f"SIP/2.0/UDP {self.lip}:{self.lport};branch=z9hG4bK{branch};rport"

    def request(self, method, uri, to, extra="", body="", branch=None, cseq=None):
        if cseq is None:
            self.cseq += 1
            cseq = self.cseq
        branch = branch or f"{random.getrandbits(48):x}"
        msg = (
            f"{method} {uri} SIP/2.0\r\n"
            f"Via: {self.via(branch)}\r\n"
            f"Max-Forwards: 70\r\n"
            f"From: <sip:{self.user}@{self.server}>;tag={self.tag}\r\n"
            f"To: {to}\r\n"
            f"Call-ID: {self.call_id}\r\n"
            f"CSeq: {cseq} {method}\r\n"
            f"Contact: <sip:{self.user}@{self.lip}:{self.lport}>\r\n"
            f"User-Agent: g2425g-sip-probe\r\n"
            f"{extra}"
            f"Content-Length: {len(body.encode())}\r\n\r\n{body}"
        )
        self.sock.sendto(msg.encode(), (self.server, self.port))
        return branch, cseq

    def recv(self, timeout):
        end = time.time() + timeout
        while time.time() < end:
            try:
                data, _ = self.sock.recvfrom(65535)
            except socket.timeout:
                continue
            text = data.decode(errors="replace")
            first = text.split("\r\n", 1)[0]
            m = re.match(r"SIP/2.0 (\d{3})", first)
            if m:
                return int(m.group(1)), text
            # a request from the server (e.g. BYE): answer 200
            self.sock.sendto(self.reply_ok(text).encode(), (self.server, self.port))
        return None, None

    @staticmethod
    def reply_ok(req):
        heads = [l for l in req.split("\r\n") if re.match(r"(?i)(via|from|to|call-id|cseq):", l)]
        return "SIP/2.0 200 OK\r\n" + "\r\n".join(heads) + "\r\nContent-Length: 0\r\n\r\n"

    def auth(self, text, method, uri):
        m = re.search(r'(?im)^WWW-Authenticate: Digest (.*)$', text)
        if not m:
            return ""
        p = dict(re.findall(r'(\w+)="?([^",]+)"?', m.group(1)))
        ha1 = md5(f"{self.user}:{p['realm']}:{self.password}")
        ha2 = md5(f"{method}:{uri}")
        if "qop" in p:
            nc, cnonce = "00000001", f"{random.getrandbits(32):x}"
            resp = md5(f"{ha1}:{p['nonce']}:{nc}:{cnonce}:auth:{ha2}")
            q = f', qop=auth, nc={nc}, cnonce="{cnonce}"'
        else:
            resp = md5(f"{ha1}:{p['nonce']}:{ha2}")
            q = ""
        opaque = f', opaque="{p["opaque"]}"' if "opaque" in p else ""
        return (f'Authorization: Digest username="{self.user}", realm="{p["realm"]}", nonce="{p["nonce"]}", '
                f'uri="{uri}", response="{resp}", algorithm=MD5{q}{opaque}\r\n')


def sdp(ip):
    return ("v=0\r\no=- 1 1 IN IP4 {0}\r\ns=-\r\nc=IN IP4 {0}\r\nt=0 0\r\n"
            "m=audio 40000 RTP/AVP 0 8\r\na=rtpmap:0 PCMU/8000\r\na=rtpmap:8 PCMA/8000\r\na=sendrecv\r\n").format(ip)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("action", choices=["register", "invite"])
    ap.add_argument("server")
    ap.add_argument("user")
    ap.add_argument("number", nargs="?")
    ap.add_argument("--port", type=int, default=5060)
    ap.add_argument("--local", default="0.0.0.0", help="local address to send from")
    ap.add_argument("--ring", type=float, default=3.0, help="seconds to let it ring before CANCEL")
    a = ap.parse_args()
    pw = os.environ.get("SIP_PASSWORD")
    if pw is None:
        sys.exit("set SIP_PASSWORD")
    if a.local == "0.0.0.0":
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        s.connect((a.server, a.port))
        a.local = s.getsockname()[0]
        s.close()
    d = Dialog(a.server, a.port, a.user, pw, a.local)
    codes = []

    if a.action == "register":
        uri = f"sip:{a.server}"
        to = f"<sip:{a.user}@{a.server}>"
        # short registration: it expires on its own a minute later
        d.request("REGISTER", uri, to, "Expires: 60\r\n")
        code, text = d.recv(5)
        codes.append(code)
        if code == 401:
            d.request("REGISTER", uri, to, "Expires: 60\r\n" + d.auth(text, "REGISTER", uri))
            code, text = d.recv(5)
            codes.append(code)
        print("REGISTER:", " ".join(str(c) for c in codes))
        return 0 if codes and codes[-1] == 200 else 1

    if not a.number:
        sys.exit("invite needs a number")
    uri = f"sip:{a.number}@{a.server}"
    to = f"<{uri}>"
    body = sdp(a.local)
    ctype = "Content-Type: application/sdp\r\n"
    branch, cseq = d.request("INVITE", uri, to, ctype, body)
    code, text = d.recv(5)
    codes.append(code)
    if code == 401:
        d.request("ACK", uri, to, branch=branch, cseq=cseq)
        branch, cseq = d.request("INVITE", uri, to, ctype + d.auth(text, "INVITE", uri), body)
    to_tag = None
    t_end = time.time() + 30
    rang_at = None
    final = None
    while time.time() < t_end:
        code, text = d.recv(1)
        if code is None:
            if rang_at and time.time() - rang_at >= a.ring:
                d.request("CANCEL", uri, to, branch=branch, cseq=cseq)
                rang_at = None
            continue
        if not codes or codes[-1] != code:
            codes.append(code)
        m = re.search(r"(?im)^To:.*;tag=([^;\s>]+)", text)
        if m:
            to_tag = m.group(1)
        if code == 180 and rang_at is None and final is None:
            rang_at = time.time()
        if code >= 200 and re.search(r"(?im)^CSeq: \d+ INVITE", text):
            final = code
            tt = f"{to};tag={to_tag}" if to_tag else to
            d.request("ACK", uri, tt, branch=branch if code >= 300 else None, cseq=cseq)
            if code == 200:
                time.sleep(1)
                d.request("BYE", uri, tt)
                c2, _ = d.recv(3)
                codes.append(f"BYE:{c2}")
            break
    print(f"INVITE {a.number}:", " ".join(str(c) for c in codes))
    if final == 200:
        return 0
    return 0 if final == 487 and 180 in codes else 1


if __name__ == "__main__":
    sys.exit(main())
