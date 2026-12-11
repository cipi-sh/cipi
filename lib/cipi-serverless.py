#!/usr/bin/env python3
"""Cipi — the parts of `cipi serverless` (lib/serverless.sh) better written in Python.

    cidr VPC_CIDRS USED_CIDRS [PREFIX]
        The last free block of size /PREFIX (default 26) inside the VPC's
        CIDRs (comma separated), clear of the subnets already there.
    env-plan DIR < input.json
        From the values of the app's .env (as Laravel reads them) to what
        the function gets: SSM parameters to write (one JSON file each in
        DIR, 0600 — a secret is never an argument of a command, never on
        standard output), parameters to delete, and the function's
        environment. The plan, without a secret, on standard output.
    package SRC OUT.zip [--ext a,b]
        The release as a zip for Lambda: no .git, node_modules, tests,
        .env, cached config or symlinks; files world-readable, as Lambda
        wants them. With --ext, php/conf.d/zz-cipi.ini enables those of
        Bref's extensions. What went in, as JSON.
    cf-config < spec.json
        The CloudFront distribution (with tags) of primary mode.
    eject < spec.json
        A serverless.yml for plain Bref with what Cipi set up.

Standard library only; run with python3 -I.
"""
import hashlib
import ipaddress
import json
import os
import re
import stat
import sys
import urllib.parse
import zipfile

# Lambda sets these itself and refuses them in a function's environment.
RESERVED = {
    "_HANDLER", "_X_AMZN_TRACE_ID", "AWS_DEFAULT_REGION", "AWS_REGION", "AWS_EXECUTION_ENV",
    "AWS_LAMBDA_FUNCTION_NAME", "AWS_LAMBDA_FUNCTION_MEMORY_SIZE", "AWS_LAMBDA_FUNCTION_VERSION",
    "AWS_LAMBDA_INITIALIZATION_TYPE", "AWS_LAMBDA_LOG_GROUP_NAME", "AWS_LAMBDA_LOG_STREAM_NAME",
    "AWS_ACCESS_KEY", "AWS_ACCESS_KEY_ID", "AWS_SECRET_ACCESS_KEY", "AWS_SESSION_TOKEN",
    "AWS_LAMBDA_RUNTIME_API", "LAMBDA_TASK_ROOT", "LAMBDA_RUNTIME_DIR",
}

# Settings of a Laravel .env that are never secrets: written in the
# function's environment as they are, which keeps it under Lambda's 4 KB.
INLINE = {
    "APP_NAME", "APP_ENV", "APP_DEBUG", "APP_TIMEZONE", "APP_LOCALE", "APP_FALLBACK_LOCALE",
    "APP_FAKER_LOCALE", "APP_MAINTENANCE_DRIVER", "APP_MAINTENANCE_STORE", "BCRYPT_ROUNDS",
    "LOG_LEVEL", "LOG_STACK", "LOG_DEPRECATIONS_CHANNEL", "LOG_DAILY_DAYS",
    "DB_CONNECTION", "DB_PORT", "SESSION_DRIVER", "SESSION_LIFETIME", "SESSION_ENCRYPT",
    "SESSION_PATH", "SESSION_DOMAIN", "SESSION_SECURE_COOKIE", "SESSION_SAME_SITE",
    "BROADCAST_CONNECTION", "BROADCAST_DRIVER", "FILESYSTEM_DISK", "QUEUE_CONNECTION",
    "CACHE_STORE", "CACHE_DRIVER", "CACHE_PREFIX", "REDIS_CLIENT", "REDIS_PORT", "REDIS_DB",
    "REDIS_CACHE_DB", "MAIL_MAILER", "MAIL_SCHEME", "MAIL_PORT", "MAIL_ENCRYPTION",
    "MAIL_FROM_ADDRESS", "MAIL_FROM_NAME", "VITE_APP_NAME", "TELESCOPE_ENABLED",
}

KEY_RE = re.compile(r"^[A-Za-z][A-Za-z0-9_]*$")
ENV_LIMIT = 4096


def cmd_cidr(argv):
    vpcs = [ipaddress.ip_network(c) for c in argv[0].split(",") if c]
    used = [ipaddress.ip_network(c) for c in argv[1].split(",") if c]
    prefix = int(argv[2]) if len(argv) > 2 else 26
    for vpc in vpcs:
        if vpc.version != 4 or vpc.prefixlen > prefix:
            continue
        for cand in reversed(list(vpc.subnets(new_prefix=prefix))):
            if not any(cand.overlaps(u) for u in used):
                print(cand)
                return 0
    return 1


