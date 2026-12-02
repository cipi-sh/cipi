<?php
namespace Deployer;
require 'recipe/common.php';

// Laravel Rust app (cipi app create --rust): releases, a shared .env and
// storage/, the frontend build when there is a package.json, then
// `cargo build --release` — its target directory kept between releases, so a
// deploy compiles what changed and not every crate — and the binary copied
// into the release as bin/app. Migrations run from that binary; then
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
// environment and storage/ (uploads, log files, a SQLite database).
set('shared_files', ['.env']);
set('shared_dirs', ['storage']);
set('writable_dirs', []);
// Seconds a command of the deploy may run; installing the packages and the
// two builds have their own, cipi_build_timeout, below.
set('default_timeout', __CIPI_STEP_TIMEOUT__);

// The Node major of the frontend build; rust:config replaces it with
// ~/.deployer/node.json (cipi app edit <app> --node-version=…).
set('cipi_node_version', '__CIPI_NODE_VERSION__');
set('cipi_node_env', function () {
    return 'export PATH=/opt/cipi/node/' . get('cipi_node_version') . '/bin:/usr/local/bin:/usr/bin:/bin'
        . ' CI=true COREPACK_ENABLE_DOWNLOAD_PROMPT=0';
});
// The binary this app serves with, when Cargo.toml has several and no
// default-run (cipi app edit <app> --rust-bin=…). Empty: found by rust:build.
set('cipi_rust_bin', '__CIPI_RUST_BIN__');
// Inertia's server-side rendering (cipi app edit <app> --ssr=on): the build
// has to leave bootstrap/ssr/app.js, which a Node process beside the app runs.
set('cipi_rust_ssr', __CIPI_RUST_SSR__);
// cargo and rustc come first on the PATH: the server's toolchain (cipi rust
// status), or the one rust-toolchain.toml pins, which rust:config asks root
// for. The registry cache is the app's own (~/.cargo); the target directory is
// outside the releases and outside shared/, which is what a backup takes.
set('cipi_rust_path', '/opt/cipi/rust/bin');
set('cipi_rust_target', '{{deploy_path}}/.cache/cipi-rust/target');
set('cipi_rust_env', function () {
    return 'export PATH=' . get('cipi_rust_path') . ':/opt/cipi/node/' . get('cipi_node_version') . '/bin:/usr/local/bin:/usr/bin:/bin'
        . ' CARGO_HOME={{deploy_path}}/.cargo CARGO_TARGET_DIR={{cipi_rust_target}}'
        . ' CARGO_TERM_COLOR=never CARGO_TERM_PROGRESS_WHEN=never';
});

host('localhost')
    ->set('remote_user', '__CIPI_APP_USER__')
    ->set('deploy_path', '__CIPI_DEPLOY_PATH__')
    ->set('ssh_arguments', ['-o StrictHostKeyChecking=accept-new', '-i __CIPI_DEPLOY_PATH__/.ssh/id_ed25519']);

