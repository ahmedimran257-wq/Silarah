import 'dart:async';

import 'package:flutter/services.dart';

import 'supabase_service.dart';

/// A lease serializes the payment sheet. It cannot create or revoke access.
/// Never continue offline, on malformed replies, or after an account switch.
final class CheckoutBlocked implements Exception {
  final String reason;
  const CheckoutBlocked(this.reason);
}

abstract final class StoreCheckout {
  static const busyMessage =
      'A purchase is already in progress. Complete it in Google Play, then return to Silarah.';

  static Future<T> run<T>({
    required String? account,
    required String product,
    required String action,
    required bool Function() stillCurrent,
    required Future<T> Function() open,
    required String Function(PlatformException) onError,
    bool deferred = false,
  }) async {
    final signedIn = SupabaseService.currentUserId;
    if (account == null ||
        account.isEmpty ||
        (signedIn != null && signedIn != account) ||
        !stillCurrent()) {
      throw const CheckoutBlocked('unavailable');
    }
    final client = SupabaseService.client;
    final Object? reply;
    try {
      reply = await client.rpc('begin_store_checkout', params: {
        'p_account': account,
        'p_product': product,
        'p_action': action,
      }).timeout(const Duration(seconds: 10));
    } catch (_) {
      throw const CheckoutBlocked('unavailable');
    }
    if (reply is! Map || reply['status'] is! String) {
      throw const CheckoutBlocked('unavailable');
    }
    if (reply['status'] != 'reserved') {
      throw CheckoutBlocked(reply['status'] as String);
    }
    final lease = reply['lease'];
    if (lease is! String || lease.isEmpty) {
      throw const CheckoutBlocked('unavailable');
    }
    var outcome = 'cancelled';
    try {
      if (!stillCurrent() || signedIn != SupabaseService.currentUserId) {
        throw const CheckoutBlocked('unavailable');
      }
      outcome = 'unknown';
      final value = await open();
      outcome = deferred ? 'scheduled' : 'confirmed';
      return value;
    } on PlatformException catch (error) {
      outcome = onError(error);
      rethrow;
    } finally {
      try {
        await client.rpc('finish_store_checkout', params: {
          'p_account': account,
          'p_lease': lease,
          'p_outcome': outcome,
        }).timeout(const Duration(seconds: 4));
      } catch (_) {
        // Losing the response to a bookkeeping call must never turn a
        // successful payment into a failure or prompt a second purchase.
        // A verified receipt or the server deadline clears a stranded lease.
      }
    }
  }
}
