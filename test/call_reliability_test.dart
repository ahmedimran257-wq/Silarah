import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:silarah/features/calls/call_api.dart';
import 'package:silarah/features/calls/call_controller.dart';
import 'package:silarah/features/calls/call_notifications.dart';
import 'package:silarah/features/calls/call_platform.dart';
import 'package:silarah/l10n/calling_ui_copy.dart';
import 'package:stream_video/stream_video.dart' as sv;

const _ok = sv.Result.success(sv.none);
final _no = sv.Result<sv.None>.error('device not available');
const _speaker = sv.RtcMediaDevice(
    id: 'speaker', label: 'Speaker', kind: sv.RtcMediaDeviceKind.audioOutput);

class _State extends Fake implements sv.CallState {
  @override
  List<sv.CallParticipantState> get callParticipants => const [];
}

class _Emitter extends Fake implements sv.StateEmitter<sv.CallState> {
  @override
  sv.CallState get value => _State();
}

class _Media extends Fake implements sv.Call {
  final mic = <bool>[];
  final outputs = <String>[];
  Future<sv.Result<sv.None>> Function() respond = () async => _ok;
  @override
  sv.StateEmitter<sv.CallState> get state => _Emitter();
  @override
  Future<sv.Result<sv.None>> setMicrophoneEnabled({
    required bool enabled,
    sv.AudioConstraints? constraints,
    bool? stopTrackOnMute,
  }) {
    mic.add(enabled);
    return respond();
  }

  @override
  Future<sv.Result<sv.None>> setAudioOutputDevice(sv.RtcMediaDevice device) {
    outputs.add(device.id);
    return respond();
  }
}

class _Phone extends CallPlatform {
  final bus = StreamController<CallEvent>.broadcast(sync: true);
  final indicators = <bool>[];
  final routes = <String>[];
  final proximity = <bool>[];
  final services = <String>[];
  bool allowRoute = true;
  bool running = false;
  final starting = Completer<void>();
  final unblock = Completer<void>();
  String? ring;
  @override
  Stream<CallEvent> get events => bus.stream;
  @override
  Future<String?> pendingRing() async => ring;
  @override
  Future<void> updateCall(
      {String? text, DateTime? connectedAt, bool? muted}) async {
    if (muted != null) indicators.add(muted);
  }

  @override
  Future<bool> setAudioRoute(String route) async {
    routes.add(route);
    return allowRoute;
  }

  @override
  Future<void> setProximity(bool enabled) async => proximity.add(enabled);
  @override
  Future<bool> startCall(
      {required String requestId,
      required String name,
      required bool outgoing,
      required String text,
      required String muteLabel,
      required String unmuteLabel,
      DateTime? connectedAt,
      bool muted = false}) async {
    services.add('start $requestId');
    if (!starting.isCompleted) starting.complete();
    await unblock.future;
    running = true;
    return true;
  }

