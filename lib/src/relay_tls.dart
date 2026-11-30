import 'dart:convert';
import 'dart:typed_data';

import 'package:meta/meta.dart';

import '../relay_exceptions.dart';

/// The client certificate and private key the relay presents when a server asks for one.
class RelayClientIdentity {
  /// A PKCS#12 file's bytes and password. The native library reads it when `configureTls` or
  /// `setClientIdentity` runs, and throws [RelayConfigurationException] when it cannot.
  RelayClientIdentity.pkcs12(Uint8List bytes, String password)
      : _kind = 'pkcs12',
        _data = bytes.isEmpty
            ? throw ArgumentError.value(bytes, 'bytes', 'must not be empty')
            : Uint8List.fromList(bytes),
        _password = password,
        _alias = null;

  /// An iOS keychain identity label or an Android KeyChain alias, read again for every new
  /// connection. On Android the app needs a KeyChain grant for the alias.
  RelayClientIdentity.keychain(String alias)
      : _kind = 'keychain',
        _data = null,
        _password = null,
        _alias = alias.isEmpty ? throw ArgumentError.value(alias, 'alias', 'must not be empty') : alias;

  final String _kind;
  final Uint8List? _data;
  final String? _password;
  final String? _alias;

  /// The method channel arguments. The password crosses the channel and is never logged.
  @internal
  Map<String, Object?> toMap() => {
        'kind': _kind,
        'data': _data,
        'password': _password,
        'alias': _alias,
      };

  @override
  String toString() => _kind == 'pkcs12'
      ? 'RelayClientIdentity.pkcs12(${_data!.length} bytes)'
      : 'RelayClientIdentity.keychain($_alias)';
}

/// Client certificate and trust settings for every connection the relay opens. Give them to
/// `MteRelayClient.configureTls` before the first request or `initialize`.
class RelayTlsOptions {
  const RelayTlsOptions({this.clientIdentity, this.trustedCertificates});

  /// The identity to present, or null to present none until `setClientIdentity`.
  final RelayClientIdentity? clientIdentity;

  /// The only CAs trusted for relay hosts, each as DER or PEM text bytes (a PEM may hold several).
  /// Null or empty uses the platform's trust.
  final List<Uint8List>? trustedCertificates;

  /// The method channel arguments, every trusted certificate as DER. Throws
  /// [RelayConfigurationException] for PEM text with no certificate, bad base64 or an empty block.
  @internal
  Map<String, Object?> toMap() {
    final certificates = trustedCertificates;
    return {
      'identity': clientIdentity?.toMap(),
      'trustedCertificates':
          certificates == null || certificates.isEmpty ? null : _toDer(certificates),
    };
  }
}

final _pemBlock = RegExp(r'-----BEGIN ([A-Z0-9 ]+)-----([^-]*)-----END \1-----');

List<Uint8List> _toDer(List<Uint8List> certificates) {
  final der = <Uint8List>[];
  for (var i = 0; i < certificates.length; i++) {
    final bytes = certificates[i];
    final text = latin1.decode(bytes, allowInvalid: true);
    if (!text.contains('-----BEGIN ')) {
      if (bytes.isEmpty) {
        throw RelayConfigurationException(message: 'trustedCertificates[$i] is empty.');
      }
      der.add(Uint8List.fromList(bytes));
      continue;
    }
    final blocks = _pemBlock.allMatches(text).where((m) => m.group(1) == 'CERTIFICATE').toList();
    if (blocks.isEmpty) {
      throw RelayConfigurationException(
        message: 'trustedCertificates[$i] is PEM text with no CERTIFICATE block.',
      );
    }
    for (final block in blocks) {
      final Uint8List decoded;
      try {
        decoded = base64.decode(block.group(2)!.replaceAll(RegExp(r'\s'), ''));
      } on FormatException {
        throw RelayConfigurationException(
          message: 'trustedCertificates[$i] holds a CERTIFICATE block that is not valid base64.',
        );
      }
      // Caught here, so the error names the caller's position, not one in the expanded DER list.
      if (decoded.isEmpty) {
        throw RelayConfigurationException(
          message: 'trustedCertificates[$i] holds an empty CERTIFICATE block.',
        );
      }
      der.add(decoded);
    }
  }
  return der;
}
