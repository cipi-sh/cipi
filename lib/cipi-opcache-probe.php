<?php
/**
 * Cipi — what a PHP-FPM's OPcache holds (cipi php opcache, cipi monitor).
 *
 * OPcache is shared memory of the PHP-FPM master: the `php` command has a
 * cache of its own and cannot see it. So this file is two things.
 *
 * Asked by PHP-FPM, it answers with the state of the cache it runs in, as
 * JSON: memory used and free, scripts and keys, restarts — numbers, never the
 * list of the scripts.
 *
 * Run by the php command, as root,
 *
 *   php opcache-probe.php /run/php/php8.4-fpm.sock
 *
 * it asks the PHP-FPM behind that socket for this same file, over FastCGI,
 * and prints the answer. The socket is the one of the placeholder pool every
 * PHP installed by Cipi has (`www`: www-data, 0600, no vhost points at it),
 * so nothing is added to nginx and no app's pool is used.
 *
 * Installed as /usr/local/share/cipi/opcache-probe.php (root's, 0644): PHP-FPM
 * has to read it.
 */

declare(strict_types=1);

if (PHP_SAPI !== 'cli' || getenv('CIPI_OPCACHE_PROBE') === 'answer') {
    header('Content-Type: application/json');
    header('Cache-Control: no-store');
    echo json_encode(cipi_opcache_state()), "\n";

    return;
}

$socket = (string) ($argv[1] ?? '');
if ($socket === '' || $socket[0] !== '/') {
    fwrite(STDERR, "Usage: php opcache-probe.php </run/php/phpX.Y-fpm.sock>\n");
    exit(2);
}
try {
    $body = cipi_fcgi_get($socket, __FILE__, 5.0);
} catch (Throwable $e) {
    fwrite(STDERR, 'opcache-probe: ' . $e->getMessage() . "\n");
    exit(1);
}
$state = json_decode($body, true);
if (! is_array($state) || ! array_key_exists('enabled', $state)) {
    fwrite(STDERR, "opcache-probe: PHP-FPM did not answer with a state\n");
    exit(1);
}
echo json_encode($state), "\n";
exit(0);

/**
 * The cache this process runs in. Sizes in bytes unless the name says MB.
 *
 * @return array<string, mixed>
 */
function cipi_opcache_state(): array
{
    $status = function_exists('opcache_get_status') ? @opcache_get_status(false) : false;
    $status = is_array($status) ? $status : [];
    $memory = is_array($status['memory_usage'] ?? null) ? $status['memory_usage'] : [];
    $strings = is_array($status['interned_strings_usage'] ?? null) ? $status['interned_strings_usage'] : [];
    $stats = is_array($status['opcache_statistics'] ?? null) ? $status['opcache_statistics'] : [];
    $n = static fn ($v): int => is_numeric($v) ? max(0, (int) $v) : 0;
    $used = $n($memory['used_memory'] ?? 0);
    $free = $n($memory['free_memory'] ?? 0);
    $wasted = $n($memory['wasted_memory'] ?? 0);

    return [
        'enabled' => (bool) ($status['opcache_enabled'] ?? false),
        'php' => PHP_VERSION,
        'sapi' => PHP_SAPI,
        'full' => (bool) ($status['cache_full'] ?? false),
        'restart_pending' => (bool) ($status['restart_pending'] ?? false),
        'memory' => ['total' => $used + $free + $wasted, 'used' => $used, 'free' => $free, 'wasted' => $wasted],
        'strings' => ['total' => $n($strings['buffer_size'] ?? 0), 'used' => $n($strings['used_memory'] ?? 0), 'free' => $n($strings['free_memory'] ?? 0)],
        'scripts' => $n($stats['num_cached_scripts'] ?? 0),
        'keys' => $n($stats['num_cached_keys'] ?? 0),
        'max_keys' => $n($stats['max_cached_keys'] ?? 0),
        'hits' => $n($stats['hits'] ?? 0),
        'misses' => $n($stats['misses'] ?? 0),
        'restarts' => ['memory' => $n($stats['oom_restarts'] ?? 0), 'keys' => $n($stats['hash_restarts'] ?? 0), 'manual' => $n($stats['manual_restarts'] ?? 0)],
        'started' => $n($stats['start_time'] ?? 0),
        'last_restart' => $n($stats['last_restart_time'] ?? 0),
        'settings' => [
            'memory_mb' => $n(ini_get('opcache.memory_consumption')),
            'strings_mb' => $n(ini_get('opcache.interned_strings_buffer')),
            'files' => $n(ini_get('opcache.max_accelerated_files')),
            'validate_permission' => filter_var(ini_get('opcache.validate_permission'), FILTER_VALIDATE_BOOLEAN),
            'validate_timestamps' => filter_var(ini_get('opcache.validate_timestamps'), FILTER_VALIDATE_BOOLEAN),
        ],
    ];
}

