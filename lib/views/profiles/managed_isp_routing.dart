import 'dart:async';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/features/form/form.dart';
import 'package:fl_clash/features/managed_isp/application.dart';
import 'package:fl_clash/features/managed_isp/platform.dart';
import 'package:fl_clash/features/managed_isp/profile.dart';
import 'package:fl_clash/l10n/l10n.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/ui/ui.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'managed_isp_diagnostics.dart';
import 'managed_isp_route_picker.dart';

typedef _ChromeSpace = ({String id, String name, ManagedIspRoute route});

class ManagedIspRoutingPage extends ConsumerStatefulWidget {
  const ManagedIspRoutingPage({super.key, required this.profileId});

  final int profileId;

  @override
  ConsumerState<ManagedIspRoutingPage> createState() =>
      _ManagedIspRoutingPageState();
}

class _ManagedIspRoutingPageState extends ConsumerState<ManagedIspRoutingPage> {
  static const _platform = ManagedIspPlatform();
  List<ManagedIspApplication> _apps = const [];
  List<_ChromeSpace> _spaces = const [];
  Set<({String path, ManagedIspRoute route})> _hits = const {};
  bool? _chromeInstalled;
  bool _tun = false;
  bool _busy = false;
  String? _error;

  bool get _selected =>
      ref.read(currentProfileIdProvider) == widget.profileId &&
      ref.read(isStartProvider);

  @override
  void initState() {
    super.initState();
    unawaited(_run(_refresh));
  }

