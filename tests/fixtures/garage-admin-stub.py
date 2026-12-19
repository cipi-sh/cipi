#!/usr/bin/env python3
"""A stand-in for Garage's admin API (v2), as far as cipi storage asks: buckets, keys, permissions.

  garage-admin-stub.py <port> <token> <state.json> <objects dir>

Written to the published contract (garage-admin-v2: CreateBucket, GetBucketInfo, ListBuckets,
UpdateBucket, DeleteBucket, AllowBucketKey, DenyBucketKey, CreateKey, GetKeyInfo, ListKeys,
DeleteKey, GetClusterHealth, GetClusterStatus). A bucket's objects are the files of
<objects dir>/<bucket>, which the test's stand-in for the aws command reads and writes.
"""
import json, os, secrets, sys
from http.server import BaseHTTPRequestHandler, HTTPServer
from urllib.parse import urlparse, parse_qs

PORT, TOKEN, STATE, OBJ = int(sys.argv[1]), sys.argv[2], sys.argv[3], sys.argv[4]

def load():
    try:
        return json.load(open(STATE))
    except (OSError, ValueError):
        return {"buckets": {}, "keys": {}}

def save(s):
    json.dump(s, open(STATE, "w"))

def usage(name):
    n = b = 0
    for root, _, files in os.walk(os.path.join(OBJ, name)):
        for f in files:
            n += 1; b += os.path.getsize(os.path.join(root, f))
    return n, b

def bucket_info(s, bid):
    bk = s["buckets"][bid]; n, b = usage(bk["alias"])
    return {"id": bid, "globalAliases": [bk["alias"]], "websiteAccess": bk.get("web", False), "websiteConfig": None,
            "keys": [{"accessKeyId": k, "name": s["keys"][k]["name"], "permissions": p, "bucketLocalAliases": []} for k, p in bk["perms"].items() if k in s["keys"]],
            "objects": n, "bytes": b, "unfinishedUploads": 0, "quotas": bk.get("quotas", {"maxSize": None, "maxObjects": None})}

def key_info(s, kid, secret):
    k = s["keys"][kid]
    return {"name": k["name"], "accessKeyId": kid, "secretAccessKey": k["secret"] if secret else None, "permissions": {"createBucket": False},
            "buckets": [{"id": bid, "globalAliases": [b["alias"]], "localAliases": [], "permissions": b["perms"][kid]} for bid, b in s["buckets"].items() if kid in b["perms"]]}

class H(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def out(self, code, body=None):
        raw = json.dumps(body).encode() if body is not None else b""
        self.send_response(code); self.send_header("Content-Type", "application/json"); self.send_header("Content-Length", str(len(raw))); self.end_headers(); self.wfile.write(raw)
    def handle_any(self, method):
        if self.headers.get("Authorization") != "Bearer " + TOKEN:
            return self.out(403, {"code": "Forbidden"})
        u = urlparse(self.path); q = {k: v[0] for k, v in parse_qs(u.query).items()}; op = u.path.rsplit("/", 1)[-1]
        n = int(self.headers.get("Content-Length") or 0); body = json.loads(self.rfile.read(n) or b"{}") if n else {}
        s = load()
        if op == "GetClusterHealth": return self.out(200, {"status": "healthy", "knownNodes": 1, "connectedNodes": 1, "storageNodes": 1, "storageNodesOk": 1})
        if op == "GetClusterStatus": return self.out(200, {"layoutVersion": 1, "nodes": [{"id": "ab" * 32, "isUp": True, "draining": False, "role": {"zone": "cipi"}}]})
        if op == "ListBuckets": return self.out(200, [{"id": bid, "globalAliases": [b["alias"]], "localAliases": []} for bid, b in s["buckets"].items()])
        if op == "ListKeys": return self.out(200, [{"id": k, "name": v["name"]} for k, v in s["keys"].items()])
        if op == "CreateBucket" and method == "POST":
            alias = body.get("globalAlias")
            if any(b["alias"] == alias for b in s["buckets"].values()): return self.out(409, {"code": "BucketAlreadyExists"})
            bid = secrets.token_hex(32); s["buckets"][bid] = {"alias": alias, "perms": {}}; save(s); os.makedirs(os.path.join(OBJ, alias), exist_ok=True)
            return self.out(200, bucket_info(s, bid))
        if op == "GetBucketInfo":
            bid = q.get("id") or next((i for i, b in s["buckets"].items() if b["alias"] == q.get("globalAlias")), None)
            return self.out(200, bucket_info(s, bid)) if bid in s["buckets"] else self.out(404, {"code": "NoSuchBucket"})
        if op == "UpdateBucket" and method == "POST":
            bid = q.get("id")
            if bid not in s["buckets"]: return self.out(404, {"code": "NoSuchBucket"})
            if "websiteAccess" in body: s["buckets"][bid]["web"] = bool(body["websiteAccess"]["enabled"])
            if "quotas" in body: s["buckets"][bid]["quotas"] = body["quotas"]
            save(s); return self.out(200, bucket_info(s, bid))
        if op == "DeleteBucket" and method == "POST":
            bid = q.get("id")
            if bid not in s["buckets"]: return self.out(404, {"code": "NoSuchBucket"})
            if usage(s["buckets"][bid]["alias"])[0]: return self.out(400, {"code": "BucketNotEmpty"})
            del s["buckets"][bid]; save(s); return self.out(200)
        if op in ("AllowBucketKey", "DenyBucketKey") and method == "POST":
            bid, kid, p = body.get("bucketId"), body.get("accessKeyId"), body.get("permissions") or {}
            if bid not in s["buckets"] or kid not in s["keys"]: return self.out(404, {"code": "NotFound"})
            cur = s["buckets"][bid]["perms"].setdefault(kid, {"read": False, "write": False, "owner": False})
            for f in ("read", "write", "owner"):
                if p.get(f): cur[f] = op == "AllowBucketKey"     # true changes a flag; false leaves it as it is
            save(s); return self.out(200, bucket_info(s, bid))
        if op == "CreateKey" and method == "POST":
            kid = "GK" + secrets.token_hex(12); s["keys"][kid] = {"name": body.get("name") or "", "secret": secrets.token_hex(32)}; save(s)
            return self.out(200, key_info(s, kid, True))
        if op == "GetKeyInfo":
            kid = q.get("id")
            return self.out(200, key_info(s, kid, q.get("showSecretKey") == "true")) if kid in s["keys"] else self.out(404, {"code": "NoSuchAccessKey"})
        if op == "DeleteKey" and method == "POST":
            kid = q.get("id")
            if kid not in s["keys"]: return self.out(404, {"code": "NoSuchAccessKey"})
            del s["keys"][kid]
            for b in s["buckets"].values(): b["perms"].pop(kid, None)
            save(s); return self.out(200)
        return self.out(400, {"code": "BadRequest", "message": op})
    def do_GET(self): self.handle_any("GET")
    def do_POST(self): self.handle_any("POST")

HTTPServer(("127.0.0.1", PORT), H).serve_forever()
