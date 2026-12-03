import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:web/web.dart';

Future<T> withSessionLock<T>(Future<T> Function() action) =>
    withBrowserLock('arbormed-session-storage', action);

Future<T> withBrowserLock<T>(String name, Future<T> Function() action) async {
  final navigator = window.navigator;
  if (!navigator.has('locks')) return action();

  late T result;
  (Object, StackTrace)? failure;
  Future<JSAny?> run() async {
    try {
      result = await action();
    } catch (error, stack) {
      failure = (error, stack);
    }
    return null;
  }

  await navigator.locks
      .request(name, (() => run().toJS).toJS)
      .toDart;
  if (failure case (final error, final stack)) {
    Error.throwWithStackTrace(error, stack);
  }
  return result;
}
