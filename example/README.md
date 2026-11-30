# mte_relay_client_plugin_example

Demonstrates how to use the mte_relay_client_plugin plugin.

## Getting Started

This project is a starting point for a Flutter application.

A few resources to get you started if this is your first Flutter project:

- [Lab: Write your first Flutter app](https://docs.flutter.dev/get-started/codelab)
- [Cookbook: Useful Flutter samples](https://docs.flutter.dev/cookbook)

For help getting started with Flutter development, view the
[online documentation](https://docs.flutter.dev/), which offers tutorials,
samples, guidance on mobile development, and a full API reference.

## Client certificate lab rows

`integration_test/mtls_test.dart` runs rows A1, R2 and R1 of the client certificate work against
the shared lab (MTE Relay A on 8443 requiring a certificate, MTE Relay B on 8444 requiring one for
`relay.mte.test`). Without `MTLS_LAB` the tests skip. Write the defines from the lab's `tls`
folder:

```bash
python3 - <<'PY' > mtls-lab.json
import base64, json, pathlib
tls = pathlib.Path("<lab>/tls")
print(json.dumps({
    "MTLS_LAB": "https://10.0.2.2",  # https://localhost on a Mac simulator
    "MTLS_LAB_CA": base64.b64encode((tls / "ca.crt").read_bytes()).decode(),
    "MTLS_LAB_P12": base64.b64encode((tls / "client-3des.p12").read_bytes()).decode(),
}))
PY
flutter test integration_test/mtls_test.dart -d <device> --dart-define-from-file=mtls-lab.json
```

The x86_64 Android emulator cannot run the x86_64 MTE build, but runs an arm64 only app under
ARM translation. Build the test as a profile app for arm64 alone, install it, and read the result
from logcat:

```bash
flutter build apk --profile --split-per-abi --target-platform android-arm64   -t integration_test/mtls_test.dart --dart-define-from-file=mtls-lab.json
adb install -r build/app/outputs/flutter-apk/app-arm64-v8a-profile.apk
adb shell am start -n com.eclypses.mte_relay_client_plugin_example/.MainActivity
adb logcat -s flutter:I   # ends with "All tests passed!" or the failure
```

`relay.mte.test` must resolve to the lab from the device: `/etc/hosts` on a Mac; on the
emulator, start it with `-dns-server` pointing at a DNS server that answers `*.mte.test` with
`10.0.2.2`, or run the lab's `emulator-proxy.mjs` and point the emulator's proxy at it
(`adb shell settings put global http_proxy 10.0.2.2:8897`, cleared with `:0`). To build against a native relay that is not on Maven Central yet, put
`mteRelayAndroidRepository=<Maven repository folder or URL>` in `android/local.properties`, on a
line of its own, with forward slashes (`C:/maven-repo`) or as a `file:///C:/maven-repo` URL.
