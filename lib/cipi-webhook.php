<?php
/*
 * Cipi — Git push webhook receiver, for every app that is not answered by
 * cipi/agent: Node, WordPress, Symfony, Laravel Rust and Laravel Go apps, and a
 * Laravel app without the agent.
 *
 * Installed at /usr/local/share/cipi/webhook.php. nginx sends here only
 *   POST /cipi/webhook            on the app's own domain, and
 *   POST /<app>                   on webhooks.<the server's domain>
 * through a PHP-FPM pool that runs as the app user with open_basedir limited
 * to the app's home, so this script can do exactly two things: drop
 * ~/.deploy-trigger for the app's own crontab to pick up and, for the
 * preview of a branch, note that the branch was deleted
 * (~/.cipi/branch-deleted, which `cipi preview sweep` checks against the
 * repository before it removes anything). It never runs git, dep or a shell.
 *
 * Verification is the same as cipi/agent's:
 *   GitHub     X-Hub-Signature-256: sha256=HMAC(body, secret)
 *   Hub        the same, and the same payload (https://hub.web.ap.it); its
 *              X-Hub-Event header is what tells it from GitHub
 *   Bitbucket  X-Hub-Signature:     sha256=HMAC(body, secret)
 *   GitLab     X-Gitlab-Token:      secret
 *   Azure      X-Gitlab-Token:      secret (Cipi registers the hook that way)
 * Only a push to the app's configured branch triggers a deploy, and only
 * while automatic deploys are on (cipi app webhook auto <app> on|off: "auto"
 * in ~/.cipi/webhook.json). What the payload says about the pusher is
 * written into the trigger file and ends up under "claimed" in the deploy
 * audit ledger — never trusted as fact.
 */

declare(strict_types=1);

function cipi_reply(int $code, string $message): void
{
    http_response_code($code);
    header('Content-Type: application/json');
    header('Cache-Control: no-store');
    echo json_encode(['message' => $message]), "\n";
    exit;
}

function cipi_header(string $name): string
{
    $key = 'HTTP_' . strtoupper(str_replace('-', '_', $name));
    return isset($_SERVER[$key]) ? (string) $_SERVER[$key] : '';
}

// "0000…0": the commit a Git host names after a ref it has just deleted.
function cipi_zero(string $sha): bool
{
    return $sha !== '' && trim($sha, '0') === '';
}

function cipi_clean(?string $value, int $max = 128): string
{
    return substr((string) preg_replace('/[^A-Za-z0-9._@:\/+=, -]/', '', (string) $value), 0, $max);
}

if (($_SERVER['REQUEST_METHOD'] ?? '') !== 'POST') {
    cipi_reply(405, 'POST only');
}

$app = (string) ($_SERVER['CIPI_APP'] ?? '');
if (!preg_match('/^[a-z][a-z0-9]{2,31}$/', $app)) {
    cipi_reply(500, 'misconfigured');
}
$home = '/home/' . $app;
$config = json_decode((string) @file_get_contents($home . '/.cipi/webhook.json'), true);
$secret = is_array($config) ? (string) ($config['token'] ?? '') : '';
$branch = is_array($config) ? (string) ($config['branch'] ?? '') : '';
// A file from before these two keys: pushes deploy, and the app is no preview.
$auto = !is_array($config) || !array_key_exists('auto', $config) || $config['auto'] !== false;
$preview = is_array($config) && ($config['preview'] ?? false) === true;
if ($secret === '' || $branch === '') {
    cipi_reply(503, 'webhook not configured');
}

$body = (string) file_get_contents('php://input', false, null, 0, 2 * 1024 * 1024);

// ── authenticate ─────────────────────────────────────────────
$provider = '';
$sig256 = cipi_header('X-Hub-Signature-256');
$sigBitbucket = cipi_header('X-Hub-Signature');
$token = cipi_header('X-Gitlab-Token');
if ($sig256 !== '') {
    $provider = 'github';
    $ok = hash_equals('sha256=' . hash_hmac('sha256', $body, $secret), $sig256);
} elseif ($sigBitbucket !== '' && str_starts_with($sigBitbucket, 'sha256=')) {
    $provider = 'bitbucket';
    $ok = hash_equals('sha256=' . hash_hmac('sha256', $body, $secret), $sigBitbucket);
} elseif ($token !== '') {
    $provider = cipi_header('X-Gitlab-Event') !== '' ? 'gitlab' : 'azure';
    $ok = hash_equals($secret, $token);
} else {
    $ok = false;
}
if (!$ok) {
    cipi_reply(403, 'invalid signature');
}