  @override
  Future<void> stopCall() async {
    services.add('stop');
    running = false;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Phone phone;
  late _Media media;
  late CallController controller;
  late List<sv.RtcMediaDevice> devices;
  late String status;
  Future<void> flush() => Future<void>.delayed(Duration.zero);
  void telecom() =>
      phone.bus.add(const CallEvent('telecom', {'available': true}));
  void hold(bool active) =>
      phone.bus.add(CallEvent('phoneCall', {'active': active}));
  CallController normal() {
    controller.dispose();
    return controller = CallController(
        platform: phone,
        api: CallApi(
            invoke: (body) async => {
                  'outcome': body['action'] == 'start' ? 'ringing' : status,
                  'request_id': body['match_id'],
                  'ring_seconds': 30,
                }));
  }

  String incoming({String id = 'ring', int seconds = 30}) => IncomingCallPush(
        requestId: id,
        matchId: 'match',
        callerName: 'Test',
        declineToken: '',
        expiresAt: DateTime.now().add(Duration(seconds: seconds)),
        forUser: 'recipient',
      ).toPayload();

  setUp(() async {
    WidgetsBinding.instance
        .handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    SharedPreferences.setMockInitialValues({});
    phone = _Phone();
    media = _Media();
    status = 'ringing';
    devices = [_speaker];
    controller = CallController.withMedia(media,
        platform: phone, outputs: () async => devices);
  });
  tearDown(() async {
    controller.dispose();
    await phone.bus.close();
  });

  test('rejected mute and thrown unmute preserve mic and notification',
      () async {
    media.respond = () async => _no;
    await controller.toggleMute();
    expect(controller.muted, isFalse);
    expect(controller.audioError, contains('still on'));
    expect(phone.indicators, isEmpty);
    media.respond = () async => _ok;
    await controller.toggleMute();
    expect(controller.muted, isTrue);
    expect(controller.audioError, isNull);
    media.respond = () async => throw StateError('disconnected');
    await controller.toggleMute();
    expect(controller.muted, isTrue);
    expect(controller.audioError, contains('off'));
    expect(phone.indicators, [true]);
    media.respond = () async => _ok;
    await controller.toggleMute();
    expect(phone.indicators, [true, false]);
    expect(media.mic, [false, false, true, true]);
  });
  test(
      'rapid taps share a pending operation, late result after hang-up is ignored',
      () async {
    final answer = Completer<sv.Result<sv.None>>();
    media.respond = () => answer.future;
    final pending = controller.toggleMute();
    await controller.toggleMute();
    expect(controller.muted, isFalse);
    expect(controller.mutePending, isTrue);
    expect(phone.indicators, isEmpty);
    await controller.hangUp();
    answer.complete(_ok);
    await pending;
    expect(media.mic, [false]);
    expect(phone.indicators, isEmpty);
    expect(controller.phase, CallPhase.ended);
  });
  test('an interruption and resume preserve a pending user mute', () async {
    final answer = Completer<sv.Result<sv.None>>();
    media.respond = () => answer.future;
    final pending = controller.toggleMute();
    hold(true);
    await flush();
    expect(media.mic, [false]);
    answer.complete(_ok);
    await pending;
    await flush();
    expect(controller.onHold, isTrue);
    hold(false);
    await flush();
    expect(media.mic, [false, false, false]);
    expect(controller.muted, isTrue);
    expect(controller.onHold, isFalse);
  });
  test('failed hold ends the call instead of promising privacy', () async {
    media.respond = () async => _no;
    hold(true);
    await flush();
    expect(controller.phase, CallPhase.ended);
    expect(controller.onHold, isFalse);
  });
  test('failed resume leaves the mic off and permits manual retry', () async {
    hold(true);
    await flush();
    media.respond = () async => _no;
    hold(false);
    await flush();
    expect(controller.muted, isTrue);
    expect(phone.indicators, [true]);
    media.respond = () async => _ok;
    await controller.toggleMute();
    expect(controller.muted, isFalse);
  });
  test('missing headset and rejected Telecom route do not switch audio',
      () async {
    telecom();
    await controller.setRoute(CallAudioRoute.bluetooth);
    expect(phone.routes, isEmpty);
    phone.allowRoute = false;
    await controller.setRoute(CallAudioRoute.speaker);
    expect(phone.routes, ['speaker']);
    expect(media.outputs, isEmpty);
    expect(controller.route, CallAudioRoute.earpiece);
    expect(phone.proximity, isEmpty);
  });
  test(
      'failed engine change restores Android route; successful retry updates proximity',
      () async {
    telecom();
    media.respond = () async => _no;
    await controller.setRoute(CallAudioRoute.speaker);
    expect(controller.route, CallAudioRoute.earpiece);
    expect(phone.routes, ['speaker', 'earpiece']);
    expect(phone.proximity, isEmpty);
    media.respond = () async => _ok;
    await controller.setRoute(CallAudioRoute.speaker);
    expect(controller.route, CallAudioRoute.speaker);
    expect(phone.proximity, [false]);
    expect(controller.audioError, isNull);
  });
  test('late route completion after hang-up never changes proximity', () async {
    final answer = Completer<sv.Result<sv.None>>();
    media.respond = () => answer.future;
    final change = controller.setRoute(CallAudioRoute.speaker);
    await flush();
    await controller.hangUp();
    answer.complete(_ok);
    await change;
    expect(controller.route, CallAudioRoute.earpiece);
    expect(phone.proximity, [false]);
  });
  test('launcher resumes the same live ring without extending it or answering',
      () async {
    normal();
    await CallNotifications.rememberSignedInUser('recipient');
    phone.ring = incoming();
    final until = IncomingCallPush.fromPayload(phone.ring)!.expiresAt;
    await controller.restoreIncomingRing(currentUser: () => 'recipient');
    expect(controller.phase, CallPhase.incoming);
    expect(controller.screenShown, isTrue);
    expect(controller.ringEndsAt, until);
    expect(controller.takeAnswerOnShow(), isNull);
    await controller.restoreIncomingRing(currentUser: () => 'recipient');
    expect(controller.ringEndsAt, until);
  });
  test('a native decline during the server lookup cannot reopen a ring',
      () async {
    controller.dispose();
    final lookup = Completer<void>();
    final reply = Completer<Map<String, dynamic>>();
    controller = CallController(
        platform: phone,
        api: CallApi(invoke: (_) {
          lookup.complete();
          return reply.future;
        }));
    await CallNotifications.rememberSignedInUser('recipient');
    phone.ring = incoming();
    final restore =
        controller.restoreIncomingRing(currentUser: () => 'recipient');
    await lookup.future;
    phone.ring = null;
    reply.complete({'outcome': 'ringing'});
    await restore;
    expect(controller.busy, isFalse);
  });
  test('a notification Answer takes precedence over the launcher', () async {
    normal();
    await CallNotifications.rememberSignedInUser('recipient');
    phone.ring = incoming();
    final restore =
        controller.restoreIncomingRing(currentUser: () => 'recipient');
    controller.presentIncoming(IncomingCallPush.fromPayload(phone.ring)!,
        answer: true);
    await restore;
    expect(controller.takeAnswerOnShow(), 'ring');
    expect(controller.takeAnswerOnShow(), isNull);
  });
  test(
      'launcher ignores wrong account, expired, remotely answered and locally ended rings',
      () async {
    normal();
    await CallNotifications.rememberSignedInUser('recipient');
    phone.ring = incoming();
    await controller.restoreIncomingRing(currentUser: () => 'other');
    expect(controller.busy, isFalse);
    phone.ring = incoming(seconds: -1);
    await controller.restoreIncomingRing(currentUser: () => 'recipient');
    expect(controller.busy, isFalse);
    phone.ring = incoming();
    status = 'active';
    await controller.restoreIncomingRing(currentUser: () => 'recipient');
    expect(controller.busy, isFalse);
    status = 'ringing';
    await CallNotifications.cancel('ring');
    await controller.restoreIncomingRing(currentUser: () => 'recipient');
    expect(controller.busy, isFalse);
  });
  test('hang-up during launch stops late service before a new call can start',
      () async {
    normal();
    await controller.startOutgoing(toMatchId: 'first', name: 'Test');
    await phone.starting.future;
    controller.didChangeAppLifecycleState(AppLifecycleState.resumed);
    await controller.hangUp();
    await controller.startOutgoing(toMatchId: 'second', name: 'Test');
    phone.unblock.complete();
    await flush();
    expect(phone.services, ['start first', 'stop', 'start second']);
    expect(phone.running, isTrue);
    await controller.onSignedOut();
    expect(phone.running, isFalse);
    expect(phone.services.last, 'stop');
  });
  test('no service after a delayed start completes following hang-up',
      () async {
    normal();
    await controller.startOutgoing(toMatchId: 'test', name: 'Test');
    await phone.starting.future;
    await controller.hangUp();
    phone.unblock.complete();
    await flush();
    expect(phone.services, ['start test', 'stop']);
    expect(phone.running, isFalse);
  });
  test('all call locales explain failed mic and route actions', () {
    for (final copy in callingUiCopy.values) {
      for (final key in [
        'Microphone is off. Try again.',
        'Microphone is still on. Try again.',
        'Audio device unavailable. Try again.'
      ]) {
        expect(copy[key], isNotEmpty);
      }
    }
  });
}
