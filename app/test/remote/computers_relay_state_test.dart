// PairedComputer relay serialization and per-computer SecretStore relay token lifecycle:
// saved on pair, never stored in SharedPreferences, loaded on dial, deleted on remove.

import 'dart:async';
import 'dart:convert';

import 'package:dsh_app/remote/secret_store.dart';
import 'package:dsh_app/state/computers_state.dart';
import 'package:dsh_app/state/hosts_state.dart';
import 'package:dsh_remote/dsh_remote.dart' hide MemorySecretStore, SecretStore;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeGatewaySession implements GatewaySession {
  _FakeGatewaySession(this.host);

  @override
  final GatewayHostInfo host;

  final _done = Completer<void>();
  bool _closed = false;

  @override
  bool get closed => _closed;

  @override
  Future<void> get done => _done.future;

  @override
  Stream<GatewayStream> get incoming => const Stream.empty();

  @override
  GatewayStream open(String service) => throw UnimplementedError();

  @override
  Future<void> close() async {
    _closed = true;
    if (!_done.isCompleted) _done.complete();
  }
}

class _RecordingDialer extends GatewayDialer {
  _RecordingDialer({
    required super.identity,
    required super.name,
    required super.platform,
    required this.onDial,
  });

  final Future<GatewaySession> Function(GatewayTarget target, String? pair) onDial;

  @override
  Future<GatewaySession> dial(
    GatewayTarget target, {
    String? pair,
    void Function(String address)? onAddress,
    void Function(GatewayPath path)? onPath,
  }) => onDial(target, pair);
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('PairedComputer serialization', () {
    final key = X25519KeyPair.generate().publicKeyBase64Url;

    test('round-trips optional canonical relay URL and never serializes secrets', () {
      final computer = PairedComputer(
        id: gatewayKeyHash(key),
        name: 'Office PC',
        key: key,
        addresses: const ['192.168.1.8:47120'],
        relay: 'https://relay.example.com/gw',
      );
      final json = computer.toJson();
      expect(json['relay'], 'https://relay.example.com/gw');
      expect(json.containsKey('relayToken'), isFalse);

      final decoded = PairedComputer.fromJson(json)!;
      expect(decoded.id, computer.id);
      expect(decoded.name, 'Office PC');
      expect(decoded.key, key);
      expect(decoded.addresses, ['192.168.1.8:47120']);
      expect(decoded.relay, 'https://relay.example.com/gw');
      expect(decoded.target.relay, 'https://relay.example.com/gw');
    });

    test('is backward compatible with legacy saved JSON without relay', () {
      final decoded = PairedComputer.fromJson({
        'name': 'Legacy PC',
        'key': key,
        'addresses': ['10.0.0.5:47120'],
      })!;
      expect(decoded.name, 'Legacy PC');
      expect(decoded.relay, isNull);
      expect(decoded.toJson().containsKey('relay'), isFalse);
    });

    test('ignores invalid persisted relay URL without discarding the computer', () {
      final decoded = PairedComputer.fromJson({
        'name': 'Fallback PC',
        'key': key,
        'addresses': ['10.0.0.5:47120'],
        'relay': 'http://public.example.com',
      })!;
      expect(decoded.name, 'Fallback PC');
      expect(decoded.relay, isNull);
    });
  });

