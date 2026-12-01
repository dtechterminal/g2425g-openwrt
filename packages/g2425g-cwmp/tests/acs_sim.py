#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
"""Minimal TR-069 ACS for testing the G-2425G CWMP client on a LAN.

Standard library only. Answers Inform with InformResponse, then sends the
RPCs of a scenario one per empty POST / CPE response, and ends the session
with 204 No Content. Every CPE message is summarised on stdout (method,
fault codes, parameter names and values) and appended to --log as JSON.

  ./acs_sim.py --listen 192.168.1.100:7557 --scenario voice-only.json

A scenario is a JSON list of sessions; each session is a list of RPCs:
  [ [ {"rpc": "GetParameterValues", "names": ["InternetGatewayDevice.DeviceInfo."]},
      {"rpc": "SetParameterValues", "params": [["Name", "value", "xsd:string"]], "key": "k1"},
      {"rpc": "AddObject", "object": "...VoiceProfile.", "key": "k2"},
      {"rpc": "DeleteObject", "object": "...VoiceProfile.3.", "key": "k3"},
      {"rpc": "Download", "file_type": "1 Firmware Upgrade Image", "url": "http://..."},
      {"rpc": "Upload", "file_type": "2 Vendor Log File", "url": "http://..."},
      {"rpc": "Reboot"}, {"rpc": "FactoryReset"},
      {"rpc": "ScheduleInform", "delay": 5},
      {"rpc": "SetParameterAttributes", "name": "...", "notification": 2},
      {"rpc": "GetParameterNames", "path": "...", "next_level": true},
      {"rpc": "GetRPCMethods"} ] ]
Session n of the scenario is served to the n-th Inform; later Informs get
an empty session. Use only test data: no real credentials.

--connreq URL USER PASS sends a connection request (HTTP digest) to the
CPE once the server is up.
"""
import argparse
import json
import re
import sys
import threading
import time
import urllib.request
import xml.etree.ElementTree as ET
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from xml.sax.saxutils import escape

SOAP = "http://schemas.xmlsoap.org/soap/envelope/"
CWMP = "urn:dslforum-org:cwmp-1-0"


def envelope(body, cwmp_id):
    return (
        '<?xml version="1.0" encoding="UTF-8"?>\n'
        f'<soap_env:Envelope xmlns:soap_env="{SOAP}" '
        'xmlns:soap_enc="http://schemas.xmlsoap.org/soap/encoding/" '
        'xmlns:xsd="http://www.w3.org/2001/XMLSchema" '
        'xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" '
        f'xmlns:cwmp="{CWMP}">'
        f'<soap_env:Header><cwmp:ID soap_env:mustUnderstand="1">{escape(cwmp_id)}</cwmp:ID></soap_env:Header>'
        f'<soap_env:Body>{body}</soap_env:Body></soap_env:Envelope>'
    ).encode()


