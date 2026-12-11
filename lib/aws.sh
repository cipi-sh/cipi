#!/bin/bash
#############################################
# Cipi — AWS: SES (mail) and S3 (storage) for an app
#   (RDS, ElastiCache and SQS: lib/aws-data.sh)
#
#   cipi aws policy                         the IAM policies to create, and how
#   cipi aws install                        once per server (EC2): checks the role,
#                                           installs the AWS CLI, guards the metadata
#   cipi aws uninstall                      refuses while an app still has resources
#   cipi aws status [<app>] [--json]
#   cipi aws doctor <app>                   what the code still needs
#   cipi aws mail <app> on --domain=<d>     send mail through SES as <d>
#   cipi aws mail <app> off                 back to the app's own mail settings (the identity stays)
#   cipi aws mail <app> [status]            DKIM records, verification, sandbox
#   cipi aws mail <app> destroy --confirm=<app>
#   cipi aws storage <app> on [--public=avatars/,media/]
#   cipi aws storage <app> off              back to the local disk (the bucket stays)
#   cipi aws storage <app> sync --from=<dir in shared/> [--to=<prefix>]
#   cipi aws storage <app> [status]
#   cipi aws storage <app> destroy --confirm=<app>
#   cipi aws keys <app> rotate              a new access key, the old one deleted
#
# And from cipi.yml (lib/yml.sh): aws.mail.domain, aws.storage[.public].
#
# Who may do what:
#   - The EC2 instance role is Cipi's, not the apps'. `cipi aws install` lets
#     only root reach the instance metadata service (a UFW rule matching the
#     owner of the connection), so an app — or a WordPress plugin — cannot
#     take the role's credentials and reach another app's bucket or mail.
#   - Each app gets an IAM user of its own, cipi-<app> under the path /cipi/,
#     with one inline policy naming its own identity and bucket. Its access
#     key is written where the framework reads it: the app's shared/.env, or
#     Cipi's lines in wp-config.php for WordPress. The secret is also kept in
#     the vault (apps.json), never in cipi.yml, a log or an answer of the API.
#   - Every app user is created with the permissions boundary
#     cipi-app-boundary, a policy the account owner creates in the console:
#     the role may create users only with it and may not remove it, so even
#     root on this server cannot give an app user more than SES sending and
#     cipi-* buckets.
#   - Data is never deleted by `off` or by editing cipi.yml: only `destroy`,
#     with --confirm=<app>, deletes an identity Cipi created or an empty bucket.
#     `destroy` and `uninstall` are the server's shell only: the panel's API
#     (www-data, through sudoers) is refused them.
#   - What Cipi changes in .env it can put back: the earlier value of every
#     key it sets is kept, and `off` restores it.
#############################################

[[ -z "${AWS_CFG:-}" ]]           && readonly AWS_CFG="aws.json"
[[ -z "${AWS_BOUNDARY:-}" ]]      && readonly AWS_BOUNDARY="cipi-app-boundary"
[[ -z "${AWS_ROLE_NAME:-}" ]]     && readonly AWS_ROLE_NAME="cipi-server"
[[ -z "${AWS_IAM_PATH:-}" ]]      && readonly AWS_IAM_PATH="/cipi/"
[[ -z "${AWS_APP_POLICY:-}" ]]    && readonly AWS_APP_POLICY="cipi-app"
[[ -z "${AWS_IMDS:-}" ]]          && readonly AWS_IMDS="http://169.254.169.254"
[[ -z "${AWS_UFW_BEFORE:-}" ]]    && readonly AWS_UFW_BEFORE="/etc/ufw/before.rules"
[[ -z "${AWS_UFW_BEFORE6:-}" ]]   && readonly AWS_UFW_BEFORE6="/etc/ufw/before6.rules"
[[ -z "${AWS_GUARD_BEGIN:-}" ]]   && readonly AWS_GUARD_BEGIN="# BEGIN Cipi AWS metadata guard"
[[ -z "${AWS_GUARD_END:-}" ]]     && readonly AWS_GUARD_END="# END Cipi AWS metadata guard"
[[ -z "${AWS_WP_BEGIN:-}" ]]      && readonly AWS_WP_BEGIN="/* BEGIN Cipi AWS"
[[ -z "${AWS_WP_END:-}" ]]        && readonly AWS_WP_END="/* END Cipi AWS */"

# ── Small checks ─────────────────────────────────────────────

