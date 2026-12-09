#!/usr/bin/env python3
"""A stand-in for the AWS CLI, for tests/verify-aws-flow.sh.

Answers the IAM, SES (sesv2), S3 (s3api, s3) and STS calls lib/aws.sh makes,
keeping its state in $FAKE_AWS_STATE/state.json and every call, one JSON line
each, in $FAKE_AWS_STATE/calls.log. Errors go to stderr with exit 254, as the
real CLI does.
"""
import json
import os
import random
import string
import sys

STATE_DIR = os.environ["FAKE_AWS_STATE"]
STATE = os.path.join(STATE_DIR, "state.json")


def load():
    try:
        with open(STATE) as f:
            return json.load(f)
    except FileNotFoundError:
        return {"users": {}, "identities": {}, "buckets": {}}


def save(s):
    with open(STATE, "w") as f:
        json.dump(s, f)


def fail(code, msg):
    sys.stderr.write("An error occurred (%s) when calling the operation: %s\n" % (code, msg))
    sys.exit(254)


def out(obj):
    print(json.dumps(obj))
    sys.exit(0)


args = sys.argv[1:]
rest = []
i = 0
while i < len(args):
    if args[i] in ("--region", "--output"):
        i += 2
        continue
    rest.append(args[i])
    i += 1
with open(os.path.join(STATE_DIR, "calls.log"), "a") as f:
    f.write(json.dumps(rest) + "\n")
svc, op, opts = rest[0], rest[1], rest[2:]


def opt(name, default=None):
    if name in opts:
        return opts[opts.index(name) + 1]
    return default


def opts_after(name):
    if name not in opts:
        return []
    vals = []
    for v in opts[opts.index(name) + 1:]:
        if v.startswith("--"):
            break
        vals.append(v)
    return vals


s = load()

if svc == "sts" and op == "get-caller-identity":
    out({"Account": "123456789012", "Arn": "arn:aws:sts::123456789012:assumed-role/cipi-server/i-0abc"})

if svc == "iam":
    u = opt("--user-name")
    if op == "get-policy":
        out({"Policy": {"PolicyName": "cipi-app-boundary"}})
    if op == "get-user":
        if u not in s["users"]:
            fail("NoSuchEntity", "The user with name %s cannot be found." % u)
        out({"User": {"UserName": u}})
    if op == "create-user":
        if u in s["users"]:
            fail("EntityAlreadyExists", u)
        s["users"][u] = {"path": opt("--path"), "boundary": opt("--permissions-boundary"),
                         "tags": opts_after("--tags"), "policies": {}, "keys": []}
        save(s)
        out({"User": {"UserName": u}})
    if u not in s["users"]:
        fail("NoSuchEntity", "The user with name %s cannot be found." % u)
    usr = s["users"][u]
    if op == "put-user-policy":
        usr["policies"][opt("--policy-name")] = json.loads(opt("--policy-document"))
        save(s)
        sys.exit(0)
    if op == "delete-user-policy":
        usr["policies"].pop(opt("--policy-name"), None)
        save(s)
        sys.exit(0)
    if op == "list-access-keys":
        out({"AccessKeyMetadata": [{"AccessKeyId": k} for k in usr["keys"]]})
    if op == "create-access-key":
        if len(usr["keys"]) >= 2:
            fail("LimitExceeded", "Cannot exceed quota for AccessKeysPerUser: 2")
        kid = "AKIA" + "".join(random.choice(string.ascii_uppercase + string.digits) for _ in range(16))
        sec = "".join(random.choice(string.ascii_letters + string.digits + "/+") for _ in range(40))
        usr["keys"].append(kid)
        save(s)
        out({"AccessKey": {"UserName": u, "AccessKeyId": kid, "SecretAccessKey": sec}})
    if op == "delete-access-key":
        k = opt("--access-key-id")
        if k not in usr["keys"]:
            fail("NoSuchEntity", k)
        usr["keys"].remove(k)
        save(s)
        sys.exit(0)
    if op == "delete-user":
        if usr["keys"] or usr["policies"]:
            fail("DeleteConflict", "Cannot delete entity, must delete keys and policies first.")
        del s["users"][u]
        save(s)
        sys.exit(0)

if svc == "sesv2":
    d = opt("--email-identity")
    if op == "get-account":
        out({"ProductionAccessEnabled": False, "SendQuota": {"Max24HourSend": 200.0}})
    if op == "create-email-identity":
        if d in s["identities"]:
            fail("AlreadyExistsException", d)
        s["identities"][d] = {"tags": opts_after("--tags")}
        save(s)
    if op in ("create-email-identity", "get-email-identity"):
        if d not in s["identities"]:
            fail("NotFoundException", "Email identity %s does not exist." % d)
        out({"IdentityType": "DOMAIN", "VerifiedForSendingStatus": False,
             "DkimAttributes": {"Status": "PENDING", "Tokens": ["tok1abc", "tok2def", "tok3ghi"]}})
    if op == "delete-email-identity":
        s["identities"].pop(d, None)
        save(s)
        sys.exit(0)

if svc == "s3api":
    b = opt("--bucket")
    if op == "create-bucket":
        if b in s["buckets"]:
            fail("BucketAlreadyOwnedByYou", b)
        s["buckets"][b] = {"objects": 0, "config": {}}
        save(s)
        out({"Location": "/" + b})
    if b not in s["buckets"]:
        fail("NoSuchBucket", b)
    bk = s["buckets"][b]
    if op == "head-bucket":
        out({})
    if op == "list-object-versions":
        out({"Versions": [{"Key": "x"}] * bk["objects"]})
    if op == "delete-bucket":
        if bk["objects"]:
            fail("BucketNotEmpty", b)
        del s["buckets"][b]
        save(s)
        sys.exit(0)
    if op.startswith("put-"):
        bk["config"][op] = opts
        save(s)
        sys.exit(0)

if svc == "s3" and op == "sync":
    sys.exit(0)

fail("FakeUnsupported", " ".join(rest))
