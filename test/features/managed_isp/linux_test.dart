import 'dart:convert';
import 'dart:io';

import 'package:fl_clash/features/managed_isp/application.dart';
import 'package:fl_clash/features/managed_isp/linux.dart';
import 'package:fl_clash/features/managed_isp/linux_programs.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

const _elf = [0x7f, 0x45, 0x4c, 0x46, 2, 1];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;

  setUp(() async {
    final temp = await Directory.systemTemp.createTemp('flclash-linux-isp');
    root = Directory(await temp.resolveSymbolicLinks());
  });
  tearDown(() => root.delete(recursive: true));

  Future<void> put(
    String path,
    List<int> bytes, {
    bool executable = true,
  }) async {
    final file = File('${root.path}$path');
    await file.parent.create(recursive: true);
    await file.writeAsBytes(bytes);
    if (executable) await Process.run('chmod', ['755', file.path]);
  }

  Matcher failsWith(String code) =>
      throwsA(isA<PlatformException>().having((e) => e.code, 'code', code));

  group('programs', () {
    LinuxPrograms programs() => LinuxPrograms(
      root: root.path,
      environment: {'HOME': '/home/u', 'PATH': '/usr/bin'},
    );

    test(
      'a launcher resolves to the directory its processes run from',
      () async {
        await put(
          '/opt/google/chrome/google-chrome',
          utf8.encode('#!/bin/bash\n'),
        );
        await Directory('${root.path}/usr/bin').create(recursive: true);
        await Link(
          '${root.path}/usr/bin/google-chrome',
        ).create('../../opt/google/chrome/google-chrome');
        final chrome = (await programs().resolve('/usr/bin/google-chrome'))!;
        expect(chrome.path, '/opt/google/chrome');
        expect(chrome.directory, isTrue);
        expect(chrome.matches('/opt/google/chrome/chrome'), isTrue);
        expect(chrome.matches('/opt/google/chrome-beta/chrome'), isFalse);

        await put('/usr/share/code/bin/code', utf8.encode('#!/bin/sh\n'));
        final code = (await programs().resolve('/usr/share/code/bin/code'))!;
        expect(code.path, '/usr/share/code');
      },
    );

    test('a snap matches every revision, also through a wrapper', () async {
      final snap = (await programs().resolve('/snap/bin/firefox'))!;
      expect(
        snap.matches('/snap/firefox/4173/usr/lib/firefox/firefox'),
        isTrue,
      );
      expect(snap.matches('/snap/firefox-esr/1/firefox'), isFalse);
      await put(
        '/usr/bin/firefox',
        utf8.encode('#!/bin/sh\nexec /snap/bin/firefox "\$@"\n'),
      );
      expect(
        (await programs().resolve('/usr/bin/firefox'))!.path,
        '/snap/firefox',
      );
    });

    test('a shared binary is exact and a shared script is refused', () async {
      await put('/usr/bin/curl', _elf);
      await put('/usr/bin/tool', utf8.encode('#!/usr/bin/python3\n'));
      await put('/usr/lib/x86_64-linux-gnu/helper', _elf);
      final curl = (await programs().resolve('/usr/bin/curl'))!;
      expect((curl.path, curl.directory), ('/usr/bin/curl', false));
      expect(await programs().resolve('/usr/bin/tool'), isNull);
      final helper = await programs().resolve(
        '/usr/lib/x86_64-linux-gnu/helper',
      );
      expect(helper!.directory, isFalse);
      expect(await programs().resolve('/usr/bin/absent'), isNull);
    });

    test('the application menu lists what can be matched', () async {
      await put('/usr/bin/curl', _elf);
      await put('/usr/bin/flatpak-wrapper', utf8.encode('#!/bin/sh\n'));
      Future<void> entry(String name, String body) => put(
        '/usr/share/applications/$name.desktop',
        utf8.encode(
          '[Desktop Entry]\nType=Application\n$body\n[Other]\nExec=x\n',
        ),
        executable: false,
      );
      await entry('curl', 'Name=Curl\nExec=curl %u');
      await entry(
        'fox',
        'Name=Fox\nExec=env HINT=/a.desktop /snap/bin/firefox %u',
      );
      await entry('hidden', 'Name=Hidden\nNoDisplay=true\nExec=curl');
      await entry('flat', 'Name=Flat\nExec=/usr/bin/flatpak-wrapper run x');
      final apps = await programs().installed();
      expect([for (final app in apps) app.name], ['Curl', 'Fox']);
      final restored = ManagedIspApplication.fromJson(apps.last.toJson());
      expect((restored.path, restored.directory), ('/snap/firefox', true));
      expect(restored.rules.join(), contains(r'^/snap/firefox/)'));
    });
  });

  group('platform', () {
    late List<List<String>> launched;
    late List<List<String>> elevated;
    late LinuxManagedIsp isp;

    setUp(() async {
      launched = [];
      elevated = [];
      await put('/chrome', _elf);
      isp = LinuxManagedIsp(
        dataDirectory: () async => p.join(root.path, 'data'),
        launch: (executable, arguments) async =>
            launched.add([executable, ...arguments]),
        elevate: (command) async {
          elevated.add(command);
          final result = await Process.run(command.first, command.sublist(1));
          return result.exitCode == 0;
        },
        chromePaths: ['${root.path}/chrome'],
        policyDirectory: '${root.path}/policies/managed',
        etc: '${root.path}/etc',
        environmentVariables: {'HOME': root.path},
      );
    });

    Future<String> mode(String path) async =>
        '${(await Process.run('stat', ['-c', '%a', path])).stdout}'.trim();

    test('credentials stay readable by their owner alone', () async {
      expect(await isp.load(7), isNull);
      await isp.save(7, {'host': 'isp.test', 'port': 1080});
      expect(await isp.load(7), {'host': 'isp.test', 'port': 1080});
      final directory = p.join(root.path, 'data', 'managed_isp', 'credentials');
      expect(await mode(directory), '700');
      expect(await mode(p.join(directory, '7.json')), '600');
      expect(await Directory(directory).list().length, 1);
      await isp.remove(7);
      expect(await isp.load(7), isNull);
    });

    test('a Chrome space keeps its own data and proxy', () async {
      await isp.saveChromeSpace(name: 'Work', route: ManagedIspRoute.direct);
      final spaces = (await isp.environment())['ispChromeSpaces'] as List;
      expect(spaces, hasLength(2));
      final id = (spaces.last as Map)['id'] as String;
      await isp.openIspChrome(id);
      await isp.openIspChrome(LinuxManagedIsp.defaultSpaceId);
      expect(
        launched.first,
        contains('--proxy-server=socks5://127.0.0.1:17891'),
      );
      expect(
        launched.last,
        contains('--proxy-server=socks5://127.0.0.1:17890'),
      );
      expect(launched.first[1], isNot(launched.last[1]));

      await expectLater(
        isp.saveChromeSpace(name: 'work', route: ManagedIspRoute.isp),
        failsWith('duplicateChromeSpace'),
      );
      final data = launched.first[1].split('=').last;
      await Link(p.join(data, 'SingletonLock')).create('my-host-$pid');
      await expectLater(
        isp.saveChromeSpace(id: id, name: 'Work', route: ManagedIspRoute.isp),
        failsWith('runningChromeSpace'),
      );
      await isp.saveChromeSpace(
        id: id,
        name: 'Renamed',
        route: ManagedIspRoute.direct,
      );
      await expectLater(
        isp.openIspChrome('../x'),
        failsWith('invalidChromeSpace'),
      );
    });

    test('installs the WebRTC policy once and reports it', () async {
      expect((await isp.environment())['webRtcForced'], isFalse);
      await isp.installWebRtcPolicy();
      final environment = await isp.environment();
      expect(environment['webRtcForced'], isTrue);
      expect(environment['webRtcValue'], 'disable_non_proxied_udp');
      await expectLater(isp.installWebRtcPolicy(), failsWith('policyConflict'));
      expect(elevated, hasLength(1));
    });

    test('reads the time zone and Chrome profiles', () async {
      await Directory('${root.path}/etc').create();
      await Link(
        '${root.path}/etc/localtime',
      ).create('/usr/share/zoneinfo/Asia/Shanghai');
      await put(
        '/.config/google-chrome/Local State',
        utf8.encode(
          json.encode({
            'profile': {
              'info_cache': {
                'Default': {'name': 'Me'},
                'Profile 1': {'name': 'Gone', 'is_omitted': true},
                '../x': {'name': 'Bad'},
              },
            },
          }),
        ),
        executable: false,
      );
      final environment = await isp.environment();
      expect(environment['timeZone'], 'Asia/Shanghai');
      expect(
        [for (final item in environment['chromeProfiles'] as List) item['id']],
        [LinuxManagedIsp.defaultSpaceId, 'Default'],
      );
    });
  }, skip: Platform.isLinux ? null : 'uses GNU coreutils and /proc');
}
