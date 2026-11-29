/// The obfuscated map of a secret: `type`, clear entries, a random password
/// and the aes text of the secret, a json to paste in the code.
///
/// It hides the secret from a glance, a grep or a secret scanner, nothing
/// more: the password is next to the text.
library;

export 'src/enc_map.dart'
    show
        encMapPasswordLengths,
        encMapIsEnc,
        encMapEncode,
        encMapDecode,
        encMapToJson;
