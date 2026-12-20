// DSH Web for this computer on desktop. The Windows build has no embedded
// WebView, so the host's managed DSH Web opens in the system browser. The
// host address and launch token are read fresh on every open: `dsh web`
// may restart on another port.

import 'dart:async';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../desktop/local_computer.dart';
import '../../desktop/this_computer.dart';
import '../../l10n/l10n.dart';
import '../common/empty_view.dart';
import '../common/progress_halo.dart';
import '../shell/page_frame.dart';
import '../theme/app_icons.dart';

enum DesktopDshWebFailure { hostUnavailable, engineMissing, engineNotStarted, browserUnavailable }

class DesktopDshWebException implements Exception {
  const DesktopDshWebException(this.failure);

  final DesktopDshWebFailure failure;
}

/// The running DSH Web of this computer, starting the engine when it is
/// installed but stopped. [onStarting] runs before that start.
Future<Uri> desktopDshWebUri(WidgetRef ref, {void Function()? onStarting}) async {
  final controller = ref.read(thisComputerProvider.notifier);
  final connection = controller is LocalComputerController ? controller.connection : null;
  if (connection == null) {
    throw const DesktopDshWebException(DesktopDshWebFailure.hostUnavailable);
  }
  final DshOnComputer dsh;
  try {
    var found = await connection.dshOnComputer();
    if (!found.installed) {
      throw const DesktopDshWebException(DesktopDshWebFailure.engineMissing);
    }
    if (!found.usable) {
      onStarting?.call();
      found = await connection.startDshOnComputer();
    }
    dsh = found;
  } on DesktopDshWebException {
    rethrow;
  } on DshException {
    throw const DesktopDshWebException(DesktopDshWebFailure.engineNotStarted);
  }
  final port = dsh.port;
  final token = dsh.token;
  if (!dsh.usable || port == null || token == null) {
    throw const DesktopDshWebException(DesktopDshWebFailure.engineNotStarted);
  }
  return Uri(scheme: 'http', host: '127.0.0.1', port: port, path: '/', queryParameters: {'token': token});
}

String desktopDshWebFailureText(L10n l10n, DesktopDshWebFailure failure) => switch (failure) {
  DesktopDshWebFailure.hostUnavailable => l10n.webConnectHostFirst(l10n.desktopThisComputer),
  DesktopDshWebFailure.engineMissing => l10n.webEngineNotRunning,
  DesktopDshWebFailure.engineNotStarted => l10n.webEngineStartFailed,
  DesktopDshWebFailure.browserUnavailable => l10n.webBrowserUnavailable,
};

Future<bool> _openInBrowser(Uri uri) async {
  try {
    return await launchUrl(uri, mode: LaunchMode.externalApplication);
  } on Object {
    return false;
  }
}

/// Opens this computer's DSH Web from the native interface without leaving it.
Future<void> openDesktopDshWeb(BuildContext context, WidgetRef ref) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  final l10n = appL10n;
  void tell(String message) {
    if (messenger?.mounted ?? false) messenger!.showSnackBar(SnackBar(content: Text(message)));
  }

  try {
    final uri = await desktopDshWebUri(ref, onStarting: () => tell(l10n.webEngineStarting));
    if (!await _openInBrowser(uri)) tell(l10n.webBrowserUnavailable);
  } on DesktopDshWebException catch (error) {
    tell(desktopDshWebFailureText(l10n, error.failure));
  } on Object {
    tell(l10n.webCheckConnection);
  }
}

/// 网页模式's desktop home. There is no in-app page to host here, so the
/// system browser is opened once the computer is ready, with a way back in.
class DesktopWebHome extends ConsumerStatefulWidget {
  const DesktopWebHome({super.key, required this.handle});

  final Widget Function(double size) handle;

  @override
  ConsumerState<DesktopWebHome> createState() => _DesktopWebHomeState();
}

class _DesktopWebHomeState extends ConsumerState<DesktopWebHome> {
  bool _autoOpened = false;
  bool _opening = false;
  bool _opened = false;
  String? _error;

  Future<void> _open() async {
    if (_opening) return;
    setState(() {
      _opening = true;
      _error = null;
    });
    String? failure;
    try {
      final uri = await desktopDshWebUri(ref);
      if (!await _openInBrowser(uri)) failure = appL10n.webBrowserUnavailable;
    } on DesktopDshWebException catch (error) {
      failure = desktopDshWebFailureText(appL10n, error.failure);
    } on Object {
      failure = appL10n.webCheckConnection;
    }
    if (!mounted) return;
    setState(() {
      _opening = false;
      _opened = failure == null;
      _error = failure;
    });
  }

  @override
  Widget build(BuildContext context) {
    final computer = ref.watch(thisComputerProvider);
    final l10n = context.l10n;
    if (!_autoOpened && computer.phase == ThisComputerPhase.ready) {
      _autoOpened = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_open());
      });
    }
    final starting = _opening || computer.phase == ThisComputerPhase.starting;
    final hostFailed = !starting && computer.phase == ThisComputerPhase.failed;
    final problem =
        _error ?? (hostFailed ? desktopDshWebFailureText(l10n, DesktopDshWebFailure.hostUnavailable) : null);
    final Widget body;
    if (starting) {
      body = EmptyView(
        art: const ProgressHalo(size: 96, strokeWidth: 3),
        title: l10n.webEngineStarting,
        message: l10n.webStartingSoon,
      );
    } else if (problem != null) {
      body = EmptyView(
        icon: AppIcons.error,
        title: l10n.webHostUnavailable,
        message: problem,
        actionLabel: hostFailed ? l10n.webRestart : l10n.webReopen,
        onAction: hostFailed ? () => unawaited(ref.read(thisComputerProvider.notifier).retry()) : _open,
      );
    } else {
      body = EmptyView(
        icon: AppIcons.webApp,
        title: l10n.webOpenInBrowser,
        message: l10n.webDesktopInBrowser,
        actionLabel: _opened ? l10n.webReopen : l10n.webOpenInBrowser,
        onAction: _open,
      );
    }
    return AppPage(
      title: l10n.webTitle,
      showLargeTitle: false,
      actions: [widget.handle(44)],
      slivers: [
        SliverFillRemaining(
          hasScrollBody: false,
          child: Padding(
            padding: const EdgeInsets.only(bottom: 80),
            child: Center(child: body),
          ),
        ),
      ],
    );
  }
}
