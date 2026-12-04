const db = require('../config/db');
const { isDeepStrictEqual } = require('node:util');
const { positiveId } = require('../utils/quizIds');
const { createHash } = require('node:crypto');
const pedagogicalEngine = require('../services/pedagogicalEngine');
const bloomProgression = require('../services/bloomProgression');
const questionTypeRegistry = require('../services/questionTypes/registry');
const gradeableQuestion = require('../services/questionTypes/gradeableQuestion');
const translationController = require('./translationController');
const AppError = require('../utils/AppError');
const { secureShuffleArray } = require('../utils/cryptoUtils');
const catchAsync = require('../utils/catchAsync');
const { withTransaction } = require('../utils/dbHelpers');
const economyService = require('../services/economyService');

exports.startSession = catchAsync(async (req, res, _next) => {
  const userId = req.user.id;
  const result = await db.query(
    'INSERT INTO quiz_sessions (user_id) VALUES ($1) RETURNING *',
    [userId]
  );
  res.status(201).json(result.rows[0]);
});

exports.getNextQuestion = catchAsync(async (req, res, next) => {
  const userId = req.user.id;
  const topic = typeof req.query.topic === 'string' ? req.query.topic.trim() : '';
  const { exclude } = req.query;

  if (!topic) {
    return next(new AppError('Topic is required', 400));
  }

  const excludedIds = [].concat(exclude ?? []).filter(part => typeof part === 'string')
    .flatMap(part => part.split(',')).map(positiveId).filter(id => id !== null);
  const bloomScope = await bloomProgression.findScope(userId, topic);
  let question;
  // Older databases can contain unusable keys. Preserve the engine ordering
  // and exclude each rejected candidate before selecting again.
  const seen = new Set(excludedIds);
  while (!question) {
    const candidate = await pedagogicalEngine.getChallenge(userId, topic, [...seen], null, bloomScope);
    if (!candidate || seen.has(candidate.id)) break;
    seen.add(candidate.id);
    question = gradeableQuestion(candidate);
  }

  if (!question) {
    return next(
      new AppError('No more questions available for this topic', 404)
    );
  }

  const clientQuestion = questionTypeRegistry.prepareForClient(question);

  const qType = questionTypeRegistry.getType(question.question_type);
  const shouldShuffle = qType ? qType.shouldShuffleOptions : true;

  if (shouldShuffle) {
    if (clientQuestion.choice_options) secureShuffleArray(clientQuestion.choice_options);
    let opts = clientQuestion.options;
    if (typeof opts === 'string') {
      try {
        opts = JSON.parse(opts);
      } catch {
        /* keep as-is */
      }
    }
    if (Array.isArray(opts)) {
      clientQuestion.options = secureShuffleArray(opts);
    }
  }

  res.json({
    ...clientQuestion,
    selectionReason: question.selectionReason,
    ...(bloomScope ? bloomProgression.progressFields(bloomScope) : {}),
    ...(question.bloomAssessmentToken ? { bloomAssessmentToken: question.bloomAssessmentToken } : {}),
  });
});

exports.getLearningPaths = catchAsync(async (_req, res) => {
  res.json(await bloomProgression.listScopes());
});

