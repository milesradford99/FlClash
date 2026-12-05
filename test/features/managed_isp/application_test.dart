import 'package:fl_clash/features/managed_isp/application.dart';
import 'package:fl_clash/features/managed_isp/profile.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('an app bundle matches its executable and helpers only', () {
    const app = ManagedIspApplication(
      name: 'Antigravity',
      path: '/Applications/Antigravity.app',
      bundle: true,
    );
    expect(
      app.matches('/Applications/Antigravity.app/Contents/MacOS/Antigravity'),
      isTrue,
    );
    expect(
      app.matches(
        '/Applications/Antigravity.app/Contents/Resources/bin/language_server',
      ),
      isTrue,
    );
    expect(
      app.matches(
        '/Applications/Antigravity.app.backup/Contents/MacOS/Antigravity',
      ),
      isFalse,
    );
    expect(app.matches('/usr/local/bin/Antigravity'), isFalse);
    expect(app.rules.first, endsWith('(NETWORK,UDP)),REJECT'));
    expect(app.rules.last, endsWith('(NETWORK,TCP)),$sharedIspOutbound'));
  });

  test('direct routes match TCP and UDP and retain legacy settings', () {
    const app = ManagedIspApplication(
      name: 'Client',
      path: '/Applications/Client.app',
      bundle: true,
    );
    final direct = app.withRoute(ManagedIspRoute.direct);
    expect(direct.rules.single, endsWith('),$sharedDirectOutbound'));
    expect(direct.rules.single, isNot(contains('NETWORK')));
    expect(ManagedIspApplication.fromJson(direct.toJson()).route, direct.route);
    final legacy = app.toJson()..remove('route');
    expect(ManagedIspApplication.fromJson(legacy).route, ManagedIspRoute.isp);
    legacy['enabled'] = false;
    final disabled = ManagedIspApplication.fromJson(legacy);
    expect(disabled.route, ManagedIspRoute.subscription);
    expect(disabled.rules, isEmpty);
  });

  test(
    'an executable uses an exact path and safely encodes rule delimiters',
    () {
      const app = ManagedIspApplication(
        name: 'Client',
        path: '/opt/Client (Test), 1',
        bundle: false,
      );
      expect(app.matches(app.path), isTrue);
      expect(app.matches('${app.path}.backup'), isFalse);
      expect(
        app.rules.join(),
        contains(r'^/opt/Client\x20\x28Test\x29\x2c\x201\z'),
      );
      expect(
        ManagedIspApplication.fromJson(
          app.withRoute(ManagedIspRoute.subscription).toJson(),
        ).enabled,
        isFalse,
      );
    },
  );
}
