import 'package:flutter/foundation.dart';

import '../../core/config/app_config.dart';

export '../../l10n/india_pilot.dart';

// Match each explicit opt-in to its own backend. A test flag can never
// activate the tools against the live database.
bool memberToolsEnabled({
  required String url,
  required String stagingRef,
  required String releaseRef,
  required bool release,
  required bool stagingOptIn,
  required bool releaseOptIn,
}) {
  if (stagingOptIn == releaseOptIn) return false;
  // Only the validated build script for this target should supply a ref.
  if (release != releaseOptIn ||
      (release ? stagingRef : releaseRef).isNotEmpty) {
    return false;
  }
  final ref = release ? releaseRef : stagingRef;
  return RegExp(r'^[a-z0-9]{20}$').hasMatch(ref) &&
      url == 'https://$ref.supabase.co';
}

bool get pilotEnabled => memberToolsEnabled(
      url: AppConfig.supabaseUrl,
      release: kReleaseMode,
      stagingRef: const String.fromEnvironment('SILARAH_MEMBER_STAGING_REF'),
      releaseRef: const String.fromEnvironment('SILARAH_MEMBER_RELEASE_REF'),
      stagingOptIn: const bool.fromEnvironment('SILARAH_INDIA_PILOT'),
      releaseOptIn: const bool.fromEnvironment('SILARAH_INDIA_MEMBER_TOOLS'),
    );
