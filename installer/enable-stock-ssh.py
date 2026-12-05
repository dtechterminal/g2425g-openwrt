#!/usr/bin/env python3
"""
enable-stock-ssh.py — Enable root SSH on a Nokia G-2425G via its web UI.

Usage:
    python3 enable-stock-ssh.py [--host 192.168.1.254] [--web-user admin] [--web-pass PASSWORD]

Dependencies: Python 3.7+, requests, cryptography (pip install requests cryptography).
"""

import argparse, base64, hashlib, os, re, socket, struct, subprocess, sys, time, zlib

try:
    import requests
except ImportError:
    sys.exit("ERROR: 'requests' not installed. Run: pip install requests")

try:
    from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes
    from cryptography.hazmat.primitives import serialization
    from cryptography.hazmat.primitives.asymmetric import padding as asym_padding
except ImportError:
    sys.exit("ERROR: 'cryptography' not installed. Run: pip install cryptography")


# ---------------------------------------------------------------------------
# Nokia web login crypto (matches crypto_page.js + login_page.submit)
# ---------------------------------------------------------------------------

def _b64url(data):
    """Nokia base64url on raw bytes: base64-encode, then + -> -, / -> _, strip padding."""
    return base64.b64encode(data).decode().replace("+", "-").replace("/", "_").rstrip("=")

def _b64url_escape(s):
    """Nokia base64url_escape on a string that's already text: just char substitution."""
    return s.replace("+", "-").replace("/", "_").replace("=", ".")

def _aes_cbc_encrypt(key, iv, plaintext):
    """AES-128-CBC with PKCS7 padding. key/iv are 16 bytes."""
    pad = 16 - (len(plaintext) % 16)
    padded = plaintext + bytes([pad]) * pad
    enc = Cipher(algorithms.AES(key), modes.CBC(iv)).encryptor()
    return enc.update(padded) + enc.finalize()

def _rsa_encrypt_pkcs1(pubkey_pem, data):
    pub = serialization.load_pem_public_key(pubkey_pem)
    return pub.encrypt(data, asym_padding.PKCS1v15())

def nokia_encrypt_login(pubkey_pem, plaintext_body):
    """
    Wraps plaintext_body with AES-128-CBC + RSA (matches crypto_page.encrypt).
    Returns the POST body string: "encrypted=1&ct=...&ck=..."
    """
    aes_key = os.urandom(16)
    iv = os.urandom(16)
    ct = _aes_cbc_encrypt(aes_key, iv, plaintext_body.encode())

    # RSA-encrypt "base64(aes_key) base64(iv)"
    aes_info = base64.b64encode(aes_key).decode() + " " + base64.b64encode(iv).decode()
    rsa_ct = _rsa_encrypt_pkcs1(pubkey_pem, aes_info.encode())

    # ct: SJCL base64url (strip padding). ck: base64url_escape on JSEncrypt output (= -> .)
    return f"encrypted=1&ct={_b64url(ct)}&ck={_b64url_escape(base64.b64encode(rsa_ct).decode())}"


def nokia_build_login_body(username, password, nonce, csrf_token, pubkey_pem):
    """
    Build the full encrypted POST body for /login.cgi.
    Matches login_page.submit() in crypto_page.js.
    """
    dec_key_b64 = base64.b64encode(os.urandom(16)).decode()
    dec_iv_b64 = base64.b64encode(os.urandom(16)).decode()

    # The Nokia firmware sends credentials in cleartext inside the AES+RSA envelope.
    # The hashed (userhash/response) path is optional and not used on the G-2425G.
    plaintext = (
        f"&username={username}"
        f"&password={password}"
        f"&csrf_token={csrf_token}"
        f"&nonce={nonce}"
        f"&enckey={_b64url_escape(dec_key_b64)}"
        f"&enciv={_b64url_escape(dec_iv_b64)}"
    )

    return nokia_encrypt_login(pubkey_pem, plaintext)


