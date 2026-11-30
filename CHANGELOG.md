# Changelog

All notable changes to this project will be documented in this file.

## [Unreleased]

### Added
-

### Changed
-

### Fixed
-


## [5.4.0] - 2026-11-30

### Added
- **Client certificates (mutual TLS).** `MteRelayClient.configureTls(RelayTlsOptions)` gives the
  native relay a client identity and the CAs to trust for every connection it opens: discovery,
  pairing, keep-alive, requests, event streams, uploads and downloads. The identity is a PKCS#12
  file (`RelayClientIdentity.pkcs12(bytes, password)`) or a platform reference
  (`RelayClientIdentity.keychain(alias)`: an iOS keychain label or an Android KeyChain alias).
  `trustedCertificates` takes DER or PEM bytes. Call it before the first request or `initialize`;
  the settings apply to the whole app.
- `MteRelayClient.setClientIdentity(identity)` changes the identity for new connections, or
  presents none with `null`. Each relay pairs again before its next request, so the change costs
  no failed request.
- Four exceptions, all `RelayException`s: `RelayClientCertificateException` (`reason`
  `client_cert_required`, `client_cert_forbidden` or `authz_revoked` with status 484, or
  `handshake_refused` with -1), `RelayClientIdentityUnavailableException`,
  `RelayServerCertificateUntrustedException` and `RelayConfigurationException` (an unreadable
  PKCS#12 file, a bad certificate, or `configureTls` after the relay was built with other trusted
  certificates). The reason decides the exception before the status does.
- Upload and download `failed` events, and the `relayStreamResponse` payload, carry `reason` for
  these failures on both platforms.
- Android: `mteRelayAndroidRepository` in the app's `android/local.properties` (or
  `-PmteRelayAndroidRepository`) adds a Maven repository, to build against a native relay that is
  not published yet.
- `repair` on iOS throws these exceptions, or the other typed relay exceptions, when the relay or
  the TLS layer refused; other failures stay a `PlatformException`, as every failed `repair` on
  Android does.
- The example app runs rows A1, R2 and R1 of the client certificate lab in
  `integration_test/mtls_test.dart` (skipped unless `MTLS_LAB` is defined).
- **Use your own MTE build** (README section): swap the MTE build in the app's platform projects
  and put its licence in `Info.plist` (`MteLicenseCompany`, `MteLicenseKey`) and the Android
  manifest (`com.eclypses.mte.LICENSE_COMPANY`, `com.eclypses.mte.LICENSE_KEY`). Needs the
  native Relay libraries that read those entries; no Dart API change.

### Changed
- **Requires Relay 5.4.0** on both platforms (iOS package `5.4.0`, Android
  `com.eclypses:mte-relay-client-android:5.4.0`), the first native release with client
  certificates.
- **Breaking for callers matching on the type:** a 484 `client_cert_required`,
  `client_cert_forbidden` or `authz_revoked` used to arrive as a plain `RelayException`; it is now
  a `RelayClientCertificateException`. `on RelayException` still catches it.
- `initialize` on iOS reuses the relay it built before instead of building a new one on every
  call, as Android already did. Concurrent calls share one build, and `setClientIdentity` or
  `configureTls` with the same trusted certificates while it runs applies to the relay it builds.
- `initialize` throws `RelayConfigurationException`, not a `PlatformException`, when the relay
  exists with other trusted certificates.

### Deprecated
- `MteRelayClient.repair()`. The native libraries repair themselves, and as of Relay iOS 5.4.0
  that includes a repair that could not reach the relay: the next request authenticates and
  pairs again, as Android already did. It still works.
- The ten `RelayOperationEventType` values deprecated in 5.3.1 (`uploadCompleted`, `uploadError`,
  `downloadProgress`, `downloadCompleted`, `downloadError`, `connecting`, `firstVisibleText`,
  `event`, `malformedRecord`, `cancelled`) are still here and still deprecated. Neither platform
  ever emits them. They will be removed in a future major version, not in 5.4.0 as 5.3.1 said,
  matching the native libraries.