  group('ComputersController relay token lifecycle', () {
    test('saves relay token in SecretStore only, loads it on dial, and deletes it on remove', () async {
      final secrets = MemorySecretStore();
      final dialedTargets = <({GatewayTarget target, String? pair})>[];
      final hostKey = X25519KeyPair.generate().publicKeyBase64Url;
      final hostId = gatewayKeyHash(hostKey);
      const relayUrl = 'https://relay.example.com/dsh';
      const secretToken = 'super-secret-relay-token';

      final container = ProviderContainer(
        overrides: [
          secretStoreProvider.overrideWithValue(secrets),
          gatewayDeviceProvider.overrideWithValue((name: 'Phone', platform: 'android')),
          gatewayDialerFactoryProvider.overrideWithValue(
            (identity, device) => _RecordingDialer(
              identity: identity,
              name: device.name,
              platform: device.platform,
              onDial: (target, pair) async {
                dialedTargets.add((target: target, pair: pair));
                return _FakeGatewaySession(
                  GatewayHostInfo(
                    name: 'Studio PC',
                    id: hostId,
                    platform: 'windows',
                    version: '2.1.0',
                    token: 'host-http-token',
                  ),
                );
              },
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      final link = GatewayPairLink(
        key: hostKey,
        secret: 'c2VjcmV0',
        name: 'Studio PC',
        addresses: const [],
        relay: relayUrl,
      );

      final paired = await container.read(computersProvider.notifier).pair(link, relayToken: '  $secretToken  ');
      expect(paired.id, hostId);
      expect(paired.relay, relayUrl);
      expect(paired.addresses, isEmpty);

      // Pair passed canonical relay + trimmed token into GatewayTarget.
      expect(dialedTargets, hasLength(1));
      expect(dialedTargets.single.pair, 'c2VjcmV0');
      expect(dialedTargets.single.target.relay, relayUrl);
      expect(dialedTargets.single.target.relayToken, secretToken);

      // Token lives ONLY in SecretStore, never in SharedPreferences.
      expect(await secrets.read(ComputersController.relayTokenKey(hostId)), secretToken);
      final prefsRaw = (await SharedPreferences.getInstance()).getString(ComputersController.prefsKey)!;
      expect(prefsRaw, contains(relayUrl));
      expect(prefsRaw, isNot(contains(secretToken)));
      final savedList = jsonDecode(prefsRaw) as List<Object?>;
      expect((savedList.single! as Map<String, Object?>)['relay'], relayUrl);

      // Dial loads the saved relay token from SecretStore and passes it to GatewayDialer.
      final session = await container.read(computersProvider.notifier).dial(paired);
      await session.close();
      expect(dialedTargets, hasLength(2));
      expect(dialedTargets.last.pair, isNull);
      expect(dialedTargets.last.target.relay, relayUrl);
      expect(dialedTargets.last.target.relayToken, secretToken);

      // Removing the computer deletes the token from SecretStore.
      await container.read(computersProvider.notifier).remove(hostId);
      expect(container.read(computersProvider).computers, isEmpty);
      expect(await secrets.read(ComputersController.relayTokenKey(hostId)), isNull);
    });

    test('re-pairing without a relay clears any stale relay token in SecretStore', () async {
      final secrets = MemorySecretStore();
      final hostKey = X25519KeyPair.generate().publicKeyBase64Url;
      final hostId = gatewayKeyHash(hostKey);
      final container = ProviderContainer(
        overrides: [
          secretStoreProvider.overrideWithValue(secrets),
          gatewayDeviceProvider.overrideWithValue((name: 'Phone', platform: 'android')),
          gatewayDialerFactoryProvider.overrideWithValue(
            (identity, device) => _RecordingDialer(
              identity: identity,
              name: device.name,
              platform: device.platform,
              onDial: (target, pair) async => _FakeGatewaySession(
                GatewayHostInfo(
                  name: 'Studio PC',
                  id: hostId,
                  platform: 'windows',
                  version: '2.1.0',
                  token: 'host-http-token',
                ),
              ),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      await container.read(computersProvider.notifier).pair(
        GatewayPairLink(
          key: hostKey,
          secret: 'c2VjcmV0',
          name: 'Studio PC',
          relay: 'https://relay.example.com',
        ),
        relayToken: 'old-token',
      );
      expect(await secrets.read(ComputersController.relayTokenKey(hostId)), 'old-token');

      final repaired = await container.read(computersProvider.notifier).pair(
        GatewayPairLink(
          key: hostKey,
          secret: 'c2VjcmV0Mg',
          name: 'Studio PC',
          addresses: const ['192.168.1.9:47120'],
        ),
      );
      expect(repaired.relay, isNull);
      expect(await secrets.read(ComputersController.relayTokenKey(hostId)), isNull);
    });
  });
}
