import 'package:arbor_med/database/connection/browser_storage.dart';
import 'package:arbor_med/database/database.dart';
import 'package:arbor_med/features/quiz/providers/submission_queue.dart';
import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mockito/mockito.dart';
import '../services/quiz_controller_test.mocks.dart';

class _FixtureSchema implements QueryExecutorUser {
  _FixtureSchema(this.schemaVersion);

  @override
  final int schemaVersion;

  @override
  Future<void> beforeOpen(QueryExecutor executor, OpeningDetails details) async {}
}

BrowserStorageConnection _fixtureStorage(int version) =>
    BrowserStorageConnection(() async => (
          executor: NativeDatabase.memory(setup: (db) {
            db.execute('CREATE TABLE pending_submissions (id INTEGER PRIMARY KEY)');
            db.execute('PRAGMA user_version = $version');
          }),
          safety: BrowserStorageSafety.sharedPersistent,
        ));

void main() {
  test('a newer app sharing an already-open worker adds the receipt table in place', () async {
    final db = _fixtureStorage(6);
    addTearDown(db.close);
    await db.requirePersistentQueue(_FixtureSchema(6));
    await db.runInsert('INSERT INTO pending_submissions VALUES (?)', [1]);
    Future<void> prepare() => db.ensureAdditiveSchema(
      _FixtureSchema(7),
      compatiblePreviousVersion: 6,
      createMissingTables: () => db.runCustom(
        'CREATE TABLE IF NOT EXISTS submission_receipts (id INTEGER PRIMARY KEY)',
      ),
    );
    await Future.wait([prepare(), prepare()]);
    expect(await db.runSelect('SELECT id FROM pending_submissions', []), [{'id': 1}]);
    expect(await db.runSelect('SELECT id FROM submission_receipts', []), isEmpty);
    expect(await db.runSelect('PRAGMA user_version', []), [{'user_version': 6}]);
  });

  test('a shared worker with an incompatible schema refuses the additive upgrade', () async {
    final db = _fixtureStorage(5);
    addTearDown(db.close);
    await db.requirePersistentQueue(_FixtureSchema(5));
    await expectLater(db.ensureAdditiveSchema(
      _FixtureSchema(7),
      compatiblePreviousVersion: 6,
      createMissingTables: () async => fail('An incompatible schema must not be written'),
    ), throwsA(isA<BrowserSchemaUpgradeRequired>()));
  });

  test('an existing cache selects its own storage, and split caches fail closed', () {
    expect(canOpenPersistentBrowserStorage(<String>{}, 'opfs'), isTrue);
    expect(canOpenPersistentBrowserStorage({'indexedDb'}, 'indexedDb'), isTrue);
    expect(canOpenPersistentBrowserStorage({'indexedDb'}, 'opfs'), isFalse);
    expect(canOpenPersistentBrowserStorage({'indexedDb', 'opfs'}, 'opfs'), isFalse);
    expect(canOpenPersistentBrowserStorage({'indexedDb', 'opfs'}, 'indexedDb'), isFalse);
  });

  for (final safety in BrowserStorageSafety.values) {
    final persistent = safety == BrowserStorageSafety.sharedPersistent;
    test(
        'web storage safety determines whether an answer can be acknowledged locally ($safety)',
        () async {
      var opens = 0;
      final conn = BrowserStorageConnection(() async {
        opens++;
        return (executor: NativeDatabase.memory(), safety: safety);
      });
      final db = AppDatabase.forTesting(conn);
      final api = MockApiService();
      when(api.userId).thenReturn(1);
      final queue = SubmissionQueue(db, api);
      addTearDown(() async {
        await queue.dispose();
        await db.close();
      });
      final pending = queue.enqueue(1, 'ekg', {'questionId': 7});
      if (persistent) {
        expect(await pending, isNotEmpty);
      } else {
        await expectLater(pending, throwsStateError);
      }
      expect(
          (await db
                  .customSelect('SELECT COUNT(*) AS n FROM pending_submissions')
                  .getSingle())
              .data['n'],
          persistent ? 1 : 0);
      expect(opens, 1);
    });
  }

  test('an unsafe browser does not drain pre-existing pending answers', () async {
    final db = AppDatabase.forTesting(BrowserStorageConnection(() async =>
        (executor: NativeDatabase.memory(), safety: BrowserStorageSafety.singleTab)));
    final api = MockApiService();
    when(api.userId).thenReturn(1);
    final queue = SubmissionQueue(db, api);
    addTearDown(() async {
      await queue.dispose();
      await db.close();
    });
    await db.customStatement('''
      INSERT INTO pending_submissions(submission_id,user_id,topic_slug,payload,created_at)
      VALUES ('held',1,'ekg','{"questionId":7}',0)
    ''');
    await queue.flush();
    verifyNever(api.post('/quiz/answer', any));
    final pending = await db.customSelect('SELECT submission_id FROM pending_submissions').getSingle();
    expect(pending.read<String>('submission_id'), 'held');
  });
}
