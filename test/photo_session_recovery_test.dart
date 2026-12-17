import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:silarah/core/cubits/auth/auth_cubit.dart';
import 'package:silarah/core/cubits/auth/auth_state.dart';
import 'package:silarah/core/services/profile_photo_service.dart';
import 'package:silarah/core/services/supabase_service.dart';
import 'package:silarah/core/utils/expected_error.dart';
import 'package:supabase_flutter/supabase_flutter.dart' hide AuthState;

Map<String, Object> _session(String token, {String id = 'viewer'}) => {
      'access_token': token,
      'refresh_token': 'fixture-refresh-$token',
      'token_type': 'bearer',
      'expires_in': 3600,
      'user': {
        'id': id,
        'app_metadata': <String, dynamic>{},
        'user_metadata': <String, dynamic>{},
        'aud': 'authenticated',
        'created_at': '2026-01-01T00:00:00Z',
      },
    };

http.Response _json(int status, Map<String, Object> body) =>
    http.Response(jsonEncode(body), status,
        headers: {'content-type': 'application/json'});

class _SignedIn extends AuthCubit {
  _SignedIn() {
    emit(const AuthAuthenticated(userId: 'viewer', onboardingStep: 5));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final photos = ProfilePhotoService.instance;
  late SupabaseClient client;
  late Future<http.Response> Function() renew;
  late Future<http.Response> Function(http.Request) sign;
  final requests = <String>[];
  var refreshes = 0;

  setUp(() async {
    photos.invalidateAllPhotoUrls();
    refreshes = 0;
    requests.clear();
    renew = () async => _json(200, _session('renewed'));
    sign = (request) async {
      if (request.headers['Authorization'] != 'Bearer renewed') {
        return _json(401, {'error': 'Unauthorized.'});
      }
      return _json(200, {
        'signed_url': 'main',
        'slots': {'0': 'main', '2': 'third'},
        'urls': {'owner': 'main'}
      });
    };
    client = SupabaseClient('https://photos.example.invalid', 'fixture',
        authOptions: const AuthClientOptions(autoRefreshToken: false),
        httpClient: MockClient((request) async {
      if (request.url.path == '/auth/v1/token') {
        refreshes++;
        return renew();
      }
      expect(request.url.path, '/functions/v1/get-signed-url');
      final body = jsonDecode(request.body) as Map;
      requests.add(body['purpose'] as String);
      return sign(request);
    }));
    await client.auth.setInitialSession(jsonEncode(_session('old')));
    SupabaseService.initializeForTesting(client);
  });
  tearDown(() async {
    photos.invalidateAllPhotoUrls();
    SupabaseService.reset();
    await client.dispose();
  });

  Future<String?> one() => photos.getAuthorizedPhotoUrl(ownerUserId: 'owner');
  Future<Map<int, String>> gallery() =>
      photos.getVisiblePhotoSlots(ownerUserId: 'owner');
  Future<Map<String, String>> batch() =>
      photos.getAuthorizedPhotoUrls(ownerUserIds: ['owner', 'another']);

  test('Discovery, gallery and single reads share one refresh after a 401',
      () async {
    final ready = Completer<void>();
    final wait = Completer<void>();
    final normal = sign;
    sign = (request) async {
      if (requests.length == 3) ready.complete();
      return normal(request);
    };
    renew = () async {
      await wait.future;
      return _json(200, _session('renewed'));
    };
    final all = Future.wait<Object?>([batch(), gallery(), one()]);
    await ready.future.timeout(const Duration(seconds: 5));
    wait.complete();
    expect(await all, [
      {'owner': 'main'},
      {0: 'main', 2: 'third'},
      'main',
    ]);
    expect(refreshes, 1);
    for (final purpose in [
      'read_profile_photo',
      'read_profile_photos',
      'read_profile_gallery'
    ]) {
      expect(requests.where((p) => p == purpose), hasLength(2));
    }
    expect(await one(), 'main');
    expect(requests, hasLength(6));
  });

  test('a late 401 reuses a token already renewed by another request',
      () async {
    final started = Completer<void>();
    final released = Completer<void>();
    final normal = sign;
    sign = (request) async {
      if (requests.length == 1) {
        started.complete();
        await released.future;
      }
      return normal(request);
    };
    final pending = gallery();
    await started.future;
    expect(await one(), 'main');
    released.complete();
    expect(await pending, {0: 'main', 2: 'third'});
    expect(refreshes, 1);
  });

  test('a revoked login ends cleanly and never serves a partial cached batch',
      () async {
    final auth = _SignedIn();
    addTearDown(auth.close);
    sign = (_) async => _json(200, {'signed_url': 'cached'});
    expect(await one(), 'cached');
    sign = (_) async => _json(401, {'error': 'Unauthorized.'});
    renew = () async => _json(400, {
          'error_code': 'refresh_token_not_found',
          'msg': 'Invalid Refresh Token: Refresh Token Not Found',
        });
    final ended = auth.stream
        .where((s) => s is AuthUnauthenticated)
        .cast<AuthUnauthenticated>()
        .first;
    await expectLater(batch(), throwsA(isA<FunctionException>()));
    final state = await ended.timeout(const Duration(seconds: 5));
    expect(state.notice, 'Authentication failed. Please sign in again.');
    expect(SupabaseService.currentUserId, isNull);
    expect(await batch(), isEmpty);
    expect(refreshes, 1);
    expect(requests, hasLength(2));
  });

  test('network failure during refresh keeps the login without replaying reads',
      () async {
    renew = () async => throw const SocketException('offline');
    await expectLater(one(), throwsA(isA<FunctionException>()));
    expect(SupabaseService.currentUserId, 'viewer');
    // GoTrue applies its own backoff to the token endpoint when offline.
    expect(refreshes, greaterThanOrEqualTo(1));
    expect(requests, hasLength(1));
    renew = () async => _json(200, _session('renewed'));
    expect(await one(), 'main');
    expect(requests, hasLength(3));
  });

  test('a second 401 stops after one refresh and one replay', () async {
    sign = (_) async => _json(401, {'error': 'Unauthorized.'});
    await expectLater(one(), throwsA(isA<FunctionException>()));
    expect(requests, hasLength(2));
    expect(refreshes, 1);
    expect(SupabaseService.currentUserId, 'viewer');
  });

  for (final code in [403, 503, 429]) {
    test('$code does not refresh the login or retry a private photo', () async {
      await client.auth
          .setInitialSession(jsonEncode(_session('old', id: 'failure-$code')));
      sign = (_) async => _json(code, {'error': 'Unavailable'});
      await expectLater(
          gallery(),
          throwsA(code == 429
              ? isA<PhotoReadLimited>()
              : isA<FunctionException>()));
      expect(requests, hasLength(1));
      expect(refreshes, 0);
    });
  }

  for (final code in [200, 401]) {
    test('late $code cannot cross a change of viewer', () async {
      final started = Completer<void>();
      final released = Completer<void>();
      await client.auth
          .setInitialSession(jsonEncode(_session('old', id: 'first')));
      sign = (_) async {
        started.complete();
        await released.future;
        return _json(code, {'signed_url': 'private'});
      };
      final pending = one();
      await started.future;
      await client.auth
          .setInitialSession(jsonEncode(_session('other', id: 'second')));
      released.complete();
      await expectLater(pending,
          throwsA(code == 401 ? isA<FunctionException>() : isA<StateError>()));
      expect(refreshes, 0);
      expect(requests, hasLength(1));
      expect(SupabaseService.currentUserId, 'second');
    });
  }

  test('missing and expired auth sessions are recognized as ended', () {
    for (final code in ['session_not_found', 'session_expired']) {
      expect(
          isInvalidRefreshToken(AuthApiException('Session ended', code: code)),
          isTrue);
    }
  });
}
