const { randomUUID } = require('node:crypto');
const { fork } = require('node:child_process');
const { once } = require('node:events');
const path = require('node:path');
const bcrypt = require('bcryptjs');
const jwt = require('jsonwebtoken');
const { io } = require('socket.io-client');

const connection = process.env.BOOTSTRAP_RUNTIME_DATABASE_URL;
const run = connection ? describe : describe.skip;

run('HTTP on the full initialized schema as the runtime role', () => {
    let db, server, base, admin, student, topic, diagnosis;
    const secret = randomUUID();
    const marker = randomUUID();
    const loginPassword = randomUUID();
    const children = new Set();
    const sockets = new Set();
    const savedEnv = {
        DATABASE_URL: process.env.DATABASE_URL,
        JWT_SECRET: process.env.JWT_SECRET,
        SUPABASE_UPLOAD_BUCKET: process.env.SUPABASE_UPLOAD_BUCKET,
    };

    beforeAll(async () => {
        const url = new URL(connection);
        if (url.hostname !== '127.0.0.1' || url.pathname !== '/arbormed_bootstrap' || url.search) {
            throw new Error('The bootstrap integration test requires the disposable local arbormed_bootstrap database.');
        }
        process.env.DATABASE_URL = connection;
        process.env.JWT_SECRET = secret;
        process.env.SUPABASE_UPLOAD_BUCKET = '';
        db = require('../../src/config/db');
        const { rows: [scope] } = await db.query(`SELECT current_user AS role,
            has_table_privilege('public.arbormed_schema_migrations', 'INSERT,UPDATE,DELETE') AS ledger_write,
            has_schema_privilege('public', 'CREATE') AS schema_create`);
        expect(scope).toEqual({ role: 'med_buddy_app', ledger_write: false, schema_create: false });
        const { rows: users } = await db.query(`INSERT INTO users (email, password_hash, role, is_email_verified, coins)
            VALUES ($1,$3,'admin',true,50), ($2,$3,'student',true,50) RETURNING id`,
        [marker + '-admin@example.test', marker + '-student@example.test', await bcrypt.hash(loginPassword, 4)]);
        [admin, student] = users.map(user => user.id);
        ({ rows: [topic] } = await db.query('SELECT id, slug FROM topics ORDER BY id LIMIT 1'));
        ({ rows: [diagnosis] } = await db.query('SELECT id FROM ecg_diagnoses ORDER BY id LIMIT 1'));
        const { app } = require('../../server');
        server = app.listen(0, '127.0.0.1');
        await once(server, 'listening');
        base = 'http://127.0.0.1:' + server.address().port;
    });

    async function stopChild(child) {
        if (child.exitCode === null && child.signalCode === null) {
            const exited = once(child, 'exit');
            child.kill('SIGKILL');
            await exited;
        }
        children.delete(child);
    }

    afterAll(async () => {
        await Promise.all([...children].map(stopChild));
        for (const socket of sockets) socket.disconnect();
        if (server) await new Promise(resolve => server.close(resolve));
        if (db) {
            try {
                if (admin && student) {
                    await db.query('DELETE FROM user_activity WHERE user_id IN ($1, $2)', [admin, student]);
                    await db.query('DELETE FROM admin_audit_log WHERE admin_id = $1', [admin]);
                    await db.query('DELETE FROM users WHERE id IN ($1, $2)', [admin, student]);
                }
            } finally { await db.pool.end(); }
        }
        for (const [key, value] of Object.entries(savedEnv)) {
            if (value === undefined) delete process.env[key];
            else process.env[key] = value;
        }
    });

    const call = (id, path, method = 'GET', body) => fetch(base + path, {
        method,
        headers: { Authorization: 'Bearer ' + jwt.sign({ id }, secret), 'Content-Type': 'application/json' },
        body: body === undefined ? undefined : JSON.stringify(body),
    });

    async function startDuelProcess() {
        const child = fork(path.join(__dirname, '../fixtures/socketServer.cjs'), {
            stdio: ['ignore', 'ignore', 'inherit', 'ipc'],
            env: { ...process.env, DATABASE_URL: connection, JWT_SECRET: secret, NODE_ENV: 'test' },
        });
        children.add(child);
        const [port] = await once(child, 'message', { signal: AbortSignal.timeout(7000) });
        return { child, url: 'http://127.0.0.1:' + port };
    }

    const nextEvent = (socket, name) => once(socket, name, { signal: AbortSignal.timeout(5000) })
        .then(([payload]) => payload);

    async function connect(url, token, event = 'connect') {
        const socket = io(url, { auth: { token }, transports: ['websocket'], autoConnect: false, reconnection: false });
        sockets.add(socket);
        const ready = nextEvent(socket, event);
        socket.connect();
        await ready;
        return socket;
    }

    async function pair(first, second, wager) {
        const queued = nextEvent(first, 'queue_joined');
        first.emit('join_queue', { wager });
        await queued;
        const matching = Promise.all([nextEvent(first, 'match_found'), nextEvent(second, 'match_found')]);
        second.emit('join_queue', { wager });
        const [a, b] = await matching;
        expect(b.matchId).toBe(a.matchId);
        expect(b.questions).toEqual(a.questions);
        return a;
    }

    function receipt(socket, matchId) {
        const reply = nextEvent(socket, 'duel_result');
        socket.emit('duel_result_request', { matchId });
        return reply;
    }

    async function session(url, route, body) {
        const reply = await fetch(url + '/auth/' + route, {
            method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body),
        });
        expect(reply.status).toBe(200);
        return reply.json();
    }

    test('a student practises the edited bilingual question and replay credits one response', async () => {
        expect((await fetch(base + '/health')).status).toBe(200);
        const editor = '/quiz/admin/questions';
        const initial = {
            topic_id: topic.id, question_type: 'single_choice', question_text_en: 'Original prompt?',
            question_text_hu: 'Eredeti kérdés?', options_en: ['Yes', 'No'], options_hu: ['Igen', 'Nem'],
            correct_answer: 'Yes', bloom_level: 1, difficulty: 1,
        };
        expect((await call(student, editor, 'POST', initial)).status).toBe(403);
        const created = await call(admin, editor, 'POST', initial);
        expect(created.status).toBe(201);
        const { id } = await created.json();
        try {
            const edited = {
                ...initial, question_text_en: 'Edited prompt?', question_text_hu: 'Javított kérdés?',
                options_en: ['Yes', 'Decline'], options_hu: ['Igen', 'Elutasítás'], correct_answer: 'Decline',
            };
            expect((await call(admin, editor + '/' + id, 'PUT', edited)).status).toBe(200);
            expect((await call(student, editor + '/' + id, 'PUT', initial)).status).toBe(403);
            const practice = await call(student, '/quiz/next?topic=' + encodeURIComponent(topic.slug));
            const question = await practice.json();
            expect({ status: practice.status, question }).toMatchObject({
                status: 200, question: {
                    id, question_text_en: edited.question_text_en, question_text_hu: edited.question_text_hu,
                },
            });
            expect(question.choice_options).toHaveLength(2);
            expect(question.choice_options).toEqual(expect.arrayContaining([
                expect.objectContaining({ en: 'Yes', hu: 'Igen' }),
                expect.objectContaining({ en: 'Decline', hu: 'Elutasítás' }),
            ]));
            expect(question.progressTopicSlug).toEqual(expect.any(String));
            expect(question.bloomAssessmentToken).toMatch(/^[a-f0-9]{64}$/);
            const answer = {
                submissionId: randomUUID(), sessionId: 'local_' + marker, questionId: id,
                userAnswer: 'Elutasítás', bloomAssessmentToken: question.bloomAssessmentToken,
            };
            const responses = await Promise.all([call(student, '/quiz/answer', 'POST', answer), call(student, '/quiz/answer', 'POST', answer)]);
            expect(responses.map(res => res.status)).toEqual([200, 200]);
            const [accepted, replay] = await Promise.all(responses.map(res => res.json()));
            expect(replay).toEqual(accepted);
            expect(accepted).toMatchObject({
                isCorrect: true, responseId: expect.stringMatching(/^\d+$/),
                topicSlug: question.progressTopicSlug, level_correct_count: 1, adaptive: { bloomEligible: true },
            });
            const { rows } = await db.query(`SELECT topic_slug, total_answered, correct_answered, level_correct_count
                FROM user_topic_progress WHERE user_id = $1`, [student]);
            expect(rows).toEqual([{
                topic_slug: question.progressTopicSlug, total_answered: 1, correct_answered: 1, level_correct_count: 1,
            }]);
        } finally {
            await db.query('DELETE FROM responses WHERE user_id = $1 AND question_id = $2', [student, id]);
            await db.query('DELETE FROM user_question_progress WHERE user_id = $1 AND question_id = $2', [student, id]);
            await db.query('DELETE FROM questions WHERE id = $1', [id]);
        }
    });

    test('students see the saved ECG image and receive the edited grading result', async () => {
        const png = Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+ip1sAAAAASUVORK5CYII=', 'base64');
        const initial = {
            diagnosis_id: diagnosis.id, secondary_diagnoses_ids: [],
            difficulty: 'intermediate', image_url: '/uploads/fixture-before.png',
            findings_json: { history: 'Initial test case' },
        };
        expect((await call(student, '/ecg/cases', 'POST', initial)).status).toBe(403);
        const created = await call(admin, '/ecg/cases', 'POST', initial);
        expect(created.status).toBe(201);
        const { id } = await created.json();
        const path = '/ecg/cases/' + id;
        let imageUrl;
        try {
            const { rows: [replacement] } = await db.query('SELECT id FROM ecg_diagnoses WHERE id <> $1 ORDER BY id LIMIT 1', [diagnosis.id]);
            const form = new FormData();
            form.append('image', new Blob([png], { type: 'image/png' }), 'case.png');
            const upload = await fetch(base + '/api/upload', {
                method: 'POST', headers: { Authorization: 'Bearer ' + jwt.sign({ id: admin }, secret) }, body: form,
            });
            expect(upload.status).toBe(200);
            ({ imageUrl } = await upload.json());
            expect(imageUrl).toMatch(/^\/uploads\/[\da-f-]+\.png$/);
            const edited = {
                ...initial, diagnosis_id: replacement.id, image_url: imageUrl, findings_json: { history: 'Edited test case' },
            };
            expect((await call(admin, path, 'PUT', edited)).status).toBe(200);
            expect((await call(student, path, 'PUT', initial)).status).toBe(403);
            const presentation = await (await call(student, path)).json();
            expect(presentation).toMatchObject({ image_url: edited.image_url, findings_json: edited.findings_json });
            expect(presentation).not.toHaveProperty('diagnosis_id');
            const image = await fetch(base + imageUrl);
            expect(image.headers.get('content-type')).toMatch(/^image\/png/);
            expect(Buffer.from(await image.arrayBuffer())).toEqual(png);
            const prior = await call(student, path + '/interpretations', 'POST', { diagnosisId: diagnosis.id, secondaryDiagnosisIds: [] });
            expect(await prior.json()).toMatchObject({ primaryCorrect: false });
            const result = await call(student, path + '/interpretations', 'POST', { diagnosisId: replacement.id, secondaryDiagnosisIds: [] });
            expect(result.status).toBe(200);
            expect(await result.json()).toMatchObject({ case: edited, primaryCorrect: true, secondaryCorrect: true });
        } finally {
            await call(admin, path, 'DELETE');
            if (imageUrl?.startsWith('/uploads/')) {
                await call(admin, '/api/upload/' + imageUrl.split('/').at(-1), 'DELETE');
            }
        }
    });

    test('a returning learner resumes missed quiz and ECG practice and moves on after correction', async () => {
        const learnerEmail = marker + '-pilot-learner@example.test';
        const { rows: [learner] } = await db.query(`INSERT INTO users (email, password_hash, role, is_email_verified)
            VALUES ($1, $2, 'student', true) RETURNING id`, [learnerEmail, await bcrypt.hash(loginPassword, 4)]);
        const fixture = {
            diagnosis_id: diagnosis.id, secondary_diagnoses_ids: [], difficulty: 'beginner',
            image_url: '/uploads/fixture-ecg-practice.png', findings_json: { history: 'Practice fixture' },
        };
        const cases = [];
        const quizPath = '/quiz/continuation/renal-system';
        const cleanContinuation = {
            progressTopicSlug: 'pathophysiology', missedCount: 0, questionIds: [],
            bloomProgress: { currentLevel: 1 },
        };
        let questionId;
        try {
            const { rows: [renalTopic] } = await db.query(`SELECT id FROM topics WHERE slug = 'renal-system'`);
            const question = await call(admin, '/quiz/admin/questions', 'POST', {
                topic_id: renalTopic.id, question_type: 'single_choice', question_text_en: 'Pilot fixture?',
                question_text_hu: 'Próbakérdés?', options_en: ['Yes', 'No'], options_hu: ['Igen', 'Nem'],
                correct_answer: 'Yes', bloom_level: 1, difficulty: 1,
            });
            expect(question.status).toBe(201);
            questionId = (await question.json()).id;
            const initialContinuation = await call(learner.id, quizPath);
            expect(initialContinuation.status).toBe(200);
            expect(await initialContinuation.json()).toMatchObject({
                ...cleanContinuation, bloomProgress: { currentLevel: 1, points: 0 },
            });
            const start = await call(learner.id, '/quiz/start', 'POST', {});
            expect(start.status).toBe(201);
            const { id: sessionId } = await start.json();
            const missedQuiz = await call(learner.id, '/quiz/answer', 'POST', {
                submissionId: randomUUID(), sessionId, questionId, userAnswer: 'Nem',
            });
            expect(missedQuiz.status).toBe(200);
            expect(await missedQuiz.json()).toMatchObject({ isCorrect: false, topicSlug: 'pathophysiology' });

            for (let i = 0; i < 2; i++) {
                const created = await call(admin, '/ecg/cases', 'POST', fixture);
                expect(created.status).toBe(201);
                cases.push((await created.json()).id);
            }
            const caseId = cases[0];
            const path = `/ecg/cases/${caseId}/interpretations`;
            const { rows: [other] } = await db.query('SELECT id FROM ecg_diagnoses WHERE id <> $1 LIMIT 1', [diagnosis.id]);
            const missed = { diagnosisId: other.id, submissionId: randomUUID() };

            expect(await (await call(learner.id, '/ecg/continuation')).json()).toBeNull();
            const replies = await Promise.all([call(learner.id, path, 'POST', missed), call(learner.id, path, 'POST', missed)]);
            for (const reply of replies) {
                expect(reply.status).toBe(200);
                expect(await reply.json()).toMatchObject({ primaryCorrect: false, diagnosisImproved: false,
                    continuation: { caseId, review: true } });
            }
            const { rows: [count] } = await db.query(`SELECT count(*)::int AS attempts
                FROM ecg_practice_attempts WHERE user_id = $1 AND case_id = $2`, [learner.id, caseId]);
            expect(count.attempts).toBe(1);

            const login = await session(base, 'login', {
                email: learnerEmail, password: loginPassword,
            });
            const readAsLearner = route => fetch(base + route, { headers: { Authorization: 'Bearer ' + login.token } });
            const [reentered, quizRecommendation] = await Promise.all([
                readAsLearner('/ecg/continuation'), readAsLearner(quizPath),
            ]);
            expect(reentered.headers.get('cache-control')).toBe('private, no-store');
            expect(await reentered.json()).toEqual({ caseId, review: true });
            expect(quizRecommendation.headers.get('cache-control')).toBe('private, no-store');
            expect(await quizRecommendation.json()).toMatchObject({
                progressTopicSlug: 'pathophysiology', missedCount: 1, questionIds: [questionId],
            });
            expect(await (await call(student, '/ecg/continuation')).json()).toBeNull();
            expect(await (await call(student, quizPath)).json()).toMatchObject(cleanContinuation);
            const correctedQuiz = await call(learner.id, '/quiz/answer', 'POST', {
                submissionId: randomUUID(), sessionId, questionId, userAnswer: 'Igen',
            });
            expect(correctedQuiz.status).toBe(200);
            expect(await correctedQuiz.json()).toMatchObject({ isCorrect: true });
            expect(await (await readAsLearner(quizPath)).json()).toMatchObject(cleanContinuation);
            expect((await call(learner.id, path, 'POST', { ...missed, diagnosisId: diagnosis.id })).status).toBe(409);

            const corrected = await call(learner.id, path, 'POST', { diagnosisId: diagnosis.id, submissionId: randomUUID() });
            expect(corrected.status).toBe(200);
            const result = await corrected.json();
            expect(result).toMatchObject({ primaryCorrect: true, diagnosisImproved: true,
                continuation: { review: false } });
            const next = await (await call(learner.id, '/ecg/continuation')).json();
            expect(next).toEqual(result.continuation);
            expect(next.caseId).not.toBe(caseId);
            expect(next.review).toBe(false);

            const updated = await call(admin, `/ecg/cases/${caseId}`, 'PUT', { ...fixture, diagnosis_id: other.id });
            expect(updated.status).toBe(200);
            expect(await (await call(learner.id, '/ecg/continuation')).json()).toEqual({ caseId, review: false });
            const wrongAfterEdit = await call(learner.id, path, 'POST', { diagnosisId: diagnosis.id, submissionId: randomUUID() });
            expect(await wrongAfterEdit.json()).toMatchObject({ primaryCorrect: false });
            expect((await call(admin, `/ecg/cases/${caseId}`, 'PUT', fixture)).status).toBe(200);
            const revised = await call(learner.id, path, 'POST', { diagnosisId: diagnosis.id, submissionId: randomUUID() });
            expect(await revised.json()).toMatchObject({ primaryCorrect: true, diagnosisImproved: false });
        } finally {
            for (const id of cases) await call(admin, `/ecg/cases/${id}`, 'DELETE');
            await db.query('DELETE FROM responses WHERE user_id = $1', [learner.id]);
            await db.query('DELETE FROM quiz_sessions WHERE user_id = $1', [learner.id]);
            await db.query('DELETE FROM user_activity WHERE user_id = $1', [learner.id]);
            await db.query('DELETE FROM users WHERE id = $1', [learner.id]);
            if (questionId != null) await db.query('DELETE FROM questions WHERE id = $1', [questionId]);
        }
    });

    test('two authenticated players recover the final score and one settlement, then recover an interrupted match after restart', async () => {
        const { rows: [question] } = await db.query(`INSERT INTO questions
            (topic_id, question_type, type, question_text_en, question_text_hu, options, correct_answer, bloom_level, difficulty)
            VALUES ($1,'single_choice','single_choice','Fixture prompt','Próbakérdés','["A","B"]','"A"',1,1)
            RETURNING id`, [topic.id]);
        const wager = 5;
        const balances = async () => Object.fromEntries((await db.query('SELECT id, coins FROM users WHERE id IN ($1,$2)', [admin, student])).rows
            .map(({ id, coins }) => [id, coins]));
        try {
            const initial = await balances();
            const running = await startDuelProcess();
            const a = await session(running.url, 'login', { email: marker + '-admin@example.test', password: loginPassword });
            const b = await session(running.url, 'login', { email: marker + '-student@example.test', password: loginPassword });
            const first = await connect(running.url, a.token);
            const second = await connect(running.url, b.token);
            const match = await pair(first, second, wager);
            expect(match.questions).toHaveLength(1);
            const questionId = match.questions[0].id;
            const firstScored = nextEvent(first, 'score_update');
            first.emit('submit_answer', { matchId: match.matchId, questionId, answer: 'A' });
            await firstScored;
            const secondScored = nextEvent(second, 'score_update');
            second.emit('submit_answer', { matchId: match.matchId, questionId, answer: 'B' });
            await secondScored;
            const gameOver = nextEvent(first, 'game_over');
            second.disconnect();
            expect(await gameOver).toMatchObject({ myScore: 1, opScore: 0, potWon: 10 });

            const expired = jwt.sign({ id: student }, secret, { expiresIn: -1 });
            await connect(running.url, expired, 'connect_error');
            const refreshed = await session(running.url, 'refresh', { userId: student, refreshToken: b.refreshToken });
            const reconnected = await connect(running.url, refreshed.token);
            const losing = { matchId: match.matchId, status: 'closed', wager, potWon: 0, myScore: 0, opScore: 1 };
            const winning = { ...losing, potWon: 10, myScore: 1, opScore: 0 };
            expect(await receipt(reconnected, match.matchId)).toEqual(losing);
            expect(await receipt(first, match.matchId)).toEqual(winning);
            const settled = { [admin]: initial[admin] + wager, [student]: initial[student] - wager };
            for (let replay = 0; replay < 2; replay++) {
                expect(await receipt(reconnected, match.matchId)).toEqual(losing);
                expect(await receipt(first, match.matchId)).toEqual(winning);
                expect(await balances()).toEqual(settled);
            }

            const interrupted = await pair(first, reconnected, wager);
            expect(await balances()).toEqual({ [admin]: settled[admin] - wager, [student]: settled[student] - wager });
            await stopChild(running.child);
            const beforeRecovery = await db.query('SELECT payout FROM duel_wagers WHERE match_id = $1', [interrupted.matchId]);
            expect(beforeRecovery.rows).toEqual([{ payout: null }, { payout: null }]);
            // Advance only the disposable match's durable deadline, without a three-minute test wait.
            await db.query("UPDATE duel_wagers SET expires_at = statement_timestamp() - interval '1 second' WHERE match_id = $1", [interrupted.matchId]);
            const restarted = await startDuelProcess();
            const returned = await connect(restarted.url, refreshed.token);
            let refund;
            for (let attempt = 0; attempt < 20; attempt++) {
                refund = await receipt(returned, interrupted.matchId);
                if (refund.status === 'closed') break;
                await new Promise(resolve => setTimeout(resolve, 50));
            }
            expect(refund).toEqual({ matchId: interrupted.matchId, status: 'closed', wager, potWon: wager });
            expect(await receipt(returned, interrupted.matchId)).toEqual(refund);
            expect(await balances()).toEqual(settled);
        } finally {
            await Promise.all([...children].map(stopChild));
            await db.query('DELETE FROM questions WHERE id = $1', [question.id]);
        }
    }, 30000);
});
