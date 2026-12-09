
// cipi:shared-dirs — what the app writes while it runs stays between releases.
//
// 1. cipi:shared_dirs, before deploy:shared: the directories the app shares
//    beyond its type (cipi app edit <app> --shared-dirs=public/uploads,
//    deploy.shared_dirs in cipi.yml), read from ~/.deployer/shared.json at
//    each deploy and linked into the release with the type's own. One shared
//    for the first time starts with the files of the live release: what was
//    uploaded there is in no checkout.
// 2. cipi:data_guard, after deploy:shared: a SQLite database the app would
//    keep inside the release (DB_DATABASE, DATABASE_URL) is lost at the next
//    deploy, which starts from a new checkout. The deploy stops here, before
//    anything is built or migrated, and says where to put it. A file the
//    repository itself carries is the repository's, and is left alone.
//    DB_CONNECTION and DB_DATABASE are Laravel's: read for its recipes
//    (Laravel, Octane) alone. Laravel Rust and Laravel Go have their database
//    in DATABASE_URL, Symfony and WordPress have neither — a DB_CONNECTION
//    left in their .env is not where their database is.
// Rewritten as a whole, between its first line and its last, when Cipi has a
// newer one (deployer_shared_ensure_hook): keep the app's own lines outside it.
if (!function_exists(__NAMESPACE__ . '\\cipi_shared_dir_ok')) {
    function cipi_shared_dir_ok(string $dir): bool
    {
        if (!preg_match('#^[A-Za-z0-9_][A-Za-z0-9._/-]{0,120}$#', $dir) || strpos($dir, '..') !== false || strpos($dir, '//') !== false) {
            return false;
        }
        foreach (explode('/', $dir) as $seg) {
            if ($seg === '.' || $seg === '.ssh' || $seg === 'node_modules' || $seg === 'vendor' || strpos($seg, '.git') === 0 || strpos($seg, '.env') === 0) {
                return false;
            }
        }
        return true;
    }

    // The value of KEY in an .env file, unquoted; null when it is not there.
    function cipi_env_value(string $file, string $key): ?string
    {
        if (!test('[ -f ' . $file . ' ]')) {
            return null;
        }
        $line = trim(run('grep -E "^[[:space:]]*(export[[:space:]]+)?' . $key . '[[:space:]]*=" ' . $file . ' 2>/dev/null | tail -n 1 || true'));
        if ($line === '') {
            return null;
        }
        $value = trim(substr($line, strpos($line, '=') + 1));
        if ($value !== '' && ($value[0] === '"' || $value[0] === "'")) {
            $q = $value[0];
            $end = strpos($value, $q, 1);
            $value = $end === false ? substr($value, 1) : substr($value, 1, $end - 1);
        } else {
            $value = trim(preg_replace('/\s+#.*$/', '', $value));
        }
        return $value;
    }

    // The file of a SQLite URL — sqlite://storage/app/db.sqlite?mode=rwc
    // (Laravel Rust), sqlite:storage/db.sqlite (Laravel Go),
    // sqlite:///%kernel.project_dir%/var/app.db (Doctrine) — absolute, or
    // relative to the release. null: not SQLite, or in memory.
    function cipi_sqlite_path(string $url, string $release): ?string
    {
        if (!preg_match('/^sqlite3?:/i', $url)) {
            return null;
        }
        $path = preg_replace('/^sqlite3?:/i', '', $url);
        $path = preg_replace('/[?#].*$/', '', $path);
        if ($path === '' || stripos($path, ':memory:') !== false || stripos($path, 'mode=memory') !== false) {
            return null;
        }
        $path = str_replace('%kernel.project_dir%', $release, $path);
        if (strpos($path, '//') === 0) {
            $path = substr($path, 2);
        }
        $path = preg_replace('#/{2,}#', '/', $path);
        return $path === '' ? null : $path;
    }

    // Where a path is inside the release: relative to it, or null when the
    // path is somewhere else (shared/, or outside the app's releases).
    function cipi_in_release(string $path, string $release, string $deploy): ?string
    {
        if ($path[0] !== '/') {
            return ltrim(preg_replace('#^(\./)+#', '', $path), '/');
        }
        foreach ([rtrim($release, '/') . '/', rtrim($deploy, '/') . '/current/'] as $root) {
            if (strpos($path, $root) === 0) {
                return substr($path, strlen($root));
            }
        }
        if (preg_match('#^' . preg_quote(rtrim($deploy, '/'), '#') . '/releases/[0-9]+/(.+)$#', $path, $m)) {
            return $m[1];
        }
        return null;
    }
}

set('cipi_shared_extra', []);