_aws_app_ok()    { [[ "${1:-}" =~ ^[a-z][a-z0-9]{2,31}$ ]]; }
_aws_domain_ok() { [[ "${1:-}" =~ ^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$ && ${#1} -le 253 ]]; }
_aws_region_ok() { [[ "${1:-}" =~ ^[a-z]{2}(-[a-z]+)+-[0-9]$ ]]; }
_aws_bucket_ok() { [[ "${1:-}" =~ ^cipi-[a-z0-9][a-z0-9-]{1,56}[a-z0-9]$ ]]; }
_aws_key_id_ok() { [[ "${1:-}" =~ ^[A-Z0-9]{16,128}$ ]]; }
_aws_secret_ok() { [[ "${1:-}" =~ ^[A-Za-z0-9/+=]{20,128}$ ]]; }
# A public prefix: relative, ends with "/", no "..", nothing a policy or a
# shell would read as its own.
_aws_prefix_ok() { [[ "${1:-}" =~ ^[a-z0-9][a-z0-9._/-]{0,126}/$ && "$1" != *..* && "$1" != *//* ]]; }

# Percent-encoding for the user and password parts of a DSN.
_aws_urlencode() {   # <text>
    local s="$1" out="" c i
    for (( i = 0; i < ${#s}; i++ )); do
        c="${s:i:1}"
        case "$c" in
            [A-Za-z0-9._~-]) out+="$c" ;;
            *) printf -v c '%%%02X' "'$c"; out+="$c" ;;
        esac
    done
    printf '%s' "$out"
}

# ── Server configuration (vault: aws.json) ──────────────────

_aws_cfg()       { vault_read "$AWS_CFG" 2>/dev/null || echo '{}'; }
_aws_installed() { [[ -n "$(_aws_cfg | jq -r '.account // empty' 2>/dev/null)" ]]; }
_aws_region()    { _aws_cfg | jq -r '.region // empty'; }
_aws_account()   { _aws_cfg | jq -r '.account // empty'; }
_aws_boundary_arn() { printf 'arn:aws:iam::%s:policy/%s' "$1" "$AWS_BOUNDARY"; }

_aws_need_installed() {
    _aws_installed && return 0
    error "AWS is not set up on this server — run: sudo cipi aws install"
    exit 1
}

# ── Instance metadata (IMDSv2) ───────────────────────────────

_aws_imds() {   # <path> — nothing, and 1, off EC2 (or for a user the guard stops)
    local tok
    tok=$(curl --noproxy '*' -fsS -m 2 -X PUT "${AWS_IMDS}/latest/api/token" \
          -H "X-aws-ec2-metadata-token-ttl-seconds: 60" 2>/dev/null) || return 1
    [[ -n "$tok" ]] || return 1
    curl --noproxy '*' -fsS -m 2 -H "X-aws-ec2-metadata-token: ${tok}" "${AWS_IMDS}/latest/${1}" 2>/dev/null
}

_aws_identity_doc() {
    local d
    d=$(_aws_imds "dynamic/instance-identity/document") || return 1
    jq -e '.accountId and .region' <<< "$d" >/dev/null 2>&1 || return 1
    printf '%s\n' "$d"
}

# ── The AWS CLI ──────────────────────────────────────────────

_aws_cli_ensure() {
    command -v aws &>/dev/null && return 0
    local arch tmp
    case "$(uname -m)" in
        x86_64|amd64)  arch="x86_64" ;;
        aarch64|arm64) arch="aarch64" ;;
        *) error "The AWS CLI has no build for $(uname -m)"; return 1 ;;
    esac
    command -v unzip &>/dev/null || DEBIAN_FRONTEND=noninteractive apt-get install -y -qq unzip >/dev/null 2>&1 || true
    step "Installing the AWS CLI v2 (${arch})..."
    tmp=$(mktemp -d) || return 1
    if ! curl -fsSL "https://awscli.amazonaws.com/awscli-exe-linux-${arch}.zip" -o "${tmp}/awscliv2.zip" \
       || ! unzip -q "${tmp}/awscliv2.zip" -d "$tmp" \
       || ! "${tmp}/aws/install" --update -i /usr/local/aws-cli -b /usr/local/bin &>/dev/null; then
        rm -rf "$tmp"
        error "The AWS CLI could not be installed"
        return 1
    fi
    rm -rf "$tmp"
    command -v aws &>/dev/null || { error "The AWS CLI could not be installed"; return 1; }
    success "AWS CLI $(aws --version 2>&1 | awk '{print $1}')"
}

# aws … in this server's region, as root: the instance role.
_aws() {
    local region; region=$(_aws_region)
    AWS_PAGER="" aws --region "${region:-us-east-1}" --output json "$@"
}

# aws … — its standard output; on failure the error of AWS, with what it was
# doing, and 1.
_aws_run() {   # <what> <aws args…>
    local what="$1"; shift
    local out errf rc=0
    errf=$(mktemp) || return 1
    out=$(_aws "$@" 2>"$errf") || rc=$?
    if (( rc != 0 )); then
        error "${what}: $(tr '\n' ' ' < "$errf" | sed -e 's/  */ /g' -e 's/^ //' | cut -c1-500)"
        rm -f "$errf"
        return 1
    fi
    rm -f "$errf"
    printf '%s' "$out"
}

# ── IAM policies ─────────────────────────────────────────────

# The most an app's IAM user can ever do. Created once by the account owner;
# every user Cipi creates carries it as its permissions boundary.
_aws_policy_boundary() {
    jq -n '{
      Version: "2012-10-17",
      Statement: [
        {Sid: "SendMail", Effect: "Allow",
         Action: ["ses:SendEmail", "ses:SendRawEmail"], Resource: "*"},
        {Sid: "ReadMailSettings", Effect: "Allow",
         Action: ["ses:GetAccount", "ses:GetSendQuota", "ses:ListIdentities", "ses:ListEmailIdentities",
                  "ses:GetEmailIdentity", "ses:GetIdentityVerificationAttributes"], Resource: "*"},
        {Sid: "AppBuckets", Effect: "Allow",
         Action: ["s3:ListBucket", "s3:GetBucketLocation", "s3:GetBucketPublicAccessBlock", "s3:GetBucketOwnershipControls"],
         Resource: "arn:aws:s3:::cipi-*"},
        {Sid: "AppObjects", Effect: "Allow",
         Action: ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"],
         Resource: "arn:aws:s3:::cipi-*/*"},
        {Sid: "AppQueues", Effect: "Allow",
         Action: ["sqs:SendMessage", "sqs:ReceiveMessage", "sqs:DeleteMessage", "sqs:ChangeMessageVisibility",
                  "sqs:GetQueueAttributes", "sqs:GetQueueUrl"],
         Resource: "arn:aws:sqs:*:*:*-cipi-*"},
        {Sid: "LambdaLogs", Effect: "Allow",
         Action: ["logs:CreateLogStream", "logs:PutLogEvents"],
         Resource: "arn:aws:logs:*:*:log-group:/aws/lambda/cipi-*:*"},
        {Sid: "LambdaNetwork", Effect: "Allow",
         Action: ["ec2:CreateNetworkInterface", "ec2:DescribeNetworkInterfaces", "ec2:DescribeSubnets",
                  "ec2:DeleteNetworkInterface", "ec2:AssignPrivateIpAddresses", "ec2:UnassignPrivateIpAddresses"],
         Resource: "*"},
        {Sid: "LambdaSecrets", Effect: "Allow",
         Action: ["ssm:GetParameters", "ssm:GetParameter"],
         Resource: "arn:aws:ssm:*:*:parameter/cipi/*"},
        {Sid: "LambdaSecretsKey", Effect: "Allow", Action: ["kms:Decrypt"], Resource: "*",
         Condition: {StringLike: {"kms:ViaService": "ssm.*.amazonaws.com"}}},
        {Sid: "LambdaInvoke", Effect: "Allow", Action: ["lambda:InvokeFunction"],
         Resource: "arn:aws:lambda:*:*:function:cipi-*"}
      ]}'
}

# What the instance role needs on top of cipi-server for Lambda (cipi
# serverless): the cipi-* functions, their execution roles — created only with
# the boundary, passed only to Lambda — the network Cipi creates in the
# server's VPC, the parameters under /cipi/, the logs of the functions, and
# for primary mode API Gateway, ACM and CloudFront. A second policy: a server
# that does not use Lambda does not need it, and one policy would pass IAM's
# size limit.
_aws_policy_server_lambda() {   # <account> [instance id]
    local acct="$1" inst="${2:-}"
    jq -n --arg acct "$acct" --arg b "$AWS_BOUNDARY" --arg inst "$inst" '
      ("arn:aws:iam::" + $acct + ":policy/" + $b) as $boundary |
      ("arn:aws:iam::" + $acct + ":role/cipi/*") as $roles |
      {
      Version: "2012-10-17",
      Statement: [
        {Sid: "Functions", Effect: "Allow",
         Action: ["lambda:CreateFunction", "lambda:UpdateFunctionCode", "lambda:UpdateFunctionConfiguration",
                  "lambda:GetFunction", "lambda:GetFunctionConfiguration", "lambda:DeleteFunction",
                  "lambda:PublishVersion", "lambda:ListVersionsByFunction",
                  "lambda:CreateAlias", "lambda:UpdateAlias", "lambda:GetAlias", "lambda:DeleteAlias",
                  "lambda:PutFunctionConcurrency", "lambda:DeleteFunctionConcurrency", "lambda:GetFunctionConcurrency",
                  "lambda:InvokeFunction", "lambda:AddPermission", "lambda:RemovePermission", "lambda:GetPolicy",
                  "lambda:TagResource", "lambda:ListTags"],
         Resource: ("arn:aws:lambda:*:" + $acct + ":function:cipi-*")},
        {Sid: "BrefLayers", Effect: "Allow", Action: ["lambda:GetLayerVersion"],
         Resource: "arn:aws:lambda:*:873528684822:layer:*:*"},
        {Sid: "CreateRolesWithBoundary", Effect: "Allow", Action: ["iam:CreateRole"], Resource: $roles,
         Condition: {StringEquals: {"iam:PermissionsBoundary": $boundary}}},
        {Sid: "ManageRoles", Effect: "Allow",
         Action: ["iam:GetRole", "iam:DeleteRole", "iam:TagRole", "iam:PutRolePolicy", "iam:GetRolePolicy",
                  "iam:DeleteRolePolicy", "iam:ListRolePolicies"],
         Resource: $roles},
        {Sid: "PassRolesToLambdaOnly", Effect: "Allow", Action: ["iam:PassRole"], Resource: $roles,
         Condition: {StringEquals: {"iam:PassedToService": "lambda.amazonaws.com"}}},
        {Sid: "KeepTheRoleBoundary", Effect: "Deny",
         Action: ["iam:DeleteRolePermissionsBoundary", "iam:PutRolePermissionsBoundary", "iam:AttachRolePolicy",
                  "iam:UpdateAssumeRolePolicy"],
         Resource: $roles},
        {Sid: "CheckTheBoundary", Effect: "Allow", Action: ["iam:GetPolicy", "iam:GetPolicyVersion"], Resource: $boundary},
        {Sid: "NetworkRead", Effect: "Allow", Action: ["ec2:Describe*"], Resource: "*"},
        {Sid: "NetworkCreate", Effect: "Allow",
         Action: ["ec2:CreateSubnet", "ec2:CreateSecurityGroup", "ec2:CreateRouteTable", "ec2:CreateRoute",
                  "ec2:ReplaceRoute", "ec2:AssociateRouteTable", "ec2:DisassociateRouteTable",
                  "ec2:AuthorizeSecurityGroupIngress", "ec2:AllocateAddress", "ec2:CreateNatGateway"],
         Resource: "*"},
        {Sid: "TagWhatIsCreated", Effect: "Allow", Action: ["ec2:CreateTags"], Resource: "*",
         Condition: {StringEquals: {"ec2:CreateAction": ["CreateSubnet", "CreateSecurityGroup", "CreateRouteTable",
                                                          "AllocateAddress", "CreateNatGateway"]}}},
        {Sid: "NetworkDeleteOwn", Effect: "Allow",
         Action: ["ec2:DeleteSubnet", "ec2:DeleteSecurityGroup", "ec2:DeleteRouteTable", "ec2:DeleteRoute",
                  "ec2:RevokeSecurityGroupIngress", "ec2:DeleteNatGateway", "ec2:ReleaseAddress"],
         Resource: "*", Condition: {StringLike: {"ec2:ResourceTag/cipi:server": "i-*"}}},
        {Sid: "ThisInstance", Effect: "Allow", Action: ["ec2:ModifyInstanceAttribute"],
         Resource: [("arn:aws:ec2:*:" + $acct + ":instance/" + (if $inst == "" then "*" else $inst end)),
                    ("arn:aws:ec2:*:" + $acct + ":security-group/*")]},
        {Sid: "Parameters", Effect: "Allow",
         Action: ["ssm:PutParameter", "ssm:DeleteParameter", "ssm:DeleteParameters", "ssm:GetParametersByPath"],
         Resource: ("arn:aws:ssm:*:" + $acct + ":parameter/cipi/*")},
        {Sid: "FunctionLogs", Effect: "Allow",
         Action: ["logs:CreateLogGroup", "logs:DeleteLogGroup", "logs:PutRetentionPolicy", "logs:TagResource",
                  "logs:TagLogGroup", "logs:DescribeLogStreams", "logs:FilterLogEvents", "logs:GetLogEvents",
                  "logs:StartLiveTail"],
         Resource: [("arn:aws:logs:*:" + $acct + ":log-group:/aws/lambda/cipi-*"),
                    ("arn:aws:logs:*:" + $acct + ":log-group:/aws/lambda/cipi-*:*")]},
        {Sid: "FunctionLogsList", Effect: "Allow", Action: ["logs:DescribeLogGroups"], Resource: "*"},
        {Sid: "PrimaryApi", Effect: "Allow",
         Action: ["apigateway:GET", "apigateway:POST", "apigateway:PATCH", "apigateway:PUT", "apigateway:DELETE",
                  "apigateway:TagResource"],
         Resource: ["arn:aws:apigateway:*::/apis", "arn:aws:apigateway:*::/apis/*", "arn:aws:apigateway:*::/tags/*"]},
        {Sid: "PrimaryCertificates", Effect: "Allow",
         Action: ["acm:RequestCertificate", "acm:DescribeCertificate", "acm:AddTagsToCertificate", "acm:ListCertificates"],
         Resource: "*"},
        {Sid: "PrimaryCertificatesDelete", Effect: "Allow", Action: ["acm:DeleteCertificate"], Resource: "*",
         Condition: {StringLike: {"aws:ResourceTag/cipi:server": "i-*"}}},
        {Sid: "PrimaryCdn", Effect: "Allow",
         Action: ["cloudfront:CreateDistribution", "cloudfront:CreateDistributionWithTags", "cloudfront:GetDistribution",
                  "cloudfront:GetDistributionConfig", "cloudfront:UpdateDistribution", "cloudfront:DeleteDistribution",
                  "cloudfront:CreateInvalidation", "cloudfront:TagResource",
                  "cloudfront:CreateOriginAccessControl", "cloudfront:GetOriginAccessControl", "cloudfront:DeleteOriginAccessControl",
                  "cloudfront:CreateFunction", "cloudfront:DescribeFunction", "cloudfront:PublishFunction",
                  "cloudfront:DeleteFunction"],
         Resource: "*"}
      ]}'
}

# What the instance role needs on top of cipi-server for RDS, ElastiCache and
# SQS (lib/aws-data.sh): cipi-* instances, users and queues, the subnets and
# the security group Cipi creates in the server's VPC — and deletes only when
# tagged by a Cipi server. A third policy, as for Lambda: a server that does
# not use them does not need it.
_aws_policy_server_data() {   # <account>
    local acct="$1"
    jq -n --arg acct "$acct" '
      ("arn:aws:rds:*:" + $acct + ":") as $rds |
      ("arn:aws:elasticache:*:" + $acct + ":") as $ec |
      {
      Version: "2012-10-17",
      Statement: [
        {Sid: "Databases", Effect: "Allow",
         Action: ["rds:CreateDBInstance", "rds:ModifyDBInstance", "rds:DeleteDBInstance", "rds:CreateDBSnapshot",
                  "rds:AddTagsToResource", "rds:ListTagsForResource",
                  "rds:CreateDBSubnetGroup", "rds:DeleteDBSubnetGroup", "rds:ModifyDBSubnetGroup"],
         Resource: [($rds + "db:cipi-*"), ($rds + "subgrp:cipi-*"), ($rds + "snapshot:cipi-*"),
                    ($rds + "og:default*"), ($rds + "pg:default*")]},
        {Sid: "DatabasesRead", Effect: "Allow", Action: ["rds:Describe*"], Resource: "*"},
        {Sid: "Caches", Effect: "Allow",
         Action: ["elasticache:CreateReplicationGroup", "elasticache:ModifyReplicationGroup", "elasticache:DeleteReplicationGroup",
                  "elasticache:CreateCacheSubnetGroup", "elasticache:DeleteCacheSubnetGroup",
                  "elasticache:CreateUser", "elasticache:ModifyUser", "elasticache:DeleteUser",
                  "elasticache:CreateUserGroup", "elasticache:ModifyUserGroup", "elasticache:DeleteUserGroup",
                  "elasticache:AddTagsToResource", "elasticache:ListTagsForResource"],
         Resource: [($ec + "replicationgroup:cipi-*"), ($ec + "cluster:cipi-*"), ($ec + "subnetgroup:cipi-*"),
                    ($ec + "user:cipi-*"), ($ec + "usergroup:cipi-*"), ($ec + "parametergroup:default*")]},
        {Sid: "CachesRead", Effect: "Allow", Action: ["elasticache:Describe*"], Resource: "*"},
        {Sid: "Queues", Effect: "Allow",
         Action: ["sqs:CreateQueue", "sqs:DeleteQueue", "sqs:GetQueueAttributes", "sqs:SetQueueAttributes",
                  "sqs:GetQueueUrl", "sqs:TagQueue", "sqs:ListQueueTags"],
         Resource: ("arn:aws:sqs:*:" + $acct + ":*-cipi-*")},
        {Sid: "ServiceRoles", Effect: "Allow", Action: ["iam:CreateServiceLinkedRole"], Resource: "*",
         Condition: {StringLike: {"iam:AWSServiceName": ["rds.amazonaws.com", "elasticache.amazonaws.com"]}}},
        {Sid: "NetworkRead", Effect: "Allow", Action: ["ec2:Describe*"], Resource: "*"},
        {Sid: "NetworkCreate", Effect: "Allow",
         Action: ["ec2:CreateSubnet", "ec2:CreateSecurityGroup", "ec2:CreateRouteTable", "ec2:AssociateRouteTable",
                  "ec2:AuthorizeSecurityGroupIngress"],
         Resource: "*"},
        {Sid: "TagWhatIsCreated", Effect: "Allow", Action: ["ec2:CreateTags"], Resource: "*",
         Condition: {StringEquals: {"ec2:CreateAction": ["CreateSubnet", "CreateSecurityGroup", "CreateRouteTable"]}}},
        {Sid: "NetworkDeleteOwn", Effect: "Allow",
         Action: ["ec2:DeleteSubnet", "ec2:DeleteSecurityGroup", "ec2:DeleteRouteTable", "ec2:DisassociateRouteTable",
                  "ec2:RevokeSecurityGroupIngress"],
         Resource: "*", Condition: {StringLike: {"ec2:ResourceTag/cipi:server": "i-*"}}}
      ]}'
}

# What the instance role needs: SES identities, cipi-* buckets, and the
# cipi-* IAM users — those only with the boundary, which it can neither
# remove nor change.
_aws_policy_server() {   # <account>
    local acct="$1"
    jq -n --arg acct "$acct" --arg b "$AWS_BOUNDARY" '
      ("arn:aws:iam::" + $acct + ":policy/" + $b) as $boundary |
      ("arn:aws:iam::" + $acct + ":user/cipi/*") as $users |
      {
      Version: "2012-10-17",
      Statement: [
        {Sid: "MailIdentities", Effect: "Allow",
         Action: ["ses:CreateEmailIdentity", "ses:GetEmailIdentity", "ses:DeleteEmailIdentity",
                  "ses:ListEmailIdentities", "ses:GetAccount", "ses:TagResource"],
         Resource: "*"},
        {Sid: "Buckets", Effect: "Allow",
         Action: ["s3:CreateBucket", "s3:DeleteBucket", "s3:ListBucket", "s3:ListBucketVersions",
                  "s3:GetBucketLocation", "s3:GetBucketPolicy", "s3:PutBucketPolicy", "s3:DeleteBucketPolicy",
                  "s3:GetBucketPublicAccessBlock", "s3:PutBucketPublicAccessBlock",
                  "s3:GetBucketVersioning", "s3:PutBucketVersioning", "s3:GetBucketTagging", "s3:PutBucketTagging",
                  "s3:PutLifecycleConfiguration", "s3:PutBucketOwnershipControls"],
         Resource: "arn:aws:s3:::cipi-*"},
        {Sid: "Objects", Effect: "Allow",
         Action: ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"],
         Resource: "arn:aws:s3:::cipi-*/*"},
        {Sid: "CreateAppUsersWithBoundary", Effect: "Allow",
         Action: ["iam:CreateUser"], Resource: $users,
         Condition: {StringEquals: {"iam:PermissionsBoundary": $boundary}}},
        {Sid: "ManageAppUsers", Effect: "Allow",
         Action: ["iam:GetUser", "iam:TagUser", "iam:DeleteUser",
                  "iam:PutUserPolicy", "iam:GetUserPolicy", "iam:DeleteUserPolicy", "iam:ListUserPolicies",
                  "iam:CreateAccessKey", "iam:DeleteAccessKey", "iam:ListAccessKeys"],
         Resource: $users},
        {Sid: "ReadBoundary", Effect: "Allow",
         Action: ["iam:GetPolicy"], Resource: $boundary},
        {Sid: "KeepTheBoundary", Effect: "Deny",
         Action: ["iam:DeleteUserPermissionsBoundary", "iam:PutUserPermissionsBoundary"],
         Resource: $users},
        {Sid: "NeverChangeTheBoundary", Effect: "Deny",
         Action: ["iam:CreatePolicyVersion", "iam:DeletePolicy", "iam:DeletePolicyVersion", "iam:SetDefaultPolicyVersion"],
         Resource: $boundary}
      ]}'
}

# The inline policy of one app's user: its identity, its bucket, its queues
# (and their dead-letter queues), nothing else.
_aws_policy_app() {   # <account> <region> <mail domain or ""> <bucket or ""> [<app> <queues, comma separated>]
    local acct="$1" region="$2" domain="$3" bucket="$4" app="${5:-}" queues="${6:-}"
    jq -n --arg acct "$acct" --arg region "$region" --arg d "$domain" --arg bk "$bucket" --arg app "$app" --arg q "$queues" '
      {Version: "2012-10-17",
       Statement: (
         (if $d == "" then [] else [
           {Sid: "SendMail", Effect: "Allow", Action: ["ses:SendEmail", "ses:SendRawEmail"],
            Resource: ("arn:aws:ses:" + $region + ":" + $acct + ":identity/" + $d)},
           {Sid: "ReadMailSettings", Effect: "Allow",
            Action: ["ses:GetAccount", "ses:GetSendQuota", "ses:ListIdentities", "ses:ListEmailIdentities",
                     "ses:GetEmailIdentity", "ses:GetIdentityVerificationAttributes"], Resource: "*"}
         ] end) +
         (if $bk == "" then [] else [
           {Sid: "Bucket", Effect: "Allow",
            Action: ["s3:ListBucket", "s3:GetBucketLocation", "s3:GetBucketPublicAccessBlock", "s3:GetBucketOwnershipControls"],
            Resource: ("arn:aws:s3:::" + $bk)},
           {Sid: "Objects", Effect: "Allow", Action: ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"],
            Resource: ("arn:aws:s3:::" + $bk + "/*")}
         ] end) +
         (if $q == "" or $app == "" then [] else [
           {Sid: "Queues", Effect: "Allow",
            Action: ["sqs:SendMessage", "sqs:ReceiveMessage", "sqs:DeleteMessage", "sqs:ChangeMessageVisibility",
                     "sqs:GetQueueAttributes", "sqs:GetQueueUrl"],
            Resource: [$q | split(",")[] | select(. != "") | ("arn:aws:sqs:" + $region + ":" + $acct + ":" + . + "-cipi-" + $app)
                       | ., (. + "-dlq")]}
         ] end))}'
}

_aws_policy_cmd() {   # [--json]
    local doc acct region
    unset ARG_json 2>/dev/null || true
    parse_args "$@"
    if ! doc=$(_aws_identity_doc); then
        error "No instance metadata: this server is not an EC2 instance. SES and S3 for apps need a Cipi server on EC2."
        exit 1
    fi
    acct=$(jq -r '.accountId' <<< "$doc"); region=$(jq -r '.region' <<< "$doc")
    local inst; inst=$(jq -r '.instanceId // ""' <<< "$doc")
    if [[ "${ARG_json:-false}" == true ]]; then
        jq -n --arg acct "$acct" --arg region "$region" --arg b "$AWS_BOUNDARY" --arg r "$AWS_ROLE_NAME" \
              --arg lr "${AWS_ROLE_NAME}-lambda" \
              --argjson bp "$(_aws_policy_boundary)" --argjson sp "$(_aws_policy_server "$acct")" \
              --argjson lp "$(_aws_policy_server_lambda "$acct" "$inst")" \
              --arg dr "${AWS_ROLE_NAME}-data" --argjson dp "$(_aws_policy_server_data "$acct")" \
            '{account: $acct, region: $region, boundary_name: $b, role_name: $r, boundary_policy: $bp, server_policy: $sp,
              server_lambda_policy_name: $lr, server_lambda_policy: $lp,
              server_data_policy_name: $dr, server_data_policy: $dp}'
        return 0
    fi
    echo -e "\n${BOLD}AWS for Cipi — the policies and the role${NC}  ${DIM}(account ${acct}, ${region})${NC}\n"
    echo -e "${BOLD}1.${NC} IAM → Policies → Create policy → JSON → paste → name it ${CYAN}${AWS_BOUNDARY}${NC}"
    echo -e "   ${DIM}The most any app of this server can ever do. Cipi cannot change it.${NC}\n"
    _aws_policy_boundary
    echo ""
    echo -e "${BOLD}2.${NC} IAM → Policies → Create policy → JSON → paste → name it ${CYAN}${AWS_ROLE_NAME}${NC}\n"
    _aws_policy_server "$acct"
    echo ""
    echo -e "${BOLD}3.${NC} Only for Lambda (sudo cipi serverless): IAM → Policies → Create policy → JSON → paste → name it ${CYAN}${AWS_ROLE_NAME}-lambda${NC}"
    echo -e "   ${DIM}Functions, their roles (with the boundary, for Lambda only), the network Cipi creates, the parameters under /cipi/;${NC}"
    echo -e "   ${DIM}the statements whose Sid starts with Primary are for primary mode only (API Gateway, ACM, CloudFront).${NC}\n"
    _aws_policy_server_lambda "$acct" "$inst"
    echo ""
    echo -e "${BOLD}4.${NC} Only for RDS, ElastiCache and SQS (sudo cipi aws database|cache|queues): IAM → Policies → Create policy → JSON → paste → name it ${CYAN}${AWS_ROLE_NAME}-data${NC}"
    echo -e "   ${DIM}cipi-* instances, users and queues, and the private subnets and security group Cipi creates for them.${NC}\n"
    _aws_policy_server_data "$acct"
    echo ""
    echo -e "${BOLD}5.${NC} IAM → Roles → Create role → AWS service: EC2 → attach ${CYAN}${AWS_ROLE_NAME}${NC} (and ${CYAN}${AWS_ROLE_NAME}-lambda${NC}, ${CYAN}${AWS_ROLE_NAME}-data${NC}) → name it ${CYAN}${AWS_ROLE_NAME}${NC}"
    echo -e "${BOLD}6.${NC} EC2 → this instance → Actions → Security → Modify IAM role → ${CYAN}${AWS_ROLE_NAME}${NC}"
    echo -e "${BOLD}7.${NC} ${CYAN}sudo cipi aws install${NC}"
    echo -e "   ${DIM}A role set up earlier: update ${AWS_BOUNDARY} (Edit → JSON) and attach ${AWS_ROLE_NAME}-lambda or ${AWS_ROLE_NAME}-data to it.${NC}\n"
}

# ── The metadata guard ───────────────────────────────────────

_aws_guard_block4() {
    printf '%s\n' "${AWS_GUARD_BEGIN} — only root may ask the instance metadata (the role is Cipi's, not the apps')" \
        "-A ufw-before-output -d 169.254.169.254/32 -m owner ! --uid-owner 0 -j REJECT" \
        "$AWS_GUARD_END"
}
_aws_guard_block6() {
    printf '%s\n' "${AWS_GUARD_BEGIN} — only root may ask the instance metadata (the role is Cipi's, not the apps')" \
        "-A ufw6-before-output -d fd00:ec2::254/128 -m owner ! --uid-owner 0 -j REJECT" \
        "$AWS_GUARD_END"
}

# The rules file with the block before the COMMIT of its *filter table.
# 3 when the file has no such table.
_aws_guard_insert() {   # <file> <block> — to stdout
    AWS_BLOCK="$2" perl -0777 -e '
        my $t = do { local $/; open(my $f, "<", $ARGV[0]) or exit 1; <$f> };
        my $b = $ENV{AWS_BLOCK};
        $b .= "\n" unless $b =~ /\n\z/;
        if (index($t, "# BEGIN Cipi AWS metadata guard") >= 0) { print $t; exit 0 }
        if ($t =~ s{(^\*filter\n.*?)(^COMMIT[ \t]*$)}{$1$b$2}ms) { print $t; exit 0 }
        exit 3;' -- "$1"
}

_aws_guard_strip() {   # <file> — to stdout
    perl -0777 -pe 's{^# BEGIN Cipi AWS metadata guard[^\n]*\n.*?^# END Cipi AWS metadata guard[^\n]*\n?}{}gms' -- "$1"
}

_aws_guard_write() {   # <file> <block>
    local f="$1" block="$2" tmp rc=0
    [[ -f "$f" ]] || return 0
    tmp=$(mktemp "$(dirname -- "$f")/.cipi-aws.XXXXXX") || return 1
    _aws_guard_insert "$f" "$block" > "$tmp" || rc=$?
    if (( rc != 0 )); then rm -f "$tmp"; return "$rc"; fi
    cmp -s "$tmp" "$f" && { rm -f "$tmp"; return 0; }
    [[ -f "${f}.cipi-aws-orig" ]] || cp -p -- "$f" "${f}.cipi-aws-orig"
    chmod --reference="$f" -- "$tmp" 2>/dev/null || chmod 640 -- "$tmp"
    mv -f -- "$tmp" "$f"
}

# Root reaches the metadata, another user does not.
_aws_guard_effective() {
    iptables -S ufw-before-output 2>/dev/null | grep -q -- '169.254.169.254' || return 1
    if sudo -u nobody -- curl --noproxy '*' -fsS -m 2 -o /dev/null -X PUT "${AWS_IMDS}/latest/api/token" \
         -H "X-aws-ec2-metadata-token-ttl-seconds: 5" 2>/dev/null; then
        return 1
    fi
    _aws_imds "meta-data/instance-id" >/dev/null || return 1
    return 0
}

_aws_guard_on() {
    command -v ufw &>/dev/null || { error "UFW is not installed: the metadata guard is a UFW rule"; return 1; }
    ufw status 2>/dev/null | grep -q '^Status: active' || { error "UFW is not active: the metadata guard is a UFW rule — sudo ufw enable"; return 1; }
    local rc=0
    _aws_guard_write "$AWS_UFW_BEFORE" "$(_aws_guard_block4)" || rc=$?
    if (( rc == 3 )); then error "${AWS_UFW_BEFORE} has no *filter table to add the guard to"; return 1; fi
    (( rc == 0 )) || { error "Could not write ${AWS_UFW_BEFORE}"; return 1; }
    _aws_guard_write "$AWS_UFW_BEFORE6" "$(_aws_guard_block6)" || true
    ufw reload >/dev/null 2>&1 || { error "ufw reload failed — check: sudo ufw status"; return 1; }
    _aws_guard_effective || { error "The metadata guard is written but not working: another user still reaches 169.254.169.254"; return 1; }
    return 0
}

_aws_guard_off() {
    local f tmp
    for f in "$AWS_UFW_BEFORE" "$AWS_UFW_BEFORE6"; do
        [[ -f "$f" ]] && grep -qF "$AWS_GUARD_BEGIN" "$f" || continue
        tmp=$(mktemp "$(dirname -- "$f")/.cipi-aws.XXXXXX") || return 1
        _aws_guard_strip "$f" > "$tmp" || { rm -f "$tmp"; return 1; }
        chmod --reference="$f" -- "$tmp" 2>/dev/null || chmod 640 -- "$tmp"
        mv -f -- "$tmp" "$f"
    done
    command -v ufw &>/dev/null && ufw reload >/dev/null 2>&1 || true
}

# Deleting stays the server's: the panel's API (www-data) can turn things on
# and off, never delete an identity, a bucket, or AWS from the server.
_aws_refuse_panel() {   # <what>
    if [[ "${SUDO_USER:-}" == "www-data" ]]; then
        error "${1} is done at the server's shell, not from the panel: sudo cipi aws …"
        exit 1
    fi
}

# ── install / uninstall ──────────────────────────────────────

_aws_install() {
    local doc acct region instance ident arn role
    doc=$(_aws_identity_doc) || {
        error "No instance metadata: this server is not an EC2 instance. SES and S3 for apps need a Cipi server on EC2."
        exit 1
    }
    acct=$(jq -r '.accountId' <<< "$doc"); region=$(jq -r '.region' <<< "$doc"); instance=$(jq -r '.instanceId // ""' <<< "$doc")
    _aws_region_ok "$region" || { error "Unexpected region in the instance metadata: ${region}"; exit 1; }
    _aws_cli_ensure || exit 1

    step "Checking the instance role..."
    if ! ident=$(AWS_PAGER="" aws --region "$region" --output json sts get-caller-identity 2>/dev/null); then
        error "No AWS credentials on this instance — attach an IAM role to it (sudo cipi aws policy shows how)"
        exit 1
    fi
    arn=$(jq -r '.Arn // ""' <<< "$ident")
    if [[ "$arn" != "arn:aws:sts::${acct}:assumed-role/"* ]]; then
        error "The credentials in use are not this instance's role (${arn}) — remove other credentials from /root/.aws or the environment"
        exit 1
    fi
    role="${arn#arn:aws:sts::${acct}:assumed-role/}"; role="${role%%/*}"
    if ! AWS_PAGER="" aws --region "$region" --output json iam get-policy --policy-arn "$(_aws_boundary_arn "$acct")" >/dev/null 2>&1; then
        error "The policy ${AWS_BOUNDARY} is missing, or the role '${role}' may not read it — sudo cipi aws policy shows both policies"
        exit 1
    fi
    success "Role ${role} in account ${acct} (${region})"

    step "Letting only root reach the instance metadata..."
    _aws_guard_on || exit 1
    success "Metadata guard on: the apps cannot use the role"

    jq -n --arg acct "$acct" --arg region "$region" --arg instance "$instance" --arg role "$role" \
          --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
        '{account: $acct, region: $region, instance: $instance, role: $role, installed_at: $at}' \
        | vault_write "$AWS_CFG" || { error "Could not save ${AWS_CFG}"; exit 1; }
    log_action "AWS INSTALL: account=${acct} region=${region} role=${role}"
    success "AWS ready — next: sudo cipi aws mail <app> on --domain=…, sudo cipi aws storage <app> on"
}

_aws_apps_with_resources() {
    vault_read apps.json | jq -r 'to_entries[] | select((.value.aws.mail // null) != null or (.value.aws.storage // null) != null
        or (.value.aws.database // null) != null or (.value.aws.cache // null) != null or (.value.aws.queues // null) != null) | .key'
}

_aws_uninstall() {
    _aws_refuse_panel "Removing AWS from the server"
    local apps
    if [[ -f "${CIPI_CONFIG}/serverless.json" ]]; then
        error "Lambda is set up on this server — sudo cipi serverless uninstall first"
        exit 1
    fi
    apps=$(_aws_apps_with_resources | paste -sd' ' -)
    if [[ -n "$apps" ]]; then
        error "These apps still have AWS resources (detached ones count): ${apps} — sudo cipi aws mail|storage|database|cache|queues <app> destroy --confirm=<app> first"
        exit 1
    fi
    if [[ "$(_awsd_cfg | jq '(.instances // {}) | length')" != 0 ]]; then
        error "RDS or ElastiCache instances are left: $(_awsd_cfg | jq -r '.instances | keys | join(" ")') — sudo cipi aws instances destroy <id> --confirm=<id> first"
        exit 1
    fi
    if _awsd_net_exists; then
        _awsd_libs
        step "Deleting the data subnets and their security group..."
        _awsd_net_teardown || { error "The data network is not deleted yet (AWS may still hold it a few minutes): run this again"; exit 1; }
    fi
    rm -f "${CIPI_CONFIG}/${AWSD_CFG}"
    _aws_guard_off
    rm -f "${CIPI_CONFIG}/${AWS_CFG}"
    log_action "AWS UNINSTALL"
    success "AWS removed from this server (the AWS CLI stays; the IAM role and policies are yours to delete)"
}

# ── The state of an app (apps.json → .aws) ───────────────────
#   user, key_id, key_secret      the app's IAM user and its access key
#   mail     {domain, attached, created}
#   storage  {bucket, public[], attached, created}
#   database {instance, engine, name, user, password, attached, pending, since}   (lib/aws-data.sh)
#   cache    {instance, user_id, user, password, prefix, sessions, attached, pending}
#   queues   {names[], created[], attached, since}
#   env_keys                      the .env keys Cipi sets now
#   env_prev {KEY: value|null}    what they were before (null: not there)

_aws_state() { vault_read apps.json | jq -c --arg a "$1" '.[$a].aws // {}'; }

_aws_state_update() {   # <app> <jq filter on .aws> [jq args…]
    local app="$1" f="$2"; shift 2
    vault_read apps.json \
        | jq --arg __a "$app" "$@" ".[\$__a].aws |= ((. // {}) | ${f}) | if (.[\$__a].aws == {}) then del(.[\$__a].aws) else . end" \
        | vault_write apps.json || return 1
    ensure_apps_json_api_access
}

_aws_mail_domain()   { jq -r 'if (.mail.attached // false) then .mail.domain else "" end' <<< "$1"; }
_aws_bucket()        { jq -r 'if (.storage.attached // false) then .storage.bucket else "" end' <<< "$1"; }

# ── Which app, and how it reads its settings ─────────────────

_aws_libs() {
    # shellcheck source=/dev/null
    declare -f _env_set_key     >/dev/null 2>&1 || source "${CIPI_LIB}/app.sh"
    # shellcheck source=/dev/null
    declare -f fw_wp_reads_dotenv >/dev/null 2>&1 || source "${CIPI_LIB}/frameworks.sh"
    # shellcheck source=/dev/null
    declare -f ocache_wp_config >/dev/null 2>&1 || source "${CIPI_LIB}/object-cache.sh"
}

# laravel | symfony | wp-dotenv (Bedrock, Radicle) | wp-config (WordPress
# with Cipi's wp-config.php, or a custom app running WordPress). 1 otherwise.
_aws_target() {   # <app>
    local app="$1"
    case "$(app_kind "$app")" in
        laravel) echo laravel ;;
        symfony) echo symfony ;;
        wordpress)
            if fw_wp_reads_dotenv "$(app_get "$app" docroot)"; then echo wp-dotenv; else echo wp-config; fi ;;
        custom)
            ocache_wp_config "$app" >/dev/null 2>&1 || return 1
            echo wp-config ;;
        *) return 1 ;;
    esac
}

