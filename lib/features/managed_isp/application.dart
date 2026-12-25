import 'package:fl_clash/features/managed_isp/profile.dart';

enum ManagedIspRoute { isp, direct, subscription }

class ManagedIspApplication {
  const ManagedIspApplication({
    required this.name,
    required this.path,
    required this.bundle,
    this.directory = false,
    this.route = ManagedIspRoute.isp,
  });

  final String name;
  final String path;
  final bool bundle;

  /// Linux has no bundles: everything below [path] is the program.
  final bool directory;
  final ManagedIspRoute route;

  bool get enabled => route != ManagedIspRoute.subscription;

  static ManagedIspApplication fromJson(Map<dynamic, dynamic> json) {
    final name = json['name'];
    final path = json['path'];
    final bundle = json['bundle'];
    final directory = json['directory'] ?? false;
    if (name is! String ||
        name.isEmpty ||
        path is! String ||
        !path.startsWith('/') ||
        path.endsWith('/') ||
        bundle is! bool ||
        directory is! bool ||
        (bundle && directory) ||
        (bundle && !path.toLowerCase().endsWith('.app'))) {
      throw const FormatException('Invalid fixed ISP application.');
    }
    return ManagedIspApplication(
      name: name,
      path: path,
      bundle: bundle,
      directory: directory,
      route: switch (json['route']) {
        'direct' => ManagedIspRoute.direct,
        'subscription' => ManagedIspRoute.subscription,
        _ =>
          json['enabled'] != false
              ? ManagedIspRoute.isp
              : ManagedIspRoute.subscription,
      },
    );
  }

  Map<String, Object> toJson() => {
    'name': name,
    'path': path,
    'bundle': bundle,
    if (directory) 'directory': true,
    'enabled': enabled,
    'route': route.name,
  };

  ManagedIspApplication withRoute(ManagedIspRoute value) =>
      ManagedIspApplication(
        name: name,
        path: path,
        bundle: bundle,
        directory: directory,
        route: value,
      );

  bool get _prefix => bundle || directory;

  String get _matchPath => bundle
      ? '$path/Contents/'
      : directory
      ? '$path/'
      : path;

  bool matches(String processPath) {
    final target = processPath.toLowerCase();
    final expected = _matchPath.toLowerCase();
    return _prefix ? target.startsWith(expected) : target == expected;
  }

  String get _pattern {
    final text = _matchPath.replaceAllMapped(
      RegExp(r'[\\.^$|?*+()\[\]{},\x00-\x20\x7f]'),
      (match) =>
          '\\x${match[0]!.codeUnitAt(0).toRadixString(16).padLeft(2, '0')}',
    );
    return '^$text${_prefix ? '' : r'\z'}';
  }

  List<String> get rules {
    final process = '(PROCESS-PATH-REGEX,$_pattern)';
    const local =
        '(OR,((IN-TYPE,TUN),(SRC-IP-CIDR,127.0.0.0/8),(SRC-IP-CIDR,::1/128)))';
    return switch (route) {
      ManagedIspRoute.isp => [
        'AND,($local,$process,(NETWORK,UDP)),REJECT',
        'AND,($local,$process,(NETWORK,TCP)),$sharedIspOutbound',
      ],
      ManagedIspRoute.direct => ['AND,($local,$process),$sharedDirectOutbound'],
      ManagedIspRoute.subscription => [],
    };
  }
}
