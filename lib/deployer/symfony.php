<?php
namespace Deployer;
require 'recipe/common.php';

// Symfony app (cipi app create --symfony): zero-downtime releases.
//   releases/<n>   the commit, Composer's packages (--no-dev), the asset build
//                  when the app has one, AssetMapper's files, the prod cache warmed;
//   shared/        what outlives a release: .env (linked as .env.local, read
//                  after the .env of the repository), var/log, var/sessions;
//   current        moves to the new release only once it is complete — after the
//                  Doctrine migrations — so a deploy that fails leaves the site
//                  as it was.

set('application', '__CIPI_APP_USER__');
set('repository', '__CIPI_REPOSITORY__');
set('branch', '__CIPI_BRANCH__');
set('deploy_path', '__CIPI_DEPLOY_PATH__');
set('keep_releases', __CIPI_KEEP_RELEASES__);
set('git_ssh_command', 'ssh -i __CIPI_DEPLOY_PATH__/.ssh/id_ed25519 -o StrictHostKeyChecking=accept-new');
set('bin/php', '/usr/bin/php__CIPI_PHP_VERSION__');
set('bin/composer', '/usr/bin/php__CIPI_PHP_VERSION__ /usr/local/bin/composer');
set('bin/console', '{{bin/php}} {{release_path}}/bin/console');
// Seconds a command of the deploy may run (cipi app deploy-config --step-timeout);
// the frontend build has its own, cipi_build_timeout, below.
set('default_timeout', __CIPI_STEP_TIMEOUT__);

set('cipi_docroot', '__CIPI_DOCROOT__');
set('shared_files', __CIPI_SHARED_FILES__);
set('shared_dirs', __CIPI_SHARED_DIRS__);
// PHP-FPM runs as the app's user, the one that deploys: nothing to chmod.
set('writable_dirs', []);
// Composer's scripts (Flex's cache:clear, assets:install) run with APP_ENV from
// .env.local: prod, without the dev packages.
set('composer_options', '--verbose --prefer-dist --no-progress --no-interaction --no-dev --optimize-autoloader');

host('localhost')
    ->set('remote_user', '__CIPI_APP_USER__')
    ->set('deploy_path', '__CIPI_DEPLOY_PATH__')
    ->set('ssh_arguments', ['-o StrictHostKeyChecking=accept-new', '-i __CIPI_DEPLOY_PATH__/.ssh/id_ed25519']);

