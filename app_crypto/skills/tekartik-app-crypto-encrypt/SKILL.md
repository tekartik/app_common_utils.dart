---
name: tekartik-app-crypto-encrypt
description: >-
  Use when encrypting or decrypting strings (settings, tokens, local storage
  values) with tekartik_app_crypto: encrypt, decrypt, StringEncrypter,
  defaultEncryptedFromRawPassword, aesEncrypterFromPassword, aesEncrypt,
  aesDecrypt, salsa20EncrypterFromPassword, encryptTextPassword16FromText,
  EncryptCodec, defaultEncryptCodec, salsa20EncryptCodec and the
  encrypt.dart / encrypt_codec.dart imports; or when obfuscating a secret
  map pasted in the code (a key pair, credentials, a service account) with
  enc_map.dart: encMapEncode, encMapDecode, encMapIsEnc, encMapToJson.
---

# String encryption (tekartik_app_crypto)

`tekartik_app_crypto` wraps `package:tekartik_encrypt` (an `encrypt` fork) in
string-in / string-out helpers: AES with a fixed zero IV (deterministic),
AES with a random IV prepended to the output, and Salsa20. Everything works
on the VM, on the web and in Flutter.

**None of them is authenticated**: AES runs in CTR mode (`AES(key)` defaults
to SIC) and there is no MAC, so a ciphertext can be modified to decrypt to a
chosen text without the password. Use them to obfuscate local/app data, not
to protect data an attacker can modify (api requests, tokens, cookies): for
that use AES-GCM (`AES(key, mode: AESMode.gcm)`, a new random 12 byte IV per
value), which rejects a modified value.

## Guidelines

* Dependency (git, not on pub.dev - the package lives in the `app_crypto/`
  directory of the repo):
  ```yaml
  dependencies:
    tekartik_app_crypto:
      git:
        url: https://github.com/tekartik/app_common_utils.dart
        path: app_crypto
  ```
* Imports: `package:tekartik_app_crypto/encrypt.dart` (functions and
  encrypters), `package:tekartik_app_crypto/encrypt_codec.dart` (the
  `dart:convert` `Codec` wrappers) and `package:tekartik_app_crypto/enc_map.dart`
  (the obfuscated map of a secret, below).
* Password rule for every AES entry point: the password must be **16, 24 or
  32 UTF-8 bytes** (128/192/256-bit key) - it is used raw as the key
  (`Key.fromUtf8`), never stretched. Non-ASCII characters count for more than
  one byte. A wrong length throws from the underlying library. Derive a valid
  one from arbitrary text with `encryptTextPassword16FromText(text)` (base64
  of the MD5 digest, truncated to 16 chars) or generate one with
  `generatePassword(length: 32)` from `password_generator.dart`.
* Deterministic AES: `encrypt(text, password)` / `decrypt(base64, password)`
  use an all-zero IV in CTR mode, so every value encrypted with a password
  uses the same key stream: one known value and its ciphertext reveal the
  start of every other value (a two-time pad), and equal plaintexts give
  equal outputs. Keep it to read existing data; never use it for secrets.
  `defaultEncryptedFromRawPassword(password)` and
  `defaultEncryptCodec(rawPassword:)` behave the same.
* Randomized AES (preferred for stored data): `aesEncrypterFromPassword(
  password)` returns a `StringEncrypter` that generates a fresh 16-byte IV per
  call and prepends it as 24 base64 chars to the ciphertext; `decrypt` reads
  it back. `aesEncrypt(text, password)` / `aesDecrypt(encoded, password)` are
  one-shot versions of the same thing. Two calls on the same input give
  different output - never compare ciphertexts, decrypt and compare.
* Salsa20: `salsa20EncrypterFromPassword(password)` accepts **any** password
  length (it is MD5-hashed into the 16-byte key) and prepends a 12 base64
  chars IV (8 random bytes). Convenient when you cannot control the password
  length; AES is the better default for new code.
* `StringEncrypter` is the common interface (`String encrypt(String input)`,
  `String decrypt(String encrypted)`). Depend on it in your own classes so the
  algorithm stays swappable, and build the instance once (creating it per call
  is wasteful).
* Codecs: `defaultEncryptCodec(rawPassword: ...)` and
  `salsa20EncryptCodec(password: ...)` return an `EncryptCodec`, a
  `Codec<String, String>` - `encode`/`decode`, `encoder`/`decoder`, and it
  fuses with other converters (`jsonEncode` output in, base64 string out).
  `EncryptCodec(encrypter: someStringEncrypter)` wraps any `StringEncrypter`,
  including `aesEncrypterFromPassword(...)`.
* Security caveats to respect: the password is the key, so keep it out of the
  repo; ciphertext is not authenticated (no MAC): flipping bits of a
  ciphertext flips the same bits of the decrypted text, so a modified payload
  can decrypt to a text chosen by an attacker (no error); MD5-derived keys
  (`encryptTextPassword16FromText`, Salsa20: one unsalted MD5) are only as
  strong as the source text. This package protects local/app data, it is not
  a protocol crypto library.