## [5.3.1] - 2026-11-09

### Added
- `RelayException.reason`: the relay's registry reason (`body_too_large`, `pool_exhausted`, ...) when
  the relay itself refused a request; null when something else answered, so the relay's 481 and a
  proxy's 413 can be told apart.
- `RelayClientException`: `RelayHttpClient` (and therefore Dio through `dio_compatibility_layer`)
  reported every relay failure as a bare `http.ClientException`, so a caller could not tell the
  relay's 481 from a proxy's 413 or a recovered pair from a network failure. It now throws this
  `http.ClientException` subclass, carrying `statusCode`, `reason` and the typed `RelayException`
  as `cause`. Existing `on http.ClientException` handlers still catch it.

### Changed
- **Requires Relay 5.3.1** on both platforms (iOS package `5.3.1`, Android
  `com.eclypses:mte-relay-client-android:5.3.1`). Several fixes below depend on it: the iOS
  library now sends the request path exactly as given, which the plugin's URL building relies
  on, and `pathnamePrefix` means the same on both only from 5.3.1.
- The example app adopts the UIScene lifecycle (`FlutterSceneDelegate`); iOS 27 terminates apps
  without a scene manifest at launch.
- The README and quick-start say how to set the iOS deployment target without Xcode.
- The README called `RelayHttpClient.initialize()` as though it were static; it is an instance
  method, `client.initialize()`.
- `android/build.gradle` carries the plugin version instead of a placeholder `1.0`.
- The README and quick-start document the errors: a new Errors section covers `RelayException`,
  `reason`, and the four recovery exceptions. The `send()` samples caught `PlatformException`, which
  `send()` no longer throws, and printed `errorMessage`, which `send()` never sets; they now catch
  `RelayException` and print the origin's status and body.

### Fixed
- The Android library declares `minSdk` 28. It declared none, so the manifest merger treated it as
  targeting a pre-1.6 SDK and gave every app that depended on it `READ_PHONE_STATE`,
  `READ_EXTERNAL_STORAGE` and `WRITE_EXTERNAL_STORAGE`, which the plugin never used.
- A request sent right after `repair()` or `updateSettings()` ended with status 0 and no error, and
  any open stream ended with it. Their result event carries no stream id, and `stream()` delivered
  such events to every open stream; it now takes only events tagged with its own id.
- `send()` throws a `RelayException` when the stream ends before any response, instead of returning
  status 0.
- **The typed relay exceptions are thrown again.** They were keyed on the previous protocol's
  559-569, which a frame version 2 relay never sends, so every refusal arrived as a plain
  `RelayException`. They are now keyed on the 470-490 registry reason: a replaced pair is
  `PairReplacedRetryableException`, a forgotten session (475) `FullRepairCompletedRetryableException`.
  `RelayProtocolErrorException` is no longer thrown and is kept so existing code compiles.
- On iOS, a refused request threw a raw `PlatformException(SSE_START_ERROR)`; it is now the same
  typed `RelayException` as on Android. An iOS stream that failed after opening ended as though it
  had completed; it now ends with the error.
- On Android, `repair()` returned before the repair ran; it now returns once it has finished, and
  throws when it fails, as on iOS.
- The quick-start said the key exchange is Kyber-512. It is Kyber-1024.
- The quick-start's links to the README pointed at a `main` branch the public repository does not
  have; they now open the repository's README.
- **`pathnamePrefix` does the same thing on both platforms.** On Android it was prepended to the
  encrypted route and the request went to the root of the host; on iOS it named where the relay
  is mounted. Both now use the iOS (and 4.x) meaning, through relay 5.3.1: the request goes to
  `<serverUrl>/<prefix>/` and the control plane to `<serverUrl>/<prefix>/api/...`, the prefix
  unencrypted and not added to `route`.
