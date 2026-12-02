<?php
namespace Deployer;
require 'recipe/common.php';

// WordPress app (cipi app create --wordpress): zero-downtime releases.
//   releases/<n>   the commit, with Composer's packages when the repository has a
//                  composer.json (Bedrock, plugins from wpackagist) and the asset
//                  build when the app has one;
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

// Where WordPress is in the release: "" (WordPress at the root of the repository)
// or "web" (Bedrock: WordPress in web/wp, the content in web/app).
set('cipi_docroot', '__CIPI_DOCROOT__');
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

// The release has a WordPress to serve before it goes live: otherwise the site
// would answer with errors until the next deploy.
task('wordpress:verify', function () {
    $root = '{{release_path}}' . (get('cipi_docroot') === '' ? '' : '/' . get('cipi_docroot'));
    $core = get('cipi_docroot') === 'web' ? $root . '/wp' : $root;
    if (!test("[ -f {$root}/index.php ]")) {
        throw new \RuntimeException('index.php not found in the release' . (get('cipi_docroot') === '' ? '' : ' (' . get('cipi_docroot') . '/)') . ' — is this a WordPress repository?');
    }
    if (!test("[ -f {$core}/wp-settings.php ]")) {
        throw new \RuntimeException(get('cipi_docroot') === 'web'
            ? 'web/wp/wp-settings.php not found — Bedrock installs WordPress with Composer: is roots/wordpress in composer.json?'
            : 'wp-settings.php not found — commit WordPress itself to the repository, or require it with Composer');
    }
});

desc('Deploy a WordPress app');
task('deploy', [
    'deploy:prepare',
    'wordpress:vendors',
    'cipi:node_build',
    'wordpress:verify',
    'deploy:publish',
]);

// A deploy that fails releases its own lock: the next one starts without
// `cipi deploy <app> --unlock`.
after('deploy:failed', 'deploy:unlock');
