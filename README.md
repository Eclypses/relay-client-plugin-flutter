<center>
<img src="Eclypses.png" style="width:50%;" alt="Eclypses Logo"/>
</center>

<div align="center" style="font-size:40pt; font-weight:900; font-family:arial; margin-top:50px;" >
MteRelay Client Flutter Plugin (SPM) </div>
<br>

### This Flutter plugin provides plug-and-play MTE integration for iOS/Swift and Android/Java Flutter applications, allowing quick integration with very minimal code changes. This Client Plugin requires a corresponding MteRelay Server API to receive the encoded requests and relay them onto the original API.

**🚀 [Quick-Start Guide (in this repo)](quick-start/flutter.md)** - Fast setup for experienced developers

---

## 📑 Table of Contents

- [Overview](#overview)
- [V5 Summary](#v5-summary)
- [Before You Begin](#before-you-begin)
- [Add MteRelay Client Flutter Plugin to your application](#add-mterelay-client-flutter-plugin-to-your-application)
- [Drop-in `http.Client`](#drop-in-httpclient)
- [Client certificates (mutual TLS)](#client-certificates-mutual-tls)
- [Response Handling](#response-handling)
- [API Reference](#api-reference)
- [Migration from V4](#migration-from-v4)
- [Using your own MTE build](#using-your-own-mte-build)
- [Troubleshooting](#troubleshooting)
- [Contact Eclypses](#contact-eclypses) 
<br><br>

## Overview 
When you have integrated this Plugin into your Flutter application and have set up and configured the corresponding MteRelay Server API, your client application will make its network calls just as before except that they are now routed through the MteRelay plugin. 

There, the Request is inspected and the relevant information captured. The MteRelay mobile client checks for a corresponding MteRelay Server and if not found, returns an error. However, if the server IS found, a new request is created, the original data is encoded with MTE and sent to the MteRelay server where is it decoded. 

From there, the original request is sent on to the original destination API. Any response will follow the same path in reverse.
<br>

## V5 Summary

V5 is a breaking refactor at both the Dart API and native bridge levels.

**Dart API changes:**
- Primary client class is now `MteRelayClient` with typed request/response models (`RelayRequest`, `RelayResponse`, `RelayClientSettings`, etc.).
- `MteRelayClientPlugin` is retained for file uploads only — the chunk-based streaming path requires it.
- Method renames: `initializeRelay()` → `initialize()`, `relayDataTask()` → `send()`, `relayDownloadFile()` → `startDownload()`, `rePair()` → `repair()`, `adjustRelaySettings()` → `updateSettings()`.
- Logging no longer takes a URL or Map argument: `enableFileLogging(bool)`, `readLogFile()`, `clearLogFile()`.
- A single `events` stream (`Stream<RelayOperationEvent>`) replaces the V4 multi-stream callback pattern for all non-upload operations.
- Single import: `mte_relay_response_model.dart` and `mte_relay_native_response.dart` are no longer needed.

**Native bridge changes (Android):**
- Relay initialization uses `Relay.getInstance(context)` (no init-time listener overload).
- Re-pair callbacks are passed to `rePairWithRelayServer(...)`.
- Android settings use `RelayClientSettings` and `getRelaySettings(serverUrl)` for typed read/write flows.
- Logging uses static APIs: `enableFileLogging(Boolean)`, `readLogFile()`, and `clearLogFile()`.
- Android relay `clientId` persistence is handled by the native relay library.

If you are upgrading from older integration patterns, see [Migration from V4](#migration-from-v4).

<br>

## Before You Begin

> 💡 **Alternative Version:** If your project requires CocoaPods for iOS dependency management, use the [CocoaPods version of this plugin](https://github.com/Eclypses/mte-relay-client-flutter-pod) instead.

Ensure you have the following ready before integrating this plugin:

- [ ] **MteRelay Server Access** - A running MteRelay server instance with your server URL
- [ ] **Flutter SDK** - Latest stable version installed (`flutter --version` to check)
- [ ] **Xcode 15.0 or later** - the plugin's Swift package needs Swift 5.9 (macOS only)
- [ ] **Android Studio** - For Android development with SDK tools installed

**Platform floors.** iOS 16 or later, and Android `minSdk` **28** or later — set the latter in
`android/app/build.gradle.kts`. A lower `minSdk` fails at manifest merge rather than at
runtime, so it surfaces on your first build.

> 💡 **Tip:** Run `flutter doctor` to verify your development environment is properly configured.

<br>

## Add MteRelay Client Flutter Plugin to your application

### Step 1: Add the Plugin Dependency

This MteRelay Client Flutter Plugin is not published on pub.dev. Add it directly from GitHub by editing your `pubspec.yaml` file:

> ⚠️ **Important:** YAML indentation is critical! Use exactly 2 or 4 spaces (be consistent), never tabs.

```yaml
dependencies:
  flutter:
    sdk: flutter
  mte_relay:
    git:
      url: https://github.com/Eclypses/relay-client-plugin-flutter.git
      ref: v5.4.0
```

> ⚠️ **iOS Requirement:** This plugin requires iOS 16.0 or greater: set `IPHONEOS_DEPLOYMENT_TARGET` to 16.0 in Build Settings — on the Runner **project**, where the Flutter template sets it, and on the Runner target too if it overrides the value. Without Xcode, edit `ios/Runner.xcodeproj/project.pbxproj`: set `IPHONEOS_DEPLOYMENT_TARGET = 16.0;` in all three configurations (Debug, Release, Profile).

### Step 2: Install Dependencies

In a terminal at the root directory of your project:

```bash
flutter pub get
```

This downloads the MteRelay Client Plugin to your project.

> **Already using `package:http`?** After Steps 1–2 and the platform minimums, your whole
> integration is [Drop-in `http.Client`](#drop-in-httpclient): swap `http.Client()` for
> `RelayHttpClient()`, point the URL at the relay, and keep your `http.Response` handling —
> no setup call. Steps 3–6 describe the typed API, which you need only for per-call
> streaming, file transfer or operation events.

### The native libraries this plugin depends on

The plugin is a binding. The work happens in a native library per platform, and each is a
real dependency you may have to resolve:

| Platform | Dependency | Source |
|---|---|---|
| Android | `com.eclypses:mte-relay-client-android` | Maven Central |
| iOS | `Relay` (`mte-relay-client-ios`) | Swift Package Manager |

Both are declared by the plugin and resolved for you — you do not add them yourself. The
version each plugin release requires is pinned in `android/build.gradle` and
`ios/mte_relay/Package.swift`.

**If an Android build fails with `Could not find com.eclypses:mte-relay-client-android:<version>`,**
the plugin is pinned to a native release that is not on Maven Central. That happens on a
pre-release plugin build; check the pinned version against the versions actually published,
and use a plugin release whose pin resolves. To build the plugin against a native relay build
that is not published yet (plugin development only), add
`mteRelayAndroidRepository=<Maven repository folder or URL>` to your app's
`android/local.properties`, on a line of its own, or pass `-PmteRelayAndroidRepository=...` to
Gradle. Write a Windows folder with forward slashes (`C:/maven-repo`) or as a `file:///C:/maven-repo`
URL: `local.properties` reads a backslash as an escape.

### iOS Local Relay Library Override (vendor development)

> This section is for developing the plugin against a local checkout of the native library.
> It is not part of a normal integration — skip it unless you have been given one.

If you need to test this plugin against a local checkout of `mte-relay-client-ios`, the Swift package manifest now supports a local path override.

Use one of these approaches:

1. Set an environment variable before opening/building the iOS project:

```bash
export MTE_RELAY_IOS_PATH=/absolute/path/to/mte-relay-client-ios
```

2. Or add a property to a `local.properties` file in this repo, the `ios/` folder, or the `ios/mte_relay/` folder:

```properties
mteRelayIosPath=/absolute/path/to/mte-relay-client-ios
```

When the override is set, the plugin's `Package.swift` will use `.package(path: ...)` instead of the remote Git dependency.

If Xcode has already resolved the remote package, refresh package resolution after setting the override.

### Step 3: Import the Plugin

Only `package:mte_relay/mte_relay.dart` is required. The others are what the typed-API examples
below use:

```dart
import 'dart:convert';           // For JSON encoding/decoding
import 'dart:io';                // For File and Platform (file upload/download)
import 'dart:typed_data';        // For Uint8List handling
import 'package:flutter/foundation.dart';  // For debugPrint
import 'package:flutter/services.dart';  // For PlatformException
import 'package:mte_relay/mte_relay.dart';
```

### Step 4: Create Client Instances

```dart
// Primary client for all standard operations
final _relay = MteRelayClient();

// Only needed for file uploads — see File Stream Upload
final _plugin = MteRelayClientPlugin();
```

### Step 5: Initialize the Relay

Initialize the relay once, before the typed `MteRelayClient` API is used. (`RelayHttpClient`
does this itself on its first request — see [Drop-in `http.Client`](#drop-in-httpclient).)

Subscribing to `events` is **optional**: it is an observability feed, not the delivery
mechanism. Responses arrive from `send`/`stream` whether or not anyone is listening.

```dart
@override
void initState() {
  super.initState();
  _relay.events.listen(_handleRelayEvent);
  initializeRelay();
}

void _handleRelayEvent(RelayOperationEvent event) {
  // Handle typed events for HTTP, download, and SSE operations.
  // File upload events arrive via MteRelayClientPlugin streams — see File Stream Upload.
}

Future<void> initializeRelay() async {
  try {
    await _relay.initialize();
  } on PlatformException {
    // Handle initialization failure
  }
}
```

### Step 6: Make API Calls

Create arguments and call Plugin methods. Here's a sample POST request:

```dart
// This is a sample POST request
Future<void> login() async {
  try {
    // `RelayRequest.text` for a string body; the plain constructor takes
    // `body` as a `Uint8List`.
    final request = RelayRequest.text(
      serverUrl: 'https://your-relay-server.com',
      route: '/api/login',       // This route WILL be encrypted
      method: 'POST',
      headers: {'Content-Type': 'application/json'},
      // Every header is encrypted by default, so there is nothing to list here.
      // Naming a reserved header (Content-Type, Content-Length, Host,
      // X-MTE-Relay-Route, X-MTE-Relay-Client) in `unencryptedHeaders` throws.
      body: jsonEncode({'email': 'user@example.com', 'password': 'password!'}),
      // pathnamePrefix: 'relay',  // Only if a proxy serves the relay below the root
    );

    final response = await _relay.send(request);
    if (response.success) {
      final json = jsonDecode(response.bodyUtf8!);
      debugPrint('Logged in: $json');
    }
  } catch (error) {
    debugPrint('Login failed: $error');
  }
}
```

---

## Drop-in `http.Client`

If your app already uses `package:http`, this is the whole integration. `RelayHttpClient` is
an `http.Client`, so swap the construction and change nothing else — the same `http.Response`
and `http.StreamedResponse` types come back, and your existing status checks, JSON decoding
and error handling keep working.

```dart
import 'package:mte_relay/mte_relay.dart';

// was: final client = http.Client();
final client = RelayHttpClient();

final res = await client.post(
  Uri.parse('https://your-relay-server.com/api/login'),
  headers: {'Content-Type': 'application/json'},
  body: jsonEncode({'email': 'user@example.com', 'password': 'P@ssw0rd!'}),
);
```

Point the URL at your relay server rather than your origin; the path, method, headers and body
travel through unchanged.

**No setup call is required.** The first request initializes the relay — validating the licence
and pairing — so there is nothing to remember and nowhere it has to go. Call
`await client.initialize()` yourself only if you would rather pay that cost up front, or
surface a setup failure at a moment you choose rather than on the first request.

**Failures arrive as `http.ClientException`**, like any other transport failure — a licence,
pairing or relay failure included — so an existing `on http.ClientException` covers them. An
error status from your origin is an ordinary `http.Response` with that status. `close()` is
safe to call and releases nothing; one instance can serve the whole app.

To tell relay failures apart, catch the subclass first. `RelayClientException` carries the
refusal's `statusCode` (null when no response arrived), the relay's `reason` (null when a proxy
answered), and the typed `RelayException` as `cause`, whose subclass says whether the request
may be retried (see [Errors](#errors)):

```dart
import 'package:http/http.dart' as http;
import 'package:mte_relay/mte_relay.dart';

final client = RelayHttpClient();
try {
  final res = await client.post(
    Uri.parse('https://your-relay-server.com/api/upload'),
    body: 'payload',
  );
} on RelayClientException catch (e) {
  if (e.reason == 'body_too_large') {
    print('The relay refused the upload: ${e.message}');
  } else if (e.cause is PairReplacedRetryableException) {
    print('Recovered; safe to resend if idempotent');
  }
} on http.ClientException catch (e) {
  print('Network failure: ${e.message}');
}
```

Use the typed `MteRelayClient` API below instead when you need per-call streaming, file
transfers, the operation events, or the typed relay errors.

---

## Client certificates (mutual TLS)

A relay with `TLS_CLIENT_AUTH` set asks every connection for a client certificate, and a host
listed with `client_cert` refuses a request without an accepted one. Give the plugin an identity,
and the CA that issued the relay's certificate when it is a private one, before the first request:

```dart
Future<void> configureClientCertificate() async {
  // Load these from wherever your app keeps them: an asset, secure storage, a download.
  final p12 = (await rootBundle.load('assets/client.p12')).buffer.asUint8List();
  final companyCa = (await rootBundle.load('assets/company-ca.pem')).buffer.asUint8List();

  await _relay.configureTls(RelayTlsOptions(
    clientIdentity: RelayClientIdentity.pkcs12(p12, 'p12 password'),
    trustedCertificates: [companyCa],  // DER or PEM; leave out for the platform's trust
  ));
  await _relay.initialize();  // or let RelayHttpClient do it on its first request
}
```

The native relay presents the identity on every connection it opens: discovery, pairing,
keep-alive, requests, event streams, uploads and downloads. It is sent only when the server asks
for one, so a relay that does not ask still works. Every `MteRelayClient` and `RelayHttpClient`
drives the one native relay, so these settings apply to the whole app.

**Where the identity comes from.**

| Constructor | Source | Notes |
|-------------|--------|-------|
| `RelayClientIdentity.pkcs12(bytes, password)` | A PKCS#12 file | The native library reads it when `configureTls` or `setClientIdentity` runs; a file it cannot read throws `RelayConfigurationException` |
| `RelayClientIdentity.keychain(alias)` | iOS: a keychain identity with this label in the app's own access groups. Android: a KeyChain alias | Read again for every new connection, so a renewed certificate stored under the same name needs no call |

On Android a KeyChain alias works only once the app holds a grant for it: from a device policy
(MDM), or from one `KeyChain.choosePrivateKeyAlias` call in the app's own Android code. The plugin
adds no helper for it. On iOS, identities installed by a configuration profile sit in Apple's
access group, which an app cannot read; ship the identity as PKCS#12, or store it with
`SecItemAdd` from the app. AndroidKeyStore entries and `SecIdentity` values have no Dart form; use
the native libraries for those.

The PKCS#12 password crosses the method channel as a string and is never logged. Dart cannot
zero a string, so it stays in memory until the garbage collector frees it.

**PKCS#12 export.** OpenSSL 3's default PKCS#12 encryption (PBES2, AES, a SHA-256 MAC) failed to
load on the Android 9 emulator, and reports say Android 10 to 12 fail the same way. iOS 16 and
17 are untested with it. Export with 3DES and a SHA-1 MAC instead; that file loaded on the
Android 9 and Android 15 emulators:

```bash
openssl pkcs12 -export -certpbe PBE-SHA1-3DES -keypbe PBE-SHA1-3DES -macalg sha1 \
  -in client.crt -inkey client.key -certfile ca.crt -out client.p12
```

**Trust.** `trustedCertificates` lists the CAs to trust for relay hosts, as DER or PEM bytes; one
PEM may hold several certificates. With it set, only those CAs are trusted for relay traffic, and
on Android your Network Security Config anchors and pins no longer apply to it. Without it, the
platform's trust applies. A host name that does not match the relay's certificate is
`RelayServerCertificateUntrustedException` on iOS and an ordinary network error on Android.

**Order.** Call `configureTls` before the first request or `initialize`: the trusted certificates
are fixed once the native relay is built. After that, `configureTls` with the same trusted
certificates only applies its identity; other trusted certificates, or a relay built without
`configureTls`, throw `RelayConfigurationException`. `setClientIdentity` needs `configureTls` to
have run.

**Changing the identity.** `setClientIdentity` takes effect for new connections; requests, event
streams and transfers already running finish on their own connections. `null` presents no
certificate. Each relay your app uses pairs again before its next request, so the change costs no
failed request. iOS may resume an earlier TLS session instead of a full handshake, and a resumed
connection carries the identity it was made with, so there the new identity takes effect at the
next full handshake.

```dart
Future<void> renewIdentity(Uint8List p12, String password) async {
  await _relay.setClientIdentity(RelayClientIdentity.pkcs12(p12, password));
}
```

**Errors.** Four `RelayException` subclasses:

| Exception | When | Fields |
|-----------|------|--------|
| `RelayClientCertificateException` | The server refused the certificate, or required one and got none | `reason`: `client_cert_required`, `client_cert_forbidden` or `authz_revoked` with `statusCode` 484, or `handshake_refused` with `statusCode` -1 when the server ended the TLS handshake after asking for a certificate |
| `RelayClientIdentityUnavailableException` | The identity is set but could not be loaded: a missing keychain item, a locked device, a revoked KeyChain grant. Nothing was sent, and the next call reads it again | `reason` `client_identity_unavailable`, `statusCode` -1 |
| `RelayServerCertificateUntrustedException` | The relay's certificate failed the trust check | `reason` `server_certificate_untrusted`, `statusCode` -1 |
| `RelayConfigurationException` | A PKCS#12 file the native library cannot read, a bad trusted certificate, or a call out of order | `message` |

The first three arrive where other relay errors do: thrown by `send`, as the error of `stream`,
and as the `cause` of the `RelayClientException` that `RelayHttpClient` throws. A failed upload or
download carries the same `reason` in its `failed` event. `repair` throws them on iOS; on Android
a failed `repair` is a `PlatformException` with code `REPAIR_ERROR` and the message only, because
the native re-pair does not report a typed cause yet.

```dart
Future<void> fetchWithCertificate() async {
  try {
    await _client.get(Uri.parse('$relayServerUrl/api/data'));
  } on RelayClientException catch (e) {
    final cause = e.cause;
    if (cause is RelayClientCertificateException) {
      print('Certificate refused: ${cause.reason}');
    } else if (cause is RelayClientIdentityUnavailableException) {
      print('Identity not readable yet; try again after the device unlocks');
    } else if (cause is RelayServerCertificateUntrustedException) {
      print('The relay certificate is not from a trusted CA');
    }
  }
}
```

After `RelayClientCertificateException` or `RelayServerCertificateUntrustedException` the native
relay stops its own traffic to that server (keep-alive, background pairing) until one of your
calls gets an answer from it or you call `setClientIdentity`. Your next call is still sent.
Retrying with the same identity fails the same way, so fix the identity instead of retrying in a
loop.

---

## Response Handling

`_relay.send()` returns a typed `RelayResponse`. All response data, headers, and errors are available as named fields.

`RelayResponse` provides:
- `success` - Boolean indicating if the request succeeded
- `statusCode` - HTTP status code (e.g., 200, 404)
- `headers` - Response headers as `Map<String, List<String>>`
- `bodyUtf8` - UTF-8 body string, if present
- `bodyBase64` - Base64-encoded body, if present
- `errorMessage` - Not set by `send()`; see [Errors](#errors)
- `decodeBodyBase64ToUtf8()` - Convenience method to decode a base64 body to UTF-8

### Complete Example

```dart
Future<void> login() async {
  try {
    final request = RelayRequest.text(
      serverUrl: relayServerUrl,
      route: '/api/login',
      method: 'POST',
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'email': 'user@example.com', 'password': 'P@ssw0rd!'}),
    );

    final response = await _relay.send(request);

    if (response.success) {
      final json = jsonDecode(response.bodyUtf8!);
      print('Login successful: $json');
    } else {
      // Your origin answered with an error status; its body says why.
      print('Login failed: ${response.statusCode} ${response.bodyUtf8}');
    }

  } on RelayException catch (e) {
    // The relay or the library refused the request. See Errors below.
    print('Relay error ${e.statusCode} ${e.reason ?? ''}: ${e.message}');
  } catch (error) {
    print('Unexpected error: $error');
  }
}
```

### Errors

An error status from your origin is not an exception: `send()` returns it as a `RelayResponse`
with `success == false`, the origin's `statusCode`, and the origin's body, exactly as it would
arrive without the relay. `errorMessage` is not set by `send()`.

When the relay or the library refuses a request, `send()` throws, and `stream()` emits as its
error, a `RelayException`:

- `statusCode` - the refusal's status, for example `481`
- `reason` - the relay's own reason, for example `body_too_large` or `pool_exhausted`. It is
  `null` when something other than the relay answered, such as a proxy's `413`, which is how
  you tell the two apart
- `message` - a readable description

Four subclasses say the library has already acted on the refusal:

| Exception | What happened | What to do |
|-----------|---------------|------------|
| `PairReplacedRetryableException` | The relay could no longer use one MTE pair, and it was replaced | Retry the request if it is safe to send twice |
| `FullRepairCompletedRetryableException` | The relay had forgotten the session (for example after a restart), and it was rebuilt | Retry the request if it is safe to send twice |
| `PairReplaceFailedException` | Replacing the pair failed | Check the relay is reachable, then retry; the next request pairs again by itself |
| `FullRepairFailedException` | Rebuilding the session failed | Check the relay is reachable, then retry; the next request pairs again by itself |

In each case the request was not delivered, and it is not retried for you.

A refused or missing client certificate, an unreadable identity and an untrusted relay
certificate have their own subclasses; see [Client certificates](#client-certificates-mutual-tls).


---

## API Reference

### Platform Metadata

Use this helper for quick diagnostics (for example, validating method-channel connectivity):

```dart
Future<void> showPlatformVersion() async {
  try {
    final version = await _plugin.getPlatformVersion();
    print('Platform version: ${version ?? "unknown"}');
  } catch (error) {
    print('Failed to read platform version: $error');
  }
}
```

### File Stream Upload

**You supply the body.** The relay never reads a file from disk. `startUpload` opens the
upload, the native side answers with a stream id, and you write the bytes with `sendChunk`
until you `closeStream`. Each chunk is encrypted as it is written, so the file is never held
in memory. The relay still counts the whole body against its `maxRequestBodyBytes`: an upload
whose `Content-Length` is over it is refused before anything is sent. `startUpload` answers
with an operation id as soon as the upload starts; pass it to `cancelOperation` to stop it.

Set up the listeners **before** calling `startUpload`, or the stream id will arrive with
nothing listening for it.

```dart
// Sample FileStream Upload
// See the Example project in this plugin for complete implementation including MultipartHelper class
Future<void> uploadFileStream(String filesize) async {
  File file = await getFileToUpload(filesize);  // Your method to get the file
  String filename = file.path.split(Platform.pathSeparator).last;

  // MultipartHelper is provided in the Example project's lib/multipart_helper.dart
  final builder = MultipartHelper(filename);

  String contentTypeHeader =
      'multipart/form-data; boundary=${builder.boundary}';
  int contentLength = await builder.calculateContentLength(file);

  // Must be set up before startUpload is called
  _plugin.relayRequestChunksStream.listen((streamID) async {
    final fileStream = file.openRead();
    await for (final chunk in fileStream) {
      await _plugin.sendChunk({
        'streamID': streamID,
        'data': Uint8List.fromList(chunk),
      });
    }
    await _plugin.closeStream({'streamID': streamID});
  });

  _plugin.relayStreamResponseStream.listen((args) {
    final success = args['success'] as bool;
    final statusCode = args['statusCode'] as int;
    // Handle upload result
  });

  await _relay.startUpload(RelayFileUploadRequest(
    serverUrl: relayServerUrl,
    pathnamePrefix: null,  // Only if a proxy serves the relay below the root
    route: '/api/files/upload',  // This route WILL be encrypted
    headers: {
      'Content-Type': contentTypeHeader,
      'Content-Length': contentLength.toString(),
      'Content-Transfer-Encoding': 'binary',
    },
    // Empty: encrypt everything. The relay reconstructs the multipart request for
    // the origin from the decrypted frame, so the framing headers do not need to be
    // readable on the hop.
    unencryptedHeaders: const <String>[],
  ));
}
```

> 💡 **Note:** Leave `unencryptedHeaders` empty for streaming uploads. The relay decrypts the
> frame and rebuilds the multipart request for your origin, so the framing headers do not need
> to be readable on the hop. `Content-Type` and `Content-Length` are reserved and **throw** if
> you list them.

### File Stream Download

The file is written directly to disk — it is never buffered in memory. `startDownload`
answers with an operation id as soon as the download starts; pass it to `cancelOperation` to
stop it. Completion arrives as a `response` event on `_relay.events` (or `failed`), and on
`relayStreamResponseStream`. Download progress is not reported on either platform: a relay
response declares no length, so there is no total to report against.

```dart
// Sample FileStream download
Future<void> downloadFileStream() async {
  String filename = 'example.pdf';
  final urlEncodedFilename = Uri.encodeComponent(filename);
  final destinationPath = await getDownloadLocation(filename);  // Your method to get save path

  try {
    final request = RelayFileDownloadRequest(
      serverUrl: relayServerUrl,
      route: '/api/files/download/stream/$urlEncodedFilename',
      destinationPath: destinationPath,  // Required local writable file path
      headers: {'Content-Type': 'application/json'},
    );

    final operationId = await _relay.startDownload(request);
    // Keep operationId to cancel: await _relay.cancelOperation(operationId);
    // Completion arrives on _relay.events as `response` (or `failed`).
  } catch (error) {
    print('Download failed: $error');
  }
}
```

### Manual Re-Pairing

**Deprecated in 5.4.0; you do not need it.** A request that fails is never resent, and the
library repairs the session itself (see the exceptions above). That includes a repair that
could not reach the relay: once the relay is reachable, the next request authenticates and
pairs again on its own. `repair(serverUrl)` still works and will be removed in a future major
version.

### Relay Settings

Read and update relay settings using `RelayClientSettings`. Call `updateSettings` right after `initialize()` to apply custom configuration at startup.

```dart
Future<void> configureSettings() async {
  try {
    // Read current settings
    final current = await _relay.getSettings(serverUrl: relayServerUrl);

    // Apply updated settings
    final updated = RelayClientSettings(
      minPairs: 1,
      basePairs: 3,
      maxPairs: 6,
      keepAliveIntervalSeconds: 300,
      acquisitionWaitTime: 5.0,
    );
    await _relay.updateSettings(relayServerUrl, updated);
  } catch (error) {
    print('Failed to update settings: $error');
  }
}
```

> 💡 **Note:** Updating settings triggers an automatic re-pair so future transmissions use the new configuration.

### Native Logging

Enable file logging for debugging MteRelay operations:

```dart
// Enable or disable file logging
await _relay.enableFileLogging(true);

// Read the current log file contents
final logs = await _relay.readLogFile();
print('Log contents:\n$logs');

// Clear the log file
await _relay.clearLogFile();
```

### clientId Persistence (Android)

Current Android relay library versions persist and restore `clientId` internally.
Do not add Flutter-side clientId persistence workarounds unless you have a platform-specific requirement outside standard relay initialization.

---

## Migration from V4

This plugin now targets V5-only behavior at both the Dart and native bridge levels. Legacy compatibility paths were removed.

### Dart API Changes

| V4 | V5 |
|---|---|
| `MteRelayClientPlugin` (primary) | `MteRelayClient` (primary); `MteRelayClientPlugin` for uploads only |
| `initializeRelay()` | `initialize()` |
| `relayDataTask(Map args)` | `send(RelayRequest)` |
| `relayDownloadFile(Map args)` | `startDownload(RelayFileDownloadRequest)` |
| `relayUploadFile(Map args)` | `startUpload(RelayFileUploadRequest)` |
| `rePair({url, pathnamePrefix})` | `repair(serverUrl, {pathnamePrefix})` |
| `adjustRelaySettings({url, pairPoolSize})` | `updateSettings(serverUrl, RelayClientSettings)` |
| `enableFileLogging({'url': ..., 'isEnabled': bool})` | `enableFileLogging(bool)` |
| `readLogFile({'url': ...})` | `readLogFile()` |
| `clearLogFile({'url': ...})` | `clearLogFile()` |
| Multiple callback streams | Single `events` stream (`Stream<RelayOperationEvent>`) |
| `'url'` field in request args | `serverUrl` field in typed model |
| `'body'` field in request args | `body` (`Uint8List`) on `RelayRequest`, or `RelayRequest.text(body: ...)` for a string |
| `'downloadLocation'` field | `destinationPath` in `RelayFileDownloadRequest` |
| `Result.fromMap(response)` | `RelayResponse` returned directly from `send()` |
| Two imports required | Single import: `mte_relay.dart` |

### 1) Relay Initialization

**Before (legacy pattern)**
```java
Relay.getInstance(context, relayResponseListener)
```

**Now (V5)**
```java
Relay.getInstance(context)
```

### 2) Re-Pair Flow

**Before**
- Listener may have been supplied at `getInstance(...)` time.

**Now (V5)**
- Pass callbacks to `rePairWithRelayServer(...)` overloads.
- Flutter API:
```dart
await _relay.repair(relayServerUrl);
```

### 3) Adjust Relay Settings

**Before**
- Older integrations often tuned multiple knobs (stream chunk size, pair persistence, etc.).

**Now (V5)**
- Use typed `RelayClientSettings` to configure all settings fields.
- `serverUrl` is required.

```dart
final settings = RelayClientSettings(
  minPairs: 1,
  basePairs: 3,
  maxPairs: 6,
  keepAliveIntervalSeconds: 300,
  acquisitionWaitTime: 5.0,
);
await _relay.updateSettings(relayServerUrl, settings);
```

### 4) Logging API

Native Android uses static methods internally:

```java
Relay.enableFileLogging(Boolean)
Relay.readLogFile()
Relay.clearLogFile()
```

Dart API — no URL or Map argument, no return value on enable/clear:

```dart
await _relay.enableFileLogging(true);
final logs = await _relay.readLogFile();
await _relay.clearLogFile();
```

### 5) Streaming Upload/Download Notes

- Leave `unencryptedHeaders` empty for uploads: the multipart framing headers travel encrypted, and listing `Content-Type` or `Content-Length` throws.
- Download requires a non-empty writable `destinationPath`. Choosing it is the app's job — the plugin will not pick a directory for you.
- The Flutter stream-chunk callback path should write chunks and then close the stream in order.

### 6) Removed Legacy Assumptions

- No host-list compatibility layer.
- No V4 helper compatibility shims.
- No Android reflection-based fallback to older relay signatures.

---

## Using your own MTE build

The native libraries depend on the public MTE build and carry that build's licence. If your
organization licenses its own MTE build from Eclypses, the plugin runs on it without code changes.
Make two changes to the app's platform projects: swap the MTE build, and give the libraries your
build's licence. The Dart code does not change.

### 1. Swap the MTE build

**Android.** In `android/app/build.gradle.kts`, exclude the public build everywhere and add yours.
Your build keeps the public one's package names (`com.eclypses.mte`); only the licence differs.

```kotlin
configurations.all { exclude(group = "com.eclypses", module = "mte-client-android") }
dependencies { implementation(files("libs/your-mte-build.aar")) }   // in android/app/libs
```

To check, run `./gradlew :app:dependencies --configuration releaseRuntimeClasspath` in `android/`;
the output should not list `mte-client-android`.

**iOS.** Your build must be a Swift package laid out like the public one: the package's **folder
is named `mte-client-ios`**, and its product and module are both `Mte`. Open
`ios/Runner.xcworkspace` in Xcode. Choose **File > Add Package Dependencies... > Add Local...**,
select that folder, and add its `Mte` product to the **Runner** target. Swift Package Manager then
uses it wherever the native Relay library asks for `mte-client-ios`, and `flutter run` and
`flutter build` keep the reference. Under any other folder name the build fails with `unable to
override package 'Mte' because its identity 'mte-client-ios' doesn't match override's identity
(directory name)`.

### 2. Give the libraries the licence

**iOS**, in `ios/Runner/Info.plist`:

```xml
<key>MteLicenseCompany</key>
<string>Your Company, Inc.</string>
<key>MteLicenseKey</key>
<string>(the key that came with your MTE build)</string>
```

**Android**, in `android/app/src/main/AndroidManifest.xml`, inside `<application>`:

```xml
<meta-data
    android:name="com.eclypses.mte.LICENSE_COMPANY"
    android:value="Your Company, Inc." />
<meta-data
    android:name="com.eclypses.mte.LICENSE_KEY"
    android:value="(the key that came with your MTE build)" />
```

The native library reads these the first time it needs MTE. If MTE already works, it leaves it
alone. Otherwise it uses these values, and without them the public licence. Set both values or
neither. With only one, the library fails instead of falling back. The SocketX plugin reads the same
values, so one entry per platform covers both plugins. The key is never logged.

Prefer these entries to licensing MTE in native code (`MteBase.initLicense` in `AppDelegate` or
`MainActivity`). The licence is shared by the whole app, and an MTE build refuses any licence but
its own. So native code that licenses MTE must run before the first Relay call, and a refused
licence leaves MTE unlicensed until `initLicense` is called again with the right one.

**If the licence is refused**, initialization fails: `initialize()`, or the first request if you don't call it, throws with the native library's message (a `PlatformException` with code `INITIALIZE_RELAY_ERROR`; through `RelayHttpClient`, an `http.ClientException`). The message names the company and where the licence came
from, never the key. For example: `MTE license check failed: this MTE build refused the license for
"Your Company, Inc." from Info.plist (MteLicenseCompany, MteLicenseKey). Check both values against
the license that came with your MTE build.`

The licence is fixed when the app is built, so a wrong one fails on every launch, starting with
the first run in development. If the values differ per flavor or come from CI, run a release
build on both platforms once before you ship it.

The relay must use the same MTE settings as your build. Your Eclypses contact configures the relay
to match.

## Troubleshooting

### Common Errors

| Error | Cause | Solution |
|-------|-------|----------|
| `PlatformException` | Native code issue | Check that iOS/Android native setup is complete |
| `MTE license check failed: ...` | The MTE build refused the licence; the message says which and from where | See [Using your own MTE build](#using-your-own-mte-build) |
| `RelayException` with a `reason` | The relay refused the request | Read `reason`; see [Errors](#errors) |
| `RelayException`, `reason` null | Something in front of the relay answered (a proxy's 413), or the request never left the device | Read `statusCode` and `message` |
| `RelayClientCertificateException` | The relay requires a client certificate, or refused the one presented | Read `reason`; see [Client certificates](#client-certificates-mutual-tls) |
| `RelayConfigurationException` | `configureTls` after the relay was built with other trusted certificates, or a PKCS#12 file the platform cannot read | Call `configureTls` before the first request; export the PKCS#12 with 3DES |
| `Failed to initialize Relay` | Server unreachable | Verify your `relayServerUrl` is correct and server is running |
| `MteRelay server not found` | Pairing failed | Check network connectivity and server configuration |
| Build fails on iOS | Deployment target too low | Set `IPHONEOS_DEPLOYMENT_TARGET` to 16.0 or higher in Xcode |

### Need More Help?

Refer to the **Example project** included in this plugin for complete, working implementations of all features.

---

<div style="page-break-after: always; break-after: page;"></div>

# Contact Eclypses

<p align="center" style="font-weight: bold; font-size: 20pt;">Email: <a href="mailto:info@eclypses.com">info@eclypses.com</a></p>
<p align="center" style="font-weight: bold; font-size: 20pt;">Web: <a href="https://www.eclypses.com">www.eclypses.com</a></p>
<p align="center" style="font-weight: bold; font-size: 20pt;">Chat with us: <a href="https://developers.eclypses.com/dashboard">Developer Portal</a></p>
<p style="font-size: 8pt; margin-bottom: 0; margin: 100px 24px 30px 24px; " >
<b>All trademarks of Eclypses Inc.</b> may not be used without Eclypses Inc.'s prior written consent. No license for any use thereof has been granted without express written consent. Any unauthorized use thereof may violate copyright laws, trademark laws, privacy and publicity laws and communications regulations and statutes. The names, images and likeness of the Eclypses logo, along with all representations thereof, are valuable intellectual property assets of Eclypses, Inc. Accordingly, no party or parties, without the prior written consent of Eclypses, Inc., (which may be withheld in Eclypses' sole discretion), use or permit the use of any of the Eclypses trademarked names or logos of Eclypses, Inc. for any purpose other than as part of the address for the Premises, or use or permit the use of, for any purpose whatsoever, any image or rendering of, or any design based on, the exterior appearance or profile of the Eclypses trademarks and or logo(s).
</p>