- **`startUpload` and `startDownload` return the operation id**, as the README already showed,
  and `cancelOperation(id)` stops that transfer on both platforms. Android returned "Upload
  started", and iOS returned a status string only when the transfer finished, so the two futures
  meant different things and no caller could cancel one transfer. Both now resolve when the
  transfer starts; the outcome arrives as a `response` or `failed` event and on
  `relayStreamResponseStream`. On iOS, cancelling ends the transfer and frees its pair. Android's
  `cancelOperation` answered `true` for an id it did not know; it now answers whether it cancelled
  anything, as iOS does.
- **On iOS a route with a query reaches the origin intact.** The plugin built the URL with
  `appendingPathComponent`, which re-encoded the already-encoded route (`?` to `%3F`), and only
  the library's old decoding of the path undid it. Relay 5.3.1 sends the path as written, so the
  plugin now builds the URL from the route as given. On Android, uploads and downloads dropped the
  route's query; they keep it.
- **iOS no longer labels download progress as upload progress**, and reports a transfer that ended
  without a response as a `failed` event, as Android does. Download progress is reported on
  neither platform: a relay response declares no length.
- README: streamed uploads are subject to the relay's `maxRequestBodyBytes` (frame version 2 counts
  the whole body; the README said they were exempt); download events are the ones the plugin
  sends; and a failed request is never retried for you (the README said it was retried once).

### Deprecated
- `RelayOperationEventType` values neither platform emits: `uploadCompleted`, `uploadError`,
  `downloadProgress`, `downloadCompleted`, `downloadError`, `connecting`, `firstVisibleText`,
  `event`, `malformedRecord` and `cancelled`. Removed in 5.4.0.


## [5.3.0] - 2026-09-30

### Changed

- **Requires a relay speaking frame version 2; built on Relay 5.3.0 for iOS and Android
  (breaking).** The wire format changed in both directions, so this release cannot talk to
  a relay still on the previous frame, and earlier plugin versions cannot talk to a frame v2
  relay — the relay answers them 478. Upgrade the plugin together with your relay.

- **Minified Android release builds no longer abort on the first request.** Flutter enables
  R8 for release builds by default, and the MTE core's native code reads its Java fields by
  name; Relay Android 5.3.0 now ships the keep rule that the published MTE core lacked.
  Previously such a build died with `JNI FatalError … MteBase.init() failed to get
  myEntropyInput`, uncatchable from Dart.

- **`headersToEncrypt` is now `unencryptedHeaders`, and its meaning is inverted (breaking).**
  This was a live security inversion, not just a stale name. The native libraries renamed the
  parameter in v5 — V4 encrypted only what you listed, v5 encrypts everything and exposes only
  what you list — and this plugin kept passing its `headersToEncrypt` list straight into the
  library's `unencryptedHeaders`. A Flutter caller writing `headersToEncrypt: ['Authorization']`
  to protect that header got it **exposed in the clear** on the hop to the relay.

  The plugin's own example app and its README taught the pattern:
  `headersToEncrypt: ['Content-Type', 'Authorization']`. Both are corrected. `Content-Type` is
  reserved and the current library throws when it is listed, so that example would also have
  failed outright.

  Migration: in most cases drop the argument. Everything is encrypted by default.

- The native libraries are pinned to relay client **5.3.0-beta.1**, which is not published yet. The
  wire format changed and public API was removed, so no released artifact matches these call
  sites; the pin says so rather than resolving an older one that does not. The pre-release is
  pinned with `.exact` on the SPM side: SemVer ranges exclude pre-release versions, so `from:`
  would not do what it appears to.

### Removed

- **Four duplicate method-channel APIs and the six shims that translated between them.**
  `relayUploadFile`, `relayDownloadFile`, `rePair` and `adjustRelaySettings` are gone; the
  survivors are `startUpload`, `startDownload`, `repair` and `updateSettings`. Each pair
  reached the same native handler through a `map…ArgsToLegacy` translation on both platforms,
  so the plugin carried eight entry points to serve four operations.

  The wire now speaks one vocabulary end to end: `serverUrl` rather than `url`,
  `destinationPath` rather than `downloadLocation`. No compatibility fallbacks — the
  `MissingPluginException` paths existed only to reach the removed names.

