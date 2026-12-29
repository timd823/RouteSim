#!/usr/bin/env python3
"""Writes a structurally valid but useless pairing file for offline bridge tests."""
import plistlib, subprocess, sys, tempfile, os

out = sys.argv[1]
tmp = tempfile.mkdtemp()
pems = {}
for name in ("root", "host", "dev"):
    key, crt = os.path.join(tmp, name + ".key"), os.path.join(tmp, name + ".crt")
    subprocess.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", key,
                    "-out", crt, "-days", "2", "-subj", "/CN=" + name], check=True, capture_output=True)
    pems[name] = (open(key, "rb").read(), open(crt, "rb").read())
plist = {
    "DeviceCertificate": pems["dev"][1], "HostPrivateKey": pems["host"][0], "HostCertificate": pems["host"][1],
    "RootPrivateKey": pems["root"][0], "RootCertificate": pems["root"][1],
    "SystemBUID": "00000000-1111-2222-3333-444444444444", "HostID": "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE",
    "EscrowBag": b"x" * 20, "WiFiMACAddress": "00:11:22:33:44:55", "UDID": "00008030-000000000000002E",
}
with open(out, "wb") as f:
    plistlib.dump(plist, f)
