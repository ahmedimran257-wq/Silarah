import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:silarah/l10n/ui_copy.dart';

import '../../../core/cubits/chat/chat_cubit.dart';
import '../../../core/models/discovery_profile.dart';
import 'chat_screen.dart';
import 'paywall_gate_screen.dart';

/// A profile needs its current match resolved first. Inbox rows already
/// identify a specific conversation, including read-only match history.
Future<void> openChatForProfile(
        BuildContext context, DiscoveryProfile profile) =>
    _open(
        context,
        'profile:${profile.id}',
        (chat) => chat.openOrCreateConversation(
            profile.id, profile.firstName, profile.lastNameInitial));

Future<void> openChatById(BuildContext context, String id) =>
    _open(context, 'chat:$id', (_) async => id, fromInbox: true);

class _OpenRequest {
  _OpenRequest(this.target);
  final String target;
}

// The source route owns the pending request. A second tap on the same
// destination is ignored while the request is active. A different selection supersedes it.
final _pending = Expando<_OpenRequest>();

Future<void> _open(
  BuildContext context,
  String target,
  Future<String> Function(ChatCubit) resolve, {
  bool fromInbox = false,
}) async {
  final source = ModalRoute.of(context);
  if (source == null ||
      !source.isCurrent ||
      !TickerMode.valuesOf(context).enabled) {
    return;
  }
  if (_pending[source]?.target == target) return;
  final chat = context.read<ChatCubit>();
  final request = _OpenRequest(target);
  _pending[source] = request;

  bool stillSelected() =>
      source.isCurrent &&
      identical(_pending[source], request) &&
      context.mounted &&
      TickerMode.valuesOf(context).enabled &&
      !chat.isClosed &&
      identical(context.read<ChatCubit>(), chat);

  void explain(String message) {
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(SnackBar(
        content: UiText(message),
        behavior: SnackBarBehavior.floating,
      ));
  }

  try {
    final id = await resolve(chat);
    if (!context.mounted || !stillSelected()) return;
    if (id.isEmpty) {
      explain('Your conversation is still being prepared. Try again.');
      return;
    }

    final access = await chat.checkChatAccess(id);
    if (!context.mounted || !stillSelected()) return;
    if (access.requiresSubscription) {
      await PaywallGateSheet.show(context);
      return;
    }
    if (!access.allowed) {
      explain(switch (access.reason) {
        ChatAccessReason.suspended =>
          'Messaging is temporarily restricted on this account.',
        ChatAccessReason.closed => 'This conversation has ended.',
        ChatAccessReason.guardianApprovalRequired =>
          'An active Guardian must approve this match before messaging opens. Your match remains safely saved.',
        _ => 'We could not open this conversation. Please try again.',
      });
      return;
    }

    if (fromInbox) unawaited(chat.markRead(id));
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(builder: (_) => ChatScreen(conversationId: id)),
    );
  } finally {
    if (identical(_pending[source], request)) _pending[source] = null;
  }
}
