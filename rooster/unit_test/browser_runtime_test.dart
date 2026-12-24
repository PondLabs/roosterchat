import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:rooster/browser_runtime.dart';
import 'package:test/test.dart';

SurfaceSpec _spec({PrivacyMode privacy = PrivacyMode.persistent}) {
  return SurfaceSpec(
    profileKey: ProfileKey('account-a'),
    presentation: PresentationMode.embedded,
    privacy: privacy,
    initialNavigation: NavigationRequest(url: 'https://widget.test/index'),
    policy: SurfacePolicy(allowedOrigins: ['https://widget.test']),
  );
}

Future<void> _flushEvents() => Future<void>.delayed(Duration.zero);

void main() {
  test('enforces navigation policy and normalizes external routing', () async {
    final runtime = FakeBrowserRuntime();
    final events = <SurfaceEvent>[];
    final subscription = runtime.events().listen(events.add);
    final surface = await runtime.open(
      SurfaceSpec(
        profileKey: ProfileKey('account-a'),
        presentation: PresentationMode.embedded,
        privacy: PrivacyMode.persistent,
        initialNavigation: NavigationRequest(url: 'https://widget.test/index'),
        policy: SurfacePolicy(
          allowedOrigins: ['https://widget.test'],
          allowedLoopbackOrigins: [
            'http://127.0.0.1:43123',
            'http://[::1]:43123',
          ],
          allowExternalNavigation: true,
        ),
      ),
    );
    await _flushEvents();
    events.clear();

    await runtime.command(
      surface,
      NavigateCommand(
        sequence: 1,
        navigation: NavigationRequest(url: 'https://widget.test/path'),
      ),
    );
    await runtime.command(
      surface,
      NavigateCommand(
        sequence: 2,
        navigation: NavigationRequest(
          url: 'https://sso.example/login',
          disposition: NavigationDisposition.external,
          userInitiated: true,
        ),
      ),
    );
    await runtime.command(
      surface,
      NavigateCommand(
        sequence: 3,
        navigation: NavigationRequest(url: 'https://evil.example/redirect'),
      ),
    );
    await runtime.command(
      surface,
      NavigateCommand(
        sequence: 4,
        navigation: NavigationRequest(
          url: 'https://sso.example/login',
          userInitiated: true,
        ),
      ),
    );
    await _flushEvents();

    expect(events, hasLength(4));
    expect(
      (events[0] as NavigationEvent).navigation.outcome,
      NavigationOutcome.allowed,
    );
    expect(
      (events[1] as NavigationEvent).navigation.outcome,
      NavigationOutcome.external,
    );
    expect(
      (events[2] as NavigationEvent).navigation.outcome,
      NavigationOutcome.blocked,
    );
    expect(
      (events[3] as NavigationEvent).navigation.outcome,
      NavigationOutcome.external,
    );
    await subscription.cancel();
  });

  test('rejects unsafe URLs and undeclared policy origins', () {
    expect(
      () => NavigationRequest(url: 'file:///C:/secret'),
      throwsA(
        isA<BrowserRuntimeException>().having(
          (error) => error.code,
          'code',
          BrowserRuntimeErrorCode.invalidSpec,
        ),
      ),
    );
    expect(
      () => NavigationRequest(url: 'https://widget.test:'),
      throwsA(isA<BrowserRuntimeException>()),
    );
    expect(
      () => SurfacePolicy(allowedOrigins: ['http://widget.test']),
      throwsA(isA<BrowserRuntimeException>()),
    );
    expect(
      () => SurfacePolicy(allowedLoopbackOrigins: ['http://127.0.0.1']),
      throwsA(isA<BrowserRuntimeException>()),
    );
    expect(
      SurfacePolicy().allowsUrl('rooster://fixture'),
      isTrue,
    );
    expect(
      SurfacePolicy().allowsUrl('rooster://fixture?redirect=https://evil'),
      isFalse,
    );
  });

  test('round-trips popup request user gesture metadata', () {
    final event = SurfaceEvent.fromJson({
      'type': 'popup_request',
      'payload': {
        'surface_id': 4,
        'sequence': 2,
        'request_id': 'popup-4-1',
        'url': 'https://sso.example/login',
        'user_gesture': true,
      },
    });
    expect(event, isA<PopupRequestEvent>());
    expect((event as PopupRequestEvent).userGesture, isTrue);
    expect(event.toJson()['payload'], containsPair('user_gesture', true));
  });

  test('round-trips frame ring names, input modifiers and text, and cursors',
      () {
    final event = SurfaceEvent.fromJson({
      'type': 'frame_ready',
      'payload': {
        'surface_id': 3,
        'sequence': 4,
        'frame': {
          'slot': 1,
          'width': 640,
          'height': 360,
          'stride': 2560,
          'format': 'rgba_premultiplied',
          'sequence': 9,
          'buffer': 'rooster-cef-10-ab-3-1',
        },
      },
    }) as FrameReadyEvent;
    expect(event.frame.buffer, 'rooster-cef-10-ab-3-1');
    expect(event.frame.format, PixelFormat.rgbaPremultiplied);
    expect(
      event.frame.toJson(),
      containsPair('buffer', 'rooster-cef-10-ab-3-1'),
    );
    // Fixture frames have no ring behind them.
    final fixture = FrameReference(
      slot: 0,
      width: 2,
      height: 2,
      stride: 8,
      format: PixelFormat.bgraPremultiplied,
      sequence: 1,
    );
    expect(fixture.toJson().containsKey('buffer'), isFalse);
    expect(FrameReference.fromJson(fixture.toJson()).buffer, isNull);
    expect(
      () => FrameReference.fromJson({...fixture.toJson(), 'buffer': 7}),
      throwsA(isA<ProtocolException>()),
    );

    final pointer = InputEvent.fromJson(
      InputEvent.pointer(
        kind: PointerKind.down,
        x: 1,
        y: 2,
        buttons: 1,
        modifiers: InputModifiers.shift | InputModifiers.control,
      ).toJson(),
    ) as PointerInput;
    expect(pointer.modifiers, InputModifiers.shift | InputModifiers.control);
    // Senders that predate modifiers omit them.
    final plain = InputEvent.fromJson({
      'type': 'pointer',
      'payload': {'kind': 'move', 'x': 1, 'y': 2},
    }) as PointerInput;
    expect(plain.modifiers, 0);

    final typed = InputEvent.fromJson(
      InputEvent.keyboard(
        key: '@',
        code: 'KeyQ',
        modifiers: InputModifiers.control | InputModifiers.alt,
        pressed: true,
        text: '@',
      ).toJson(),
    ) as KeyboardInput;
    expect(typed.text, '@');
    final released =
        InputEvent.keyboard(key: 'q', code: 'KeyQ', pressed: false);
    expect(released.toJson()['payload'], isNot(contains('text')));
    expect(
      (InputEvent.fromJson(released.toJson()) as KeyboardInput).text,
      isNull,
    );

    final cursor = SurfaceEvent.fromJson({
      'type': 'cursor_changed',
      'payload': {'surface_id': 3, 'sequence': 5, 'cursor': 'pointer'},
    });
    expect(cursor, isA<CursorChangedEvent>());
    expect((cursor as CursorChangedEvent).cursor, 'pointer');
    expect(cursor.toJson()['payload'], containsPair('cursor', 'pointer'));
  });

  test(
    'round-trips recursive binary script values and immutable policy data',
    () {
      final envelope = ScriptEnvelope(
        source: ScriptSource.page,
        origin: 'https://widget.test',
        channel: 'widget',
        requestId: 'request-1',
        value: {
          'nested': [
            Uint8List.fromList([1, 2, 3]),
            {
              'deep': BrowserRuntimeBlob(Uint8List.fromList([4, 5])),
            },
          ],
        },
      );
      final decoded = ScriptEnvelope.fromJson(
        Map<String, dynamic>.from(
          jsonDecode(jsonEncode(envelope.toJson())) as Map,
        ),
      );
      final nested = decoded.value as Map;
      final values = nested['nested']! as List<dynamic>;
      expect(values[0], orderedEquals([1, 2, 3]));
      expect(values[1], isA<Map>());
      final blob = (values[1] as Map)['deep'] as BrowserRuntimeBlob;
      expect(blob.bytes, orderedEquals([4, 5]));

      final privateSpec = _spec(privacy: PrivacyMode.privateContext);
      expect(privateSpec.toJson()['privacy'], 'private');
      expect(
        SurfaceSpec.fromJson(
          Map<String, dynamic>.from(
            jsonDecode(jsonEncode(privateSpec.toJson())) as Map,
          ),
        ).privacy,
        PrivacyMode.privateContext,
      );
    },
  );

  test('rejects malformed, oversized, and unknown framed messages', () {
    final codec = FramedCodec('nonce', maxFrameBytes: 256);
    final encoded = codec.encode(const AckWireMessage(1));
    expect(codec.decode(encoded), isA<AckWireMessage>());
    expect(codec.decodeNext(encoded.sublist(0, encoded.length - 1)), isNull);

    final malformedBody = utf8.encode('{"version":1,"nonce":"nonce"');
    final malformed = _frame(malformedBody);
    expect(() => codec.decode(malformed), throwsA(isA<ProtocolException>()));

    final unknownBody = utf8.encode(
      jsonEncode({
        'version': browserRuntimeProtocolVersion,
        'nonce': 'nonce',
        'message': {'type': 'future', 'payload': {}},
      }),
    );
    expect(
      () => codec.decode(_frame(unknownBody)),
      throwsA(
        isA<ProtocolException>().having(
          (error) => error.code,
          'code',
          'unknown_message_type',
        ),
      ),
    );

    final oversized = Uint8List(4 + 257);
    ByteData.sublistView(oversized).setUint32(0, 257, Endian.big);
    expect(
      () => codec.decode(oversized),
      throwsA(
        isA<ProtocolException>().having(
          (error) => error.code,
          'code',
          'frame_too_large',
        ),
      ),
    );
  });

  test('round-trips transport heartbeat messages', () {
    final codec = FramedCodec('nonce');
    final heartbeat = codec.encode(const HeartbeatWireMessage(7));
    expect(
      codec.decode(heartbeat),
      isA<HeartbeatWireMessage>()
          .having((message) => message.requestId, 'id', 7),
    );
    final acknowledgement = codec.encode(const HeartbeatAckWireMessage(7));
    expect(
      codec.decode(acknowledgement),
      isA<HeartbeatAckWireMessage>()
          .having((message) => message.requestId, 'id', 7),
    );
  });

  test('permission_denied and capture_denied round-trip on the wire', () {
    for (final kind in [
      FailureKind.permissionDenied,
      FailureKind.captureDenied,
    ]) {
      final failure = SurfaceFailure(kind, 'sanitized');
      final decoded = SurfaceFailure.fromJson(
        Map<String, dynamic>.from(
          jsonDecode(jsonEncode(failure.toJson())) as Map,
        ),
      );
      expect(decoded.kind, kind);
    }
  });
}

Uint8List _frame(List<int> body) {
  final frame = Uint8List(body.length + 4);
  ByteData.sublistView(frame).setUint32(0, body.length, Endian.big);
  frame.setRange(4, frame.length, body);
  return frame;
}
