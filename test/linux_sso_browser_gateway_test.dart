import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mattermost_flutter/src/data/platform/linux_sso_browser_gateway.dart';
import 'package:mattermost_flutter/src/domain/models/sso_browser_result.dart';
import 'package:mattermost_flutter/src/domain/models/sso_provider.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('mattermost/linux_sso');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final server = Uri.parse('https://chat.example.com/mattermost');
  late LinuxSsoBrowserGateway gateway;
  late List<MethodCall> calls;
  late Future<Object?> Function(MethodCall) handler;

  Map<String, Object?> success({
    String returnUrl =
        'https://chat.example.com/mattermost/channels/town-square',
    String name = 'MMAUTHTOKEN',
    String token = 'test-session-token',
    String domain = 'chat.example.com',
    String path = '/mattermost',
  }) => <String, Object?>{
    'status': 'success',
    'returnUrl': returnUrl,
    'cookie': <String, String>{
      'name': name,
      'value': token,
      'domain': domain,
      'path': path,
    },
  };

  Future<SsoBrowserResult> authenticate() =>
      gateway.authenticate(serverUrl: server, provider: SsoProvider.openId);

  setUp(() {
    calls = <MethodCall>[];
    gateway = LinuxSsoBrowserGateway(channel: channel);
    handler = (_) async => success();
    messenger.setMockMethodCallHandler(channel, (call) {
      calls.add(call);
      return handler(call);
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test(
    'opens the native browser and accepts its scoped HttpOnly cookie',
    () async {
      final result = await authenticate();
      expect(
        result,
        isA<SsoBrowserSuccess>().having(
          (value) => value.sessionToken,
          'token',
          'test-session-token',
        ),
      );
      expect(calls.single.method, 'authenticate');
      expect(calls.single.arguments, <String, String>{
        'serverUrl': server.toString(),
        'startUrl':
            'https://chat.example.com/mattermost/oauth/openid/mobile_login',
      });
      await gateway.cancel();
      expect(calls, hasLength(1));
    },
  );

  test('rejects invalid servers before opening the browser', () async {
    final result = await gateway.authenticate(
      serverUrl: Uri.parse('file:///etc/passwd'),
      provider: SsoProvider.saml,
    );
    expect(
      result,
      isA<SsoBrowserFailure>().having(
        (value) => value.kind,
        'kind',
        SsoBrowserFailureKind.invalidServer,
      ),
    );
    expect(calls, isEmpty);
  });

  for (final url in <String>[
    'https://attacker.example/mattermost',
    'https://chat.example.com:444/mattermost',
    'https://chat.example.com/other',
    'https://chat.example.com/mattermost-evil',
    'http://chat.example.com/mattermost',
    'file:///mattermost',
  ]) {
    test('rejects a cookie returned from $url', () async {
      handler = (_) async => success(returnUrl: url);
      expect(
        await authenticate(),
        isA<SsoBrowserFailure>().having(
          (value) => value.kind,
          'kind',
          SsoBrowserFailureKind.unsafeNavigation,
        ),
      );
    });
  }

  for (final (label, cookie) in <(String, Map<String, Object?>)>[
    ('wrong name', success(name: 'OTHER')),
    ('empty token', success(token: '')),
    ('blank token', success(token: ' ')),
    ('oversized token', success(token: 'x' * 4097)),
    ('foreign domain', success(domain: 'attacker.example')),
    ('parent domain', success(domain: '.example.com')),
    ('different path', success(path: '/other')),
    (
      'missing cookie',
      <String, Object?>{'status': 'success', 'returnUrl': server.toString()},
    ),
  ]) {
    test('rejects session cookies with $label', () async {
      handler = (_) async => cookie;
      expect(
        await authenticate(),
        isA<SsoBrowserFailure>().having(
          (value) => value.kind,
          'kind',
          SsoBrowserFailureKind.tokenMissing,
        ),
      );
    });
  }

  for (final kind in SsoBrowserFailureKind.values) {
    test('preserves native ${kind.name} failures', () async {
      handler = (_) async => <String, String>{'status': kind.name};
      expect(
        await authenticate(),
        isA<SsoBrowserFailure>().having((value) => value.kind, 'kind', kind),
      );
    });
  }

  test('fails gracefully when the native adapter is missing', () async {
    messenger.setMockMethodCallHandler(channel, null);
    expect(
      await authenticate(),
      isA<SsoBrowserFailure>().having(
        (value) => value.kind,
        'kind',
        SsoBrowserFailureKind.browserUnavailable,
      ),
    );
  });

  test('maps native exceptions without exposing their message', () async {
    handler = (_) async =>
        throw PlatformException(code: 'failed', message: 'private');
    expect(
      await authenticate(),
      isA<SsoBrowserFailure>().having(
        (value) => value.kind,
        'kind',
        SsoBrowserFailureKind.loadingFailed,
      ),
    );
  });

  test(
    'cancellation waits for native cleanup and leaves the next attempt usable',
    () async {
      final pending = Completer<Object?>();
      handler = (call) async {
        if (call.method == 'cancel') {
          pending.complete(<String, String>{'status': 'cancelled'});
          return null;
        }
        return pending.future;
      };
      final attempt = authenticate();
      await gateway.cancel();
      expect(
        await attempt,
        isA<SsoBrowserFailure>().having(
          (value) => value.kind,
          'kind',
          SsoBrowserFailureKind.cancelled,
        ),
      );
      expect(calls.map((call) => call.method), <String>[
        'authenticate',
        'cancel',
      ]);
      handler = (_) async => success();
      expect(await authenticate(), isA<SsoBrowserSuccess>());
    },
  );

  test('an old completion does not detach a newer attempt', () async {
    final first = Completer<Object?>();
    final second = Completer<Object?>();
    var attempts = 0;
    handler = (call) async {
      if (call.method == 'cancel') {
        second.complete(<String, String>{'status': 'cancelled'});
        return null;
      }
      return ++attempts == 1 ? first.future : second.future;
    };
    final oldAttempt = authenticate();
    final newAttempt = authenticate();
    first.complete(<String, String>{'status': 'cancelled'});
    await oldAttempt;
    await gateway.cancel();
    expect(
      await newAttempt,
      isA<SsoBrowserFailure>().having(
        (value) => value.kind,
        'kind',
        SsoBrowserFailureKind.cancelled,
      ),
    );
  });
}
