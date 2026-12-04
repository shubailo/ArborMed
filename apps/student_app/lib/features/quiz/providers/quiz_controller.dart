import 'dart:async';
import 'package:drift/drift.dart' show BooleanExpressionOperators;
import 'package:uuid/uuid.dart';
import 'submission_queue.dart';
import '../../../core/api_exceptions.dart';
import '../../../database/connection/browser_storage.dart';
import 'package:flutter/material.dart';
import 'package:arbor_med/services/api_service.dart';
import 'package:arbor_med/features/quiz/providers/question_cache_service.dart';
import 'package:arbor_med/core/api_endpoints.dart';
import '../../../database/database.dart';
import '../../../features/quiz/widgets/questions/question_renderer_registry.dart';
import 'package:arbor_med/features/quiz/models/quiz_ui_state.dart';
import '../models/quiz_learning_path.dart';

class QuizController extends ChangeNotifier {
  final ApiService _apiService;
  late final QuestionSession? _selection;
  bool _loadingQuestion = false;
  final AppDatabase _db;
  final SubmissionQueue _queue;
  late final StreamSubscription<Map<String, dynamic>> _receiptSubscription;
  String? _visibleSubmission;
  final _unobservedReceipts = <String>{};
  final _practiceAttempts = <String, QuizPracticeAttempt>{};
  Iterable<QuizPracticeAttempt> get practiceAttempts => _practiceAttempts.values;
  bool get tracksLearningPath => systemSlug != 'review' && systemSlug != 'ecg';
  bool get isTargetedReview => _isReviewMode;

  Future<void> reportQuestion(Map<String, dynamic> question, String language,
      String reason, String description) async {
    if (_disposed || _apiService.userId != _userId) {
      throw StateError('The study account changed');
    }
    await _apiService.post(ApiEndpoints.reportsBase, {
      'questionId': question['id'],
      if (question['content_revision'] case final int revision)
        'questionRevision': revision,
      'language': language,
      'reasonCategory': reason,
      'description': description,
    });
  }
  bool get usesConfirmedBloom => _bloomResponseId != null;
  BigInt? _bloomResponseId;
  int _progressRevision = 0;
  double _progressBeforeAnswer = 0;
  String? _progressTopic;
  bool _disposed = false;
  final String systemSlug;
  final String systemName;
  final int _userId; 

  // Session State
  String _sessionId;
  final Stopwatch _stopwatch = Stopwatch();
  QuizState _state = const QuizState();
  QuizState get state => _state;

  // Effects Stream
  final _effectController = StreamController<QuizEffect>.broadcast();
  Stream<QuizEffect> get effects => _effectController.stream;

  final List<int>? _mistakeIds;
  final bool _isReviewMode;
  final String? languageCode;

  Future<QuizContinuation?> readPracticeRecommendation() async {
    if (_disposed || _apiService.userId != _userId) return null;
    try {
      final data = await _apiService
          .get(ApiEndpoints.quizContinuation(
              usesConfirmedBloom ? (_progressTopic ?? systemSlug) : systemSlug))
          .timeout(const Duration(seconds: 4));
      if (_disposed || _apiService.userId != _userId) return null;
      if (data == null) return null;
      return QuizContinuation.fromJson(data as Map<String, dynamic>);
    } catch (error) {
      debugPrint('Quiz continuation unavailable: ${error.runtimeType}');
      return null;
    }
  }

