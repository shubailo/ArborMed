const express = require('express');
const router = express.Router();
const multer = require('multer');
const quizController = require('../controllers/quizController');
const adminQuestionController = require('../controllers/adminQuestionController');
const topicController = require('../controllers/topicController');
const quoteController = require('../controllers/quoteController');
const { protect } = require('../middleware/authMiddleware');
const { admin } = require('../middleware/adminMiddleware');

const importFile = multer({
    storage: multer.memoryStorage(),
    limits: { fileSize: 5 * 1024 * 1024, files: 1, fields: 0, parts: 2 },
}).single('file');

function readImportFile(req, res, next) {
    importFile(req, res, err => {
        if (!(err instanceof multer.MulterError)) return next(err);
        if (err.code === 'LIMIT_FILE_SIZE') return res.status(413).json({ message: 'Import files must be at most 5 MiB.' });
        return res.status(400).json({ message: 'Select one import file.' });
    });
}

// --- AUTHENTICATED PRACTICE ROUTES ---
router.post('/start', protect, quizController.startSession);
router.get('/next', protect, quizController.getNextQuestion);
router.get('/continuation/:slug', protect, quizController.getContinuation);
router.get('/learning-paths', protect, quizController.getLearningPaths);
router.get('/topics', protect, topicController.getTopics);
router.get('/question-types', protect, quizController.getQuestionTypes);
router.post('/answer', protect, quizController.submitAnswer);
router.get('/quote', protect, quoteController.getCurrentQuote);
router.get('/questions/:id', protect, quizController.getQuestionById);
router.post('/translate', protect, quizController.translate);

// --- ADMIN QUESTION ROUTES ---
router.get('/admin/questions', protect, admin, adminQuestionController.adminGetQuestions);
router.post('/admin/questions', protect, admin, adminQuestionController.adminCreateQuestion);
router.post('/admin/questions/bulk', protect, admin, adminQuestionController.adminBulkAction);
router.get('/admin/questions/template', protect, admin, adminQuestionController.adminDownloadTemplate);
router.get('/admin/questions/coverage', protect, admin, adminQuestionController.adminQuestionCoverage);
router.post('/admin/questions/batch', protect, admin, readImportFile, adminQuestionController.adminBatchUpload);
router.get('/admin/analytics/wall-of-pain', protect, admin, adminQuestionController.getWallOfPain);
router.put('/admin/questions/:id', protect, admin, adminQuestionController.adminUpdateQuestion);
router.delete('/admin/questions/:id', protect, admin, adminQuestionController.adminDeleteQuestion);
router.get('/admin/questions/:id', protect, admin, adminQuestionController.adminGetQuestion);
router.get('/admin/questions/:id/analytics', protect, admin, adminQuestionController.getQuestionAnalytics);

// --- TOPIC ROUTES ---
router.post('/admin/topics', protect, admin, topicController.createTopic);
router.put('/admin/topics/:id', protect, admin, topicController.updateTopic);
router.delete('/admin/topics/:id', protect, admin, topicController.deleteTopic);

// --- QUOTE ADMIN ROUTES ---
router.get('/admin/quotes', protect, admin, quoteController.getAllQuotes);
router.post('/admin/quotes', protect, admin, quoteController.createQuote);
router.put('/admin/quotes/:id', protect, admin, quoteController.updateQuote);
router.delete('/admin/quotes/:id', protect, admin, quoteController.deleteQuote);

module.exports = router;
