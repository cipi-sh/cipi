<?php
namespace Deployer;
require 'recipe/common.php';

// Laravel Go app (cipi app create --go): releases, a shared .env and storage/,
// the frontend build when there is a package.json, then `go build` — the
// module cache and the build cache kept between releases, so a deploy
// downloads and compiles what changed and not every package — with the binary
// written into the release as bin/app. Migrations run from that binary; then
// cipi-node-switch starts the release on the idle blue/green slot, waits for
// the health route and moves nginx to it before `current` changes.

set('application', '__CIPI_APP_USER__');
set('repository', '__CIPI_REPOSITORY__');
set('branch', '__CIPI_BRANCH__');
set('deploy_path', '__CIPI_DEPLOY_PATH__');
set('keep_releases', __CIPI_KEEP_RELEASES__);
set('git_ssh_command', 'ssh -i __CIPI_DEPLOY_PATH__/.ssh/id_ed25519 -o StrictHostKeyChecking=accept-new');
set('bin/php', '/usr/bin/php__CIPI_PHP_VERSION__');
// What the binary reads next to itself and Cipi keeps between releases: the
// environment and storage/ (uploads, log files, a SQLite database). public/
// is the release's own: the repository's, with the frontend build in it.
set('shared_files', ['.env']);
set('shared_dirs', ['storage']);
set('writable_dirs', []);
// Seconds a command of the deploy may run; installing the packages and the
// two builds have their own, cipi_build_timeout, below.
set('default_timeout', __CIPI_STEP_TIMEOUT__);

// The Node major of the frontend build; go:config replaces it with
// ~/.deployer/node.json (cipi app edit <app> --node-version=…).
set('cipi_node_version', '__CIPI_NODE_VERSION__');
set('cipi_node_env', function () {
    return 'export PATH=/opt/cipi/node/' . get('cipi_node_version') . '/bin:/usr/local/bin:/usr/bin:/bin'
        . ' CI=true COREPACK_ENABLE_DOWNLOAD_PROMPT=0';
});
// Inertia's server-side rendering (cipi app edit <app> --ssr=on): the build
// has to leave bootstrap/ssr/app.js, which a Node process beside the app runs.
set('cipi_go_ssr', __CIPI_GO_SSR__);
// go comes first on the PATH: the server's toolchain (cipi go status). A
// go.mod that asks for a newer Go, or names a toolchain, gets it from the go
// command itself (GOTOOLCHAIN=auto): downloaded, checked against Go's checksum
// database and kept in the module cache of this app. The two caches are the
// app's own, outside the releases and outside shared/, which is what a backup
// takes (cipi go clean <app> removes them).
set('cipi_go_path', '/opt/cipi/go/bin');
// The main package: the repository's root, as in Laravel's skeleton (main.go),
// or a directory of it (cipi app edit <app> --go-main=./cmd/server).
set('cipi_go_main', '__CIPI_GO_MAIN__');
// What go:driver adds to `go build` when it has added a driver to this build.
set('cipi_go_build_args', '');
set('cipi_go_cache', '{{deploy_path}}/.cache/cipi-go');
set('cipi_go_env', function () {
    return 'export PATH=' . get('cipi_go_path') . ':/opt/cipi/node/' . get('cipi_node_version') . '/bin:/usr/local/bin:/usr/bin:/bin'
        . ' GOMODCACHE={{cipi_go_cache}}/mod GOCACHE={{cipi_go_cache}}/build GOTOOLCHAIN=auto';
});

host('localhost')
    ->set('remote_user', '__CIPI_APP_USER__')
    ->set('deploy_path', '__CIPI_DEPLOY_PATH__')
    ->set('ssh_arguments', ['-o StrictHostKeyChecking=accept-new', '-i __CIPI_DEPLOY_PATH__/.ssh/id_ed25519']);

