import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:mattermost_flutter/src/data/platform/linux_sso_browser_gateway.dart';
import 'package:mattermost_flutter/src/domain/models/sso_browser_result.dart';
import 'package:mattermost_flutter/src/domain/models/sso_provider.dart';

// Runs the real Linux method channel, GTK window and WebKit cookie manager.
// All pages and fake credentials come from loopback servers owned by this test.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  late HttpServer server;
  late Future<void> serving;
  late Uri serverUrl;
  late LinuxSsoBrowserGateway gateway;
  late void Function(HttpRequest) respond;
  late Completer<void> requested;

  Future<void> serve(HttpServer source) async {
    await for (final request in source) {
      respond(request);
      await request.response.close();
      if (!requested.isCompleted) requested.complete();
    }
  }

  Future<SsoBrowserResult> authenticate() => gateway
      .authenticate(serverUrl: serverUrl, provider: SsoProvider.openId)
      .timeout(const Duration(seconds: 20));

  void expectFailure(SsoBrowserResult result, SsoBrowserFailureKind kind) {
    expect(
      result,
      isA<SsoBrowserFailure>().having((failure) => failure.kind, 'kind', kind),
    );
  }

  setUp(() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    serverUrl = Uri.parse('http://127.0.0.1:${server.port}/mattermost');
    gateway = LinuxSsoBrowserGateway();
    requested = Completer<void>();
    respond = (request) {
      request.response.headers.contentType = ContentType.html;
      request.response.write('<!doctype html><title>Test sign-in</title>');
    };
    serving = serve(server);
  });

  tearDown(() async {
    await gateway.cancel();
    await server.close(force: true);
    await serving;
  });

  Future<void> showApp(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.expand());
    await tester.pumpAndSettle();
  }

  testWidgets('reads an HttpOnly cookie and starts the next attempt empty', (
    tester,
  ) async {
    await showApp(tester);
    respond = (request) {
      if (request.uri.path.endsWith('mobile_login')) {
        request.response.statusCode = HttpStatus.found;
        request.response.headers.set(
          HttpHeaders.locationHeader,
          '/mattermost/complete',
        );
        request.response.cookies.add(
          Cookie('MMAUTHTOKEN', 'linux-sso-test-token')
            ..httpOnly = true
            ..path = '/mattermost',
        );
      } else {
        request.response.headers.contentType = ContentType.html;
        request.response.write('<!doctype html><title>Signed in</title>');
      }
    };
    await tester.runAsync(() async {
      expect(
        await authenticate(),
        isA<SsoBrowserSuccess>().having(
          (success) => success.sessionToken,
          'token',
          'linux-sso-test-token',
        ),
      );
      // A new attempt has no cookie even though the previous attempt signed in.
      respond = (request) {
        request.response.headers.contentType = ContentType.html;
        request.response.write('<!doctype html><title>No session</title>');
      };
      expectFailure(await authenticate(), SsoBrowserFailureKind.tokenMissing);
    });
  });

  testWidgets('cancels the browser window and can retry', (tester) async {
    await showApp(tester);
    await tester.runAsync(() async {
      final pending = authenticate();
      await requested.future.timeout(const Duration(seconds: 15));
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await gateway.cancel();
      expectFailure(await pending, SsoBrowserFailureKind.cancelled);
      expectFailure(await authenticate(), SsoBrowserFailureKind.tokenMissing);
    });
  });

  testWidgets('superseding an attempt closes the old window', (tester) async {
    await showApp(tester);
    await tester.runAsync(() async {
      final first = authenticate();
      await requested.future.timeout(const Duration(seconds: 15));
      final second = authenticate();
      expectFailure(await first, SsoBrowserFailureKind.cancelled);
      expectFailure(await second, SsoBrowserFailureKind.tokenMissing);
    });
  });

  testWidgets('blocks an unsafe redirect', (tester) async {
    await showApp(tester);
    respond = (request) {
      request.response.statusCode = HttpStatus.found;
      request.response.headers.set(
        HttpHeaders.locationHeader,
        'http://example.invalid/',
      );
    };
    await tester.runAsync(() async {
      expectFailure(
        await authenticate(),
        SsoBrowserFailureKind.unsafeNavigation,
      );
    });
  });

  testWidgets('reports main-frame HTTP errors', (tester) async {
    await showApp(tester);
    respond = (request) =>
        request.response.statusCode = HttpStatus.internalServerError;
    await tester.runAsync(() async {
      expectFailure(await authenticate(), SsoBrowserFailureKind.loadingFailed);
    });
  });

  testWidgets('rejects a cookie from outside the deployment path', (
    tester,
  ) async {
    await showApp(tester);
    final outsidePathLoaded = Completer<void>();
    respond = (request) {
      if (request.uri.path.endsWith('mobile_login')) {
        request.response.statusCode = HttpStatus.found;
        request.response.headers.set(
          HttpHeaders.locationHeader,
          '/identity-provider',
        );
      } else {
        request.response.headers.contentType = ContentType.html;
        request.response.cookies.add(
          Cookie('MMAUTHTOKEN', 'untrusted-test-token')
            ..httpOnly = true
            ..path = '/',
        );
        request.response.write(
          '<!doctype html><title>Identity provider</title>',
        );
        if (!outsidePathLoaded.isCompleted) outsidePathLoaded.complete();
      }
    };
    await tester.runAsync(() async {
      final pending = authenticate();
      await outsidePathLoaded.future.timeout(const Duration(seconds: 15));
      // Give WebKit time to finish loading and reject this as a return page.
      await Future<void>.delayed(const Duration(seconds: 1));
      await gateway.cancel();
      expectFailure(await pending, SsoBrowserFailureKind.cancelled);
    });
  });

  testWidgets('does not read a cookie before returning from another origin', (
    tester,
  ) async {
    await showApp(tester);
    await tester.runAsync(() async {
      final identityProvider = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      final servingIdentityProvider = serve(identityProvider);
      final identityPageLoaded = Completer<void>();
      respond = (request) {
        if (request.uri.path.endsWith('mobile_login')) {
          request.response.statusCode = HttpStatus.found;
          request.response.headers.set(
            HttpHeaders.locationHeader,
            'http://127.0.0.1:${identityProvider.port}/mattermost/identity',
          );
        } else {
          request.response.headers.contentType = ContentType.html;
          // Cookies are scoped by host, not port. The origin return check must
          // reject this page even though its cookie applies to the server.
          request.response.cookies.add(
            Cookie('MMAUTHTOKEN', 'identity-test-token')
              ..httpOnly = true
              ..path = '/',
          );
          request.response.write(
            '<!doctype html><title>Identity provider</title>',
          );
          if (!identityPageLoaded.isCompleted) identityPageLoaded.complete();
        }
      };
      try {
        final pending = authenticate();
        await identityPageLoaded.future.timeout(const Duration(seconds: 15));
        await Future<void>.delayed(const Duration(seconds: 1));
        await gateway.cancel();
        expectFailure(await pending, SsoBrowserFailureKind.cancelled);
      } finally {
        await identityProvider.close(force: true);
        await servingIdentityProvider;
      }
    });
  });
}