- **`RelayFileUploadRequest.localFilePath`.** It was required, mapped to `filePath`, and read
  by nothing on either platform. The relay never loads a file from disk: the caller opens the
  upload, receives a stream id, and writes the bytes with `sendChunk`/`closeStream`. A caller
  following the parameter's promise — hand over a path, await the result — would have waited
  forever for a body nobody was sending.


- **`preventStreaming`** from `RelayRequest`. It does not exist in the relay server, and the
  frame byte it was written to is the protocol's Stream Flag, meaning "the body is an MKE chunk
  stream". Neither native side ever read the value out of the method-channel map, so no
  behaviour changes.

### Fixed

- **File upload and download work again, on both platforms.** Collapsing the duplicate
  method-channel APIs left `startUpload` and `startDownload` without the `method` argument
  both native handlers require, so every call failed with `INVALID_ARGUMENTS`. Each request
  now sends it (`POST` for an upload, `GET` for a download), and a test pins every argument
  the native handlers check.
- **Android downloads no longer 404.** The plugin passed the destination path and the
  pathname prefix to the native library in each other's places, so the device file path was
  put in front of the route and the relay matched nothing.

- The example app rendered every successful text response as "empty response body". Its
  `_toUint8List` helper answered `null` for a `String`, and `RelayResponse.bodyUtf8` is a
  `String` — so the payload arrived and the example discarded it on the way to the screen.

- The Android download binding no longer sets `pathnamePrefix` twice. It had been assigning the
  field *and* passing the argument, with a comment saying it was unsure which one mattered —
  the library took the argument and ignored the field. The library now reads the field alone.



## [5.0.0] - 2026-06-03

### Added
- `MteRelayClient` class — new primary V5 Dart API with typed request/response models (`RelayRequest`, `RelayResponse`, `RelayFileDownloadRequest`, `RelayFileUploadRequest`, `RelayClientSettings`, `RelayOperationEvent`)
- `MteRelayClient.events` stream (`Stream<RelayOperationEvent>`) replacing the V4 multi-stream callback pattern for all non-upload operations
- `MteRelayClient.getSettings()` and `updateSettings()` for typed relay settings read/write
- `MteRelayClient.startDownload()` for streamed file download directly to disk
- `MteRelayClient.repair()` for manual re-pairing
- `MteRelayClient.startRelaySse()` / `cancelRelaySse()` for Server-Sent Event stream support
- `MteRelayClient.cancelOperation()` to cancel in-progress operations
- `MteRelayClient.getKeepAliveDiagnostics()` for connection diagnostics
- Android relay dependency override support for local Maven/direct AAR usage (`mteRelayAndroidGroup`, `mteRelayAndroidArtifact`, `mteRelayAndroidVersion`, `mteRelayAndroidAarPath`)
- iOS local relay library override via `MTE_RELAY_IOS_PATH` environment variable or `mteRelayIosPath` property
- Expanded testing summary for finalized V5 validation status and runtime verification notes
- Repository pre-commit audit prompt at `.github/prompts/pre-commit-audit.prompt.md`
- README API reference coverage for `getPlatformVersion()` under a "Platform Metadata" section

