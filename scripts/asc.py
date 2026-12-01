#!/usr/bin/env python3
"""App Store Connect API helper.

Reads credentials from environment:
  ASC_KEY_ID, ASC_ISSUER_ID, ASC_KEY_PATH

Usage:
  python3 asc.py whoami
  python3 asc.py bundle-id list
  python3 asc.py bundle-id create <identifier> <name>
  python3 asc.py app list
  python3 asc.py app create <bundleId> <name> <sku> <primaryLocale>
  python3 asc.py raw GET /v1/apps
"""
from __future__ import annotations
import json
import os
import sys
import time
import urllib.request
import urllib.error
from base64 import urlsafe_b64encode

API = "https://api.appstoreconnect.apple.com"


def _b64(data: bytes) -> str:
    return urlsafe_b64encode(data).rstrip(b"=").decode()


def make_jwt() -> str:
    key_id = os.environ["ASC_KEY_ID"]
    issuer_id = os.environ["ASC_ISSUER_ID"]
    key_path = os.environ["ASC_KEY_PATH"]

    header = {"alg": "ES256", "kid": key_id, "typ": "JWT"}
    payload = {
        "iss": issuer_id,
        "iat": int(time.time()),
        "exp": int(time.time()) + 1100,
        "aud": "appstoreconnect-v1",
    }
    header_b64 = _b64(json.dumps(header, separators=(",", ":")).encode())
    payload_b64 = _b64(json.dumps(payload, separators=(",", ":")).encode())
    signing_input = f"{header_b64}.{payload_b64}".encode()

    # ES256 = ECDSA with SHA-256 using P-256 curve
    from cryptography.hazmat.primitives import hashes, serialization
    from cryptography.hazmat.primitives.asymmetric import ec, utils

    with open(key_path, "rb") as f:
        private_key = serialization.load_pem_private_key(f.read(), password=None)
    der_sig = private_key.sign(signing_input, ec.ECDSA(hashes.SHA256()))
    r, s = utils.decode_dss_signature(der_sig)
    raw_sig = r.to_bytes(32, "big") + s.to_bytes(32, "big")
    sig_b64 = _b64(raw_sig)
    return f"{header_b64}.{payload_b64}.{sig_b64}"


def request(method: str, path: str, body: dict | None = None) -> tuple[int, dict]:
    token = make_jwt()
    url = API + path
    data = json.dumps(body).encode() if body else None
    req = urllib.request.Request(url, data=data, method=method)
    req.add_header("Authorization", f"Bearer {token}")
    if body:
        req.add_header("Content-Type", "application/json")
    try:
        with urllib.request.urlopen(req) as resp:
            raw = resp.read()
            if not raw:
                return resp.status, {}
            return resp.status, json.loads(raw.decode())
    except urllib.error.HTTPError as e:
        body = e.read().decode()
        try:
            payload = json.loads(body)
        except Exception:
            payload = {"raw": body}
        return e.code, payload


def cmd_whoami():
    code, data = request("GET", "/v1/apps?limit=1")
    print(f"HTTP {code}")
    if code == 200:
        print("✓ Token valid. Sample apps response:")
        print(json.dumps(data.get("meta", {}), indent=2))
    else:
        print(json.dumps(data, indent=2))


def cmd_bundle_list():
    code, data = request("GET", "/v1/bundleIds?limit=200")
    if code != 200:
        print(f"ERROR {code}: {json.dumps(data, indent=2)}")
        return
    for b in data.get("data", []):
        attr = b["attributes"]
        print(f"  {attr['identifier']:<40} | {attr.get('name','-'):<30} | {attr.get('platform','-')}")


def cmd_bundle_create(identifier: str, name: str):
    body = {
        "data": {
            "type": "bundleIds",
            "attributes": {
                "identifier": identifier,
                "name": name,
                "platform": "IOS",
            },
        }
    }
    code, data = request("POST", "/v1/bundleIds", body)
    if code in (200, 201):
        print(f"✓ Created bundleId: {data['data']['id']} ({identifier})")
        print(json.dumps(data, indent=2))
    else:
        print(f"ERROR {code}:")
        print(json.dumps(data, indent=2))


def cmd_app_list():
    code, data = request("GET", "/v1/apps?limit=200")
    if code != 200:
        print(f"ERROR {code}: {json.dumps(data, indent=2)}")
        return
    for app in data.get("data", []):
        attr = app["attributes"]
        print(f"  {attr['bundleId']:<35} | {attr.get('name','-'):<35} | sku={attr.get('sku','-')}")


def cmd_app_create(bundle_id: str, name: str, sku: str, primary_locale: str = "en-US"):
    # First find the bundleId id
    code, data = request("GET", f"/v1/bundleIds?filter[identifier]={bundle_id}&limit=10")
    if code != 200 or not data.get("data"):
        print(f"ERROR finding bundleId {bundle_id}")
        print(json.dumps(data, indent=2))
        return
    bundle_record_id = data["data"][0]["id"]
    print(f"Found bundleId record: {bundle_record_id}")

    body = {
        "data": {
            "type": "apps",
            "attributes": {
                "bundleId": bundle_id,
                "name": name,
                "primaryLocale": primary_locale,
                "sku": sku,
            },
            "relationships": {
                "bundleId": {
                    "data": {"type": "bundleIds", "id": bundle_record_id}
                }
            },
        }
    }
    code, data = request("POST", "/v1/apps", body)
    if code in (200, 201):
        print(f"✓ Created app: {data['data']['id']} ({name})")
        print(json.dumps(data, indent=2))
    else:
        print(f"ERROR {code}:")
        print(json.dumps(data, indent=2))


def cmd_raw(method: str, path: str):
    code, data = request(method, path)
    print(f"HTTP {code}")
    print(json.dumps(data, indent=2))


def main():
    if len(sys.argv) < 2:
        print(__doc__)
        sys.exit(1)
    cmd = sys.argv[1]
    args = sys.argv[2:]
    try:
        if cmd == "whoami":
            cmd_whoami()
        elif cmd == "bundle-id" and args and args[0] == "list":
            cmd_bundle_list()
        elif cmd == "bundle-id" and args and args[0] == "create":
            cmd_bundle_create(args[1], args[2])
        elif cmd == "app" and args and args[0] == "list":
            cmd_app_list()
        elif cmd == "app" and args and args[0] == "create":
            cmd_app_create(args[1], args[2], args[3], args[4] if len(args) > 4 else "en-US")
        elif cmd == "raw":
            cmd_raw(args[0], args[1])
        else:
            print(__doc__)
            sys.exit(1)
    except KeyError as e:
        print(f"Missing env var: {e}")
        sys.exit(2)


if __name__ == "__main__":
    main()
