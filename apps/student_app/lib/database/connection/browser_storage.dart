import 'package:drift/drift.dart';

enum BrowserStorageSafety { transient, singleTab, sharedPersistent }

bool canOpenPersistentBrowserStorage<T>(Set<T> existing, T? candidate) =>
    existing.isEmpty || (existing.length == 1 && existing.contains(candidate));

class SubmissionStorageUnavailable extends StateError {
  SubmissionStorageUnavailable()
      : super('Persistent browser storage with multi-tab protection is required to save an answer.');
}

class BrowserSchemaUpgradeRequired extends SubmissionStorageUnavailable {}

/// Browsing and queued answers share the same lazily opened web database.
class BrowserStorageConnection extends DatabaseConnection {
  final BrowserStorageSafety Function() _storageSafety;
  Future<void>? _schemaCheck;
  BrowserStorageConnection._(super.executor, this._storageSafety);

  factory BrowserStorageConnection(
      Future<({QueryExecutor executor, BrowserStorageSafety safety})> Function() open) {
    var safety = BrowserStorageSafety.transient;
    return BrowserStorageConnection._(LazyDatabase(() async {
      final result = await open();
      safety = result.safety;
      return result.executor;
    }), () => safety);
  }

  Future<void> requirePersistentQueue(QueryExecutorUser user) async {
    await ensureOpen(user);
    if (_storageSafety() != BrowserStorageSafety.sharedPersistent) {
      throw SubmissionStorageUnavailable();
    }
  }

  Future<void> ensureAdditiveSchema(
    QueryExecutorUser user, {
    required int compatiblePreviousVersion,
    Set<int> alsoCompatible = const {},
    required Future<void> Function() createMissingTables,
  }) async {
    final check = _schemaCheck ??= () async {
      await ensureOpen(user);
      final versions = await runSelect('PRAGMA user_version', []);
      final actual = versions.single['user_version'];
      if (actual == user.schemaVersion) return;
      if (actual != compatiblePreviousVersion && !alsoCompatible.contains(actual)) {
        throw BrowserSchemaUpgradeRequired();
      }
      // An active SharedWorker can skip beforeOpen for a newer app tab.
      // Add only compatible tables here. The next cold open records the version.
      await createMissingTables();
    }();
    try {
      await check;
    } catch (_) {
      if (identical(_schemaCheck, check)) _schemaCheck = null;
      rethrow;
    }
  }
}
