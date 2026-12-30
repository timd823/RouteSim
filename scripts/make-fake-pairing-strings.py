#!/usr/bin/env python3
"""Rewrites a pairing file with certificates as <string> (as some tools export it)."""
import plistlib, sys
p = plistlib.load(open(sys.argv[1], "rb"))
for k in ("DeviceCertificate", "HostPrivateKey", "HostCertificate", "RootPrivateKey", "RootCertificate"):
    p[k] = p[k].decode()
plistlib.dump(p, open(sys.argv[2], "wb"))
