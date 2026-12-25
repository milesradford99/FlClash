import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'application.dart';

/// Finds the path a program's processes run from, which is what the Core
/// matches: a launcher on `PATH` is often a script or a link to somewhere else.
class LinuxPrograms {
  LinuxPrograms({this.root = '', Map<String, String>? environment})
    : _env = environment ?? Platform.environment;

  /// Prefixed to every absolute path looked up, so a test can stage a system.
  final String root;
  final Map<String, String> _env;

  static final _snapLauncher = RegExp(r'^/snap/bin/([a-z0-9-]+)');
  static final _snapMount = RegExp(r'^/snap/([a-z0-9-]+)/[^/]+/');
  static final _programDirectory = RegExp(
    r'^(?:/opt/.+|/usr/(?:local/)?(?:lib|share|libexec)/.+)$',
  );
  static final _libraryDirectory = RegExp(
    r'^/usr/(?:local/)?lib/[a-z0-9_]+-linux-gnu[a-z0-9]*$',
  );
  static final _snapInScript = RegExp(r'/snap/bin/[a-z0-9.-]+');

  Future<ManagedIspApplication?> resolve(String path, {String? name}) async {
    if (path.endsWith('.desktop')) return _entry(File(path));
    final label = name ?? p.basename(path);
    if (_snap(path, label) case final app?) return app;
    final String target;
    try {
      target = await _canonical(path);
    } on FileSystemException {
      return null;
    }
    if (_snap(target, label) case final app?) return app;
    final file = File('$root$target');
    final stat = await file.stat();
    if (stat.type != FileSystemEntityType.file || stat.mode & 0x49 == 0) {
      return null;
    }
    final head = await _head(file);
    final elf = head.length > 4 && head[0] == 0x7f && head[1] == 0x45;
    final script = head.length > 2 && head[0] == 0x23 && head[1] == 0x21;
    if (!elf && !script) return null;

    final directory = _own(target, script: script);
    if (directory != null) {
      return ManagedIspApplication(
        name: label,
        path: directory,
        bundle: false,
        directory: true,
      );
    }
    if (elf) {
      return ManagedIspApplication(name: label, path: target, bundle: false);
    }
    final launcher = _snapInScript.firstMatch(
      utf8.decode(head, allowMalformed: true),
    );
    return launcher == null ? null : _snap(launcher[0]!, label);
  }

  static ManagedIspApplication? _snap(String path, String name) {
    final snap = (_snapLauncher.firstMatch(path) ?? _snapMount.firstMatch(path))
        ?.group(1);
    return snap == null || snap == 'bin'
        ? null
        : ManagedIspApplication(
            name: name,
            path: '/snap/$snap',
            bundle: false,
            directory: true,
          );
  }

  /// The directory only this program lives in, or null for a shared one.
  static String? _own(String target, {required bool script}) {
    final parent = p.dirname(target);
    final inBin = p.basename(parent) == 'bin';
    final directory = inBin ? p.dirname(parent) : parent;
    if (_programDirectory.hasMatch(directory)) {
      return _libraryDirectory.hasMatch(directory) ? null : directory;
    }
    final shared = const {'/', '/usr', '/usr/local'}.contains(directory);
    return script && inBin && !shared && !directory.endsWith('/.local')
        ? directory
        : null;
  }

  Future<String> _canonical(String path) async {
    final resolved = await File('$root$path').resolveSymbolicLinks();
    return resolved.startsWith(root)
        ? resolved.substring(root.length)
        : resolved;
  }

  static Future<List<int>> _head(File file) async {
    try {
      return await file
          .openRead(0, 4096)
          .fold<List<int>>([], (all, chunk) => all..addAll(chunk));
    } on FileSystemException {
      return const [];
    }
  }

  Iterable<String> get _entryDirectories => {
    for (final data in [
      _env['XDG_DATA_HOME'] ?? '${_env['HOME']}/.local/share',
      ...(_env['XDG_DATA_DIRS'] ?? '/usr/local/share:/usr/share').split(':'),
      '/usr/local/share',
      '/usr/share',
      '/var/lib/snapd/desktop',
    ])
      if (data.startsWith('/')) p.join(data, 'applications'),
  };

  /// The desktop's application menu, without the entries whose processes
  /// cannot be told apart, such as Flatpaks and interpreted scripts.
  Future<List<ManagedIspApplication>> installed() async {
    final apps = <String, ManagedIspApplication>{};
    for (final path in _entryDirectories) {
      final directory = Directory('$root$path');
      if (!await directory.exists()) continue;
      await for (final file in directory.list()) {
        if (file is Directory || !file.path.endsWith('.desktop')) continue;
        final app = await _entry(File(file.path));
        if (app != null) apps.putIfAbsent(app.path, () => app);
      }
    }
    return apps.values.toList()
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  }

  Future<ManagedIspApplication?> _entry(File file) async {
    final values = <String, String>{};
    try {
      final lines = LineSplitter.split(
        utf8.decode(await file.readAsBytes(), allowMalformed: true),
      ).skipWhile((line) => line.trim() != '[Desktop Entry]').skip(1);
      for (final line in lines.takeWhile((line) => !line.startsWith('['))) {
        final split = line.indexOf('=');
        if (split > 0) {
          values[line.substring(0, split).trim()] = line
              .substring(split + 1)
              .trim();
        }
      }
    } on FileSystemException {
      return null;
    }
    final command = _command(values['Exec'] ?? '');
    if (values['Type'] != 'Application' ||
        values['NoDisplay'] == 'true' ||
        values['Hidden'] == 'true' ||
        command == null) {
      return null;
    }
    final executable = await _which(command);
    if (executable == null) return null;
    final locale = Platform.localeName.split('.').first;
    final name =
        values['Name[$locale]'] ??
        values['Name[${locale.split('_').first}]'] ??
        values['Name'];
    return resolve(executable, name: name);
  }

  static String? _command(String exec) {
    final words = RegExp(
      r'"((?:[^"\\]|\\.)*)"|(\S+)',
    ).allMatches(exec).map((match) => match[1] ?? match[2]!).toList();
    if (words.firstOrNull == 'env' || words.firstOrNull == '/usr/bin/env') {
      return words.skip(1).where((word) => !word.contains('=')).firstOrNull;
    }
    return words.firstOrNull;
  }

  Future<String?> _which(String command) async {
    if (command.startsWith('/')) return command;
    if (command.contains('/')) return null;
    for (final directory in (_env['PATH'] ?? '/usr/bin').split(':')) {
      final path = p.join(directory, command);
      if (await File('$root$path').exists()) return path;
    }
    return null;
  }
}
