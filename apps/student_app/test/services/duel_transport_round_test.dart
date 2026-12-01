import 'dart:async';

import 'package:arbor_med/core/api_endpoints.dart';
import 'package:arbor_med/services/duel_socket_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:arbor_med/services/duel_provider.dart';
import 'package:arbor_med/services/api_service.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:socket_io_client/socket_io_client.dart' as io;

class _Socket extends Fake implements io.Socket {
  final handlers = <String, dynamic Function(dynamic)>{};
  final sent = <MapEntry<String, dynamic>>[];
  int connections = 0;
  @override
  bool connected = false;
  @override
  String? get id => 'fixture';
  @override
  dynamic auth;
  @override
  Function() on(String event, dynamic Function(dynamic) handler) {
    handlers[event] = handler;
    return () => handlers.remove(event);
  }

  @override
  io.Socket connect() {
    connections++;
    return this;
  }

  @override
  io.Socket disconnect() {
    connected = false;
    handlers['disconnect']?.call(null);
    return this;
  }

  void ready() {
    connected = true;
    handlers['connect']!(null);
  }

  @override
  void emit(String event, [dynamic data]) => sent.add(MapEntry(event, data));
  @override
  void dispose() => handlers.clear();
}

const _authenticationError = {'message': 'Authentication error'};

