import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'aes.dart';
import 'generate_password.dart';

/// The password lengths [encMapEncode] accepts, in ascii characters: the aes
/// key sizes (128, 192 and 256 bits).
const List<int> encMapPasswordLengths = [16, 24, 32];

/// Whether [map] is an obfuscated map ([encMapEncode]): it has a `password`
/// and an `enc` text.
///
/// [map] may be null (false then). Nothing is decrypted: a damaged map is
/// still one, [encMapDecode] tells.
bool encMapIsEnc(Map<Object?, Object?>? map) =>
    map?['password'] is String && map?['enc'] is String;

/// The obfuscated map of [secret]: `type`, the [clear] entries, `password`
/// and `enc` (the aes text of the json of [secret], base 64), in that order.
///
/// The encrypted text is the sha256 (hex) of the json then the json: a
/// damaged `enc` (a paste slip) is refused by [encMapDecode] instead of
/// decoding to another secret (aes CTR has no integrity check). A checksum,
/// not a MAC: it does not resist a deliberate change.
///
/// ```json
/// {
///   "type": "<type>",
///   "<clear key>": "<clear value>",
///   "password": "<16, 24 or 32 characters>",
///   "enc": "<aes, base 64>"
/// }
/// ```
///
/// The password is in the map, next to the text it decrypts: this hides
/// [secret] from a glance, a grep or a secret scanner, nothing more. Keep
/// the map where [secret] itself could be kept.
///
/// - [secret]: the values to hide, json encodable.
/// - [type]: what the map holds (`my_api_key_enc`), read by the caller.
/// - [clear]: entries shown in clear (an id, a public key), never secret;
///   none of them may be named `type`, `password` or `enc`.
/// - [password]: 16, 24 or 32 ascii characters ([encMapPasswordLengths]), a
///   random one ([generatePassword], 32 characters) by default, so the same
///   [secret] never obfuscates the same way twice.
///
/// Throws an [ArgumentError] for a [password] of another length, or a
/// [clear] entry named `type`, `password` or `enc`.
///
/// Returns a new map, its json ([encMapToJson]) is a dart map literal too.
Map<String, Object?> encMapEncode(
  Map<String, Object?> secret, {
  required String type,
  Map<String, Object?>? clear,
  String? password,
}) {
  password ??= generatePassword();
  if (!encMapPasswordLengths.contains(utf8.encode(password).length)) {
    throw ArgumentError('The password must be 16, 24 or 32 ascii characters');
  }
  for (var key in ['type', 'password', 'enc']) {
    if (clear?.containsKey(key) ?? false) {
      throw ArgumentError('A clear entry cannot be named $key');
    }
  }
  var json = jsonEncode(secret);
  return {
    'type': type,
    ...?clear,
    'password': password,
    'enc': aesEncrypt('${_checksum(json)}$json', password),
  };
}

/// The secret map of an obfuscated [map] ([encMapEncode]).
///
/// The `type` and the clear entries are not checked: the caller compares
/// them with the secret it gets.
///
/// - [map]: the obfuscated map, as encoded or read back from its json.
/// - [what]: what [map] holds (`API key`), named in the error.
///
/// Throws a [FormatException] when [map] is not an obfuscated map
/// ([encMapIsEnc]) or does not decrypt (a wrong password, a damaged text: the
/// checksum of [encMapEncode] does not match); the message names [what] and
/// never quotes a value.
///
/// Returns the secret map, its keys as strings.
Map<String, Object?> encMapDecode(
  Map<Object?, Object?> map, {
  String what = 'obfuscated map',
}) {
  var enc = map['enc'];
  var password = map['password'];
  if (enc is! String || password is! String) {
    throw FormatException('The $what is not obfuscated (no password or enc)');
  }
  Object? secret;
  try {
    var text = aesDecrypt(enc, password);
    var json = text.substring(_checksumLength);
    if (text.substring(0, _checksumLength) == _checksum(json)) {
      secret = jsonDecode(json);
    }
  } catch (_) {
    // Not decrypted: said below, without the error (it may quote the text).
  }
  if (secret is! Map) {
    throw FormatException(
      'The $what does not decrypt or is damaged (enc or password)',
    );
  }
  return secret.map((key, value) => MapEntry(key.toString(), value));
}

/// The json of an obfuscated [map] ([encMapEncode]), indented with 2 spaces:
/// to paste as a dart map literal (in a `fromMapEnc(...)` call) or to write
/// in a git ignored file.
String encMapToJson(Map<String, Object?> map) =>
    const JsonEncoder.withIndent('  ').convert(map);

/// The length of [_checksum], in hex characters.
const _checksumLength = 64;

/// The sha256 of [json] in hex, prepended to it in the encrypted text.
String _checksum(String json) => sha256.convert(utf8.encode(json)).toString();
