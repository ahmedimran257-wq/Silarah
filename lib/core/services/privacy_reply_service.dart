import 'package:flutter/foundation.dart';

import 'supabase_service.dart';

/// Replies to the member's privacy requests that they have not opened yet
/// (migration 349). Drives the dot on the Profile Settings gear and on
/// Settings → Privacy requests; opening Privacy requests clears it.
class PrivacyReplyService {
  PrivacyReplyService._();

  static final PrivacyReplyService instance = PrivacyReplyService._();

  final ValueNotifier<int> unseen = ValueNotifier<int>(0);

  Future<void> refresh() async {
    if (!SupabaseService.isInitialized ||
        SupabaseService.currentUserId == null) {
      unseen.value = 0;
      return;
    }
    try {
      final count =
          await SupabaseService.client.rpc('my_unseen_privacy_replies');
      unseen.value = count is int ? count : int.tryParse('$count') ?? 0;
    } catch (_) {
      // A dot is a hint; never break Profile or Settings over it.
    }
  }

  Future<void> markSeen() async {
    if (!SupabaseService.isInitialized ||
        SupabaseService.currentUserId == null) {
      return;
    }
    try {
      await SupabaseService.client.rpc('mark_my_privacy_requests_seen');
      unseen.value = 0;
    } catch (_) {}
  }
}
