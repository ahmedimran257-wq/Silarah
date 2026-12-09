import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

// The admin Money page (migration 348). Verified on staging on 30 Nov 2026 by
// replaying purchase, duplicate, refund, expiration and sandbox events and
// every staff action inside a rolled-back transaction.
void main() {
  final sql =
      File('supabase/migrations/348_finance_ledger.sql').readAsStringSync();
  final webhook =
      File('supabase/functions/revenuecat-webhook/index.ts').readAsStringSync();

  test('money tables are private and only the webhook can book payments', () {
    for (final table in [
      'finance_settings',
      'finance_price_list',
      'finance_transactions',
      'finance_expenses',
      'finance_payouts',
    ]) {
      expect(sql, contains('CREATE TABLE private.$table'));
      expect(sql,
          contains('ALTER TABLE private.$table ENABLE ROW LEVEL SECURITY'));
    }
    expect(
        sql,
        contains(
            'REVOKE ALL ON FUNCTION public.finance_record_store_event(jsonb) '
            'FROM PUBLIC, anon, authenticated;'));
    expect(
        sql,
        contains('GRANT EXECUTE ON FUNCTION '
            'public.finance_record_store_event(jsonb) TO service_role;'));
    expect(sql, contains('ON CONFLICT (provider_event_id) DO NOTHING'),
        reason: 'A redelivered event must never be booked twice.');
  });

  test('every staff money function is super admin only and audited', () {
    final functions = RegExp(r'CREATE FUNCTION public\.(admin_finance_\w+)\(')
        .allMatches(sql)
        .map((match) => match.group(1)!)
        .toList();
    expect(functions, hasLength(12));
    for (final name in functions) {
      final start = sql.indexOf('CREATE FUNCTION public.$name(');
      final end = sql.indexOf(r'$function$;', start);
      final body = sql.substring(start, end);
      expect(body, contains('PERFORM private.finance_assert_owner();'),
          reason: '$name must check super admin first.');
      expect(body, contains("SET search_path TO ''"), reason: name);
      final writes = !name.startsWith('admin_finance_overview') &&
          !name.startsWith('admin_finance_transactions') &&
          name != 'admin_finance_expenses' &&
          name != 'admin_finance_payouts';
      if (writes) {
        expect(body, contains('INSERT INTO public.admin_audit_log'),
            reason: '$name changes or exports money data and must be audited.');
      }
    }
    expect(sql, contains("public.is_active_admin(ARRAY['super_admin'])"));
  });

  test(
      'refunds are negative, removals are soft and member deletion keeps records',
      () {
    expect(sql, contains("CHECK ((kind = 'refund') = (amount < 0))"));
    expect(sql, contains('REFERENCES public.users(id) ON DELETE SET NULL'));
    expect(sql, contains('SET deleted_at = now(), deleted_by = auth.uid()'));
    expect(sql, isNot(contains('DELETE FROM private.finance')));
  });

  test(
      'the webhook books a pack before crediting minutes and retries on failure',
      () {
    final booking =
        webhook.indexOf('const moneyFailure = await recordMoney(event);');
    final credit = webhook.indexOf('"call_service_credit_pack"');
    expect(booking, isNonNegative);
    expect(credit, greaterThan(booking));
    expect(webhook, contains('if (moneyFailure) return moneyFailure;'));
    expect(
        webhook,
        contains(
            'return new Response("Internal Server Error", { status: 500 });'));
    expect(webhook,
        contains('function movesMoney(event: RevenueCatEvent): boolean'));
  });

  test('only super admins see the Money page and its actions', () {
    final access = File('admin/src/lib/access.ts').readAsStringSync();
    expect(access, contains('money: owner,'));
    expect(access, contains('manageFinance: owner,'));
    final page =
        File('admin/src/app/(staff)/money/page.tsx').readAsStringSync();
    expect(page, contains('await requireArea("money")'));
    final actions = File('admin/src/app/(staff)/actions.ts').readAsStringSync();
    expect(
        RegExp(r'assertCan\(admin, "manageFinance"\)')
            .allMatches(actions)
            .length,
        7);
  });
}