/**
 * One GET of <script> from the PHP-FPM listening on <socket>: the body of
 * its answer. FastCGI, as a web server speaks it — a responder request with
 * the script's name, no body — and nothing kept open afterwards.
 */
function cipi_fcgi_get(string $socket, string $script, float $timeout): string
{
    $fp = @stream_socket_client('unix://' . $socket, $errno, $error, $timeout);
    if (! is_resource($fp)) {
        throw new RuntimeException("cannot reach {$socket}" . ($error !== '' ? " ({$error})" : ''));
    }
    stream_set_timeout($fp, (int) ceil($timeout));

    $record = static fn (int $type, string $content): string => pack('CCnnCC', 1, $type, 1, strlen($content), 0, 0) . $content;
    $length = static fn (int $n): string => $n < 128 ? chr($n) : pack('N', $n | 0x80000000);
    $params = '';
    foreach ([
        'GATEWAY_INTERFACE' => 'CGI/1.1',
        'REQUEST_METHOD' => 'GET',
        'SCRIPT_FILENAME' => $script,
        'SCRIPT_NAME' => '/' . basename($script),
        'REQUEST_URI' => '/' . basename($script),
        'QUERY_STRING' => '',
        'SERVER_PROTOCOL' => 'HTTP/1.1',
        'SERVER_SOFTWARE' => 'cipi',
        'SERVER_NAME' => 'localhost',
        'REMOTE_ADDR' => '127.0.0.1',
    ] as $name => $value) {
        $params .= $length(strlen($name)) . $length(strlen($value)) . $name . $value;
    }
    // BEGIN_REQUEST (1): responder, the connection closed when it is done; PARAMS (4), then an empty one; an empty STDIN (5).
    $request = $record(1, pack('nCx5', 1, 0)) . $record(4, $params) . $record(4, '') . $record(5, '');
    if (@fwrite($fp, $request) !== strlen($request)) {
        fclose($fp);
        throw new RuntimeException("could not write to {$socket}");
    }

    $read = static function (int $bytes) use ($fp): string {
        $data = '';
        while (strlen($data) < $bytes) {
            $chunk = fread($fp, $bytes - strlen($data));
            if ($chunk === false || $chunk === '') {
                throw new RuntimeException('PHP-FPM closed the connection before it answered');
            }
            $data .= $chunk;
        }

        return $data;
    };
    $out = '';
    $err = '';
    for ($records = 0; $records < 4096; $records++) {
        $h = unpack('Cversion/Ctype/nid/nlength/Cpadding/Creserved', $read(8));
        $content = $h['length'] > 0 ? $read($h['length']) : '';
        if ($h['padding'] > 0) {
            $read($h['padding']);
        }
        if ($h['type'] === 6) {          // STDOUT
            $out .= $content;
            if (strlen($out) > 1048576) {
                break;
            }
        } elseif ($h['type'] === 7) {    // STDERR
            $err .= $content;
        } elseif ($h['type'] === 3) {    // END_REQUEST
            break;
        }
    }
    fclose($fp);

    // Headers, a blank line, the body.
    $cut = strpos($out, "\r\n\r\n");
    $headers = $cut === false ? '' : substr($out, 0, $cut);
    $body = $cut === false ? $out : substr($out, $cut + 4);
    if (preg_match('/^Status:\s*(\d{3})/mi', $headers, $m) && (int) $m[1] >= 400) {
        throw new RuntimeException("PHP-FPM answered {$m[1]}" . (trim($err) !== '' ? ': ' . trim($err) : ''));
    }

    return $body;
}