  QuizController({
    required ApiService apiService,
    required QuestionCacheService cacheService,
    required AppDatabase db,
    required SubmissionQueue queue,
    required this.systemSlug,
    required this.systemName,
    required int userId,
    Map<String, dynamic>? initialQuestion,
    String? initialSessionId,
    List<int>? questionIds,
    this.languageCode = 'hu',
  })  : _apiService = apiService,
        _db = db,
        _queue = queue,
        _userId = userId,
        _sessionId = initialSessionId ?? 'local_${const Uuid().v4()}',
        _mistakeIds = questionIds != null ? List.from(questionIds) : null,
        _isReviewMode = questionIds != null && questionIds.isNotEmpty {
    final first = initialQuestion == null ? null : normalizePracticeQuestion(initialQuestion);
    _selection = _isReviewMode ? null : cacheService.open(systemSlug, shown: first?['id'] as int?);
    _receiptSubscription = _queue.receipts.listen(_applyReceipt);
    if (first != null) {
      _progressTopic = _topicForProgress(first);
      _bloomResponseId = _questionProgressId(first);
      _stopwatch.start();
      _selection?.prefetch();
      _state = _state.copyWith(
        isLoading: false,
        currentQuestion: first,
        currentBloomLevel: (first['currentBloom'] as num?)?.toInt() ?? 1,
        levelDirection: 'NONE',
        levelProgress: (first['streakProgress'] as num?)?.toDouble() ?? 0.0,
      );
    } else {
      _initSession();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _selection?.close();
    _receiptSubscription.cancel();
    _effectController.close();
    super.dispose();
  }

  void _initSession() async {
    if (!_isReviewMode) {
      await _loadLocalProgress();
    }
    if (!_disposed && _apiService.userId == _userId) await _startSession();
  }

  Future<void> _loadLocalProgress({String? topic, String? afterResponseId}) async {
    final targetTopic = topic ?? systemSlug;
    final revision = _progressRevision;
    final question = _state.currentQuestion;
    try {
      final existing = await _db.withSubmissionAccess(() async {
        if (afterResponseId != null || _bloomResponseId != null) {
          // A superseded acknowledgement can create a row for counts alone.
          final version = await _db.readTopicProgressVersion(_userId, targetTopic);
          final stored = BigInt.tryParse(version ?? '');
          if (stored == null ||
              (afterResponseId != null && stored <= BigInt.parse(afterResponseId)) ||
              (_bloomResponseId != null && stored < _bloomResponseId!)) {
            return null;
          }
        }
        return (_db.select(_db.topicProgress)
              ..where((t) => t.userId.equals(_userId) & t.topicSlug.equals(targetTopic)))
            .getSingleOrNull();
      });

      if (!_disposed && _apiService.userId == _userId && existing != null &&
          _visibleSubmission == null && _progressRevision == revision &&
          identical(_state.currentQuestion, question) &&
          (_progressTopic ?? systemSlug) == targetTopic) {
        final progress = (existing.levelCorrectCount / 20.0).clamp(0.0, 1.0);
        _state = _state.copyWith(levelProgress: progress, currentBloomLevel: existing.currentBloomLevel);
        notifyListeners();
      }
    } catch (e) {
      debugPrint("❌ Persistence Load Error: $e");
    }
  }

  Future<void> _startSession() async {
    try {
      // Load first question immediately so user doesn't wait on backend spin-up
      loadNextQuestion();

      // Negotiate session with server asynchronously
      _apiService.post(ApiEndpoints.quizStart, {}).then((session) {
        if (!_disposed && _apiService.userId == _userId && session != null && session['id'] != null) {
          _sessionId = session['id'].toString();
          debugPrint("✅ Session established with server: $_sessionId");
        }
      }).catchError((e) {
        debugPrint('Quiz session handshake deferred: ${e.runtimeType}');
      });
    } catch (e) {
      debugPrint("Error starting session: $e");
    }
  }

  Future<void> loadNextQuestion() async {
    if (_disposed || _loadingQuestion || (_state.isSubmitting && !_state.isAnswerChecked)) return;
    _loadingQuestion = true;
    final previousProgress = _visibleSubmission == null ? _state.levelProgress : _progressBeforeAnswer;
    _visibleSubmission = null;
    final nextIndex = _state.currentQuestion != null
        ? _state.questionIndex + 1
        : _state.questionIndex;

    _state = _state.copyWith(
      isLoading: true,
      currentQuestion: null,
      userAnswer: null,
      correctAnswer: null,
      explanation: '',
      submissionRejected: false,
      levelProgress: previousProgress,
      levelDirection: 'NONE',
      isAnswerChecked: false, // RESET CHECK
      isCorrect: false,
      isSubmitting: false,
      isAwaitingReceipt: false,
      error: null,
      newLevel: null, // Clear level up state
      questionIndex: nextIndex,
      isReviewComplete: false,
    );
    notifyListeners();

    try {
      if (_isReviewMode) {
        if (_mistakeIds?.isEmpty ?? true) {
          // Review Complete
          _state = _state.copyWith(
            isLoading: false,
            currentQuestion: null,
            isReviewComplete: true,
          );
          notifyListeners();
          return;
        }

        Map<String, dynamic>? q;
        final mistakeList = _mistakeIds;
        if (mistakeList != null) {
          while (mistakeList.isNotEmpty) {
            final nextId = mistakeList.first;
            try {
              if (_apiService.userId != _userId) throw StateError('The study account changed');
              final result = await _apiService.get('/quiz/questions/$nextId');
              if (_disposed) return;
              if (_apiService.userId != _userId) throw StateError('The study account changed');
              q = normalizePracticeQuestion(result, expectedId: nextId);
              mistakeList.removeAt(0);
              break;
            } on ApiException catch (e) {
              if (e.statusCode != 404 && e.statusCode != 422) rethrow;
              mistakeList.removeAt(0);
            }
          }
        }

        if (_disposed) return;
        if (q != null) {
          _setQuestion(q);
        } else {
          _state = _state.copyWith(
            isLoading: false,
            currentQuestion: null,
            isReviewComplete: true,
          );
          notifyListeners();
        }
        return;
      }

      final question = await _selection!.next();
      if (_disposed) return;
      if (question != null) {
        _setQuestion(question);
      } else {
        _state = _state.copyWith(isLoading: false);
        notifyListeners();
      }
    } catch (e) {
      if (_disposed) return;
      _state = _state.copyWith(isLoading: false, error: e.toString());
      notifyListeners();
    } finally {
      _loadingQuestion = false;
    }
  }

  void _setQuestion(Map<String, dynamic> q) {
    final topic = _topicForProgress(q);
    final cachedTopic = _progressTopic ?? systemSlug;
    final responseId = _questionProgressId(q);
    final stale = cachedTopic == topic && _bloomResponseId != null &&
        responseId != null && responseId < _bloomResponseId!;
    if (!stale) _bloomResponseId = responseId;
    final reported = stale ? null : (q['streakProgress'] as num?)?.toDouble().clamp(0.0, 1.0);
    final reportedBloom = stale ? null : (q['currentBloom'] as num?)?.toInt();
    final fallbackProgress = cachedTopic == topic ? _state.levelProgress : 0.0;
    final fallbackBloom = cachedTopic == topic ? _state.currentBloomLevel : 1;
    _progressTopic = topic;
    _state = _state.copyWith(
      currentQuestion: q,
      currentBloomLevel: reportedBloom ?? fallbackBloom,
      levelDirection: 'NONE',
      isLoading: false,
      userAnswer: null,
      levelProgress: reported ?? fallbackProgress,
    );
    _stopwatch.reset();
    _stopwatch.start();
    notifyListeners();
  }

  String _topicForProgress(Map<String, dynamic> question) =>
      (question['progressTopicSlug'] ?? question['topic_slug'])?.toString() ?? systemSlug;

  BigInt? _questionProgressId(Map<String, dynamic> question) =>
      question['progressTopicSlug'] == null ? null
          : BigInt.tryParse(question['progressResponseId']?.toString() ?? '') ?? BigInt.zero;

  void selectAnswer(dynamic answer) {
    if (!_state.canEditAnswer) return;
    _state = _state.copyWith(userAnswer: answer);
    notifyListeners();
  }

  Future<void> submitAnswer() async {
    if (_disposed || _apiService.userId != _userId || !_state.canEditAnswer) {
      return;
    }
    final question = _state.currentQuestion!;
    final renderer = QuestionRendererRegistry.getRenderer(question['question_type'] ?? 'single_choice');
    if (renderer == null || !renderer.canSubmit(question, _state.userAnswer)) return;
    final answer = renderer.formatAnswer(_state.userAnswer);
    if (answer == null) return;
    _stopwatch.stop();
    final payload = {
      'sessionId': _sessionId,
      'questionId': question['id'],
      'userAnswer': answer,
      'responseTimeMs': _stopwatch.elapsedMilliseconds,
      'selectionReason': question['selectionReason'],
      if (question['bloomAssessmentToken'] case final String token)
        'bloomAssessmentToken': token,
    };
    _state = _state.copyWith(isSubmitting: true, error: null);
    notifyListeners();
    final topic = _topicForProgress(question);
    late final String id;
    try {
      id = await _queue.enqueue(_userId, topic, payload);
    } catch (error) {
      if (_disposed || _apiService.userId != _userId || !identical(question, _state.currentQuestion)) return;
      _stopwatch.start();
      final message = switch ((error, languageCode)) {
        (BrowserSchemaUpgradeRequired(), 'hu') => 'Zárd be a többi ArborMed-lapot, majd töltsd újra ezt az oldalt a válasz mentéséhez.',
        (BrowserSchemaUpgradeRequired(), _) => 'Close other ArborMed tabs and reload this page to save answers.',
        (SubmissionStorageUnavailable(), 'hu') => 'Ez a böngésző nem tudja biztonságosan tárolni a választ. Nyisd meg az alkalmazást másik böngészőben.',
        (SubmissionStorageUnavailable(), _) => 'This browser cannot store your answer safely. Open the app in another browser.',
        (_, 'hu') => 'A válasz mentése sikertelen. Próbáld újra.',
        (_, _) => 'Could not save your answer. Please retry.',
      };
      _state = _state.copyWith(isSubmitting: false, error: message);
      notifyListeners();
      return;
    }
    final revision = _progressRevision;
    if (!_disposed && _apiService.userId == _userId && identical(question, _state.currentQuestion)) {
      if (tracksLearningPath) {
        _practiceAttempts[id] = (
          question: question,
          number: _state.questionIndex + 1,
          result: QuizAttemptResult.pending,
        );
      }
      _progressBeforeAnswer = _state.levelProgress;
      _visibleSubmission = id;
      _unobservedReceipts.add(id);
      final correct = renderer.validateAnswer(answer, question['correct_answer'], question);
      _state = _state.copyWith(
        isAnswerChecked: true, isAwaitingReceipt: true, isCorrect: correct,
        correctAnswer: question['correct_answer'], explanation: _getExplanation(question),
        levelProgress: correct && !usesConfirmedBloom
            ? (_state.levelProgress + 0.05).clamp(0.0, 1.0) : _state.levelProgress,
      );
      _effectController.add(QuizEffect(correct ? QuizEffectType.hapticSuccess : QuizEffectType.hapticError));
      notifyListeners();
    }
    await _queue.flush();
    if (!_disposed && _unobservedReceipts.contains(id)) {
      try {
        final stored = await _queue.readReceipt(_userId, id, fallbackTopic: topic);
        if (stored != null && _unobservedReceipts.contains(id)) {
          if (_visibleSubmission == id ||
              (_visibleSubmission == null && _progressRevision == revision)) {
            _applyReceipt(stored);
          } else if (_recordPracticeResult(stored)) {
            notifyListeners();
          }
        }
      } catch (error) {
        debugPrint('Quiz receipt lookup failed: ${error.runtimeType}');
      }
    }
    _unobservedReceipts.remove(id);
    if (!_disposed && _visibleSubmission == id && _state.isSubmitting) {
      _state = _state.copyWith(isSubmitting: false);
      notifyListeners();
    }
  }

  void _applyReceipt(Map<String, dynamic> receipt) {
    if (_disposed || _apiService.userId != _userId) return;
    _unobservedReceipts.remove(receipt['submissionId']);
    final resultChanged = _recordPracticeResult(receipt);
    if (!receipt.containsKey('error')) _selection?.invalidate();
    final responseId = receipt['responseId'] as String? ?? '0';
    final version = BigInt.tryParse(responseId) ?? BigInt.zero;
    final belongsToProgressTopic = receipt['topicSlug'] == _progressTopic;
    final applyProgress = receipt['progressApplied'] != false &&
        (_bloomResponseId == null || (belongsToProgressTopic && version >= _bloomResponseId!));
    if (receipt['submissionId'] != _visibleSubmission) {
      if (_visibleSubmission == null && _progressTopic != null &&
          receipt['topicSlug'] == _progressTopic && !receipt.containsKey('error')) {
        if (!applyProgress) {
          unawaited(_loadLocalProgress(
            topic: _progressTopic, afterResponseId: responseId,
          ));
          if (resultChanged) notifyListeners();
          return;
        }
        _progressRevision++;
        if (usesConfirmedBloom) _bloomResponseId = version;
        _state = _state.copyWith(
          levelProgress: (receipt['streakProgress'] as num?)?.toDouble(),
          currentBloomLevel: (receipt['currentBloom'] as num?)?.toInt(),
        );
        notifyListeners();
      } else if (resultChanged) {
        notifyListeners();
      }
      return;
    }
    _visibleSubmission = null;
    if (receipt.containsKey('error')) {
      _state = _state.copyWith(
        submissionRejected: true,
        isSubmitting: false,
        isAwaitingReceipt: false,
        isAnswerChecked: false,
        isCorrect: false,
        correctAnswer: null,
        explanation: '',
        levelProgress: _progressBeforeAnswer,
      );
      notifyListeners();
      return;
    }
    _progressRevision++;
    if (applyProgress && usesConfirmedBloom) _bloomResponseId = version;
    _state = _state.copyWith(
      isSubmitting: false,
      isAwaitingReceipt: false,
      isCorrect: receipt['isCorrect'] as bool,
      correctAnswer: receipt['correctAnswer'],
      explanation: _getExplanation(receipt),
      levelProgress: applyProgress
          ? (receipt['streakProgress'] as num?)?.toDouble()
          : usesConfirmedBloom ? null : _progressBeforeAnswer,
      currentBloomLevel:
          applyProgress ? (receipt['currentBloom'] as num?)?.toInt() : null,
      newLevel: applyProgress ? (receipt['newLevel'] as num?)?.toInt() : null,
      levelDirection: applyProgress
          ? receipt['levelDirection']?.toString() ?? 'NONE'
          : 'NONE',
    );
    final coins = (receipt['coinsEarned'] as num?)?.toInt() ?? 0;
    if (coins > 0) _effectController.add(QuizEffect(QuizEffectType.coins, coins));
    if (applyProgress &&
        (receipt['event'] == 'PROMOTION' || receipt['event'] == 'LEVEL_UNLOCKED')) {
      _effectController.add(QuizEffect(QuizEffectType.confetti));
    }
    notifyListeners();
    if (!applyProgress) {
      unawaited(_loadLocalProgress(
        topic: _progressTopic, afterResponseId: responseId,
      ));
    }
  }

  bool _recordPracticeResult(Map<String, dynamic> receipt) {
    if (_disposed || _apiService.userId != _userId) return false;
    final id = receipt['submissionId'];
    if (id is! String) return false;
    final attempt = _practiceAttempts[id];
    if (attempt == null || attempt.result != QuizAttemptResult.pending) {
      return false;
    }
    final result = receipt.containsKey('error')
        ? QuizAttemptResult.rejected
        : receipt['isCorrect'] == true
            ? QuizAttemptResult.correct
            : QuizAttemptResult.incorrect;
    _practiceAttempts[id] = (
      question: attempt.question,
      number: attempt.number,
      result: result,
    );
    return true;
  }

  String _getExplanation(Map<String, dynamic> data) {
    final lang = languageCode ?? 'hu';
    if (lang == 'hu') {
      final hu = data['explanation_hu']?.toString().trim();
      if (hu != null && hu.isNotEmpty && hu != 'null') {
        return hu;
      }
    }
    return data['explanation'] ?? data['explanation_en'] ?? data['explanation_hu'] ?? "";
  }
  
  void pauseTimer() {
    if (_stopwatch.isRunning) {
      _stopwatch.stop();
      debugPrint("⏱️ Quiz Timer Paused: ${_stopwatch.elapsedMilliseconds}ms");
    }
  }

  void resumeTimer() {
    if (!_stopwatch.isRunning && _state.currentQuestion != null &&
        !_state.isAnswerChecked && !_state.isSubmitting) {
      _stopwatch.start();
      debugPrint("⏱️ Quiz Timer Resumed");
    }
  }
}
