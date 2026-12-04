const db = require('../config/db');
const AppError = require('../utils/AppError');
const catchAsync = require('../utils/catchAsync');
const { withTransaction } = require('../utils/dbHelpers');
const { positiveId } = require('../utils/quizIds');
const { isDeepStrictEqual } = require('node:util');

const fs = require('fs');
const path = require('path');
const LOCAL_CASES_PATH = path.join(__dirname, '../../data/ecg_cases.json');

// --- Diagnoses ---

exports.getDiagnoses = catchAsync(async (req, res, _next) => {
    try {
        const result = await db.query('SELECT * FROM ecg_diagnoses ORDER BY code ASC');
        res.json(result.rows);
    } catch (err) {
        if (process.env.NODE_ENV === 'development' && fs.existsSync(LOCAL_CASES_PATH)) {
            const raw = JSON.parse(fs.readFileSync(LOCAL_CASES_PATH, 'utf8'));
            const list = raw.diagnoses || [];
            return res.json(list.map((d, i) => ({ id: i + 1, ...d })));
        }
        throw err;
    }
});

exports.createDiagnosis = catchAsync(async (req, res, next) => {
    const { code, name_en, name_hu, description_en, description_hu, severity_level } = req.body;

    try {
        const result = await db.query(
            `INSERT INTO ecg_diagnoses (code, name_en, name_hu, description_en, description_hu, severity_level)
             VALUES ($1, $2, $3, $4, $5, $6) RETURNING *`,
            [code, name_en, name_hu, description_en, description_hu, severity_level]
        );
        res.status(201).json(result.rows[0]);
    } catch (err) {
        if (err.code === '23505') {
            return next(new AppError('Diagnosis code already exists', 409));
        }
        throw err;
    }
});

// --- Cases ---

exports.getCases = catchAsync(async (req, res, _next) => {
    const { difficulty } = req.query;
    let query = `
      SELECT c.*, d.code as diagnosis_code, d.name_en as diagnosis_name, d.name_hu AS diagnosis_name_hu
      FROM ecg_cases c
      JOIN ecg_diagnoses d ON c.diagnosis_id = d.id
    `;
    const params = [];

    if (difficulty) {
        query += ` WHERE c.difficulty = $1`;
        params.push(difficulty);
    }

    query += ` ORDER BY c.created_at DESC`;

    let rows;
    try {
        const result = await db.query(query, params);
        rows = result.rows;
    } catch (err) {
        if (process.env.NODE_ENV === 'development' && fs.existsSync(LOCAL_CASES_PATH)) {
            const raw = JSON.parse(fs.readFileSync(LOCAL_CASES_PATH, 'utf8'));
            const list = raw.cases || [];
            const diagnoses = new Map(raw.diagnoses.map((d, i) => [d.code, i + 1]));
            rows = list.map((c, idx) => ({
                ...c,
                id: c.case_number || (idx + 1),
                case_number: c.case_number,
                diagnosis_id: diagnoses.get(c.diagnosis_code),
                diagnosis_code: c.diagnosis_code,
                diagnosis_name: c.diagnosis_name_en,
                diagnosis_name_hu: c.diagnosis_name_hu,
                difficulty: c.difficulty,
                image_url: c.image_url,
                findings_json: c.findings_json,
                created_at: new Date()
            }));
            if (difficulty) {
                rows = rows.filter(r => r.difficulty === difficulty);
            }
        } else {
            throw err;
        }
    }

    res.json(rows.map(row => presentCase(row, req.user.role)));
});

function presentCase(row, role) {
    if (role === 'admin') return row;
    const history = {};
    for (const key of ['history', 'history_en', 'history_hu']) {
        const value = row.findings_json?.[key];
        if (typeof value === 'string' && value.trim()) history[key] = value;
    }
    return {
        id: row.id, image_url: row.image_url, difficulty: row.difficulty,
        findings_json: history,
    };
}

async function queryCase(client, id, lock = false) {
    const result = await client.query(`
            SELECT c.*, d.code AS diagnosis_code, d.name_en AS diagnosis_name, d.name_hu AS diagnosis_name_hu, d.description_en, d.description_hu
            FROM ecg_cases c JOIN ecg_diagnoses d ON c.diagnosis_id = d.id
            WHERE c.id = $1 ${lock ? 'FOR SHARE OF c' : ''}
        `, [id]);
    return result.rows[0];
}

async function findCase(id) {
    try {
        return { row: await queryCase(db, id) };
    } catch (err) {
        if (process.env.NODE_ENV !== 'development' || !fs.existsSync(LOCAL_CASES_PATH)) throw err;
        const raw = JSON.parse(await fs.promises.readFile(LOCAL_CASES_PATH, 'utf8'));
        const row = raw.cases?.find((item, i) => (item.case_number || i + 1) === Number(id));
        if (!row) return {};
        const diagnosis = raw.diagnoses.findIndex(item => item.code === row.diagnosis_code);
        return { row: { ...row, id: Number(id), diagnosis_id: diagnosis + 1 }, localFixture: true };
    }
}

