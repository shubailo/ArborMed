const { createHmac, timingSafeEqual } = require('node:crypto');
const db = require('../config/db');
const gradeableQuestion = require('./questionTypes/gradeableQuestion');
const { optionSource } = require('./questionTypes/choiceOptions');

const threshold = 20;
const maxLevel = 4;
const nonempty = value => typeof value === 'string' && value.trim().length > 0;

// Assessment uses forms whose text and choices are available in both
// languages. The normal question renderer may otherwise fall back to English.
function bilingualQuestion(row) {
    const question = gradeableQuestion(row);
    if (!question || !nonempty(question.question_text_en) || !nonempty(question.question_text_hu)) return null;
    if (question.question_type === 'true_false') return question;
    if (!['single_choice', 'multiple_choice'].includes(question.question_type)) return null;
    const source = optionSource(question);
    const hasLabels = lang => {
        const options = Array.isArray(source) ? source : source?.[lang];
        return Array.isArray(options) && options.length >= 2 && options.every(option => Array.isArray(source)
            ? nonempty(option?.[lang]) : nonempty(option?.[lang] ?? option?.label ?? option?.text ?? option));
    };
    if (!hasLabels('en') || !hasLabels('hu')) return null;
    if (!Array.isArray(source) && source.en.length !== source.hu.length) return null;
    return question;
}

// The old pilot roots remain separate so enrolled students keep their progress.
const pilotRoot = alias => `(${alias}.nexus_metadata ->> 'bloom_progression') IS NOT DISTINCT FROM 'true'`;
const assessmentCandidate = `q.active AND q.bloom_level BETWEEN 1 AND ${maxLevel}
    AND q.question_type IN ('single_choice', 'multiple_choice', 'true_false')
    AND NULLIF(BTRIM(q.question_text_en), '') IS NOT NULL
    AND NULLIF(BTRIM(q.question_text_hu), '') IS NOT NULL`;
const quizTopic = alias => `${alias}.slug <> 'ecg'`;

async function listScopes() {
    const { rows } = await db.query(`
        WITH RECURSIVE scopes AS (
            SELECT t.id, t.slug AS root_slug FROM topics t WHERE t.parent_id IS NULL AND ${quizTopic('t')}
            UNION ALL
            SELECT t.id, CASE WHEN ${pilotRoot('t')} THEN t.slug ELSE s.root_slug END
            FROM scopes s JOIN topics t ON t.parent_id = s.id WHERE ${quizTopic('t')}
        )
        SELECT DISTINCT s.root_slug AS slug FROM scopes s
        JOIN questions q ON q.topic_id = s.id WHERE ${assessmentCandidate}
        ORDER BY slug
    `);
    return rows.map(row => row.slug);
}

async function findScope(userId, requestedSlug, client = db) {
    const { rows: [scope] } = await client.query(`
        WITH RECURSIVE ancestors AS (
            SELECT t.*, 0 AS depth, ARRAY[t.id] AS path FROM topics t WHERE t.slug = $2
            UNION ALL
            SELECT t.*, a.depth + 1, a.path || t.id
            FROM ancestors a JOIN topics t ON t.id = a.parent_id WHERE NOT t.id = ANY(a.path)
        ), root AS (
            SELECT a.* FROM ancestors a
            WHERE NOT EXISTS (SELECT 1 FROM ancestors e WHERE NOT (${quizTopic('e')}))
            ORDER BY ${pilotRoot('a')} DESC,
              CASE WHEN ${pilotRoot('a')} THEN a.depth ELSE -a.depth END
            LIMIT 1
        ), scope_topics AS (
            SELECT r.id FROM root r
            UNION
            SELECT t.id FROM scope_topics s JOIN topics t ON t.parent_id = s.id
            WHERE ${quizTopic('t')} AND NOT (${pilotRoot('t')})
        ), requested_topics AS (
            SELECT id FROM ancestors WHERE depth = 0
            UNION
            SELECT t.id FROM requested_topics r JOIN topics t ON t.parent_id = r.id
            JOIN scope_topics s ON s.id = t.id
        )
        SELECT root.id AS root_id, root.slug AS root_slug, root.name_en AS root_name_en,
               root.name_hu AS root_name_hu, requested.id AS requested_id, p.*,
               latest.id::text AS progress_response_id,
               ARRAY(SELECT id FROM scope_topics) AS topic_ids,
               ARRAY(SELECT id FROM requested_topics) AS requested_topic_ids
        FROM root JOIN ancestors requested ON requested.depth = 0
        LEFT JOIN user_topic_progress p ON p.user_id = $1 AND p.topic_slug = root.slug
        LEFT JOIN LATERAL (
            SELECT r.id FROM responses r
            WHERE r.user_id = $1 AND r.submission_result ->> 'topicSlug' = root.slug
            ORDER BY r.id DESC LIMIT 1
        ) latest ON true
        WHERE p.bloom_visit IS NOT NULL OR EXISTS (
            SELECT 1 FROM questions q JOIN scope_topics s ON s.id = q.topic_id WHERE ${assessmentCandidate}
        )`, [userId, requestedSlug]);
    return scope ?? null;
}

