<?php
namespace Deployer;
require 'recipe/common.php';

// WordPress app (cipi app create --wordpress): zero-downtime releases.
//   releases/<n>   the commit, with Composer's packages when the repository has a
//                  composer.json (Bedrock, Radicle, plugins from wpackagist), the
//                  asset build when the app has one, and Acorn's caches when it
//                  has Acorn;
//   shared/        what outlives a release: the uploads, the .env, and Cipi's
//                  wp-config.php that reads it (Bedrock reads .env itself);
//   current        moves to the new release only once it is complete — a deploy
//                  that fails leaves the site as it was.

set('application', '__CIPI_APP_USER__');
set('repository', '__CIPI_REPOSITORY__');
set('branch', '__CIPI_BRANCH__');
set('deploy_path', '__CIPI_DEPLOY_PATH__');
set('keep_releases', __CIPI_KEEP_RELEASES__);
set('git_ssh_command', 'ssh -i __CIPI_DEPLOY_PATH__/.ssh/id_ed25519 -o StrictHostKeyChecking=accept-new');
set('bin/php', '/usr/bin/php__CIPI_PHP_VERSION__');
set('bin/composer', '/usr/bin/php__CIPI_PHP_VERSION__ /usr/local/bin/composer');
// Seconds a command of the deploy may run (cipi app deploy-config --step-timeout);
// the frontend build has its own, cipi_build_timeout, below.
set('default_timeout', __CIPI_STEP_TIMEOUT__);

// Where WordPress is in the release: "" (WordPress at the root of the repository),
// "web" (Bedrock: WordPress in web/wp, the content in web/app) or "public"
// (Radicle: WordPress in public/wp, the content in public/content). cipi_wp_core
// is WordPress itself, relative to the release ("" for its root).
set('cipi_docroot', '__CIPI_DOCROOT__');
set('cipi_wp_core', '__CIPI_WP_CORE__');
set('shared_files', __CIPI_SHARED_FILES__);
set('shared_dirs', __CIPI_SHARED_DIRS__);
// PHP-FPM runs as the app's user, the one that deploys: nothing to chmod.
set('writable_dirs', []);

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

// Optional frontend build (script written by cipi when node_build is set).
task('cipi:node_build', function () {
    cipi_build_run('test ! -x {{deploy_path}}/.deployer/node-build.sh || {{deploy_path}}/.deployer/node-build.sh {{release_path}}');
});
// cipi:build-timeout end

// Composer, when the repository has a composer.json: Bedrock, or plugins and
// themes required from wpackagist. A WordPress committed whole has none.
task('wordpress:vendors', function () {
    if (test('[ -f {{release_path}}/composer.json ]')) {
        run('cd {{release_path}} && {{bin/composer}} {{composer_action}} {{composer_options}} 2>&1');
    } else {
        writeln('<comment>No composer.json — nothing to install</comment>');
    }
});

// Acorn in Radicle: its caches — configuration, routes, views, icons — built
// in the release before it goes live. They name the release's own paths, so
// they are never shared. acorn optimize answers 0 even when it cached nothing
// (WordPress not installed yet, the database out of reach): the
// configuration's cache is what tells. Without it Acorn still works, slower —
// a warning, not a failed deploy. Radicle only: on Bedrock (Sage's Acorn)
// vendor/bin/acorn loads Bedrock's configuration a second time and stops
// (WP_HOME defined twice); there Acorn is run as `wp acorn`.
task('wordpress:acorn', function () {
    if (get('cipi_docroot') !== 'public' || !test('[ -f {{release_path}}/vendor/bin/acorn ]')) {
        return;
    }
    $cache = '{{release_path}}/storage/framework/cache/config.php';
    run('cd {{release_path}} && {{bin/php}} vendor/bin/acorn optimize > /dev/null 2>&1 || true');
    if (test("[ -f {$cache} ]")) {
        writeln('<info>Acorn: configuration, routes and views cached</info>');
    } else {
        warning('Acorn cached nothing (is WordPress installed, is the database reachable?): the site works, uncached. Next deploy tries again.');
    }
});

// The release has a WordPress to serve before it goes live: otherwise the site
// would answer with errors until the next deploy.
task('wordpress:verify', function () {
    $docroot = get('cipi_docroot');
    $root = '{{release_path}}' . ($docroot === '' ? '' : '/' . $docroot);
    $coreDir = get('cipi_wp_core');
    $core = '{{release_path}}' . ($coreDir === '' ? '' : '/' . $coreDir);
    if (!test("[ -f {$root}/index.php ]")) {
        throw new \RuntimeException('index.php not found in the release' . ($docroot === '' ? '' : ' (' . $docroot . '/)') . ' — is this a WordPress repository?');
    }
    if (!test("[ -f {$core}/wp-settings.php ]")) {
        if ($docroot === 'web') {
            throw new \RuntimeException('web/wp/wp-settings.php not found — Bedrock installs WordPress with Composer: is roots/wordpress in composer.json?');
        }
        if ($docroot === 'public') {
            throw new \RuntimeException('public/wp/wp-settings.php not found — Radicle installs WordPress with Composer: is extra.wordpress-install-dir public/wp in composer.json?');
        }
        throw new \RuntimeException('wp-settings.php not found — commit WordPress itself to the repository, or require it with Composer');
    }
});

desc('Deploy a WordPress app');
task('deploy', [
    'deploy:prepare',
    'wordpress:vendors',
    'cipi:node_build',
    'wordpress:acorn',
    'wordpress:verify',
    'deploy:publish',
]);

// A deploy that fails releases its own lock: the next one starts without
// `cipi deploy <app> --unlock`.
after('deploy:failed', 'deploy:unlock');