exports.getCaseById = catchAsync(async (req, res, next) => {
    const { row } = await findCase(req.params.id);
    if (!row) return next(new AppError('Case not found', 404));
    res.json(presentCase(row, req.user.role));
});

// Text edits do not invalidate a diagnosis, but a change to the grading key does.
const recordedSecondary = `COALESCE(NULLIF(a.receipt #> '{case,secondary_diagnoses_ids}', 'null'::jsonb), '[]'::jsonb)`;
const currentDiagnosisKey = `
  a.receipt #> '{case,diagnosis_id}' = to_jsonb(c.diagnosis_id)
  AND ${recordedSecondary} @> to_jsonb(COALESCE(c.secondary_diagnoses_ids, '{}'))
  AND ${recordedSecondary} <@ to_jsonb(COALESCE(c.secondary_diagnoses_ids, '{}'))
`;

async function practiceContinuation(client, userId) {
    const { rows: [choice] } = await client.query(`
      WITH latest AS (
        SELECT DISTINCT ON (a.case_id) a.id, a.case_id,
          CASE WHEN ${currentDiagnosisKey} THEN a.diagnosis_correct END AS diagnosis_correct
        FROM ecg_practice_attempts a JOIN ecg_cases c ON c.id = a.case_id
        WHERE a.user_id = $1
        ORDER BY a.case_id, a.id DESC
      )
      SELECT c.id AS "caseId", (p.diagnosis_correct IS FALSE) AS review
      FROM ecg_cases c LEFT JOIN latest p ON p.case_id = c.id
      WHERE EXISTS (SELECT 1 FROM latest)
      ORDER BY (p.diagnosis_correct IS TRUE),
        CASE WHEN p.diagnosis_correct IS DISTINCT FROM TRUE THEN
          CASE c.difficulty WHEN 'beginner' THEN 0 WHEN 'intermediate' THEN 1 WHEN 'advanced' THEN 2 ELSE 3 END
        END,
        CASE WHEN p.diagnosis_correct IS FALSE THEN 0 WHEN p.id IS NOT NULL THEN 1 ELSE 2 END,
        CASE WHEN p.diagnosis_correct IS FALSE THEN p.id END DESC,
        CASE WHEN p.diagnosis_correct IS TRUE THEN p.id END ASC,
        c.id
      LIMIT 1
    `, [userId]);
    return choice ?? null;
}

exports.getContinuation = catchAsync(async (req, res) => {
    res.set('Cache-Control', 'private, no-store');
    res.json(await practiceContinuation(db, req.user.id));
});

function gradeDiagnosis(row, diagnosisId, secondaryDiagnosisIds) {
    const expected = new Set(row.secondary_diagnoses_ids || []);
    const selected = new Set(secondaryDiagnosisIds);
    const secondaryCorrect = expected.size === selected.size && [...expected].every(id => selected.has(id));
    return { case: row, primaryCorrect: diagnosisId === row.diagnosis_id, secondaryCorrect };
}

const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

