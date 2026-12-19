import 'dart:async';

import 'package:dsh_remote/dsh_remote.dart';
import 'package:test/test.dart';

import 'support/fake_remote.dart';

const _fastMux = MuxOptions(readyTimeout: Duration(seconds: 3), retryCaps: [Duration(milliseconds: 30)]);

void main() {
  late FakeRemoteServer server;
  late FakeRemoteHost hostA;
  late FakeRemoteHost hostB;
  late MemorySecretStore secrets;
  late RemoteAccount account;
  late RemoteHost targetA;
  late RemoteHost targetB;

  setUp(() async {
    server = await FakeRemoteServer.start();
    hostA = await FakeRemoteHost.start(server, name: 'Alpha');
    hostB = await FakeRemoteHost.start(server, name: 'Beta');
    hostA.handlers['session/list'] = (_) => {
      'ok': true,
      'value': {
        'items': [
          {'sessionId': 'alpha-1', 'title': 'On Alpha', 'createdAt': 1786000000000, 'updatedAt': 1786000000000},
        ],
      },
    };
    hostB.handlers['session/list'] = (_) => {
      'ok': true,
      'value': {
        'items': [
          {'sessionId': 'beta-1', 'title': 'On Beta', 'createdAt': 1786000000000, 'updatedAt': 1786000000000},
        ],
      },
    };
    secrets = MemorySecretStore();
    account = RemoteAccount(secrets: secrets, serverUrl: server.url);
    await account.loginWithPassword(FakeRemoteServer.account, FakeRemoteServer.password);
    final hosts = await account.listHosts();
    targetA = hosts.singleWhere((h) => h.id == hostA.deviceId);
    targetB = hosts.singleWhere((h) => h.id == hostB.deviceId);
  });

  tearDown(() async {
    expect(server.protocolErrors, isEmpty);
    await account.close();
    await hostB.close();
    await hostA.close();
    await server.close();
  });

  test('two distinct hosts stay live simultaneously and close independently', () async {
    final clientA = await account.connectHost(targetA, muxOptions: _fastMux);
    final clientB = await account.connectHost(targetB, muxOptions: _fastMux);

    expect(clientA.mux.state, DshConnectionState.connected);
    expect(clientB.mux.state, DshConnectionState.connected);
    expect(account.clientForHost(targetA.id), same(clientA));
    expect(account.clientForHost(targetB.id), same(clientB));
    expect(account.activeClient, same(clientB));
    expect(account.connectionStateFor(targetA.id)?.phase, RemoteConnectionPhase.connected);
    expect(account.connectionStateFor(targetB.id)?.phase, RemoteConnectionPhase.connected);
    expect(account.connectionState?.hostId, targetB.id);

    // Concurrent RPCs route to their respective hosts without interference.
    final results = await Future.wait([clientA.listSessions(), clientB.listSessions()]);
    expect(results[0].single.sessionId, 'alpha-1');
    expect(results[1].single.sessionId, 'beta-1');

    // Disconnecting Host B leaves Host A healthy and promotes Host A to activeClient.
    await account.disconnectHost(targetB.id);
    expect(clientB.mux.state, DshConnectionState.closed);
    expect(clientA.mux.state, DshConnectionState.connected);
    expect(account.clientForHost(targetB.id), isNull);
    expect(account.connectionStateFor(targetB.id), isNull);
    expect(account.clientForHost(targetA.id), same(clientA));
    expect(account.activeClient, same(clientA));
    expect((await clientA.listSessions()).single.sessionId, 'alpha-1');

    // Closing Host A directly clears the remaining entry.
    await clientA.close();
    await _eventually(() => account.clientForHost(targetA.id) == null);
    expect(account.activeClient, isNull);
  });

  test('concurrent connectHost calls for distinct hosts both succeed', () async {
    final clients = await Future.wait([
      account.connectHost(targetA, muxOptions: _fastMux),
      account.connectHost(targetB, muxOptions: _fastMux),
    ]);
    expect(clients[0].mux.state, DshConnectionState.connected);
    expect(clients[1].mux.state, DshConnectionState.connected);
    expect((await clients[0].listSessions()).single.sessionId, 'alpha-1');
    expect((await clients[1].listSessions()).single.sessionId, 'beta-1');
  });

  test('reconnecting the same host replaces only that host and keeps the other open', () async {
    final clientA1 = await account.connectHost(targetA, muxOptions: _fastMux);
    final clientB = await account.connectHost(targetB, muxOptions: _fastMux);

    final clientA2 = await account.connectHost(targetA, muxOptions: _fastMux);
    expect(clientA1.mux.state, DshConnectionState.closed);
    expect(clientA2.mux.state, DshConnectionState.connected);
    expect(clientB.mux.state, DshConnectionState.connected);
    expect(account.clientForHost(targetA.id), same(clientA2));
    expect(account.clientForHost(targetB.id), same(clientB));
    expect(account.activeClient, same(clientA2));
    expect((await clientA2.listSessions()).single.sessionId, 'alpha-1');
    expect((await clientB.listSessions()).single.sessionId, 'beta-1');
  });

  for (final action in ['logout', 'close']) {
    test('$action closes all concurrent host connections', () async {
      final clientA = await account.connectHost(targetA, muxOptions: _fastMux);
      final clientB = await account.connectHost(targetB, muxOptions: _fastMux);

      if (action == 'logout') {
        await account.logout();
      } else {
        await account.close();
      }

      expect(clientA.mux.state, DshConnectionState.closed);
      expect(clientB.mux.state, DshConnectionState.closed);
      expect(account.activeClient, isNull);
      expect(account.clientForHost(targetA.id), isNull);
      expect(account.clientForHost(targetB.id), isNull);
    });
  }
}

Future<void> _eventually(bool Function() condition, {Duration timeout = const Duration(seconds: 5)}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) fail('condition not met within $timeout');
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}