def _sha(v):
    return hashlib.sha256(v.encode("utf-8")).hexdigest()


LOCAL = {"127.0.0.1", "localhost", "::1"}
URL_PORTS = {"mysql": 3306, "mariadb": 3306, "pgsql": 5432, "postgres": 5432, "postgresql": 5432,
             "redis": 6379, "rediss": 6379, "tcp": 6379, "tls": 6379}


def localize(values, ip):
    """What reaches this server on 127.0.0.1 reaches it on its private address
    on Lambda: the hosts to change (plain values), the URLs to rewrite (in
    place: they carry passwords, so they stay secrets) and the ports."""
    overrides, ports = {}, set()
    conn = (values.get("DB_CONNECTION") or "").strip()
    db_port = 5432 if conn == "pgsql" else 3306 if conn in ("mysql", "mariadb") else None
    pairs = [("DB_HOST", "DB_PORT", db_port), ("REDIS_HOST", "REDIS_PORT", 6379),
             ("MEMCACHED_HOST", "MEMCACHED_PORT", 11211)]
    if (values.get("MAIL_MAILER") or "smtp").strip() == "smtp":
        pairs.append(("MAIL_HOST", "MAIL_PORT", 25))
    for h, p, default in pairs:
        if default is None or (values.get(h) or "").strip().strip("[]") not in LOCAL:
            continue
        overrides[h] = ip
        port = str(values.get(p) or "").strip()
        ports.add(int(port) if port.isdigit() else default)
    if "DB_HOST" in overrides and (values.get("DB_SOCKET") or "").strip():
        overrides["DB_SOCKET"] = ""
    for k in ("DB_URL", "DATABASE_URL", "REDIS_URL"):
        u = (values.get(k) or "").strip()
        if not u or "://" not in u:
            continue
        try:
            parts = urllib.parse.urlsplit(u)
            host = parts.hostname
            port = parts.port
        except ValueError:
            continue
        if host not in LOCAL:
            continue
        userinfo = parts.netloc.rpartition("@")[0]
        netloc = (userinfo + "@" if userinfo else "") + ip + (":%d" % port if port else "")
        values[k] = urllib.parse.urlunsplit((parts.scheme, netloc, parts.path, parts.query, parts.fragment))
        ports.add(port or URL_PORTS.get(parts.scheme.lower(), 0))
    ports.discard(0)
    return overrides, sorted(ports)


