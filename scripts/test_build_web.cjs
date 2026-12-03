const assert = require('node:assert/strict');
const { spawnSync } = require('node:child_process');
const { copyFile, mkdir, mkdtemp, readFile, rm, writeFile } = require('node:fs/promises');
const { tmpdir } = require('node:os');
const { basename, dirname, join, resolve } = require('node:path');
const { test } = require('node:test');

const fixturePrefix = 'arbormed-web-release-test-';
const bash = process.env.ARBORMED_TEST_BASH || 'bash';

async function fixture(t) {
    const root = await mkdtemp(join(tmpdir(), fixturePrefix));
    t.after(async () => {
        if (dirname(resolve(root)) === resolve(tmpdir()) && basename(root).startsWith(fixturePrefix)) {
            await rm(root, { recursive: true, force: true, maxRetries: 5, retryDelay: 100 });
        }
    });
    const repo = join(root, 'repo');
    const sdk = join(root, 'sdk');
    const app = join(repo, 'apps', 'student_app');
    const scripts = join(repo, 'scripts');
    await mkdir(scripts, { recursive: true });
    await mkdir(app, { recursive: true });
    await mkdir(join(sdk, 'bin'), { recursive: true });
    await copyFile(join(__dirname, 'build_web.sh'), join(scripts, 'build_web.sh'));
    await writeFile(join(repo, '.gitignore'), 'build/\n');
    const source = join(app, 'source.txt');
    await writeFile(source, 'approved input\n');
    await writeFile(join(sdk, 'bin', 'flutter'), `#!/usr/bin/env bash
set -euo pipefail
if [[ "$1" == build ]]; then
    mkdir -p build/web
    printf 'web bundle\n' > build/web/main.dart.js
    if [[ "$ARBORMED_TEST_BUILD" == fail ]]; then exit 7; fi
    if [[ "$ARBORMED_TEST_BUILD" != missing ]]; then printf 'wasm\n' > build/web/sqlite3.wasm; fi
    if [[ "$ARBORMED_TEST_BUILD" == edit ]]; then printf 'changed during compilation\n' > source.txt; fi
fi
`, { mode: 0o755 });
    function git(...args) {
        const result = spawnSync('git', args, { cwd: repo, encoding: 'utf8' });
        assert.ifError(result.error);
        assert.equal(result.status, 0, result.stderr);
        return result.stdout.trim();
    }
    git('init', '--quiet');
    git('add', '.');
    git('-c', 'user.name=ArborMed test', '-c', 'user.email=fixture@example.test', 'commit', '--quiet', '-m', 'Fixture');
    return {
        app, source, stamp: join(app, 'build', 'web', 'release.json'), commit: git('rev-parse', 'HEAD'),
        build(mode = 'clean') {
            const result = spawnSync(bash, ['scripts/build_web.sh'], {
                cwd: repo, encoding: 'utf8', timeout: 15_000,
                env: { ...process.env, FLUTTER_ROOT: sdk.replaceAll('\\', '/'), ARBORMED_TEST_BUILD: mode },
            });
            assert.ifError(result.error);
            return result;
        },
    };
}

test('stamps the approved commit from a clean checkout', async t => {
    const release = await fixture(t);
    const result = release.build();
    assert.equal(result.status, 0, result.stderr);
    assert.deepEqual(JSON.parse(await readFile(release.stamp, 'utf8')), { commit: release.commit });
});

for (const state of ['edited source', 'untracked input', 'changed during build', 'missing output', 'failed rebuild']) {
    test(`rejects ${state} without leaving release metadata`, async t => {
        const release = await fixture(t);
        if (state === 'edited source') await writeFile(release.source, 'working copy\n');
        if (state === 'untracked input') await writeFile(join(release.app, 'extra.txt'), 'working copy\n');
        if (state === 'failed rebuild') {
            const first = release.build();
            assert.equal(first.status, 0, first.stderr);
            await readFile(release.stamp);
        }
        const mode = { 'changed during build': 'edit', 'missing output': 'missing', 'failed rebuild': 'fail' }[state];
        const result = release.build(mode);
        assert.notEqual(result.status, 0);
        if (mode === undefined || mode === 'edit') assert.match(result.stderr, /clean checkout/);
        if (mode === 'fail') assert.equal(result.status, 7);
        if (mode === 'missing') assert.equal(await readFile(join(release.app, 'build', 'web', 'main.dart.js'), 'utf8'), 'web bundle\n');
        await assert.rejects(readFile(release.stamp), { code: 'ENOENT' });
    });
}