# ---------------------------------------------------------------------------
# Minimal cfg unpack/repack (from rajkosto's nokia-router-cfg-tool.py, MIT)
# ---------------------------------------------------------------------------

class _PKCSPassCrypto:
    """AES-256-CBC with PBKDF2-HMAC-SHA256 key derivation (10 iterations)."""
    def __init__(self, password, salt):
        if isinstance(password, str):
            password = password.encode()
        kdf = hashlib.pbkdf2_hmac("sha256", password, salt, 10, dklen=48)
        self.key = kdf[:32]   # AES-256
        self.iv = kdf[32:48]  # 16-byte IV

    def decrypt(self, data):
        dec = Cipher(algorithms.AES(self.key), modes.CBC(self.iv)).decryptor()
        out = dec.update(data) + dec.finalize()
        pad = out[-1]
        if 1 <= pad <= 16 and all(b == pad for b in out[-pad:]):
            return out[:-pad]
        return None  # bad padding = wrong key

    def encrypt(self, data):
        pad = 16 - (len(data) % 16)
        data += bytes([pad]) * pad
        enc = Cipher(algorithms.AES(self.key), modes.CBC(self.iv)).encryptor()
        return enc.update(data) + enc.finalize()


_CFG_PASSWORDS = [
    "S23l7nZm47XyMGs6y6oJpN9CR4nbfIZHJ4VRwp7HcdV6o2YvUmeNYFlz08Otwz78",
    "437361",
    "ALCLB2B#",
]

def cfg_unpack(data):
    """Unpack .cfg -> (xml_bytes, fw_magic, repack_password).
    Header (small, little-endian): [0:4] cfg_magic, [4:8] data_size,
    [8:12] crc32, [12:16] uncomp_size, [16:20] fw_magic.
    Compressed/encrypted data at offset 0x14.
    Encrypted payload starts with 0xFF + 8-byte salt + ciphertext.
    """
    u32 = lambda b: struct.unpack("<I", b)[0]
    data_size = u32(data[0x04:0x08])
    if data_size == 0:
        data_size = u32(data[0x08:0x0c])  # large header
    fw_magic = u32(data[0x10:0x14])
    compressed = data[0x14:0x14 + data_size]
    try:
        return zlib.decompress(compressed), fw_magic, None
    except zlib.error:
        pass
    if compressed[0:1] == b"\xff":
        salt = compressed[1:9]
        enc = compressed[9:]
        for pw in _CFG_PASSWORDS:
            try:
                dec = _PKCSPassCrypto(pw, salt).decrypt(enc)
                if dec is None:
                    continue
                return zlib.decompress(dec), fw_magic, pw
            except (zlib.error, ValueError):
                continue
    raise ValueError("cannot decrypt config backup")

def cfg_pack(xml_bytes, fw_magic, password):
    import binascii
    compressed = zlib.compress(xml_bytes)
    if password:
        salt = os.urandom(8)
        enc = _PKCSPassCrypto(password, salt).encrypt(compressed)
        payload = b"\xff" + salt + enc
    else:
        payload = compressed
    crc = binascii.crc32(payload) & 0xFFFFFFFF
    hdr = struct.pack("<5I", 0x00123123, len(payload), crc, len(xml_bytes), fw_magic)
    return hdr + payload


# ---------------------------------------------------------------------------
# Config XML modification
# ---------------------------------------------------------------------------

