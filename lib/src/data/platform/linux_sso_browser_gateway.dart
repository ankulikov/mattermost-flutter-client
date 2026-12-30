import 'package:flutter/services.dart';
import 'package:mattermost_flutter/src/data/platform/sso_browser_policy.dart';
import 'package:mattermost_flutter/src/domain/models/sso_browser_result.dart';
import 'package:mattermost_flutter/src/domain/models/sso_provider.dart';
import 'package:mattermost_flutter/src/domain/services/sso_browser_gateway.dart';

/// WebKitGTK owns the browser and its per-attempt, nonpersistent cookie store.
/// Only a native cookie read after returning to Mattermost can supply a token.
final class LinuxSsoBrowserGateway implements SsoBrowserGateway {
  LinuxSsoBrowserGateway({
    MethodChannel channel = const MethodChannel('mattermost/linux_sso'),
  }) : _channel = channel;

  final MethodChannel _channel;
  Future<SsoBrowserResult>? _active;

  @override
  Future<SsoBrowserResult> authenticate({
    required Uri serverUrl,
    required SsoProvider provider,
  }) {
    if (!SsoBrowserPolicy.isValidServerUrl(serverUrl)) {
      return Future.value(
        const SsoBrowserFailure(SsoBrowserFailureKind.invalidServer),
      );
    }
    final Future<SsoBrowserResult> attempt = _authenticate(serverUrl, provider);
    _active = attempt;
    return _completeAttempt(attempt);
  }

  Future<SsoBrowserResult> _completeAttempt(
    Future<SsoBrowserResult> attempt,
  ) async {
    try {
      return await attempt;
    } finally {
      if (identical(_active, attempt)) _active = null;
    }
  }

  Future<SsoBrowserResult> _authenticate(
    Uri serverUrl,
    SsoProvider provider,
  ) async {
    try {
      final result = await _channel
          .invokeMapMethod<String, dynamic>('authenticate', <String, String>{
            'serverUrl': serverUrl.toString(),
            'startUrl': SsoBrowserPolicy.startUrl(
              serverUrl: serverUrl,
              provider: provider,
            ).toString(),
          });
      final dynamic status = result?['status'];
      if (status != 'success') {
        return SsoBrowserFailure(
          SsoBrowserFailureKind.values.firstWhere(
            (kind) => kind.name == status,
            orElse: () => SsoBrowserFailureKind.loadingFailed,
          ),
        );
      }
      final dynamic returnedUrl = result?['returnUrl'];
      final Uri? navigationUrl = returnedUrl is String
          ? Uri.tryParse(returnedUrl)
          : null;
      if (navigationUrl == null ||
          !SsoBrowserPolicy.isAllowedNavigation(navigationUrl) ||
          !SsoBrowserPolicy.isExpectedReturn(
            serverUrl: serverUrl,
            navigationUrl: navigationUrl,
          )) {
        return const SsoBrowserFailure(SsoBrowserFailureKind.unsafeNavigation);
      }
      final dynamic cookie = result?['cookie'];
      if (cookie is! Map ||
          cookie['name'] is! String ||
          cookie['value'] is! String ||
          cookie['domain'] is! String ||
          cookie['path'] is! String) {
        return const SsoBrowserFailure(SsoBrowserFailureKind.tokenMissing);
      }
      final String? token = SsoBrowserPolicy.sessionTokenFromCookies(
        serverUrl: serverUrl,
        cookies: <SsoBrowserCookie>[
          SsoBrowserCookie(
            name: cookie['name'] as String,
            value: cookie['value'] as String,
            domain: cookie['domain'] as String,
            path: cookie['path'] as String,
          ),
        ],
      );
      return token == null
          ? const SsoBrowserFailure(SsoBrowserFailureKind.tokenMissing)
          : SsoBrowserSuccess(token);
    } on MissingPluginException {
      return const SsoBrowserFailure(SsoBrowserFailureKind.browserUnavailable);
    } on PlatformException {
      // Platform messages can contain URLs or secrets; do not log them.
      return const SsoBrowserFailure(SsoBrowserFailureKind.loadingFailed);
    }
  }

  @override
  Future<void> cancel() async {
    final Future<SsoBrowserResult>? active = _active;
    if (active == null) return;
    try {
      await _channel.invokeMethod<void>('cancel');
      await active;
    } on MissingPluginException {
      // No native window exists when the runner does not have the adapter.
    } on PlatformException {
      // The repository still owns cancellation of the sign-in attempt.
    }
    if (identical(_active, active)) _active = null;
  }
}
