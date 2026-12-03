Future<T> withSessionLock<T>(Future<T> Function() action) => action();

Future<T> withBrowserLock<T>(String name, Future<T> Function() action) =>
    action();