def cmd_env_plan(argv):
    outdir = argv[0]
    spec = json.load(sys.stdin)
    values = dict(spec["values"])      # what Laravel reads from .env
    prefix = spec["prefix"]            # /cipi/<app>/
    previous = spec.get("previous") or {}   # name → sha256 of what was written
    overrides, ports = localize(values, spec["private_ip"]) if spec.get("private_ip") else ({}, [])
    overrides.update(spec.get("overrides") or {})  # plain, win over .env
    fixed = spec.get("fixed") or {}          # plain, Cipi's own
    inline, refs, put, hashes, skipped = {}, {}, [], {}, []
    for k in sorted(values):
        v = values[k]
        if v is None:
            v = ""
        v = str(v)
        if k in RESERVED or k.startswith("AWS_LAMBDA_"):
            skipped.append({"key": k, "why": "set by Lambda itself"})
            continue
        if not KEY_RE.match(k):
            skipped.append({"key": k, "why": "not a name Lambda accepts"})
            continue
        if k in overrides or k in fixed:
            continue
        if v == "" or k in INLINE:
            inline[k] = v
            continue
        name = prefix + k
        h = _sha(v)
        hashes[name] = h
        refs[k] = "bref-ssm:" + name
        if previous.get(name) != h:
            put.append((name, v))
    os.makedirs(outdir, mode=0o700, exist_ok=True)
    files = []
    for i, (name, v) in enumerate(put):
        p = os.path.join(outdir, "p%03d.json" % i)
        fd = os.open(p, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        with os.fdopen(fd, "w") as f:
            json.dump({"Name": name, "Value": v, "Type": "SecureString", "Overwrite": True,
                       "Tier": "Intelligent-Tiering"}, f)
        files.append(p)
    delete = sorted(n for n in previous if n not in hashes)
    variables = dict(inline)
    variables.update(refs)
    variables.update(overrides)
    variables.update(fixed)
    variables["CIPI_ENV_REVISION"] = _sha(json.dumps([sorted(hashes.items()), sorted(inline.items()),
                                                      sorted(overrides.items())]))[:16]
    size = sum(len(k) + len(v) for k, v in variables.items())
    biggest = sorted(((len(k) + len(v), k) for k, v in variables.items()), reverse=True)[:5]
    json.dump({
        "variables": variables,
        "hashes": hashes,
        "put": files,
        "put_names": [n for n, _ in put],
        "delete": delete,
        "skipped": skipped,
        "bytes": size,
        "limit": ENV_LIMIT,
        "fits": size <= ENV_LIMIT,
        "biggest": [k for _, k in biggest],
        "ssm": len(hashes),
        "inline": len(inline),
        "overrides": sorted(overrides),
        "ports": ports,
    }, sys.stdout)
    return 0


SKIP_DIRS = {".git", "node_modules", "tests", ".github", ".idea", ".vscode", ".cipi-lambda"}


def cmd_package(argv):
    src, out = argv[0], argv[1]
    exts, ca = [], None
    rest = argv[2:]
    while rest:
        if rest[0] == "--ext" and len(rest) > 1:
            exts = [e for e in rest[1].split(",") if e]
            rest = rest[2:]
        elif rest[0] == "--ca" and len(rest) > 2:
            ca = (rest[1], rest[2])     # a file of the server, the name it takes in the package
            rest = rest[3:]
        else:
            raise SystemExit("package: unknown option %s" % rest[0])
    src = os.path.realpath(src)
    files = total = 0
    links = []
    tmp = out + ".part"
    with zipfile.ZipFile(tmp, "w", zipfile.ZIP_DEFLATED, compresslevel=6) as z:
        for root, dirs, names in os.walk(src, followlinks=False):
            rel_root = os.path.relpath(root, src)
            keep = []
            for d in sorted(dirs):
                full = os.path.join(root, d)
                rel = os.path.normpath(os.path.join(rel_root, d))
                if os.path.islink(full):
                    links.append(rel)
                    continue
                # tests/ of the app only: what a package ships stays as it is.
                if d in SKIP_DIRS and (d != "tests" or rel == "tests"):
                    continue
                if rel in ("storage", "public/storage"):
                    continue
                keep.append(d)
            dirs[:] = keep
            for n in sorted(names):
                full = os.path.join(root, n)
                rel = os.path.normpath(os.path.join(rel_root, n))
                if os.path.islink(full):
                    links.append(rel)
                    continue
                if rel_root == "." and (n == ".env" or n.startswith(".env.") and n != ".env.example"):
                    continue
                if rel == "bootstrap/cache/config.php":
                    continue
                st = os.lstat(full)
                if not stat.S_ISREG(st.st_mode):
                    continue
                zi = zipfile.ZipInfo(rel, date_time=(1980, 1, 1, 0, 0, 0))
                mode = 0o755 if st.st_mode & 0o111 else 0o644
                zi.external_attr = (stat.S_IFREG | mode) << 16
                zi.compress_type = zipfile.ZIP_DEFLATED
                with open(full, "rb") as f, z.open(zi, "w") as w:
                    while True:
                        b = f.read(1 << 20)
                        if not b:
                            break
                        w.write(b)
                files += 1
                total += st.st_size
        if exts:
            ini = "; Written by Cipi: Bref's extensions this app uses\n" + "".join("extension=%s\n" % e for e in exts)
            zi = zipfile.ZipInfo("php/conf.d/zz-cipi.ini", date_time=(1980, 1, 1, 0, 0, 0))
            zi.external_attr = (stat.S_IFREG | 0o644) << 16
            z.writestr(zi, ini)
            files += 1
            total += len(ini)
        if ca:
            with open(ca[0], "rb") as f:
                pem = f.read()
            zi = zipfile.ZipInfo(ca[1], date_time=(1980, 1, 1, 0, 0, 0))
            zi.external_attr = (stat.S_IFREG | 0o644) << 16
            z.writestr(zi, pem)
            files += 1
            total += len(pem)
    os.replace(tmp, out)
    json.dump({"files": files, "bytes": total, "zip_bytes": os.path.getsize(out),
               "symlinks_skipped": links[:20], "symlinks_count": len(links)}, sys.stdout)
    return 0


# Managed CloudFront policies.
CACHING_DISABLED = "4135ea2d-6df8-44a3-9df3-4b5a84be39ad"
CACHING_OPTIMIZED = "658327ea-f89d-4fab-a63d-7e88639e58f6"
ALL_VIEWER_EXCEPT_HOST = "b689b0a8-53d0-40ab-baf2-68738e2966ac"
ALL_VIEWER = "216adef6-5c7f-47e4-b989-5492eafa07d3"

ALL_METHODS = {"Quantity": 7, "Items": ["GET", "HEAD", "OPTIONS", "PUT", "PATCH", "POST", "DELETE"],
               "CachedMethods": {"Quantity": 2, "Items": ["GET", "HEAD"]}}
READ_METHODS = {"Quantity": 2, "Items": ["GET", "HEAD"],
                "CachedMethods": {"Quantity": 2, "Items": ["GET", "HEAD"]}}


def _custom_origin(oid, domain, protocol, read_timeout):
    return {
        "Id": oid, "DomainName": domain, "OriginPath": "",
        "CustomHeaders": {"Quantity": 0},
        "CustomOriginConfig": {
            "HTTPPort": 80, "HTTPSPort": 443, "OriginProtocolPolicy": protocol,
            "OriginSslProtocols": {"Quantity": 1, "Items": ["TLSv1.2"]},
            "OriginReadTimeout": read_timeout, "OriginKeepaliveTimeout": 5,
        },
        "ConnectionAttempts": 3, "ConnectionTimeout": 10,
        "OriginShield": {"Enabled": False},
        "OriginAccessControlId": "",
    }


def _behavior(pattern, origin, methods, cache, request=None, viewer="redirect-to-https", functions=None):
    b = {
        "TargetOriginId": origin,
        "ViewerProtocolPolicy": viewer,
        "AllowedMethods": methods,
        "Compress": True,
        "CachePolicyId": cache,
        "SmoothStreaming": False,
        "FieldLevelEncryptionId": "",
        "TrustedSigners": {"Enabled": False, "Quantity": 0},
        "TrustedKeyGroups": {"Enabled": False, "Quantity": 0},
        "LambdaFunctionAssociations": {"Quantity": 0},
        "FunctionAssociations": {"Quantity": len(functions or []), "Items": functions or []},
    }
    if request:
        b["OriginRequestPolicyId"] = request
    if pattern is not None:
        b["PathPattern"] = pattern
    return b


def cf_config(spec):
    """spec: app, instance, caller, aliases[], cert_arn, api_domain, bucket_domain,
    oac_id, origin_path, ec2_domain, function_arn, assets[{path, dir}], routes_vps[], timeout."""
    origins = [
        _custom_origin("lambda", spec["api_domain"], "https-only", 30),
        _custom_origin("ec2", spec["ec2_domain"], "https-only", 60),
        _custom_origin("ec2-http", spec["ec2_domain"], "http-only", 30),
    ]
    behaviors = [_behavior("/.well-known/acme-challenge/*", "ec2-http", READ_METHODS, CACHING_DISABLED,
                           ALL_VIEWER, viewer="allow-all")]
    for p in spec.get("routes_vps") or []:
        behaviors.append(_behavior(p.rstrip("/") + "/*", "ec2", ALL_METHODS, CACHING_DISABLED, ALL_VIEWER))
    if spec.get("assets"):
        origins.append({
            "Id": "assets", "DomainName": spec["bucket_domain"], "OriginPath": spec["origin_path"],
            "CustomHeaders": {"Quantity": 0},
            "S3OriginConfig": {"OriginAccessIdentity": ""},
            "ConnectionAttempts": 3, "ConnectionTimeout": 10,
            "OriginShield": {"Enabled": False},
            "OriginAccessControlId": spec["oac_id"],
        })
        for a in spec["assets"]:
            pattern = "/" + a["path"] + ("/*" if a.get("dir") else "")
            behaviors.append(_behavior(pattern, "assets", READ_METHODS, CACHING_OPTIMIZED))
    default = _behavior(None, "lambda", ALL_METHODS, CACHING_DISABLED, ALL_VIEWER_EXCEPT_HOST,
                        functions=[{"FunctionARN": spec["function_arn"], "EventType": "viewer-request"}])
    aliases = spec.get("aliases") or []
    cfg = {
        "CallerReference": spec["caller"],
        "Aliases": {"Quantity": len(aliases), "Items": aliases},
        "DefaultRootObject": "",
        "Origins": {"Quantity": len(origins), "Items": origins},
        "OriginGroups": {"Quantity": 0},
        "DefaultCacheBehavior": default,
        "CacheBehaviors": {"Quantity": len(behaviors), "Items": behaviors},
        "CustomErrorResponses": {"Quantity": 0},
        "Comment": ("Cipi: %s on %s" % (spec["app"], spec["instance"]))[:128],
        "Logging": {"Enabled": False, "IncludeCookies": False, "Bucket": "", "Prefix": ""},
        "PriceClass": spec.get("price_class") or "PriceClass_All",
        "Enabled": True,
        "ViewerCertificate": {
            "ACMCertificateArn": spec["cert_arn"],
            "SSLSupportMethod": "sni-only",
            "MinimumProtocolVersion": "TLSv1.2_2021",
            "CloudFrontDefaultCertificate": False,
        },
        "Restrictions": {"GeoRestriction": {"RestrictionType": "none", "Quantity": 0}},
        "WebACLId": "",
        "HttpVersion": "http2and3",
        "IsIPV6Enabled": True,
    }
    return {"DistributionConfig": cfg,
            "Tags": {"Items": [{"Key": "cipi:server", "Value": spec["instance"]},
                               {"Key": "cipi:app", "Value": spec["app"]}]}}


def cmd_cf_config(argv):
    json.dump(cf_config(json.load(sys.stdin)), sys.stdout)
    return 0


def _yq(v):
    """A YAML scalar, quoted when it has to be."""
    s = str(v)
    if s == "" or re.search(r"[:#{}\[\],&*?|<>=!%@`'\"\s]", s) or s.lower() in ("yes", "no", "true", "false", "null", "on", "off"):
        return json.dumps(s)
    return s


def cmd_eject(argv):
    s = json.load(sys.stdin)
    L = []
    w = L.append
    w("# serverless.yml for %s — written by `sudo cipi serverless eject %s`." % (s["app"], s["app"]))
    w("# What Cipi set up, for plain Bref: https://bref.sh/docs/deploy")
    w("#   npm install -g osls   (or Serverless Framework v3)")
    w("#   serverless deploy")
    w("# Cipi keeps managing the resources it created until `sudo cipi serverless disable %s`;" % s["app"])
    w("# a stack deployed from this file creates its own functions, named after the service.")
    w("")
    w("service: %s" % _yq(s["service"]))
    w("")
    w("provider:")
    w("  name: aws")
    w("  region: %s" % s["region"])
    w("  architecture: %s" % ("arm64" if s["arch"] == "arm64" else "x86_64"))
    w("  logRetentionInDays: 14")
    w("  environment:")
    for k in sorted(s["env"]):
        w("    %s: %s" % (k, _yq(s["env"][k])))
    w("  vpc:")
    w("    securityGroupIds:")
    w("      - %s" % s["security_group"])
    w("    subnetIds:")
    w("      - %s" % s["subnet"])
    w("  iam:")
    w("    role:")
    w("      statements:")
    for st in s["statements"]:
        w("        - Effect: Allow")
        w("          Action:")
        for a in st["Action"] if isinstance(st["Action"], list) else [st["Action"]]:
            w("            - %s" % _yq(a))
        res = st["Resource"] if isinstance(st["Resource"], list) else [st["Resource"]]
        w("          Resource:")
        for r in res:
            w("            - %s" % _yq(r))
    w("")
    w("plugins:")
    w("  - ./vendor/bref/bref")
    w("")
    w("functions:")
    w("  web:")
    w("    handler: public/index.php")
    w("    runtime: php-%s-fpm" % s["php"].replace(".", ""))
    w("    memorySize: %d" % s["memory"])
    w("    timeout: %d" % s["timeout"])
    if s.get("concurrency"):
        w("    reservedConcurrency: %d" % s["concurrency"])
    if s["mode"] == "primary":
        w("    events:")
        w("      - httpApi: '*'")
    else:
        w("    # offload: nginx on the server sends these prefixes here: %s" % ", ".join(s.get("routes") or []))
        w("    url:")
        w("      authorizer: aws_iam")
    w("  artisan:")
    w("    handler: artisan")
    w("    runtime: php-%s-console" % s["php"].replace(".", ""))
    w("    timeout: 720")
    w("")
    w("package:")
    w("  patterns:")
    for p in ("!.git/**", "!node_modules/**", "!tests/**", "!storage/**", "!.env", "!bootstrap/cache/config.php"):
        w("    - '%s'" % p)
    sys.stdout.write("\n".join(L) + "\n")
    return 0


def main():
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    cmd, rest = sys.argv[1], sys.argv[2:]
    fn = {"cidr": cmd_cidr, "env-plan": cmd_env_plan, "package": cmd_package,
          "cf-config": cmd_cf_config, "eject": cmd_eject}.get(cmd)
    if not fn:
        sys.exit("unknown command: " + cmd)
    sys.exit(fn(rest))


if __name__ == "__main__":
    main()