function snapshot(progress) {
    const currentLevel = Math.min(maxLevel, Math.max(1, progress.current_bloom_level ?? 1));
    const initialized = progress.bloom_visit != null;
    return {
        currentLevel,
        highestLevel: Math.max(currentLevel, progress.unlocked_bloom_level ?? 1),
        points: initialized ? (progress.level_correct_count ?? 0) : 0,
        wrongStreak: initialized ? (progress.consecutive_wrong ?? 0) : 0,
        transition: progress.bloom_transition ?? null,
        focusSlug: progress.bloom_focus_slug ?? null,
    };
}

async function levelQuestions(client, scope, level, userId = null, visit = null, topicIds = scope.topic_ids) {
    const { rows } = await client.query(`
        SELECT q.*, t.slug AS topic_slug, t.name_en AS topic_name_en, t.name_hu AS topic_name_hu,
               (r.id IS NOT NULL) AS bloom_spent
        FROM questions q JOIN topics t ON t.id = q.topic_id
        LEFT JOIN responses r ON r.user_id = $3 AND r.bloom_topic_slug = $4
                             AND r.bloom_visit = $5 AND r.question_id = q.id
        WHERE t.id = ANY($1::int[]) AND q.active AND q.bloom_level = $2
        ORDER BY q.id`, [topicIds, level, userId, scope.root_slug, visit]);
    return rows.map(bilingualQuestion).filter(Boolean);
}

function assessmentToken(userId, scope, question) {
    const data = [String(userId), scope.root_slug, scope.bloom_visit ?? 0, question.id, question.bloom_level];
    return createHmac('sha256', process.env.JWT_SECRET).update('quiz-bloom-v1\0').update(JSON.stringify(data)).digest('hex');
}

function progressFields(scope) {
    const progress = snapshot(scope);
    return {
        progressTopicSlug: scope.root_slug,
        progressResponseId: scope.progress_response_id ?? '0',
        currentBloom: progress.currentLevel,
        streakProgress: Math.min(1, progress.points / threshold),
    };
}

async function selectQuestion(userId, scope, excludedIds) {
    const { currentLevel } = snapshot(scope);
    const options = await levelQuestions(db, scope, currentLevel, userId, scope.bloom_visit ?? 0, scope.requested_topic_ids);
    const allowed = options.filter(question => !excludedIds.includes(question.id));
    const fresh = allowed.filter(question => !question.bloom_spent);
    const choices = fresh.length ? fresh : allowed;
    const question = choices[Math.floor(Math.random() * choices.length)];
    if (!question) {
        const { rows } = await db.query(`
            SELECT q.*, t.slug AS topic_slug, t.name_en AS topic_name_en, t.name_hu AS topic_name_hu FROM questions q
            JOIN topics t ON t.id = q.topic_id
            WHERE q.active AND q.topic_id = ANY($1::int[]) AND q.id <> ALL($2::int[])
            ORDER BY abs(COALESCE(q.bloom_level, 1) - $3), q.bloom_level, q.id
        `, [scope.requested_topic_ids, excludedIds, currentLevel]);
        const practice = rows.find(row => gradeableQuestion(row));
        return practice ? { ...practice, ...progressFields(scope), is_review: true, selectionReason: 'BLOOM_REVIEW' } : null;
    }
    const assessment = !question.bloom_spent;
    return {
        ...question,
        ...progressFields(scope),
        selectionReason: assessment ? `BLOOM_CLIMBER_LEVEL_${currentLevel}` : 'BLOOM_REVIEW',
        is_review: !assessment,
        ...(assessment ? { bloomAssessmentToken: assessmentToken(userId, scope, question) } : {}),
    };
}

async function claimEvidence(client, userId, scope, question, token, responseId) {
    if (typeof token !== 'string' || !/^[0-9a-f]{64}$/.test(token) ||
        question.bloom_level !== snapshot(scope).currentLevel || !bilingualQuestion(question)) return false;
    const expected = assessmentToken(userId, scope, question);
    if (!timingSafeEqual(Buffer.from(token, 'hex'), Buffer.from(expected, 'hex'))) return false;
    const visit = scope.bloom_visit ?? 0;
    const { rowCount } = await client.query(`
        UPDATE responses SET bloom_topic_slug = $2, bloom_visit = $3, selection_reason = 'BLOOM_ASSESSMENT'
        WHERE id = $1 AND NOT EXISTS (
            SELECT 1 FROM responses WHERE user_id = $4 AND bloom_topic_slug = $2
              AND bloom_visit = $3 AND question_id = $5
        )`, [responseId, scope.root_slug, visit, userId, question.id]);
    return rowCount === 1;
}

