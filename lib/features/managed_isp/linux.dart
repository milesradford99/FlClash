import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:fl_clash/common/common.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import 'application.dart';
import 'linux_programs.dart';
import 'profile.dart';

typedef ProcessLauncher =
    Future<void> Function(String executable, List<String> arguments);

typedef _Space = ({String id, String name, ManagedIspRoute route});

/// The Linux half of `ManagedIspPlatform`: credentials, the Chrome spaces and
/// the system checks that the macOS runner implements in Swift.
class LinuxManagedIsp {
  LinuxManagedIsp({
    required this.dataDirectory,
    LinuxPrograms? programs,
    this.run = Process.run,
    this.launch = _launchDetached,
    this.elevate,
    this.chromePaths = const [
      '/opt/google/chrome/google-chrome',
      '/usr/bin/google-chrome-stable',
      '/usr/bin/google-chrome',
    ],
    this.policyDirectory = '/etc/opt/chrome/policies/managed',
    this.etc = '/etc',
    Map<String, String>? environmentVariables,
  }) : programs = programs ?? LinuxPrograms(),
       _env = environmentVariables ?? Platform.environment;

  static const defaultSpaceId = 'flclash-isp-chrome';
  static const _defaultSpace = (
    id: defaultSpaceId,
    name: 'Chrome ISP',
    route: ManagedIspRoute.isp,
  );
  static const _webRtcPolicy = 'WebRtcIPHandling';
  static const _webRtcValue = 'disable_non_proxied_udp';
  static const _policyFile = 'flclash-isp-webrtc.json';
  static final _spaceId = RegExp(
    r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
  );
  static final _chromeProfile = RegExp(r'^(Default|Profile [0-9]{1,8})$');
  static final _controls = RegExp(r'[\x00-\x1f\x7f]');

  final Future<String> Function() dataDirectory;
  final LinuxPrograms programs;
  final ProcessRunner run;
  final ProcessLauncher launch;
  final Future<bool> Function(List<String> command)? elevate;
  final List<String> chromePaths;
  final String policyDirectory;
  final String etc;
  final Map<String, String> _env;

  static Future<void> _launchDetached(
    String executable,
    List<String> arguments,
  ) async {
    await Process.start(executable, arguments, mode: ProcessStartMode.detached);
  }

  Never _fail(String code) => throw PlatformException(code: code);

  Future<String> _privateDirectory(String name) async {
    final path = p.join(await dataDirectory(), name);
    await Directory(path).create(recursive: true);
    await _check('chmod', ['700', path]);
    return path;
  }

  Future<void> _check(String executable, List<String> arguments) async {
    final result = await run(executable, arguments);
    if (result.exitCode != 0) _fail('managedIspError');
  }

  Future<File> _credentials(int id) async => File(
    p.join(await dataDirectory(), 'managed_isp', 'credentials', '$id.json'),
  );

  Future<Map<String, dynamic>?> load(int id) async {
    final file = await _credentials(id);
    if (!await file.exists()) return null;
    return json.decode(await file.readAsString()) as Map<String, dynamic>;
  }

  Future<void> save(int id, Map<String, Object?> data) async {
    await _privateDirectory(p.join('managed_isp', 'credentials'));
    await writePrivate((await _credentials(id)).path, json.encode(data));
  }

  Future<void> remove(int id) async => (await _credentials(id)).safeDelete();

  Future<void> writePrivate(String path, String content) async {
    final temp = File('$path.${DateTime.now().microsecondsSinceEpoch}.tmp');
    try {
      // The mode is set on the empty file, before the secrets reach it.
      await _check('install', ['-m', '600', '/dev/null', temp.path]);
      await temp.writeAsString(content, flush: true);
      await temp.rename(path);
    } finally {
      await temp.safeDelete();
    }
  }

  Future<List<ManagedIspApplication>> installedApplications() =>
      programs.installed();

  Future<ManagedIspApplication?> pickApplication() async {
    final selection = await picker.pickerFile(initialDirectory: '/usr/bin');
    final path = selection?.path;
    if (path == null) return null;
    final app = await programs.resolve(path);
    if (app == null) {
      throw MessageException(currentAppLocalizations.ispAppsUnsupported);
    }
    return app;
  }

  Future<String> _chrome() async {
    for (final path in chromePaths) {
      if (await File(path).exists()) return path;
    }
    _fail('chromeMissing');
  }

  Future<bool> get _chromeInstalled async {
    for (final path in chromePaths) {
      if (await File(path).exists()) return true;
    }
    return false;
  }

  Future<File> _catalog() async => File(
    p.join(await dataDirectory(), 'managed_isp', 'chrome', 'spaces.json'),
  );