_aws_need_app() {   # <app> — the app exists and is one AWS can be wired into
    local app="${1:-}"
    _aws_app_ok "$app" && app_exists "$app" || { error "App '${app}' not found"; exit 1; }
    _aws_libs
    _aws_target "$app" >/dev/null || {
        error "'${app}' is a $(app_kind "$app") app — SES and S3 are wired into Laravel, Symfony and WordPress apps"
        exit 1
    }
}

# Every host of the app: the primary domain and the aliases.
_aws_app_hosts() { vault_read apps.json | jq -r --arg a "$1" '.[$a] | ([.domain] + (.aliases // []))[] | select(. != null and . != "")'; }

# The domain is one of the app's hosts, or a parent of one.
_aws_domain_of_app() {   # <app> <domain>
    local h
    while IFS= read -r h; do
        h="${h#\*.}"
        [[ "$h" == "$2" || "$h" == *".$2" ]] && return 0
    done < <(_aws_app_hosts "$1")
    return 1
}

# ── .env ─────────────────────────────────────────────────────

_aws_env_file() { printf '/home/%s/shared/.env\n' "$1"; }

# The keys Cipi may set in an app of this kind.
_aws_env_universe() {   # <target>
    case "$1" in
        laravel)   echo "AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_DEFAULT_REGION MAIL_MAILER FILESYSTEM_DISK AWS_BUCKET" ;;
        symfony)   echo "AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_DEFAULT_REGION MAILER_DSN AWS_BUCKET" ;;
        wp-dotenv) echo "AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_DEFAULT_REGION AWS_BUCKET" ;;
    esac
    return 0
}

