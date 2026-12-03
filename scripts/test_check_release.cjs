const assert = require('node:assert/strict');
const { spawn } = require('node:child_process');
const { once } = require('node:events');
const { createServer } = require('node:http');
const { join } = require('node:path');
const { test } = require('node:test');

const backendCommit = 'a'.repeat(40);
const webCommit = 'b'.repeat(40);
const differentCommit = 'c'.repeat(40);

function runCheck(backend, web, backendSha = backendCommit) {
    const child = spawn(process.execPath, [
        join(__dirname, 'check_release.cjs'), backend, web, backendSha, webCommit,
    ]);
    let stdout = '';
    let stderr = '';
    child.stdout.setEncoding('utf8').on('data', chunk => { stdout += chunk; });
    child.stderr.setEncoding('utf8').on('data', chunk => { stderr += chunk; });
    return once(child, 'close').then(([code]) => ({ code, stdout, stderr }));
}

for (const fixture of [
    { name: 'accepts matching releases and readiness' },
    { name: 'rejects a stale web deployment', webSha: differentCommit, error: /Web commit mismatch/ },
    { name: 'rejects a web SPA fallback', webType: 'text/html', error: /expected JSON/ },
    { name: 'rejects a backend changed after the metadata check', healthSha: differentCommit, error: /did not confirm the approved commit/ },
    { name: 'rejects an unhealthy backend', healthStatus: 503, error: /\/health: HTTP 503/ },
    { name: 'rejects an abbreviated approval', approvedSha: 'abc', error: /Usage:/ },
]) {
    test(fixture.name, { timeout: 5000 }, async () => {
        const requested = [];
        const serve = web => createServer((request, response) => {
            requested.push(request.url);
            if (request.url === '/health') {
                response.writeHead(fixture.healthStatus ?? 200, {
                    'Content-Type': 'application/json',
                    'X-ArborMed-Commit': fixture.healthSha ?? backendCommit,
                }).end(JSON.stringify({ status: fixture.healthStatus ? 'degraded' : 'ok' }));
                return;
            }
            if (request.url !== '/release.json') {
                response.writeHead(404).end();
                return;
            }
            response.writeHead(200, {
                'Content-Type': web ? fixture.webType ?? 'application/json' : 'application/json',
            }).end(JSON.stringify({ commit: web ? fixture.webSha ?? webCommit : backendCommit }));
        });
        const backend = serve(false);
        const web = serve(true);
        for (const server of [backend, web]) server.listen(0, '127.0.0.1');
        try {
            await Promise.all([once(backend, 'listening'), once(web, 'listening')]);
            const url = server => 'http://127.0.0.1:' + server.address().port;
            const result = await runCheck(url(backend), url(web), fixture.approvedSha);
            if (fixture.error) {
                assert.equal(result.code, 1);
                assert.match(result.stderr, fixture.error);
            } else {
                assert.equal(result.code, 0, result.stderr);
                assert.match(result.stdout, /Backend readiness confirmed/);
                assert.deepEqual(requested, ['/release.json', '/release.json', '/health']);
            }
        } finally {
            await Promise.all([backend, web].map(server => {
                server.closeAllConnections();
                return new Promise(resolve => server.close(resolve));
            }));
        }
    });
}
