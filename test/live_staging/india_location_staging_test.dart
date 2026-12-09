// Run explicitly with flutter test test/live_staging/india_location_staging_test.dart.
// Supply STAGING_SUPABASE_URL, STAGING_SUPABASE_ANON_KEY and a disposable
// STAGING_ACCESS_TOKEN in the environment. No member records are queried.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:silarah/core/services/country_context_service.dart';
import 'package:silarah/core/services/location_service.dart';
import 'package:silarah/core/services/supabase_service.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

const cases = <String, List<String>>{
  'Andhra Pradesh': ['Vijayawada', 'Lepakshi'],
  'Arunachal Pradesh': ['Itanagar', 'Hong'],
  'Assam': ['Guwahati', 'Sualkuchi'],
  'Bihar': ['Patna', 'Kesariya'],
  'Chhattisgarh': ['Raipur', 'Sirpur'],
  'Goa': ['Panaji', 'Assagao'],
  'Gujarat': ['Ahmedabad', 'Adalaj'],
  'Haryana': ['Gurugram', 'Rakhigarhi'],
  'Himachal Pradesh': ['Shimla', 'Chitkul'],
  'Jharkhand': ['Ranchi', 'Netarhat'],
  'Karnataka': ['Mysuru', 'Hampi'],
  'Kerala': ['Kochi', 'Kumarakom'],
  'Madhya Pradesh': ['Bhopal', 'Sanchi'],
  'Maharashtra': ['Pune', 'Ralegan Siddhi'],
  'Manipur': ['Imphal', 'Andro'],
  'Meghalaya': ['Shillong', 'Mawlynnong'],
  'Mizoram': ['Aizawl', 'Reiek'],
  'Nagaland': ['Kohima', 'Khonoma'],
  'Odisha': ['Bhubaneswar', 'Raghurajpur'],
  'Punjab': ['Amritsar', 'Kila Raipur'],
  'Rajasthan': ['Jaipur', 'Samode'],
  'Sikkim': ['Gangtok', 'Yuksom'],
  'Tamil Nadu': ['Coimbatore', 'Poompuhar'],
  'Telangana': ['Warangal', 'Pochampally'],
  'Tripura': ['Agartala', 'Vanghmun'],
  'Uttar Pradesh': ['Lucknow', 'Barsana'],
  'Uttarakhand': ['Dehradun', 'Mana'],
  'West Bengal': ['Kolkata', 'Kamarpukur'],
  'Andaman and Nicobar Islands': ['Sri Vijaya Puram', 'Wandoor'],
  'Chandigarh': ['Chandigarh', 'Dhanas'],
  'Dadra and Nagar Haveli and Daman and Diu': ['Silvassa', 'Dadra'],
  'Delhi': ['New Delhi', 'Kanjhawala'],
  'Jammu and Kashmir': ['Srinagar', 'Aru'],
  'Ladakh': ['Leh', 'Diskit'],
  'Lakshadweep': ['Kavaratti', 'Agatti'],
  'Puducherry': ['Puducherry', 'Villianur'],
};
const aliases = <String, List<String>>{
  'Sualkuchi': ['Soalkuchi'],
  'Panaji': ['Panjim'],
  'Chitkul': ['Chitkal'],
  'Netarhat': ['Neturhat'],
  'Samode': ['Samod'],
  'Sri Vijaya Puram': ['Port Blair'],
  'Pochampally': ['Pochampalli', 'Bhoodan Pochampally'],
  'Wandoor': ['Wandur'],
  'Kila Raipur': ['Qila Raipur', 'Kila Raypur'],
  'Gurugram': ['Gurgaon'],
  'Poompuhar': ['Puhar', 'Kaveripoompattinam', 'Kaveripattinam'],
};
const districts = <String, String>{
  'Sirpur': 'mahasamund',
  'Wandoor': 'andaman',
  'Kamarpukur': 'hugli|hooghly|goghat',
  'Poompuhar': 'mayiladuthurai|nagapattinam|sirkali',
  'Aru': 'anantnag|pahalgam',
  'Mana': 'chamoli',
  'Pochampally': 'yadadri|bhuvanagiri|bhongir',
};

void main() {
  test(
      'signup can find and save a town and a smaller settlement in each Indian state and UT',
      () async {
    final env = Platform.environment;
    final url = env['STAGING_SUPABASE_URL']!;
    expect(Uri.parse(url).host, 'ykmgkrveucslglxvcyss.supabase.co');
    final token = env['STAGING_ACCESS_TOKEN']!;
    final client = SupabaseClient(url, env['STAGING_SUPABASE_ANON_KEY']!,
        accessToken: () async => token);
    SupabaseService.initializeForTesting(client);
    addTearDown(() async {
      SupabaseService.reset();
      await client.dispose();
    });
    final failures = <String>[];
    final window = Stopwatch()..start();
    var count = 0;
    for (final entry in cases.entries) {
      final states = await CountryContextService.instance
          .searchRegions(entry.key, countryCode: 'IN');
      final selectedState = states.singleWhere(
          (region) => region.countryCode == 'IN' && region.name == entry.key);
      for (final query in entry.value) {
        // Stay below the normal member limit of 30 searches/resolves per minute.
        if (count > 0 && count % 24 == 0) {
          final rest = const Duration(seconds: 62) - window.elapsed;
          if (!rest.isNegative) await Future<void>.delayed(rest);
          window.reset();
        }
        count++;
        try {
          final places = await CountryContextService.instance.searchCities(
              query,
              countryCode: 'IN',
              regionName: selectedState.name);
          final expected = {
            query.toLowerCase(),
            ...?aliases[query]?.map((name) => name.toLowerCase())
          };
          final needed = districts[query];
          final place = places.firstWhere((p) {
            final name = p.city.split(' (').first.trim().toLowerCase();
            return p.state == entry.key &&
                expected.contains(name) &&
                (needed == null ||
                    RegExp(needed, caseSensitive: false)
                        .hasMatch('${p.district} ${p.city}'));
          });
          final resolved = await LocationService.resolveCity(place);
          expect(resolved.isSuccess, isTrue);
          final stored = await client
              .from('cities')
              .select('latitude,longitude')
              .eq('id', int.parse(resolved.cityId!))
              .single();
          expect(stored['latitude'], closeTo(place.lat, 0.0001));
          expect(stored['longitude'], closeTo(place.lng, 0.0001));
        } catch (error) {
          failures.add('${entry.key} / $query ($error)');
        }
      }
    }
    expect(failures, isEmpty, reason: failures.join('\n'));
    expect(count, 72);
  },
      timeout: const Timeout(Duration(minutes: 15)),
      skip: Platform.environment['STAGING_ACCESS_TOKEN'] == null
          ? 'Requires an authenticated staging test fixture.'
          : false);
}