# KEY=value lines: what .env should say for what is attached.
_aws_env_desired() {   # <target> <key id> <secret> <region> <mail domain> <bucket> [queues: true|false]
    local t="$1" kid="$2" sec="$3" reg="$4" md="$5" bk="$6" q="${7:-false}"
    [[ "$t" == wp-config ]] && return 0
    [[ -n "$md" || -n "$bk" || "$q" == true ]] || return 0
    printf '%s\n' "AWS_ACCESS_KEY_ID=${kid}" "AWS_SECRET_ACCESS_KEY=${sec}" "AWS_DEFAULT_REGION=${reg}"
    case "$t" in
        laravel)
            if [[ -n "$md" ]]; then echo "MAIL_MAILER=ses"; fi
            if [[ -n "$bk" ]]; then printf '%s\n' "FILESYSTEM_DISK=s3" "AWS_BUCKET=${bk}"; fi ;;
        symfony)
            if [[ -n "$md" ]]; then echo "MAILER_DSN=ses+api://${kid}:$(_aws_urlencode "$sec")@default?region=${reg}"; fi
            if [[ -n "$bk" ]]; then echo "AWS_BUCKET=${bk}"; fi ;;
        wp-dotenv)
            if [[ -n "$bk" ]]; then echo "AWS_BUCKET=${bk}"; fi ;;
    esac
    return 0
}

# .env made to say what is attached. Keys Cipi starts to set keep their
# earlier value in env_prev; keys it stops setting get it back. A key the app
# already uses for AWS of its own is not replaced without force.
_aws_env_reconcile() {   # <app> <target> <force> — desired lines on stdin
    local app="$1" t="$2" force="$3" file st k v cur
    file=$(_aws_env_file "$app")
    [[ -f "$file" ]] || { error "${file} not found"; return 1; }
    st=$(_aws_state "$app")
    local -A want=()
    local -a order=()
    while IFS= read -r v; do
        [[ -n "$v" ]] || continue
        [[ -n "${want["${v%%=*}"]+x}" ]] || order+=("${v%%=*}")
        want["${v%%=*}"]="${v#*=}"
    done
    local -a owned=()
    mapfile -t owned < <(jq -r '(.env_keys // [])[]' <<< "$st")
    _owned() { local o; for o in "${owned[@]}"; do [[ "$o" == "$1" ]] && return 0; done; return 1; }

    for k in AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_BUCKET; do
        [[ -n "${want[$k]+x}" ]] || continue
        _owned "$k" && continue
        cur=$(_env_read_key "$file" "$k" 2>/dev/null || true)
        if [[ -n "$cur" && "$cur" != "${want[$k]}" && "$force" != true ]]; then
            error "${file} already sets ${k}: the app uses AWS of its own. Cipi's would replace it — add --force to keep a copy (restored by off)"
            return 1
        fi
    done

    local prev_json; prev_json=$(jq -c '.env_prev // {}' <<< "$st")
    local -a now=() keys=()
    local seen=" "
    # What Cipi may set for this kind of app, what it set before (a queue's
    # DSN, a key of the database) and what it sets now.
    for k in $(_aws_env_universe "$t") "${owned[@]}" "${order[@]}"; do
        [[ "$seen" == *" ${k} "* ]] && continue
        seen+="${k} "; keys+=("$k")
    done
    for k in "${keys[@]}"; do
        if [[ -n "${want[$k]+x}" ]]; then
            if ! _owned "$k"; then
                if cur=$(_env_read_key "$file" "$k" 2>/dev/null); then
                    prev_json=$(jq -c --arg k "$k" --arg v "$cur" 'if has($k) then . else .[$k] = $v end' <<< "$prev_json")
                else
                    prev_json=$(jq -c --arg k "$k" 'if has($k) then . else .[$k] = null end' <<< "$prev_json")
                fi
            fi
            _env_set_key "$file" "$k" "${want[$k]}"
            now+=("$k")
        elif _owned "$k"; then
            if [[ "$(jq -r --arg k "$k" 'has($k) and .[$k] != null' <<< "$prev_json")" == true ]]; then
                _env_set_key "$file" "$k" "$(jq -r --arg k "$k" '.[$k]' <<< "$prev_json")"
            else
                _env_remove_keys "$file" "$k"
            fi
            prev_json=$(jq -c --arg k "$k" 'del(.[$k])' <<< "$prev_json")
        fi
    done
    local keys_json; keys_json=$(printf '%s\n' "${now[@]}" | jq -R -s -c 'split("\n") | map(select(. != ""))')
    _aws_state_update "$app" '.env_keys = $k | .env_prev = $p | if (.env_keys == []) then del(.env_keys) else . end | if (.env_prev == {}) then del(.env_prev) else . end' \
        --argjson k "$keys_json" --argjson p "$prev_json"
}

# ── wp-config.php ────────────────────────────────────────────

_aws_wp_block() {   # <app> <key id> <secret> <region> <mail domain> <bucket>
    local app="$1" kid="$2" sec="$3" reg="$4" md="$5" bk="$6"
    _aws_key_id_ok "$kid" && _aws_secret_ok "$sec" && _aws_region_ok "$reg" || return 1
    [[ -z "$bk" ]] || _aws_bucket_ok "$bk" || return 1
    printf '%s — managed by `sudo cipi aws`, do not edit */\n' "$AWS_WP_BEGIN"
    if [[ -n "$md" ]]; then
        printf '%s\n' \
            "define( 'WPOSES_AWS_ACCESS_KEY_ID', '${kid}' );" \
            "define( 'WPOSES_AWS_SECRET_ACCESS_KEY', '${sec}' );"
    fi
    if [[ -n "$bk" ]]; then
        printf '%s\n' \
            "define( 'AS3CF_SETTINGS', serialize( array(" \
            "    'provider' => 'aws'," \
            "    'access-key-id' => '${kid}'," \
            "    'secret-access-key' => '${sec}'," \
            "    'bucket' => '${bk}'," \
            "    'region' => '${reg}'," \
            ") ) );"
    fi
    printf '%s\n' "$AWS_WP_END"
}

_aws_wp_strip() {   # <in> — to stdout
    perl -0777 -pe 's{^[ \t]*/\* BEGIN Cipi AWS\b.*?^[ \t]*/\* END Cipi AWS \*/[^\n]*\n?}{}gms' -- "$1"
}

# A constant WordPress defines itself, outside Cipi's lines, that Cipi's
# would fight with: its name, or nothing.
_aws_wp_conflict() {   # <file without Cipi's lines> <mail: true|false> <storage: true|false>
    local names=""
    [[ "$2" == true ]] && names+="WPOSES_AWS_ACCESS_KEY_ID|WPOSES_AWS_SECRET_ACCESS_KEY|WPOSES_AWS_USE_EC2_IAM_ROLE|"
    [[ "$3" == true ]] && names+="AS3CF_SETTINGS|AS3CF_AWS_ACCESS_KEY_ID|AS3CF_AWS_SECRET_ACCESS_KEY|AS3CF_AWS_USE_EC2_IAM_ROLE|"
    [[ -n "$names" ]] || return 0
    AWS_NAMES="${names%|}" perl -ne 'BEGIN { $n = $ENV{AWS_NAMES} } next if /^\s*(\/\/|#|\*|\/\*)/; if (/define\s*\(\s*["\x27]($n)["\x27]/) { print "$1\n"; exit }' -- "$1" 2>/dev/null || true
}