task('cipi:shared_dirs', function () {
    if (!test('[ -f {{deploy_path}}/.deployer/shared.json ]')) {
        return;
    }
    $cfg = json_decode(run('cat {{deploy_path}}/.deployer/shared.json'), true);
    $dirs = [];
    foreach ((array) ($cfg['dirs'] ?? []) as $dir) {
        $dir = trim((string) $dir, " /");
        if ($dir === '') {
            continue;
        }
        if (!cipi_shared_dir_ok($dir)) {
            throw new \RuntimeException('Invalid shared directory in ~/.deployer/shared.json: ' . $dir);
        }
        $dirs[] = $dir;
    }
    if (!$dirs) {
        return;
    }
    foreach ($dirs as $dir) {
        $live = '{{deploy_path}}/current/' . $dir;
        $shared = '{{deploy_path}}/shared/' . $dir;
        if (!test("[ -e $shared ]") && test("[ -d $live ] && [ ! -L $live ]")) {
            // Whole or not at all: a copy that stops halfway is not taken for the directory.
            run("mkdir -p $(dirname $shared) && rm -rf $shared.cipi-tmp && cp -a $live $shared.cipi-tmp && mv $shared.cipi-tmp $shared");
            writeln("<info>$dir: files of the live release copied to shared/$dir</info>");
        }
    }
    set('cipi_shared_extra', $dirs);
    add('shared_dirs', $dirs);
});
before('deploy:shared', 'cipi:shared_dirs');

task('cipi:data_guard', function () {
    $release = rtrim(run('cd {{release_path}} && pwd -P'), '/');
    $deploy = rtrim(get('deploy_path'), '/');
    $shared = array_map(fn ($d) => trim((string) $d, '/'), (array) get('shared_dirs', []));
    $found = [];
    // Laravel: DB_CONNECTION=sqlite, the file in DB_DATABASE (database/database.sqlite unless set).
    // Not for a recipe of another type — what only its template sets: Laravel
    // Rust (cipi_rust_bin), Laravel Go (cipi_go_main), Symfony and WordPress (cipi_docroot).
    $laravel = !has('cipi_rust_bin') && !has('cipi_go_main') && !has('cipi_docroot');
    if ($laravel && strtolower((string) cipi_env_value('{{deploy_path}}/shared/.env', 'DB_CONNECTION')) === 'sqlite') {
        $db = (string) cipi_env_value('{{deploy_path}}/shared/.env', 'DB_DATABASE');
        if ($db !== ':memory:') {
            $found[] = ['DB_DATABASE in ~/shared/.env', $db === '' ? $release . '/database/database.sqlite' : $db];
        }
    }
    // DATABASE_URL: Laravel Rust and Laravel Go (~/shared/.env), Symfony (.env.local, then the repository's .env).
    foreach (['{{deploy_path}}/shared/.env.local', '{{deploy_path}}/shared/.env', '{{release_path}}/.env.prod.local', '{{release_path}}/.env.prod', '{{release_path}}/.env'] as $file) {
        $url = cipi_env_value($file, 'DATABASE_URL') ?? cipi_env_value($file, 'DB_URL');
        if ($url === null || $url === '') {
            continue;
        }
        $path = cipi_sqlite_path($url, $release);
        if ($path !== null) {
            $found[] = ['DATABASE_URL in ' . str_replace(['{{deploy_path}}', '{{release_path}}'], ['~', 'the repository'], $file), $path];
        }
        break;
    }
    foreach ($found as [$where, $path]) {
        $rel = cipi_in_release($path, $release, $deploy);
        if ($rel === null || $rel === '') {
            continue;
        }
        foreach ($shared as $dir) {
            if ($dir !== '' && ($rel === $dir || strpos($rel, $dir . '/') === 0)) {
                continue 2;
            }
        }
        if (test('[ -f {{release_path}}/' . escapeshellarg($rel) . ' ]')) {
            writeln('<comment>SQLite ' . $rel . ' (' . $where . ') comes with the repository: every release has its own copy</comment>');
            continue;
        }
        $live = test('[ -f {{deploy_path}}/current/' . escapeshellarg($rel) . ' ]');
        $app = (string) get('application');
        $file = basename($rel);
        throw new \RuntimeException(
            'The SQLite database of this app (' . $where . ') is ' . $rel . ', inside the release: every deploy starts from a new '
            . 'checkout, and the next one would start without it. Stopped before anything was built or migrated. Keep it where Cipi '
            . 'keeps what the app writes:' . "\n"
            . '  - Laravel: DB_DATABASE=' . $deploy . '/shared/storage/' . $file . ' (sudo cipi app env ' . $app . ');' . "\n"
            . '  - Laravel Rust: DATABASE_URL=sqlite://storage/' . $file . '?mode=rwc; Laravel Go: DATABASE_URL=sqlite:storage/' . $file . ';' . "\n"
            . '  - Symfony: DATABASE_URL="sqlite:///%kernel.project_dir%/var/data/' . $file . '" and sudo cipi app edit ' . $app . ' --shared-dirs=var/data;' . "\n"
            . '  - any other directory of its own: sudo cipi app edit ' . $app . ' --shared-dirs=<directory>.'
            . ($live ? "\n" . 'The live release has the file now: copy it to the new place first, as the app (cp -a ' . $deploy . '/current/' . $rel . ' …), then deploy again.' : '')
        );
    }
});
after('deploy:shared', 'cipi:data_guard');
// cipi:shared-dirs end