// In self-directed practice, release the detailed rubric after a diagnosis has been submitted.
exports.submitInterpretation = catchAsync(async (req, res) => {
    const { diagnosisId, secondaryDiagnosisIds = [], submissionId } = req.body ?? {};
    if (!Number.isInteger(diagnosisId) || positiveId(diagnosisId) === null || !Array.isArray(secondaryDiagnosisIds) ||
        !secondaryDiagnosisIds.every(id => Number.isInteger(id) && positiveId(id) !== null)) {
        throw new AppError('Select a valid diagnosis', 400);
    }
    if (submissionId !== undefined && (typeof submissionId !== 'string' || !uuid.test(submissionId))) {
        throw new AppError('A valid submission ID is required', 400);
    }
    const caseId = positiveId(req.params.id);
    if (caseId === null) throw new AppError('Invalid ECG case ID', 400);
    // Older clients and development fixtures still receive the same grading response.
    if (submissionId === undefined || process.env.NODE_ENV === 'development') {
        const { row, localFixture } = await findCase(caseId);
        if (!row) throw new AppError('Case not found', 404);
        if (submissionId === undefined || localFixture) {
            return res.json(gradeDiagnosis(row, diagnosisId, secondaryDiagnosisIds));
        }
    }

    const userId = req.user.id;
    const input = { diagnosisId, secondaryDiagnosisIds: [...new Set(secondaryDiagnosisIds)].sort((a, b) => a - b) };
    const result = await withTransaction(async client => {
        await client.query('SELECT id FROM users WHERE id = $1 FOR UPDATE', [userId]);
        const { rows: [saved] } = await client.query(`
          SELECT case_id, input, receipt FROM ecg_practice_attempts WHERE user_id = $1 AND submission_id = $2
        `, [userId, submissionId]);
        let receipt;
        if (saved) {
            if (saved.case_id !== caseId || !isDeepStrictEqual(saved.input, input)) {
                throw new AppError('Submission ID already used for a different interpretation', 409);
            }
            receipt = saved.receipt;
        } else {
            const row = await queryCase(client, caseId, true);
            if (!row) throw new AppError('Case not found', 404);
            const grade = gradeDiagnosis(row, diagnosisId, secondaryDiagnosisIds);
            const { rows: [previous] } = await client.query(`
              SELECT CASE WHEN ${currentDiagnosisKey} THEN a.diagnosis_correct END AS diagnosis_correct
              FROM ecg_practice_attempts a JOIN ecg_cases c ON c.id = a.case_id
              WHERE a.user_id = $1 AND a.case_id = $2 ORDER BY a.id DESC LIMIT 1
            `, [userId, caseId]);
            const correct = grade.primaryCorrect && grade.secondaryCorrect;
            receipt = { ...grade, diagnosisImproved: correct && previous?.diagnosis_correct === false };
            await client.query(`
              INSERT INTO ecg_practice_attempts (user_id, case_id, submission_id, input, receipt, diagnosis_correct)
              VALUES ($1, $2, $3, $4, $5, $6)
            `, [userId, caseId, submissionId, input, receipt, correct]);
        }
        return { ...receipt, continuation: await practiceContinuation(client, userId) };
    });
    res.json(result);
});

async function validateCase(body) {
    const {diagnosis_id, image_url, findings_json, secondary_diagnoses_ids: secondary} = body;
    const validId = id => Number.isInteger(id) && id > 0 && id <= 2147483647;
    if (!validId(diagnosis_id) || typeof image_url !== 'string' || !image_url.trim() ||
        !findings_json || typeof findings_json !== 'object' || Array.isArray(findings_json)) {
        throw new AppError('A primary diagnosis, an image and case findings are required.', 400);
    }
    if (secondary !== undefined && (!Array.isArray(secondary) || !secondary.every(validId) ||
        secondary.includes(diagnosis_id) || new Set(secondary).size !== secondary.length)) {
        throw new AppError('Select distinct secondary diagnoses different from the primary diagnosis.', 400);
    }
    if (secondary?.length) {
        const found = await db.query('SELECT id FROM ecg_diagnoses WHERE id = ANY($1::int[])', [secondary]);
        if (found.rows.length !== secondary.length) throw new AppError('Unknown secondary diagnosis.', 400);
    }
}

async function writeCase(sql, params) {
    try {
        return await db.query(sql, params);
    } catch (error) {
        if (error.code === '23503') throw new AppError('Unknown primary diagnosis.', 400);
        throw error;
    }
}

exports.createCase = catchAsync(async (req, res, _next) => {
    const { diagnosis_id, image_url, difficulty, findings_json, secondary_diagnoses_ids } = req.body;
    await validateCase(req.body);
    const result = await writeCase(
        `INSERT INTO ecg_cases (diagnosis_id, image_url, difficulty, findings_json, secondary_diagnoses_ids)
         VALUES ($1, $2, $3, $4, $5) RETURNING *`,
        [diagnosis_id, image_url, difficulty, findings_json, secondary_diagnoses_ids || []]
    );
    res.status(201).json(result.rows[0]);
});

exports.updateCase = catchAsync(async (req, res, next) => {
    const { id } = req.params;
    const { diagnosis_id, image_url, difficulty, findings_json, secondary_diagnoses_ids } = req.body;

    await validateCase(req.body);
    const result = await writeCase(
        `UPDATE ecg_cases 
         SET diagnosis_id = $1, image_url = $2, difficulty = $3, findings_json = $4,
             secondary_diagnoses_ids = COALESCE($5::int[], array_remove(secondary_diagnoses_ids, $1))
         WHERE id = $6 RETURNING *`,
        [diagnosis_id, image_url, difficulty, findings_json, secondary_diagnoses_ids, id]
    );

    if (result.rows.length === 0) {
        return next(new AppError('Case not found', 404));
    }
    res.json(result.rows[0]);
});

exports.deleteCase = catchAsync(async (req, res, next) => {
    const { id } = req.params;
    const result = await db.query('DELETE FROM ecg_cases WHERE id = $1 RETURNING id', [id]);
    if (result.rows.length === 0) {
        return next(new AppError('Case not found', 404));
    }
    res.json({ message: 'Deleted successfully' });
});