  Future<List<_Space>> _spaces() async {
    final file = await _catalog();
    if (!await file.exists()) return const [_defaultSpace];
    final spaces = [
      for (final item in json.decode(await file.readAsString()) as List)
        if (item case {
          'id': final String id,
          'name': final String name,
          'route': final String route,
        })
          (
            id: id,
            name: name,
            route: route == ManagedIspRoute.direct.name
                ? ManagedIspRoute.direct
                : ManagedIspRoute.isp,
          ),
    ];
    final ids = {for (final space in spaces) space.id};
    if (spaces.firstOrNull?.id != defaultSpaceId ||
        ids.length != spaces.length ||
        !spaces.skip(1).every((space) => _spaceId.hasMatch(space.id))) {
      _fail('invalidChromeSpace');
    }
    return spaces;
  }

  Future<String> _spaceDirectory(String id) async =>
      p.join(await dataDirectory(), 'managed_isp', 'chrome', id);

  Future<void> saveChromeSpace({
    String? id,
    required String name,
    required ManagedIspRoute route,
  }) async {
    final label = name.trim();
    if (label.isEmpty || label.length > 80 || _controls.hasMatch(label)) {
      _fail('invalidChromeSpace');
    }
    final spaces = [...await _spaces()];
    if (spaces.any(
      (space) =>
          space.id != id && space.name.toLowerCase() == label.toLowerCase(),
    )) {
      _fail('duplicateChromeSpace');
    }
    if (id == null) {
      spaces.add((id: _newSpaceId(), name: label, route: route));
    } else {
      final index = spaces.indexWhere((space) => space.id == id);
      if (index < 0) _fail('invalidChromeSpace');
      if (route != spaces[index].route &&
          await _isRunning(await _spaceDirectory(id))) {
        _fail('runningChromeSpace');
      }
      spaces[index] = (id: id, name: label, route: route);
    }
    await _privateDirectory(p.join('managed_isp', 'chrome'));
    await writePrivate(
      (await _catalog()).path,
      json.encode([for (final space in spaces) _spaceJson(space)]),
    );
  }

  static String _newSpaceId() {
    final random = File('/proc/sys/kernel/random/uuid');
    return random.readAsStringSync().trim();
  }

  static Map<String, String> _spaceJson(_Space space) => {
    'id': space.id,
    'name': space.name,
    'route': space.route.name,
  };

  /// Chrome's own lock is a symlink to `<host>-<pid>`.
  Future<bool> _isRunning(String directory) async {
    try {
      final target = await Link(p.join(directory, 'SingletonLock')).target();
      final pid = int.tryParse(target.split('-').last);
      return pid != null && await Directory('/proc/$pid').exists();
    } on FileSystemException {
      return false;
    }
  }

  Future<List<String>?> _spaceArguments(String id) async {
    final space = (await _spaces()).where((item) => item.id == id).firstOrNull;
    if (space == null) return null;
    final directory = await _privateDirectory(
      p.join('managed_isp', 'chrome', id),
    );
    final port = space.route == ManagedIspRoute.direct
        ? managedDirectLocalPort
        : managedIspLocalPort;
    return [
      '--user-data-dir=$directory',
      '--profile-directory=Default',
      '--no-first-run',
      '--proxy-server=socks5://127.0.0.1:$port',
      '--force-webrtc-ip-handling-policy=$_webRtcValue',
    ];
  }

  Future<void> openIspChrome(String id) async {
    final arguments = await _spaceArguments(id);
    if (arguments == null) _fail('invalidChromeSpace');
    await _open(arguments, 'about:blank');
  }

  Future<void> _open(List<String> arguments, String target) async {
    final chrome = await _chrome();
    try {
      await launch(chrome, [...arguments, target]);
    } on ProcessException {
      _fail('chromeLaunchFailed');
    }
  }

  Future<void> _openIn(String? directory, String target) async {
    if (directory == null) return _open(const [], target);
    final space = await _spaceArguments(directory);
    if (space != null) return _open(space, target);
    if (!_chromeProfile.hasMatch(directory)) _fail('invalidShortcut');
    await _open(['--profile-directory=$directory'], target);
  }

  Future<void> openBrowserProbe(String html, String directory) async {
    final folder = await _privateDirectory('managed_isp');
    final file = File(p.join(folder, 'browser-check.html'));
    await writePrivate(file.path, html);
    await _openIn(directory, file.uri.toString());
  }

  static const _settings = <String, List<List<String>>>{
    'locale': [
      ['gnome-control-center', 'system', 'region'],
      ['kcmshell6', 'kcm_regionandlang'],
    ],
    'timeZone': [
      ['gnome-control-center', 'system', 'datetime'],
      ['kcmshell6', 'kcm_clock'],
    ],
  };

  static const _pages = {
    'version': 'chrome://version/',
    'policy': 'chrome://policy/',
    'security': 'chrome://settings/security',
    'languages': 'chrome://settings/languages',
    'picker': 'chrome://profile-picker/',
  };