// cipi:build-timeout — Deployer stops a command after default_timeout (300
// seconds unless the app says otherwise, above), and the frontend build is the
// one step of a deploy that can take longer than that: what runs through
// cipi_build_run() gets cipi_build_timeout seconds — 1800, or what cipi app
// deploy-config --build-timeout says. Every other step keeps the default.
set('cipi_build_timeout', __CIPI_BUILD_TIMEOUT__);
if (!function_exists(__NAMESPACE__ . '\\cipi_build_run')) {
    function cipi_build_run(string $command): string
    {
        $default = get('default_timeout', 300);
        $build = (int) get('cipi_build_timeout', 1800);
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

// Optional frontend build (script written by cipi when node_build is set): Encore, Vite.
task('cipi:node_build', function () {
    cipi_build_run('test ! -x {{deploy_path}}/.deployer/node-build.sh || {{deploy_path}}/.deployer/node-build.sh {{release_path}}');
});
// cipi:build-timeout end

// The app's environment, ~/shared/.env (cipi app env <app>), is the release's
// .env.local: the .env committed in the repository keeps its defaults, and
// what the server says wins.
task('symfony:env', function () {
    run('ln -nfs {{deploy_path}}/shared/.env {{release_path}}/.env.local');
    if (test('[ -f {{release_path}}/.env.local.php ]')) {
        warning('.env.local.php is in the repository: Symfony reads it and not .env or .env.local — ~/shared/.env is not used. Remove it from Git, or run composer dump-env in a build step of your own.');
    }
});
after('deploy:shared', 'symfony:env');

task('symfony:verify', function () {
    if (!test('[ -f {{release_path}}/bin/console ]')) {
        throw new \RuntimeException('bin/console not found in the release — is this a Symfony repository?');
    }
    if (!test('[ -f {{release_path}}/{{cipi_docroot}}/index.php ]')) {
        throw new \RuntimeException('{{cipi_docroot}}/index.php not found in the release — the front controller nginx serves');
    }
});

// AssetMapper: the importmap's packages and the compiled assets, in the release
// (public/assets is each release's own). Nothing without symfony/asset-mapper.
task('symfony:assets', function () {
    if (!test('[ -d {{release_path}}/vendor/symfony/asset-mapper ]')) {
        return;
    }
    if (test('[ -f {{release_path}}/importmap.php ]')) {
        run('cd {{release_path}} && {{bin/console}} importmap:install --no-interaction');
    }
    run('cd {{release_path}} && {{bin/console}} asset-map:compile --no-interaction');
});

// The prod cache of this release, warmed before it serves a request.
task('symfony:cache', function () {
    run('cd {{release_path}} && {{bin/console}} cache:clear --no-interaction');
});

// Doctrine migrations, when the bundle is there; turned off with
// cipi app deploy-config <app> --no-migrate.
task('symfony:migrate', function () {
    if (!test('[ -d {{release_path}}/vendor/doctrine/doctrine-migrations-bundle ]')) {
        writeln('<comment>No doctrine/doctrine-migrations-bundle — no migrations to run</comment>');
        return;
    }
    run('cd {{release_path}} && {{bin/console}} doctrine:migrations:migrate --no-interaction --allow-no-migration');
});

desc('Deploy a Symfony app');
task('deploy', [
    'deploy:prepare',
    'symfony:verify',
    'deploy:vendors',
    'cipi:node_build',
    'symfony:assets',
    'symfony:cache',
    __CIPI_SYMFONY_MIGRATE__
    'deploy:publish',
]);

// Messenger workers (cipi worker add <app> --queue=async) run the code of the
// release they started in: each finishes the message in hand, then starts
// again on this one. With Messenger or the Scheduler installed and no worker,
// messages wait: said here, where the operator is looking.
task('symfony:workers', function () {
    $conf = '/etc/supervisor/conf.d/__CIPI_APP_USER__.conf';
    $has = test('grep -q "^\\[program:__CIPI_APP_USER__-worker-" ' . $conf . ' 2>/dev/null');
    if ($has) {
        run('sudo -n /usr/local/bin/cipi-worker restart __CIPI_APP_USER__');
    }
    if (!$has && test('[ -d {{release_path}}/vendor/symfony/messenger ]')
        && test('grep -qE "^[[:space:]]+(dsn:|[A-Za-z0-9_]+:[[:space:]]*.*(MESSENGER_TRANSPORT_DSN|://))" {{release_path}}/config/packages/messenger.yaml 2>/dev/null')) {
        writeln('<comment>symfony/messenger has a transport and no worker runs: what is sent to it waits — as root: cipi worker add __CIPI_APP_USER__ --queue=async</comment>');
    }
    if (test('[ -d {{release_path}}/vendor/symfony/scheduler ]')
        && !test('grep -q "^\\[program:__CIPI_APP_USER__-worker-scheduler_" ' . $conf . ' 2>/dev/null')) {
        writeln('<comment>symfony/scheduler is installed and nothing runs its schedule — as root: cipi worker add __CIPI_APP_USER__ --queue=scheduler_default</comment>');
    }
});
after('deploy:publish', 'symfony:workers');
after('rollback', 'symfony:workers');

// A deploy that fails releases its own lock: the next one starts without
// `cipi deploy <app> --unlock`.
after('deploy:failed', 'deploy:unlock');
