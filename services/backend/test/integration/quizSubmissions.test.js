const { randomUUID } = require('node:crypto');
const { readFileSync } = require('node:fs');
const { resolve } = require('node:path');
const { Pool } = require('pg');
const db = require('../../src/config/db');
const { submitAnswer, getNextQuestion, getTopics, getContinuation, getLearningPaths } = require('../../src/controllers/quizController');
const { getContinuation: getEcgContinuation } = require('../../src/controllers/ecgController');

// Only the explicitly supplied test connection is used; the production config
// (including its dotenv initialization) is never loaded.
jest.mock('../../src/config/db', () => ({ query: jest.fn(), pool: { connect: jest.fn() } }));
const integration = process.env.TEST_DATABASE_URL ? describe : describe.skip;

integration('PostgreSQL quiz receipts and rewards', () => {
  const schema = 'quiz_test_' + randomUUID().replaceAll('-', '');
  let pool;
  const connections = new Set();

  beforeAll(async () => {
    jest.replaceProperty(process, 'env', { ...process.env, JWT_SECRET: randomUUID() });
    pool = new Pool({
      connectionString: process.env.TEST_DATABASE_URL,
      options: `-c search_path=${schema} -c timezone=Pacific/Kiritimati`,
      max: 8,
    });
    await pool.query(`CREATE SCHEMA ${schema}`);
    db.query.mockImplementation((sql, params) => pool.query(sql, params));
    db.pool.connect.mockImplementation(async () => {
      const client = await pool.connect();
      connections.add(client.processID);
      return client;
    });
    await pool.query(`
      CREATE TABLE users (id int PRIMARY KEY, coins int DEFAULT 0, daily_coins_earned int DEFAULT 0,
        daily_coins_softcap_progress int DEFAULT 0, last_coin_reset_date date);
      CREATE TABLE topics (id int PRIMARY KEY, slug text, parent_id int, nexus_metadata jsonb, name_en text, name_hu text);
      CREATE TABLE questions (id int PRIMARY KEY, topic_id int, question_type text, correct_answer text,
        options jsonb, metadata jsonb, bloom_level int, active boolean DEFAULT true,
        question_text_en text, question_text_hu text);
      CREATE TABLE quiz_sessions (id int PRIMARY KEY, user_id int REFERENCES users, started_at timestamptz DEFAULT now());
      CREATE TABLE user_claimed_quests (user_id int REFERENCES users, quest_id text, claimed_at timestamptz DEFAULT now(),
        PRIMARY KEY (user_id, quest_id));
      CREATE TABLE user_question_progress (user_id int, question_id int, easiness_factor decimal, interval_days int,
        repetition_count int, next_review_at timestamptz, mastered boolean, PRIMARY KEY(user_id,question_id));
      CREATE TABLE user_topic_progress (user_id int, topic_slug text, current_bloom_level int, current_streak int,
        consecutive_wrong int, level_correct_count int, mastery_score int, total_answered int, correct_answered int,
        last_studied_at timestamptz, stability float, retention_score float, unlocked_bloom_level int DEFAULT 1,
        PRIMARY KEY(user_id,topic_slug));
      CREATE TABLE responses (id serial PRIMARY KEY, user_id int, question_id int, session_id int, user_answer text,
        is_correct boolean, response_time_ms int, quality int, selection_reason text, easiness_factor decimal, interval_days int, created_at timestamptz DEFAULT NOW());
      CREATE TABLE user_activity (user_id int, action text, metadata jsonb);
      CREATE TABLE ecg_diagnoses (id int PRIMARY KEY, code text);
      CREATE TABLE ecg_cases (id int PRIMARY KEY, diagnosis_id int, difficulty text, findings_json jsonb, secondary_diagnoses_ids int[]);
      CREATE TABLE ecg_practice_attempts (id serial PRIMARY KEY, user_id int, case_id int, diagnosis_correct boolean, receipt jsonb);
      INSERT INTO users(id) VALUES (1), (2);
      INSERT INTO quiz_sessions VALUES (10,1);
      INSERT INTO topics(id,slug) VALUES (1,'test');
      INSERT INTO questions(id,topic_id,question_type,correct_answer,options,bloom_level) VALUES
        (7,1,'single_choice','Red','{"en":["Red","Blue"],"hu":["Piros","Kék"]}',1),
        (8,1,'single_choice','Red','{"en":["Red","Blue"],"hu":["Piros","Kék"]}',1);`);
    // The production grants explicitly qualify public.responses. Scope the same
    // statements to our disposable fixture, including sequence lookup.
    const migration = readFileSync(resolve(__dirname, '../../migrations/062_quiz_submissions.sql'), 'utf8')
      .replaceAll('public.responses', schema + '.responses');
    await pool.query(migration);
    await pool.query(migration);
    await pool.query(readFileSync(resolve(__dirname, '../../migrations/072_quiz_submission_scope.sql'), 'utf8'));
    await pool.query(readFileSync(resolve(__dirname, '../../migrations/076_quiz_bloom_progression.sql'), 'utf8'));
  });

  afterAll(async () => {
    jest.restoreAllMocks();
    if (pool) {
      try { await pool.query(`DROP SCHEMA IF EXISTS ${schema} CASCADE`); }
      finally { await pool.end(); }
    }
  });

  beforeEach(async () => {
    await pool.query(`TRUNCATE responses, user_activity, user_topic_progress, user_question_progress,
      ecg_diagnoses, ecg_cases, ecg_practice_attempts;
      UPDATE users SET coins=0, daily_coins_earned=0, daily_coins_softcap_progress=0, last_coin_reset_date=NULL`);
    await pool.query('DELETE FROM questions WHERE id >= 100; DELETE FROM topics WHERE id >= 100');
    connections.clear();
  });

  const attempt = (questionId = 7) => ({ submissionId: randomUUID(), sessionId: 10, questionId,
    userAnswer: 'Piros', responseTimeMs: 2000 });
  const submit = async (body, userId = 1, set = () => {}) => {
    let result, failure;
    await submitAnswer({ body, user: { id: userId } }, {
      json: receipt => { result = JSON.parse(JSON.stringify(receipt)); },
      set,
    }, err => { failure = err; });
    if (failure) throw failure;
    return result;
  };
  const counts = async () => (await pool.query(`
    SELECT coins, (SELECT count(*)::int FROM responses) AS answers,
      (SELECT count(*)::int FROM user_activity) AS activity,
      COALESCE((SELECT SUM(total_answered)::int FROM user_topic_progress WHERE user_id=1),0) AS progress
    FROM users WHERE id=1`)).rows[0];

  const readContinuation = async (id, slug = 'test') => {
    const res = { json: jest.fn(), set: jest.fn() };
    await getContinuation({ user: { id }, params: { slug } }, res, error => { throw error; });
    expect(res.set).toHaveBeenCalledWith('Cache-Control', 'private, no-store');
    return res.json.mock.calls[0][0];
  };

  const renal = 'renal-system';
  const filtration = `${renal}-filtration`;
  const select = async (topic = renal, exclude = []) => {
    const res = { json: jest.fn(), set: jest.fn() };
    await getNextQuestion({ user: { id: 1 }, query: { topic, exclude: exclude.join(',') } }, res,
      error => { throw error; });
    return res.json.mock.calls[0][0];
  };

  test('a new nested quiz topic enables Bloom automatically and ECG stays outside the catalog', async () => {
    await pool.query(`
      INSERT INTO topics VALUES
        (115,'immunology',NULL,NULL,'Immunology','Immunológia'),
        (116,'innate',115,NULL,'Innate immunity','Veleszületett immunitás'),
        (117,'complement',116,NULL,'Complement','Komplement'),
        (118,'ecg',NULL,NULL,'ECG','EKG');
      INSERT INTO questions (id, topic_id, question_type, correct_answer, bloom_level, question_text_en, question_text_hu)
      VALUES (115,117,'true_false','true',1,'Statement','Állítás'),
             (118,118,'true_false','true',1,'ECG statement','EKG-állítás'),
             (119,117,'true_false','true',2,'Older practice question',NULL);
    `);
    const res = { json: jest.fn(), set: jest.fn() };
    await getLearningPaths({}, res, error => { throw error; });
    expect(res.json).toHaveBeenCalledWith(['immunology']);

    const question = await select('innate');
    expect(question).toMatchObject({ id: 115, progressTopicSlug: 'immunology', currentBloom: 1 });
    expect(question.bloomAssessmentToken).toBeDefined();
    const receipt = await submit({ ...bloomAnswer(question), userAnswer: true });
    expect(receipt).toMatchObject({ topicSlug: 'immunology', level_correct_count: 1,
      adaptive: { bloomEligible: true } });
    expect(await readContinuation(1, 'complement')).toMatchObject({
      progressTopicSlug: 'immunology', bloomProgress: { currentLevel: 1, points: 1 },
    });
    const practice = await select('complement', [115]);
    expect(practice).toMatchObject({ id: 119, currentBloom: 1, selectionReason: 'BLOOM_REVIEW' });
    expect(practice.bloomAssessmentToken).toBeUndefined();
    expect(await submit({ ...attempt(119), userAnswer: true })).toMatchObject({
      level_correct_count: 1, adaptive: { bloomEligible: false },
    });
    expect((await select('ecg')).bloomAssessmentToken).toBeUndefined();
  });

  test('ECG recommends unfinished beginner, intermediate, and advanced cases in that order', async () => {
    await pool.query(`
      INSERT INTO ecg_cases (id, diagnosis_id, difficulty) VALUES
        (1,1,'advanced'), (2,1,'intermediate'), (3,1,'beginner');
    `);
    const record = (caseId, correct) => pool.query(`
      INSERT INTO ecg_practice_attempts (user_id, case_id, diagnosis_correct, receipt)
      VALUES (1,$1,$2,'{"case":{"diagnosis_id":1,"secondary_diagnoses_ids":[]}}')
    `, [caseId, correct]);
    const next = async () => {
      const res = { json: jest.fn(), set: jest.fn() };
      await getEcgContinuation({ user: { id: 1 } }, res, error => { throw error; });
      return res.json.mock.calls[0][0];
    };
    await record(1, false);
    expect(await next()).toEqual({ caseId: 3, review: false });
    await record(3, false);
    expect(await next()).toEqual({ caseId: 3, review: true });
    await record(3, true);
    expect(await next()).toEqual({ caseId: 2, review: false });
    await record(2, true);
    expect(await next()).toEqual({ caseId: 1, review: true });
  });

  async function seedBloom(levelOne = 26, levelTwo = 9) {
    await pool.query(`INSERT INTO topics VALUES
      (100,'renal-system',NULL,'{"bloom_progression":true}','Kidney function','Veseműködés'),
      (101,'renal-system-filtration',100,NULL,'Glomerular filtration','Glomeruláris filtráció'),
      (102,'renal-system-transport',100,NULL,'Tubular transport','Tubuláris transzport');`);
    await pool.query(`INSERT INTO questions (id,topic_id,question_type,correct_answer,options,bloom_level,
        question_text_en,question_text_hu)
      SELECT bank.level*1000+n, 101, 'single_choice','Red','{"en":["Red","Blue"],"hu":["Piros","Kék"]}',
        bank.level, 'Question '||n, 'Kérdés '||n
      FROM (VALUES (1,$1::int),(2,$2::int)) bank(level,count)
      CROSS JOIN LATERAL generate_series(1,bank.count) n`, [levelOne, levelTwo]);
  }

  const bloomAnswer = (question, isCorrect = true) => ({
    ...attempt(question.id), userAnswer: isCorrect ? 'Piros' : 'Kék',
    bloomAssessmentToken: question.bloomAssessmentToken, selectionReason: question.selectionReason,
  });

  test('promotes on distinct questions, demotes with a localized foundation, and restores the higher level', async () => {
    await seedBloom();
    const first = await select(filtration);
    expect(first).toMatchObject({ currentBloom: 1, bloom_level: 1, progressTopicSlug: renal, progressResponseId: '0' });
    expect(first.bloomAssessmentToken).toMatch(/^[a-f0-9]{64}$/);
    const savedAnswer = bloomAnswer(first);
    const receipt = await submit(savedAnswer);
    expect(receipt).toMatchObject({ topicSlug: renal, currentBloom: 1, level_correct_count: 1,
      adaptive: { bloomEligible: true } });
    expect(await submit(savedAnswer)).toEqual(receipt);
    expect(await submit(bloomAnswer(first, false))).toMatchObject({ level_correct_count: 1,
      adaptive: { bloomEligible: false } });
    expect(await submit({ ...savedAnswer, sessionId: `local_${randomUUID()}`, submissionId: randomUUID() }, 2))
      .toMatchObject({ currentBloom: 1, level_correct_count: 0, adaptive: { bloomEligible: false } });

    const used = [first.id];
    let up;
    for (let index = 1; index < 26; index++) {
      const question = await select(renal, used);
      expect(question.bloom_level).toBe(1);
      used.push(question.id);
      up = await submit(bloomAnswer(question, index !== 5 && index !== 11));
    }
    expect(new Set(used).size).toBe(26);
    expect(up).toMatchObject({ currentBloom: 2, level_correct_count: 0, event: 'PROMOTION',
      adaptive: { highestBloomLevel: 2 } });
    const lateTicket = await select();
    expect(lateTicket).toMatchObject({ currentBloom: 2, bloom_level: 2, progressResponseId: up.responseId });
    const wrongIds = [lateTicket.id];
    let down;
    for (let index = 0; index < 3; index++) {
      const question = await select(filtration, wrongIds);
      expect(question.bloom_level).toBe(2);
      wrongIds.push(question.id);
      down = await submit(bloomAnswer(question, false));
    }
    expect(down).toMatchObject({ currentBloom: 1, level_correct_count: 0, event: 'DEMOTION',
      adaptive: { highestBloomLevel: 2 } });
    const resumed = await readContinuation(1, renal);
    expect(resumed.bloomProgress).toMatchObject({ currentLevel: 1, highestLevel: 2, transition: 'DEMOTION',
      nameEn: 'Glomerular filtration', nameHu: 'Glomeruláris filtráció', targetedReview: true, focusSlug: filtration });
    expect(resumed.bloomProgress.reviewQuestionIds).toHaveLength(5);
    expect(resumed.bloomProgress.reviewQuestionIds.every(id => id >= 1001 && id <= 1026)).toBe(true);

    const lateAnswer = { ...bloomAnswer(lateTicket), sessionId: `local_${randomUUID()}` };
    const late = await submit(lateAnswer);
    expect(late).toMatchObject({ isCorrect: true, currentBloom: 1, level_correct_count: 0,
      adaptive: { bloomEligible: false } });
    const foundation = await submit(attempt(resumed.bloomProgress.reviewQuestionIds[0]));
    expect(foundation).toMatchObject({ currentBloom: 1, level_correct_count: 0, adaptive: { bloomEligible: false } });
    const reissued = await select();
    expect(reissued).toMatchObject({ currentBloom: 1, bloom_level: 1, progressResponseId: foundation.responseId });
    expect(used).toContain(reissued.id);
    const secondVisit = [];
    for (let index = 0; index < 20; index++) {
      const question = index === 0 ? reissued : await select(renal, secondVisit);
      secondVisit.push(question.id);
      up = await submit(bloomAnswer(question));
    }
    expect(up).toMatchObject({ currentBloom: 2, event: 'PROMOTION', adaptive: { highestBloomLevel: 2 } });
    expect(await select()).toMatchObject({ currentBloom: 2, bloom_level: 2, progressResponseId: up.responseId });
    expect(await readContinuation(1, renal)).toMatchObject({ bloomProgress: { currentLevel: 2, focusSlug: null } });
    const replay = await submit(lateAnswer);
    expect(replay).toMatchObject({ ...late, latestProgress: { responseId: up.responseId, currentBloom: 2 } });
    expect((await pool.query(`SELECT current_bloom_level, unlocked_bloom_level, bloom_visit, level_correct_count
      FROM user_topic_progress WHERE user_id=1 AND topic_slug=$1`, [renal])).rows[0]).toEqual({
      current_bloom_level: 2, unlocked_bloom_level: 2, bloom_visit: 3, level_correct_count: 0,
    });
  });

  test('keeps points while next-level material is unavailable and enables advancement when it is added', async () => {
    await seedBloom(20, 0);
    await pool.query(`INSERT INTO questions (id,topic_id,question_type,correct_answer,options,bloom_level,
      question_text_en,question_text_hu) VALUES
      (2001,101,'single_choice','Missing','{"en":["Red","Blue"],"hu":"paint"}',2,'Question','Kérdés')`);
    const used = [];
    let result;
    for (let index = 0; index < 20; index++) {
      const question = await select(renal, used);
      used.push(question.id);
      result = await submit(bloomAnswer(question));
    }
    expect(result).toMatchObject({ currentBloom: 1, level_correct_count: 20, event: null });
    const review = await readContinuation(1, renal);
    expect(review.bloomProgress).toMatchObject({ exhausted: true, waitingForHigher: true, targetedReview: false });
    expect(review.bloomProgress.reviewQuestionIds).toHaveLength(5);
    expect(await submit({ ...attempt(used[0]), selectionReason: 'BLOOM_CLIMBER_LEVEL_1' })).toMatchObject({
      currentBloom: 1, level_correct_count: 20, adaptive: { bloomEligible: false },
    });
    await pool.query(`UPDATE questions SET correct_answer='Red', options='{"en":["Red","Blue"],"hu":["Piros","Kék"]}'
      WHERE id=2001`);
    expect(await readContinuation(1, renal)).toMatchObject({ bloomProgress: { pendingPromotion: true } });
    expect(await submit(attempt(review.bloomProgress.reviewQuestionIds[0]))).toMatchObject({ currentBloom: 2,
      level_correct_count: 0, event: 'PROMOTION', adaptive: { bloomEligible: false } });
    expect(await select()).toMatchObject({ id: 2001, currentBloom: 2, bloom_level: 2 });
  });

  test('due review and prerequisite attempts update their schedule without touching Bloom points or consecutive misses', async () => {
    await seedBloom(2, 0);
    await pool.query(`INSERT INTO user_topic_progress (user_id,topic_slug,current_bloom_level,unlocked_bloom_level,
      consecutive_wrong,level_correct_count,bloom_visit) VALUES (1,$1,3,3,1,7,0)`, [renal]);
    await pool.query(`INSERT INTO questions (id,topic_id,question_type,correct_answer,options,bloom_level,
      question_text_en,question_text_hu,metadata) VALUES
      (3001,101,'single_choice','Red','{"en":["Red","Blue"],"hu":["Piros","Kék"]}',3,'Apply','Alkalmazás','{"prerequisite_ids":[1001]}')`);
    await pool.query(`INSERT INTO responses (user_id,question_id,is_correct) VALUES (1,3001,false)`);
    await pool.query(`INSERT INTO user_question_progress VALUES (1,1002,2.5,1,1,now()-interval '1 day',false)`);
    const due = await select();
    expect(due).toMatchObject({ id: 1002, currentBloom: 3, selectionReason: 'SRS_REVIEW' });
    expect(due).not.toHaveProperty('bloomAssessmentToken');
    expect(await submit(bloomAnswer(due))).toMatchObject({ currentBloom: 3, level_correct_count: 7,
      adaptive: { bloomEligible: false } });
    const prerequisite = await select();
    expect(prerequisite).toMatchObject({ id: 1001, currentBloom: 3, selectionReason: 'FAIL_DOWN_PREREQ_3001' });
    expect(prerequisite).not.toHaveProperty('bloomAssessmentToken');
    expect(await submit(bloomAnswer(prerequisite, false))).toMatchObject({ currentBloom: 3, level_correct_count: 7,
      adaptive: { bloomEligible: false } });
    expect((await pool.query('SELECT consecutive_wrong FROM user_topic_progress WHERE user_id=1 AND topic_slug=$1',
      [renal])).rows[0].consecutive_wrong).toBe(1);
    expect((await pool.query('SELECT question_id FROM user_question_progress WHERE user_id=1 AND next_review_at>now() ORDER BY question_id')).rows)
      .toEqual([{ question_id: 1001 }, { question_id: 1002 }]);
    const evidence = await submit(bloomAnswer(await select(renal, [1001,1002])));
    expect(evidence).toMatchObject({ currentBloom: 3, level_correct_count: 8, adaptive: { bloomEligible: true } });
    expect(await readContinuation(1, renal)).toMatchObject({ bloomProgress: { wrongStreak: 0 } });
  });

  test('a shortage in the missed subtopic names the gap and returns general review material', async () => {
    await seedBloom(0, 3);
    await pool.query(`INSERT INTO questions (id,topic_id,question_type,correct_answer,options,bloom_level,
      question_text_en,question_text_hu) VALUES
      (1001,102,'single_choice','Red','{"en":["Red","Blue"],"hu":["Piros","Kék"]}',1,'Recall','Felidézés')`);
    await pool.query(`INSERT INTO user_topic_progress (user_id,topic_slug,current_bloom_level,
      unlocked_bloom_level,bloom_visit) VALUES (1,$1,2,2,0)`, [renal]);
    const seen = [];
    for (let index = 0; index < 3; index++) {
      const question = await select(filtration, seen);
      seen.push(question.id);
      await submit(bloomAnswer(question, false));
    }
    expect(await readContinuation(1, renal)).toMatchObject({ bloomProgress: {
      currentLevel: 1, highestLevel: 2, focusSlug: filtration, nameEn: 'Glomerular filtration',
      nameHu: 'Glomeruláris filtráció', targetedReview: false, reviewQuestionIds: [1001],
    } });
  });

  test('continuation adapts to the latest synchronized answers for each learner', async () => {
    await pool.query(`UPDATE topics SET name_en='Test topic', name_hu='Teszt témakör' WHERE id=1;
      INSERT INTO topics (id, slug) VALUES (100,'another-topic');
      INSERT INTO questions (id, topic_id, question_type, correct_answer, options, bloom_level, active) VALUES
        (100,100,'single_choice','Red','["Red","Blue"]',1,true),
        (101,1,'single_choice','Red','["Red","Blue"]',1,false),
        (102,1,'single_choice','Missing','["Red","Blue"]',1,true);
      INSERT INTO responses (user_id, question_id, session_id, is_correct) VALUES
        (NULL,8,10,false), (1,100,NULL,false), (1,101,NULL,false), (1,102,NULL,false)`);
    await submit({ ...attempt(), sessionId: `local_${randomUUID()}`, userAnswer: 'Blue' });
    expect(await readContinuation(1)).toEqual({
      topicSlug: 'test', nameEn: 'Test topic', nameHu: 'Teszt témakör',
      missedCount: 2, questionIds: [7, 8],
    });
    expect(await readContinuation(2)).toBeNull();
    expect(await readContinuation(1, 'another-topic')).toMatchObject({ questionIds: [100] });

    await submit(attempt());
    expect(await readContinuation(1)).toMatchObject({ questionIds: [8] });
    await submit(attempt(8));
    expect(await readContinuation(1)).toMatchObject({ questionIds: [] });
  });

  test('distinct subtopic misses yield a targeted quiz or a relevant bilingual ECG', async () => {
    await pool.query(`
      INSERT INTO topics (id, slug, parent_id, name_en, name_hu, nexus_metadata) VALUES
        (100,'cardiovascular-system',NULL,'Cardiovascular system','Szív- és érrendszer',NULL),
        (101,'cardiovascular-system-conduction',100,'Cardiac conduction','Szív ingerületvezetése','{"practice_ecg_code":"AVB_3"}'),
        (102,'cardiovascular-system-heart-failure',100,'Heart failure','Szívelégtelenség',NULL);
      INSERT INTO questions (id, topic_id, question_type, correct_answer, options, bloom_level) VALUES
        (101,101,'single_choice','Red','["Red","Blue"]',1),
        (102,101,'single_choice','Red','["Red","Blue"]',1),
        (103,102,'single_choice','Red','["Red","Blue"]',1),
        (104,102,'single_choice','Red','["Red","Blue"]',1);
      INSERT INTO ecg_diagnoses VALUES (1,'AVB_3'), (2,'OTHER');
      INSERT INTO ecg_cases (id, diagnosis_id, difficulty, findings_json) VALUES
        (10,1,'beginner','{"history_en":"English only"}'),
        (11,1,'beginner','{"history_en":"Example","history_hu":"Példa"}'),
        (12,2,'beginner','{"history_en":"Example","history_hu":"Példa"}');
      INSERT INTO responses (user_id, question_id, is_correct) VALUES
        (1,101,false), (1,102,false), (1,103,false), (2,104,false),
        (2,103,false), (2,101,true);
    `);
    const next = id => readContinuation(id, 'cardiovascular-system');
    expect(await next(1)).toEqual({
      topicSlug: 'cardiovascular-system-conduction', nameEn: 'Cardiac conduction',
      nameHu: 'Szív ingerületvezetése', missedCount: 2, questionIds: [102, 101], ecgCaseId: 11,
    });
    expect(await next(2)).toEqual({
      topicSlug: 'cardiovascular-system-heart-failure', nameEn: 'Heart failure',
      nameHu: 'Szívelégtelenség', missedCount: 2, questionIds: [103, 104],
    });
    await pool.query('INSERT INTO ecg_practice_attempts (user_id,case_id,diagnosis_correct) VALUES (1,11,true)');
    expect(await next(1)).not.toHaveProperty('ecgCaseId');
    await pool.query('INSERT INTO responses (user_id,question_id,is_correct) VALUES (1,101,true),(1,102,true)');
    expect(await next(1)).toMatchObject({ topicSlug: 'cardiovascular-system-heart-failure', questionIds: [103] });
  });

  test('a rejected quest credit leaves no claim; concurrent retries return one credit and one replay', async () => {
    const controller = require('../../src/controllers/questController');
    const claim = async () => {
      const res = {json: jest.fn()};
      await controller.claimQuest({user:{id:1},body:{questId:'daily_2'}}, res, err => {throw err;});
      return res.json.mock.calls[0][0];
    };
    await pool.query(`INSERT INTO responses(user_id,question_id,is_correct) SELECT 1,n,true FROM generate_series(1,5) n;
      ALTER TABLE users ADD CONSTRAINT test_quest_credit CHECK(coins=0)`);
    try {
      await expect(claim()).rejects.toMatchObject({code:'23514'});
      expect((await pool.query('SELECT * FROM user_claimed_quests')).rowCount).toBe(0);
    } finally {
      await pool.query('ALTER TABLE users DROP CONSTRAINT test_quest_credit');
    }
    const receipts = await Promise.all([claim(), claim()]);
    expect(receipts.map(r => r.awardedTokens).sort((a,b) => a-b)).toEqual([0,20]);
    expect(receipts.map(r => r.newBalance)).toEqual([20,20]);
    expect((await pool.query('SELECT * FROM user_claimed_quests')).rowCount).toBe(1);
  });

  test('an explicit unsupported type cannot create a receipt, progress or reward', async () => {
    for (const type of ['', 'future_type']) {
      await pool.query(
        `INSERT INTO questions (id, topic_id, question_type, correct_answer, options, bloom_level)
         SELECT 107, topic_id, $1, correct_answer, options, bloom_level FROM questions WHERE id = 7
         ON CONFLICT (id) DO UPDATE SET question_type = EXCLUDED.question_type`, [type]
      );
      await expect(submit(attempt(107))).rejects.toMatchObject({statusCode: 422});
      expect(await counts()).toEqual({coins: 0, answers: 0, activity: 0, progress: 0});
    }
  });

  test('concurrent retries replay one receipt, fresh attempts update progress and credit distinct questions', async () => {
    const first = attempt();
    const [a, replay, b] = await Promise.all([
      submit(first), submit(first), submit(attempt()), submit(attempt(8)),
    ]);
    expect(connections.size).toBeGreaterThan(1);
    expect(replay).toMatchObject(a);
    expect(a.responseId).toMatch(/^[1-9][0-9]*$/);
    expect(a.isCorrect).toBe(true);
    expect(a.coinsEarned + b.coinsEarned).toBe(1);
    expect(await counts()).toEqual({ coins: 2, answers: 3, activity: 3, progress: 3 });
    const reset = await pool.query("SELECT last_coin_reset_date=(NOW() AT TIME ZONE 'UTC')::date AS ok FROM users WHERE id=1");
    expect(reset.rows[0].ok).toBe(true);
  });

  test('two tabs can replay the same offline attempt but cannot reuse its ID across rounds', async () => {
    const payload = {...attempt(), sessionId: 'local_first'};
    const [first, retry, collision] = await Promise.allSettled([
      submit(payload), submit(payload), submit({...payload, sessionId: 'local_second'}),
    ]);
    // Either round may win the database lock.
    if (first.status === 'fulfilled') {
      expect(retry).toEqual(first);
      expect(collision).toMatchObject({status: 'rejected', reason: {statusCode: 409}});
    } else {
      expect(collision.status).toBe('fulfilled');
      expect(first).toMatchObject({status: 'rejected', reason: {statusCode: 409}});
      expect(retry).toMatchObject({status: 'rejected', reason: {statusCode: 409}});
    }
    await expect(submit({...payload, sessionId: null})).rejects.toMatchObject({statusCode: 409});
    expect(await counts()).toEqual({coins: 1, answers: 1, activity: 1, progress: 1});
  });

  test('a superseded replay preserves its grade and reports current progress for its own topic and user', async () => {
    await addSubject();
    const body = attempt();
    const first = await submit(body);
    const newest = await submit({...attempt(8), userAnswer: 'Kék'});
    await submit({...attempt(101), userAnswer: 'Red'});
    await submit({...attempt(), sessionId: null}, 2);
    const before = await counts();
    const headers = jest.fn();
    expect(await submit(body, 1, headers)).toEqual({
      ...first,
      latestProgress: {
        responseId: newest.responseId, currentBloom: newest.currentBloom,
        streak: newest.streak, mastery: newest.mastery, level_correct_count: newest.level_correct_count,
      },
    });
    expect(headers).toHaveBeenCalledWith('X-ArborMed-Progress-Superseded', '1');
    expect(await counts()).toEqual(before);
  });

  test('new receipts require an owner and historical receipts without scope still replay', async () => {
    const payload = {...attempt(), sessionId: 'local_old'};
    await expect(pool.query('INSERT INTO responses (submission_id) VALUES ($1)', [payload.submissionId]))
      .rejects.toMatchObject({code: '23514', constraint: 'responses_submission_owner'});
    await pool.query('INSERT INTO responses (question_id) VALUES ($1)', [payload.questionId]);
    const sql = 'INSERT INTO responses (user_id, question_id, submission_id, submission_input, submission_result) VALUES (1, $1, $2, $3, $4)';
    const saved = await pool.query(`${sql} RETURNING id::text AS id`, [
      payload.questionId, payload.submissionId, JSON.stringify(payload.userAnswer), {isCorrect: true},
    ]);
    await expect(submit(payload)).resolves.toEqual({isCorrect: true, responseId: saved.rows[0].id});
    await expect(submit(payload, 2)).resolves.toMatchObject({isCorrect: true});
    expect(await counts()).toEqual({coins: 0, answers: 3, activity: 1, progress: 0});
  });

  test('late database failure rolls every write back and the same attempt can succeed on retry', async () => {
    const payload = attempt();
    await pool.query('ALTER TABLE user_activity ADD CONSTRAINT reject_log CHECK (false) NOT VALID');
    try {
      await expect(submit(payload)).rejects.toMatchObject({ code: '23514' });
      expect(await counts()).toEqual({ coins: 0, answers: 0, activity: 0, progress: 0 });
      expect((await pool.query('SELECT * FROM user_question_progress')).rowCount).toBe(0);
    } finally {
      await pool.query('ALTER TABLE user_activity DROP CONSTRAINT reject_log');
    }
    const accepted = await submit(payload);
    expect(await submit(payload)).toEqual(accepted);
    expect(await counts()).toEqual({ coins: 1, answers: 1, activity: 1, progress: 1 });
    await expect(submit({...payload, userAnswer: 'Kék'})).rejects.toMatchObject({ statusCode: 409 });
    await expect(submit(payload, 2)).rejects.toMatchObject({ statusCode: 400 });
  });

  test('a newer failure with no usable prerequisite does not hide an older actionable one', async () => {
    await addSubject();
    await pool.query(`UPDATE questions SET bloom_level=3, metadata='{"prerequisite_ids":["junk"," 000101 ","999999999999999999999"]}' WHERE id=102;
      UPDATE questions SET bloom_level=4, metadata='{"prerequisite_ids":[8]}' WHERE id=103;
      INSERT INTO responses(user_id,question_id,is_correct) VALUES (1,102,false),(1,103,false)`);
    expect(await nextQuestion('subject', '8')).toMatchObject({id:101, selectionReason:'FAIL_DOWN_PREREQ_102'});
    expect(await nextQuestion('subject')).toMatchObject({id:8, selectionReason:'FAIL_DOWN_PREREQ_103'});
    await pool.query('UPDATE questions SET metadata=$1 WHERE id=103', [{prerequisite_ids:false}]);
    await pool.query('UPDATE questions SET metadata=$1::jsonb WHERE id=102', ['{"prerequisite_ids":[101.0]}']);
    expect(await nextQuestion('subject')).toMatchObject({id:101, selectionReason:'FAIL_DOWN_PREREQ_102'});
    await pool.query('UPDATE questions SET metadata=$1 WHERE id=102', [{prerequisite_ids:['\t00101\n']}]);
    expect(await nextQuestion('subject')).toMatchObject({id:101, selectionReason:'FAIL_DOWN_PREREQ_102'});
  });

  test('mastery commits once with duplicate, retired and malformed Nexus links', async () => {
    await addSubject();
    await pool.query(`UPDATE questions SET active=false WHERE id=102;
      UPDATE topics SET nexus_metadata='{"nexus_links":[null,5,{"topic_slug":"sibling"},{"topic_slug":"sibling"},{"topic_slug":"missing"},{"topic_slug":"section"},{"topic_slug":"test"}]}' WHERE id=101;
      INSERT INTO user_topic_progress(user_id,topic_slug,current_bloom_level,mastery_score) VALUES (1,'test',3,65);
      INSERT INTO user_question_progress(user_id,question_id,easiness_factor,interval_days,repetition_count)
        VALUES(1,101,2.5,6,2)`);
    const body = {...attempt(101), userAnswer:'Red'};
    const receipt = await submit(body);
    expect(receipt).toMatchObject({isCorrect:true, mastery:100, coinsEarned:1});
    expect(await submit(body)).toEqual(receipt);
    const progress = await pool.query('SELECT topic_slug,current_bloom_level FROM user_topic_progress ORDER BY topic_slug');
    expect(progress.rows).toEqual([
      {topic_slug:'section',current_bloom_level:1}, {topic_slug:'sibling',current_bloom_level:2}, {topic_slug:'test',current_bloom_level:3},
    ]);
  });

  test('a late compatibility-adapter error rolls back the SRS row and retry advances it once', async () => {
    const adapter = require('../../src/services/adaptiveEngine');
    const answer = () => adapter.processAnswerResult(1, 'test', true, 7);
    await pool.query('ALTER TABLE user_topic_progress ADD CONSTRAINT reject_progress CHECK (false) NOT VALID');
    try {
      await expect(answer()).rejects.toMatchObject({code:'23514'});
      expect((await pool.query('SELECT * FROM user_question_progress')).rows).toEqual([]);
    } finally {
      await pool.query('ALTER TABLE user_topic_progress DROP CONSTRAINT reject_progress');
    }
    await answer();
    expect((await pool.query('SELECT repetition_count FROM user_question_progress')).rows).toEqual([{repetition_count:1}]);
  });

  test.each([
    ['day', [4], 24], ['week', [3, 4], 7], ['month', [2, 3, 4, 5, 6], 30],
  ])('the %s activity buckets and mistake IDs cover the same calendar period and owner', async (timeframe, ids, buckets) => {
    const stats = require('../../src/controllers/statsController');
    await pool.query(`INSERT INTO responses(user_id,question_id,session_id,is_correct,created_at) VALUES
      (1,1,NULL,false,'2026-10-31 23:59'), (1,2,NULL,false,'2026-11-08 23:59'),
      (NULL,3,10,false,'2026-11-09'), (1,4,NULL,false,'2026-11-15 23:59'),
      (1,5,NULL,false,'2026-11-16'), (1,6,NULL,false,'2026-11-30 23:59'),
      (1,7,NULL,false,'2026-12-01'), (2,8,10,false,'2026-11-15')`);
    const req = { user: { id: 1 }, query: { timeframe, anchorDate: '2026-11-15' } };
    const read = async handler => {
      const res = { json: jest.fn() };
      await handler(req, res, err => { throw err; });
      return res.json.mock.calls[0][0];
    };
    expect(await read(stats.getMistakesByTimeframe)).toEqual(ids);
    const rows = await read(stats.getActivity);
    expect(rows).toHaveLength(buckets);
    expect(rows.reduce((sum, row) => sum + row.count, 0)).toBe(ids.length);
    expect(rows.find(row => row.calendar_date === '2026-11-15')).toBeDefined();
  });

  test('readiness omits seeded topics and retains legacy sections with recorded study', async () => {
    const stats = require('../../src/controllers/statsController');
    await addSubject();
    await pool.query(`INSERT INTO user_topic_progress(user_id,topic_slug,current_bloom_level,last_studied_at)
      VALUES(1,'sibling',2,now()),(1,'section',1,now());
      INSERT INTO responses(user_id,question_id,is_correct) VALUES(2,103,true),(1,101,false);`);
    let result;
    await stats.getReadiness({user:{id:1}}, {json: value => {result=value;}}, err => {throw err;});
    expect(result.breakdown.map(row => row.slug)).toEqual(['section']);
    await pool.query("UPDATE user_topic_progress SET total_answered=1 WHERE topic_slug='sibling'");
    await stats.getReadiness({user:{id:1}}, {json: value => {result=value;}}, err => {throw err;});
    expect(result.breakdown.map(row => row.slug).sort()).toEqual(['section','sibling']);
  });

  test('the persisted balance matches a quiz credit on a nullable historical account', async () => {
    await pool.query('UPDATE users SET coins=NULL, daily_coins_earned=NULL, daily_coins_softcap_progress=NULL WHERE id=1');
    const payload = attempt();
    const receipt = await submit(payload);
    expect(receipt.coinsEarned).toBe(1);
    expect(await submit(payload)).toEqual(receipt);
    const { rows } = await pool.query('SELECT coins,daily_coins_earned,daily_coins_softcap_progress FROM users WHERE id=1');
    expect(rows[0]).toEqual({coins:1, daily_coins_earned:1, daily_coins_softcap_progress:0});
  });

  test('day rollover credits the first reward with one users update', async () => {
    const economy = require('../../src/services/economyService');
    const client = await pool.connect();
    try {
      await client.query('BEGIN');
      const day = '2026-02-02';
      await client.query("UPDATE users SET last_coin_reset_date='2026-02-01', daily_coins_earned=57, daily_coins_softcap_progress=4 WHERE id=1");
      const tracked = {query: jest.fn((...args) => client.query(...args))};
      expect(await economy.processQuizCoinReward(tracked, 1, day)).toBe(1);
      const { rows } = await client.query('SELECT last_coin_reset_date::text AS day, daily_coins_earned, daily_coins_softcap_progress, coins FROM users WHERE id=1');
      expect(rows[0]).toEqual({day, daily_coins_earned:1, daily_coins_softcap_progress:0, coins:1});
      expect(tracked.query.mock.calls.filter(([sql]) => /UPDATE users/i.test(sql))).toHaveLength(1);
    } finally {
      await client.query('ROLLBACK');
      client.release();
    }
  });

  test('the soft cap uses the exact UTC day recorded by the locked credit operation', async () => {
    const economy = require('../../src/services/economyService');
    const { day } = (await pool.query("SELECT ((now() AT TIME ZONE 'UTC')::date + 1)::text AS day")).rows[0];
    const client = await pool.connect();
    try {
      await client.query('BEGIN');
      await client.query('UPDATE users SET last_coin_reset_date=$1, daily_coins_earned=50, daily_coins_softcap_progress=3 WHERE id=1', [day]);
      expect(await economy.processQuizCoinReward(client, 1, day)).toBe(0);
      expect(await economy.processQuizCoinReward(client, 1, day)).toBe(1);
      const state = (await client.query('SELECT last_coin_reset_date::text AS day,daily_coins_earned,coins FROM users WHERE id=1')).rows[0];
      expect(state).toEqual({day, daily_coins_earned:51, coins:1});
    } finally {
      await client.query('ROLLBACK');
      client.release();
    }
  });

  async function nextQuestion(topic, exclude = '') {
    let question, error;
    await getNextQuestion({user:{id:1}, query:{topic, exclude}}, {json: value => { question = value; }}, err => { error = err; });
    if (error) throw error;
    return question;
  }

  async function addSubject() {
    await pool.query(`INSERT INTO topics(id,slug,parent_id) VALUES (100,'subject',NULL),(101,'section',100),(102,'sibling',100);
      INSERT INTO questions(id,topic_id,question_type,correct_answer,options,bloom_level) VALUES
        (101,101,'single_choice','Red','["Red","Blue"]',1), (102,101,'single_choice','Red','["Red","Blue"]',2),
        (103,102,'single_choice','Red','["Red","Blue"]',1);`);
  }

  test('subject practice selects, reports and reviews at each question’s own section level', async () => {
    await addSubject();
    await pool.query("INSERT INTO user_topic_progress(user_id,topic_slug,current_bloom_level,level_correct_count) VALUES (1,'section',1,19)");
    const receipt = await submit({...attempt(101), userAnswer:'Red'});
    expect(receipt).toMatchObject({topicSlug:'section', currentBloom:2});
    expect(await nextQuestion('subject','103')).toMatchObject({id:102,topic_slug:'section',currentBloom:2,selectionReason:'BLOOM_CLIMBER_LEVEL_2'});
    expect(await nextQuestion('subject','102')).toMatchObject({id:103,topic_slug:'sibling',currentBloom:1});
    await pool.query("UPDATE user_question_progress SET next_review_at=NOW() - INTERVAL '1 day' WHERE question_id=101");
    expect(await nextQuestion('subject')).toMatchObject({id:101,currentBloom:2,selectionReason:'SRS_REVIEW'});
    let topics;
    await getTopics({}, {json: rows => {topics = rows;}}, err => { throw err; });
    expect(Number(topics.find(row => row.slug === 'subject').question_count)).toBe(3);
  });

  test('a first-time linked section starts at its Nexus level and empty topics create no student history', async () => {
    await addSubject();
    await pool.query(`UPDATE topics SET nexus_metadata='{"nexus_links":[{"topic_slug":"test"}]}' WHERE id=101;
      INSERT INTO user_topic_progress(user_id,topic_slug,mastery_score) VALUES(1,'test',80);`);
    expect(await nextQuestion('subject','103')).toMatchObject({id:102,topic_slug:'section',currentBloom:2});
    await expect(nextQuestion('missing')).rejects.toMatchObject({statusCode:404});
    expect((await pool.query("SELECT * FROM user_topic_progress WHERE topic_slug IN ('missing','subject')")).rowCount).toBe(0);
  });

  test('a corrected clinical question stops triggering its prerequisite and old nonnumeric links do not break selection', async () => {
    await addSubject();
    await pool.query(`UPDATE questions SET bloom_level=3, metadata='{"prerequisite_ids":["legacy-key",101]}' WHERE id=102;
      INSERT INTO responses(user_id,question_id,is_correct) VALUES (1,102,false);`);
    expect(await nextQuestion('subject')).toMatchObject({id:101,topic_slug:'section',selectionReason:'FAIL_DOWN_PREREQ_102'});
    await pool.query('INSERT INTO responses(user_id,question_id,is_correct) VALUES (1,102,true)');
    expect(await nextQuestion('subject','103')).toMatchObject({id:101,selectionReason:'BLOOM_CLIMBER_LEVEL_1'});
  });

  test('a legacy zero interval and saturated repetition count can receive a durable quiz receipt', async () => {
    await pool.query(`INSERT INTO user_question_progress
      (user_id,question_id,easiness_factor,interval_days,repetition_count)
      VALUES (1,7,2.5,0,2147483647)`);
    const body = attempt(7);
    const receipt = await submit(body);
    expect(receipt).toMatchObject({isCorrect:true});
    expect(await submit(body)).toEqual(receipt);
    const saved = await pool.query(`SELECT repetition_count,interval_days,next_review_at > now() AS scheduled
      FROM user_question_progress WHERE user_id=1 AND question_id=7`);
    expect(saved.rows).toEqual([{repetition_count:2147483647, interval_days:1, scheduled:true}]);
  });

  test('a long run of correct practice remains schedulable and a lapse still resets the review', async () => {
    const previous = {interval:70_000_000, repetition:19};
    await pool.query('INSERT INTO user_question_progress(user_id,question_id,easiness_factor,interval_days,repetition_count) VALUES (1,7,4,$1,$2)',
      [previous.interval, previous.repetition]);
    const payload = attempt(7);
    const receipt = await submit(payload);
    expect(receipt).toMatchObject({isCorrect:true});
    expect(await submit(payload)).toEqual(receipt);
    const {next_review_at: due, interval_days: interval} = (await pool.query('SELECT * FROM user_question_progress WHERE question_id=7')).rows[0];
    expect(Number.isFinite(due.valueOf())).toBe(true);
    expect(interval).toBe(receipt.adaptive.srs.interval);
    expect((await submit({...attempt(7), userAnswer:'Blue'})).adaptive.srs.interval).toBe(1);
  });

  test.each([true,false])('reordered checkbox selections replay the same attempt (UUID=%s)', async (useUuid) => {
    await addSubject();
    await pool.query(`UPDATE questions SET question_type='multiple_choice', correct_answer='["Red","Blue"]' WHERE id=101`);
    const body = {...attempt(101), userAnswer:['Red','Blue']};
    if (!useUuid) delete body.submissionId;
    const first = await submit(body);
    expect(first.isCorrect).toBe(true);
    expect(await submit({...body, userAnswer:['Blue','Red']})).toEqual(first);
    const saved = (await pool.query('SELECT quality FROM responses WHERE question_id=101')).rows;
    expect(saved).toEqual([{quality:first.adaptive.quality}]);
    if (useUuid) await expect(submit({...body,userAnswer:['Red','Red']})).rejects.toMatchObject({statusCode:409});
  });

  test('legacy numeric and text session IDs replay one submission and one reward', async () => {
    const body = {sessionId: 10, questionId: 7, userAnswer: 'Piros'};
    const first = await submit(body);
    expect(await submit({...body, sessionId: '10'})).toEqual(first);
    expect(await counts()).toEqual({coins: 1, answers: 1, activity: 1, progress: 1});
  });

  test('numeric retries recognize a historical receipt hashed with the text session ID', async () => {
    const body = {sessionId: 10, questionId: 7, userAnswer: 'Piros'};
    const first = await submit(body);
    const hex = require('node:crypto').createHash('sha256')
      .update(JSON.stringify([1, '10', 7, 'Piros'])).digest('hex');
    const historicalId = [hex.slice(0,8), hex.slice(8,12), hex.slice(12,16), hex.slice(16,20), hex.slice(20,32)].join('-');
    const receipt = {...first, submissionId: historicalId};
    await pool.query('UPDATE responses SET submission_id=$1, submission_result=$2', [historicalId, JSON.stringify(receipt)]);
    expect(await submit(body)).toEqual(receipt);
    expect(await counts()).toEqual({coins: 1, answers: 1, activity: 1, progress: 1});
  });

  test('a modern retry cannot attribute a saved receipt to a different study session', async () => {
    const first = attempt();
    await submit(first);
    await expect(submit({...first, sessionId: null})).rejects.toMatchObject({statusCode: 409});
    expect(await counts()).toEqual({coins: 1, answers: 1, activity: 1, progress: 1});
  });

  test('installed clients can replay a submission without a UUID', async () => {
    const legacy = {sessionId: 'local_123', questionId: 7, userAnswer: 'Piros'};
    expect(await submit(legacy)).toEqual(await submit(legacy));
    expect(await counts()).toEqual({ coins: 1, answers: 1, activity: 1, progress: 1 });
  });
});
