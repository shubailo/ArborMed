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
      final acknowledged = <Object?>[];
      final subscription = queue.receipts.listen(
        (receipt) => acknowledged.add(receipt['submissionId']),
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
            }),
            200);
      }));

      await queue.flush();
      expect(sent.map((payload) => payload['submissionId']), [first, second]);
      expect(acknowledged, [second]);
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
      expect(acknowledged, [second, first]);
      expect(
          await queue.readReceipt(1, first), containsPair('isCorrect', true));
      expect((await db.select(db.topicProgress).getSingle()).totalAnswered, 2);
    });
  }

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