exports.getContinuation = catchAsync(async (req, res) => {
  const scope = await bloomProgression.findScope(req.user.id, req.params.slug);
  const bloomProgress = scope ? await bloomProgression.recommendation(req.user.id, scope) : null;
  const { rows } = await db.query(`
    SELECT q.*, root.name_en AS "rootNameEn", root.name_hu AS "rootNameHu",
           t.slug AS "topicSlug", t.name_en AS "nameEn", t.name_hu AS "nameHu",
           t.nexus_metadata ->> 'practice_ecg_code' AS "ecgCode", latest.is_correct
    FROM topics root
    JOIN topics t ON CASE WHEN $3::int[] IS NULL
       THEN t.id = root.id OR t.parent_id = root.id ELSE t.id = ANY($3::int[]) END
    JOIN questions q ON q.topic_id = t.id AND q.active
    JOIN LATERAL (
      SELECT r.id, r.is_correct
      FROM responses r
      LEFT JOIN quiz_sessions s ON r.user_id IS NULL AND s.id = r.session_id
      WHERE r.question_id = q.id AND r.is_correct IS NOT NULL
        AND (r.user_id = $1 OR (r.user_id IS NULL AND s.user_id = $1))
      ORDER BY r.id DESC
      LIMIT 1
    ) latest ON true
    WHERE root.slug = $2
    ORDER BY latest.id DESC
  `, [req.user.id, scope?.root_slug ?? req.params.slug, scope?.topic_ids ?? null]);

  res.set('Cache-Control', 'private, no-store');
  const practiced = rows.filter(gradeableQuestion);
  if (!practiced.length) return res.json(!scope ? null : {
    topicSlug: scope.root_slug, nameEn: scope.root_name_en, nameHu: scope.root_name_hu,
    missedCount: 0, questionIds: [], bloomProgress, progressTopicSlug: scope.root_slug,
  });
  // Rows are newest first, so an equal number of errors favors the subtopic
  // with the more recent missed question.
  const misses = new Map();
  for (const row of practiced) {
    if (row.is_correct) continue;
    const group = misses.get(row.topicSlug) ?? [];
    group.push(row);
    misses.set(row.topicSlug, group);
  }
  const selected = [...misses.values()].sort((a, b) => b.length - a.length)[0] ?? [];
  const target = selected[0];
  const root = practiced[0];
  let ecgCaseId;
  if (target?.ecgCode) {
    const { rows: [suggested] } = await db.query(`
      SELECT c.id
      FROM ecg_cases c JOIN ecg_diagnoses d ON d.id = c.diagnosis_id
      LEFT JOIN LATERAL (
        SELECT a.diagnosis_correct FROM ecg_practice_attempts a
        WHERE a.user_id = $1 AND a.case_id = c.id ORDER BY a.id DESC LIMIT 1
      ) latest ON true
      WHERE d.code = $2 AND latest.diagnosis_correct IS DISTINCT FROM TRUE
        AND NULLIF(BTRIM(c.findings_json ->> 'history_en'), '') IS NOT NULL
        AND NULLIF(BTRIM(c.findings_json ->> 'history_hu'), '') IS NOT NULL
      ORDER BY CASE c.difficulty WHEN 'beginner' THEN 0 WHEN 'intermediate' THEN 1 ELSE 2 END, c.id
      LIMIT 1
    `, [req.user.id, target.ecgCode]);
    ecgCaseId = suggested?.id;
  }
  res.json({
    topicSlug: target?.topicSlug ?? scope?.root_slug ?? req.params.slug,
    nameEn: target ? target.nameEn : root.rootNameEn,
    nameHu: target ? target.nameHu : root.rootNameHu,
    missedCount: selected.length,
    questionIds: selected.slice(0, 5).map(row => row.id),
    ...(ecgCaseId == null ? {} : { ecgCaseId }),
    ...(bloomProgress ? { bloomProgress, progressTopicSlug: scope.root_slug } : {}),
  });
});

const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

// Installed clients predate UUIDs. Scope their retries to the same student,
// session, question and answer. Sessionless clients get a UTC-day scope.
function legacySubmissionId(userId, scope, questionId, answer) {
  const source = JSON.stringify([userId, scope, questionId,
    answer && typeof answer === 'object' && !Array.isArray(answer)
      ? Object.fromEntries(Object.entries(answer).sort(([a], [b]) => a.localeCompare(b))) : answer]);
  const hash = createHash('sha256').update(source).digest('hex');
  return [hash.slice(0,8), hash.slice(8,12), hash.slice(12,16), hash.slice(16,20), hash.slice(20,32)].join('-');
}

const isChoiceList = value => Array.isArray(value) && value.every(item => typeof item === 'string' || typeof item === 'number');

function sameSubmittedAnswer(first, second) {
  if (isChoiceList(first) && isChoiceList(second)) {
    // Checkbox order has no meaning. Retain types and duplicate counts.
    const ordered = values => values.map(item => JSON.stringify(item)).sort();
    return isDeepStrictEqual(ordered(first), ordered(second));
  }
  return isDeepStrictEqual(first, second);
}

async function replayReceipt(client, userId, saved) {
  const receipt = { ...saved.submission_result, responseId: saved.response_id };
  if (!receipt.topicSlug) return { receipt };
  const { rows: [latestProgress] } = await client.query(
    `SELECT r.id::text AS "responseId", COALESCE(p.current_bloom_level, 1) AS "currentBloom",
       COALESCE(p.current_streak, 0) AS streak, COALESCE(p.mastery_score, 0) AS mastery,
       COALESCE(p.level_correct_count, 0) AS level_correct_count
     FROM responses r
     LEFT JOIN user_topic_progress p ON p.user_id = r.user_id AND p.topic_slug = $3
     WHERE r.user_id = $1 AND r.id > $2 AND r.submission_result ->> 'topicSlug' = $3
     ORDER BY r.id DESC LIMIT 1`,
    [userId, saved.response_id, receipt.topicSlug]
  );
  return { receipt, latestProgress };
}

