import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';

import '../../../core/api_exceptions.dart';
import '../../../database/database.dart';
import '../../../database/connection/browser_storage.dart';
import '../../../services/api_service.dart';

/// Durable queue for practice answers. Undecodable receipts are retried while
/// later answers continue to sync. Receipts and local progress are saved in
/// the same SQLite transaction.
class SubmissionQueue {
  final AppDatabase db;
  final ApiService api;
  final _receipts =
      StreamController<Map<String, dynamic>>.broadcast(sync: true);
  Stream<Map<String, dynamic>> get receipts => _receipts.stream;
  final _work = <(int, int), Future<void>>{};
  Timer? _retry;
  int? _account;
  int _generation = 0;
  int _insertions = 0;
  bool _closed = false;

  SubmissionQueue(this.db, this.api);

  void watchAccount(int? userId) {
    if (_account == userId) return;
    _account = userId;
    _generation++;
    _retry?.cancel();
    if (userId != null) unawaited(flush());
  }

  Future<String> enqueue(
      int userId, String topic, Map<String, dynamic> answer) async {
    if (_closed || api.userId != userId) {
      throw StateError('The active quiz account changed');
    }
    final id = const Uuid().v4();
    final payload = {...answer, 'submissionId': id, 'submissionUserId': userId};
    final encoded = jsonEncode(payload);
    final generation = _generation;
    await db.withSubmissionAccess(() async {
      await db.ensureSubmissionStorage();
      if (!_active(userId, generation)) {
        throw StateError('The active quiz account changed');
      }
      await db.customStatement(
        'INSERT INTO pending_submissions (submission_id,user_id,topic_slug,payload,created_at) VALUES (?,?,?,?,?)',
        [id, userId, topic, encoded, DateTime.now().millisecondsSinceEpoch],
      );
    });
    _insertions++;
    return id;
  }

  Future<void> flush() {
    final userId = api.userId;
    if (_closed || userId == null) return Future.value();
    final key = (userId, _generation);
    return _work.putIfAbsent(key, () => _run(key.$1, key.$2).whenComplete(() {
      _work.remove(key);
    }));
  }

  Future<void> _run(int userId, int generation) async {
    final deferred = <String>{};
    try {
      int startedAt;
      do {
        startedAt = _insertions;
        await _drain(userId, generation, deferred);
      } while (_active(userId, generation) && startedAt != _insertions);
    } catch (error) {
      if (!_active(userId, generation) || error is SubmissionStorageUnavailable) return;
      debugPrint('Quiz sync paused: ${error.runtimeType}');
      _retryLater();
    }
  }

  void _retryLater() {
    if (_closed || (_retry?.isActive ?? false)) return;
    _retry = Timer(const Duration(seconds: 30), flush);
  }

  Future<void> _reject(
      String id, int userId, String message, int generation) async {
    final changed = await db.withSubmissionAccess(() async {
      if (!_active(userId, generation)) return 0;
      return db.customUpdate(
        'UPDATE pending_submissions SET failure = ? WHERE submission_id = ? AND user_id = ? AND failure IS NULL',
        variables: [
          Variable.withString(message),
          Variable.withString(id),
          Variable.withInt(userId),
        ],
      );
    });
    if (changed == 1 && _active(userId, generation)) {
      _receipts.add({'submissionId': id, 'error': message});
    }
  }

  bool _active(int userId, int generation) =>
      !_closed && api.userId == userId && _generation == generation;

