import 'package:fl_clash/common/common.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'application.dart';
import 'linux.dart';
import 'profile.dart';

const managedIspTun = 'utun223';
const managedIspLocalAddress = '127.0.0.1:$managedIspLocalPort';
const managedIspSystemProtection = bool.fromEnvironment(
  'MANAGED_ISP_PROTECTION',
);
final managedIspExit = ValueNotifier<({int profileId, String? ip})?>(null);

bool get managedIspDesktop => system.isMacOS || system.isLinux;

String get managedIspHostName => system.isMacOS ? 'macOS' : 'Linux';

bool get managedIspSupported => managedIspDesktop || system.isAndroid;

class ManagedIspPlatform {
  const ManagedIspPlatform();

  /// Set at startup on Linux, whose runner has no channel to answer.
  static LinuxManagedIsp? linux;

  static const _channel = MethodChannel('flclash/managed_isp');

  Future<bool> get available async =>
      managedIspSystemProtection &&
      (await _channel.invokeMethod<bool>('available') ?? false);

  Future<int?> get protectedProfile async {
    if (!managedIspSystemProtection) return null;
    try {
      return await _channel.invokeMethod<int>('protectedProfile');
    } on MissingPluginException {
      return null;
    }
  }

  Future<Map<String, dynamic>?> load(int id) =>
      linux?.load(id) ?? _channel.invokeMapMethod<String, dynamic>('load', id);

  Future<void> save(int id, Map<String, Object?> data) =>
      linux?.save(id, data) ??
      _channel.invokeMethod<void>('save', {'id': id, 'data': data});

  Future<void> remove(int id) =>
      linux?.remove(id) ?? _channel.invokeMethod<void>('remove', id);

  Future<void> arm({
    required int id,
    required int sourceId,
    required List<String> endpoints,
  }) => _channel.invokeMethod<void>('arm', {
    'id': id,
    'sourceId': sourceId,
    'tun': managedIspTun,
    'endpoints': endpoints,
  });

  Future<int?> get protectedSource =>
      _channel.invokeMethod<int>('protectedSource');

  Future<void> disarm() => _channel.invokeMethod<void>('disarm');

  Future<bool> get tunReady async =>
      await _channel.invokeMethod<bool>('tunReady') ?? false;

  Future<Map<String, dynamic>?> environment() =>
      linux?.environment() ??
      _channel.invokeMapMethod<String, dynamic>('environment');

  Future<void> environmentShortcut(String kind, {String? directory}) =>
      linux?.openShortcut(kind, directory: directory) ??
      _channel.invokeMethod<void>('environmentShortcut', {
        'kind': kind,
        'directory': ?directory,
      });

  Future<void> openIspChrome(String id) =>
      linux?.openIspChrome(id) ??
      _channel.invokeMethod<void>('openIspChrome', id);

  /// Null where the system's own file dialog picks the application.
  Future<List<ManagedIspApplication>?> installedApplications() async =>
      linux?.installedApplications();

  Future<ManagedIspApplication?> pickIspApplication() async {
    if (linux case final linux?) return linux.pickApplication();
    final data = await _channel.invokeMapMethod<String, dynamic>(
      'pickIspApplication',
    );
    return data == null ? null : ManagedIspApplication.fromJson(data);
  }

  Future<void> saveIspChromeSpace({
    String? id,
    required String name,
    required ManagedIspRoute route,
  }) =>
      linux?.saveChromeSpace(id: id, name: name, route: route) ??
      _channel.invokeMethod<void>('saveIspChromeSpace', {
        'id': ?id,
        'name': name,
        'route': route.name,
      });

  Future<void> openBrowserProbe(String html, String directory) =>
      linux?.openBrowserProbe(html, directory) ??
      _channel.invokeMethod<void>('openBrowserProbe', {
        'html': html,
        'directory': directory,
      });

  Future<void> openChromeProfile() =>
      linux?.installWebRtcPolicy() ??
      _channel.invokeMethod<void>('openChromeProfile');

  Future<void> writePrivate(String path, String config) =>
      linux?.writePrivate(path, config) ??
      _channel.invokeMethod<void>('writePrivate', {
        'path': path,
        'config': config,
      });
}