  Future<void> openShortcut(String kind, {String? directory}) async {
    // macOS confirms an installed policy in its settings; here it is in force.
    if (kind == 'profiles') return;
    if (_pages[kind] case final page?) return _openIn(directory, page);
    for (final [executable, ...arguments]
        in _settings[kind] ?? const <List<String>>[]) {
      try {
        return await launch(executable, arguments);
      } on ProcessException {
        continue;
      }
    }
    _fail('invalidShortcut');
  }

  Future<void> installWebRtcPolicy() async {
    if ((await _policies()).containsKey(_webRtcPolicy)) {
      _fail('policyConflict');
    }
    final folder = await _privateDirectory('managed_isp');
    final staged = File(p.join(folder, _policyFile));
    await staged.writeAsString(json.encode({_webRtcPolicy: _webRtcValue}));
    try {
      final installed = await (elevate ?? linuxElevation.elevate)([
        'install',
        '-D',
        '-m',
        '644',
        staged.path,
        p.join(policyDirectory, _policyFile),
      ]);
      if (!installed) _fail('policyRejected');
    } finally {
      await staged.safeDelete();
    }
  }

  Future<Map<String, dynamic>> _policies() async {
    final merged = <String, dynamic>{};
    final directory = Directory(policyDirectory);
    if (!await directory.exists()) return merged;
    final files = await directory
        .list()
        .where((entry) => entry.path.endsWith('.json'))
        .toList();
    files.sort((a, b) => a.path.compareTo(b.path));
    for (final file in files) {
      try {
        final policy = json.decode(await File(file.path).readAsString());
        if (policy is Map<String, dynamic>) merged.addAll(policy);
      } on Exception catch (error) {
        commonPrint.log('skipped a Chrome policy: ${compactError(error)}');
      }
    }
    return merged;
  }

  Future<List<Map<String, String>>> _chromeProfiles() async {
    final home = _env['XDG_CONFIG_HOME'] ?? '${_env['HOME']}/.config';
    final state = File(p.join(home, 'google-chrome', 'Local State'));
    try {
      if (await state.length() > 16 << 20) return const [];
      final cache = switch (json.decode(await state.readAsString())) {
        {'profile': {'info_cache': final Map<String, dynamic> cache}} => cache,
        _ => const <String, dynamic>{},
      };
      return [
        for (final id in cache.keys.toList()..sort())
          if (cache[id] case final Map<String, dynamic> info
              when _chromeProfile.hasMatch(id) && info['is_omitted'] != true)
            {
              'id': id,
              'name': '${info['name'] ?? id}'.replaceAll(_controls, ''),
            },
      ];
    } on Exception {
      return const [];
    }
  }

  Future<String?> _timeZone() async {
    try {
      final target = await Link(p.join(etc, 'localtime')).target();
      final marker = target.indexOf('zoneinfo/');
      return marker < 0 ? null : target.substring(marker + 9);
    } on FileSystemException {
      return null;
    }
  }

  Future<Map<String, int>> _resolvers() async {
    final counts = {'default': 0, 'domain': 0, 'scoped': 0};
    try {
      final result = await run('resolvectl', ['dns']);
      if (result.exitCode == 0) {
        for (final line in LineSplitter.split('${result.stdout}')) {
          final colon = line.indexOf(': ');
          if (colon < 0 || line.substring(colon + 2).trim().isEmpty) continue;
          final kind = line.startsWith('Global') ? 'default' : 'scoped';
          counts[kind] =
              counts[kind]! +
              line.substring(colon + 2).trim().split(RegExp(r'\s+')).length;
        }
        return counts;
      }
    } on ProcessException {
      commonPrint.log('resolvectl is unavailable, reading resolv.conf');
    }
    final config = File(p.join(etc, 'resolv.conf'));
    if (!await config.exists()) return const {};
    counts['default'] = (await config.readAsLines())
        .where((line) => line.startsWith('nameserver '))
        .length;
    return counts;
  }

  Future<Map<String, dynamic>> environment() async {
    final installed = await _chromeInstalled;
    final spaces = installed
        ? [for (final space in await _spaces()) _spaceJson(space)]
        : null;
    final policies = await _policies();
    return {
      'locale': Platform.localeName.split('.').first,
      'languages': [
        for (final locale in PlatformDispatcher.instance.locales)
          locale.toLanguageTag(),
      ],
      'timeZone': await _timeZone(),
      'chromeInstalled': installed,
      'chromeProfiles': installed
          ? [...?spaces, ...await _chromeProfiles()]
          : const <Object>[],
      'ispChromeSpaces': spaces,
      'webRtcForced': policies.containsKey(_webRtcPolicy),
      'webRtcValue': '${policies[_webRtcPolicy] ?? ''}',
      'dohMode': '${policies['DnsOverHttpsMode'] ?? ''}',
      'dohForced': policies.containsKey('DnsOverHttpsMode'),
      'dohTemplatesSet':
          '${policies['DnsOverHttpsTemplates'] ?? ''}'.isNotEmpty,
      'dohTemplatesForced': policies.containsKey('DnsOverHttpsTemplates'),
      'resolvers': await _resolvers(),
    };
  }
}