def rpc_body(r):
    m = r["rpc"]
    if m == "GetParameterValues":
        names = "".join(f"<string>{escape(n)}</string>" for n in r["names"])
        return (f'<cwmp:GetParameterValues><ParameterNames soap_enc:arrayType="xsd:string[{len(r["names"])}]">'
                f"{names}</ParameterNames></cwmp:GetParameterValues>")
    if m == "GetParameterNames":
        return (f"<cwmp:GetParameterNames><ParameterPath>{escape(r.get('path', ''))}</ParameterPath>"
                f"<NextLevel>{'1' if r.get('next_level') else '0'}</NextLevel></cwmp:GetParameterNames>")
    if m == "SetParameterValues":
        ps = "".join(
            f'<ParameterValueStruct><Name>{escape(p[0])}</Name>'
            f'<Value xsi:type="{p[2] if len(p) > 2 else "xsd:string"}">{escape(str(p[1]))}</Value></ParameterValueStruct>'
            for p in r["params"])
        return (f'<cwmp:SetParameterValues><ParameterList soap_enc:arrayType="cwmp:ParameterValueStruct[{len(r["params"])}]">'
                f"{ps}</ParameterList><ParameterKey>{escape(r.get('key', ''))}</ParameterKey></cwmp:SetParameterValues>")
    if m == "SetParameterAttributes":
        return ('<cwmp:SetParameterAttributes><ParameterList soap_enc:arrayType="cwmp:SetParameterAttributesStruct[1]">'
                f"<SetParameterAttributesStruct><Name>{escape(r['name'])}</Name><NotificationChange>1</NotificationChange>"
                f"<Notification>{int(r.get('notification', 0))}</Notification><AccessListChange>0</AccessListChange>"
                '<AccessList soap_enc:arrayType="xsd:string[0]"></AccessList></SetParameterAttributesStruct>'
                "</ParameterList></cwmp:SetParameterAttributes>")
    if m in ("AddObject", "DeleteObject"):
        return (f"<cwmp:{m}><ObjectName>{escape(r['object'])}</ObjectName>"
                f"<ParameterKey>{escape(r.get('key', ''))}</ParameterKey></cwmp:{m}>")
    if m == "Download":
        return ("<cwmp:Download><CommandKey>sim</CommandKey>"
                f"<FileType>{escape(r['file_type'])}</FileType><URL>{escape(r['url'])}</URL>"
                "<Username></Username><Password></Password>"
                f"<FileSize>{int(r.get('size', 0))}</FileSize><TargetFileName></TargetFileName>"
                "<DelaySeconds>0</DelaySeconds><SuccessURL></SuccessURL><FailureURL></FailureURL></cwmp:Download>")
    if m == "Upload":
        return ("<cwmp:Upload><CommandKey>sim</CommandKey>"
                f"<FileType>{escape(r['file_type'])}</FileType><URL>{escape(r['url'])}</URL>"
                "<Username></Username><Password></Password><DelaySeconds>0</DelaySeconds></cwmp:Upload>")
    if m == "Reboot":
        return "<cwmp:Reboot><CommandKey>sim</CommandKey></cwmp:Reboot>"
    if m == "FactoryReset":
        return "<cwmp:FactoryReset></cwmp:FactoryReset>"
    if m == "ScheduleInform":
        return (f"<cwmp:ScheduleInform><DelaySeconds>{int(r.get('delay', 0))}</DelaySeconds>"
                "<CommandKey>sim</CommandKey></cwmp:ScheduleInform>")
    if m == "GetRPCMethods":
        return "<cwmp:GetRPCMethods></cwmp:GetRPCMethods>"
    raise ValueError(f"unknown rpc {m}")


def local(tag):
    return tag.rsplit("}", 1)[-1]


def summarise(xml):
    """Return (method, details dict) for a CPE message."""
    root = ET.fromstring(xml)
    body = next(e for e in root if local(e.tag) == "Body")
    msg = list(body)[0]
    method = local(msg.tag)
    d = {"method": method}
    if method == "Fault":
        detail = msg.find(".//{%s}Fault" % CWMP)
        if detail is None:
            detail = next((e for e in msg.iter() if local(e.tag) == "Fault" and e is not msg), msg)
        d["fault"] = next((e.text for e in detail.iter() if local(e.tag) == "FaultCode"), None)
        d["string"] = next((e.text for e in detail.iter() if local(e.tag) == "FaultString"), None)
        d["params"] = [
            ({local(c.tag): c.text for c in s}) for s in detail.iter() if local(s.tag) == "SetParameterValuesFault"]
    elif method == "Inform":
        d["events"] = [e.text for e in msg.iter() if local(e.tag) == "EventCode"]
        d["device"] = {local(e.tag): e.text for e in next(x for x in msg if local(x.tag) == "DeviceId")}
        d["params"] = {
            next(c.text for c in s if local(c.tag) == "Name"): next(c.text for c in s if local(c.tag) == "Value")
            for s in msg.iter() if local(s.tag) == "ParameterValueStruct"}
    elif method == "GetParameterValuesResponse":
        d["params"] = [
            [next(c.text for c in s if local(c.tag) == "Name"), next(c.text for c in s if local(c.tag) == "Value")]
            for s in msg.iter() if local(s.tag) == "ParameterValueStruct"]
    elif method == "GetParameterNamesResponse":
        d["params"] = [
            [next(c.text for c in s if local(c.tag) == "Name"), next(c.text for c in s if local(c.tag) == "Writable")]
            for s in msg.iter() if local(s.tag) == "ParameterInfoStruct"]
    else:
        d["fields"] = {local(e.tag): e.text for e in msg.iter() if e is not msg and len(e) == 0}
    return method, d


