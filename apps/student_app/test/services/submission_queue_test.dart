import 'dart:convert';

import 'package:arbor_med/database/database.dart';
import 'package:arbor_med/features/quiz/providers/submission_queue.dart';
import 'package:arbor_med/services/api_service.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  late AppDatabase db;
  late ApiService api;
  late SubmissionQueue queue;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    api = ApiService()..setToken('access', refreshToken: 'refresh', userId: 1);
    queue = SubmissionQueue(db, api);
  });

  tearDown(() async {
    await queue.dispose();
    await db.close();
  });

  Future<String> enqueue(int questionId) =>
      queue.enqueue(1, 'renal', {'questionId': questionId, 'userAnswer': 'A'});

  for (final (label, body) in [
    ('invalid JSON', '{'),
    ('invalid receipt fields', '{"isCorrect":"true"}'),
  ]) {
    test('$label leaves its answer queued while the next one syncs', () async {
      final first = await enqueue(1);
      final second = await enqueue(2);
      final sent = <Map<String, dynamic>>[];
      final acknowledged = <Map<String, dynamic>>[];
      final subscription = queue.receipts.listen(
        acknowledged.add,
      );
      addTearDown(subscription.cancel);

      var recover = false;
      api.setHttpClient(MockClient((request) async {
        final payload = jsonDecode(request.body) as Map<String, dynamic>;
        sent.add(payload);
        final id = payload['submissionId'];
        if (id == first && !recover) return http.Response(body, 200);
        return http.Response(
            jsonEncode({
              'submissionId': id,
              'isCorrect': true,
              'topicSlug': 'renal',
              'responseId': id == first ? '9007199254740993' : '9007199254740994',
              'currentBloom': id == first ? 1 : 2,
              'streak': id == first ? 1 : 2,
              'mastery': id == first ? 10 : 20,
              'level_correct_count': id == first ? 4 : 5,
            }),
            200);
      }));

      await queue.flush();
      expect(sent.map((payload) => payload['submissionId']), [first, second]);
      expect(acknowledged.map((receipt) => receipt['submissionId']), [second]);
      expect(await queue.readReceipt(1, first), isNull);
      expect(
          await queue.readReceipt(1, second), containsPair('isCorrect', true));
      expect((await db.select(db.topicProgress).getSingle()).totalAnswered, 1);

      recover = true;
      await queue.flush();
      await queue.flush();
      expect(sent.map((payload) => payload['submissionId']), [
        first,
        second,
        first,
      ]);
      expect(sent.last, sent.first);
      expect(acknowledged.map((receipt) => receipt['submissionId']), [second, first]);
      expect(acknowledged.last, containsPair('progressApplied', false));
      expect(await queue.readReceipt(1, first), containsPair('progressApplied', false));
      final progress = await db.select(db.topicProgress).getSingle();
      expect(progress.totalAnswered, 2);
      expect(progress.correctAnswered, 2);
      expect(progress.currentBloomLevel, 2);
      expect(progress.currentStreak, 2);
      expect(progress.masteryScore, 20);
      expect(progress.levelCorrectCount, 5);
    });
  }

  test('a superseded answer leaves progress recorded by the old backend intact', () async {
    final oldId = await enqueue(2);
    final delayed = await enqueue(1);
    api.setHttpClient(MockClient((request) async {
      final payload = jsonDecode(request.body) as Map<String, dynamic>;
      final id = payload['submissionId'];
      final isDelayed = id == delayed;
      return http.Response(jsonEncode({
        'submissionId': id,
        'isCorrect': true,
        'topicSlug': 'renal',
        if (isDelayed) 'responseId': '9007199254740993',
        'currentBloom': isDelayed ? 1 : 2,
        'streak': isDelayed ? 1 : 3,
        'mastery': isDelayed ? 10 : 30,
        'level_correct_count': isDelayed ? 4 : 7,
      }), 200, headers: {
        if (isDelayed) 'x-arbormed-progress-superseded': '1',
      });
    }));

    await queue.flush();
    expect(await queue.readReceipt(1, oldId), isNot(contains('responseId')));
    expect(await queue.readReceipt(1, delayed), containsPair('progressApplied', false));
    final p = await db.select(db.topicProgress).getSingle();
    expect([p.totalAnswered, p.currentBloomLevel, p.currentStreak,
        p.masteryScore, p.levelCorrectCount], [2, 2, 3, 30, 7]);
  });

  test('an unreadable token refresh pauses the whole queue', () async {
    final first = await enqueue(1);
    await enqueue(2);
    final sent = <Object?>[];
    var refreshAttempts = 0;
    api.setHttpClient(MockClient((request) async {
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      if (body.containsKey('refreshToken')) {
        refreshAttempts++;
        return http.Response('{', 200);
      }
      sent.add(body['submissionId']);
      return http.Response('{}', 401);
    }));

    await queue.flush();
    expect(sent, [first]);
    expect(refreshAttempts, 1);
    expect(await db.customSelect('SELECT * FROM pending_submissions').get(),
        hasLength(2));
  });
}
