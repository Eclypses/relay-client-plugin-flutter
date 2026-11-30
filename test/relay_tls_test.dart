import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:mte_relay/mte_relay.dart';
import 'package:mte_relay/mte_relay_method_channel.dart';
import 'package:mte_relay/mte_relay_platform_interface.dart';

import 'helpers/fake_mte_relay_client_plugin_platform.dart';

// Stand-in DER bytes: the Dart side only moves them, the native side parses them.
final _derA = Uint8List.fromList(List<int>.generate(300, (i) => (i * 7) & 0xff));
final _derB = Uint8List.fromList(List<int>.generate(260, (i) => (i * 13 + 5) & 0xff));

String _pem(Uint8List der) {
  final body = base64.encode(der);
  final lines = [for (var i = 0; i < body.length; i += 64) body.substring(i, i + 64 > body.length ? body.length : i + 64)];
  return '-----BEGIN CERTIFICATE-----\n${lines.join('\n')}\n-----END CERTIFICATE-----\n';
}

Uint8List _bytes(String text) => Uint8List.fromList(utf8.encode(text));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('RelayTlsOptions.toMap', () {
    test('a PKCS#12 identity crosses the channel as bytes and password', () {
      final p12 = Uint8List.fromList([1, 2, 3]);
      final map = RelayTlsOptions(clientIdentity: RelayClientIdentity.pkcs12(p12, 'secret')).toMap();
      expect(map['identity'], {'kind': 'pkcs12', 'data': p12, 'password': 'secret', 'alias': null});
      expect(map['trustedCertificates'], isNull);
    });

    test('a keychain identity crosses as its alias only', () {
      final map = RelayTlsOptions(clientIdentity: RelayClientIdentity.keychain('worker')).toMap();
      expect(map['identity'], {'kind': 'keychain', 'data': null, 'password': null, 'alias': 'worker'});
    });

    test('toString never shows the password', () {
      final identity = RelayClientIdentity.pkcs12(Uint8List.fromList([1, 2]), 'hunter2');
      expect(identity.toString(), isNot(contains('hunter2')));
      expect(RelayClientIdentity.keychain('worker').toString(), contains('worker'));
    });

    test('the identity copies the caller bytes', () {
      final p12 = Uint8List.fromList([1, 2, 3]);
      final identity = RelayClientIdentity.pkcs12(p12, 'x');
      p12[0] = 9;
      expect((identity.toMap()['data'] as Uint8List)[0], 1);
    });

    test('empty PKCS#12 bytes and an empty alias are refused at once', () {
      expect(() => RelayClientIdentity.pkcs12(Uint8List(0), 'x'), throwsArgumentError);
      expect(() => RelayClientIdentity.keychain(''), throwsArgumentError);
    });

    test('DER passes through unchanged and PEM becomes DER', () {
      final map = RelayTlsOptions(trustedCertificates: [_derA, _bytes(_pem(_derB))]).toMap();
      expect(map['trustedCertificates'], [_derA, _derB]);
    });

    test('a PEM bundle gives one DER per certificate, other blocks ignored', () {
      final bundle = '${_pem(_derA)}-----BEGIN PRIVATE KEY-----\nAAAA\n-----END PRIVATE KEY-----\n'
          '${_pem(_derB).replaceAll('\n', '\r\n')}';
      final map = RelayTlsOptions(trustedCertificates: [_bytes(bundle)]).toMap();
      expect(map['trustedCertificates'], [_derA, _derB]);
    });

    test('an empty list means the platform trust', () {
      expect(const RelayTlsOptions(trustedCertificates: []).toMap()['trustedCertificates'], isNull);
    });

    test("an empty CERTIFICATE block names the caller's list position", () {
      final empty = _bytes('${_pem(_derA)}-----BEGIN CERTIFICATE-----\n-----END CERTIFICATE-----\n');
      expect(
          () => RelayTlsOptions(trustedCertificates: [_derB, empty]).toMap(),
          throwsA(isA<RelayConfigurationException>()
              .having((e) => e.message, 'message', 'trustedCertificates[1] holds an empty CERTIFICATE block.')));
    });

    test('PEM without a certificate, bad base64 or empty bytes is a configuration error', () {
      final key = _bytes('-----BEGIN PRIVATE KEY-----\nAAAA\n-----END PRIVATE KEY-----\n');
      final bad = _bytes('-----BEGIN CERTIFICATE-----\n@@@@\n-----END CERTIFICATE-----\n');
      for (final input in [key, bad, Uint8List(0)]) {
        expect(() => RelayTlsOptions(trustedCertificates: [input]).toMap(),
            throwsA(isA<RelayConfigurationException>()));
      }
    });
  });

  group('method channel', () {
    const methods = MethodChannel('mte_relay/methods');
    final calls = <MethodCall>[];

    setUp(() {
      calls.clear();
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(methods, (call) async {
        calls.add(call);
        return null;
      });
      messenger.setMockMethodCallHandler(const MethodChannel('mte_relay/events'), (_) async => null);
    });

    tearDown(() {
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(methods, null);
      messenger.setMockMethodCallHandler(const MethodChannel('mte_relay/events'), null);
    });

    test('configureTls sends the identity and DER certificates', () async {
      final p12 = Uint8List.fromList([4, 5, 6]);
      await MethodChannelMteRelayClientPlugin().configureTls(RelayTlsOptions(
        clientIdentity: RelayClientIdentity.pkcs12(p12, 'pw'),
        trustedCertificates: [_bytes(_pem(_derA))],
      ));
      expect(calls.single.method, 'configureTls');
      expect(calls.single.arguments, {
        'identity': {'kind': 'pkcs12', 'data': p12, 'password': 'pw', 'alias': null},
        'trustedCertificates': [_derA],
      });
    });

    test('setClientIdentity sends the identity, or null for none', () async {
      final plugin = MethodChannelMteRelayClientPlugin();
      await plugin.setClientIdentity(RelayClientIdentity.keychain('worker'));
      await plugin.setClientIdentity(null);
      expect(calls.map((c) => c.method), ['setClientIdentity', 'setClientIdentity']);
      expect((calls[0].arguments as Map)['identity'], containsPair('alias', 'worker'));
      expect(calls[1].arguments, {'identity': null});
    });
  });

  group('MteRelayClient', () {
    late MteRelayClientPluginPlatform original;
    late FakeMteRelayClientPluginPlatform fake;
    late MteRelayClient client;

    setUp(() {
      original = MteRelayClientPluginPlatform.instance;
      fake = FakeMteRelayClientPluginPlatform();
      MteRelayClientPluginPlatform.instance = fake;
      client = MteRelayClient();
    });

    tearDown(() async {
      MteRelayClientPluginPlatform.instance = original;
      await fake.dispose();
    });

    test('configureTls and setClientIdentity reach the platform', () async {
      const options = RelayTlsOptions();
      await client.configureTls(options);
      await client.setClientIdentity(null);
      expect(fake.configureTlsCalls.single, same(options));
      expect(fake.setClientIdentityCalls, [null]);
    });

    test('a native configuration error is a RelayConfigurationException', () async {
      fake.tlsError = PlatformException(code: 'CONFIGURATION_ERROR', message: 'The PKCS#12 password is wrong.');
      await expectLater(client.configureTls(const RelayTlsOptions()),
          throwsA(isA<RelayConfigurationException>().having((e) => e.message, 'message', 'The PKCS#12 password is wrong.')));
      await expectLater(client.setClientIdentity(null), throwsA(isA<RelayConfigurationException>()));
      await expectLater(client.initialize(), throwsA(isA<RelayConfigurationException>()));
    });

    test('any other platform error is left as it was', () async {
      fake.tlsError = PlatformException(code: 'INITIALIZE_RELAY_ERROR', message: 'no licence');
      await expectLater(client.initialize(), throwsA(isA<PlatformException>()));
    });

    Future<Object?> failure(RelayOperationEvent event) async {
      final stream = client.stream(RelayRequest(serverUrl: 'https://relay.example.com', method: 'GET', route: '/x'));
      Future<void>.delayed(Duration.zero, () => fake.simulateEvent(event));
      try {
        await stream.drain<void>();
        return null;
      } catch (e) {
        return e;
      }
    }

    RelayOperationEvent sseError({int status = -1, String? reason, Map<String, List<String>> headers = const {}}) =>
        RelayOperationEvent(
          type: RelayOperationEventType.sseError,
          streamId: fake.startStreamResult,
          statusCode: status,
          reason: reason,
          headers: headers,
          message: 'refused',
        );

    test('each reason token maps to its exception', () async {
      final refused = await failure(sseError(reason: 'handshake_refused'));
      expect(refused, isA<RelayClientCertificateException>());
      expect((refused as RelayClientCertificateException).reason, RelayClientCertificateException.handshakeRefused);
      expect(refused.statusCode, -1);

      final unavailable = await failure(sseError(reason: 'client_identity_unavailable'));
      expect(unavailable, isA<RelayClientIdentityUnavailableException>());
      expect((unavailable as RelayException).statusCode, -1);

      expect(await failure(sseError(reason: 'server_certificate_untrusted')),
          isA<RelayServerCertificateUntrustedException>());
    });

    test("Android's 484 arrives in X-MTE-Relay-Error and maps the same way", () async {
      for (final reason in ['client_cert_required', 'client_cert_forbidden', 'authz_revoked']) {
        final error = await failure(sseError(status: 484, headers: {
          'x-mte-relay-error': ['484 $reason']
        }));
        expect(error, isA<RelayClientCertificateException>().having((e) => e.reason, 'reason', reason));
        expect((error as RelayException).statusCode, 484);
      }
    });

    test('the reason decides before the status and the outcome', () async {
      final error = await failure(RelayOperationEvent(
        type: RelayOperationEventType.sseError,
        streamId: fake.startStreamResult,
        statusCode: 475,
        reason: 'handshake_refused',
        outcome: 'fullRepairSuccess',
        message: 'refused',
      ));
      expect(error, isA<RelayClientCertificateException>());
    });

    test("iOS's repair failure with a reason is the typed exception", () async {
      fake.repairError = PlatformException(
        code: 'REPAIR_ERROR',
        message: 'handshake_refused: the server ended the handshake',
        details: {'statusCode': -1, 'reason': 'handshake_refused'},
      );
      await expectLater(
          client.repair('https://relay.example.com'),
          throwsA(isA<RelayClientCertificateException>()
              .having((e) => e.statusCode, 'statusCode', -1)
              .having((e) => e.reason, 'reason', 'handshake_refused')));

      fake.repairError = PlatformException(
        code: 'REPAIR_ERROR',
        message: 'pair replaced',
        details: {'statusCode': 472, 'outcome': 'pairReplaced'},
      );
      await expectLater(client.repair('https://relay.example.com'), throwsA(isA<PairReplacedRetryableException>()));
    });

    test("Android's repair failure, or one with no reason, stays a PlatformException", () async {
      for (final details in [null, {'statusCode': -1}]) {
        fake.repairError = PlatformException(code: 'REPAIR_ERROR', message: 'Socket closed', details: details);
        await expectLater(client.repair('https://relay.example.com'),
            throwsA(isA<PlatformException>().having((e) => e.code, 'code', 'REPAIR_ERROR')));
      }
    });

    test("iOS's refused start carries the reason in the error details", () async {
      fake.startStreamError = PlatformException(
        code: 'RELAY_ERROR',
        message: 'client_cert_required: this host requires a client certificate',
        details: {'statusCode': 484, 'reason': 'client_cert_required'},
      );
      final stream = client.stream(RelayRequest(serverUrl: 'https://relay.example.com', method: 'GET', route: '/x'));
      await expectLater(
          stream.drain<void>(),
          throwsA(isA<RelayClientCertificateException>()
              .having((e) => e.statusCode, 'statusCode', 484)
              .having((e) => e.reason, 'reason', 'client_cert_required')));
    });
  });

  test('RelayHttpClient reports a refused certificate as a RelayClientException with the typed cause', () async {
    final original = MteRelayClientPluginPlatform.instance;
    final fake = FakeMteRelayClientPluginPlatform();
    MteRelayClientPluginPlatform.instance = fake;
    addTearDown(() async {
      MteRelayClientPluginPlatform.instance = original;
      await fake.dispose();
    });
    final events = Completer<void>();
    unawaited(Future<void>.delayed(const Duration(milliseconds: 10), () {
      fake.simulateEvent(RelayOperationEvent(
        type: RelayOperationEventType.sseError,
        streamId: fake.startStreamResult,
        statusCode: -1,
        reason: 'handshake_refused',
        message: 'the server ended the handshake',
      ));
      events.complete();
    }));

    await expectLater(
      RelayHttpClient().get(Uri.parse('https://relay.example.com/x')),
      throwsA(isA<http.ClientException>()
          .having((e) => (e as RelayClientException).statusCode, 'statusCode', isNull)
          .having((e) => (e as RelayClientException).reason, 'reason', 'handshake_refused')
          .having((e) => (e as RelayClientException).cause, 'cause', isA<RelayClientCertificateException>())),
    );
    await events.future;
  });
}