task('rust:config', function () {
    if (test('[ -f {{deploy_path}}/.deployer/node.json ]')) {
        $cfg = json_decode(run('cat {{deploy_path}}/.deployer/node.json'), true);
        if (is_array($cfg) && preg_match('/^[0-9]{2}$/', (string) ($cfg['version'] ?? ''))) {
            set('cipi_node_version', (string) $cfg['version']);
        }
    }
    if (!test('[ -f {{release_path}}/Cargo.toml ]')) {
        throw new \RuntimeException('Cargo.toml not found in the repository root — is this a Laravel Rust app?');
    }
    if (!test('[ -x /opt/cipi/rust/bin/cargo ]')) {
        throw new \RuntimeException('Rust is not installed on this server — as root: cipi rust install');
    }
    // The toolchain the repository pins (rust-toolchain.toml, or the older
    // rust-toolchain): only its channel is read, here, as the app. Root
    // installs it when it is not on the server yet (cipi-rust-toolchain) and
    // answers with the directory of its cargo. No file: the server's stable.
    $channel = trim(run('cd {{release_path}} && f=""; for n in rust-toolchain.toml rust-toolchain; do if [ -f "$n" ]; then f="$n"; break; fi; done; '
        . '[ -n "$f" ] || exit 0; '
        . 'c=$(grep -E "^[[:space:]]*channel[[:space:]]*=" "$f" | head -n 1 | cut -d= -f2- | cut -d"#" -f1 | tr -d "\"\'[:space:]"); '
        . 'if [ -z "$c" ] && ! grep -qE "^[[:space:]]*\\[" "$f"; then c=$(grep -vE "^[[:space:]]*(#|$)" "$f" | head -n 1 | tr -d "[:space:]"); fi; '
        . 'printf "%s" "$c"'));
    if ($channel !== '' && $channel !== 'stable') {
        if (!preg_match('/^(beta|nightly|[0-9]{1,2}\.[0-9]{1,3}(\.[0-9]{1,3})?|(nightly|beta)-20[0-9]{2}-[01][0-9]-[0-3][0-9])$/', $channel)) {
            throw new \RuntimeException('rust-toolchain.toml asks for "' . substr($channel, 0, 60) . '": not a channel Cipi installs '
                . '(stable, beta, nightly, a version such as 1.99.0, nightly-YYYY-MM-DD).');
        }
        $lines = array_values(array_filter(array_map('trim', explode("\n",
            cipi_build_run('sudo -n /usr/local/bin/cipi-rust-toolchain __CIPI_APP_USER__ ' . $channel)))));
        $bin = (string) end($lines);
        if (!preg_match('#^/opt/cipi/rust/rustup/toolchains/[A-Za-z0-9._-]+/bin$#', $bin)) {
            throw new \RuntimeException('The toolchain ' . $channel . ' of rust-toolchain.toml could not be prepared.');
        }
        set('cipi_rust_path', $bin);
        writeln('<info>Rust ' . $channel . ' (rust-toolchain.toml)</info>');
    }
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
        $build = (int) get('cipi_build_timeout', 3600);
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
task('rust:assets', function () {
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
    if (get('cipi_rust_ssr') && !test('[ -f {{release_path}}/bootstrap/ssr/app.js ]')) {
        warning('Inertia SSR is on and the build left no bootstrap/ssr/app.js: pages will be rendered in the browser. '
            . 'The frontend build has to be the one that writes it (npm run build:ssr) — as root: cipi app edit __CIPI_APP_USER__ --build="npm run build:ssr"');
    }
});
// cipi:build-timeout end

// cipi:rust-driver — the driver of the app's database is compiled into the
// binary: a Cargo feature of laravel-rust (database-postgres, database-mysql,
// database-sqlite), and Laravel's skeleton enables database-postgres alone.
// Without the one DATABASE_URL asks for, the build goes through — minutes of
// it — and the app fails at its first query ("uses an unsupported or disabled
// driver"). So before the frontend and the build, cargo is asked which
// features the build has (cargo metadata: what it resolves, not what
// Cargo.toml seems to say — a workspace dependency or a feature of the app's
// own is read as cargo reads it), and a driver that is missing is added to
// this build: cargo build --features <dependency>/<driver>, which does what
// naming it in Cargo.toml does. The repository is not changed, and neither is
// its Cargo.lock. Where it cannot be added — laravel-rust is not a dependency
// of the package this repository builds — the deploy stops here, before
// anything is built, and says what to change. Where cargo cannot say at all,
// it is a warning, and the build goes on.
set('cipi_rust_build_args', '');
task('rust:driver', function () {
    $scheme = trim(run('grep -E "^DATABASE_URL=" {{deploy_path}}/shared/.env 2>/dev/null | tail -n 1 | cut -d= -f2- | tr -d "\"\'" | cut -d: -f1'));
    $drivers = ['postgres' => ['database-postgres', 'PostgreSQL'], 'postgresql' => ['database-postgres', 'PostgreSQL'],
        'mysql' => ['database-mysql', 'MySQL'], 'mariadb' => ['database-mysql', 'MariaDB'], 'sqlite' => ['database-sqlite', 'SQLite']];
    if (!isset($drivers[$scheme])) {
        return;
    }
    [$feature, $engine] = $drivers[$scheme];
    $cd = '{{cipi_rust_env}} && cd {{release_path}} && ';
    // A Cargo.lock that is committed is not touched (--locked); one that is
    // not is cargo's to write, and is taken away again: rust:build tells a
    // repository with its lock from one without by the file.
    $committed = test('[ -f {{release_path}}/Cargo.lock ]');
    // cargo's answer is every package of the build, megabytes of it: jq keeps
    // the features of laravel-rust and the name the package cargo builds here
    // gives that dependency — empty when it is not a dependency of its own
    // (a workspace without a root package, a crate in between).
    $ask = function (string $features) use ($cd, $committed) {
        $meta = json_decode(cipi_build_run($cd . '(cargo metadata --format-version 1' . ($committed ? ' --locked' : '') . $features . ' 2>/dev/null'
            . ' | jq -c \'[.packages[] | select(.name == "laravel-rust") | .id] as $ids | .resolve.root as $root'
            . ' | {known: ($ids | length > 0), features: [.resolve.nodes[] | select(.id as $i | $ids | any(. == $i)) | .features[]],'
            . ' dep: (if $root == null or ((.workspace_default_members // [$root]) != [$root]) then "" else'
            . ' ([.packages[] | select(.id == $root) | .dependencies[] | select(.name == "laravel-rust" and .kind == null and .optional == false)'
            . ' | (.rename // .name)] | .[0] // "") end)}\' 2>/dev/null) || true'), true);
        if (!$committed) {
            run('rm -f {{release_path}}/Cargo.lock');
        }
        return is_array($meta) && ($meta['known'] ?? false) === true ? $meta : null;
    };
    $meta = $ask('');
    if ($meta === null) {
        // cargo did not answer (the build will say why), or laravel-rust is
        // not a dependency under that name: what Cargo.toml says, as a hint.
        if (!test('grep -q "' . $feature . '" {{release_path}}/Cargo.toml')) {
            warning('DATABASE_URL in ~/shared/.env is a ' . $engine . ' database, which needs the "' . $feature . '" feature of laravel-rust, '
                . 'and Cargo.toml does not name it: without it the app will not connect to its database.');
        }
        return;
    }
    $have = array_map('strval', (array) ($meta['features'] ?? []));
    if (in_array($feature, $have, true)) {
        writeln('<info>Database driver</info> ' . $feature);
        return;
    }
    $built = array_values(array_filter($have, fn ($f) => str_starts_with((string) $f, 'database-')));
    $built = $built ? implode(', ', $built) : 'no database driver';
    // Added to this build, and asked again: the build is given the feature
    // only once cargo says it has it.
    $dep = (string) ($meta['dep'] ?? '');
    $why = 'laravel-rust is not a dependency of the package cargo builds in this repository';
    $said = '';
    if (preg_match('/^[A-Za-z0-9_-]{1,64}$/', $dep)) {
        $with = $ask(' --features ' . $dep . '/' . $feature);
        if ($with !== null && in_array($feature, array_map('strval', (array) ($with['features'] ?? [])), true)) {
            set('cipi_rust_build_args', ' --features ' . $dep . '/' . $feature);
            writeln('<info>Database driver</info> ' . $feature . ' <comment>— added to this build by Cipi (cargo build --features ' . $dep . '/' . $feature . '): '
                . 'the database of this app is ' . $engine . ', and Cargo.toml builds laravel-rust with ' . $built . '</comment>');
            return;
        }
        // cargo refused, or could not reach its registry: its own words, a few
        // lines of them, go under the message.
        $why = 'cargo did not take --features ' . $dep . '/' . $feature;
        $said = trim(cipi_build_run($cd . '(cargo metadata --format-version 1' . ($committed ? ' --locked' : '') . ' --features ' . $dep . '/' . $feature
            . ' 2>&1 >/dev/null | grep -vE "^[[:space:]]*((Locking|Updating|Downloading|Downloaded|Blocking|Adding)[[:space:]]|$)" | head -n 8 | cut -c1-240) || true'));
        if (!$committed) {
            run('rm -f {{release_path}}/Cargo.lock');
        }
    }
    throw new \RuntimeException(
        'The database of this app is ' . $engine . ' (DATABASE_URL in ~/shared/.env) and the binary of this repository would have no driver for it: '
        . 'laravel-rust is built with ' . $built . ', and ' . $engine . ' needs ' . $feature . '. '
        . 'Cipi adds a missing driver to the build where it can, and here it could not: ' . $why . '. '
        . 'Stopped before the build — it would end at "uses an unsupported or disabled driver". One of:' . "\n"
        . '  - keep ' . $engine . ': add "' . $feature . '" to the features of laravel-rust in Cargo.toml, commit, deploy again;' . "\n"
        . ($feature === 'database-postgres' ? '' :
          '  - use PostgreSQL, which Laravel\'s skeleton is built for — as root: cipi db install pgsql (once), '
        . 'cipi db create --name=<name> --engine=pgsql --app=__CIPI_APP_USER__, then DATABASE_URL=postgres://<name>:<password>@127.0.0.1:5432/<name> '
        . 'with cipi app env __CIPI_APP_USER__;' . "\n")
        . '  - an app that does not read DATABASE_URL: take the line out of its .env (cipi app env __CIPI_APP_USER__).'
        . ($said === '' ? '' : "\n" . 'cargo said:' . "\n  " . str_replace("\n", "\n  ", $said))
    );
});
after('rust:config', 'rust:driver');

// The binary: a release build at lower priority (the site of the previous
// release is serving on the same CPUs) — with the driver rust:driver found
// missing, when it found one (cipi_rust_build_args) — then the one executable
// this app runs, copied into the release so that every release — and a
// rollback — has its own.
task('rust:build', function () {
    $cd = '{{cipi_rust_env}} && cd {{release_path}} && ';
    $locked = '';
    if (test('[ -f {{release_path}}/Cargo.lock ]')) {
        $locked = ' --locked';
    } else {
        writeln('<comment>No Cargo.lock in the repository — every deploy resolves the dependencies again (commit Cargo.lock for reproducible builds)</comment>');
    }
    run('mkdir -p {{cipi_rust_target}}');
    cipi_build_run($cd . 'nice -n 10 cargo build --release' . $locked . get('cipi_rust_build_args', ''));

    $bin = (string) get('cipi_rust_bin');
    if ($bin === '') {
        $meta = json_decode(run($cd . 'cargo metadata --no-deps --format-version 1 2>/dev/null'), true);
        $root = rtrim(run('cd {{release_path}} && pwd -P'), '/') . '/Cargo.toml';
        $bins = [];
        $default = '';
        foreach (($meta['packages'] ?? []) as $package) {
            $isRoot = ($package['manifest_path'] ?? '') === $root;
            if ($isRoot && !empty($package['default_run'])) {
                $default = (string) $package['default_run'];
            }
            foreach (($package['targets'] ?? []) as $target) {
                if (in_array('bin', $target['kind'] ?? [], true)) {
                    $bins[] = (string) $target['name'];
                }
            }
        }
        $bins = array_values(array_unique($bins));
        if ($default !== '') {
            $bin = $default;
        } elseif (count($bins) === 1) {
            $bin = $bins[0];
        } elseif (count($bins) === 0) {
            throw new \RuntimeException('Cargo.toml builds no binary — a Laravel Rust app has a src/main.rs');
        } else {
            throw new \RuntimeException('Cargo.toml builds several binaries (' . implode(', ', $bins) . '): set default-run in Cargo.toml, '
                . 'or as root: cipi app edit __CIPI_APP_USER__ --rust-bin=<name>');
        }
    }
    if (!preg_match('/^[A-Za-z0-9_][A-Za-z0-9_.-]{0,63}$/', $bin)) {
        throw new \RuntimeException('Not a binary name: ' . $bin);
    }
    if (!test('[ -f {{cipi_rust_target}}/release/' . $bin . ' ]')) {
        throw new \RuntimeException('The build did not leave {{cipi_rust_target}}/release/' . $bin);
    }
    run('mkdir -p {{release_path}}/bin && install -m 755 {{cipi_rust_target}}/release/' . $bin . ' {{release_path}}/bin/app');
    writeln('<info>bin/app</info> ← ' . $bin);
});
// cipi:rust-driver end

// Migrations are compiled into the binary; --force because APP_ENV is
// production. Before the switch: the new release starts on the new schema.
// Turned off with: cipi app deploy-config <app> --no-migrate
task('rust:migrate', function () {
    run('cd {{release_path}} && ./bin/app migrate --force');
});

// Blue/green: start this release on the idle slot, wait for it, move nginx,
// restart the queue worker on it.
task('rust:switch', function () {
    run('sudo -n /usr/local/bin/cipi-node-switch __CIPI_APP_USER__ {{release_path}}');
});

task('rust:switch-current', function () {
    run('sudo -n /usr/local/bin/cipi-node-switch __CIPI_APP_USER__ current');
});

// A schedule:run of the previous release that is repeating sub-minute tasks
// stops now instead of at the end of its minute.
task('rust:scheduler', function () {
    run('cd {{deploy_path}}/current && ./bin/app schedule:interrupt >/dev/null 2>&1 || true');
});

desc('Deploy a Laravel Rust app');
task('deploy', [
    'deploy:prepare',
    'rust:config',
    'rust:assets',
    'rust:build',
    __CIPI_RUST_MIGRATE__
    'rust:switch',
    'deploy:publish',
]);

__CIPI_RUST_SCHEDULER__
after('rollback', 'rust:switch-current');
after('deploy:failed', 'deploy:unlock');
