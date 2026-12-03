const [backend, web, backendCommit, webCommit] = process.argv.slice(2);
const fullCommit = /^[0-9a-f]{40}$/;

async function read(base, path) {
    const url = new URL(path, base);
    const response = await fetch(url, {
        cache: 'no-store',
        redirect: 'error',
        signal: AbortSignal.timeout(45_000),
    });
    if (response.status !== 200) throw new Error(`${url}: HTTP ${response.status}`);
    if (!response.headers.get('content-type')?.includes('application/json')) {
        throw new Error(`${url}: expected JSON`);
    }
    return { body: await response.json(), headers: response.headers };
}

async function main() {
    if (!backend || !web || !fullCommit.test(backendCommit) || !fullCommit.test(webCommit)) {
        throw new Error('Usage: node scripts/check_release.cjs <backend-url> <web-url> <backend-sha> <web-sha>');
    }
    const builds = await Promise.all([read(backend, '/release.json'), read(web, '/release.json')]);
    for (const [index, [name, expected]] of [['Backend', backendCommit], ['Web', webCommit]].entries()) {
        const actual = builds[index].body?.commit;
        if (actual !== expected) throw new Error(`${name} commit mismatch: expected ${expected}, served ${actual ?? 'unknown'}`);
        console.log(`${name} commit ${actual}`);
    }
    const health = await read(backend, '/health');
    if (health.body?.status !== 'ok' || health.headers.get('x-arbormed-commit') !== backendCommit) {
        throw new Error('Backend readiness did not confirm the approved commit');
    }
    console.log('Backend readiness confirmed');
}

main().catch(error => {
    console.error(error.message);
    process.exitCode = 1;
});