function gradeProgress(state, correct, hasHigherMaterial) {
    const points = correct ? state.points + 1 : Math.max(0, state.points - 2);
    const wrongStreak = correct ? 0 : state.wrongStreak + 1;
    const cappedLevel = state.currentLevel;
    const change = points >= threshold && correct && cappedLevel < maxLevel && hasHigherMaterial ? 1
        : wrongStreak >= 3 && cappedLevel > 1 ? -1 : 0;
    return {
        currentLevel: cappedLevel + change,
        highestLevel: Math.max(state.highestLevel, cappedLevel + change),
        points: change ? 0 : points,
        wrongStreak: change ? 0 : wrongStreak,
        event: change === 1 ? 'PROMOTION' : change === -1 ? 'DEMOTION' : null,
    };
}

async function demotionFocus(client, userId, scope) {
    const { rows: [focus] } = await client.query(`
        WITH misses AS (
            SELECT t.slug, r.id FROM responses r JOIN questions q ON q.id = r.question_id
            JOIN topics t ON t.id = q.topic_id
            WHERE r.user_id = $1 AND r.bloom_topic_slug = $2 AND r.bloom_visit = $3 AND r.is_correct = false
            ORDER BY r.id DESC LIMIT 3
        )
        SELECT slug FROM misses GROUP BY slug ORDER BY count(*) DESC, max(id) DESC LIMIT 1`,
    [userId, scope.root_slug, scope.bloom_visit ?? 0]);
    return focus?.slug ?? null;
}

async function applyAnswer(client, userId, scope, question, token, responseId, correct) {
    const state = snapshot(scope);
    const eligible = await claimEvidence(client, userId, scope, question, token, responseId);
    const checkPromotion = state.currentLevel < maxLevel &&
        (eligible ? correct && state.points + 1 >= threshold : state.points >= threshold);
    const higherMaterial = checkPromotion && (await levelQuestions(client, scope, state.currentLevel + 1)).length > 0;
    // A previous assessment may already have earned the threshold while the
    // next bank was empty. A later receipt can confirm that earned promotion.
    const updated = eligible || higherMaterial ? gradeProgress(state, eligible ? correct : true, higherMaterial)
        : { ...state, event: null };
    let focus = state.focusSlug;
    const practiceAtFloor = eligible && !correct && updated.currentLevel === 1 && updated.wrongStreak >= 3;
    if (updated.event === 'DEMOTION' || practiceAtFloor) focus = await demotionFocus(client, userId, scope);
    if (updated.event === 'PROMOTION') focus = null;
    return {
        ...updated,
        eligible,
        focusSlug: focus,
        visit: (scope.bloom_visit ?? 0) + (updated.event ? 1 : 0),
        transition: updated.event ?? state.transition,
        streak: eligible ? (correct ? (scope.current_streak ?? 0) + 1 : 0) : (scope.current_streak ?? 0),
    };
}

async function recommendation(userId, scope, client = db) {
    const progress = snapshot(scope);
    const current = await levelQuestions(client, scope, progress.currentLevel, userId, scope.bloom_visit ?? 0);
    const exhausted = !current.some(question => !question.bloom_spent);
    const reachedThreshold = progress.currentLevel < maxLevel && progress.points >= threshold;
    const pendingPromotion = reachedThreshold && (await levelQuestions(client, scope, progress.currentLevel + 1)).length > 0;
    const waitingForHigher = reachedThreshold && !pendingPromotion;
    let review = progress.focusSlug ? current.filter(question => question.topic_slug === progress.focusSlug) : [];
    if (progress.focusSlug && !review.length) {
        for (let level = progress.currentLevel - 1; level >= 1 && !review.length; level--) {
            review = (await levelQuestions(client, scope, level)).filter(question => question.topic_slug === progress.focusSlug);
        }
    }
    const focused = review.length > 0;
    if (!review.length && (exhausted || reachedThreshold || progress.focusSlug)) {
        review = current;
        for (let level = progress.currentLevel - 1; level >= 1 && !review.length; level--) {
            review = await levelQuestions(client, scope, level);
        }
    }
    const { rows: [focus] } = progress.focusSlug ? await client.query(
        'SELECT name_en, name_hu FROM topics WHERE slug = $1', [progress.focusSlug]) : { rows: [] };
    return {
        ...progress,
        exhausted,
        waitingForHigher,
        pendingPromotion,
        targetedReview: focused,
        rootNameEn: scope.root_name_en,
        rootNameHu: scope.root_name_hu,
        nameEn: focus?.name_en ?? scope.root_name_en,
        nameHu: focus?.name_hu ?? scope.root_name_hu,
        reviewQuestionIds: review.slice(0, 5).map(question => question.id),
    };
}

module.exports = {
    applyAnswer, bilingualQuestion, findScope, gradeProgress, listScopes, maxLevel, progressFields,
    recommendation, selectQuestion, snapshot, threshold,
};