* Anti-patterns: passing a user password of arbitrary length to the AES
  helpers; expecting `aesEncrypt` output to be stable; storing the zero-IV
  output of `encrypt()` for large sets of similar values; re-deriving the
  encrypter on every read in a hot loop.

## Obfuscated maps (enc_map.dart)

A secret kept in a private repository (a key pair, api credentials, a
service account) is pasted in the code as an obfuscated map rather than in
clear: the type, a few clear hints, a random password and the aes text of
the secret.

```json
{
  "type": "my_api_key_enc",
  "keyId": "key-1234",
  "password": "<16, 24 or 32 characters, random>",
  "enc": "<aes of the sha256 and json of the secret, base 64>"
}
```

* **Nothing more than obfuscation**: the password is next to the text, so
  this hides the secret from a glance, a grep or a secret scanner, not from
  anyone who reads the map. Keep the map where the clear secret could be
  kept (a private repository), never in a public one.
* `encMapEncode(secret, type: ..., clear: {...}, password: ...)`: the map,
  keys in that order (`type`, the clear entries, `password`, `enc`). The
  password is random by default (`generatePassword()`, 32 characters), so
  the same secret never gives the same map; a given one must be 16, 24 or
  32 ascii characters (`encMapPasswordLengths`), else an `ArgumentError`. A
  clear entry named `type`, `password` or `enc` is an `ArgumentError` too.
* `encMapDecode(map, what: 'API key')`: the secret map back. A
  `FormatException` when the map is not obfuscated or does not decrypt (a
  wrong password, a damaged text: the encrypted text starts with the sha256
  of the json, checked, so a paste slip is refused instead of decoding to
  another secret; a checksum, not a MAC), naming `what`, never quoting a
  value.
  The `type` and the clear entries are not checked: compare them with the
  secret in your own `fromMapEnc`.
* `encMapIsEnc(map)`: a `password` and an `enc` text (nothing decrypted).
* `encMapToJson(map)`: the json indented with 2 spaces, a dart map literal
  too: print it, paste it in a `const` map or a `fromMapEnc({...})` call of
  a library of `lib/src` (not exported).
* The usual class shape: `toMapEnc({String? password})` /
  `toJsonEnc({String? password})` / `factory fromMapEnc(Map map)` around
  these functions, `fromMapEnc` checking the clear hints against the
  decrypted secret.

## Examples

### Legacy deterministic AES (reading existing data)

```dart
import 'package:tekartik_app_crypto/encrypt.dart';

void main() {
  // Zero IV: one key stream for all the values, never for secrets.
  // Exactly 32 ASCII characters.
  var password = 'E4x0TwbkJC-xK4KGC4zJF9j0Rh5WLgR1';
  var encrypted = encrypt('my secret', password);
  print(encrypted); // stable base64 for a given input/password
  print(decrypt(encrypted, password)); // my secret
}
```

### Randomized AES with a derived password

```dart
import 'package:tekartik_app_crypto/encrypt.dart';

void main() {
  // Any user text becomes a valid 16 chars password.
  var password = encryptTextPassword16FromText('user pass phrase');
  StringEncrypter encrypter = aesEncrypterFromPassword(password);

  var first = encrypter.encrypt('token-1234');
  var second = encrypter.encrypt('token-1234');
  print(first == second); // false: random IV prepended
  print(encrypter.decrypt(first)); // token-1234
  print(aesDecrypt(second, password)); // token-1234
}
```

### Salsa20 with an arbitrary length password

```dart
import 'package:tekartik_app_crypto/encrypt.dart';

void main() {
  var encrypter = salsa20EncrypterFromPassword('short');
  var encrypted = encrypter.encrypt('hello');
  print(encrypter.decrypt(encrypted)); // hello
}
```

### Encrypted JSON through a Codec

```dart
import 'dart:convert';

import 'package:tekartik_app_crypto/encrypt.dart';
import 'package:tekartik_app_crypto/encrypt_codec.dart';

class SecretStore {
  final EncryptCodec codec;

  /// Randomized AES, password must be 16, 24 or 32 bytes.
  SecretStore(String password)
    : codec = EncryptCodec(encrypter: aesEncrypterFromPassword(password));

  String write(Map<String, Object?> value) => codec.encode(jsonEncode(value));

  Map<String, Object?> read(String encoded) =>
      jsonDecode(codec.decode(encoded)) as Map<String, Object?>;
}

void main() {
  var store = SecretStore(encryptTextPassword16FromText('app-key'));
  var encoded = store.write({'token': 'abc', 'refresh': 'def'});
  print(store.read(encoded)['token']); // abc

  // Legacy deterministic variant (zero IV), straight from a raw password.
  var codec = defaultEncryptCodec(rawPassword: 'E4x0TwbkJC-xK4KGC4zJF9j0Rh5WLgR1');
  print(codec.decode(codec.encode('test'))); // test
}
```