void main() {
  late _Socket wire;
  late DuelSocketService service;
  setUp(() {
    wire = _Socket();
    service = DuelSocketService('http://localhost', 'fixture',
        openSocket: (_, options) => wire);
  });
  tearDown(() => service.dispose());
  test('out-of-match scores and clocks cannot change the current duel', () async {
    wire.ready();
    final api = ApiService()..setToken('fixture', userId: 7);
    final duel = DuelProvider(api, openSocket: (_, token) => service)..setAccount(7);
    addTearDown(duel.dispose);
    duel.joinQueue(10);
    wire.handlers['match_found']!({
      'matchId': 'new', 'role': 'p1',
      'questions': [{'id': 'q1', 'q': 'Q', 'options': ['A', 'B']}],
    });
    await Future<void>.delayed(Duration.zero);
    wire.handlers['score_update']!({'matchId': 'new', 'p1': 1, 'p2': 0});
    wire.handlers['time_sync']!({'matchId': 'new', 'time': 15});
    wire.handlers['score_update']!({'matchId': 'old', 'p1': 9, 'p2': 5});
    wire.handlers['time_sync']!({'matchId': 'old', 'time': 0});
    await Future<void>.delayed(Duration.zero);
    expect([duel.p1Score, duel.p2Score, duel.timeRemaining], [1, 0, 15]);
    wire.handlers['time_sync']!({'time': 9});
    await Future<void>.delayed(Duration.zero);
    expect(duel.timeRemaining, 9);
  });

  test('a disconnected or repeated tap cannot send or consume another answer', () async {
    wire.ready();
    final api = ApiService()..setToken('fixture', userId: 7);
    final duel = DuelProvider(api, openSocket: (_, token) => service)..setAccount(7);
    addTearDown(duel.dispose);
    duel.joinQueue(10);
    wire.handlers['match_found']!({
      'matchId': 'm', 'role': 'p1',
      'questions': [
        {'id': 'first', 'options': ['A','B']}, {'id': 'last', 'options': ['C','D']},
      ],
    });
    await Future<void>.delayed(Duration.zero);
    wire.connected = false;
    duel.submitAnswer('A');
    expect(duel.currentQuestionIndex, 0);
    wire.connected = true;
    duel.submitAnswer('A');
    duel.submitAnswer('C');
    duel.submitAnswer('D');
    expect(wire.sent.where((e) => e.key == 'submit_answer').map((e) => e.value['answer']), ['A', 'C']);
  });

  test('a handshake error omits raw transport diagnostics', () async {
    final failure = service.errorStream.first;
    wire.handlers['connect_error']!('private transport diagnostic');
    expect(await failure, isNot(contains('private transport diagnostic')));
  });

  test('a wager waits for connection, uses the current token and is sent once',
      () {
    service.joinQueue(10, 'fixture');
    expect(wire.sent, isEmpty);
    service.setToken('renewed');
    wire.ready();
    wire.ready();
    expect(wire.sent.map((e) => e.key), ['join_queue']);
    expect(wire.sent.single.value, {'wager': 10, 'token': 'renewed'});
  });
  test('leaving before a handshake prevents a later wager', () async {
    service.joinQueue(5, 'fixture');
    final left = service.queueLeftStream.first;
    service.leaveQueue();
    wire.ready();
    expect(wire.sent, isEmpty);
    expect(await left, {'refundedWager': 0});
  });
  test(
      'leaving the lobby cancels the wager on the transport before the socket connects',
      () async {
    final api = ApiService()..setToken('fixture', userId: 7);
    final provider = DuelProvider(api, openSocket: (_, token) => service)
      ..setAccount(7);
    provider.joinQueue(10);
    expect(await provider.leaveQueue(), isTrue);
    wire.ready();
    await Future<void>.delayed(Duration.zero);
    expect(wire.sent, isEmpty);
    expect(provider.state, DuelState.idle);
    provider.dispose();
  });
  test('a failed handshake drops the pending wager before a later connection',
      () async {
    service.joinQueue(5, 'fixture');
    final failure = service.errorStream.first;
    wire.handlers['connect_error']!('fixture offline');
    await failure;
    wire.ready();
    expect(wire.sent, isEmpty);
  });
  test('a pending result is requested once after reconnect with the current token', () async {
    service.requestResult('match', 'fixture');
    service.setToken('renewed');
    final resumed = service.connectionStream.where((connected) => connected).first;
    wire.ready();
    await resumed;
    await Future<void>.delayed(Duration.zero);
    expect(wire.sent.single.key, 'duel_result_request');
    expect(wire.sent.single.value, {'matchId': 'match', 'token': 'renewed'});
  });

  test('the reconnect listener and queued lookup send one request together', () async {
    service.requestResult('match', 'fixture');
    final sub = service.connectionStream.where((connected) => connected).listen((_) {
      service.requestResult('match', 'fixture');
    });
    addTearDown(sub.cancel);
    wire.ready();
    await Future<void>.delayed(Duration.zero);
    expect(wire.sent.single.key, 'duel_result_request');
  });

  test('an expired handshake renews once and recovers the scored receipt', () async {
    final api = ApiService()
      ..setToken('expired', userId: 7, refreshToken: 'refresh');
    final response = Completer<http.Response>();
    final refreshStarted = Completer<void>();
    var refreshes = 0;
    api.setHttpClient(MockClient((request) async {
      if (request.url.path == ApiEndpoints.authRefresh) {
        refreshes++;
        if (!refreshStarted.isCompleted) refreshStarted.complete();
        return response.future;
      }
      return request.headers['authorization'] == 'Bearer fresh'
          ? http.Response('{}', 200)
          : http.Response('{}', 401);
    }));
    addTearDown(() {
      api.onTokenRefreshed = null;
      api.setToken('');
      api.setHttpClient(http.Client());
    });

    service.dispose();
    service = DuelSocketService('http://localhost', api.token,
        openSocket: (_, options) => wire, renewAccessToken: api.renewAccessToken);
    api.onTokenRefreshed = service.setToken;
    final duel = DuelProvider(api, openSocket: (_, token) => service)..setAccount(7);
    addTearDown(duel.dispose);
    wire.ready();
    duel.joinQueue(10);
    wire.handlers['match_found']!({
      'matchId': 'match', 'role': 'p1',
      'questions': [{'id': 'q', 'options': ['A', 'B']}],
    });
    await Future<void>.delayed(Duration.zero);
    wire.disconnect();
    await Future<void>.delayed(Duration.zero);
    duel.checkResult();

    final beforeRenewal = wire.connections;
    wire.handlers['connect_error']!(_authenticationError);
    wire.handlers['connect_error']!(_authenticationError);
    await refreshStarted.future;
    final profile = api.get('/fixture-profile');
    duel.checkResult();
    await Future<void>.delayed(Duration.zero);
    expect(wire.connections, beforeRenewal);
    response.complete(http.Response('{"token":"fresh"}', 200));
    await profile;

    expect(refreshes, 1);
    expect(wire.connections, beforeRenewal + 1);
    expect(wire.auth, {'token': 'fresh'});
    wire.ready();
    await Future<void>.delayed(Duration.zero);
    final lookup = wire.sent.where((item) => item.key == 'duel_result_request').single;
    expect(lookup.value, {'matchId': 'match', 'token': 'fresh'});
    wire.handlers['duel_result']!({
      'matchId': 'match', 'status': 'closed', 'wager': 10, 'potWon': 20,
      'myScore': 2, 'opScore': 1,
    });
    await Future<void>.delayed(Duration.zero);
    expect(duel.state, DuelState.finished);
    expect([duel.p1Score, duel.p2Score], [2, 1]);
  });

  test('a revoked refresh token cannot create a reconnect loop', () async {
    final api = ApiService()
      ..setToken('expired', userId: 7, refreshToken: 'revoked');
    var refreshes = 0;
    api.setHttpClient(MockClient((request) async {
      refreshes++;
      return http.Response('{}', 401);
    }));
    addTearDown(() {
      api.setToken('');
      api.setHttpClient(http.Client());
    });
    service.dispose();
    service = DuelSocketService('http://localhost', api.token,
        openSocket: (_, options) => wire, renewAccessToken: api.renewAccessToken);
    final failure = service.errorStream.first;
    final connections = wire.connections;
    wire.handlers['connect_error']!(_authenticationError);
    expect(await failure, contains('Sign in again'));
    wire.handlers['connect_error']!(_authenticationError);
    service.requestResult('match', api.token);
    expect(refreshes, 1);
    expect(wire.connections, connections);
    expect(wire.sent, isEmpty);
  });

  test('a replacement session cannot reuse the previous socket renewal', () async {
    final api = ApiService()
      ..setToken('expired', userId: 7, refreshToken: 'refresh');
    final response = Completer<http.Response>();
    final started = Completer<void>();
    api.setHttpClient(MockClient((request) async {
      started.complete();
      return response.future;
    }));
    addTearDown(() {
      api.setToken('');
      api.setHttpClient(http.Client());
    });
    service.dispose();
    service = DuelSocketService('http://localhost', api.token,
        openSocket: (_, options) => wire, renewAccessToken: api.renewAccessToken);
    final duel = DuelProvider(api, openSocket: (_, token) => service)..setAccount(7);
    addTearDown(duel.dispose);
    duel.initialize();
    final connections = wire.connections;
    wire.handlers['connect_error']!(_authenticationError);
    await started.future;
    api.setToken('next-account', userId: 8, refreshToken: 'next-refresh');
    duel.setAccount(8);
    response.complete(http.Response('{"token":"old-account"}', 200));
    await Future<void>.delayed(Duration.zero);

    expect(api.token, 'next-account');
    expect(wire.connections, connections);
    expect(wire.sent, isEmpty);
  });

  test('a new wager clears the previous queued result lookup', () async {
    service.requestResult('old-match', 'fixture');
    service.joinQueue(5, 'fixture');
    wire.ready();
    await Future<void>.delayed(Duration.zero);
    expect(wire.sent.single.key, 'join_queue');
  });

  test('clearing the credential drops pending recovery and prevents sending answers', () async {
    service.requestResult('match', 'fixture');
    service.setToken(null);
    wire.ready();
    service.submitAnswer('match', 'q', 'A');
    await Future<void>.delayed(Duration.zero);
    expect(wire.sent, isEmpty);
  });

  test('an unreadable socket event cannot interrupt the next valid update',
      () async {
    final time = service.timeSyncStream.first;
    final score = service.scoreUpdateStream.first;
    expect(() => wire.handlers['time_sync']!({'time': null}), returnsNormally);
    expect(() => wire.handlers['score_update']!([]), returnsNormally);
    expect(() => wire.handlers['error']!('temporary'), returnsNormally);
    wire.handlers['time_sync']!({'time': 17});
    wire.handlers['score_update']!({'p1': 2, 'p2': 1});
    expect(await time, {'time': 17});
    expect(await score, {'p1': 2, 'p2': 1});
  });
}