  Future<Map<String, dynamic>?> readReceipt(int userId, String id,
      {String? fallbackTopic}) => db.withSubmissionAccess(() async {
    final generation = _generation;
    if (!_active(userId, generation)) return null;
    await db.ensureSubmissionStorage();
    if (!_active(userId, generation)) return null;
    final row = await db.customSelect(
      '''SELECT payload, NULL AS failure FROM submission_receipts
         WHERE submission_id = ?1 AND user_id = ?2
         UNION ALL
         SELECT NULL, failure FROM pending_submissions
         WHERE submission_id = ?1 AND user_id = ?2 AND failure IS NOT NULL''',
      variables: [Variable.withString(id), Variable.withInt(userId)],
    ).getSingleOrNull();
    if (row == null || !_active(userId, generation)) return null;
    final failure = row.readNullable<String>('failure');
    if (failure != null) return {'submissionId': id, 'error': failure};
    final receipt = _validatedReceipt(jsonDecode(row.read<String>('payload')), id);
    final topic = receipt['topicSlug'] as String? ?? fallbackTopic;
    if (receipt['progressSuperseded'] == true || receipt['latestProgress'] != null) {
      return {...receipt, 'progressApplied': false};
    }
    if (topic == null) return receipt;
    final current = await db.readTopicProgressVersion(userId, topic);
    if (!_active(userId, generation)) return null;
    return current == receipt['responseId']
        ? receipt
        : {...receipt, 'progressApplied': false};
  });

  static final _responseId = RegExp(r'^[1-9][0-9]*$');

  Map<String, dynamic> _validatedReceipt(Object? result, String id) {
    if (result is! Map<String, dynamic> ||
        result['submissionId'] != id ||
        result.containsKey('error') ||
        result['isCorrect'] is! bool ||
        (result.containsKey('responseId') &&
            (result['responseId'] is! String ||
                !_responseId.hasMatch(result['responseId'] as String))) ||
        const ['topicSlug', 'explanation', 'explanation_en', 'explanation_hu'].any(
          (key) => result[key] != null && result[key] is! String,
        ) ||
        const ['currentBloom', 'streak', 'mastery', 'level_correct_count', 'newLevel', 'coinsEarned'].any(
          (key) => result[key] != null && result[key] is! int,
        ) ||
        (result['streakProgress'] != null && result['streakProgress'] is! num)) {
      throw const InvalidApiResponseException('Invalid quiz receipt');
    }
    final latestProgress = result['latestProgress'];
    if (latestProgress != null) {
      final receiptVersion = result['responseId'] as String?;
      if (latestProgress is! Map<String, dynamic> ||
          receiptVersion == null ||
          latestProgress['responseId'] is! String ||
          !_responseId.hasMatch(latestProgress['responseId'] as String) ||
          BigInt.parse(latestProgress['responseId'] as String) <= BigInt.parse(receiptVersion) ||
          const ['currentBloom', 'streak', 'mastery', 'level_correct_count'].any(
            (key) => latestProgress[key] is! int,
          )) {
        throw const InvalidApiResponseException('Invalid current quiz progress');
      }
    }
    return result;
  }

