import 'dart:convert';

import 'package:arbor_med/database/database.dart';
import 'package:arbor_med/features/quiz/providers/submission_queue.dart';
import 'package:arbor_med/services/api_service.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

Future<void> signal(String step, Object? value) async {
  final reply = await http.post(Uri.base.resolve('/steps/$step'),
      body: jsonEncode(value));
  if (reply.statusCode != 204) throw StateError('Could not report $step');
}

Future<void> main() async {
  final phase = Uri.base.queryParameters['phase']!;
  final db = AppDatabase();
  final api = ApiService()
    ..setToken('fixture', refreshToken: 'fixture', userId: 1)
    ..setHttpClient(MockClient((request) async {
      if (request.url.path != '/quiz/answer') {
        throw StateError('Unexpected fixture request');
      }
      return http.post(Uri.base.resolve(request.url.path), body: request.body);
    }));
  final queue = SubmissionQueue(db, api);
  try {
    if (phase == 'A' || phase == 'B') {
      final questionId = phase == 'A' ? 1 : 2;
      final id = await queue.enqueue(1, 'renal', {
        'questionId': questionId,
        'userAnswer': 'A',
      });
      await queue.flush();
      await signal('initial-$phase', await queue.readReceipt(1, id));
      if (phase == 'A') return;
    }
    if (phase == 'A-reloaded') {
      final saved = await db.withSubmissionAccess(() => db.customSelect(
          'SELECT submission_id, payload FROM pending_submissions').getSingle());
      await signal('offline-reopened', {
        'id': saved.read<String>('submission_id'),
        'payload': jsonDecode(saved.read<String>('payload')),
      });
    }
    if (phase != 'reopened') {
      final ready = await http.get(Uri.base.resolve('/wait/initial-B'));
      if (ready.statusCode != 200) throw StateError('Tab B was not ready');
      // Both tabs retry the same answer concurrently against the shared worker.
      await queue.flush();
    }

    final result = await db.withSubmissionAccess(() async {
      final p = await db.select(db.topicProgress).getSingle();
      final pending = await db.customSelect('SELECT * FROM pending_submissions').get();
      final version = await db.customSelect(
          "SELECT response_id FROM topic_progress_versions WHERE user_id = 1 AND topic_slug = 'renal'",
      ).getSingleOrNull();
      return {
        'total': p.totalAnswered,
        'correct': p.correctAnswered,
        'bloom': p.currentBloomLevel,
        'streak': p.currentStreak,
        'mastery': p.masteryScore,
        'levelCount': p.levelCorrectCount,
        'pending': pending.length,
        'responseId': version?.read<String>('response_id'),
      };
    });
    await signal('result-$phase', result);
  } catch (error) {
    await signal('error', '$phase: $error');
  } finally {
    await queue.dispose();
  }
}
