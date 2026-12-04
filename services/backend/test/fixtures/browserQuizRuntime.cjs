const assert = require('node:assert/strict');
const { randomUUID } = require('node:crypto');
const { once } = require('node:events');
const jwt = require('jsonwebtoken');

module.exports = async function startBrowserQuizRuntime(connection) {
    const url = new URL(connection);
    if (url.hostname !== '127.0.0.1' || url.pathname !== '/arbormed_bootstrap' || url.search) {
        throw new Error('The quiz browser test requires the disposable local arbormed_bootstrap database.');
    }
    process.env.NODE_ENV = 'test';
    process.env.DATABASE_URL = connection;
    process.env.JWT_SECRET = randomUUID();
    const db = require('../../src/config/db');
    const { withTransaction } = require('../../src/utils/dbHelpers');
    const { app } = require('../../server');
    let server, topic;

    async function close() {
        try {
            if (server?.listening) {
                server.closeAllConnections();
                await new Promise(resolve => server.close(resolve));
            }
            if (topic !== undefined) {
                await withTransaction(async client => {
                    await client.query('DELETE FROM user_activity WHERE user_id = 1');
                    await client.query('DELETE FROM responses WHERE user_id = 1');
                    await client.query('DELETE FROM user_question_progress WHERE user_id = 1');
                    await client.query('DELETE FROM user_topic_progress WHERE user_id = 1');
                    await client.query('DELETE FROM questions WHERE topic_id = $1', [topic]);
                    await client.query('DELETE FROM topics WHERE id = $1', [topic]);
                    await client.query('DELETE FROM users WHERE id = 1');
                });
            }
        } finally {
            await db.pool.end();
        }
    }

    try {
        topic = await withTransaction(async client => {
            // The compiled probe uses these fixed IDs. Refuse an occupied database.
            const { rows: [scope] } = await client.query(`SELECT current_user AS role,
                (EXISTS (SELECT FROM users WHERE id = 1)
                 OR EXISTS (SELECT FROM questions WHERE id IN (1, 2, 3))
                 OR EXISTS (SELECT FROM topics WHERE slug = 'renal')) AS occupied`);
            assert.deepEqual(scope, { role: 'med_buddy_app', occupied: false });
            const { rows: [fixture] } = await client.query(
                "INSERT INTO topics (name_en,slug) VALUES ('Browser trial renal','renal') RETURNING id");
            await client.query(`INSERT INTO users (id,email,password_hash,is_email_verified,role,coins)
                VALUES (1,$1,'fixture-unused',true,'student',50)`, [randomUUID() + '@example.test']);
            await client.query(`INSERT INTO questions
                (id, topic_id, question_type, type, question_text_en, question_text_hu, options, correct_answer, bloom_level, difficulty)
                SELECT id,$1,'single_choice','single_choice','Fixture prompt','Próbakérdés',
                    '{"en":["A","B"],"hu":["A","B"]}','"A"',bloom,bloom
                FROM (VALUES (1,1),(2,1),(3,2)) AS bank(id,bloom)`, [fixture.id]);
            // The second eligible answer reaches 20 points. Question 3 provides level-two material.
            await client.query(`INSERT INTO user_topic_progress
                (user_id,topic_slug,current_bloom_level,current_streak,total_answered,correct_answered,level_correct_count,bloom_visit)
                VALUES (1,'renal',1,5,0,0,18,0)`);
            return fixture.id;
        });
        server = app.listen(0, '127.0.0.1');
        await once(server, 'listening');
        const base = 'http://127.0.0.1:' + server.address().port;
        const health = await fetch(base + '/health');
        assert.equal(health.status, 200);
        const headers = {
            Authorization: 'Bearer ' + jwt.sign({ id: 1 }, process.env.JWT_SECRET),
            'Content-Type': 'application/json',
        };

        const tickets = new Map();
        for (const [id, exclude] of [[1, 2], [2, 1]]) {
            const reply = await fetch(base + '/quiz/next?topic=renal&exclude=' + exclude, { headers });
            const question = await reply.json();
            assert.equal(reply.status, 200, JSON.stringify(question));
            assert.equal(question.id, id);
            assert.match(question.bloomAssessmentToken, /^[a-f0-9]{64}$/);
            tickets.set(id, question.bloomAssessmentToken);
        }

        return {
            async answer(payload) {
                const bloomAssessmentToken = tickets.get(payload.questionId);
                const reply = await fetch(base + '/quiz/answer', {
                    method: 'POST', headers, body: JSON.stringify({ ...payload, bloomAssessmentToken }),
                });
                const data = await reply.json();
                assert.equal(reply.status, 200, JSON.stringify(data));
                return { data, superseded: reply.headers.get('x-arbormed-progress-superseded') === '1' };
            },
            async verify(a, b) {
                assert.equal(a.currentBloom, 1);
                assert.equal(a.level_correct_count, 19);
                assert.equal(a.adaptive.bloomEligible, true);
                assert.equal(b.currentBloom, 2);
                assert.equal(b.level_correct_count, 0);
                assert.equal(b.event, 'PROMOTION');
                assert.equal(b.adaptive.bloomEligible, true);
                const { rows: [progress] } = await db.query(`SELECT total_answered AS total,
                    correct_answered AS correct, current_bloom_level AS bloom, current_streak AS streak,
                    mastery_score AS mastery, level_correct_count AS "levelCount"
                    FROM user_topic_progress WHERE user_id = 1 AND topic_slug = 'renal'`);
                assert.equal(progress.total, 2);
                assert.equal(progress.correct, 2);
                const { rows: [answers] } = await db.query(`SELECT count(*)::int AS total,
                    count(DISTINCT submission_id)::int AS unique, count(reward_day)::int AS rewarded
                    FROM responses WHERE user_id = 1`);
                assert.deepEqual(answers, { total: 2, unique: 2, rewarded: 2 });
                const { rows: [wallet] } = await db.query('SELECT coins FROM users WHERE id = 1');
                assert.equal(wallet.coins, 50 + a.coinsEarned + b.coinsEarned);
                return { ...progress, pending: 0, responseId: b.responseId };
            },
            close,
        };
    } catch (error) {
        await close();
        throw error;
    }
};
