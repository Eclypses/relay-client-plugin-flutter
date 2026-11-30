// Client certificate rows A1, R2 and R1 against the shared lab (.reports/tls-native-lab), through the
// method channel and the native relay. Skipped unless MTLS_LAB is defined; example/README.md says how.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:mte_relay/mte_relay.dart';
import 'package:path_provider/path_provider.dart';

// The lab origin without a port: https://10.0.2.2 from the Android emulator, https://localhost on a Mac.
const lab = String.fromEnvironment('MTLS_LAB');
// MRS B by its dotted name, which must resolve to the lab from the device.
const labB = String.fromEnvironment('MTLS_LAB_B', defaultValue: 'https://relay.mte.test:8444');
// Base64 of tls/ca.crt and of tls/client-3des.p12, and that file's password.
const labCa = String.fromEnvironment('MTLS_LAB_CA');
const labP12 = String.fromEnvironment('MTLS_LAB_P12');
const labP12Password = String.fromEnvironment('MTLS_LAB_P12_PASSWORD', defaultValue: 'mte-lab');

const _mib = 1 << 20;

// Transfer events carry no operation id, so the test runs one transfer at a time.
bool _ended(RelayOperationEvent e) =>
    e.type == RelayOperationEventType.response || e.type == RelayOperationEventType.failed;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  final skip = lab.isEmpty ? 'define MTLS_LAB, MTLS_LAB_CA and MTLS_LAB_P12 to run the lab rows' : null;
  final relay = MteRelayClient();
  final plugin = MteRelayClientPlugin();
  final a = '$lab:8443';

  setUpAll(() async {
    if (skip != null) return;
    await relay.configureTls(RelayTlsOptions(
      clientIdentity: RelayClientIdentity.pkcs12(base64.decode(labP12), labP12Password),
      trustedCertificates: [base64.decode(labCa)],
    ));
    await relay.initialize();
  });

  test('A1: GET, POST, SSE, a 1 MiB upload and its download, presenting the client certificate', () async {
    final http = RelayHttpClient(client: relay);

    final get = await http.get(Uri.parse('$a/echo'));
    expect(get.statusCode, 200);
    expect(get.headers['x-echo-method'], 'GET');

    final post = await http.post(Uri.parse('$a/echo'), body: '{"row":"A1"}');
    expect(post.statusCode, 200);
    expect(post.body, '{"row":"A1"}');

    final sse = StringBuffer();
    await for (final event in relay.stream(RelayRequest(
      serverUrl: a,
      method: 'GET',
      route: '/sse/counter?events=3&intervalMs=50',
    ))) {
      if (event is RelayResponseChunk) sse.write(utf8.decode(event.bytes));
    }
    expect(RegExp(r'^data: ', multiLine: true).allMatches(sse.toString()).length, 3);

    final content = Uint8List.fromList(List<int>.generate(_mib, (i) => (i * 31) & 0xff));
    final name = 'flutter-a1-${DateTime.now().millisecondsSinceEpoch}.bin';
    final boundary = 'mtls-a1-boundary';
    final head = utf8.encode('--$boundary\r\nContent-Disposition: form-data; name="file"; filename="$name"\r\n'
        'Content-Type: application/octet-stream\r\n\r\n');
    final tail = utf8.encode('\r\n--$boundary--\r\n');

    final chunks = plugin.relayRequestChunksStream.listen((streamId) async {
      await plugin.sendChunk({'streamID': streamId, 'data': Uint8List.fromList(head)});
      for (var offset = 0; offset < content.length; offset += 64 * 1024) {
        await plugin.sendChunk({'streamID': streamId, 'data': content.sublist(offset, offset + 64 * 1024)});
      }
      await plugin.sendChunk({'streamID': streamId, 'data': Uint8List.fromList(tail)});
      await plugin.closeStream({'streamID': streamId});
    });
    final uploaded = plugin.relayStreamResponseStream.first;
    final uploadEnded = relay.events.firstWhere(_ended);
    await relay.startUpload(RelayFileUploadRequest(
      serverUrl: a,
      route: '/api/files/upload',
      headers: {
        'Content-Type': 'multipart/form-data; boundary=$boundary',
        'Content-Length': '${head.length + content.length + tail.length}',
      },
    ));
    final upload = await uploaded.timeout(const Duration(seconds: 60));
    await uploadEnded.timeout(const Duration(seconds: 10));
    await chunks.cancel();
    expect(upload['statusCode'], 200, reason: '${upload['relayError']}');

    final destination = '${(await getTemporaryDirectory()).path}/$name';
    final downloaded = relay.events.firstWhere(_ended);
    await relay.startDownload(RelayFileDownloadRequest(
      serverUrl: a,
      route: '/api/files/download/stream/$name',
      destinationPath: destination,
    ));
    final download = await downloaded.timeout(const Duration(seconds: 60));
    expect(download.statusCode, 200, reason: download.message);
    expect(await File(destination).readAsBytes(), content);
  }, skip: skip);

  test('R2: no identity on a host that requires one fails at discovery with client_cert_required, 484',
      () async {
    await relay.setClientIdentity(null);
    final error = await RelayHttpClient(client: relay)
        .get(Uri.parse('$labB/echo'))
        .then<Object?>((_) => null, onError: (Object e) => e);
    expect(error, isA<RelayClientException>());
    final cause = (error as RelayClientException).cause;
    expect(cause, isA<RelayClientCertificateException>());
    expect(cause.reason, RelayClientCertificateException.clientCertRequired);
    expect(cause.statusCode, 484);
  }, skip: skip);

  test('R1: no identity on a host that requires one at the TLS layer fails with handshake_refused, -1',
      () async {
    await relay.setClientIdentity(null);
    final error = await RelayHttpClient(client: relay)
        .get(Uri.parse('$a/echo'))
        .then<Object?>((_) => null, onError: (Object e) => e);
    expect(error, isA<RelayClientException>());
    final cause = (error as RelayClientException).cause;
    expect(cause, isA<RelayClientCertificateException>(), reason: '$cause');
    expect((cause as RelayClientCertificateException).reason, RelayClientCertificateException.handshakeRefused);
    expect(cause.statusCode, -1);
  }, skip: skip);
}
