import 'package:fl_clash/core/controller.dart';
import 'package:fl_clash/core/interface.dart';
import 'package:fl_clash/common/preferences.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/views/profiles/managed_isp_diagnostics.dart';
import 'package:fl_clash/views/profiles/managed_isp_routing.dart';
import 'package:fl_clash/features/managed_isp/application.dart';
import 'package:fl_clash/features/managed_isp/linux.dart';
import 'package:fl_clash/features/managed_isp/platform.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:prism_ui/switch.dart';

import '../../helpers/test_app.dart';
import '../../helpers/test_profiles.dart';
import '../../helpers/preferences.dart';

class _Core extends Mock implements CoreHandlerInterface {}

class _Linux extends Fake implements LinuxManagedIsp {
  @override
  Future<Map<String, dynamic>> environment() async => {
    'chromeInstalled': false,
  };

  @override
  Future<List<ManagedIspApplication>> installedApplications() async => const [
    ManagedIspApplication(
      name: 'Firefox',
      path: '/snap/firefox',
      bundle: false,
      directory: true,
    ),
  ];
}

void main() {
  testWidgets('routine setup hides probe fields until advanced is opened', (
    tester,
  ) async {
    await mockPreferences();
    const channel = MethodChannel('flclash/managed_isp');
    final calls = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      calls.add(call.method);
      if (call.method == 'environment') {
        return {
          'chromeInstalled': true,
          'chromeProfiles': <Object>[],
          'locale': 'en_US',
          'timeZone': 'America/Los_Angeles',
          'webRtcForced': false,
        };
      }
      return null;
    });
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      ),
    );
    final core = _Core();
    when(core.getIspStatus).thenAnswer((_) async => {'loaded': false});
    final target = Profile.normal(url: 'flclash-isp://901').copyWith(id: 902);

    await tester.pumpWidget(
      TestApp(
        locale: const Locale('en'),
        overrides: [
          coreHandlerProvider.overrideWithValue(CoreController.scoped(core)),
          profilesProvider.overrideWith(() => TestProfiles([target])),
        ],
        child: const ManagedIspDiagnostics(profileId: 902),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Chrome spaces'), findsNothing);
    expect(find.text('Authorized HTTPS endpoint'), findsNothing);
    expect(find.text('Advanced diagnostics'), findsOneWidget);
    expect(calls, ['environment']);

    await tester.tap(find.text('Link check settings'));
    await tester.pumpAndSettle();
    final sweep = find.byWidgetPredicate((widget) => widget is Switch);
    expect(tester.widget<Switch>(sweep).value, isFalse);
    expect(
      tester.widget<EditableText>(find.byType(EditableText)).controller.text,
      '120',
    );
    await tester.tap(sweep);
    await tester.enterText(find.byType(EditableText), '300');
    await tester.tap(find.byTooltip('Save'));
    await tester.pumpAndSettle();
    expect(await preferences.ispMonitorSettings(), (
      enabled: true,
      seconds: 300,
    ));
    expect(calls, ['environment']);

    await tester.tap(find.text('System policy not set · Settings'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
    expect(find.text('Open Chrome policy installer'), findsOneWidget);
    expect(calls, ['environment']);

    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(calls, ['environment']);

    await tester.tap(find.text('System policy not set · Settings'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
    await tester.tap(find.text('Confirm'));
    await tester.pumpAndSettle();
    expect(calls, [
      'environment',
      'openChromeProfile',
      'environmentShortcut',
      'environment',
    ]);
    expect(find.text('Awaiting confirmation in macOS'), findsOneWidget);

    await tester.ensureVisible(find.text('Advanced diagnostics'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Advanced diagnostics'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('Authorized HTTPS endpoint'),
      180,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('Authorized HTTPS endpoint'), findsOneWidget);
    expect(
      calls.where((method) => method == 'openChromeProfile'),
      hasLength(1),
    );
  });

  testWidgets('edits Chrome routes on a dedicated page and opens both exits', (
    tester,
  ) async {
    await mockPreferences();
    const channel = MethodChannel('flclash/managed_isp');
    const first = 'flclash-isp-chrome';
    const second = '2e169c76-1ced-4d24-bc78-54696784930e';
    final spaces = {first: (name: 'Chrome ISP', route: 'isp')};
    var ispReady = true;
    final launched = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      switch (call.method) {
        case 'environment':
          final entries = [
            for (final MapEntry(:key, :value) in spaces.entries)
              {'id': key, 'name': value.name, 'route': value.route},
          ];
          return {
            'chromeInstalled': true,
            'chromeProfiles': entries,
            'ispChromeSpaces': entries,
          };
        case 'saveIspChromeSpace':
          final args = Map<String, String>.from(call.arguments as Map);
          spaces[args['id'] ?? second] = (
            name: args['name']!,
            route: args['route']!,
          );
        case 'openIspChrome':
          launched.add(call.arguments as String);
      }
      return null;
    });
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      ),
    );
    final core = _Core();
    when(core.getIspStatus).thenAnswer(
      (_) async => {
        'loaded': true,
        'running': true,
        'rule_mode': true,
        'chrome_isp': ispReady,
        'chrome_direct': true,
        'tun_running': true,
      },
    );
    final target = Profile.normal(url: 'flclash-isp://901').copyWith(id: 902);
    await tester.pumpWidget(
      TestApp(
        locale: const Locale('en'),
        overrides: [
          coreHandlerProvider.overrideWithValue(CoreController.scoped(core)),
          profilesProvider.overrideWith(() => TestProfiles([target])),
          currentProfileIdProvider.overrideWithBuild((_, _) => target.id),
          isStartProvider.overrideWithValue(true),
          patchClashConfigProvider.overrideWithValue(
            const PatchClashConfig().copyWith.tun(enable: true),
          ),
        ],
        child: const ManagedIspRoutingPage(profileId: 902),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('New space'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(EditableText), 'Work');
    await tester.tap(find.text('Traffic route'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Local direct'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Save'));
    await tester.pumpAndSettle();
    expect(find.text('Work'), findsOneWidget);
    expect(launched, isEmpty);

    await tester.tap(find.text('Work'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(EditableText), 'Client');
    await tester.tap(find.byTooltip('Save'));
    await tester.pumpAndSettle();
    expect(spaces, {
      first: (name: 'Chrome ISP', route: 'isp'),
      second: (name: 'Client', route: 'direct'),
    });

    await tester.tap(find.text('Open').first);
    await tester.pumpAndSettle();
    ispReady = false;
    await tester.tap(find.text('Open').last);
    await tester.pumpAndSettle();
    expect(launched, [first, second]);
  });

  testWidgets(
    'picks a local app and switches between direct and subscription',
    (tester) async {
      await mockPreferences();
      const channel = MethodChannel('flclash/managed_isp');
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        call,
      ) async {
        if (call.method == 'environment') return {'chromeInstalled': false};
        expect(call.method, 'pickIspApplication');
        return {
          'name': 'Antigravity',
          'path': '/Applications/Antigravity.app',
          'bundle': true,
        };
      });
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          null,
        ),
      );
      final profile = Profile.normal(
        url: 'flclash-isp://901',
      ).copyWith(id: 902);
      await tester.pumpWidget(
        TestApp(
          locale: const Locale('en'),
          overrides: [
            profilesProvider.overrideWith(() => TestProfiles([profile])),
            currentProfileIdProvider.overrideWithBuild((_, _) => null),
            isStartProvider.overrideWithValue(false),
          ],
          child: ManagedIspRoutingPage(profileId: profile.id),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Add app'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Local direct'));
      await tester.pumpAndSettle();
      expect(find.text('Antigravity'), findsOneWidget);
      expect(find.text('Waiting for TUN'), findsOneWidget);
      expect(
        (await preferences.managedIspApplications(profile.id)).single.route,
        ManagedIspRoute.direct,
      );
      await tester.tap(find.text('Antigravity'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Follow subscription'));
      await tester.pumpAndSettle();
      expect(
        (await preferences.managedIspApplications(profile.id)).single.enabled,
        isFalse,
      );
    },
  );

  testWidgets('Linux picks from the installed applications', (tester) async {
    await mockPreferences();
    ManagedIspPlatform.linux = _Linux();
    addTearDown(() => ManagedIspPlatform.linux = null);
    final profile = Profile.normal(url: 'flclash-isp://901').copyWith(id: 902);
    await tester.pumpWidget(
      TestApp(
        locale: const Locale('en'),
        overrides: [
          profilesProvider.overrideWith(() => TestProfiles([profile])),
          currentProfileIdProvider.overrideWithBuild((_, _) => null),
          isStartProvider.overrideWithValue(false),
        ],
        child: ManagedIspRoutingPage(profileId: profile.id),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add app'));
    await tester.pumpAndSettle();
    expect(find.text('Choose an executable…'), findsOneWidget);
    await tester.tap(find.text('Firefox'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Fixed ISP'));
    await tester.pumpAndSettle();
    final saved = (await preferences.managedIspApplications(profile.id)).single;
    expect((saved.path, saved.directory), ('/snap/firefox', true));
    expect(saved.route, ManagedIspRoute.isp);
  });
}
