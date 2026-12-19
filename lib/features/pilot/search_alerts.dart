import 'package:silarah/l10n/ui_copy.dart';
import '../../l10n/member_copy.dart';
import 'dart:convert';
import 'package:flutter/material.dart';
import '../../core/services/supabase_service.dart';
import '../../l10n/generated/app_localizations.dart';
import 'pilot_copy.dart';

String alertKey(Map filters) =>
    jsonEncode(Map.fromEntries(filters.entries.toList()
      ..sort((a, b) => a.key.toString().compareTo(b.key.toString()))));

typedef AlertRequest = Future<dynamic> Function(
    Map<String, dynamic> parameters);

class SearchAlerts {
  SearchAlerts({AlertRequest? request, String? Function()? account})
      : _request = request ??
            ((params) async => await SupabaseService.client
                .rpc('pilot_alert', params: params)),
        _account = account ?? (() => SupabaseService.currentUserId);

  final AlertRequest _request;
  final String? Function() _account;
  String? _owner;
  int _revision = 0;
  Map<String, bool> _enabled = {};
  bool get ready => _owner != null && _owner == _account();
  Map<String, bool> get enabled => ready ? _enabled : const {};

  /// A saved name lives on the device. The subscription belongs to the
  /// account. Preserve even legacy filter fields when switching one off.
  List<Map<String, dynamic>> unmatched(Iterable<Map<String, dynamic>> local) {
    final keys = local.map(alertKey).toSet();
    return (enabled.keys.where((key) => !keys.contains(key)).toList()..sort())
        .map((key) => jsonDecode(key) as Map<String, dynamic>)
        .toList();
  }

  Future<void> refresh() async {
    final revision = ++_revision;
    final user = _account();
    if (user == null) {
      _enabled.clear();
      _owner = null;
      return;
    }
    final rows = await _request({'p_filters': null}) as List;
    if (revision != _revision || user != _account()) return;
    _enabled = {
      for (final e in rows) alertKey(e['filters'] as Map): e['new'] == true
    };
    _owner = user;
  }

  Future<void> change(Map<String, dynamic> filters, bool? enable) async {
    if (!ready) throw StateError('Search account changed');
    final revision = ++_revision;
    final row =
        await _request({'p_filters': filters, 'p_enable': enable}) as Map;
    if (!ready ||
        revision != _revision ||
        row['enabled'] is! bool ||
        (enable != null && row['enabled'] != enable)) {
      throw StateError('Search alert update not confirmed');
    }
    if (row['enabled'] == true) {
      _enabled[alertKey(filters)] = row['new'] == true;
    } else {
      _enabled.remove(alertKey(filters));
    }
  }
}

/// Display only filters that have no equivalent saved chip on this device.
/// Their titles were never sent to the server. No account identifier, wire
/// key or raw city identifier is needed for the member to turn an alert off.
class OtherSearchAlerts extends StatelessWidget {
  const OtherSearchAlerts(
      {super.key,
      required this.alerts,
      required this.describe,
      required this.onDisable});
  final List<Map<String, dynamic>> alerts;
  final String Function(Map<String, dynamic>) describe;
  final Future<void> Function(Map<String, dynamic>)? onDisable;

  @override
  Widget build(BuildContext context) {
    if (alerts.isEmpty) return const SizedBox.shrink();
    final styles = Theme.of(context).textTheme;
    return Padding(
        padding: const EdgeInsets.fromLTRB(8, 4, 8, 8),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          UiText.verbatim(MemberCopy.otherAlerts(context),
              style: styles.titleSmall),
          const SizedBox(height: 4),
          UiText.verbatim(MemberCopy.otherAlertsHelp(context),
              style: styles.bodySmall),
          for (final filters in alerts)
            Row(children: [
              Expanded(
                  child: UiText.verbatim(describe(filters),
                      style: styles.bodyMedium)),
              const SizedBox(width: 6),
              TextButton(
                  onPressed: onDisable == null
                      ? null
                      : () async {
                          final yes = await showDialog<bool>(
                              context: context,
                              builder: (ctx) => AlertDialog(
                                      scrollable: true,
                                      title: UiText.verbatim(
                                          MemberCopy.stopAlert(context)),
                                      content:
                                          UiText.verbatim(describe(filters)),
                                      actions: [
                                        TextButton(
                                            onPressed: () => Navigator.pop(ctx),
                                            child: UiText.verbatim(
                                                MaterialLocalizations.of(ctx)
                                                    .cancelButtonLabel)),
                                        FilledButton(
                                            onPressed: () =>
                                                Navigator.pop(ctx, true),
                                            child: UiText.verbatim(
                                                MemberCopy.turnOff(ctx)))
                                      ]));
                          if (yes == true && context.mounted) {
                            await onDisable!(filters);
                          }
                        },
                  child: UiText.verbatim(MemberCopy.turnOff(context)))
            ])
        ]));
  }
}

class AlertBell extends StatelessWidget {
  const AlertBell(
      {super.key,
      required this.name,
      required this.enabled,
      required this.fresh,
      required this.onToggle});
  final String name;
  final bool enabled, fresh;
  final VoidCallback? onToggle;
  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: '${PilotText.alert(context)} · $name',
      isSelected: enabled,
      onPressed: onToggle,
      icon: Badge(
          isLabelVisible: fresh,
          child: Icon(
              enabled ? Icons.notifications_active : Icons.notifications_none)),
    );
  }
}

Future<bool> confirmAlert(BuildContext context, String name) async {
  final l = AppLocalizations.of(context);
  return await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
                  title: UiText.verbatim(PilotText.alert(ctx)),
                  content: UiText.verbatim(
                      '$name\n\n${l.settings_notify_compatibleProfiles}'),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(ctx),
                        child: UiText.verbatim(
                            MaterialLocalizations.of(ctx).cancelButtonLabel)),
                    FilledButton(
                        onPressed: () => Navigator.pop(ctx, true),
                        child: UiText.verbatim(
                            MaterialLocalizations.of(ctx).okButtonLabel)),
                  ])) ??
      false;
}
