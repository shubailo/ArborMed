const assert = require('node:assert/strict');
const { spawn } = require('node:child_process');
const fs = require('node:fs/promises');
const http = require('node:http');
const os = require('node:os');
const path = require('node:path');
const { test } = require('node:test');

const probe = process.env.ARBORMED_QUIZ_PROBE;
if (!probe) throw new Error('ARBORMED_QUIZ_PROBE must point to the compiled Flutter browser probe');
const database = process.env.ARBORMED_QUIZ_RUNTIME_DATABASE_URL;

test(`real browser tabs preserve newer progress on reload${database ? ' against PostgreSQL' : ''}`, { timeout: 90000 }, async () => {
    const profile = await fs.mkdtemp(path.join(os.tmpdir(), 'arbormed-quiz-probe-'));
    const steps = new Map();
    const waiting = new Map();
    const replayRequests = [];
    const receipts = new Map();
    const responseIds = { 1: '9007199254740993', 2: '9007199254740994' };
    const expected = {
        total: 2, correct: 2, bloom: 2, streak: 5, mastery: 70, levelCount: 9,
        pending: 0, responseId: responseIds[2],
    };
    let runtime, firstSubmission, malformedCount = 0, finish, fail;
    const done = new Promise((resolve, reject) => { finish = resolve; fail = reject; });
    const coordinator = `<!doctype html><meta charset="utf-8"><script>
        const wait = name => fetch('/wait/' + name);
        const open = phase => window.open('/?phase=' + phase, '_blank');
        (async () => {
            const a = open('A');
            await wait('initial-A');
            a.location.href = '/?phase=A-reloaded';
            await wait('offline-reopened');
            open('B');
            await Promise.all([wait('result-A-reloaded'), wait('result-B')]);
            open('reopened');
        })().catch(error => fetch('/steps/error', { method: 'POST', body: JSON.stringify(String(error)) }));
    </script>`;
    const types = {
        '.html': 'text/html', '.js': 'application/javascript', '.wasm': 'application/wasm',
        '.json': 'application/json', '.css': 'text/css',
    };
    const server = http.createServer(async (req, res) => {
        res.setHeader('Cross-Origin-Opener-Policy', 'same-origin');
        res.setHeader('Cross-Origin-Embedder-Policy', 'require-corp');
        res.setHeader('Cache-Control', 'no-store');
        const url = new URL(req.url, 'http://localhost');
        const send = (status, type, body) => res.writeHead(status, { 'Content-Type': type }).end(body);
        const json = (body, target = res) => target.writeHead(200, { 'Content-Type': 'application/json' }).end(JSON.stringify(body));
        async function input() {
            const chunks = [];
            for await (const chunk of req) chunks.push(chunk);
            return JSON.parse(Buffer.concat(chunks).toString('utf8'));
        }
        try {
            if (url.pathname === '/coordinator') return send(200, 'text/html', coordinator);
            if (url.pathname === '/') {
                return send(200, 'text/html', '<!doctype html><meta charset="utf-8"><base href="/"><script src="/flutter_bootstrap.js" async></script>');
            }
            if (url.pathname.startsWith('/steps/') && req.method === 'POST') {
                const step = url.pathname.slice('/steps/'.length);
                const value = await input();
                if (step === 'error') fail(new Error(value + ' after ' + [...steps.keys()].join(', ')));
                steps.set(step, value);
                for (const waiter of waiting.get(step) ?? []) json(value, waiter);
                waiting.delete(step);
                res.writeHead(204).end();
                if (step === 'result-reopened') finish();
                return;
            }
            if (url.pathname.startsWith('/wait/')) {
                const step = url.pathname.slice('/wait/'.length);
                if (steps.has(step)) return json(steps.get(step));
                if (!waiting.has(step)) waiting.set(step, []);
                waiting.get(step).push(res);
                return;
            }
            if (url.pathname === '/quiz/answer') {
                const payload = await input();
                const { questionId, submissionId } = payload;
                assert.ok(questionId === 1 || questionId === 2);
                const newer = questionId === 2;
                const reply = runtime ? await runtime.answer(payload) : { data: {
                    submissionId, responseId: responseIds[questionId], topicSlug: 'renal', isCorrect: true,
                    currentBloom: newer ? 2 : 1, streak: newer ? 5 : 4,
                    mastery: newer ? 70 : 60, level_correct_count: newer ? 9 : 8,
                } };
                const { data } = reply;
                assert.equal(data.submissionId, submissionId);
                assert.equal(data.isCorrect, true);
                assert.match(data.responseId, /^[1-9]\d*$/);
                if (!receipts.has(questionId)) receipts.set(questionId, data);
                assert.equal(data.responseId, receipts.get(questionId).responseId);
                if (newer) return json(data);
                firstSubmission ??= submissionId;
                assert.equal(submissionId, firstSubmission);
                if (!steps.has('initial-B')) {
                    // The backend has already persisted the response when this reply is damaged.
                    malformedCount++;
                    return send(200, 'application/json', '{');
                }
                if (runtime) {
                    assert.equal(reply.superseded, true);
                    assert.equal(data.latestProgress.responseId, receipts.get(2).responseId);
                    res.setHeader('X-ArborMed-Progress-Superseded', '1');
                }
                replayRequests.push({ res, data });
                if (replayRequests.length === 2) {
                    for (const replay of replayRequests) json(replay.data, replay.res);
                }
                return;
            }
            const file = path.resolve(probe, '.' + url.pathname);
            if (!file.startsWith(path.resolve(probe) + path.sep)) return send(404, 'text/plain', '');
            try {
                return send(200, types[path.extname(file)] ?? 'application/octet-stream', await fs.readFile(file));
            } catch (error) {
                if (error.code === 'ENOENT') return send(404, 'text/plain', '');
                throw error;
            }
        } catch (error) {
            fail(error);
            if (!res.headersSent) send(500, 'text/plain', 'Browser probe request failed');
        }
    });
    let browser, closed, timer;
    try {
        if (database) runtime = await require('../services/backend/test/fixtures/browserQuizRuntime.cjs')(database);
        await new Promise((resolve, reject) => server.once('error', reject).listen(0, '127.0.0.1', resolve));
        browser = spawn(process.env.CHROME_BIN || 'google-chrome', [
            '--headless', '--no-sandbox', '--disable-dev-shm-usage', '--disable-background-networking',
            '--disable-popup-blocking', '--no-first-run', '--user-data-dir=' + profile,
            'http://127.0.0.1:' + server.address().port + '/coordinator',
        ], { stdio: 'ignore', windowsHide: true });
        closed = new Promise(resolve => browser.once('close', code => {
            fail(new Error('Chrome exited: ' + code));
            resolve();
        }));
        browser.once('error', fail);
        timer = setTimeout(() => fail(new Error('Browser probe timed out after ' + [...steps.keys()].join(', '))), 75000);
        await done;
        assert.equal(steps.get('initial-A'), null);
        assert.deepEqual(steps.get('offline-reopened'), {
            id: firstSubmission,
            payload: { questionId: 1, userAnswer: 'A', submissionId: firstSubmission, submissionUserId: 1 },
        });
        const [first, second] = [receipts.get(1), receipts.get(2)];
        assert.ok(BigInt(first.responseId) < BigInt(second.responseId));
        assert.equal(steps.get('initial-B').responseId, second.responseId);
        assert.equal(malformedCount, 2);
        assert.equal(replayRequests.length, 2);
        const result = runtime ? await runtime.verify(first, second) : expected;
        for (const phase of ['A-reloaded', 'B', 'reopened']) assert.deepEqual(steps.get('result-' + phase), result);
    } finally {
        try {
            clearTimeout(timer);
            browser?.kill();
            if (closed) await closed;
            server.closeAllConnections();
            await new Promise(resolve => server.close(resolve));
            if (path.dirname(path.resolve(profile)) === path.resolve(os.tmpdir()) &&
                path.basename(profile).startsWith('arbormed-quiz-probe-')) {
                await fs.rm(profile, { recursive: true, force: true, maxRetries: 5, retryDelay: 100 });
            }
        } finally {
            await runtime?.close();
        }
    }
});
