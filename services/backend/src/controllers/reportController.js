const db = require('../config/db');
const { questionScope, questionFilter } = require('../services/adminQuestionAccess');
const AppError = require('../utils/AppError');
const catchAsync = require('../utils/catchAsync');
const { positiveId } = require('../utils/quizIds');

/**
 * @desc Report an issue with a question
 * POST /api/reports
 */
exports.submitReport = catchAsync(async (req, res, next) => {
    const { questionId, reasonCategory, description, language, questionRevision } = req.body ?? {};
    const userId = req.user.id;
    const id = positiveId(questionId);
    const revision = questionRevision == null ? null : positiveId(questionRevision);
    const reason = typeof reasonCategory === 'string' ? reasonCategory.trim() : '';

    if (id === null || !reason || reason.length > 50) {
        return next(new AppError('Question ID and Reason are required.', 400));
    }
    if ((language != null && !['en', 'hu'].includes(language)) ||
        (questionRevision != null && revision === null) || (description != null && typeof description !== 'string')) {
        return next(new AppError('Invalid question report details.', 400));
    }

    const result = await db.query(
        `INSERT INTO question_reports (question_id, user_id, reason_category, description,
            report_language, question_revision, question_snapshot)
         SELECT q.id, $2, $3, $4, $5, $6,
            CASE WHEN q.content_revision = $6 THEN to_jsonb(q) ELSE v.snapshot END
         FROM questions q
         LEFT JOIN question_revisions v ON v.question_id = q.id AND v.revision = $6
         WHERE q.id = $1 AND ($6::int IS NULL OR q.content_revision = $6 OR v.revision IS NOT NULL)
         RETURNING id`,
        [id, userId, reason, description?.trim() ?? null, language ?? null, revision]
    );
    if (!result.rows.length) return next(new AppError('Question or question revision not found.', 404));

    res.status(201).json({
        message: 'Report submitted successfully.',
        reportId: result.rows[0].id
    });
});

/**
 * @desc Get reports for a specific question (Admin)
 * GET /api/reports/question/:id
 */
exports.getReportsByQuestion = catchAsync(async (req, res) => {
    const { id } = req.params;
    const params = [id];
    const allowed = questionFilter(await questionScope(req.user), params);
    const result = await db.query(
        `SELECT r.*, u.email as reporter_email 
         FROM question_reports r
         JOIN users u ON r.user_id = u.id
         JOIN questions q ON q.id = r.question_id
         WHERE r.question_id = $1 AND ${allowed}
         ORDER BY r.created_at DESC`,
        params
    );

    res.json(result.rows);
});

/**
 * @desc Resolve or update report status (Admin)
 * PATCH /api/reports/:id
 */
exports.updateReportStatus = catchAsync(async (req, res, next) => {
    const { id } = req.params;
    const { status, adminNotes } = req.body;

    if (!['pending', 'resolved', 'ignored'].includes(status)) {
        return next(new AppError('Invalid status.', 400));
    }

    const params = [status, adminNotes, id, Object.hasOwn(req.body, 'adminNotes')];
    const allowed = questionFilter(await questionScope(req.user), params);
    const result = await db.query(
        `UPDATE question_reports r
         SET status = $1,
             admin_notes = CASE WHEN $4 THEN $2 ELSE r.admin_notes END,
             updated_at = CURRENT_TIMESTAMP
         FROM questions q
         WHERE r.id = $3 AND q.id = r.question_id AND ${allowed} RETURNING r.*`,
        params
    );

    if (result.rows.length === 0) {
        return next(new AppError('Report not found.', 404));
    }

    res.json(result.rows[0]);
});
