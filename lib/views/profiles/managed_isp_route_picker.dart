import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/features/form/form.dart';
import 'package:fl_clash/features/managed_isp/application.dart';
import 'package:fl_clash/l10n/l10n.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/widgets.dart';

String managedIspRouteLabel(ManagedIspRoute route, AppLocalizations labels) =>
    switch (route) {
      ManagedIspRoute.isp => labels.ispRouteFixed,
      ManagedIspRoute.direct => labels.ispRouteDirect,
      ManagedIspRoute.subscription => labels.ispRouteSubscription,
    };

Future<ManagedIspRoute?> pickManagedIspRoute(
  BuildContext context, {
  required ManagedIspRoute selected,
  bool subscription = false,
}) {
  return Navigator.of(context).push(
    PagedSheetRoute<ManagedIspRoute>(
      builder: (context) {
        final labels = context.appLocalizations;
        return SelectionSheet<ManagedIspRoute>(
          title: labels.ispRouteTitle,
          sections: [
            SelectionSection(
              items: [
                ManagedIspRoute.isp,
                ManagedIspRoute.direct,
                if (subscription) ManagedIspRoute.subscription,
              ],
            ),
          ],
          labelBuilder: (route) => managedIspRouteLabel(route, labels),
          selectedOf: (_) => selected,
          onSelected: (route) => Navigator.of(context).pop(route),
        );
      },
    ),
  );
}