exports.submitAnswer = catchAsync(async (req, res) => {
  if (!req.body || typeof req.body !== 'object' || Array.isArray(req.body)) {
    throw new AppError('A submission object is required', 400);
  }
  const { sessionId, questionId, userAnswer, responseTimeMs, quality, selectionReason, bloomAssessmentToken } = req.body;
  const userId = req.user.id;
  if (req.body.submissionUserId != null && req.body.submissionUserId !== userId) {
    throw new AppError('Submission belongs to another account', 403);
  }
  const id = positiveId(questionId);
  if (id === null) throw new AppError('Invalid question ID', 400);
  const legacy = req.body.submissionId === undefined;
  if (quality != null && (!Number.isInteger(quality) || quality < 0 || quality > 5)) {
    throw new AppError('Quality must be an integer between 0 and 5', 400);
  }
  if (userAnswer == null) throw new AppError('An answer is required', 400);
  const offline = sessionId == null || (typeof sessionId === 'string' && sessionId.startsWith('local_'));
  const session = offline ? null : positiveId(sessionId);
  if (!offline && session === null) throw new AppError('Invalid session ID', 400);
  const offlineScope = offline ? (sessionId ?? '') : null;
  if (offlineScope !== null && (offlineScope.length > 128 || offlineScope.includes('\0'))) {
    throw new AppError('Invalid session ID', 400);
  }

  // Older releases hashed the wire representation of sessionId. Recognize both
  // the numeric and canonical text form, as well as the submitted spelling.
  const scopes = legacy && session !== null
    ? [...new Set([session, String(session), sessionId])]
    : [sessionId ?? new Date().toISOString().slice(0, 10)];
  const receiptIds = legacy
    ? scopes.map(scope => legacySubmissionId(userId, scope, id, userAnswer))
    : [req.body.submissionId];
  const submissionId = receiptIds[0];
  if (typeof submissionId !== 'string' || !uuid.test(submissionId)) throw new AppError('A valid submission ID is required', 400);

  const result = await withTransaction(async client => {
    // Serialize all progress and reward changes for this student, including first-time rows.
    await client.query('SELECT id FROM users WHERE id = $1 FOR UPDATE', [userId]);
    const prior = await client.query(
      'SELECT id::text AS response_id, question_id, session_id, submission_scope, submission_input, submission_result FROM responses WHERE user_id = $1 AND submission_id = ANY($2::uuid[]) ORDER BY responses.id LIMIT 1',
      [userId, receiptIds]
    );
    if (prior.rows.length) {
      const saved = prior.rows[0];
      const scopeMatches = saved.submission_scope == null || saved.submission_scope === offlineScope;
      if ((saved.session_id ?? null) !== session || !scopeMatches || saved.question_id !== id || !sameSubmittedAnswer(saved.submission_input, userAnswer)) {
        throw new AppError('Submission ID already used for a different answer', 409);
      }
      return replayReceipt(client, userId, saved);
    }
    if (legacy && isChoiceList(userAnswer) && userAnswer.length > 1) {
      // Installed clients derive the receipt ID from the original answer order.
      // Recognize old receipts without coalescing modern UUIDs or other sessions.
      const candidates = await client.query(
        `SELECT id::text AS response_id, submission_id, submission_input, submission_result FROM responses
         WHERE user_id = $1 AND question_id = $2 AND session_id IS NOT DISTINCT FROM $3::int
           AND submission_input @> $4::jsonb AND submission_input <@ $4::jsonb`,
        [userId, id, session, JSON.stringify(userAnswer)]
      );
      const saved = candidates.rows.find(row => sameSubmittedAnswer(row.submission_input, userAnswer) &&
        scopes.some(scope => row.submission_id === legacySubmissionId(userId, scope, id, row.submission_input)));
      if (saved) return replayReceipt(client, userId, saved);
    }
    if (session !== null) {
      const owned = await client.query('SELECT id FROM quiz_sessions WHERE id = $1 AND user_id = $2', [session, userId]);
      if (!owned.rows.length) throw new AppError('Invalid session ID', 400);
    }
    const qResult = await client.query(
      'SELECT q.*, t.slug AS topic_slug FROM questions q JOIN topics t ON q.topic_id = t.id WHERE q.id = $1', [id]
    );
    if (!qResult.rows.length) throw new AppError('Question not found', 404);
    const question = gradeableQuestion(qResult.rows[0]);
    if (!question) throw new AppError('Question is unavailable for practice', 422);
    const scope = await bloomProgression.findScope(userId, question.topic_slug, client);
    const progressTopic = scope?.root_slug ?? question.topic_slug;
    const grade = questionTypeRegistry.checkAnswer(question, userAnswer);
    const isCorrect = grade.correct;
    const measuredQuality = quality == null || isCorrect ? quality : Math.min(quality, 2);
    const correctAnswer = grade.correctAnswer ?? question.correct_answer;
    const elapsed = Math.max(100, Math.min(3600000, parseInt(responseTimeMs) || 1000));
    const answered = await client.query(
      `INSERT INTO responses (user_id, session_id, question_id, user_answer, is_correct, response_time_ms,
          quality, selection_reason, submission_id, submission_input, submission_scope)
       VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11) RETURNING id::text AS id`,
      [userId, session, id, JSON.stringify(grade?.displayAnswer ?? userAnswer), isCorrect, elapsed,
        measuredQuality, scope ? 'BLOOM_PRACTICE' : selectionReason, submissionId, JSON.stringify(userAnswer), offlineScope]
    );
    const assessment = scope ? { scope, question, token: bloomAssessmentToken, responseId: answered.rows[0].id } : null;
    const adaptive = await pedagogicalEngine.resolveResponse(userId, progressTopic, id, isCorrect, measuredQuality, elapsed, client, assessment);
    let coinsEarned = 0;
    if (isCorrect) {
      // Retries of a different attempt can advance study history. Only the
      // first correct answer to each question per UTC day earns coin credit.
      const credit = await client.query(
        `UPDATE responses SET reward_day = (statement_timestamp() AT TIME ZONE 'UTC')::date
         WHERE id = $1 AND NOT EXISTS (
           SELECT 1 FROM responses WHERE user_id = $2 AND question_id = $3
             AND reward_day = (statement_timestamp() AT TIME ZONE 'UTC')::date
         ) RETURNING reward_day::text AS day`, [answered.rows[0].id, userId, id]
      );
      if (credit.rows.length) {
        coinsEarned = await economyService.processQuizCoinReward(client, userId, credit.rows[0].day);
      }
    }
    const receipt = {
      responseId: answered.rows[0].id,
      submissionId, topicSlug: progressTopic, isCorrect, correctAnswer, explanation: question.explanation_en, explanation_hu: question.explanation_hu,
      coinsEarned, masteryScore: adaptive.mastery_score, mastery: adaptive.mastery_score, coverage: adaptive.mastery_score,
      streak: adaptive.streak, currentBloom: adaptive.currentBloomLevel ?? question.bloom_level ?? 1,
      newLevel: adaptive.newLevel, levelDirection: adaptive.levelDirection, streakProgress: adaptive.streakProgress,
      level_correct_count: adaptive.level_correct_count, event: adaptive.event, adaptive,
    };
    await client.query(
      'UPDATE responses SET submission_result = $1, easiness_factor = $2, interval_days = $3, quality = $5 WHERE id = $4',
      [JSON.stringify(receipt), adaptive.srs?.easinessFactor ?? adaptive.srs?.stability ?? null,
        adaptive.srs?.interval ?? null, answered.rows[0].id, adaptive.quality ?? measuredQuality ?? null]
    );
    await client.query('INSERT INTO user_activity (user_id, action, metadata) VALUES ($1,$2,$3)',
      [userId, 'quiz_answer', JSON.stringify({ questionId: id, topicSlug: question.topic_slug, isCorrect, responseTimeMs: elapsed })]);
    return { receipt };
  });
  if (result.latestProgress) {
    res.set('X-ArborMed-Progress-Superseded', '1');
    return res.json({ ...result.receipt, latestProgress: result.latestProgress });
  }
  res.json(result.receipt);
});

exports.getTopics = require('./topicController').getTopics;

exports.getQuestionTypes = catchAsync(async (req, res, _next) => {
  res.json(questionTypeRegistry.getAllTypes());
});

exports.getQuestionById = catchAsync(async (req, res, next) => {
  const id = positiveId(req.params.id);
  if (id === null) return next(new AppError('Invalid question ID', 400));
  const result = await db.query(`SELECT q.*, t.slug AS topic_slug, t.name_en AS topic_name_en, t.name_hu AS topic_name_hu
    FROM questions q JOIN topics t ON t.id = q.topic_id WHERE q.id = $1`, [id]);
  if (result.rows.length === 0) {
    return next(new AppError('Question not found', 404));
  }
  const question = result.rows[0];
  if (req.path.startsWith('/admin/')) return res.json(question);
  const practice = gradeableQuestion(question);
  if (!practice) return next(new AppError('Question unavailable', 404));
  const bloomScope = await bloomProgression.findScope(req.user.id, question.topic_slug);
  res.json({
    ...questionTypeRegistry.prepareForClient(practice),
    ...(bloomScope ? bloomProgression.progressFields(bloomScope) : {}),
  });
});

exports.translate = translationController.translateText;