# wp-config.php made to carry Cipi's lines for what is attached, or none.
_aws_wp_reconcile() {   # <app> <key id> <secret> <region> <mail domain> <bucket>
    local app="$1" kid="$2" sec="$3" reg="$4" md="$5" bk="$6" cfg tmp conflict rc=0 block
    # No wp-config.php and nothing to write in it: nothing to do (an app that
    # only moved its database, read from shared/.env).
    cfg=$(ocache_wp_config "$app") || { [[ -z "$md" && -z "$bk" ]] && return 0; error "No wp-config.php found for '${app}'"; return 1; }
    tmp=$(mktemp -d) || return 1
    if ! app_read "$app" "$cfg" > "${tmp}/cur" 2>/dev/null || [[ ! -s "${tmp}/cur" ]]; then
        rm -rf "$tmp"; error "Could not read ${cfg} as '${app}'"; return 1
    fi
    _aws_wp_strip "${tmp}/cur" > "${tmp}/base" || { rm -rf "$tmp"; error "Could not read ${cfg}"; return 1; }
    if [[ -z "$md" && -z "$bk" ]]; then
        cp "${tmp}/base" "${tmp}/new"
    else
        conflict=$(_aws_wp_conflict "${tmp}/base" "$([[ -n "$md" ]] && echo true || echo false)" "$([[ -n "$bk" ]] && echo true || echo false)")
        if [[ -n "$conflict" ]]; then
            rm -rf "$tmp"
            error "${cfg} defines ${conflict} itself — it would win over Cipi's lines. Remove it, then run the command again"
            return 1
        fi
        block=$(_aws_wp_block "$app" "$kid" "$sec" "$reg" "$md" "$bk") || { rm -rf "$tmp"; error "Unexpected key, region or bucket — nothing written"; return 1; }
        if ! OC_BLOCK="${block}"$'\n' _ocache_insert "${tmp}/base" "${tmp}/new"; then
            rm -rf "$tmp"
            error "${cfg} has neither \"That's all, stop editing!\" nor the line that loads wp-settings.php: Cipi does not know where to write"
            return 1
        fi
    fi
    if cmp -s "${tmp}/cur" "${tmp}/new"; then rm -rf "$tmp"; return 0; fi
    _ocache_config_write "$app" "$cfg" < "${tmp}/new" || rc=$?
    rm -rf "$tmp"
    case "$rc" in
        0) ;;
        2) error "${cfg} is not a plain file (a link?) — Cipi writes only the app's own file"; return 1 ;;
        3) error "php -l refused wp-config.php with Cipi's lines in it — nothing was changed"; return 1 ;;
        *) error "Could not write ${cfg} as '${app}' — nothing was changed"; return 1 ;;
    esac
    _ocache_fpm_refresh "$app"
}

# ── The app's IAM user ───────────────────────────────────────

_aws_user_name() { printf 'cipi-%s' "$1"; }

# The user, its policy and its key match what is attached: created when
# something is, deleted when nothing is.
_aws_user_sync() {   # <app>
    local app="$1" st md bk qs user acct region kid ks keys out k
    st=$(_aws_state "$app"); md=$(_aws_mail_domain "$st"); bk=$(_aws_bucket "$st")
    qs=$(jq -r 'if (.queues.attached // false) then (.queues.names // []) | join(",") else "" end' <<< "$st")
    user=$(_aws_user_name "$app"); acct=$(_aws_account); region=$(_aws_region)

    if [[ -z "$md" && -z "$bk" && -z "$qs" ]]; then
        [[ -n "$(jq -r '.user // empty' <<< "$st")" ]] || return 0
        step "Deleting the IAM user ${user} (nothing is attached any more)..."
        if _aws iam get-user --user-name "$user" >/dev/null 2>&1; then
            while IFS= read -r k; do
                [[ -n "$k" ]] && _aws_run "Delete access key" iam delete-access-key --user-name "$user" --access-key-id "$k" >/dev/null
            done < <(_aws iam list-access-keys --user-name "$user" 2>/dev/null | jq -r '.AccessKeyMetadata[].AccessKeyId')
            _aws iam delete-user-policy --user-name "$user" --policy-name "$AWS_APP_POLICY" >/dev/null 2>&1 || true
            _aws_run "Delete IAM user" iam delete-user --user-name "$user" >/dev/null || return 1
        fi
        _aws_state_update "$app" 'del(.user, .key_id, .key_secret)'
        return 0
    fi

    if ! _aws iam get-user --user-name "$user" >/dev/null 2>&1; then
        step "Creating the IAM user ${user}..."
        _aws_run "Create IAM user" iam create-user --user-name "$user" --path "$AWS_IAM_PATH" \
            --permissions-boundary "$(_aws_boundary_arn "$acct")" \
            --tags "Key=cipi:server,Value=$(hostname)" "Key=cipi:app,Value=${app}" >/dev/null || return 1
    fi
    _aws_run "Set the policy of ${user}" iam put-user-policy --user-name "$user" --policy-name "$AWS_APP_POLICY" \
        --policy-document "$(_aws_policy_app "$acct" "$region" "$md" "$bk" "$app" "$qs")" >/dev/null || return 1

    kid=$(jq -r '.key_id // empty' <<< "$st"); ks=$(jq -r '.key_secret // empty' <<< "$st")
    keys=$(_aws iam list-access-keys --user-name "$user" 2>/dev/null | jq -r '.AccessKeyMetadata[].AccessKeyId' || true)
    if [[ -z "$kid" || -z "$ks" ]] || ! grep -qxF "$kid" <<< "$keys"; then
        # Two keys at most per user: one that Cipi no longer knows the secret of goes.
        while IFS= read -r k; do
            [[ -n "$k" ]] && _aws iam delete-access-key --user-name "$user" --access-key-id "$k" >/dev/null 2>&1 || true
        done <<< "$keys"
        out=$(_aws_run "Create access key" iam create-access-key --user-name "$user") || return 1
        kid=$(jq -r '.AccessKey.AccessKeyId' <<< "$out"); ks=$(jq -r '.AccessKey.SecretAccessKey' <<< "$out")
        _aws_key_id_ok "$kid" && _aws_secret_ok "$ks" || { error "AWS returned an unexpected access key"; return 1; }
        _aws_state_update "$app" '.user = $u | .key_id = $k | .key_secret = $s' --arg u "$user" --arg k "$kid" --arg s "$ks"
        info "New access key ${kid} — AWS can take up to a minute before it works"
    fi
}

# The app made to use what is attached: .env or wp-config.php.
_aws_wire() {   # <app> [force]
    local app="$1" force="${2:-false}" t st md bk kid ks region q
    t=$(_aws_target "$app") || return 1
    st=$(_aws_state "$app"); md=$(_aws_mail_domain "$st"); bk=$(_aws_bucket "$st")
    kid=$(jq -r '.key_id // empty' <<< "$st"); ks=$(jq -r '.key_secret // empty' <<< "$st"); region=$(_aws_region)
    q=$([[ "$(jq -r '.queues.attached // false' <<< "$st")" == true ]] && echo true || echo false)
    if [[ "$t" == wp-config ]]; then
        _aws_wp_reconcile "$app" "$kid" "$ks" "$region" "$md" "$bk" || return 1
        # Cipi's own wp-config.php reads its database from shared/.env: written when
        # there is something for it (RDS), or kept in step when the file is there.
        if [[ "$(app_kind "$app")" == wordpress ]]; then
            local lines
            lines=$(_awsd_env_lines "$app" "$t" "$kid" "$ks")
            if [[ -n "$lines" || -f "$(_aws_env_file "$app")" ]]; then
                _aws_env_reconcile "$app" "$t" "$force" <<< "$lines" || return 1
            fi
        fi
    else
        { _aws_env_desired "$t" "$kid" "$ks" "$region" "$md" "$bk" "$q"
          _awsd_env_lines "$app" "$t" "$kid" "$ks"; } | _aws_env_reconcile "$app" "$t" "$force" || return 1
    fi
    return 0
}

# Before anything is created: will the wiring be refused?
_aws_precheck() {   # <app> <force> <mail|storage>
    local app="$1" force="$2" what="$3" t file k cur st cfg tmp conflict md bk
    t=$(_aws_target "$app") || return 1
    st=$(_aws_state "$app")
    if [[ "$t" == wp-config ]]; then
        md=$(_aws_mail_domain "$st"); bk=$(_aws_bucket "$st")
        [[ "$what" == mail ]] && md="x"
        [[ "$what" == storage ]] && bk="x"
        cfg=$(ocache_wp_config "$app") || { error "No wp-config.php found for '${app}'"; return 1; }
        tmp=$(mktemp -d) || return 1
        if ! app_read "$app" "$cfg" > "${tmp}/cur" 2>/dev/null || [[ ! -s "${tmp}/cur" ]]; then
            rm -rf "$tmp"; error "Could not read ${cfg} as '${app}'"; return 1
        fi
        _aws_wp_strip "${tmp}/cur" > "${tmp}/base"
        conflict=$(_aws_wp_conflict "${tmp}/base" "$([[ -n "$md" ]] && echo true || echo false)" "$([[ -n "$bk" ]] && echo true || echo false)")
        rm -rf "$tmp"
        if [[ -n "$conflict" ]]; then
            error "${cfg} defines ${conflict} itself — it would win over Cipi's lines. Remove it, then run the command again"
            return 1
        fi
        return 0
    fi
    [[ "$force" == true ]] && return 0
    file=$(_aws_env_file "$app")
    [[ -f "$file" ]] || { error "${file} not found"; return 1; }
    for k in AWS_ACCESS_KEY_ID AWS_BUCKET; do
        jq -e --arg k "$k" '(.env_keys // []) | index($k) != null' <<< "$st" >/dev/null 2>&1 && continue
        cur=$(_env_read_key "$file" "$k" 2>/dev/null || true)
        if [[ -n "$cur" ]]; then
            error "${file} already sets ${k}: the app uses AWS of its own. Cipi's would replace it — add --force to keep a copy (restored by off)"
            return 1
        fi
    done
    return 0
}

_aws_reload_note() {   # <app>
    case "$(_aws_target "$1" 2>/dev/null || true)" in
        laravel)   echo -e "  ${DIM}.env changed — a cached config keeps the old values until the next deploy or: php artisan config:clear${NC}" ;;
        symfony)   echo -e "  ${DIM}.env.local changed — read at the next request, or at the next deploy if the app runs composer dump-env${NC}" ;;
        wp-dotenv) echo -e "  ${DIM}.env changed — your config/application.php must define the plugin constants: sudo cipi aws doctor $1${NC}" ;;
        wp-config) echo -e "  ${DIM}Cipi's lines are in wp-config.php: the plugins read them at the next request${NC}" ;;
    esac
    return 0
}

# ── mail (SES) ───────────────────────────────────────────────

_aws_ses_identity() { _aws sesv2 get-email-identity --email-identity "$1" 2>/dev/null; }

_aws_mail_records() {   # <domain> <identity json>
    local d="$1" j="$2" t
    echo -e "  ${BOLD}DNS records (DKIM)${NC} — add them where ${d} is hosted:"
    while IFS= read -r t; do
        [[ -n "$t" ]] || continue
        printf "    CNAME  %-52s → %s\n" "${t}._domainkey.${d}" "${t}.dkim.amazonses.com"
    done < <(jq -r '.DkimAttributes.Tokens[]?' <<< "$j")
}

_aws_mail_show() {   # <app>
    local app="$1" st d j verified dkim acct sandbox quota
    st=$(_aws_state "$app"); d=$(jq -r '.mail.domain // empty' <<< "$st")
    if [[ -z "$d" ]]; then echo -e "  Mail (SES): ${DIM}off — sudo cipi aws mail ${app} on --domain=<domain>${NC}"; return 0; fi
    echo -e "  Mail (SES): ${CYAN}${d}${NC} $([[ "$(jq -r '.mail.attached // false' <<< "$st")" == true ]] && echo "${GREEN}attached${NC}" || echo "${YELLOW}detached${NC}")"
    if j=$(_aws_ses_identity "$d"); then
        verified=$(jq -r '.VerifiedForSendingStatus // false' <<< "$j"); dkim=$(jq -r '.DkimAttributes.Status // "NOT_STARTED"' <<< "$j")
        echo -e "    Verified for sending: $([[ "$verified" == true ]] && echo "${GREEN}yes${NC}" || echo "${YELLOW}not yet${NC}")   DKIM: ${dkim}"
        [[ "$verified" == true ]] || _aws_mail_records "$d" "$j"
    else
        warn "The SES identity ${d} was not found in $(_aws_region)"
    fi
    if acct=$(_aws sesv2 get-account 2>/dev/null); then
        sandbox=$(jq -r 'if .ProductionAccessEnabled then "no" else "yes" end' <<< "$acct")
        quota=$(jq -r '.SendQuota.Max24HourSend // 0 | floor' <<< "$acct")
        if [[ "$sandbox" == yes ]]; then
            echo -e "    ${YELLOW}SES sandbox${NC} in $(_aws_region): ${quota} messages a day, only to verified addresses"
            echo -e "    ${DIM}To leave it: SES console → Account dashboard → Request production access (once per region)${NC}"
        else
            echo -e "    Production access: ${GREEN}yes${NC} (${quota} messages a day)"
        fi
    fi
}