task('go:config', function () {
    if (test('[ -f {{deploy_path}}/.deployer/node.json ]')) {
        $cfg = json_decode(run('cat {{deploy_path}}/.deployer/node.json'), true);
        if (is_array($cfg) && preg_match('/^[0-9]{2}$/', (string) ($cfg['version'] ?? ''))) {
            set('cipi_node_version', (string) $cfg['version']);
        }
    }
    if (!test('[ -f {{release_path}}/go.mod ]')) {
        throw new \RuntimeException('go.mod not found in the repository root — is this a Laravel Go app?');
    }
    if (!test('[ -x ' . get('cipi_go_path') . '/go ]')) {
        throw new \RuntimeException('Go is not installed on this server — as root: cipi go install');
    }
    // The Go this release is built with, asked from the release: the server's,
    // or the one go.mod asks for — which the go command downloads now, the
    // first time, and that can take longer than a step of the deploy.
    run('mkdir -p {{cipi_go_cache}}');
    $version = trim(cipi_build_run('{{cipi_go_env}} && cd {{release_path}} && go version'));
    $lines = array_values(array_filter(array_map('trim', explode("\n", $version))));
    writeln('<info>' . (string) end($lines) . '</info>');
});

// cipi:build-timeout — Deployer stops a command after default_timeout, and the
// packages and the two builds are the steps of a deploy that can take longer
// than that: what runs through cipi_build_run() gets cipi_build_timeout
// seconds. Every other step keeps the default.
set('cipi_build_timeout', __CIPI_BUILD_TIMEOUT__);
if (!function_exists(__NAMESPACE__ . '\\cipi_build_run')) {
    function cipi_build_run(string $command): string
    {
        $default = get('default_timeout', 300);
        $build = (int) get('cipi_build_timeout', 1800);
        // No limit at all (0, null), or one that is longer already: left as it is.
        if (!$default || (int) $default >= $build) {
            return run($command);
        }
        set('default_timeout', $build);
        try {
            return run($command);
        } finally {
            set('default_timeout', $default);
        }
    }
}

// The frontend, when the repository has one: dependencies exactly as locked
// (devDependencies too: the build needs them), then the build command
// (cipi app edit <app> --build=…). An API with no package.json skips both.
task('go:assets', function () {
    if (!test('[ -f {{release_path}}/package.json ]')) {
        writeln('<comment>No package.json — no frontend build</comment>');
        return;
    }
    $cd = '{{cipi_node_env}} && cd {{release_path}} && ';
    if (test('[ -f {{release_path}}/pnpm-lock.yaml ]')) {
        cipi_build_run($cd . 'pnpm install --frozen-lockfile');
    } elseif (test('[ -f {{release_path}}/yarn.lock ]')) {
        cipi_build_run($cd . 'if [ -f .yarnrc.yml ]; then yarn install --immutable; else yarn install --frozen-lockfile; fi');
    } elseif (test('[ -f {{release_path}}/package-lock.json ]')) {
        cipi_build_run($cd . 'npm ci --no-audit --no-fund');
    } else {
        writeln('<comment>No lockfile — npm install (commit a lockfile for reproducible builds)</comment>');
        cipi_build_run($cd . 'npm install --no-audit --no-fund');
    }
    if (test('[ -x {{deploy_path}}/.deployer/node-build.sh ]')) {
        cipi_build_run('{{cipi_node_env}} NODE_ENV=production && {{deploy_path}}/.deployer/node-build.sh {{release_path}}');
    }
    // Outside debug mode Laravel looks for the bundle once, when it starts:
    // without it every page is rendered in the browser, and nothing says so.
    if (get('cipi_go_ssr') && !test('[ -f {{release_path}}/bootstrap/ssr/app.js ]')) {
        warning('Inertia SSR is on and the build left no bootstrap/ssr/app.js: pages will be rendered in the browser. '
            . 'The frontend build has to be the one that writes it (npm run build:ssr) — as root: cipi app edit __CIPI_APP_USER__ --build="npm run build:ssr"');
    }
});
// cipi:build-timeout end