### Changed
- **BREAKING:** Primary Dart client class is now `MteRelayClient`; `MteRelayClientPlugin` is retained for file uploads only
- **BREAKING:** `initializeRelay()` → `initialize()`
- **BREAKING:** `relayDataTask(Map)` → `send(RelayRequest)` returning typed `RelayResponse`
- **BREAKING:** `relayDownloadFile(Map)` → `startDownload(RelayFileDownloadRequest)` with `destinationPath`
- **BREAKING:** `rePair({url, pathnamePrefix})` → `repair(serverUrl, {pathnamePrefix})`
- **BREAKING:** `adjustRelaySettings({url, pairPoolSize})` → `updateSettings(serverUrl, RelayClientSettings)`
- **BREAKING:** `enableFileLogging({'url', 'isEnabled'})` → `enableFileLogging(bool)` (no URL, no Map)
- **BREAKING:** `readLogFile({'url'})` → `readLogFile()` (no args)
- **BREAKING:** `clearLogFile({'url'})` → `clearLogFile()` (no args)
- **BREAKING:** Request field `url` → `serverUrl` in all typed models
- **BREAKING:** Request field `body` → `bodyUtf8` / `bodyBase64` in `RelayRequest`
- **BREAKING:** Request field `downloadLocation` → `destinationPath` in `RelayFileDownloadRequest`
- **BREAKING:** `Result` / `NativeHttpResponse` response wrappers replaced by `RelayResponse`
- **BREAKING:** iOS minimum deployment target raised to 16.0
- Single import (`mte_relay_client_plugin.dart`) covers all V5 types; `mte_relay_response_model.dart` and `mte_relay_native_response.dart` no longer needed
- Migrated Android plugin bridge to V5-only relay usage (removed legacy reflection/fallback signature probing)
- Android settings bridge now uses `RelayClientSettings` and `getRelaySettings(serverUrl)` for typed read/write settings flows
- Updated iOS native bridge to V5 async/await relay APIs
- Updated method channel to dual-channel architecture (`mte_relay/methods` + `mte_relay/events`) for typed V5 operations alongside legacy channel
- Updated README to document V5 API throughout with a comprehensive "Migration from V4" section
- Updated `dev_docs/flutter-spm.md` quick-start guide for V5 with full breaking changes section
- Updated example app streaming behavior and multipart construction for stable V5 upload/download operation

### Fixed
- Fixed streamed upload bridge sequencing and stream lifecycle handling to prevent premature pipe closure
- Fixed streamed download request property handling to ensure non-empty `downloadPath` assignment for relay V5
- Fixed stream callback null-safety handling in Android bridge to avoid `NullPointerException` on null response payloads
- Fixed analyzer findings in example/test code by removing redundant nullable initialization and unused locals


## [4.5.0] - 2026-03-10

### Added
-

### Changed
- Migrated iOS Swift package dependency from `eclypses-aws-mte-relay-client-ios` to `mte-relay-client-ios` and updated to `4.6.0`
- Updated iOS plugin minimum deployment target to `iOS 16.0`
- Updated example app default relay server URL to `https://mte-relay-demo-relay-server.eclypses.com`

### Fixed
-


## [4.4.0] - 2026-03-05

### Added
- Comprehensive Dart test suite across response models, platform interface, method channel bridge, and public API delegation
- Reusable test fixtures and fake platform helpers under `test/fixtures` and `test/helpers`
- Testing guide in `dev_docs/TESTING_SUMMARY.md`

### Changed
- Azure pipeline aligned to shared plugin pattern: run analyze + tests with coverage on `develop` and `master`
- Release workflow script updated to also bump README git ref and include README in release commit set
- Dart SDK constraints normalized from dev SDK pins to stable-compatible constraints in root and example pubspec files

### Fixed
- Removed duplicate `4.3.0` section and duplicate reference entry in changelog
- Corrected malformed changelog release links (including `4.2.8`, `4.2.9`) and standardized tag link format
- Synced README dependency example version ref to current plugin version


## [4.3.0] - 2026-01-22

### Added
- Added dev_docs directory and release script

### Changed
- Enhanced README to be a comprehensive implementation guide, suitable for all experience levels

### Fixed
- Removed Pod-based files


## [4.2.11] - 2025-09-30

### Added 
-

### Changed
- Updated mte_relay_client_plugin.java to remove unneeded Override
- Updated pubspec.yaml to pull updated MteRelay library
- Updated Version number throughout

### Fixed
-

## [4.2.10] - 2025-09-05

### Added 
-