// ── event and branch ─────────────────────────────────────────
if ($provider === 'github' && cipi_header('X-GitHub-Event') === 'ping') {
    cipi_reply(200, 'pong');
}
$payload = json_decode($body, true);
if (!is_array($payload)) {
    cipi_reply(400, 'invalid payload');
}

$refs = [];
$deleted = [];   // branches this push deleted: a ref with no commit after it
$actor = '';
$commit = '';
$delivery = '';
switch ($provider) {
    case 'github':
        if (cipi_header('X-GitHub-Event') !== 'push') {
            cipi_reply(202, 'ignored event');
        }
        $refs[] = (string) ($payload['ref'] ?? '');
        if (($payload['deleted'] ?? false) === true || cipi_zero((string) ($payload['after'] ?? ''))) {
            $deleted[] = (string) ($payload['ref'] ?? '');
        }
        $actor = (string) ($payload['pusher']['name'] ?? $payload['sender']['login'] ?? '');
        $commit = (string) ($payload['after'] ?? '');
        $delivery = cipi_header('X-GitHub-Delivery');
        break;
    case 'gitlab':
        if (cipi_header('X-Gitlab-Event') !== 'Push Hook') {
            cipi_reply(202, 'ignored event');
        }
        $refs[] = (string) ($payload['ref'] ?? '');
        if (cipi_zero((string) ($payload['after'] ?? ''))) {
            $deleted[] = (string) ($payload['ref'] ?? '');
        }
        $actor = (string) ($payload['user_username'] ?? '');
        $commit = (string) ($payload['checkout_sha'] ?? '');
        $delivery = cipi_header('X-Gitlab-Event-UUID');
        break;
    case 'bitbucket':
        if (cipi_header('X-Event-Key') !== 'repo:push') {
            cipi_reply(202, 'ignored event');
        }
        foreach (($payload['push']['changes'] ?? []) as $change) {
            if (($change['new']['type'] ?? '') === 'branch') {
                $refs[] = 'refs/heads/' . (string) ($change['new']['name'] ?? '');
                $commit = (string) ($change['new']['target']['hash'] ?? $commit);
            } elseif (($change['new'] ?? null) === null && ($change['old']['type'] ?? '') === 'branch') {
                $deleted[] = 'refs/heads/' . (string) ($change['old']['name'] ?? '');
            }
        }
        $actor = (string) ($payload['actor']['nickname'] ?? $payload['actor']['display_name'] ?? '');
        $delivery = cipi_header('X-Request-UUID');
        break;
    case 'azure':
        if (($payload['eventType'] ?? '') !== 'git.push') {
            cipi_reply(202, 'ignored event');
        }
        foreach (($payload['resource']['refUpdates'] ?? []) as $update) {
            if (cipi_zero((string) ($update['newObjectId'] ?? ''))) {
                $deleted[] = (string) ($update['name'] ?? '');
                continue;
            }
            $refs[] = (string) ($update['name'] ?? '');
            $commit = (string) ($update['newObjectId'] ?? $commit);
        }
        $actor = (string) ($payload['resource']['pushedBy']['uniqueName'] ?? '');
        $delivery = (string) ($payload['id'] ?? '');
        break;
}

// The branch is gone: nothing to deploy. For the preview of that branch it is
// a note in the app's own home — `cipi preview sweep` (root, every few
// minutes) asks the repository itself before it removes the preview.
if (in_array('refs/heads/' . $branch, $deleted, true)) {
    if ($preview) {
        @file_put_contents($home . '/.cipi/branch-deleted', gmdate('c') . "\n");
        cipi_reply(202, 'branch deleted — the preview will be removed');
    }
    cipi_reply(202, 'branch deleted — ignored');
}
if (!in_array('refs/heads/' . $branch, $refs, true)) {
    cipi_reply(202, 'push to another branch — ignored');
}
if (!$auto) {
    cipi_reply(202, 'automatic deploys are off for this app — ignored');
}

// ── trigger ──────────────────────────────────────────────────
$meta = [
    'source' => $provider === 'github' && cipi_header('X-Hub-Event') !== '' ? 'hub' : $provider,
    'actor' => cipi_clean($actor),
    'ip' => cipi_clean((string) ($_SERVER['REMOTE_ADDR'] ?? ''), 64),
    'ref' => cipi_clean($branch . ($commit !== '' ? '@' . substr($commit, 0, 12) : '')),
    'request_id' => cipi_clean($delivery, 64),
];
$tmp = $home . '/.deploy-trigger.tmp-' . bin2hex(random_bytes(4));
if (@file_put_contents($tmp, json_encode($meta) . "\n") === false || !@rename($tmp, $home . '/.deploy-trigger')) {
    @unlink($tmp);
    cipi_reply(500, 'could not queue the deploy');
}
cipi_reply(202, 'deploy queued');