  Future<void> _run(Future<void> Function() operation) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await operation();
    } on MessageException catch (error) {
      if (mounted) setState(() => _error = error.message);
    } catch (_) {
      if (mounted) setState(() => _error = context.appLocalizations.error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _refresh() async {
    final apps = await preferences.managedIspApplications(widget.profileId);
    final environment = await _platform.environment();
    if (!mounted) return;
    setState(() {
      _apps = apps;
      _chromeInstalled = environment?['chromeInstalled'] == true;
      _spaces = [
        if (environment?['ispChromeSpaces'] case final List spaces)
          for (final space in spaces)
            if (space case {'id': final String id, 'name': final String name})
              (
                id: id,
                name: name,
                route: space['route'] == 'direct'
                    ? ManagedIspRoute.direct
                    : ManagedIspRoute.isp,
              ),
      ];
    });

    final core = ref.read(coreHandlerProvider);
    final active =
        _selected && (await core.getIspStatus())['tun_running'] == true;
    final hits = active && apps.any((app) => app.enabled)
        ? await core.getConnectionsWith(
            (connections) => {
              for (final connection in connections) ...[
                if (connection.chains.contains(sharedIspOutbound))
                  (
                    path: connection.metadata.processPath,
                    route: ManagedIspRoute.isp,
                  ),
                if (connection.chains.contains(sharedDirectOutbound))
                  (
                    path: connection.metadata.processPath,
                    route: ManagedIspRoute.direct,
                  ),
              ],
            },
          )
        : <({String path, ManagedIspRoute route})>{};
    if (!mounted) return;
    setState(() {
      _tun = active && _selected;
      _hits = _tun ? hits : const {};
    });
  }

  Future<void> _start() =>
      ref.read(profilesActionProvider.notifier).selectProfile(widget.profileId);

  Future<void> _openSpace(_ChromeSpace space) async {
    final labels = context.appLocalizations;
    final direct = space.route == ManagedIspRoute.direct;
    if (!_selected ||
        (!direct && !ref.read(patchClashConfigProvider).tun.enable)) {
      await _start();
    }
    if (!mounted || !_selected) return;
    final status = await ref.read(coreHandlerProvider).getIspStatus();
    if (!mounted || !_selected) return;
    final ready = direct
        ? status['chrome_direct'] == true
        : status['chrome_isp'] == true && status['tun_running'] == true;
    if (status['running'] != true || !ready) {
      throw MessageException(
        direct ? labels.ispDiagDirectUnavailable : labels.managedIspLocalFailed,
      );
    }
    setState(() => _tun = status['tun_running'] == true);
    try {
      await _platform.openIspChrome(space.id);
    } on PlatformException {
      throw MessageException(labels.ispDiagChromeLaunchFailed);
    }
  }

  Future<void> _editSpace([_ChromeSpace? space]) async {
    final saved = await BaseNavigator.push<bool>(
      context,
      _ChromeSpaceEditor(space: space),
    );
    if (saved == true && mounted) await _refresh();
  }

  Future<void> _change(ManagedIspApplication app, {bool remove = false}) async {
    await ref
        .read(profilesActionProvider.notifier)
        .changeManagedIspApplication(widget.profileId, app, remove: remove);
    if (mounted) await _refresh();
  }

  Future<void> _add() async {
    final installed = await _platform.installedApplications();
    if (!mounted) return;
    final app = installed == null
        ? await _platform.pickIspApplication()
        : await _pickInstalled(installed);
    if (app == null || !mounted) return;
    final saved = _apps
        .where((item) => item.path.toLowerCase() == app.path.toLowerCase())
        .firstOrNull;
    await _pickRoute(saved ?? app, adding: saved == null);
  }

  Future<ManagedIspApplication?> _pickInstalled(
    List<ManagedIspApplication> installed,
  ) async {
    const browse = ManagedIspApplication(name: '', path: '/', bundle: false);
    final labels = context.appLocalizations;
    final choice = await Navigator.of(context).push(
      PagedSheetRoute<ManagedIspApplication>(
        builder: (context) => SelectionSheet<ManagedIspApplication>(
          title: labels.ispAppsAdd,
          sections: [
            const SelectionSection(items: [browse]),
            SelectionSection(items: installed),
          ],
          labelBuilder: (app) =>
              identical(app, browse) ? labels.ispAppsBrowse : app.name,
          selectedOf: (_) => null,
          onSelected: (app) => Navigator.of(context).pop(app),
        ),
      ),
    );
    return identical(choice, browse) ? _platform.pickIspApplication() : choice;
  }

  Future<void> _pickRoute(
    ManagedIspApplication app, {
    bool adding = false,
  }) async {
    final route = await pickManagedIspRoute(
      context,
      selected: app.route,
      subscription: true,
    );
    if (mounted && route != null && (adding || route != app.route)) {
      await _change(app.withRoute(route));
    }
  }

  String _appStatus(
    ManagedIspApplication app,
    AppLocalizations labels,
    bool active,
  ) {
    if (!active) return labels.ispAppsNeedsTun;
    return _hits.any((hit) => hit.route == app.route && app.matches(hit.path))
        ? labels.ispAppsMatched
        : labels.ispAppsWaiting;
  }

  @override
  Widget build(BuildContext context) {
    final labels = context.appLocalizations;
    final active =
        _tun &&
        ref.watch(isStartProvider) &&
        ref.watch(currentProfileIdProvider) == widget.profileId;
    return Scaffold(
      title: labels.ispRoutingPage,
      iconActions: [
        IconButtonData(
          glyph: AppGlyphs.eye,
          tooltip: labels.managedIspEnvironment(managedIspHostName),
          onPressed: _busy
              ? null
              : () => showFormSheet<void>(
                  context: context,
                  builder: (_) =>
                      ManagedIspDiagnostics(profileId: widget.profileId),
                ),
        ),
        IconButtonData(
          glyph: AppGlyphs.sync,
          tooltip: labels.ispDiagDetect,
          isLoading: _busy,
          onPressed: _busy ? null : () => unawaited(_run(_refresh)),
        ),
      ],
      body: ListView(
        padding: context.listInsets.page().copyWith(
          top: context.sectionsTopPadding,
          bottom: 20 + context.bottomInset,
        ),
        children: [
          ErrorBanner(message: _error),
          if (_chromeInstalled != null)
            generateSection(
              atTop: true,
              title: labels.ispDiagChromeSpaces,
              items: [
                for (final space in _spaces)
                  ListItem(
                    key: ValueKey(space.id),
                    title: Text(space.name),
                    subtitle: Text(managedIspRouteLabel(space.route, labels)),
                    trailing: TextButton(
                      onPressed: _busy
                          ? null
                          : () => unawaited(_run(() => _openSpace(space))),
                      child: Text(labels.ispDiagOpenChromeSpace),
                    ),
                    onTap: _busy
                        ? null
                        : () => unawaited(_run(() => _editSpace(space))),
                  ),
                if (_chromeInstalled == true)
                  FormRow(
                    title: labels.ispDiagNewChromeSpace,
                    trailing: const GlyphIcon(AppGlyphs.addCircle),
                    onPressed: _busy ? null : () => unawaited(_run(_editSpace)),
                  )
                else
                  FormRow(title: labels.managedIspChromeAbsent),
              ],
            ),
          generateSection(
            title: labels.ispAppsTitle,
            items: [
              for (final app in _apps)
                ContextMenuRegion(
                  menuItems: _busy
                      ? null
                      : [
                          PopupMenuItem(
                            glyph: AppGlyphs.delete,
                            label: labels.remove,
                            onPressed: () => unawaited(
                              _run(() => _change(app, remove: true)),
                            ),
                          ),
                        ],
                  child: ListItem(
                    key: ValueKey(app.path),
                    title: Tooltip(message: app.path, child: Text(app.name)),
                    subtitle: app.enabled
                        ? Text(_appStatus(app, labels, active))
                        : null,
                    trailing: Text(managedIspRouteLabel(app.route, labels)),
                    onTap: _busy
                        ? null
                        : () => unawaited(_run(() => _pickRoute(app))),
                  ),
                ),
              FormRow(
                title: labels.ispAppsAdd,
                trailing: const GlyphIcon(AppGlyphs.addCircle),
                onPressed: _busy ? null : () => unawaited(_run(_add)),
              ),
              if (!active && _apps.any((app) => app.enabled))
                FormRow(
                  title: labels.ispAppsStart,
                  onPressed: _busy
                      ? null
                      : () => unawaited(
                          _run(() async {
                            await _start();
                            if (mounted) await _refresh();
                          }),
                        ),
                ),
            ],
            footer: labels.ispAppsHint,
            last: true,
          ),
        ],
      ),
    );
  }
}

class _ChromeSpaceEditor extends StatefulWidget {
  const _ChromeSpaceEditor({this.space});

  final _ChromeSpace? space;

  @override
  State<_ChromeSpaceEditor> createState() => _ChromeSpaceEditorState();
}

class _ChromeSpaceEditorState extends State<_ChromeSpaceEditor> {
  late final _name = TextEditingController(text: widget.space?.name);
  late var _route = widget.space?.route ?? ManagedIspRoute.isp;
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving) return;
    final labels = context.appLocalizations;
    final name = _name.text.trim();
    if (name.isEmpty) {
      setState(() => _error = labels.profileNameNullValidationDesc);
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await const ManagedIspPlatform().saveIspChromeSpace(
        id: widget.space?.id,
        name: name,
        route: _route,
      );
      if (mounted) Navigator.of(context).pop(true);
    } on PlatformException catch (error) {
      if (!mounted) return;
      setState(() {
        _error = switch (error.code) {
          'duplicateChromeSpace' => labels.ispDiagDuplicateChromeSpace,
          'runningChromeSpace' => labels.ispChromeCloseBeforeChange,
          _ => labels.error,
        };
      });
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final labels = context.appLocalizations;
    return FormPage(
      title: widget.space == null ? labels.ispDiagNewChromeSpace : labels.edit,
      onSave: () => unawaited(_save()),
      saving: _saving,
      error: _error,
      children: [
        generateSection(
          items: [
            FormRow(
              title: labels.name,
              trailing: FormRowTextField(
                controller: _name,
                inputFormatters: TextInputLimits.limit(TextInputLimits.name),
              ),
            ),
            FormRow(
              title: labels.ispRouteTitle,
              trailing: Text(managedIspRouteLabel(_route, labels)),
              onPressed: _saving
                  ? null
                  : () async {
                      final choice = await pickManagedIspRoute(
                        context,
                        selected: _route,
                      );
                      if (choice != null && mounted) {
                        setState(() => _route = choice);
                      }
                    },
            ),
          ],
        ),
      ],
    );
  }
}