// cipi:go-driver — the driver of the app's database is Go code of the app: a
// package of Laravel (go.laravel.com/db/postgres, …/mysql, …/sqlite) whose
// Driver is listed in Options.Drivers, in bootstrap/app.go — and Laravel's
// skeleton lists postgres.Driver alone. Without the one DATABASE_URL asks for,
// the build goes through and the binary stops at its first command ("the
// application's drivers open postgres, postgresql: add the driver for mariadb
// to Options.Drivers"). So before the frontend and the build, the go command
// is asked which packages the binary is built from (go list -deps: what it
// resolves, not what a file seems to import).
//
// A database whose driver is not among them — the skeleton on a server whose
// database is MariaDB — gets it added to this build, as a Cargo feature is
// added to a Laravel Rust build: in the release's copy of bootstrap/app.go,
// one import under a name of Cipi's (cipimysql) and its Driver first in the
// list. The repository is not changed, the driver's package is part of the
// Laravel module the app already requires, and the go command is asked again:
// only a build that now has the driver goes on (with -mod=mod, so that go.mod
// and go.sum of the release take the modules that driver is built from). Where
// the list is not written the way the skeleton writes it, or the go command
// does not take it, the file is put back and the deploy stops here, with what
// to change. An app that lists none of Laravel's drivers may have one of its
// own: a warning, and the build goes on.
if (!function_exists(__NAMESPACE__ . '\\cipi_go_add_driver')) {
    // Adds <driver> to the Drivers list of bootstrap/app.go. Returns the
    // file's original text, to put back, or throws with why it cannot.
    function cipi_go_add_driver(string $file, string $driver): string
    {
        if (!is_file($file) || !is_readable($file) || !is_writable($file)) {
            throw new \RuntimeException('there is no bootstrap/app.go in the repository');
        }
        $src = (string) file_get_contents($file);
        $alias = 'cipi' . $driver;
        if (strpos($src, $alias) !== false) {
            throw new \RuntimeException('bootstrap/app.go already has the name ' . $alias);
        }
        // The list, written as a literal: Drivers: []db.Driver{ … }, once.
        $n = preg_match_all('/\bDrivers[ \t]*:[ \t]*\[\][ \t]*(?:[A-Za-z_]\w*\.)?Driver[ \t]*\{/', $src, $m, PREG_OFFSET_CAPTURE);
        if ($n !== 1) {
            throw new \RuntimeException($n ? 'bootstrap/app.go has more than one Drivers list' : 'bootstrap/app.go has no "Drivers: []db.Driver{…}" list');
        }
        $at = $m[0][0][1] + strlen($m[0][0][0]);
        $new = substr($src, 0, $at) . $alias . '.Driver, ' . substr($src, $at);
        // The import: a declaration of its own, right after the package clause
        // (where one is always allowed, whatever the file imports and how).
        if (!preg_match('/^package[ \t]+[A-Za-z_]\w*[^\n]*\n/m', $new, $m, PREG_OFFSET_CAPTURE)) {
            throw new \RuntimeException('bootstrap/app.go has no package clause');
        }
        $at = $m[0][1] + strlen($m[0][0]);
        $new = substr($new, 0, $at)
            . "\n" . 'import ' . $alias . ' "go.laravel.com/db/' . $driver . '" // added by Cipi to this release: the database of this server'
            . "\n" . substr($new, $at);
        if (file_put_contents($file, $new) === false) {
            throw new \RuntimeException('bootstrap/app.go could not be written');
        }
        return $src;
    }
}
task('go:driver', function () {
    $scheme = trim(run('grep -E "^DATABASE_URL=" {{deploy_path}}/shared/.env 2>/dev/null | tail -n 1 | cut -d= -f2- | tr -d "\"\'" | cut -d: -f1'));
    $drivers = ['postgres' => ['postgres', 'PostgreSQL'], 'postgresql' => ['postgres', 'PostgreSQL'],
        'mysql' => ['mysql', 'MySQL'], 'mariadb' => ['mysql', 'MariaDB'], 'sqlite' => ['sqlite', 'SQLite']];
    if (!isset($drivers[$scheme])) {
        return;
    }
    [$driver, $engine] = $drivers[$scheme];
    // Every package of the build is thousands of lines: grep keeps Laravel's
    // database package and its drivers. Modules are downloaded for the answer,
    // the first time — the same ones the build needs next.
    // $whole: an answer only when the go command resolved every package — it
    // names what it can also when it cannot build (a module it cannot get).
    $ask = function (string $args = '', bool $whole = false) {
        $list = 'go list' . $args . ' -deps {{cipi_go_main}} 2>/dev/null';
        $keep = 'grep -E "^go\.laravel\.com/db(/(postgres|mysql|sqlite))?$"';
        $out = cipi_build_run('{{cipi_go_env}} && cd {{release_path}} && ('
            . ($whole ? 'out=$(' . $list . ') && printf "%s\n" "$out" | ' . $keep : $list . ' | ' . $keep) . ') || true');
        return array_values(array_filter(array_map('trim', explode("\n", $out))));
    };
    $packages = $ask();
    if (!in_array('go.laravel.com/db', $packages, true)) {
        // The go command did not answer (the build will say why), or the app
        // is not built on Laravel's database package.
        return;
    }
    if (in_array('go.laravel.com/db/' . $driver, $packages, true)) {
        writeln('<info>Database driver</info> ' . $driver);
        return;
    }
    $have = [];
    foreach (['postgres', 'mysql', 'sqlite'] as $name) {
        if (in_array('go.laravel.com/db/' . $name, $packages, true)) {
            $have[] = $name;
        }
    }
    if (!$have) {
        warning('DATABASE_URL in ~/shared/.env is a ' . $engine . ' database, and the binary of this repository is built with none of Laravel\'s database drivers '
            . '(go.laravel.com/db/' . $driver . '): unless the app has a driver of its own for it, it will not connect to its database.');
        return;
    }
    // Added to this build.
    $file = get('release_path') . '/bootstrap/app.go';
    $why = '';
    try {
        $original = cipi_go_add_driver($file, $driver);
        if (in_array('go.laravel.com/db/' . $driver, $ask(' -mod=mod', true), true)) {
            set('cipi_go_build_args', ' -mod=mod');
            writeln('<info>Database driver</info> ' . $driver . ' <comment>— added to this build by Cipi (cipi' . $driver . '.Driver in the Drivers list of this release\'s bootstrap/app.go): '
                . 'the repository lists ' . implode(', ', $have) . ', and the database of this app is ' . $engine . '. '
                . 'To make it the repository\'s: import "go.laravel.com/db/' . $driver . '" and list ' . $driver . '.Driver in Drivers.</comment>');
            return;
        }
        // The go command does not build with it: what it says, and the file
        // as the repository has it.
        $said = trim(cipi_build_run('{{cipi_go_env}} && cd {{release_path}} && (go list -mod=mod -deps {{cipi_go_main}} 2>&1 >/dev/null | tail -n 2 | tr "\n" " " | cut -c1-300) || true'));
        file_put_contents($file, $original);
        $why = 'the go command did not build with it' . ($said !== '' ? ' — ' . $said : '');
    } catch (\RuntimeException $e) {
        $why = $e->getMessage();
    }
    throw new \RuntimeException(
        'The database of this app is ' . $engine . ' (DATABASE_URL in ~/shared/.env) and the binary of this repository would have no driver for it: '
        . 'it is built with ' . implode(', ', $have) . ', and ' . $engine . ' needs ' . $driver . '. '
        . 'Cipi could not add it to this build (' . $why . '). '
        . 'Stopped before the build — it would end at "add the driver for ' . $scheme . ' to Options.Drivers". One of:' . "\n"
        . '  - keep ' . $engine . ': in bootstrap/app.go import "go.laravel.com/db/' . $driver . '" and list ' . $driver . '.Driver in Drivers, '
        . 'run go mod tidy, commit, deploy again;' . "\n"
        . ($driver === 'postgres' ? '' :
          '  - use PostgreSQL, which Laravel\'s skeleton is written for — as root: cipi db install pgsql (once), '
        . 'cipi db create --name=<name> --engine=pgsql --app=__CIPI_APP_USER__, then DATABASE_URL=postgres://<name>:<password>@127.0.0.1:5432/<name> '
        . 'with cipi app env __CIPI_APP_USER__;' . "\n")
        . '  - an app that does not read DATABASE_URL: take the line out of its .env (cipi app env __CIPI_APP_USER__).'
    );
});
after('go:config', 'go:driver');
// cipi:go-driver end

