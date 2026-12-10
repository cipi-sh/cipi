# RFC 0001 — AWS managed resources and Lambda execution

| | |
|---|---|
| Status | Draft — phase 1 (SES, S3) shipped in 5.30.0 (#621); `serverless:` offload and primary in 5.31.0 (§17); RDS, ElastiCache and SQS (phases 2 and 3) implemented for 5.32.0 (§18) |
| Author | Andrea Pollastri |
| Created | 2026-12-10 |
| Repositories | cipi-sh/cipi, cipi-sh/api, cipi-sh/gui, cipi-sh/sdk, cipi-sh/cli, cipi-sh/website |

## 1. Summary

This RFC adds two **independent, opt-in** sections to `cipi.yml`:

- **`aws:`** turns on managed AWS services for an app: **RDS** (database), **ElastiCache** (Valkey), **SQS** (queues), **SES** (mail) and **S3** (storage). Cipi provisions them inside the server's VPC, grants access through the EC2 instance role, and wires them into **Laravel**, **Symfony** and **WordPress** by writing the environment those frameworks already read.
- **`serverless:`** runs part (`offload`) or all (`primary`) of a Laravel app's HTTP traffic, and selected queues, on **AWS Lambda**, using Bref's PHP runtimes. The EC2 server keeps the state: database, cache, scheduler, Reverb and migrations.

Both sections are **AWS-only by design**, are reconciled by the existing `sudo cipi yml plan|apply`, and are exposed in the CLI, REST API, PHP SDK, cipi-cli and the panel.

```yaml
version: 1

aws:
  mail:
    domain: myapp.com
  storage:
    public: [avatars/]
  queues:
    - queue: default
    - queue: pdf
      visibility: 1800

serverless:
  mode: offload
  web:
    memory: 1024
    timeout: 120
    concurrency: 20
  offload:
    routes: [/pdf/, /exports/]
  queues:
    - queue: pdf
      timeout: 300
      concurrency: 5
```

## 2. Motivation

- Teams that outgrow one server choose today between a bigger server, a hand-written Bref `serverless.yml` plus an AWS setup to operate, or a managed platform. Laravel Vapor stopped accepting new sign-ups on 23 September 2026. Bref is the remaining open-source path to Lambda, and it is AWS-only and configured by hand (Bref Cloud adds a paid dashboard on top).
- The common need is rarely "move everything to Lambda". It is: absorb CPU-heavy or bursty routes (PDF generation, exports, image processing, slow third-party or AI calls, webhook storms); run preview branches without spending server RAM; use managed mail, storage, queues and databases without leaving the Cipi workflow.
- Cipi already has what this builds on: a fail-closed `cipi.yml` with `plan`/`apply`/`auto`, per-environment `cipi-<env>.yml` files, zero-downtime releases, preview branches, prefix proxies, notifications, S3 backups and an AWS connector in the panel.

## 3. Goals

1. **Declarative and reversible.** Everything is in `cipi.yml`; `plan` shows the change before it happens; every step has a way back (`detach`, `failback`, `--rollback`, `disable`).
2. **No AWS YAML written by hand.** Cipi generates what Bref needs; `sudo cipi serverless eject` hands it over to plain Bref at any time.
3. **No long-lived AWS keys on the server where it can be avoided.** The EC2 instance profile is the default credential.
4. **Data is never deleted by editing a file.** Removing a data resource from `cipi.yml` detaches it; deleting it takes an explicit command and a confirmation.
5. **Same deploy pipeline.** Push to deploy, health checks, notifications and rollback keep working, now covering Lambda too.
6. **Parity across interfaces.** Every capability is available from CLI, API, SDK, cipi-cli and GUI, and is documented on cipi.sh with examples.

## 4. Non-goals

- **Other providers.** Google Cloud Run, Scaleway, Azure Container Apps and Fly.io were evaluated (one OCI image plus AWS Lambda Web Adapter would run on all of them) and dropped: every provider is an adapter to maintain forever.
- **Lambda, RDS or ElastiCache for servers outside AWS.** They need the same VPC. SQS, SES and S3 do work from any server with IAM user keys; that is supported only as a fallback (§9).
- Kubernetes/EKS, Aurora, OpenSearch.
- WebSockets on Lambda (Reverb stays on EC2).
- WordPress and custom PHP apps on Lambda. WordPress is in scope for `aws:` resources only.

## 5. Architecture

```
                         ┌──────────────────── VPC (one region) ─────────────────────┐
  offload:  users ──► nginx on EC2 ──(/pdf/, /exports/)──► Lambda web (Bref FPM)      │
                         │                                                            │
  primary:  users ──► CloudFront ──► API Gateway ──► Lambda web (Bref FPM)            │
                         │   └─ /build/* ──► S3                                       │
                         │                                                            │
                         │  EC2 · Cipi server                Lambda queue workers     │
                         │   releases · scheduler · Reverb    (SQS event sources)     │
                         │   migrations · artisan             Lambda artisan          │
                         │   MariaDB/Postgres · Valkey  ─or─  RDS · ElastiCache       │
                         └────────────────────────────────────────────────────────────┘
                           Regional services: SQS · SES · S3 · SSM Parameter Store
```

The EC2 server always receives every release, as it does today. It runs migrations, the scheduler, artisan, Reverb and any Redis/Horizon workers, and it is the fallback target if Lambda has to be turned off.

## 6. Prerequisites and onboarding

### 6.1 Server

- A Cipi server on **EC2**, in the region where the resources and functions will live (for example `eu-south-1`, Milan). Lightsail runs in its own managed VPC, reachable only through peering, and is not supported for `serverless:`, RDS or ElastiCache.
- An **IAM role attached to the instance**. Cipi prints the policy; the role is created and attached once, in the AWS console:

```bash
sudo cipi aws policy > cipi-aws-policy.json
# IAM → Roles → Create role → trusted entity: EC2 → attach the policy → name it cipi-server
# EC2 → the instance → Actions → Security → Modify IAM role → cipi-server
```

The policy is scoped to resources named `cipi-*` (and `*-cipi-*` for SQS, see §7.3) and tagged `cipi:server=<server>`.

### 6.2 `sudo cipi aws install`

```bash
sudo cipi aws install
```

```
✓ Identity: role cipi-server (instance profile)
✓ Region eu-south-1 · VPC vpc-0a1b2c · private IP 10.0.1.12
✓ AWS CLI installed
✓ Security group cipi-srv1-resources created (ingress only from this server)
✓ Settings saved in /etc/cipi/aws.json
```

It installs the AWS CLI, checks the identity (`aws sts get-caller-identity`) and the `cipi-app-boundary` policy, reads region and account from instance metadata (IMDSv2), adds the **metadata guard** (§9) and stores the result. Later phases add the VPC, subnets and security groups the resources need. Nothing billable is created at this step.

`serverless:` needs more networking; that is done on the first `sudo cipi serverless enable` (§8.5).

## 7. `aws:` — managed resources

### 7.1 Schema

```yaml
aws:
  database:                     # RDS
    engine: mariadb             # mariadb | pgsql (same names as `databases:`)
    class: db.t4g.small         # any RDS instance class
    storage: 20                 # GB, 20–1000; storage autoscaling is on
    multi_az: false
    proxy: auto                 # auto | on | off — RDS Proxy; auto = on when serverless is enabled
    migrate: true               # on the first apply, copy the app's local database
  cache:                        # ElastiCache
    engine: valkey
    session: true               # also move sessions (logs every user out once)
  queues:                       # SQS, each with a dead-letter queue
    - queue: default
    - queue: pdf
      visibility: 1800          # seconds; default 6 × the longest worker timeout
  mail:                         # SES
    domain: myapp.com           # one of the app's domains or a parent of one
  storage:                      # S3
    public: [avatars/]          # prefixes readable by anyone; everything else private
```

Validation follows the existing fail-closed rules of `lib/yml.sh`: unknown keys, values out of range and unsupported YAML are errors. Like the rest of the file, both sections use indented keys; flow sequences (`[a, b]`) are allowed, flow mappings (`{…}`) are not. The top-level allowlist gains `aws` and `serverless`; the file stays `version: 1` (the change is additive). A server running an older Cipi rejects a file using these keys, and `plan` says so.

Per-environment files work as today: `cipi-staging.yml` and `cipi-production.yml` declare their own resources, and resource names include the environment.

### 7.2 What `sudo cipi yml apply` does

1. **Plan.** `plan` lists every resource to create, change, detach or leave alone, and marks the ones with a fixed monthly cost (RDS, RDS Proxy, ElastiCache). SQS, SES and S3 are pay-per-use.
2. **Create** inside the VPC, with security groups that accept only the Cipi server (and the Lambda security group, if `serverless:` is on).
3. **Grant** the instance role access to exactly these resources.
4. **Store secrets.** The RDS master password is generated and kept in SSM Parameter Store; Cipi creates the app's own database user and keeps its password in the Cipi vault.
5. **Wire** the app (§7.4) by writing its environment: the `.env` for Laravel, Symfony and WordPress Bedrock; the environment read by Cipi's `wp-config.php` in `shared/` for classic WordPress.
6. **Migrate** data when asked (`database.migrate`, `sudo cipi aws storage sync`).
7. **Check** each resource (connect to the database, reach the cache, read and write the bucket and the queues) and send the usual notification.

`sudo cipi yml auto <app> on` keeps working: after a successful deploy, resource changes in the file are applied.

### 7.3 Naming and tags

- Resources are named `cipi-<app>-<env>-<resource>` (for example `cipi-myapp-production-db`).
- **SQS** queues are named `<queue>-cipi-<app>-<env>` (for example `pdf-cipi-myapp-production`), so that Laravel resolves `onQueue('pdf')` through `SQS_PREFIX` and `SQS_SUFFIX` with no code change.
- Every resource is tagged `cipi:server`, `cipi:app`, `cipi:env`. `status`, the panel and `destroy` rely on the tags, never on name guessing alone.

### 7.4 Wiring per framework

Each app gets **an IAM user of its own** (§9) and its access key is written where the framework reads it: `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY` and `AWS_DEFAULT_REGION` in `.env` for Laravel, Symfony and Bedrock; Cipi's lines in `wp-config.php` for classic WordPress. Every key Cipi sets keeps its earlier value, restored when the resource is detached; keys an app already uses for AWS of its own are not replaced without `--force`.

| Resource | Laravel | Symfony | WordPress |
|---|---|---|---|
| RDS | `DB_CONNECTION`, `DB_HOST`, `DB_PORT`, `DB_DATABASE`, `DB_USERNAME`, `DB_PASSWORD` | `DATABASE_URL` | `DB_HOST`, `DB_NAME`, `DB_USER`, `DB_PASSWORD` |
| ElastiCache | `REDIS_HOST`, `REDIS_PORT`, `REDIS_SCHEME=tls`, `CACHE_STORE=redis`, `SESSION_DRIVER=redis` (if `session: true`) | `REDIS_URL=rediss://…` | Redis Object Cache: `WP_REDIS_HOST`, `WP_REDIS_PORT`, `WP_REDIS_SCHEME=tls` |
| SQS | `QUEUE_CONNECTION=sqs` (if `default` is declared), `SQS_PREFIX`, `SQS_QUEUE`, `SQS_SUFFIX`, `AWS_DEFAULT_REGION` | `MESSENGER_TRANSPORT_DSN` (default queue) and `SQS_<QUEUE>_DSN` per queue, as queue URLs | not applicable — WordPress has no queue system |
| SES | `MAIL_MAILER=ses` | `MAILER_DSN=ses+api://KEY:SECRET@default?region=…` (secret percent-encoded) | WP Offload SES with `WPOSES_AWS_ACCESS_KEY_ID` / `WPOSES_AWS_SECRET_ACCESS_KEY` |
| S3 | `FILESYSTEM_DISK=s3`, `AWS_BUCKET` | `AWS_BUCKET` for a Flysystem S3 storage | WP Offload Media with `AS3CF_SETTINGS` (`provider: aws`, access keys, bucket, region) |

Cipi never edits `composer.json` or the repository. `sudo cipi aws doctor <app>` lists what the code still needs:

- Laravel: `aws/aws-sdk-php` (SQS, SES), `league/flysystem-aws-s3-v3` (S3).
- Symfony: `symfony/amazon-sqs-messenger`, `symfony/amazon-mailer`, `league/flysystem-aws-s3-v3`; `auto_setup: false` on SQS transports, since Cipi creates the queues.
- WordPress: the Redis Object Cache, WP Offload SES Lite and WP Offload Media Lite plugins (committed to the repository, or required through Composer with Bedrock).

### 7.5 Per-resource behaviour

**RDS**

- `sudo cipi aws db migrate <app>` puts the app in maintenance, dumps the local database, restores it on RDS, switches the environment and brings the app back. Downtime grows with the database size; very large databases are out of scope (AWS DMS).
- The local database is left untouched, so `sudo cipi aws db migrate <app> --rollback` switches back immediately. Writes made on RDS after the switch are not copied back; the command says so and asks for confirmation.
- Deletion protection is on. Cipi backup profiles keep working (they dump from RDS); RDS automated backups are on as well.
- **RDS Proxy** pools connections and lets Lambda authenticate with its IAM role. It supports RDS for MariaDB, MySQL and PostgreSQL, and it cannot front a self-managed MariaDB on EC2. This is the reason to move the database to RDS before using `serverless: { mode: primary }` under real load.
- TLS to RDS uses the AWS CA bundle, installed by Cipi.

**ElastiCache**

- Valkey, reachable only from inside the VPC, with TLS in transit.
- Horizon keeps working (it is still Redis).
- `session: true` moves sessions too: every user is logged out once, and `plan` warns about it.

**SQS**

- Each queue gets a dead-letter queue. Visibility timeout defaults to six times the longest worker timeout attached to it.
- Workers on EC2: a queue listed both in `aws.queues` and in `workers.queues` runs `queue:work sqs --queue=<queue>` with the processes set there.
- Workers on Lambda: see §8.10. A queue cannot have both EC2 processes and a Lambda worker; `plan` rejects it.
- Horizon only works with Redis: with `workers.horizon: true`, moving a Horizon-managed queue to SQS is rejected by `plan`.
- Laravel's `later()` on SQS cannot delay more than 15 minutes.

**SES**

- `sudo cipi aws mail verify <app>` creates the domain identity and its DKIM records. With the Cloudflare connector Cipi writes them; otherwise it prints them.
- New accounts start in the **sandbox**, separately for each region: up to 200 messages a day and only to verified addresses. `sudo cipi aws mail production <app>` prepares the request to leave it (`aws sesv2 put-account-details --production-access-enabled …`) after asking for the use case. AWS sends a first answer within a day; approval is not guaranteed, and Cipi reports the state in `status`.
- Bounces and complaints go through an SES configuration set and SNS to the Cipi webhook, and from there to `cipi notification`. The same verified domain can serve Cipi's own `ses` notification channel.
- **Symfony:** the DSN carries the app user's access key and secret, the format the official bridge documents.

**S3**

- One bucket per app and environment, versioning on, public access blocked except the `public:` prefixes.
- `sudo cipi aws storage sync <app>` copies existing files (`storage/app/public`, Symfony's upload directory, `wp-content/uploads`) to the bucket.
- The bucket can be added as a Cipi backup destination with one command.

### 7.6 Data safety

- Removing `database:` or `storage:` from `cipi.yml` **detaches** the resource: the app is rewired to local services, the resource stays. This deliberately differs from keys such as `app.aliases`, where removing an entry removes it.
- `sudo cipi aws destroy <app> <resource> --confirm=<app>` is the only way to delete data. RDS takes a final snapshot first; S3 refuses unless the bucket is empty or `--purge` is given.
- `cipi.yml` never holds secrets. Passwords live in SSM Parameter Store and the Cipi vault; IAM user keys, when unavoidable, only in the app's environment.

### 7.7 Commands

```bash
sudo cipi aws policy                                   # print the IAM policy for the instance role
sudo cipi aws install                                  # once per server
sudo cipi aws status [<app>]                           # resources, state, monthly fixed cost
sudo cipi aws doctor <app>                             # missing packages, plugins, config
sudo cipi aws db migrate <app> [--rollback]
sudo cipi aws mail verify <app>
sudo cipi aws mail production <app>
sudo cipi aws storage sync <app>
sudo cipi aws detach <app> <database|cache|queues|mail|storage>
sudo cipi aws destroy <app> <database|cache|queues|mail|storage> --confirm=<app>
sudo cipi aws uninstall                                # refuses while resources are attached
```

## 8. `serverless:` — Lambda execution

### 8.1 Modes

| | `offload` | `primary` |
|---|---|---|
| Who receives traffic | nginx on EC2 | CloudFront → API Gateway → Lambda |
| What runs on Lambda | the prefixes in `offload.routes` | everything except `primary.routes_vps` |
| Bandwidth on EC2 | all of it | almost none |
| Constraints on the code | only for the routes moved | the whole app |
| Request timeout | up to 15 minutes (Function URL) | about 30 seconds (API Gateway) |
| Way back | remove the prefix | `sudo cipi serverless failback` (DNS back to EC2) |

`previews: true` (§8.9) can be combined with either mode.

### 8.2 Runtime

- **`bref`** (default and only runtime in the first phases). Bref publishes runtimes for PHP 8.2 to 8.5 (`php-8x-fpm`, `php-8x`, `php-8x-console`); `cipi.yml` accepts 8.3 to 8.6, so apps on **8.3, 8.4 and 8.5** can use it.
- **`container`** (later phase): a FrankenPHP image with AWS Lambda Web Adapter, which does nothing outside Lambda. It covers PHP 8.6, extensions Bref does not ship, and Laravel Go/Rust apps.

The app needs `bref/bref`, `bref/laravel-bridge` and `bref/secrets-loader`, and should trim the AWS SDK to the services it uses (keeping `Sqs`) to stay under Lambda's 250 MB package limit. Cipi generates `serverless.yml`; `php artisan vendor:publish --tag=serverless-config` is not needed.

### 8.3 Schema

```yaml
serverless:
  mode: offload                 # offload | primary
  runtime: bref                 # bref | container (later phase)
  previews: false               # true: preview branches run on Lambda
  web:
    memory: 1024                # MB, 128–10240
    timeout: 120                # seconds; offload ≤ 900, primary ≤ 28
    concurrency: 20             # reserved concurrency: a hard cap that protects the database
  offload:                      # only with mode: offload
    routes: [/pdf/, /exports/]
  primary:                      # only with mode: primary
    assets: [build, favicon.ico, robots.txt]   # published to S3, served by CloudFront
    routes_vps: [/exports/]     # prefixes CloudFront sends back to nginx on EC2
  queues:                       # Lambda workers for queues declared in aws.queues
    - queue: pdf
      timeout: 300
      concurrency: 5
```

Rules checked by the validator: `offload:` and `primary:` only with the matching mode; every `serverless.queues[].queue` must exist in `aws.queues` and must not have EC2 processes in `workers.queues`; `app.php` must be a version the chosen runtime supports.

### 8.4 Generated `serverless.yml`

Cipi writes `.cipi/serverless.yml` into the release (not into the repository) and deploys it with **osls**, the maintained fork of Serverless Framework v3 (a drop-in replacement for v3), plus Bref's plugin. Serverless Framework v4 is not used because of its licensing. Node is already on Cipi servers for asset builds.

```yaml
# .cipi/serverless.yml — generated by Cipi, do not edit
service: cipi-myapp
provider:
  name: aws
  region: eu-south-1
  stage: production
  environment:
    APP_KEY: bref-ssm:/cipi/myapp/production/APP_KEY
    DB_HOST: 10.0.1.12
    DB_PASSWORD: bref-ssm:/cipi/myapp/production/DB_PASSWORD
    SESSION_DRIVER: redis
    CACHE_STORE: redis
    LOG_CHANNEL: stderr
  vpc:
    securityGroupIds: [sg-cipi-myapp-lambda]
    subnetIds: [subnet-cipi-a, subnet-cipi-b]
plugins:
  - ./vendor/bref/bref
functions:
  web:
    handler: public/index.php
    runtime: php-85-fpm
    timeout: 120
    memorySize: 1024
    reservedConcurrency: 20
    url:
      authorizer: aws_iam        # offload: only the server can call it
  artisan:
    handler: artisan
    runtime: php-85-console
  queue-pdf:
    handler: Bref\LaravelBridge\Queue\QueueHandler
    runtime: php-85
    timeout: 300
    reservedConcurrency: 5
    environment:
      SQS_QUEUE: https://sqs.eu-south-1.amazonaws.com/123456789012/pdf-cipi-myapp-production
    events:
      - sqs:
          arn: arn:aws:sqs:eu-south-1:123456789012:pdf-cipi-myapp-production
          batchSize: 1
```

SQS queues are created by `aws:`, not by the serverless stack, so they survive `serverless disable` and are shared with EC2 workers. No `serverless-lift` dependency.

`sudo cipi serverless eject <app>` writes this file into the repository with comments, so the app can continue with plain Bref (`serverless deploy` or Bref Cloud).

### 8.5 Networking

On the first `sudo cipi serverless enable` Cipi:

- installs osls;
- creates two **private subnets** for Lambda in two availability zones, and a security group `cipi-<app>-lambda`;
- makes the local MariaDB/Postgres and Valkey listen on the private IP as well, accepting connections only from that security group, and grants the app's database user from the Lambda subnets;
- sets up outbound internet access, which Lambda inside a VPC does not have by default (needed for Stripe, SMTP and any external API):

| `--nat=` | What | Cost |
|---|---|---|
| `instance` (default) | the Cipi server acts as NAT for the private subnets | none extra; traffic goes through the server |
| `gateway` | AWS NAT Gateway | fixed hourly cost plus data |
| `none` | VPC endpoints for SQS, S3, SSM only | the app must not call external services |

### 8.6 Secrets

`sudo cipi serverless env sync <app>` copies the app's environment to **SSM Parameter Store** as SecureString parameters under `/cipi/<app>/<env>/`. Functions receive `bref-ssm:` references, which `bref/secrets-loader` resolves at cold start. Two reasons: secrets do not appear in the Lambda console, and Lambda caps the total size of a function's environment variables at 4 KB, which a Laravel `.env` reaches quickly. `env.required` in `cipi.yml` is checked before syncing. Only non-secret overrides (`SESSION_DRIVER`, `CACHE_STORE`, `LOG_CHANNEL`) are plain values.

### 8.7 Offload routing

Cipi adds, per prefix, an nginx location that proxies to a local signing proxy (SigV4, using the instance role) in front of the Function URL. The Function URL uses IAM auth, so it is not reachable from the internet, and the app needs no middleware.

```nginx
location /pdf/ {
    proxy_pass http://127.0.0.1:8090;        # signing proxy → Function URL
    proxy_set_header X-Forwarded-Host  $host;
    proxy_set_header X-Forwarded-Proto $scheme;
    proxy_set_header X-Forwarded-For   $proxy_add_x_forwarded_for;
    proxy_read_timeout 130s;                 # always above web.timeout
}
```

Requirements, all checked by `doctor`:

- sessions and cache on Valkey **on EC2 too** (otherwise users logged in on EC2 are anonymous on Lambda routes);
- routes moved to Lambda do not read or write the local disk (Lambda only has a temporary `/tmp`);
- `trustProxies` configured, so `url()` and redirects keep the app's host.

### 8.8 Primary mode

- **Entry:** CloudFront with two origins — S3 for `primary.assets`, API Gateway (HTTP API) for the rest — and a third origin, nginx on EC2, for `primary.routes_vps`. Bref serves only the assets listed in `config/bref.php`, which is why assets go to S3.
- **Certificates:** ACM, validated through DNS.
- **Limits Cipi checks or documents:** about 30 seconds per request (API Gateway), about 6 MB per synchronous request or response (large uploads go straight to S3 with signed URLs — Livewire's temporary upload disk and Filament file fields set to S3; large downloads become signed S3 redirects), cold starts after idle periods, real client IP and host from CloudFront.
- **Cutover and failback:**

```bash
sudo cipi serverless doctor <app> --mode=primary   # must pass with no errors
sudo cipi yml apply <app>                          # stack, certificate, temporary *.cloudfront.net URL
sudo cipi serverless cutover <app>                 # lower TTL, move DNS to CloudFront
sudo cipi serverless failback <app>                # DNS back to EC2; the release there is always current
```

With the Cloudflare connector, `cutover`/`failback` update the records; otherwise they print them.

- **Database:** primary mode scales PHP, not the database. Under real load use `aws.database` with RDS Proxy (§7.5).

### 8.9 Previews

With `previews: true`, `sudo cipi preview create <app> <branch>` deploys the branch as its own stage (`preview-<branch>`), and deleting the preview runs `serverless remove`. An idle preview costs almost nothing. Basic auth, when enabled on the app, is applied to preview routes too, so that crawlers do not keep waking them up. Preview databases follow the existing preview database modes.

### 8.10 Queue workers on Lambda

Each queue in `serverless.queues` becomes a function with Bref's `QueueHandler` and an SQS event source: queues are processed in parallel and each scales on its own, up to `concurrency`. Retries and failed jobs follow Laravel's semantics, not SQS's redrive (Bref's integration does not use SQS retries); the dead-letter queue is a safety net for poison messages. Job timeouts are capped at 15 minutes.

### 8.11 Deploy pipeline and rollback

Today: build → swap → `yml apply` (if auto) → `deploy.post` → health check → notification. With `serverless:`:

1. build on EC2 (Composer, Node build);
2. swap the release on EC2 and run migrations (`deploy.post`), exactly as today;
3. package for Lambda (production dependencies, no `node_modules`, no tests);
4. `osls deploy` (Bref enables the faster direct deployment method);
5. health check on the Lambda side (`/up` through the Function URL or CloudFront);
6. notification.

`sudo cipi deploy <app> --rollback` rolls back EC2 and redeploys the previous release (already kept by `keep_releases`) to Lambda. Migrations must stay backward compatible (expand, then contract), as for zero-downtime deploys today: for a short time old Lambda code meets the new schema.

### 8.12 `doctor`

`sudo cipi serverless doctor <app> [--mode=primary]` checks:

- Bref packages installed and the AWS SDK trimmed; estimated package size under 250 MB;
- PHP version supported by the runtime;
- `SESSION_DRIVER` and `CACHE_STORE` not on `file`; `DB_CONNECTION` not `sqlite`;
- writes to the local disk in moved routes (best effort: `Storage::disk('local')`, `storage_path()`);
- queue job timeouts within 15 minutes; `trustProxies` configured;
- in primary mode: Livewire/Filament upload disks, assets list, Reverb host on a subdomain served by EC2.

### 8.13 Commands

```bash
sudo cipi serverless enable <app> [--nat=instance|gateway|none]
sudo cipi serverless disable <app>          # removes the stack and the nginx rules; the app runs fully on EC2
sudo cipi serverless doctor <app> [--mode=primary]
sudo cipi serverless env sync <app>
sudo cipi serverless status <app>
sudo cipi serverless logs <app> <web|artisan|queue-NAME> [--follow] [--since=1h]
sudo cipi serverless run <app> -- artisan queue:retry all
sudo cipi serverless cutover <app>
sudo cipi serverless failback <app>
sudo cipi serverless eject <app>
```

## 9. IAM and credentials

- **The instance role is Cipi's, never the apps'.** With several apps on one server, a shared role would let any app — or a WordPress plugin — read its credentials from the metadata endpoint and reach the other apps' resources. `sudo cipi aws install` therefore adds a UFW rule that lets only root reach `169.254.169.254` (and `fd00:ec2::254`), and checks it with a real request made as another user.
- **One IAM user per app**, `cipi-<app>` under the path `/cipi/`, with an inline policy naming only its own identity and bucket (later: its queues, parameters and RDS Proxy). Its secret is kept in the Cipi vault and written only where the framework reads it.
- **A boundary the server cannot cross.** The role may create users only with the `cipi-app-boundary` permissions boundary, created by the account owner, and is denied removing or changing it: even root on the server cannot give an app more than the boundary allows.
- **Least privilege for the role:** S3 only on `cipi-*` buckets, IAM only on `/cipi/` users; `sudo cipi aws policy` prints both policies so they can be reviewed before they are created.
- **Lambda (later phases):** each app's functions get an execution role limited to the same resources.
- CloudWatch log groups are created with a retention period (default 14 days) so logs do not grow without limit.

## 10. Interfaces

- **CLI:** the commands in §7.7 and §8.13, with completion and `--help` like every other command.
- **API and SDK:** endpoints mirroring each command, following the existing API conventions; long operations (RDS creation, migrations, cutover) are asynchronous jobs with status polling.
- **cipi-cli:** the same operations through the API.
- **GUI:**
  - *Connections → AWS*: role check, region and VPC, install/uninstall, monthly fixed-cost summary.
  - App page, *AWS* tab: resources with state, migrate/verify/sync/detach actions, DNS records to add.
  - App page, *Serverless* tab: mode, functions, concurrency, recent errors, logs, env sync, cutover/failback.
- **Docs on cipi.sh:** a page per section with complete examples for Laravel, Symfony and WordPress; all commands written as `sudo cipi …`; no version references.
- **Tests:** a `tests/verify-*.sh` script per phase, as for every release.

## 11. Costs and guardrails

- `plan` and `status` show which resources have a fixed monthly cost (RDS, RDS Proxy, ElastiCache, NAT Gateway, provisioned concurrency) and which are pay-per-use (Lambda, API Gateway, SQS, SES, S3, CloudWatch).
- `concurrency` is mandatory for web functions: it caps cost spikes and database connections together.
- Optional: an AWS Budgets alert created by `sudo cipi aws install --budget=<amount>` (§15).

## 12. Risks

| Risk | Mitigation |
|---|---|
| Latency between Lambda and the database | Same VPC and region only; no cross-provider setups |
| Database connections exhausted by Lambda scale-out | `concurrency` cap; RDS Proxy with `aws.database`; ProxySQL/PgBouncer for local databases |
| Lambda in VPC without internet | NAT choice at `serverless enable`, default `instance` |
| SES sandbox blocks real mail | `status` shows sandbox state; `mail production` guides the request |
| Data loss through config edits | Detach on removal; `destroy` with confirmation and final snapshot |
| osls is a community fork | `eject` gives plain Bref; a later phase can deploy code updates through the AWS API directly (versions and aliases) |
| AWS changes (limits, APIs) | Every limit used is documented in one place in the docs and checked by `doctor` |
| Maintenance load | AWS only; resources limited to five services; each phase ships with a verify script |

## 13. Alternatives considered

- **Multi-provider serverless** (one OCI image with FrankenPHP and AWS Lambda Web Adapter, adapters for Cloud Run, Scaleway, Azure, Fly.io). Technically sound; rejected for maintenance cost.
- **Serverless Framework v4.** Rejected: licensing. osls keeps the v3 format Bref documents.
- **Direct AWS API instead of `serverless.yml`.** Faster code-only deploys and no Node dependency, but more code to own. Kept as a later optimisation; `serverless.yml` keeps `eject` trivial.
- **OpenTofu for resources.** Good state management, but another tool on every server. `aws:` resources are few and tagged; the AWS CLI and stored state in `/etc/cipi/aws.json` are enough. To revisit if the resource list grows.
- **Bref Cloud integration.** Paid, and it links the AWS account to a third party. Users who prefer it can `eject`.

## 14. Rollout plan

Each phase ships CLI, API, SDK, cipi-cli, GUI, docs and a verify script.

1. `cipi aws policy|install|status|doctor`, **SES** and **S3** — no fixed costs, no risky migration; Laravel, Symfony, WordPress.
2. **SQS**, with EC2 workers on SQS.
3. **ElastiCache** and **RDS**, with `db migrate`, detach and destroy.
4. `serverless:` **offload** and Lambda queue workers (Laravel).
5. **Previews** on Lambda.
6. **Primary** mode: CloudFront, assets on S3, cutover and failback, RDS Proxy.
7. **`runtime: container`** (PHP 8.6, Laravel Go/Rust) and Symfony on Lambda.

## 15. Open questions

1. ~~Symfony mailer without keys~~ — resolved: apps use their own IAM user's keys (§9), the DSN format the bridge documents.
2. ~~Signing proxy for Function URLs~~ — resolved (§17.1): a minimal proxy of Cipi's own (Python standard library) that calls the Invoke API, so the app's `Authorization` header arrives; CloudFront with OAC was rejected because it requires the client to sign POST bodies.
3. ~~NAT on the Cipi server~~ — resolved: the default, documented, with `--nat=gateway` for those who want outbound traffic off the server.
4. `aws.database.engine`: add `mysql` alongside `mariadb` and `pgsql`?
5. Budget alerts: on by default, opt-in, or out of scope?
6. Name of the panel tabs and whether *AWS* and *Serverless* should be one tab.
7. Should `aws:` resources be shareable between apps on the same server (one bucket or one RDS instance for several apps), or strictly one per app and environment?

## 16. References

- Bref documentation: https://bref.sh/docs — runtimes, Laravel, queues, secrets, deployment
- Bref secrets loader: https://github.com/brefphp/secrets-loader
- osls: https://www.npmjs.com/package/osls
- AWS Lambda Web Adapter: https://github.com/aws/aws-lambda-web-adapter
- Lambda environment variables: https://docs.aws.amazon.com/lambda/latest/dg/configuration-envvars.html
- RDS Proxy: https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/rds-proxy.html
- SES sandbox: https://docs.aws.amazon.com/ses/latest/dg/request-production-access.html
- Symfony Mailer (Amazon SES): https://symfony.com/doc/current/mailer.html
- Symfony Messenger with SQS on Lambda (Bref): https://bref.sh/docs/symfony/messenger
- WP Offload Media, IAM roles: https://deliciousbrains.com/wp-offload-s3/doc/iam-roles/
- WP Offload SES, IAM roles: https://deliciousbrains.com/wp-offload-ses/doc/iam-roles/

## 17. Implementation notes — `serverless:` (5.31.0)

What was built for offload and primary mode, and where it departs from §8. The departures come from reading Bref 3, `bref/laravel-bridge` 3 and the AWS APIs closely; each one keeps the security model of phase 1 (the instance role is root's, every IAM principal Cipi creates carries the boundary).

### 17.1 Departures from §8

| §8 said | Built | Why |
|---|---|---|
| osls with Bref's plugin from `vendor/` (§8.4) | The AWS CLI, called by `lib/serverless.sh`, as root | osls would run the app's JavaScript (Bref's plugin in `vendor/`) as root with the instance role, which phase 1 keeps away from app code. Direct calls are also what the stand-in AWS CLI of the tests can check. `sudo cipi serverless eject` still writes a `serverless.yml` for plain Bref. |
| A signing proxy in front of a Function URL with IAM auth (§8.7, §15 Q2) | A proxy that calls the Lambda **Invoke** API with an API Gateway 2.0 event | A Function URL with IAM auth takes the `Authorization` header for its SigV4 signature: an app's bearer tokens and basic auth would never reach it. In the event every header arrives. |
| The local database and Valkey listen on the private IP; grants from the Lambda subnets (§8.5) | `systemd-socket-proxyd` on the private address forwards to `127.0.0.1` | No change to MariaDB, PostgreSQL or Valkey, no restart, no new grant: a forwarded connection comes from `127.0.0.1`, where the app's users already exist. |
| Two private subnets in two zones (§8.5) | One `/26` in the server's zone | The database is on the server: a second zone adds cross-zone traffic and nothing that survives the server's zone going down. |
| `--nat=instance|gateway|none` (§8.5) | `instance` (default) and `gateway` | `bref/secrets-loader` reads SSM at cold start, so a function needs SSM; a VPC endpoint for it would also capture the server's own SSM traffic (private DNS is VPC-wide). |
| API Gateway "quick create" | `create-api`, then integration (payload 2.0, the alias `live`), route `$default`, stage `$default` | Explicit and documented; quick create's payload version and permissions are not. |
| `/cipi/<app>/<env>/` parameters | `/cipi/<app>/<KEY>` | One environment per app on a Cipi server. |
| Cloudflare updates the records on cutover (§8.8) | `cutover` and `failback` check, then print the records | DNS stays the owner's decision; nothing moves without them. |
| `sudo cipi yml apply` creates the primary stack | `enable` and `yml apply` create it in two steps | The distribution needs the ACM certificate issued, which needs the DNS records added. |
| Bref's PHP 8.2 to 8.5 (§8.2) | A PHP Bref has a layer for, read from the release's `vendor/bref/bref/layers.json` | The list is Bref's: a new PHP works as soon as Bref ships its layer, with no Cipi release. |

### 17.2 Not in this version

- `serverless.queues` (needs SQS, phase 2) and `serverless.previews`: refused by the validator as "not available yet", never skipped.
- `runtime: container`, Symfony on Lambda, RDS Proxy.
- Reverb on Lambda: WebSockets stay on EC2 (doctor says so in primary mode).

### 17.3 What runs where

- **Network** (`sudo cipi serverless setup`, or the first `enable`): security group `cipi-lambda-<instance>` for the functions; `cipi-from-lambda-<instance>` added to the instance's groups; a private `/26` at the end of the VPC's free space; its route table with `0.0.0.0/0` to the instance's interface (source/destination check off, `MASQUERADE` in `/etc/ufw/before.rules`, `ufw route allow`, `net.ipv4.ip_forward=1`) or to a NAT gateway. UFW opens only the forwarded ports, only to the `/26`.
- **Per app**: execution role `cipi-<app>-lambda` (boundary; logs of its own functions, network interfaces, `ssm:GetParameters` on `/cipi/<app>/*`, KMS through SSM only, and the app's SES and S3 statements when `cipi aws` attached them); functions `cipi-<app>-web` (FPM) and `cipi-<app>-artisan` (console, created on the first `run`); log groups kept 14 days; reserved concurrency.
- **Environment**: the `.env` read by the app's own `vlucas/phpdotenv` as the app's user (quotes and `${VAR}` as Laravel reads them); secrets to SSM SecureString (written from 0600 files, never as arguments); settings that are never secrets inline; Lambda's reserved names skipped; `DB_HOST`/`REDIS_HOST`/`MAIL_HOST` at `127.0.0.1` → the private address, URLs with `127.0.0.1` rewritten and kept secret; `LOG_CHANNEL=stderr`, `BREF_BINARY_RESPONSES=1`; refused above Lambda's 4 KB.
- **Package**: the release on EC2, without `.git`, `node_modules`, `tests/`, `.env`, `storage`, `bootstrap/cache/config.php` and symlinks; files 0644/0755; `php/conf.d/zz-cipi.ini` enables `intl`, `apcu`, `redis` when the app uses them. Uploaded to the server's bucket `cipi-lambda-<hex>` (`artifacts/` expire after 14 days).
- **Deploy**: code and configuration on `$LATEST`, a health check on `$LATEST` (the app's health URL, or `/` below 500), then `publish-version` with the revision checked and the alias `live` moved; one warm invocation. A release that already has a version moves the alias only, which is what a rollback on EC2 does. `cipi deploy`, `cipi deploy --rollback` and push deploys (one sudoers rule per app) call it.
- **Offload**: `location ^~ <prefix>` per route in the app's vhost (basic auth kept) → the socket `/run/cipi-lambda.sock` (systemd socket, root and www-data only) → `cipi-lambda-proxy` (own user, invoke-only IAM user `cipi-lambda-<instance>`). Bodies up to about 4 MB; 429 → 503; a function error → 502.
- **Primary**: HTTP API → alias; ACM certificate in us-east-1 for the app's domain and aliases; CloudFront: default → API Gateway (CachingDisabled, AllViewerExceptHostHeader, a CloudFront Function copying `Host` into `X-Forwarded-Host`, which `laravel-bridge` honours on AWS domains), assets → the bucket's `assets/<app>/` through OAC, `routes_vps` → nginx on EC2 (AllViewer: the app's certificate answers), `/.well-known/acme-challenge/*` → EC2 over HTTP so Let's Encrypt keeps renewing for failback. Timeout at most 28 seconds.

### 17.4 IAM

`sudo cipi aws policy` prints three documents: the boundary (with the `Lambda*` statements), `cipi-server` (phase 1) and `cipi-server-lambda` (attached to the same role). The Lambda policy creates roles only with the boundary, passes them only to Lambda, may not change a role's boundary, policies or trust, deletes only network resources it tagged, modifies only its own instance, and is within IAM's 6144 characters. Statements whose Sid starts with `Primary` are for primary mode only.

### 17.5 Verification

`tests/verify-serverless.sh` (policies, validator, environment plan, package, CloudFront configuration, nginx -t, the proxy through a real nginx with SigV4 checked by botocore) and `tests/verify-serverless-flow.sh` (setup, enable, deploys, rollbacks, env sync, run, primary with cutover and failback, NAT modes, disable, uninstall against a stand-in AWS CLI, with a real app user and the real phpdotenv). Neither talks to AWS: the first deployment on a real account should be a disposable EC2 instance.

## 18. Implementation notes — `aws.database`, `aws.cache`, `aws.queues` (5.32.0)

Phases 2 and 3 of §14 together: RDS, ElastiCache and SQS, with the decisions taken for them. The code is `lib/aws-data.sh`; the security model is phase 1's.

### 18.1 Decisions and departures from §7

| §7 said | Built | Why |
|---|---|---|
| One instance per app and environment (§15 Q7 open) | **One shared instance per server** (RDS per engine family: `cipi-<instance>-db`, `cipi-<instance>-pg`; ElastiCache `cipi-<instance>-cache`), each app with a database, a user and a password of its own; `--dedicated` (or `dedicated: true`) for an instance of the app's own | The same model as MariaDB and Valkey on the server, and one fixed cost per server instead of one per app. |
| `aws.database.engine: mariadb \| mysql \| pgsql` (§15 Q4) | **The server's engine and version**: MariaDB → RDS for MariaDB, MySQL (`cipi db switch mysql`) → RDS for MySQL, PostgreSQL → RDS for PostgreSQL, the newest RDS version of the same major (and minor) | The move is a dump and a restore, with no conversion to get wrong. |
| `sudo cipi aws db migrate <app>` and `--rollback` (§7.5) | `sudo cipi aws database <app> on` copies, `off --yes` goes back; a later `on` refuses to copy over existing tables without `--replace` (`--no-copy` uses them) | Fewer commands; the dangerous direction (overwriting data on RDS) is explicit. |
| RDS master password in SSM | In the vault (`aws-data.json`, root only) | Only root on the server uses it; Lambda never needs it. |
| RDS Proxy (`proxy: auto`) | Not yet | The functions' `concurrency` caps their connections; the proxy is a fixed cost of its own. |
| ElastiCache (node type unspecified) | **Node-based, one node, cluster mode off**, Valkey, TLS in transit, encryption at rest; user group with a `default` user that can do nothing | ElastiCache Serverless is cluster-mode only: Laravel's queues and multi-key commands would fail across slots. |
| SQS queues `<queue>-cipi-<app>-<env>` | `<queue>-cipi-<app>`, each with `<queue>-cipi-<app>-dlq` after 5 receives, visibility timeout 900 s | One environment per app on a Cipi server (as `/cipi/<app>/<KEY>` in §17). |
| WordPress (§7.4): RDS and ElastiCache | RDS (Cipi's `wp-config.php` and Bedrock read `DB_*` from `shared/.env`); ElastiCache and SQS: Laravel and Symfony | WordPress's object cache is Cipi's own (`object-cache.sh`), on the server; WordPress has no queues. |
| TLS to RDS with the AWS CA bundle | Laravel on MariaDB/MySQL: `MYSQL_ATTR_SSL_CA` (the bundle in `/usr/local/share/cipi`, and in the Lambda package); PostgreSQL: `DB_SSLMODE=require`; Symfony and WordPress: inside the VPC | Laravel's default config reads `MYSQL_ATTR_SSL_CA`; there is no equivalent setting for the others without changing their code. |

### 18.2 What runs where

- **Network**: two private `/27` in the server's VPC — its zone and the next one — with a route table that has only the VPC's local route, and the security group `cipi-data-<instance>`: on each port in use (3306, 5432, 6379), this server's private address and, when Lambda is set up, its `/26`. Nothing public. `cipi serverless setup|uninstall` update the group; `cipi aws uninstall` deletes it all once no instance is left.
- **RDS**: gp3, 20 GB growing to five times, encrypted, `--no-publicly-accessible`, deletion protection, 7 days of automated backups, tags copied to snapshots. A dedicated instance is deleted with a final snapshot; a shared one with `cipi aws instances destroy` once no app uses it.
- **ElastiCache**: on a shared instance an app's user is `on ~cipi_<app>:* &cipi_<app>:* +@all -@dangerous` (`REDIS_PREFIX`, `HORIZON_PREFIX`): its own keys and channels, without FLUSHALL, FLUSHDB, KEYS or CONFIG — so `cache:clear` is refused there; on a dedicated one, `on ~* &* +@all`.
- **SQS**: the app's IAM user (and its Lambda role) gets its queues and their dead-letter queues; the boundary's `AppQueues` allows `*-cipi-*` only, and never `CreateQueue` or `DeleteQueue`. Laravel's Supervisor workers of a queue on SQS run `queue:work sqs`.
- **Backups**: a backup of a database on RDS dumps it from RDS (with the profile's excluded tables); `cipi backup restore` puts it back there.
- **cipi.yml**: a database left out of the file blocks (going back silently would leave the writes on RDS behind); the post-deploy apply (`--auto`) never moves a database and never creates an instance.

### 18.3 Not in this version

- `serverless.queues` (Lambda consuming SQS) and `serverless.previews`.
- RDS Proxy; Multi-AZ; read replicas; resizing an instance (`modify-db-instance`) from Cipi.
- Moving an app between a shared and a dedicated instance in place (`destroy`, then `on`).

### 18.4 Verification

`tests/verify-aws-data.sh` (policies and their size, names, the lines each framework is given, workers, the CA in the Lambda package, `cipi.yml`, the panel's sudoers) and `tests/verify-aws-data-flow.sh` (the whole life of a database, a cache and queues against a stand-in AWS CLI and stand-in database clients, with real app users). Neither talks to AWS: the first run on a real account should be a disposable EC2 instance and a `db.t4g.micro`.