def enable_ssh_in_xml(xml_text, ssh_pass="admin"):
    """Modify config XML to enable root SSH via ONTUSER."""
    xml_text = xml_text.replace(
        'X_ASB_COM_EnableSSHAccessSwitch dv="false" rw="RW" t="boolean" v="false"',
        'X_ASB_COM_EnableSSHAccessSwitch dv="false" rw="RW" t="boolean" v="true"',
    )
    xml_text = xml_text.replace(
        '<LimitAccount_ONTUSER rw="RW" t="boolean" v="true">',
        '<LimitAccount_ONTUSER rw="RW" t="boolean" v="false">',
    )
    # This firmware stores account passwords as CLEARTEXT in the config
    # (verified: the web admin password round-trips verbatim in a
    # <Password ... t="string" v="..." ckn="key3"> field). ckn="key3" is a
    # key-name tag, not an indication the value is encrypted, and no field in
    # the config uses ealgo. So write the password in that same plaintext
    # format; do not pre-encrypt it.
    esc = (ssh_pass.replace("&", "&amp;").replace("<", "&lt;")
                   .replace(">", "&gt;").replace('"', "&quot;"))
    old = re.search(
        r'<TelnetSshAccount\. n="TelnetSshAccount" t="staticObject">.*?</TelnetSshAccount\.>',
        xml_text, re.DOTALL,
    )
    if not old:
        raise ValueError("TelnetSshAccount block not found")
    xml_text = (
        xml_text[:old.start()]
        + '<TelnetSshAccount. n="TelnetSshAccount" t="staticObject">\n'
          '<Enable rw="RW" t="boolean" v="True"></Enable>\n'
          '<UserName ml="64" rw="RW" t="string" v="ONTUSER"></UserName>\n'
          f'<Password ml="64" rw="RW" t="string" v="{esc}" ckn="key3"></Password>\n'
          '</TelnetSshAccount.>'
        + xml_text[old.end():]
    )
    return xml_text


# ---------------------------------------------------------------------------
# Web session
# ---------------------------------------------------------------------------

class NokiaWeb:
    def __init__(self, host="192.168.1.254"):
        self.host = host
        self.base = f"http://{host}"
        self.s = requests.Session()

    def login(self, username, password):
        page = self.s.get(f"{self.base}/").text
        nonce_m = re.search(r'var nonce\s*=\s*"([^"]+)"', page)
        token_m = re.search(r'var token\s*="([^"]+)"', page)
        pk_m = re.search(r"var pubkey\s*=\s*'(.*?)'", page, re.DOTALL)
        if not all([nonce_m, token_m, pk_m]):
            raise RuntimeError("cannot parse login page")

        nonce = nonce_m.group(1)
        token = token_m.group(1)
        pk_pem = pk_m.group(1).replace("\\\n", "\n").strip()
        if pk_pem.count("\n") < 3:
            pk_pem = pk_pem.replace("\\n", "\n")

        body = nokia_build_login_body(username, password, nonce, token, pk_pem.encode())
        resp = self.s.post(
            f"{self.base}/login.cgi", data=body.encode("ascii"),
            headers={
                "X-Requested-With": "XMLHttpRequest",
                "Content-Type": "application/x-www-form-urlencoded",
            },
            allow_redirects=False,
        )
        return resp.status_code == 299

    def export_config(self):
        page = self.s.get(f"{self.base}/usb.cgi?backup").text
        csrf = re.search(r'name="csrf_token"\s+.*?value="([^"]*)"', page)
        csrf_val = re.search(r'name="csrf_val"\s+.*?value="([^"]*)"', page)
        resp = self.s.post(f"{self.base}/usb.cgi?export", data={
            "csrf_token": csrf.group(1) if csrf else "",
            "csrf_val": csrf_val.group(1) if csrf_val else "",
        })
        if resp.status_code != 200 or len(resp.content) < 100:
            raise RuntimeError(f"export failed: {resp.text[:200]}")
        return resp.content

    def import_config(self, cfg_data):
        page = self.s.get(f"{self.base}/usb.cgi?backup").text
        csrf = re.search(r'name="csrf_token"\s+.*?value="([^"]*)"', page)
        csrf_val = re.search(r'name="csrf_val"\s+.*?value="([^"]*)"', page)
        resp = self.s.post(f"{self.base}/usb.cgi?import",
            data={
                "csrf_token": csrf.group(1) if csrf else "",
                "csrf_val": csrf_val.group(1) if csrf_val else "",
            },
            files={"filename": ("backupsettings.conf", cfg_data, "application/octet-stream")},
        )
        if "Import Completed" not in resp.text and "doneUpload" not in resp.text:
            raise RuntimeError(f"import failed: {resp.text[:300]}")

    def reboot(self):
        page = self.s.get(f"{self.base}/reboot.cgi").text
        csrf = re.search(r'name="csrf_token"\s+.*?value="([^"]*)"', page)
        try:
            self.s.post(f"{self.base}/reboot.cgi?reboot=1",
                data={"csrf_token": csrf.group(1) if csrf else ""}, timeout=5)
        except Exception:
            pass


# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

def wait_for_port(host, port, timeout=180):
    end = time.time() + timeout
    while time.time() < end:
        try:
            s = socket.create_connection((host, port), timeout=3)
            s.close()
            return True
        except (OSError, socket.timeout):
            time.sleep(3)
    return False

def test_ssh_root(host, user="ONTUSER", password="admin"):
    try:
        import paramiko
        t = paramiko.Transport((host, 22))
        t.connect(username=user, password=password)
        chan = t.open_session()
        chan.exec_command("id")
        out = chan.recv(4096).decode()
        t.close()
        return "uid=0" in out
    except ImportError:
        pass
    try:
        env = os.environ.copy()
        env["SSHPASS"] = password
        p = subprocess.run(
            f"sshpass -e ssh -o KexAlgorithms=+diffie-hellman-group1-sha1 "
            f"-o HostKeyAlgorithms=+ssh-rsa -o PubkeyAcceptedAlgorithms=+ssh-rsa "
            f"-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null {user}@{host} id",
            shell=True, capture_output=True, timeout=15, env=env,
        )
        return "uid=0" in p.stdout.decode()
    except Exception:
        return False


# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------

def main():
    ap = argparse.ArgumentParser(description="Enable root SSH on a Nokia G-2425G via its web UI.")
    ap.add_argument("--host", default="192.168.1.254")
    ap.add_argument("--web-user", default="admin")
    ap.add_argument("--web-pass", required=True)
    ap.add_argument("--ssh-user", default="ONTUSER")
    ap.add_argument("--ssh-pass", default="admin")
    ap.add_argument("--no-reboot", action="store_true")
    args = ap.parse_args()

    def say(msg):
        print(msg, flush=True)

    say(f"[1/6] Connecting to {args.host}...")
    w = NokiaWeb(args.host)

    say(f"[2/6] Logging in as {args.web_user}...")
    if not w.login(args.web_user, args.web_pass):
        sys.exit(f"ERROR: web login failed for {args.web_user}@{args.host}")
    say("       OK")

    say("[3/6] Exporting config backup...")
    cfg_raw = w.export_config()
    say(f"       {len(cfg_raw)} bytes")

    say("[4/6] Enabling SSH in config...")
    xml, fw_magic, pw = cfg_unpack(cfg_raw)
    xml_text = enable_ssh_in_xml(xml.decode(errors="replace"), args.ssh_pass)
    cfg_new = cfg_pack(xml_text.encode(), fw_magic, pw)
    say(f"       Repacked {len(cfg_new)} bytes")

    say("[5/6] Importing modified config...")
    w.import_config(cfg_new)
    say("       Import completed")

    if args.no_reboot:
        say("Done (--no-reboot). Reboot the router manually to apply SSH.")
        return

    say("[6/6] Rebooting and waiting for SSH...")
    w.reboot()
    time.sleep(10)
    if not wait_for_port(args.host, 22, timeout=180):
        sys.exit("ERROR: SSH did not come up after reboot")
    time.sleep(10)

    if test_ssh_root(args.host, args.ssh_user, args.ssh_pass):
        say(f"\nRoot SSH ready: {args.ssh_user}@{args.host} (password: {args.ssh_pass})")
    else:
        sys.exit(f"WARNING: SSH up but {args.ssh_user} login failed. Try rebooting once more.")


if __name__ == "__main__":
    main()
