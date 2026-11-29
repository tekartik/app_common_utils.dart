import 'dart:convert';

import 'package:tekartik_app_crypto/enc_map.dart';
import 'package:test/test.dart';

void main() {
  group('enc_map', () {
    var secret = <String, Object?>{'privateKey': 'my-secret-value', 'n': 1};
    test('round trip', () {
      var map = encMapEncode(secret, type: 'test_enc', clear: {'id': 'a'});
      expect(map.keys, ['type', 'id', 'password', 'enc']);
      expect(map['type'], 'test_enc');
      expect(map['id'], 'a');
      expect(encMapIsEnc(map), isTrue);
      expect(encMapDecode(map), secret);
      expect(encMapDecode(jsonDecode(encMapToJson(map)) as Map), secret);
    });
    test('json indent', () {
      var map = encMapEncode(secret, type: 't');
      expect(encMapToJson(map), startsWith('{\n  "type": "t",\n'));
    });
    test('random password', () {
      var map1 = encMapEncode(secret, type: 't');
      var map2 = encMapEncode(secret, type: 't');
      expect((map1['password'] as String).length, 32);
      expect(map1['password'], isNot(map2['password']));
      expect(map1['enc'], isNot(map2['enc']));
    });
    test('given password', () {
      var password = 'abcdefghijklmnop'; // 16
      expect(
        encMapEncode(secret, type: 't', password: password)['password'],
        password,
      );
      expect(encMapPasswordLengths, [16, 24, 32]);
      expect(
        () => encMapEncode(secret, type: 't', password: 'short'),
        throwsArgumentError,
      );
    });
    test('clear entries cannot hide a key', () {
      for (var key in ['type', 'password', 'enc']) {
        expect(
          () => encMapEncode(secret, type: 't', clear: {key: 'x'}),
          throwsArgumentError,
        );
      }
    });
    test('a damaged text never decodes to another secret', () {
      var map = encMapEncode(secret, type: 't');
      var enc = map['enc'] as String;
      const base64Chars =
          'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
      var refused = 0;
      for (var i = 0; i < enc.length; i++) {
        // One character changed, a paste slip.
        var index = base64Chars.indexOf(enc[i]);
        var other = base64Chars[(index + 1) % base64Chars.length];
        var bad = {...map, 'enc': enc.replaceRange(i, i + 1, other)};
        try {
          // The base 64 padding bits may hide a change: the same secret then.
          expect(encMapDecode(bad), secret, reason: 'position $i');
        } on FormatException {
          refused++;
        }
      }
      expect(refused, greaterThan(enc.length - 4));
    });
    test('errors quote no value', () {
      var map = encMapEncode(secret, type: 't');
      for (var bad in [
        {...map, 'password': 'zzzzzzzzzzzzzzzz'},
        {...map, 'enc': 'damaged'},
        <String, Object?>{'privateKey': 'my-secret-value'},
      ]) {
        expect(
          () => encMapDecode(bad, what: 'API key'),
          throwsA(
            isA<FormatException>()
                .having((e) => e.message, 'message', contains('API key'))
                .having(
                  (e) => e.toString(),
                  'text',
                  isNot(contains('my-secret-value')),
                )
                .having(
                  (e) => e.toString(),
                  'text',
                  isNot(contains(map['password'] as String)),
                ),
          ),
        );
      }
      expect(encMapIsEnc({'privateKey': 'x'}), isFalse);
      expect(encMapIsEnc(null), isFalse);
    });
  });
}