_aws_mail_on() {   # <app> --domain=<d> [--force]
    local app="$1"; shift
    unset ARG_domain ARG_force 2>/dev/null || true
    parse_args "$@"
    _aws_need_installed; _aws_need_app "$app"
    local d="${ARG_domain:-}" force="${ARG_force:-false}" st j created=false other
    st=$(_aws_state "$app")
    [[ -n "$d" ]] || d=$(jq -r '.mail.domain // empty' <<< "$st")
    [[ -n "$d" ]] || { error "Usage: sudo cipi aws mail ${app} on --domain=<domain>"; exit 1; }
    d=$(tr '[:upper:]' '[:lower:]' <<< "$d")
    _aws_domain_ok "$d" || { error "Invalid domain '${d}'"; exit 1; }
    _aws_domain_of_app "$app" "$d" || { error "'${d}' is not a domain of '${app}' nor a parent of one"; exit 1; }
    local cur; cur=$(jq -r '.mail.domain // empty' <<< "$st")
    if [[ -n "$cur" && "$cur" != "$d" ]]; then
        error "'${app}' sends as ${cur} already — sudo cipi aws mail ${app} destroy --confirm=${app} first"
        exit 1
    fi
    _aws_precheck "$app" "$force" mail || exit 1

    if j=$(_aws_ses_identity "$d"); then
        [[ "$(jq -r '.mail.created // false' <<< "$st")" == true ]] && created=true
        info "The SES identity ${d} exists already — used as it is"
    else
        other=$(vault_read apps.json | jq -r --arg d "$d" --arg a "$app" 'to_entries[] | select(.key != $a and (.value.aws.mail.domain // "") == $d) | .key' | head -1)
        [[ -z "$other" ]] || { error "'${other}' uses the identity ${d}, and it is gone from SES — sudo cipi aws status ${other}"; exit 1; }
        step "Creating the SES identity ${d}..."
        j=$(_aws_run "Create SES identity" sesv2 create-email-identity --email-identity "$d" \
            --tags "Key=cipi:server,Value=$(hostname)" "Key=cipi:app,Value=${app}") || exit 1
        created=true
    fi
    _aws_state_update "$app" '.mail = {domain: $d, attached: true, created: ($c == "true")}' --arg d "$d" --arg c "$created" || exit 1
    _aws_user_sync "$app" || exit 1
    _aws_wire "$app" "$force" || exit 1
    log_action "AWS MAIL ON: ${app} domain=${d}"
    success "'${app}' sends mail through SES as ${d}"
    _aws_reload_note "$app"
    j=$(_aws_ses_identity "$d" || echo '{}')
    [[ "$(jq -r '.VerifiedForSendingStatus // false' <<< "$j")" == true ]] || _aws_mail_records "$d" "$j"
    _aws_mail_show_sandbox_hint
}

_aws_mail_show_sandbox_hint() {
    local acct
    acct=$(_aws sesv2 get-account 2>/dev/null) || return 0
    [[ "$(jq -r '.ProductionAccessEnabled // false' <<< "$acct")" == true ]] && return 0
    echo -e "  ${YELLOW}SES is in its sandbox in $(_aws_region):${NC} only verified recipients, $(jq -r '.SendQuota.Max24HourSend // 0 | floor' <<< "$acct") a day."
    echo -e "  ${DIM}SES console → Account dashboard → Request production access (once per region)${NC}"
}

_aws_mail_off() {   # <app>
    local app="$1"
    _aws_need_installed; _aws_need_app "$app"
    local st; st=$(_aws_state "$app")
    if [[ -z "$(_aws_mail_domain "$st")" ]]; then info "Mail through SES is not attached to '${app}'"; return 0; fi
    _aws_state_update "$app" '.mail.attached = false' || exit 1
    _aws_wire "$app" true || exit 1
    _aws_user_sync "$app" || exit 1
    log_action "AWS MAIL OFF: ${app}"
    success "'${app}' no longer sends through SES — its earlier mail settings are back (the identity $(jq -r '.mail.domain' <<< "$st") stays)"
    _aws_reload_note "$app"
}

_aws_mail_destroy() {   # <app> --confirm=<app>
    local app="$1"; shift
    unset ARG_confirm 2>/dev/null || true
    parse_args "$@"
    _aws_refuse_panel "Deleting an SES identity"
    _aws_need_installed; _aws_need_app "$app"
    [[ "${ARG_confirm:-}" == "$app" ]] || { error "Deleting needs --confirm=${app}"; exit 1; }
    local st d created other
    st=$(_aws_state "$app"); d=$(jq -r '.mail.domain // empty' <<< "$st"); created=$(jq -r '.mail.created // false' <<< "$st")
    [[ -n "$d" ]] || { info "'${app}' has no SES identity"; return 0; }
    [[ -z "$(_aws_mail_domain "$st")" ]] || _aws_mail_off "$app"
    other=$(vault_read apps.json | jq -r --arg d "$d" --arg a "$app" 'to_entries[] | select(.key != $a and (.value.aws.mail.domain // "") == $d) | .key' | head -1)
    if [[ "$created" == true && -z "$other" ]]; then
        step "Deleting the SES identity ${d}..."
        _aws sesv2 delete-email-identity --email-identity "$d" >/dev/null 2>&1 || warn "SES did not delete ${d} (already gone?)"
    else
        info "The identity ${d} is kept: $([[ -n "$other" ]] && echo "'${other}' uses it" || echo "Cipi did not create it")"
    fi
    _aws_state_update "$app" 'del(.mail)' || exit 1
    log_action "AWS MAIL DESTROY: ${app} domain=${d}"
    success "Mail through SES removed from '${app}'"
}

_aws_mail_cmd() {   # <app> [on|off|status|destroy] …
    local app="${1:-}" sub="${2:-status}"
    [[ -n "$app" ]] || { error "Usage: sudo cipi aws mail <app> on --domain=<domain> | off | status | destroy --confirm=<app>"; exit 1; }
    shift; [[ $# -gt 0 ]] && shift
    case "$sub" in
        on)        _aws_mail_on "$app" "$@" ;;
        off)       _aws_mail_off "$app" ;;
        status|verify)
            _aws_need_installed; _aws_need_app "$app"
            if [[ " $* " == *" --json "* ]]; then _aws_mail_json "$app"; else _aws_mail_show "$app"; fi ;;
        destroy)   _aws_mail_destroy "$app" "$@" ;;
        *) error "Unknown: sudo cipi aws mail <app> ${sub}"; exit 1 ;;
    esac
}

# ── storage (S3) ─────────────────────────────────────────────

_aws_bucket_policy() {   # <bucket> [prefix…] — HTTPS only; the prefixes readable by anyone
    local bk="$1"; shift
    printf '%s\n' "$@" | jq -R -s -c --arg bk "$bk" '
      split("\n") | map(select(. != "")) as $p |
      {Version: "2012-10-17",
       Statement: ([
         {Sid: "HttpsOnly", Effect: "Deny", Principal: "*", Action: "s3:*",
          Resource: [("arn:aws:s3:::" + $bk), ("arn:aws:s3:::" + $bk + "/*")],
          Condition: {Bool: {"aws:SecureTransport": "false"}}}
       ] + (if ($p | length) == 0 then [] else [
         {Sid: "PublicRead", Effect: "Allow", Principal: "*", Action: "s3:GetObject",
          Resource: [$p[] | "arn:aws:s3:::" + $bk + "/" + . + "*"]}
       ] end))}'
}

_aws_bucket_create() {   # <app> <bucket>
    local app="$1" bk="$2" region; region=$(_aws_region)
    step "Creating the bucket ${bk} (${region})..."
    if [[ "$region" == us-east-1 ]]; then
        _aws_run "Create bucket" s3api create-bucket --bucket "$bk" >/dev/null || return 1
    else
        _aws_run "Create bucket" s3api create-bucket --bucket "$bk" \
            --create-bucket-configuration "LocationConstraint=${region}" >/dev/null || return 1
    fi
    _aws_run "Tag bucket" s3api put-bucket-tagging --bucket "$bk" \
        --tagging "TagSet=[{Key=cipi:server,Value=$(hostname)},{Key=cipi:app,Value=${app}}]" >/dev/null || return 1
    _aws_run "Object ownership" s3api put-bucket-ownership-controls --bucket "$bk" \
        --ownership-controls 'Rules=[{ObjectOwnership=BucketOwnerEnforced}]' >/dev/null || return 1
    _aws_run "Versioning" s3api put-bucket-versioning --bucket "$bk" --versioning-configuration Status=Enabled >/dev/null || return 1
    _aws_run "Lifecycle" s3api put-bucket-lifecycle-configuration --bucket "$bk" --lifecycle-configuration \
        '{"Rules":[{"ID":"cipi-old-versions","Status":"Enabled","Filter":{"Prefix":""},"NoncurrentVersionExpiration":{"NoncurrentDays":30},"AbortIncompleteMultipartUpload":{"DaysAfterInitiation":7}}]}' >/dev/null || return 1
}