class State:
    def __init__(self, sessions, log):
        self.sessions = sessions
        self.n = 0
        self.queue = []
        self.log = log
        self.lock = threading.Lock()
        self.ids = 0

    def record(self, d):
        d["time"] = time.time()
        print(json.dumps(d, ensure_ascii=False), flush=True)
        if self.log:
            with open(self.log, "a") as f:
                f.write(json.dumps(d, ensure_ascii=False) + "\n")


def make_handler(st):
    class H(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def log_message(self, *a):
            pass

        def send(self, code, body=b""):
            self.send_response(code)
            if body:
                self.send_header("Content-Type", 'text/xml; charset="utf-8"')
            self.send_header("Content-Length", str(len(body)))
            if code == 200 and b"InformResponse" in body:
                self.send_header("Set-Cookie", f"session={int(time.time())}; Path=/")
            self.end_headers()
            if body:
                self.wfile.write(body)

        def next_rpc(self):
            with st.lock:
                if not st.queue:
                    return None
                r = st.queue.pop(0)
                st.ids += 1
            st.record({"acs": "sent", "rpc": r["rpc"], "detail": {k: v for k, v in r.items() if k != "rpc"}})
            return envelope(rpc_body(r), f"sim-{st.ids}")

        def do_POST(self):
            n = int(self.headers.get("Content-Length") or 0)
            data = self.rfile.read(n) if n else b""
            if data.strip():
                try:
                    method, d = summarise(data)
                except Exception as e:  # noqa: BLE001
                    st.record({"cpe": "unparsable", "error": str(e)})
                    self.send(204)
                    return
                st.record({"cpe": method, **{k: v for k, v in d.items() if k != "method"}})
                if method == "Inform":
                    with st.lock:
                        st.queue = list(st.sessions[st.n]) if st.n < len(st.sessions) else []
                        st.n += 1
                    self.send(200, envelope(
                        "<cwmp:InformResponse><MaxEnvelopes>1</MaxEnvelopes></cwmp:InformResponse>", "inform"))
                    return
                if method in ("TransferComplete", "AutonomousTransferComplete"):
                    self.send(200, envelope(f"<cwmp:{method}Response></cwmp:{method}Response>", "tc"))
                    return
                if method == "GetRPCMethods":
                    self.send(200, envelope(
                        "<cwmp:GetRPCMethodsResponse><MethodList soap_enc:arrayType=\"xsd:string[1]\">"
                        "<string>Inform</string></MethodList></cwmp:GetRPCMethodsResponse>", "rpcm"))
                    return
            body = self.next_rpc()
            if body is None:
                st.record({"acs": "session end"})
                self.send(204)
            else:
                self.send(200, body)

        def do_PUT(self):
            n = int(self.headers.get("Content-Length") or 0)
            self.rfile.read(n)
            st.record({"acs": "upload received", "bytes": n})
            self.send(200)

        def do_GET(self):
            st.record({"acs": "file requested", "path": self.path})
            body = b"not a firmware image\n"
            self.send_response(200)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

    return H


def connection_request(url, user, password):
    pm = urllib.request.HTTPPasswordMgrWithDefaultRealm()
    pm.add_password(None, url, user, password)
    opener = urllib.request.build_opener(urllib.request.HTTPDigestAuthHandler(pm))
    try:
        with opener.open(url, timeout=10) as r:
            return r.status
    except urllib.error.HTTPError as e:
        return e.code
    except OSError as e:
        return str(e)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--listen", default="127.0.0.1:7557")
    ap.add_argument("--scenario", help="JSON list of sessions")
    ap.add_argument("--log", help="append every message as JSON here")
    ap.add_argument("--connreq", nargs=3, metavar=("URL", "USER", "PASS"))
    ap.add_argument("--duration", type=float, default=0, help="exit after N seconds (0: run forever)")
    a = ap.parse_args()
    sessions = json.load(open(a.scenario)) if a.scenario else []
    st = State(sessions, a.log)
    host, port = a.listen.rsplit(":", 1)
    srv = ThreadingHTTPServer((host, int(port)), make_handler(st))
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    st.record({"acs": "listening", "on": a.listen, "sessions": len(sessions)})
    if a.connreq:
        time.sleep(0.5)
        st.record({"acs": "connection request", "result": connection_request(*a.connreq)})
    try:
        if a.duration:
            time.sleep(a.duration)
        else:
            while True:
                time.sleep(3600)
    except KeyboardInterrupt:
        pass
    srv.shutdown()


if __name__ == "__main__":
    sys.exit(main())
