import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  // Monthly and 3-month are separate Play subscriptions; buying one while the
  // other is active starts a second subscription and charges twice.
  test('purchases check the store live before charging', () {
    final service =
        File('lib/core/services/subscription_service.dart').readAsStringSync();
    final paths = service.split('Future<SubscriptionPurchaseResult> ');
    for (final method in ['purchase', 'changePlan']) {
      final body = paths.singleWhere((s) => s.startsWith('$method('));
      final check = body.indexOf('await Purchases.getCustomerInfo()');
      final lock = body.indexOf('await StoreCheckout.run(');
      final charge = body.indexOf('Purchases.purchase(');
      expect(check, isNonNegative, reason: '$method needs a live store check.');
      expect(lock, greaterThan(check),
          reason: '$method must check existing access before reserving.');
      expect(charge, greaterThan(lock),
          reason: '$method must reserve before opening Google Play.');
    }
    expect(service,
        contains('outcome: SubscriptionPurchaseOutcome.alreadyPurchased'));
  });

  // A member who still ends up with both plans keeps the access the other
  // plan pays for when one is refunded or expires. Verified on staging by
  // replaying both plans' events in a rolled-back transaction.
  test('one plan ending does not end Premium the other plan pays for', () {
    final sql =
        File('supabase/migrations/286_premium_survives_other_plan_ending.sql')
            .readAsStringSync();
    expect(
        sql,
        contains('CREATE OR REPLACE FUNCTION '
            'public.apply_revenuecat_subscription_event('));
    expect(sql, contains("<> split_part(p_product_id, ':', 1)"),
        reason: 'Only the other plan’s ledger events count.');
    expect(
        sql, contains("latest.event_type NOT IN ('EXPIRATION', 'REVOCATION')"));
    expect(sql, contains('AND latest.expires_at > now()'));
    expect(sql, contains("IF v_status = 'none' THEN"));
    expect(sql, contains('SET subscription_status = v_status'));
    // Duplicate and stale protection still run before any state change.
    expect(sql.indexOf("'duplicate_event'"),
        lessThan(sql.indexOf('UPDATE public.users')));
    expect(sql.indexOf("'stale_event'"),
        lessThan(sql.indexOf('UPDATE public.users')));
  });

  test('one plan ending while the other continues sends no "ended" notice', () {
    final sql = File('supabase/migrations/'
            '287_no_ended_notice_while_other_plan_active.sql')
        .readAsStringSync();
    expect(
        sql,
        contains(
            "AND NOT (p_event_type = 'EXPIRATION' AND v_status <> 'none')"));
    expect(
        sql,
        contains(
            "'access_kept', p_subscription_status = 'none' AND v_status <> 'none'"));
    final webhook = File('supabase/functions/revenuecat-webhook/index.ts')
        .readAsStringSync();
    expect(
        webhook,
        contains(
            '!(eventType === "EXPIRATION" && applyResult?.access_kept === true)'));
  });

  // Play renews at the period end and the RENEWAL webhook follows about 37
  // seconds later; a renewing member must not read as expired meanwhile.
  test('paid access carries renewal slack, grace keeps the store expiry', () {
    final sql =
        File('supabase/migrations/291_renewal_slack_for_paid_access.sql')
            .readAsStringSync();
    expect(
        sql,
        contains("subscription_expires_at = CASE WHEN v_status = 'active'\n"
            "        THEN v_expires_at + interval '10 minutes' ELSE v_expires_at END,"));
    // The ledger and emails keep the store's own expiry.
    expect(
        sql, contains('p_product_id, p_currency, p_price, p_event_expires_at'));
    expect(sql, contains("'expires_at', p_event_expires_at"));
  });

  // RevenueCat retries every non-2xx response. Transfers carry no product to
  // validate and, with "transfer if there are no active subscriptions", move
  // no access; a transfer to a member only credits call packs paid under the
  // old store ID (docs/voice_calling_spec.md 6.3).
  test('transfer and dashboard test events are acknowledged, not retried', () {
    final webhook = File('supabase/functions/revenuecat-webhook/index.ts')
        .readAsStringSync();
    final transfer = webhook.indexOf('if (event?.type === "TRANSFER") {');
    final test = webhook.indexOf('if (event?.type === "TEST") {');
    for (final ack in [transfer, test]) {
      expect(ack, isNonNegative);
      expect(ack, greaterThan(webhook.indexOf('authHeader !==')),
          reason: 'Only authenticated deliveries are acknowledged.');
      expect(ack, lessThan(webhook.indexOf('validRevenueCatEvent(event)')));
    }
    final handler =
        webhook.substring(webhook.indexOf('async function handleTransfer('));
    expect(handler, contains('call_service_claim_unclaimed_packs'));
    expect(handler, isNot(contains('apply_revenuecat_subscription_event')),
        reason: 'A transfer never changes Premium.');
  });

  test('a paid member or a second tap cannot start another purchase', () {
    final cubit = File('lib/core/cubits/subscription/subscription_cubit.dart')
        .readAsStringSync();
    expect(cubit, contains('if (state.isLoading) return false;'));
    expect(cubit, contains('if (state.hasPaidPremium) {'));
  });
}