# Public access as the prefixes ask: opened before the policy that needs it,
# closed after the policy that no longer does.
_aws_bucket_public() {   # <bucket> [prefix…]
    local bk="$1"; shift
    local closed='BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true'
    local open='BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=false,RestrictPublicBuckets=false'
    if [[ $# -gt 0 ]]; then
        _aws_run "Public access settings" s3api put-public-access-block --bucket "$bk" --public-access-block-configuration "$open" >/dev/null || return 1
        _aws_run "Bucket policy (if the account blocks public access, allow it for this bucket in the S3 console)" \
            s3api put-bucket-policy --bucket "$bk" --policy "$(_aws_bucket_policy "$bk" "$@")" >/dev/null || return 1
    else
        _aws_run "Bucket policy" s3api put-bucket-policy --bucket "$bk" --policy "$(_aws_bucket_policy "$bk")" >/dev/null || return 1
        _aws_run "Public access settings" s3api put-public-access-block --bucket "$bk" --public-access-block-configuration "$closed" >/dev/null || return 1
    fi
}

_aws_storage_on() {   # <app> [--public=a/,b/|none] [--force]
    local app="$1"; shift
    unset ARG_public ARG_force 2>/dev/null || true
    parse_args "$@"
    _aws_need_installed; _aws_need_app "$app"
    local force="${ARG_force:-false}" st bk p created=false
    local -a pub=()
    st=$(_aws_state "$app")
    if [[ -n "${ARG_public+x}" ]]; then
        if [[ "${ARG_public}" != none && -n "${ARG_public}" ]]; then
            IFS=',' read -r -a pub <<< "$ARG_public"
        fi
    else
        mapfile -t pub < <(jq -r '(.storage.public // [])[]' <<< "$st")
    fi
    for p in "${pub[@]}"; do
        _aws_prefix_ok "$p" || { error "Invalid public prefix '${p}' — relative, ending with / (avatars/, media/public/)"; exit 1; }
    done
    (( ${#pub[@]} <= 10 )) || { error "At most 10 public prefixes"; exit 1; }
    _aws_precheck "$app" "$force" storage || exit 1

    bk=$(jq -r '.storage.bucket // empty' <<< "$st")
    [[ "$(jq -r '.storage.created // false' <<< "$st")" == true ]] && created=true
    if [[ -z "$bk" ]]; then
        bk="cipi-${app}-$(openssl rand -hex 4)"
        _aws_bucket_ok "$bk" || { error "Could not name a bucket for '${app}'"; exit 1; }
        _aws_bucket_create "$app" "$bk" || exit 1
        created=true
    elif ! _aws s3api head-bucket --bucket "$bk" >/dev/null 2>&1; then
        error "The bucket ${bk} of '${app}' is gone or not reachable — sudo cipi aws status ${app}"
        exit 1
    fi
    _aws_state_update "$app" '.storage = {bucket: $b, public: $p, attached: true, created: ($c == "true")}' \
        --arg b "$bk" --argjson p "$(printf '%s\n' "${pub[@]}" | jq -R -s -c 'split("\n") | map(select(. != ""))')" --arg c "$created" || exit 1
    _aws_bucket_public "$bk" "${pub[@]}" || exit 1
    _aws_user_sync "$app" || exit 1
    _aws_wire "$app" "$force" || exit 1
    log_action "AWS STORAGE ON: ${app} bucket=${bk} public=$(IFS=,; echo "${pub[*]}")"
    success "'${app}' stores its files in s3://${bk}$([[ ${#pub[@]} -gt 0 ]] && echo " — public: $(IFS=,; echo "${pub[*]}")")"
    _aws_reload_note "$app"
    echo -e "  ${DIM}Existing files: sudo cipi aws storage ${app} sync --from=<folder in ~/shared> [--to=<prefix>]${NC}"
}

_aws_storage_off() {   # <app>
    local app="$1"
    _aws_need_installed; _aws_need_app "$app"
    local st; st=$(_aws_state "$app")
    if [[ -z "$(_aws_bucket "$st")" ]]; then info "S3 is not attached to '${app}'"; return 0; fi
    _aws_state_update "$app" '.storage.attached = false' || exit 1
    _aws_wire "$app" true || exit 1
    _aws_user_sync "$app" || exit 1
    log_action "AWS STORAGE OFF: ${app}"
    success "'${app}' is back on its local disk — the bucket $(jq -r '.storage.bucket' <<< "$st") and its files stay"
    _aws_reload_note "$app"
}

_aws_storage_sync() {   # <app> --from=<dir in shared/> [--to=<prefix>]
    local app="$1"; shift
    unset ARG_from ARG_to 2>/dev/null || true
    parse_args "$@"
    _aws_need_installed; _aws_need_app "$app"
    local st bk from="${ARG_from:-}" to="${ARG_to:-}" shared src
    st=$(_aws_state "$app"); bk=$(_aws_bucket "$st")
    [[ -n "$bk" ]] || { error "S3 is not attached to '${app}' — sudo cipi aws storage ${app} on"; exit 1; }
    if [[ -z "$from" && "$(_aws_target "$app")" == wp-config && "$(app_kind "$app")" == wordpress ]]; then
        from="wp-content/uploads"; [[ -n "$to" ]] || to="wp-content/uploads/"
    fi
    [[ -n "$from" ]] || { error "Usage: sudo cipi aws storage ${app} sync --from=<folder in ~/shared> [--to=<prefix>]"; exit 1; }
    [[ "$from" != /* && "$from" != *..* ]] || { error "--from is a folder inside ~/shared, without .."; exit 1; }
    [[ -z "$to" ]] || _aws_prefix_ok "$to" || { error "Invalid --to '${to}' — relative, ending with /"; exit 1; }
    shared="/home/${app}/shared"
    src=$(realpath -e -- "${shared}/${from}" 2>/dev/null) || { error "${shared}/${from} not found"; exit 1; }
    [[ "$src" == "$shared"/* && -d "$src" ]] || { error "${from} is not a folder inside ${shared}"; exit 1; }
    step "Copying ${src} to s3://${bk}/${to} (nothing is deleted on either side)..."
    _aws s3 sync "$src" "s3://${bk}/${to}" --only-show-errors --no-follow-symlinks || { error "The copy did not finish — run it again to resume"; exit 1; }
    log_action "AWS STORAGE SYNC: ${app} ${from} -> s3://${bk}/${to}"
    success "Copied to s3://${bk}/${to}"
}

_aws_storage_show() {   # <app>
    local app="$1" st bk
    st=$(_aws_state "$app"); bk=$(jq -r '.storage.bucket // empty' <<< "$st")
    if [[ -z "$bk" ]]; then echo -e "  Storage (S3): ${DIM}off — sudo cipi aws storage ${app} on${NC}"; return 0; fi
    echo -e "  Storage (S3): ${CYAN}s3://${bk}${NC} $([[ "$(jq -r '.storage.attached // false' <<< "$st")" == true ]] && echo "${GREEN}attached${NC}" || echo "${YELLOW}detached${NC}")"
    echo -e "    Public prefixes: $(jq -r '(.storage.public // []) | if length == 0 then "none" else join(", ") end' <<< "$st")"
}

_aws_storage_destroy() {   # <app> --confirm=<app>
    local app="$1"; shift
    unset ARG_confirm 2>/dev/null || true
    parse_args "$@"
    _aws_refuse_panel "Deleting a bucket"
    _aws_need_installed; _aws_need_app "$app"
    [[ "${ARG_confirm:-}" == "$app" ]] || { error "Deleting needs --confirm=${app}"; exit 1; }
    local st bk created n
    st=$(_aws_state "$app"); bk=$(jq -r '.storage.bucket // empty' <<< "$st"); created=$(jq -r '.storage.created // false' <<< "$st")
    [[ -n "$bk" ]] || { info "'${app}' has no bucket"; return 0; }
    if [[ "$created" == true ]] && _aws s3api head-bucket --bucket "$bk" >/dev/null 2>&1; then
        n=$(_aws s3api list-object-versions --bucket "$bk" --max-items 1 2>/dev/null | jq '((.Versions // []) + (.DeleteMarkers // [])) | length' || echo 1)
        if [[ "$n" != 0 ]]; then
            error "s3://${bk} is not empty (files or old versions) — empty it in the S3 console (Empty), then run this again"
            exit 1
        fi
    fi
    [[ -z "$(_aws_bucket "$st")" ]] || _aws_storage_off "$app"
    if [[ "$created" == true ]]; then
        step "Deleting the bucket ${bk}..."
        _aws s3api delete-bucket --bucket "$bk" >/dev/null 2>&1 || warn "S3 did not delete ${bk} (already gone?)"
    fi
    _aws_state_update "$app" 'del(.storage)' || exit 1
    log_action "AWS STORAGE DESTROY: ${app} bucket=${bk}"
    success "S3 removed from '${app}'"
}

_aws_storage_cmd() {   # <app> [on|off|sync|status|destroy] …
    local app="${1:-}" sub="${2:-status}"
    [[ -n "$app" ]] || { error "Usage: sudo cipi aws storage <app> on [--public=a/,b/] | off | sync --from=<dir> | status | destroy --confirm=<app>"; exit 1; }
    shift; [[ $# -gt 0 ]] && shift
    case "$sub" in
        on)        _aws_storage_on "$app" "$@" ;;
        off)       _aws_storage_off "$app" ;;
        sync)      _aws_storage_sync "$app" "$@" ;;
        status)
            _aws_need_installed; _aws_need_app "$app"
            if [[ " $* " == *" --json "* ]]; then _aws_state "$app" | jq '.storage // null'; else _aws_storage_show "$app"; fi ;;
        destroy)   _aws_storage_destroy "$app" "$@" ;;
        *) error "Unknown: sudo cipi aws storage <app> ${sub}"; exit 1 ;;
    esac
}

# ── keys ─────────────────────────────────────────────────────

_aws_keys_cmd() {   # <app> rotate
    local app="${1:-}" sub="${2:-}"
    [[ -n "$app" && "$sub" == rotate ]] || { error "Usage: sudo cipi aws keys <app> rotate"; exit 1; }
    _aws_need_installed; _aws_need_app "$app"
    local st old user out kid ks
    st=$(_aws_state "$app"); old=$(jq -r '.key_id // empty' <<< "$st"); user=$(_aws_user_name "$app")
    [[ -n "$old" ]] || { error "'${app}' has no AWS access key (nothing is attached)"; exit 1; }
    out=$(_aws_run "Create access key" iam create-access-key --user-name "$user") || exit 1
    kid=$(jq -r '.AccessKey.AccessKeyId' <<< "$out"); ks=$(jq -r '.AccessKey.SecretAccessKey' <<< "$out")
    _aws_key_id_ok "$kid" && _aws_secret_ok "$ks" || { error "AWS returned an unexpected access key"; exit 1; }
    _aws_state_update "$app" '.key_id = $k | .key_secret = $s' --arg k "$kid" --arg s "$ks" || exit 1
    _aws_wire "$app" true || exit 1
    _aws_run "Delete the old access key" iam delete-access-key --user-name "$user" --access-key-id "$old" >/dev/null || exit 1
    log_action "AWS KEYS ROTATE: ${app} ${old} -> ${kid}"
    success "New access key ${kid} for '${app}'; ${old} deleted — AWS can take up to a minute before the new one works"
    _aws_reload_note "$app"
}

# ── status / doctor ──────────────────────────────────────────

# The mail of an app as JSON — what Cipi keeps, and what SES says now — or null.
_aws_mail_json() {   # <app>
    local app="$1" st d j acct
    st=$(_aws_state "$app"); d=$(jq -r '.mail.domain // empty' <<< "$st")
    if [[ -z "$d" ]]; then echo null; return 0; fi
    j=$(_aws_ses_identity "$d" || echo '{}')
    acct=$(_aws sesv2 get-account 2>/dev/null || echo '{}')
    jq -n --argjson m "$(jq -c '.mail' <<< "$st")" --argjson j "$j" --argjson a "$acct" '
      $m + {
        found: ($j | has("IdentityType")),
        verified: ($j.VerifiedForSendingStatus // false),
        dkim_status: ($j.DkimAttributes.Status // null),
        records: [($j.DkimAttributes.Tokens // [])[] | {type: "CNAME", name: (. + "._domainkey." + $m.domain), value: (. + ".dkim.amazonses.com")}],
        sandbox: (if ($a | has("ProductionAccessEnabled")) then ($a.ProductionAccessEnabled | not) else null end),
        max_24h: (if ($a.SendQuota.Max24HourSend // null) == null then null else ($a.SendQuota.Max24HourSend | floor) end)
      }'
}

# Everything about one app, as JSON. Never the secret, never what .env held.
_aws_app_json() {   # <app>
    local app="$1" st
    st=$(_aws_state "$app")
    _awsd_libs
    jq -n --arg a "$app" --arg t "$(_aws_target "$app" 2>/dev/null || echo unsupported)" --arg r "$(_aws_region)" \
          --argjson st "$st" --argjson mail "$(_aws_mail_json "$app")" \
          --argjson db "$(_awsd_db_json "$app")" --argjson cache "$(_awsd_cache_json "$app")" \
          --argjson queues "$(_awsd_queues_json "$app")" '
      {app: $a, target: $t, region: $r, user: ($st.user // null), key_id: ($st.key_id // null),
       mail: $mail, storage: ($st.storage // null), database: $db, cache: $cache, queues: $queues}'
}

_aws_server_json() {
    local c doc ec2=false guard=false apps
    c=$(_aws_cfg)
    doc=$(_aws_identity_doc 2>/dev/null || echo '{}')
    [[ "$(jq -r '.accountId // empty' <<< "$doc")" != "" ]] && ec2=true
    if _aws_installed && _aws_guard_effective; then guard=true; fi
    apps=$(vault_read apps.json | jq -c '[to_entries[] | select((.value.aws.mail // null) != null or (.value.aws.storage // null) != null
            or (.value.aws.database // null) != null or (.value.aws.cache // null) != null or (.value.aws.queues // null) != null)
        | {app: .key, mail: (.value.aws.mail.domain // null), mail_attached: (.value.aws.mail.attached // false),
           bucket: (.value.aws.storage.bucket // null), storage_attached: (.value.aws.storage.attached // false),
           database: (.value.aws.database.instance // null), database_attached: (.value.aws.database.attached // false),
           cache: (.value.aws.cache.instance // null), cache_attached: (.value.aws.cache.attached // false),
           queues: (.value.aws.queues.names // null), queues_attached: (.value.aws.queues.attached // false)}]')
    local data='{"network":null,"instances":[]}'
    _aws_installed && data=$(_awsd_instances_json 2>/dev/null || echo "$data")
    jq -n --argjson c "$c" --argjson d "$doc" --argjson ec2 "$ec2" --argjson guard "$guard" --argjson apps "$apps" \
          --arg b "$AWS_BOUNDARY" --arg role "$AWS_ROLE_NAME" --argjson data "$data" '
      {installed: (($c.account // "") != ""), ec2: $ec2,
       account: ($c.account // $d.accountId // null), region: ($c.region // $d.region // null),
       role: ($c.role // null), installed_at: ($c.installed_at // null), guard: $guard,
       boundary_policy: $b, suggested_role: $role, apps: $apps,
       instances: $data.instances, network: $data.network}'
}

_aws_status() {   # [<app>] [--json]
    local app="" a
    for a in "$@"; do [[ "$a" == --* ]] || app="$a"; done
    unset ARG_json 2>/dev/null || true
    parse_args "$@"
    local json="${ARG_json:-false}"
    if [[ -n "$app" ]]; then
        _aws_need_installed; _aws_need_app "$app"
        if [[ "$json" == true ]]; then _aws_app_json "$app"; return 0; fi
        echo -e "\n${BOLD}AWS — ${app}${NC}  ${DIM}($(_aws_target "$app"), $(_aws_region))${NC}"
        local st; st=$(_aws_state "$app")
        echo -e "  IAM user: $(jq -r '.user // "none"' <<< "$st")   access key: $(jq -r '.key_id // "none"' <<< "$st")"
        _aws_mail_show "$app"
        _aws_storage_show "$app"
        _awsd_libs
        if _awsd_kind "$app" >/dev/null 2>&1; then
            _awsd_db_show "$app"
            [[ "$(_awsd_kind "$app")" == wordpress ]] || { _awsd_cache_show "$app"; _awsd_queues_show "$app"; }
        fi
        echo ""
        return 0
    fi
    if [[ "$json" == true ]]; then _aws_server_json; return 0; fi
    if ! _aws_installed; then
        echo -e "  AWS: ${DIM}not set up — sudo cipi aws policy, then sudo cipi aws install${NC}"
        return 0
    fi
    local c; c=$(_aws_cfg)
    echo -e "\n${BOLD}AWS${NC}"
    echo -e "  Account $(jq -r .account <<< "$c") · region $(jq -r .region <<< "$c") · role $(jq -r .role <<< "$c")"
    if _aws_guard_effective; then echo -e "  Metadata guard: ${GREEN}on${NC} (only root uses the role)"
    else echo -e "  Metadata guard: ${RED}not working${NC} — sudo cipi aws install puts it back"; fi
    local apps; apps=$(_aws_apps_with_resources)
    if [[ -z "$apps" ]]; then echo -e "  Apps: ${DIM}none yet${NC}"; else
        while IFS= read -r a; do
            local st; st=$(_aws_state "$a")
            printf "  %-20s mail: %-24s storage: %-26s database: %-22s cache: %-22s queues: %s\n" "$a" \
                "$(jq -r '.mail.domain // "-"' <<< "$st")" "$(jq -r '.storage.bucket // "-"' <<< "$st")" \
                "$(jq -r '.database.instance // "-"' <<< "$st")" "$(jq -r '.cache.instance // "-"' <<< "$st")" \
                "$(jq -r '(.queues.names // []) | if length == 0 then "-" else join(",") end' <<< "$st")"
        done <<< "$apps"
    fi
    local n; n=$(_awsd_cfg | jq '(.instances // {}) | length')
    [[ "$n" == 0 ]] || echo -e "  Instances: ${n} (RDS, ElastiCache) — sudo cipi aws instances"
    echo ""
}

# What the code of an app still needs. Checks are "ok", "fail", "warn" or
# "info"; with --json: {app, target, ok, checks: [{status, item, hint}]}.
_aws_doctor() {   # <app> [--json]
    local app="" a
    for a in "$@"; do [[ "$a" == --* ]] || app="$a"; done
    unset ARG_json 2>/dev/null || true
    parse_args "$@"
    [[ -n "$app" ]] || { error "Usage: sudo cipi aws doctor <app> [--json]"; exit 1; }
    _aws_need_installed; _aws_need_app "$app"
    local t st md bk lock rel p plugins s
    local -a C=()
    _chk() { C+=("${1}"$'\t'"${2}"$'\t'"${3:-}"); }
    t=$(_aws_target "$app"); st=$(_aws_state "$app"); md=$(_aws_mail_domain "$st"); bk=$(_aws_bucket "$st")
    rel="/home/${app}/current"
    [[ -d "$rel" ]] || rel="/home/${app}/htdocs"
    lock="${rel}/composer.lock"
    _has_pkg() { [[ -f "$lock" ]] && jq -e --arg p "$1" '[(.packages // [])[].name] | index($p) != null' "$lock" >/dev/null 2>&1; }
    _need_pkg() {   # <package> <why>
        if _has_pkg "$1"; then _chk ok "$1"; else _chk fail "$1" "$2: composer require $1"; fi
    }
    if _aws_guard_effective; then _chk ok "metadata guard on"; else _chk fail "metadata guard not working" "sudo cipi aws install"; fi
    [[ -n "$md" || -n "$bk" || "$(jq -r '[.database.attached, .cache.attached, .queues.attached] | any' <<< "$st")" == true ]] \
        || _chk info "nothing attached" "sudo cipi aws mail ${app} on --domain=…, sudo cipi aws storage ${app} on, sudo cipi aws database|cache|queues ${app} on"
    case "$t" in
        laravel)
            [[ -z "$md" ]] || _need_pkg aws/aws-sdk-php "Laravel's SES mailer"
            [[ -z "$bk" ]] || _need_pkg league/flysystem-aws-s3-v3 "Laravel's s3 disk"
            [[ -z "$bk" ]] || _chk info "Cipi buckets have ACLs off" "public files are the ones under the public prefixes, not 'public' visibility" ;;
        symfony)
            [[ -z "$md" ]] || _need_pkg symfony/amazon-mailer "MAILER_DSN=ses+api://…"
            if [[ -n "$bk" ]]; then
                _need_pkg league/flysystem-aws-s3-v3 "a Flysystem S3 storage"
                _chk info "Flysystem S3 adapter" "point it at %env(AWS_BUCKET)% and %env(AWS_DEFAULT_REGION)%, with AWS_ACCESS_KEY_ID / AWS_SECRET_ACCESS_KEY"
            fi ;;
        wp-dotenv|wp-config)
            plugins=""
            for p in "${rel}/wp-content/plugins" "${rel}/web/app/plugins" "${rel}/public/content/plugins"; do
                [[ -d "$p" ]] && plugins="$p" && break
            done
            _wp_plugin() {   # <slug…> <name>
                local name="${!#}" s found=false
                for s in "${@:1:$#-1}"; do [[ -n "$plugins" && -d "${plugins}/${s}" ]] && found=true; done
                if [[ "$found" == true ]]; then _chk ok "$name"; else _chk fail "$name" "install and activate it (commit it to the repository)"; fi
            }
            [[ -z "$md" ]] || _wp_plugin wp-ses wp-offload-ses "WP Offload SES (Lite or full)"
            [[ -z "$bk" ]] || _wp_plugin amazon-s3-and-cloudfront amazon-s3-and-cloudfront-pro "WP Offload Media (Lite or full)"
            if [[ "$t" == wp-dotenv ]]; then
                if [[ -n "$md" ]]; then
                    _chk info "config/application.php" "Config::define('WPOSES_AWS_ACCESS_KEY_ID', env('AWS_ACCESS_KEY_ID'));"
                    _chk info "config/application.php" "Config::define('WPOSES_AWS_SECRET_ACCESS_KEY', env('AWS_SECRET_ACCESS_KEY'));"
                fi
                [[ -z "$bk" ]] || _chk info "config/application.php" "Config::define('AS3CF_SETTINGS', serialize(['provider' => 'aws', 'access-key-id' => env('AWS_ACCESS_KEY_ID'), 'secret-access-key' => env('AWS_SECRET_ACCESS_KEY'), 'bucket' => env('AWS_BUCKET'), 'region' => env('AWS_DEFAULT_REGION')]));"
            fi
            [[ -z "$md" ]] || _chk info "WP Offload SES region" "choose $(_aws_region) in its settings" ;;
    esac
    if [[ -n "$md" ]]; then
        local j; j=$(_aws_ses_identity "$md" || echo '{}')
        if [[ "$(jq -r '.VerifiedForSendingStatus // false' <<< "$j")" == true ]]; then _chk ok "${md} verified in SES"
        else _chk fail "${md} not verified yet" "add the DKIM records: sudo cipi aws mail ${app}"; fi
    fi
    if [[ "$t" == laravel && -f "${rel}/bootstrap/cache/config.php" ]]; then
        _chk warn "config is cached" "the new .env values apply after the next deploy or php artisan config:clear"
    fi
    _awsd_libs
    local dbi ci qn php
    dbi=$(jq -r 'if (.database.attached // false) then .database.instance else "" end' <<< "$st")
    ci=$(jq -r 'if (.cache.attached // false) then .cache.instance else "" end' <<< "$st")
    qn=$(_awsd_q_names "$st")
    php=$(app_get "$app" php)
    if [[ -n "$dbi" ]]; then
        if _awsd_sql "$dbi" "$(jq -r .database.name <<< "$st")" "SELECT 1" "$(jq -r .database.user <<< "$st")" "$(jq -r .database.password <<< "$st")" >/dev/null 2>&1; then
            _chk ok "database on RDS answers (${dbi})"
        else
            _chk fail "database on RDS does not answer (${dbi})" "sudo cipi aws instances; the security group lets in this server only"
        fi
    elif [[ "$(jq -r '.database.pending // false' <<< "$st")" == true ]]; then
        _chk warn "waiting for the RDS instance $(jq -r .database.instance <<< "$st")" "sudo cipi aws database ${app} on finishes the move"
    fi
    if [[ -n "$ci" ]]; then
        case "$t" in
            laravel)
                if [[ -n "$php" ]] && ! "/usr/bin/php${php}" -m 2>/dev/null | grep -qix redis && ! _has_pkg predis/predis; then
                    _chk fail "PHP ${php} has no redis extension" "Cipi installs it with each PHP, once the repository has it for ${php}: sudo cipi php upgrade — or composer require predis/predis (REDIS_CLIENT=predis)"
                else
                    _chk ok "a Redis client for PHP"
                fi
                [[ "$(jq -r '.cache.prefix // ""' <<< "$st")" == "" ]] || _chk info "keys under $(jq -r .cache.prefix <<< "$st")" "on a shared cache php artisan cache:clear is refused: it would empty the other apps' keys too" ;;
        esac
        if command -v valkey-cli >/dev/null 2>&1 || command -v redis-cli >/dev/null 2>&1; then
            local cli i; cli=$(command -v valkey-cli || command -v redis-cli); i=$(_awsd_inst "$ci")
            if REDISCLI_AUTH="$(jq -r .cache.password <<< "$st")" timeout 10 "$cli" --tls -h "$(jq -r .endpoint <<< "$i")" -p "$(jq -r .port <<< "$i")" \
                   --user "$(jq -r .cache.user <<< "$st")" --no-auth-warning PING 2>/dev/null | grep -q PONG; then
                _chk ok "cache on ElastiCache answers (${ci})"
            else
                _chk fail "cache on ElastiCache does not answer (${ci})" "sudo cipi aws instances"
            fi
        fi
    fi
    if [[ -n "$qn" ]]; then
        case "$t" in
            laravel) _need_pkg aws/aws-sdk-php "Laravel's sqs queue connection" ;;
            symfony) _need_pkg symfony/amazon-sqs-messenger "Messenger's SQS transport" ;;
        esac
    fi

    if [[ "${ARG_json:-false}" == true ]]; then
        printf '%s\n' "${C[@]}" | jq -R -s --arg a "$app" --arg t "$t" '
          split("\n") | map(select(. != "") | split("\t") | {status: .[0], item: .[1], hint: (.[2] // "")}) as $c
          | {app: $a, target: $t, ok: ([$c[] | select(.status == "fail")] | length == 0), checks: $c}'
        return 0
    fi
    echo -e "\n${BOLD}AWS doctor — ${app}${NC} ${DIM}(${t})${NC}"
    local fails=0 line item hint
    for line in "${C[@]}"; do
        IFS=$'\t' read -r s item hint <<< "$line"
        case "$s" in
            ok)   echo -e "  ${GREEN}✓${NC} ${item}" ;;
            fail) echo -e "  ${RED}✗${NC} ${item}$([[ -n "$hint" ]] && echo " — ${hint}")"; fails=$((fails + 1)) ;;
            warn) echo -e "  ${YELLOW}!${NC} ${item}$([[ -n "$hint" ]] && echo " — ${hint}")" ;;
            *)    echo -e "  ${DIM}•${NC} ${item}$([[ -n "$hint" ]] && echo ": ${hint}")" ;;
        esac
    done
    echo ""
    if (( fails == 0 )); then success "Nothing missing"; else warn "Some things are missing (above)"; fi
    return 0
}

# ── cipi.yml (called by lib/yml.sh) ──────────────────────────

# Plan the aws: section — mail and storage. Appends to _YML_ACTIONS and
# _YML_BLOCKERS. Actions: "aws-mail|on:<domain>|…", "aws-mail|off:|…",
# "aws-storage|on:<p1,p2>|…", "aws-storage|off:|…".
_aws_yml_plan() {   # <app> <aws json>
    local app="$1" want="$2" st cur_md cur_bk want_md has_storage want_pub cur_pub
    if ! _aws_installed; then
        _YML_BLOCKERS+=("aws: is declared, but AWS is not set up on this server — run: sudo cipi aws install")
        return 0
    fi
    _aws_libs
    if ! _aws_target "$app" >/dev/null 2>&1; then
        _YML_BLOCKERS+=("aws: is declared, but '${app}' is a $(app_kind "$app") app — SES and S3 are wired into Laravel, Symfony and WordPress apps")
        return 0
    fi
    st=$(_aws_state "$app"); cur_md=$(_aws_mail_domain "$st"); cur_bk=$(_aws_bucket "$st")

    want_md=$(jq -r '.mail.domain // empty' <<< "$want")
    if [[ -n "$want_md" ]]; then
        if [[ "$want_md" != "$cur_md" ]]; then
            if ! _aws_domain_of_app "$app" "$want_md"; then
                _YML_BLOCKERS+=("aws.mail.domain '${want_md}' is not a domain of '${app}' nor a parent of one")
            elif [[ -n "$(jq -r '.mail.domain // empty' <<< "$st")" && "$(jq -r '.mail.domain' <<< "$st")" != "$want_md" ]]; then
                _YML_BLOCKERS+=("aws.mail.domain: '${app}' has the SES identity $(jq -r '.mail.domain' <<< "$st") — sudo cipi aws mail ${app} destroy --confirm=${app} first")
            else
                _YML_ACTIONS+=("aws-mail|on:${want_md}|AWS SES: send mail as ${want_md}")
            fi
        fi
    elif [[ -n "$cur_md" ]]; then
        _YML_ACTIONS+=("aws-mail|off:|AWS SES: detach (the identity ${cur_md} is kept)")
    fi

    has_storage=$(jq -r 'has("storage") and .storage != null' <<< "$want")
    if [[ "$has_storage" == true ]]; then
        want_pub=$(jq -r '(.storage.public // []) | join(",")' <<< "$want")
        cur_pub=$(jq -r '(.storage.public // []) | join(",")' <<< "$st")
        if [[ -z "$cur_bk" || "$want_pub" != "$cur_pub" ]]; then
            _YML_ACTIONS+=("aws-storage|on:${want_pub}|AWS S3: $([[ -z "$cur_bk" ]] && echo "attach a bucket" || echo "update ${cur_bk}")${want_pub:+, public: ${want_pub}}")
        fi
    elif [[ -n "$cur_bk" ]]; then
        _YML_ACTIONS+=("aws-storage|off:|AWS S3: detach (the bucket ${cur_bk} and its files are kept)")
    fi
    _awsd_libs
    _awsd_yml_plan "$app" "$want" "${ARG_auto:-false}"
    return 0
}

_aws_yml_apply() {   # <app> <aws-mail|aws-storage> <on:…|off:>
    local app="$1" kind="$2" op="${3%%:*}" arg="${3#*:}"
    case "${kind}:${op}" in
        aws-mail:on)     _aws_mail_on "$app" "--domain=${arg}" ;;
        aws-mail:off)    _aws_mail_off "$app" ;;
        aws-storage:on)  _aws_storage_on "$app" "--public=${arg:-none}" ;;
        aws-storage:off) _aws_storage_off "$app" ;;
        aws-database:*|aws-cache:*|aws-queues:*) _awsd_libs; _awsd_yml_apply "$app" "$kind" "$3" ;;
        *) error "Unknown aws action ${kind} ${op}"; return 1 ;;
    esac
}

# ── Entry point ──────────────────────────────────────────────

aws_command() {
    local sub="${1:-status}"
    [[ $# -gt 0 ]] && shift
    case "$sub" in
        policy)    _aws_policy_cmd "$@" ;;
        install)   _aws_install "$@" ;;
        uninstall) _aws_uninstall ;;
        status)    _aws_status "$@" ;;
        doctor)    _aws_doctor "$@" ;;
        mail)      _aws_mail_cmd "$@" ;;
        storage)   _aws_storage_cmd "$@" ;;
        keys)      _aws_keys_cmd "$@" ;;
        database|db) _awsd_db_cmd "$@" ;;
        cache)     _awsd_cache_cmd "$@" ;;
        queues)    _awsd_queues_cmd "$@" ;;
        instances) _awsd_instances_cmd "$@" ;;
        *) error "Unknown command: cipi aws ${sub} — sudo cipi aws help"; exit 1 ;;
    esac
}

# RDS, ElastiCache and SQS. An `if`: the last command of a sourced file is
# what `source` returns.
# shellcheck source=/dev/null
if [[ -f "${CIPI_LIB}/aws-data.sh" ]]; then source "${CIPI_LIB}/aws-data.sh"; fi
