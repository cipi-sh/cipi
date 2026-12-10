#!/usr/bin/env python3
"""A stand-in for the AWS CLI, for tests/verify-aws-flow.sh and
tests/verify-serverless-flow.sh.

Answers the IAM, SES (sesv2), S3 (s3api, s3) and STS calls lib/aws.sh makes,
and the EC2, Lambda, SSM, CloudWatch Logs, API Gateway, ACM and CloudFront
calls lib/serverless.sh makes, keeping its state in $FAKE_AWS_STATE/state.json
and every call, one JSON line each, in $FAKE_AWS_STATE/calls.log. Errors go to
stderr with exit 254, as the real CLI does.

$FAKE_AWS_STATE/lambda-mode: ok (default) | 500 | error — how the functions answer.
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


def ensure(s):
    for k in ("roles", "functions", "params", "groups", "sgs", "subnets", "rtbs", "ngws", "eips",
              "apis", "certs", "cf_functions", "oacs", "dists", "policies_read"):
        s.setdefault(k, {})
    s.setdefault("instance", {"id": "i-0abc", "sgs": ["sg-base"], "srcdst": True})
    s.setdefault("seq", 0)
    return s


def nid(s, prefix):
    s["seq"] += 1
    return "%s-%08x" % (prefix, s["seq"])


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
    if args[i] in ("--region", "--output", "--cli-read-timeout"):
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


s = ensure(load())


def fileval(v):
    if v and v.startswith("file://"):
        with open(v[7:]) as f:
            return f.read()
    return v


def jopt(name, default=None):
    v = opt(name)
    if v is None:
        return default
    return json.loads(fileval(v))

if svc == "sts" and op == "get-caller-identity":
    out({"Account": "123456789012", "Arn": "arn:aws:sts::123456789012:assumed-role/cipi-server/i-0abc"})

ROLE_OPS = {"create-role", "get-role", "put-role-policy", "delete-role-policy", "delete-role", "get-policy-version"}
if svc == "iam" and op not in ROLE_OPS:
    u = opt("--user-name")
    if op == "get-policy":
        out({"Policy": {"PolicyName": "cipi-app-boundary", "DefaultVersionId": "v3"}})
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

# ── Lambda (cipi serverless) ──────────────────────────────────

import base64

if svc == "ec2":
    inst = s["instance"]
    if op == "describe-instances":
        out({"Reservations": [{"Instances": [{
            "InstanceId": inst["id"], "VpcId": "vpc-1", "SubnetId": "subnet-pub", "Architecture": "x86_64",
            "Placement": {"AvailabilityZone": "eu-south-1a"}, "PrivateIpAddress": "172.31.5.10",
            "PublicIpAddress": "203.0.113.10", "PublicDnsName": "ec2-203-0-113-10.eu-south-1.compute.amazonaws.com",
            "SourceDestCheck": inst["srcdst"],
            "SecurityGroups": [{"GroupId": g} for g in inst["sgs"]],
            "NetworkInterfaces": [{"NetworkInterfaceId": "eni-main", "Attachment": {"DeviceIndex": 0}}]}]}]})
    if op == "describe-vpcs":
        out({"Vpcs": [{"VpcId": "vpc-1", "CidrBlockAssociationSet": [{"CidrBlock": "172.31.0.0/16", "CidrBlockState": {"State": "associated"}}]}]})
    if op == "describe-subnets":
        out({"Subnets": [{"CidrBlock": "172.31.0.0/20"}, {"CidrBlock": "172.31.16.0/20"}] + [{"CidrBlock": v["cidr"]} for v in s["subnets"].values()]})
    if op == "describe-security-groups":
        name = [f.split("Values=")[1] for f in opts_after("--filters") if f.startswith("Name=group-name")]
        hit = [k for k, v in s["sgs"].items() if name and v["name"] == name[0]]
        out({"SecurityGroups": [{"GroupId": hit[0]}] if hit else []})
    if op == "create-security-group":
        g = nid(s, "sg")
        s["sgs"][g] = {"name": opt("--group-name"), "ingress": [], "tags": jopt("--tag-specifications")}
        save(s)
        out({"GroupId": g})
    if op == "authorize-security-group-ingress":
        g = s["sgs"][opt("--group-id")]
        perm = jopt("--ip-permissions")
        if perm in g["ingress"]:
            fail("InvalidPermission.Duplicate", "the specified rule already exists")
        g["ingress"].append(perm)
        save(s)
        out({"Return": True})
    if op == "modify-instance-attribute":
        if "--groups" in opts:
            inst["sgs"] = opts_after("--groups")
        if "--no-source-dest-check" in opts:
            inst["srcdst"] = False
        if "--source-dest-check" in opts:
            inst["srcdst"] = True
        save(s)
        sys.exit(0)
    if op == "create-subnet":
        sid = nid(s, "subnet")
        s["subnets"][sid] = {"cidr": opt("--cidr-block"), "az": opt("--availability-zone")}
        save(s)
        out({"Subnet": {"SubnetId": sid}})
    if op == "create-route-table":
        r = nid(s, "rtb")
        s["rtbs"][r] = {"routes": {}, "assoc": []}
        save(s)
        out({"RouteTable": {"RouteTableId": r}})
    if op == "associate-route-table":
        a = nid(s, "rtbassoc")
        s["rtbs"][opt("--route-table-id")]["assoc"].append({"id": a, "subnet": opt("--subnet-id")})
        save(s)
        out({"AssociationId": a})
    if op in ("create-route", "replace-route"):
        rt = s["rtbs"][opt("--route-table-id")]
        dst = opt("--destination-cidr-block")
        if op == "create-route" and dst in rt["routes"]:
            fail("RouteAlreadyExists", "The route identified by %s already exists." % dst)
        rt["routes"][dst] = opt("--network-interface-id") or opt("--nat-gateway-id")
        save(s)
        out({"Return": True})
    if op == "allocate-address":
        a = nid(s, "eipalloc")
        s["eips"][a] = {}
        save(s)
        out({"AllocationId": a})
    if op == "create-nat-gateway":
        n = nid(s, "nat")
        s["ngws"][n] = {"subnet": opt("--subnet-id")}
        save(s)
        out({"NatGateway": {"NatGatewayId": n}})
    if op == "wait":
        sys.exit(0)
    if op == "delete-nat-gateway":
        s["ngws"].pop(opt("--nat-gateway-id"), None)
        save(s)
        sys.exit(0)
    if op == "release-address":
        s["eips"].pop(opt("--allocation-id"), None)
        save(s)
        sys.exit(0)
    if op == "describe-network-interfaces":
        out({"NetworkInterfaces": [{"NetworkInterfaceId": "eni-l"}] * int(s.get("lambda_enis", 0))})
    if op == "disassociate-route-table":
        for rt in s["rtbs"].values():
            rt["assoc"] = [a for a in rt["assoc"] if a["id"] != opt("--association-id")]
        save(s)
        sys.exit(0)
    if op == "delete-route-table":
        s["rtbs"].pop(opt("--route-table-id"), None)
        save(s)
        sys.exit(0)
    if op == "delete-subnet":
        s["subnets"].pop(opt("--subnet-id"), None)
        save(s)
        sys.exit(0)
    if op == "delete-security-group":
        s["sgs"].pop(opt("--group-id"), None)
        save(s)
        sys.exit(0)

if svc == "iam":
    r = opt("--role-name")
    if op == "get-policy-version":
        out({"PolicyVersion": {"Document": s.get("boundary_doc") or {"Statement": []}}})
    if op == "create-role":
        if r in s["roles"]:
            fail("EntityAlreadyExists", r)
        tags = [dict(x.split("=", 1) for x in t.split(",")) for t in opts_after("--tags")]
        s["roles"][r] = {"boundary": opt("--permissions-boundary"), "path": opt("--path"), "policies": {},
                         "trust": json.loads(opt("--assume-role-policy-document")), "tags": tags}
        save(s)
        out({"Role": {"RoleName": r, "Arn": "arn:aws:iam::123456789012:role/cipi/" + r,
                      "Tags": [{"Key": t["Key"], "Value": t["Value"]} for t in tags]}})
    if op == "get-role":
        if r not in s["roles"]:
            fail("NoSuchEntity", "The role with name %s cannot be found." % r)
        out({"Role": {"RoleName": r, "Arn": "arn:aws:iam::123456789012:role/cipi/" + r,
                      "Tags": [{"Key": t["Key"], "Value": t["Value"]} for t in s["roles"][r]["tags"]]}})
    if op == "put-role-policy":
        s["roles"][r]["policies"][opt("--policy-name")] = json.loads(opt("--policy-document"))
        save(s)
        sys.exit(0)
    if op == "delete-role-policy":
        s["roles"][r]["policies"].pop(opt("--policy-name"), None)
        save(s)
        sys.exit(0)
    if op == "delete-role":
        if s["roles"].get(r, {}).get("policies"):
            fail("DeleteConflict", "Cannot delete entity, must delete policies first.")
        s["roles"].pop(r, None)
        save(s)
        sys.exit(0)

ARN = "arn:aws:lambda:eu-south-1:123456789012:function:"


def fn_conf(name, f):
    return {"FunctionName": name, "FunctionArn": ARN + name, "RevisionId": "rev-%d" % f["rev"],
            "State": "Active", "LastUpdateStatus": "Successful", "Environment": {"Variables": f["env"]},
            "MemorySize": f["memory"], "Timeout": f["timeout"], "Layers": [{"Arn": f["layer"]}],
            "Handler": f["handler"], "Role": f["role"]}


if svc == "lambda":
    name = opt("--function-name")
    f = s["functions"].get(name)
    if op == "create-function":
        if f:
            fail("ResourceConflictException", "Function already exist: " + name)
        if opt("--role", "").split("/")[-1] not in s["roles"]:
            fail("InvalidParameterValueException", "The role defined for the function cannot be assumed by Lambda.")
        code = jopt("--code")
        s["functions"][name] = {"rev": 1, "code": code["S3Key"], "env": jopt("--environment")["Variables"],
                                "memory": int(opt("--memory-size")), "timeout": int(opt("--timeout")),
                                "layer": opt("--layers"), "handler": opt("--handler"), "role": opt("--role"),
                                "vpc": jopt("--vpc-config"), "tags": jopt("--tags"), "arch": opt("--architectures"),
                                "runtime": opt("--runtime"), "versions": {}, "next": 1, "alias": None,
                                "concurrency": None, "permissions": []}
        save(s)
        out(fn_conf(name, s["functions"][name]))
    if op == "wait":
        sys.exit(0)
    if not f:
        fail("ResourceNotFoundException", "Function not found: " + ARN + (name or "?"))
    if op == "get-function":
        out({"Configuration": fn_conf(name, f), "Tags": f["tags"]})
    if op == "get-function-configuration":
        out(fn_conf(name, f))
    if op == "update-function-code":
        f["code"] = opt("--s3-key")
        f["rev"] += 1
        save(s)
        out(fn_conf(name, f))
    if op == "update-function-configuration":
        f["env"] = jopt("--environment")["Variables"]
        f["memory"] = int(opt("--memory-size"))
        f["timeout"] = int(opt("--timeout"))
        f["layer"] = opt("--layers")
        f["role"] = opt("--role")
        f["rev"] += 1
        save(s)
        out(fn_conf(name, f))
    if op == "publish-version":
        if opt("--revision-id") != "rev-%d" % f["rev"]:
            fail("PreconditionFailedException", "The Revision Id provided does not match the latest Revision Id.")
        v = str(f["next"])
        f["next"] += 1
        f["versions"][v] = {"code": f["code"], "env": f["env"]}
        save(s)
        out({"Version": v})
    if op == "list-versions-by-function":
        out({"Versions": [{"Version": "$LATEST"}] + [{"Version": v} for v in f["versions"]]})
    if op == "get-alias":
        if not f["alias"]:
            fail("ResourceNotFoundException", "Alias not found")
        out({"Name": "live", "FunctionVersion": f["alias"]})
    if op in ("create-alias", "update-alias"):
        v = opt("--function-version")
        if v not in f["versions"]:
            fail("ResourceNotFoundException", "Version %s not found" % v)
        if op == "create-alias" and f["alias"]:
            fail("ResourceConflictException", "Alias already exists")
        f["alias"] = v
        save(s)
        out({"Name": "live", "FunctionVersion": v})
    if op == "put-function-concurrency":
        if s.get("low_quota"):
            fail("InvalidParameterValueException", "Specified ReservedConcurrentExecutions for function decreases account's UnreservedConcurrentExecution below its minimum value of [10].")
        f["concurrency"] = int(opt("--reserved-concurrent-executions"))
        save(s)
        out({"ReservedConcurrentExecutions": f["concurrency"]})
    if op == "delete-function-concurrency":
        f["concurrency"] = None
        save(s)
        sys.exit(0)
    if op == "add-permission":
        sid = opt("--statement-id")
        if sid in [p["sid"] for p in f["permissions"]]:
            fail("ResourceConflictException", "The statement id provided already exists.")
        f["permissions"].append({"sid": sid, "principal": opt("--principal"), "qualifier": opt("--qualifier"),
                                 "source": opt("--source-arn")})
        save(s)
        out({"Statement": "{}"})
    if op == "remove-permission":
        f["permissions"] = [p for p in f["permissions"] if p["sid"] != opt("--statement-id")]
        save(s)
        sys.exit(0)
    if op == "delete-function":
        q = opt("--qualifier")
        if q:
            if q == f["alias"]:
                fail("ResourceConflictException", "version is used by an alias")
            f["versions"].pop(q, None)
        else:
            del s["functions"][name]
        save(s)
        sys.exit(0)
    if op == "invoke":
        q = opt("--qualifier") or "$LATEST"
        payload = open(opt("--payload")[len("fileb://"):], "rb").read()
        outfile = opts[-1]
        mode = "ok"
        try:
            mode = open(os.path.join(STATE_DIR, "lambda-mode")).read().strip()
        except FileNotFoundError:
            pass
        with open(os.path.join(STATE_DIR, "invokes.log"), "a") as lg:
            lg.write(json.dumps({"function": name, "qualifier": q, "payload": payload.decode("utf-8")}) + "\n")
        env = f["env"] if q == "$LATEST" else f["versions"].get(f["alias"] if q == "live" else q, {}).get("env", {})
        ev = json.loads(payload)
        if isinstance(ev, str):
            res = {"exitCode": 0, "output": "artisan " + ev + "\n"}
        elif mode == "error":
            with open(outfile, "w") as o:
                json.dump({"errorMessage": "Fatal error", "errorType": "Runtime.ExitError"}, o)
            out({"StatusCode": 200, "FunctionError": "Unhandled", "ExecutedVersion": q})
        else:
            code = 500 if mode == "500" else 200
            body = json.dumps({"path": ev["rawPath"], "host": ev["headers"].get("host"),
                               "runtime": env.get("BREF_RUNTIME"), "db": env.get("DB_HOST")})
            res = {"statusCode": code, "headers": {"Content-Type": "application/json"}, "cookies": [],
                   "isBase64Encoded": True, "body": base64.b64encode(body.encode()).decode()}
        with open(outfile, "w") as o:
            json.dump(res, o)
        out({"StatusCode": 200, "ExecutedVersion": q if q != "live" else f["alias"]})

if svc == "logs":
    g = opt("--log-group-name")
    if op == "create-log-group":
        if g in s["groups"]:
            fail("ResourceAlreadyExistsException", "The specified log group already exists")
        s["groups"][g] = {"retention": None, "tags": jopt("--tags")}
        save(s)
        sys.exit(0)
    if op == "put-retention-policy":
        s["groups"][g]["retention"] = int(opt("--retention-in-days"))
        save(s)
        sys.exit(0)
    if op == "delete-log-group":
        s["groups"].pop(g, None)
        save(s)
        sys.exit(0)
    if op == "tail":
        print("2026-12-10T10:00:00 START RequestId: x")
        sys.exit(0)

if svc == "ssm":
    if op == "put-parameter":
        p = jopt("--cli-input-json")
        if p["Type"] != "SecureString" or not p.get("Overwrite"):
            fail("ValidationException", "fake: expected a SecureString with Overwrite")
        s["params"][p["Name"]] = p["Value"]
        save(s)
        out({"Version": 1, "Tier": "Standard"})
    if op == "delete-parameters":
        for n in opts_after("--names"):
            s["params"].pop(n, None)
        save(s)
        out({"DeletedParameters": opts_after("--names")})
    if op == "get-parameters-by-path":
        pref = opt("--path")
        out({"Parameters": [{"Name": n} for n in s["params"] if n.startswith(pref)]})

if svc == "s3":
    if op == "cp":
        src, dst = opts[0], opts[1]
        b = dst[5:].split("/", 1)[0]
        if b not in s["buckets"]:
            fail("NoSuchBucket", b)
        s["buckets"][b].setdefault("keys", []).append(dst[5 + len(b) + 1:])
        save(s)
        sys.exit(0)
    if op == "rm":
        sys.exit(0)
    if op == "rb":
        b = opts[0][5:].rstrip("/")
        s["buckets"].pop(b, None)
        save(s)
        sys.exit(0)

if svc == "apigatewayv2":
    if op == "create-api":
        a = "api%04d" % (s["seq"] + 1)
        nid(s, "x")
        s["apis"][a] = {"name": opt("--name"), "integrations": {}, "routes": [], "stages": []}
        save(s)
        out({"ApiId": a, "ApiEndpoint": "https://%s.execute-api.eu-south-1.amazonaws.com" % a})
    api = s["apis"].get(opt("--api-id"))
    if not api:
        fail("NotFoundException", "Invalid API identifier specified")
    if op == "create-integration":
        i = nid(s, "integ")
        api["integrations"][i] = {"uri": opt("--integration-uri"), "format": opt("--payload-format-version")}
        save(s)
        out({"IntegrationId": i})
    if op == "create-route":
        api["routes"].append({"key": opt("--route-key"), "target": opt("--target")})
        save(s)
        out({"RouteId": "r1"})
    if op == "create-stage":
        api["stages"].append(opt("--stage-name"))
        save(s)
        out({"StageName": opt("--stage-name")})
    if op == "delete-api":
        del s["apis"][opt("--api-id")]
        save(s)
        sys.exit(0)

if svc == "acm":
    if op == "request-certificate":
        arn = "arn:aws:acm:us-east-1:123456789012:certificate/" + nid(s, "c")
        s["certs"][arn] = {"domain": opt("--domain-name"), "sans": opts_after("--subject-alternative-names"),
                           "status": "PENDING_VALIDATION"}
        save(s)
        out({"CertificateArn": arn})
    c = s["certs"].get(opt("--certificate-arn"))
    if not c:
        fail("ResourceNotFoundException", "certificate not found")
    if op == "describe-certificate":
        names = [c["domain"]] + c["sans"]
        out({"Certificate": {"Status": c["status"], "DomainValidationOptions": [
            {"DomainName": n, "ResourceRecord": {"Name": "_x." + n + ".", "Type": "CNAME", "Value": "_y.acm-validations.aws."}} for n in names]}})
    if op == "delete-certificate":
        if any(d["cert"] == opt("--certificate-arn") for d in s["dists"].values()):
            fail("ResourceInUseException", "in use")
        del s["certs"][opt("--certificate-arn")]
        save(s)
        sys.exit(0)

if svc == "cloudfront":
    if op == "create-function":
        n = opt("--name")
        s["cf_functions"][n] = {"stage": "DEVELOPMENT", "code": open(opt("--function-code")[8:]).read()}
        save(s)
        out({"ETag": "E1", "FunctionSummary": {"Name": n}})
    if op == "publish-function":
        n = opt("--name")
        s["cf_functions"][n]["stage"] = "LIVE"
        save(s)
        out({"FunctionSummary": {"FunctionMetadata": {"FunctionARN": "arn:aws:cloudfront::123456789012:function/" + n}}})
    if op == "describe-function":
        if opt("--name") not in s["cf_functions"]:
            fail("NoSuchFunctionExists", "no")
        out({"ETag": "E2"})
    if op == "delete-function":
        s["cf_functions"].pop(opt("--name"), None)
        save(s)
        sys.exit(0)
    if op == "create-origin-access-control":
        o = nid(s, "oac")
        s["oacs"][o] = jopt("--origin-access-control-config")
        save(s)
        out({"OriginAccessControl": {"Id": o}})
    if op == "get-origin-access-control":
        out({"ETag": "E3"})
    if op == "delete-origin-access-control":
        s["oacs"].pop(opt("--id"), None)
        save(s)
        sys.exit(0)
    if op == "create-distribution-with-tags":
        cfg = jopt("--distribution-config-with-tags")
        d = "E%010d" % (s["seq"] + 1)
        nid(s, "x")
        s["dists"][d] = {"config": cfg["DistributionConfig"], "tags": cfg["Tags"], "status": "InProgress",
                         "cert": cfg["DistributionConfig"]["ViewerCertificate"]["ACMCertificateArn"]}
        save(s)
        out({"Distribution": {"Id": d, "DomainName": "d%s.cloudfront.net" % d.lower(), "ARN": "arn:aws:cloudfront::123456789012:distribution/" + d}, "ETag": "E4"})
    d = s["dists"].get(opt("--id") or opt("--distribution-id"))
    if not d:
        fail("NoSuchDistribution", "no")
    if op == "get-distribution":
        out({"Distribution": {"Status": d["status"]}, "ETag": "E5"})
    if op == "get-distribution-config":
        out({"DistributionConfig": d["config"], "ETag": "E6"})
    if op == "update-distribution":
        d["config"] = jopt("--distribution-config")
        save(s)
        out({"ETag": "E7"})
    if op == "wait":
        d["status"] = "Deployed"
        save(s)
        sys.exit(0)
    if op == "delete-distribution":
        if d["config"]["Enabled"]:
            fail("DistributionNotDisabled", "disable it first")
        del s["dists"][opt("--id")]
        save(s)
        sys.exit(0)
    if op == "create-invalidation":
        d.setdefault("invalidations", []).append(opts_after("--paths"))
        save(s)
        out({"Invalidation": {"Id": "I1"}})

fail("FakeUnsupported", " ".join(rest))