  Future<void> _drain(
      int userId, int generation, Set<String> deferred) async {
    await db.withSubmissionAccess(db.ensureSubmissionStorage);
    var after = 0;
    while (_active(userId, generation)) {
      final row = await db.withSubmissionAccess(() => db.customSelect(
        '''SELECT * FROM pending_submissions
           WHERE user_id = ? AND failure IS NULL AND sequence > ?
           ORDER BY sequence LIMIT 1''',
        variables: [Variable.withInt(userId), Variable.withInt(after)],
      ).getSingleOrNull());
      if (row == null || !_active(userId, generation)) return;
      final id = row.read<String>('submission_id');
      if (deferred.contains(id)) {
        after = row.read<int>('sequence');
        continue;
      }
      late final Map<String, dynamic> payload;
      try {
        final data = jsonDecode(row.read<String>('payload'));
        if (data is! Map<String, dynamic> ||
            (data['submissionId'] != null && data['submissionId'] != id) ||
            (data['submissionUserId'] != null &&
                data['submissionUserId'] != userId)) {
          throw const FormatException('Invalid queued answer');
        }
        payload = {...data, 'submissionId': id, 'submissionUserId': userId};
      } on FormatException {
        await _reject(id, userId, 'Invalid stored answer.', generation);
        continue;
      }
      late final Map<String, dynamic> receipt;
      try {
        receipt = _validatedReceipt(await api.post('/quiz/answer', payload), id);
      } on InvalidApiResponseException {
        if (!_active(userId, generation)) return;
        // The server might already have recorded the answer. Retry the same ID.
        deferred.add(id);
        after = row.read<int>('sequence');
        debugPrint('Quiz receipt could not be read; retry scheduled.');
        _retryLater();
        continue;
      } on ApiException catch (e) {
        // A permanently rejected question must not block later answers.
        if (![400, 404, 409, 422].contains(e.statusCode)) rethrow;
        if (!_active(userId, generation)) return;
        await _reject(id, userId, e.message, generation);
        continue;
      }
      if (!_active(userId, generation)) return;
      final acknowledged = await db.withSubmissionAccess(() =>
          db.transaction<Map<String, dynamic>?>(() async {
        if (!_active(userId, generation)) return null;
        final removed = await db.customUpdate(
          'DELETE FROM pending_submissions WHERE submission_id = ? AND user_id = ? AND failure IS NULL',
          variables: [Variable.withString(id), Variable.withInt(userId)],
        );
        if (removed == 0) return null;
        // A persisted review route is a UI label, not a database topic.
        final topic =
            receipt['topicSlug'] as String? ?? row.read<String>('topic_slug');
        final savedReceipt = {...receipt, 'topicSlug': topic};
        await db.customStatement(
          'INSERT INTO submission_receipts (submission_id, user_id, payload) VALUES (?, ?, ?)',
          [id, userId, jsonEncode(savedReceipt)],
        );
        await db.customStatement('''
          DELETE FROM submission_receipts WHERE sequence <= (
            SELECT sequence FROM submission_receipts ORDER BY sequence DESC LIMIT 1 OFFSET 256
          )
        ''');
        if (topic == 'review' || topic.isEmpty) return savedReceipt;
        final previousVersion = await db.readTopicProgressVersion(userId, topic);
        final latestProgress = receipt['latestProgress'] as Map<String, dynamic>?;
        final candidate = latestProgress ?? (receipt['progressSuperseded'] == true ? null : receipt);
        final responseId = candidate?['responseId'] as String?;
        final applyProgress = candidate != null &&
            (previousVersion == null ||
                (responseId != null &&
                    BigInt.parse(responseId) > BigInt.parse(previousVersion)));
        final progress = applyProgress ? candidate : null;
        if (applyProgress && responseId != null) {
          await db.customStatement('''
            INSERT INTO topic_progress_versions (user_id,topic_slug,response_id)
            VALUES (?,?,?)
            ON CONFLICT(user_id,topic_slug) DO UPDATE SET response_id=excluded.response_id
          ''', [userId, topic, responseId]);
        }
        await db.customStatement('''
          INSERT INTO topic_progress (user_id,topic_slug,current_bloom_level,current_streak,mastery_score,
            level_correct_count,total_answered,correct_answered,last_studied_at)
          VALUES (?,?,?,?,?,?,1,?,?)
          ON CONFLICT(user_id,topic_slug) DO UPDATE SET
            current_bloom_level=COALESCE(?,topic_progress.current_bloom_level),
            current_streak=COALESCE(?,topic_progress.current_streak),
            mastery_score=COALESCE(?,topic_progress.mastery_score),
            level_correct_count=COALESCE(?,topic_progress.level_correct_count),
            total_answered=topic_progress.total_answered+1,
            correct_answered=topic_progress.correct_answered+excluded.correct_answered,
            last_studied_at=MAX(COALESCE(topic_progress.last_studied_at, excluded.last_studied_at), excluded.last_studied_at)
        ''', [
          userId,
          topic,
          progress?['currentBloom'] ?? 1,
          progress?['streak'] ?? 0,
          progress?['mastery'] ?? 0,
          progress?['level_correct_count'] ?? 0,
          receipt['isCorrect'] ? 1 : 0,
          row.read<int>('created_at') ~/ 1000,
          progress?['currentBloom'],
          progress?['streak'],
          progress?['mastery'],
          progress?['level_correct_count'],
        ]);
        return applyProgress && latestProgress == null
            ? savedReceipt
            : {...savedReceipt, 'progressApplied': false};
      }));
      if (acknowledged != null && _active(userId, generation)) {
        _receipts.add(acknowledged);
      }
    }
  }

  Future<void> dispose() async {
    _closed = true;
    _retry?.cancel();
    await Future.wait(_work.values.toList());
    await _receipts.close();
  }
}