// The binary: a build at lower priority (the site of the previous release is
// serving on the same CPUs), written into the release so that every release —
// and a rollback — has its own. The main package is the repository's root, as
// in Laravel's skeleton (main.go), unless the app names another
// (cipi app edit <app> --go-main=./cmd/server).
task('go:build', function () {
    if (test('[ -d {{release_path}}/bin/app ]')) {
        throw new \RuntimeException('bin/app is a directory of the repository: that is where Cipi writes the binary of a Laravel Go app');
    }
    if (!test('[ -f {{release_path}}/go.sum ]')) {
        writeln('<comment>No go.sum in the repository — a build with dependencies stops at "missing go.sum entry" (run go mod tidy and commit go.sum)</comment>');
    }
    run('mkdir -p {{release_path}}/bin');
    $main = get('cipi_go_main');
    if ($main !== '.' && !test('[ -d {{release_path}}/' . $main . ' ]')) {
        throw new \RuntimeException('The main package of this app is ' . $main . ' and the repository has no such directory — as root: cipi app edit __CIPI_APP_USER__ --go-main=<directory>');
    }
    cipi_build_run('{{cipi_go_env}} && cd {{release_path}} && nice -n 10 go build' . get('cipi_go_build_args', '') . ' -o bin/app ' . $main);
    // A package that is a library and not a program builds too: into an
    // archive, which go does not make executable.
    if (!test('[ -f {{release_path}}/bin/app ] && [ -x {{release_path}}/bin/app ]')) {
        throw new \RuntimeException($main === '.'
            ? 'The build left no program in bin/app: the main package (main.go) has to be in the repository root, as in Laravel\'s skeleton — or named: as root, cipi app edit __CIPI_APP_USER__ --go-main=./cmd/server'
            : 'The build left no program in bin/app: ' . $main . ' is not a main package');
    }
    writeln('<info>bin/app</info> ← go build' . ($main === '.' ? '' : ' ' . $main));
});

