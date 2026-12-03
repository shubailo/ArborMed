import 'dart:async';
import 'dart:io';
import 'package:arbor_med/core/api_exceptions.dart';
import 'package:arbor_med/database/database.dart';
import 'package:arbor_med/features/quiz/providers/submission_queue.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mockito/mockito.dart';
import 'quiz_controller_test.mocks.dart';

void main() {
  late AppDatabase db;
  late MockApiService api;
  late SubmissionQueue queue;
  late int account;
  late List<Map<String, dynamic>> events;
  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    api = MockApiService();
    account = 1;
    when(api.userId).thenAnswer((_) => account);
    queue = SubmissionQueue(db, api);
    events = [];
    final sub = queue.receipts.listen(events.add);
    addTearDown(() async {
      await sub.cancel();
      await queue.dispose();
      await db.close();
    });
  });
  Future<void> raw(String id, String content) => db.customStatement(
      "INSERT INTO pending_submissions(submission_id,user_id,topic_slug,payload,created_at) VALUES (?,1,'ekg',?,1000)",
      [id, content]);
  Future<List<String>> failed() async => (await db
          .customSelect(
              'SELECT submission_id FROM pending_submissions WHERE failure IS NOT NULL ORDER BY sequence')
          .get())
      .map((r) => r.read<String>('submission_id'))
      .toList();
  test(
      'a malformed row is retained for inspection and later answers still sync',
      () async {
    await raw('broken', '{');
    await raw('list', '[]');
    await raw('mismatched', '{"submissionId":"other","questionId":10}');
    await raw('legacy', '{"questionId":10,"userAnswer":"a"}');
    final sent = <Map<String, dynamic>>[];
    when(api.post(any, any)).thenAnswer((call) async {
      final payload = call.positionalArguments[1] as Map<String, dynamic>;
      sent.add(payload);
      return {'submissionId': payload['submissionId'], 'isCorrect': true};
    });
    await queue.flush();
    expect(await failed(), ['broken', 'list', 'mismatched']);
    expect(sent.single, {
      'submissionId': 'legacy',
      'submissionUserId': 1,
      'questionId': 10,
      'userAnswer': 'a'
    });
    expect(events.map((e) => e['submissionId']),
        ['broken', 'list', 'mismatched', 'legacy']);
  });
  for (final permanent in [true, false]) {
    test(
        'an outgoing account keeps its pending answer during a late reply (permanent=$permanent)',
        () async {
      final id = await queue.enqueue(1, 'ekg', {'questionId': 10});
      final received = Completer<void>();
      final reply = Completer<Map<String, dynamic>>();
      when(api.post(any, any)).thenAnswer((_) {
        received.complete();
        return reply.future;
      });
      final sending = queue.flush();
      await received.future;
      account = 2;
      queue.watchAccount(2);
      await db.clearUserCacheFor(1);
      if (permanent) {
        reply.completeError(const ApiException(
            statusCode: 422, message: 'Question was retired'));
      } else {
        reply.complete(
            {'submissionId': id, 'isCorrect': true, 'topicSlug': 'ekg'});
      }
      await sending;
      expect(events, isEmpty);
      final row = await db
          .customSelect('SELECT failure FROM pending_submissions')
          .getSingle();
      expect(row.data['failure'], isNull);
      expect(
          await db.customSelect('SELECT * FROM topic_progress').get(), isEmpty);
      account = 1;
      when(api.post(any, any)).thenAnswer((_) async {
        if (permanent) {
          throw const ApiException(
              statusCode: 422, message: 'Question was retired');
        }
        return {'submissionId': id, 'isCorrect': true, 'topicSlug': 'ekg'};
      });
      queue.watchAccount(1);
      await queue.flush();
      expect(events.single['submissionId'], id);
      expect(events.single.containsKey('error'), permanent);
    });
  }
  test('sparse acknowledgements count once without resetting known progress', () async {
    final first = await queue.enqueue(1, 'ekg', {'questionId': 10});
    await queue.enqueue(1, 'ekg', {'questionId': 11});
    when(api.post(any, any)).thenAnswer((call) async {
      final id = call.positionalArguments[1]['submissionId'];
      return {'submissionId': id, 'isCorrect': id == first, if (id == first) ...{
        'currentBloom': 4, 'streak': 3, 'mastery': 74, 'level_correct_count': 2
      }};
    });
    await queue.flush();
    await queue.flush();
    final progress = await db.select(db.topicProgress).getSingle();
    expect([progress.currentBloomLevel, progress.currentStreak, progress.masteryScore,
        progress.levelCorrectCount, progress.totalAnswered, progress.correctAnswered],
        [4, 3, 74, 2, 2, 1]);
  });

  test('two queue clients apply one receipt and the other can read it without sending again', () async {
    final second = SubmissionQueue(db, api);
    addTearDown(second.dispose);
    final id = await queue.enqueue(1, 'ekg', {'questionId': 10});
    final bothSending = Completer<void>();
    final reply = Completer<Map<String, dynamic>>();
    addTearDown(() {
      if (!reply.isCompleted) reply.complete({});
    });
    var requests = 0;
    when(api.post(any, any)).thenAnswer((_) {
      if (++requests == 2) bothSending.complete();
      return reply.future;
    });
    final drains = Future.wait([queue.flush(), second.flush()]);
    await bothSending.future.timeout(const Duration(seconds: 5));
    final receipt = {
      'submissionId': id,
      'responseId': '9007199254740993',
      'isCorrect': true,
      'topicSlug': 'ekg',
    };
    reply.complete(receipt);
    await drains;
    expect((await db.select(db.topicProgress).getSingle()).totalAnswered, 1);
    expect(await queue.readReceipt(1, id), receipt);
    expect(await second.readReceipt(1, id), receipt);
    expect(await queue.readReceipt(2, id), isNull);
    await second.flush();
    expect(requests, 2);
  });

  test('an upgraded cache counts a delayed answer and keeps the newer progress on reopen', () async {
    final dir = await Directory.systemTemp.createTemp('arbormed-progress-');
    final file = File('${dir.path}/progress.sqlite');
    addTearDown(() => dir.delete(recursive: true));

    final old = AppDatabase.forTesting(NativeDatabase(file));
    try {
      await old.customStatement(
        'INSERT INTO submission_receipts (submission_id,user_id,payload) VALUES (?,?,?)',
        ['legacy', 1, '{"submissionId":"legacy","isCorrect":true,"topicSlug":"ekg","currentBloom":1}'],
      );
      await old.customStatement('DROP TABLE topic_progress_versions');
      await old.customStatement('PRAGMA user_version=7');
    } finally {
      await old.close();
    }

    final upgraded = AppDatabase.forTesting(NativeDatabase(file));
    final firstTab = SubmissionQueue(upgraded, api);
    final secondTab = SubmissionQueue(upgraded, api);
    try {
      final a = await firstTab.enqueue(1, 'ekg', {'questionId': 10});
      final b = await firstTab.enqueue(1, 'ekg', {'questionId': 11});
      var replay = false;
      when(api.post(any, any)).thenAnswer((call) async {
        final id = call.positionalArguments[1]['submissionId'];
        if (id == a && !replay) throw const InvalidApiResponseException('Invalid fixture receipt');
        return {
          'submissionId': id,
          'responseId': id == a ? '9007199254740993' : '9007199254740994',
          'topicSlug': 'ekg',
          'isCorrect': true,
          'currentBloom': id == a ? 1 : 2,
          'streak': id == a ? 4 : 5,
          'mastery': id == a ? 6 : 7,
          'level_correct_count': id == a ? 8 : 9,
        };
      });
      await firstTab.flush();
      expect(await secondTab.readReceipt(1, a), isNull);
      expect(await secondTab.readReceipt(1, b), containsPair('responseId', '9007199254740994'));
      replay = true;
      await Future.wait([firstTab.flush(), secondTab.flush()]);
      expect(await secondTab.readReceipt(1, a), containsPair('progressApplied', false));
    } finally {
      await Future.wait([firstTab.dispose(), secondTab.dispose()]);
      await upgraded.close();
    }

    final reopened = AppDatabase.forTesting(NativeDatabase(file));
    final reopenedQueue = SubmissionQueue(reopened, api);
    try {
      final p = await reopened.select(reopened.topicProgress).getSingle();
      expect([p.totalAnswered, p.correctAnswered, p.currentBloomLevel, p.currentStreak,
          p.masteryScore, p.levelCorrectCount], [2, 2, 2, 5, 7, 9]);
      expect(await reopenedQueue.readReceipt(1, 'legacy'), containsPair('progressApplied', false));
    } finally {
      await reopenedQueue.dispose();
      await reopened.close();
    }
  });

  test('concurrent flush calls make one attempt during a network outage', () async {
    final id = await queue.enqueue(1, 'ekg', {'questionId': 10});
    final started = Completer<void>();
    final response = Completer<Map<String, dynamic>>();
    addTearDown(() {
      if (!response.isCompleted) response.complete({});
    });
    when(api.post(any, any)).thenAnswer((_) {
      if (!started.isCompleted) started.complete();
      return response.future;
    });
    final draining = Future.wait(List.generate(12, (_) => queue.flush()));
    await started.future;
    response.completeError(const NetworkException());
    await draining;
    verify(api.post(any, any)).called(1);
    expect(await db.customSelect('SELECT * FROM pending_submissions').get(), hasLength(1));
    when(api.post(any, any)).thenAnswer((_) async => {'submissionId': id, 'isCorrect': true});
    await queue.flush();
    expect(events.single['submissionId'], id);
  });

  test('switching accounts drains the new queue while an older POST is still pending', () async {
    final oldId = await queue.enqueue(1, 'ekg', {'questionId': 10});
    await db.customStatement('''
      INSERT INTO pending_submissions (submission_id,user_id,topic_slug,payload,created_at)
      VALUES ('other',2,'renal','{"questionId":11}',1000)
    ''');
    final started = Completer<void>();
    final oldReply = Completer<Map<String, dynamic>>();
    addTearDown(() {
      if (!oldReply.isCompleted) oldReply.complete({});
    });
    when(api.post(any, any)).thenAnswer((call) {
      if (call.positionalArguments[1]['submissionId'] == oldId) {
        started.complete();
        return oldReply.future;
      }
      return Future.value({'submissionId': 'other', 'isCorrect': true});
    });
    final previous = queue.flush();
    await started.future;
    account = 2;
    queue.watchAccount(2);
    await queue.flush().timeout(const Duration(seconds: 3));
    expect(events.single['submissionId'], 'other');
    oldReply.complete({'submissionId': oldId, 'isCorrect': true});
    await previous;
    expect((await db.customSelect('SELECT submission_id FROM pending_submissions').getSingle()).data['submission_id'], oldId);
  });

  test('malformed receipt metrics retain the original answer until a valid retry', () async {
    final id = await queue.enqueue(1, 'ekg', {'questionId': 10});
    when(api.post(any, any)).thenAnswer((_) async =>
        {'submissionId': id, 'isCorrect': true, 'streakProgress': 'high'});
    await queue.flush();
    expect(events, isEmpty);
    expect(await db.customSelect('SELECT * FROM topic_progress').get(), isEmpty);
    expect((await db.customSelect('SELECT submission_id FROM pending_submissions').getSingle()).data['submission_id'], id);
    when(api.post(any, any)).thenAnswer((_) async =>
        {'submissionId': id, 'isCorrect': true, 'currentBloom': 2});
    await queue.flush();
    expect(events.single['submissionId'], id);
    expect((await db.select(db.topicProgress).getSingle()).totalAnswered, 1);
  });

  test('an invalid network receipt leaves the local answer available to retry',
      () async {
    final id = await queue.enqueue(1, 'ekg', {'questionId': 10});
    when(api.post(any, any)).thenAnswer(
        (_) async => {'submissionId': 'unrelated', 'isCorrect': true});
    await queue.flush();
    expect(await failed(), isEmpty);
    expect(
        (await db
                .customSelect('SELECT submission_id FROM pending_submissions')
                .getSingle())
            .data['submission_id'],
        id);
    expect(events, isEmpty);
  });

  test('syncing an older answer preserves the most recent study date', () async {
    final recent = await queue.enqueue(1, 'ekg', {'questionId': 10});
    final older = await queue.enqueue(1, 'ekg', {'questionId': 11});
    await db.customStatement('UPDATE pending_submissions SET created_at = ? WHERE submission_id = ?', [3000, recent]);
    await db.customStatement('UPDATE pending_submissions SET created_at = ? WHERE submission_id = ?', [1000, older]);
    when(api.post(any, any)).thenAnswer((call) async => {
      'submissionId': call.positionalArguments[1]['submissionId'],
      'isCorrect': true,
    });
    await queue.flush();
    final row = await db.customSelect('SELECT last_studied_at FROM topic_progress').getSingle();
    expect(row.read<int>('last_studied_at'), 3);
  });
}