### Changed
- Updated mte_relay_client_plugin.java to remove unneeded Override
- Updated pubspec.yaml to pull updated MteRelay library
- Updated Version number throughout

### Fixed
-

## [4.2.9] - 2025-09-04

### Added
-

### Changed
- Updated to use Swift Package Manager instead of CocoaPods
- Updated Version number throughout

### Fixed
-

## [4.2.8] - 2025-09-03

### Added 
-

### Changed
- Updated to reference updated MteRelay for iOS
- Updated Version number throughout

### Fixed
-

## [4.2.7] - 2025-09-03

### Added 
- 

### Changed
- Updated mte_relay_client_plugin.podspec

### Fixed
-

## [4.2.6] - 2025-09-02

### Added 
-

## [4.2.5] - 2025-09-02

### Added 
-

### Changed
- Updated Version number in README.md

### Fixed
-

## [4.2.4] - 2025-09-02

### Added 
-

### Changed
- Updated Version number in pubspec.yaml

### Fixed
-

## [4.2.3] - 2025-08-27

### Added 
-

### Changed
- Updated Version number in pubspec.yaml
- Removed escape characters from Android Response Body Json
- Removed square brackets from Android Response Headers
- Upgraded iOS Relay Package which downgraded iOS Target from v16 to v14

### Fixed
-

## [4.2.2] - 2025-07-03

### Added 
-

### Fixed
-

## [4.2.1] - 2025-05-21

### Added 
-

### Changed
- Updated Version number in pubspec.yaml
- Removed escape characters from Android Response Body Json
- Removed square brackets from Android Response Headers
- Upgraded iOS Relay Package which downgraded iOS Target from v16 to v14

### Fixed
-

## [1.0.0] - Initial Release

### Added
- Initial Release. iOS plugin calls are working. Android not yet implemented.

[1.0.0]: https://github.com/Eclypses/mte-relay-client-flutter/releases/tag/v1.0.0
[4.2.1]: https://github.com/Eclypses/mte-relay-client-flutter/releases/tag/v4.2.1
[4.2.2]: https://github.com/Eclypses/mte-relay-client-flutter/releases/tag/v4.2.2
[4.2.3]: https://github.com/Eclypses/mte-relay-client-flutter/releases/tag/v4.2.3
[4.2.4]: https://github.com/Eclypses/mte-relay-client-flutter/releases/tag/v4.2.4
[4.2.5]: https://github.com/Eclypses/mte-relay-client-flutter/releases/tag/v4.2.5
[4.2.6]: https://github.com/Eclypses/mte-relay-client-flutter/releases/tag/v4.2.6
[4.2.7]: https://github.com/Eclypses/mte-relay-client-flutter/releases/tag/v4.2.7
[4.2.8]: https://github.com/Eclypses/mte-relay-client-flutter/releases/tag/v4.2.8
[4.2.9]: https://github.com/Eclypses/mte-relay-client-flutter/releases/tag/v4.2.9
[4.2.10]: https://github.com/Eclypses/mte-relay-client-flutter/releases/tag/v4.2.10
[4.2.11]: https://github.com/Eclypses/mte-relay-client-flutter/releases/tag/v4.2.11
[4.3.0]: https://github.com/Eclypses/mte-relay-client-flutter/releases/tag/v4.3.0

[4.4.0]: https://github.com/Eclypses/mte-relay-client-flutter/releases/tag/v4.4.0

[4.5.0]: https://github.com/Eclypses/mte-relay-client-flutter/releases/tag/v4.5.0
[5.0.0]: https://github.com/Eclypses/mte-relay-client-flutter/releases/tag/v5.0.0

[5.3.0]: https://github.com/Eclypses/relay-client-plugin-flutter/releases/tag/v5.3.0

[5.3.1]: https://github.com/Eclypses/relay-client-plugin-flutter/releases/tag/v5.3.1
[5.4.0]: https://github.com/Eclypses/relay-client-plugin-flutter/releases/tag/v5.4.0