// Migrations are compiled into the binary; --force because APP_ENV is
// production. Before the switch: the new release starts on the new schema.
// Turned off with: cipi app deploy-config <app> --no-migrate
task('go:migrate', function () {
    run('cd {{release_path}} && ./bin/app migrate --force');
});

// Blue/green: start this release on the idle slot, wait for it, move nginx,
// restart the queue worker on it.
task('go:switch', function () {
    run('sudo -n /usr/local/bin/cipi-node-switch __CIPI_APP_USER__ {{release_path}}');
});

task('go:switch-current', function () {
    run('sudo -n /usr/local/bin/cipi-node-switch __CIPI_APP_USER__ current');
});

// A schedule:run of the previous release that is repeating sub-minute tasks
// stops now instead of at the end of its minute.
task('go:scheduler', function () {
    run('cd {{deploy_path}}/current && ./bin/app schedule:interrupt >/dev/null 2>&1 || true');
});

desc('Deploy a Laravel Go app');
task('deploy', [
    'deploy:prepare',
    'go:config',
    'go:assets',
    'go:build',
    __CIPI_GO_MIGRATE__
    'go:switch',
    'deploy:publish',
]);

__CIPI_GO_SCHEDULER__
after('rollback', 'go:switch-current');
after('deploy:failed', 'deploy:unlock');
