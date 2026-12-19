import 'package:silarah/core/cubits/notifications/notifications_cubit.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import '../../core/models/interest_note.dart';
import '../../core/services/supabase_service.dart';
import '../../core/widgets/loaders/silarah_shimmer.dart';
import '../../l10n/generated/app_localizations.dart';
import '../../l10n/ui_copy.dart';
import 'pilot_copy.dart';

const topics = [
  PilotText.family,
  PilotText.q0,
  PilotText.q1,
  PilotText.q2,
  PilotText.q3,
  PilotText.q4,
  PilotText.q5,
  PilotText.q6
];
List<PilotText> optionsFor(int topic) => topic == 7
    ? [PilotText.later, PilotText.talk, PilotText.ready]
    : [PilotText.yes, PilotText.maybe, PilotText.no];

class MatchTools extends StatefulWidget {
  const MatchTools(
      {super.key, required this.pair, required this.name, this.request});
  final String pair, name;
  final Future<Map<String, dynamic>> Function(Map<String, dynamic>)? request;
  @override
  State<MatchTools> createState() => _MatchToolsState();
}

class _MatchToolsState extends State<MatchTools> with WidgetsBindingObserver {
  Map<String, dynamic>? data;
  bool busy = false;
  int epoch = 0;
  Timer? refresh;
  StreamSubscription<NotificationItem>? alerts;
  late final account =
      widget.request == null ? SupabaseService.currentUserId : null;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (widget.request == null && pilotEnabled) {
      alerts =
          context.read<NotificationsCubit>().inAppNotifications.listen((item) {
        if (!mounted ||
            busy ||
            item.type != 'pilot_reply' ||
            item.deepLink != 'silarah://before-nikah/${widget.pair}' ||
            ModalRoute.isCurrentOf(context) != true ||
            WidgetsBinding.instance.lifecycleState !=
                AppLifecycleState.resumed) {
          return;
        }
        unawaited(_run(silent: true));
      });
    }
    _run();
  }

  @override
  void dispose() {
    refresh?.cancel();
    unawaited(alerts?.cancel());
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _run();
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      refresh?.cancel();
      epoch++;
      setState(() {
        data = null;
        busy = false;
      });
    }
  }

  Future<void> _run(
      {String action = 'read',
      int? topic,
      int? choice,
      bool shared = false,
      int? turn,
      bool silent = false}) async {
    if (busy) return;
    refresh?.cancel();
    final id = ++epoch;
    setState(() => busy = true);
    final params = {
      'p_pair': widget.pair,
      'p_action': action,
      'p_topic': topic,
      'p_choice': choice,
      'p_shared': shared,
      'p_turn': turn
    };
    try {
      final current = account;
      final result = widget.request != null
          ? await widget.request!(params)
          : await SupabaseService.client.rpc('pilot_match', params: params)
              as Map<String, dynamic>;
      if (!mounted || epoch != id) return;
      if (widget.request == null &&
          (current == null || current != SupabaseService.currentUserId)) {
        throw StateError('account');
      }
      setState(() => data = result);
      if (widget.request == null) {
        final readId = result['reply_id'];
        if (readId is String) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted ||
                id != epoch ||
                account != SupabaseService.currentUserId ||
                ModalRoute.isCurrentOf(context) != true ||
                WidgetsBinding.instance.lifecycleState !=
                    AppLifecycleState.resumed) {
              return;
            }
            unawaited(context.read<NotificationsCubit>().markRead(readId));
          });
        }
        refresh = Timer(const Duration(seconds: 30), () => _run(silent: true));
      }
    } catch (_) {
      if (!mounted || id != epoch) return;
      setState(() => data = null);
      if (!silent) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: UiText.verbatim(
                AppLocalizations.of(context).common_error_generic)));
      }
    } finally {
      if (mounted && id == epoch) setState(() => busy = false);
    }
  }

  Future<void> _send(int i, int turn, String line) async {
    final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
                title: UiText.verbatim(PilotText.saveIntro(ctx)),
                content: UiText.verbatim(line),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(ctx),
                      child: UiText.verbatim(
                          MaterialLocalizations.of(ctx).cancelButtonLabel)),
                  FilledButton(
                      onPressed: () => Navigator.pop(ctx, true),
                      child: UiText.verbatim(
                          MaterialLocalizations.of(ctx).okButtonLabel)),
                ]));
    if (ok == true && mounted) await _run(action: 'say', choice: i, turn: turn);
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final snapshot = data;
    final trial = snapshot?['intro'] as Map?;
    final sent = (trial?['lines'] as List?)?.cast<int>() ?? const <int>[];
    final lines = [
      for (final n in InterestNote.values) n.label(l),
      for (final t in [
        PilotText.say4,
        PilotText.say5,
        PilotText.say6,
        PilotText.say7
      ])
        t(context)
    ];
    return Scaffold(
        appBar: AppBar(title: UiText.verbatim(widget.name), actions: [
          IconButton(
              onPressed: busy ? null : () => _run(),
              icon: const Icon(Icons.refresh),
              tooltip: context.uiCopy('Refresh')),
        ]),
        body: SafeArea(
            child: snapshot == null
                ? Center(
                    child: busy
                        ? const SilarahActivityIndicator()
                        : TextButton(
                            onPressed: () => _run(),
                            child:
                                UiText.verbatim(context.uiCopy('Try again'))))
                : ListView(padding: const EdgeInsets.all(16), children: [
                    if (trial != null)
                      Card(
                          child: Padding(
                              padding: const EdgeInsets.all(14),
                              child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    UiText.verbatim(PilotText.intro(context),
                                        style: Theme.of(context)
                                            .textTheme
                                            .titleLarge),
                                    UiText.verbatim(PilotText.rules(context)),
                                    if (trial['until'] != null)
                                      UiText.verbatim(
                                          '${MaterialLocalizations.of(context).formatMediumDate(DateTime.parse(trial['until']).toLocal())} · ${TimeOfDay.fromDateTime(DateTime.parse(trial['until']).toLocal()).format(context)}'),
                                    for (final (index, value) in sent.indexed)
                                      ListTile(
                                          contentPadding: EdgeInsets.zero,
                                          title: UiText.verbatim(
                                              (snapshot['first'] == index.isEven
                                                  ? PilotText.your
                                                  : PilotText.other)(context)),
                                          subtitle:
                                              UiText.verbatim(lines[value])),
                                    if (trial['canSend'] == true)
                                      for (final (i, line) in lines.indexed)
                                        if (!sent.contains(i))
                                          OutlinedButton(
                                              onPressed: busy
                                                  ? null
                                                  : () => _send(
                                                      i, sent.length, line),
                                              child: UiText.verbatim(line,
                                                  textAlign: TextAlign.center))
                                        else
                                          const SizedBox.shrink(),
                                    if (trial['canSend'] != true)
                                      UiText.verbatim((sent.length == 6
                                          ? PilotText.done
                                          : PilotText.turn)(context)),
                                  ]))),
                    const SizedBox(height: 12),
                    UiText.verbatim(PilotText.questions(context),
                        style: Theme.of(context).textTheme.headlineSmall),
                    const SizedBox(height: 6),
                    UiText.verbatim(PilotText.pair(context)),
                    const SizedBox(height: 12),
                    for (final (i, t) in topics.indexed)
                      _topic(i == 0 ? 7 : i - 1, t(context),
                          snapshot['answers'][i == 0 ? 7 : i - 1] as Map)
                  ])));
  }

  Widget _topic(int i, String title, Map answer) {
    final options = optionsFor(i);
    final mine = answer['mine'] as int?;
    final shared = answer['shared'] == true;
    final peer = answer['other'] as int?;
    return Card(
        child: ExpansionTile(
            key: PageStorageKey(i),
            title: UiText.verbatim(title),
            initiallyExpanded: i == 7,
            leading: Icon(shared ? Icons.people_outline : Icons.lock_outline),
            subtitle:
                mine == null ? null : UiText.verbatim(options[mine](context)),
            childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
          Wrap(spacing: 6, children: [
            for (final (idx, label) in options.indexed)
              ChoiceChip(
                  label: UiText.verbatim(label(context)),
                  selected: idx == mine,
                  onSelected: busy || shared
                      ? null
                      : (_) => _run(action: 'save', topic: i, choice: idx))
          ]),
          if (peer != null)
            UiText.verbatim(
                '${PilotText.other(context)} · ${options[peer](context)}'),
          if (mine != null) ...[
            FilledButton.tonal(
                onPressed: busy
                    ? null
                    : () => _run(
                        action: 'save',
                        topic: i,
                        choice: mine,
                        shared: !shared),
                child: UiText.verbatim(
                    (shared ? PilotText.withdraw : PilotText.share)(context))),
            TextButton(
                onPressed: busy ? null : () => _run(action: 'erase', topic: i),
                child: UiText.verbatim(PilotText.remove(context))),
          ]
        ]));
  }
}
