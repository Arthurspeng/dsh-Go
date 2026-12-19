// Same-key device unification between paired Gateway computers and DSH Remote
// hosts: both share the computer's 32-byte X25519 Noise static public key so
// one physical machine never appears twice across Mobile UI or Hive.

import '../remote/relay/relay_backend.dart';
import 'computers_state.dart';

/// Whether [computer] and [relayHost] carry the exact same non-empty 32-byte
/// base64url public key.
bool sameIdentityKey(PairedComputer computer, RelayHost relayHost) {
  final computerKey = computer.key.trim();
  final relayKey = relayHost.identityKey?.trim();
  return computerKey.isNotEmpty && relayKey != null && relayKey.isNotEmpty && relayKey == computerKey;
}

/// Returns the [RelayHost] sharing [computer]'s cryptographic identity key,
/// preferring an online entry if multiple descriptors ever share the key.
RelayHost? matchingRelayHost(PairedComputer computer, Iterable<RelayHost> relayHosts) {
  final key = computer.key.trim();
  if (key.isEmpty) return null;
  RelayHost? offlineMatch;
  for (final host in relayHosts) {
    final hostKey = host.identityKey?.trim();
    if (hostKey == null || hostKey != key) continue;
    if (host.online) return host;
    offlineMatch ??= host;
  }
  return offlineMatch;
}

/// Filters out any [RelayHost] whose `identityKey` already matches a
/// [PairedComputer], so unified computers render once with smart routing.
List<RelayHost> unmergedRelayHosts(List<RelayHost> relayHosts, List<PairedComputer> computers) {
  if (relayHosts.isEmpty || computers.isEmpty) return relayHosts;
  final keys = <String>{
    for (final computer in computers)
      if (computer.key.trim().isNotEmpty) computer.key.trim(),
  };
  if (keys.isEmpty) return relayHosts;
  return [
    for (final host in relayHosts)
      if (host.identityKey == null || !keys.contains(host.identityKey!.trim())) host,
  ];
}

/// Combined subtitle for a paired computer that may also be reachable over DSH Remote.
String? unifiedComputerSubtitle(PairedComputer computer, {RelayHost? matchingRelay}) {
  final primary = computer.addresses.firstOrNull ?? computer.relay;
  final hasRemote = matchingRelay != null && matchingRelay.online;
  if (primary != null && primary.isNotEmpty && hasRemote) return '$primary · DSH Remote';
  if (primary != null && primary.isNotEmpty) return primary;
  if (hasRemote) return 'DSH Remote';
  return null;
}
