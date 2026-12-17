import 'dart:convert';
import 'dart:math';

import 'package:cryptography/cryptography.dart';

/// Criptografa os dados locais antes de enviá-los ao Google Drive.
///
/// O arquivo gerado contém apenas os parâmetros necessários para a
/// restauração e o conteúdo cifrado. A senha nunca é incluída no backup.
class BackupCrypto {
  static const int formatVersion = 1;
  static const int _iterations = 310000;

  static final Pbkdf2 _kdf = Pbkdf2(
    macAlgorithm: Hmac.sha256(),
    iterations: _iterations,
    bits: 256,
  );

  static final AesGcm _cipher = AesGcm.with256bits();

  static Future<Map<String, dynamic>> encrypt({
    required Map<String, dynamic> data,
    required String password,
  }) async {
    _validatePassword(password);

    final random = Random.secure();
    final salt = List<int>.generate(16, (_) => random.nextInt(256));
    final key = await _kdf.deriveKey(
      secretKey: SecretKey(utf8.encode(password)),
      nonce: salt,
    );

    final nonce = _cipher.newNonce();
    final clearText = utf8.encode(jsonEncode(data));
    final encrypted = await _cipher.encrypt(
      clearText,
      secretKey: key,
      nonce: nonce,
    );

    return {
      'format': 'agenda-aline-encrypted-backup',
      'version': formatVersion,
      'kdf': 'PBKDF2-HMAC-SHA256',
      'iterations': _iterations,
      'cipher': 'AES-256-GCM',
      'salt': base64Encode(salt),
      'nonce': base64Encode(encrypted.nonce),
      'mac': base64Encode(encrypted.mac.bytes),
      'data': base64Encode(encrypted.cipherText),
      'createdAt': DateTime.now().toUtc().toIso8601String(),
    };
  }

  static Future<Map<String, dynamic>> decrypt({
    required Map<String, dynamic> backup,
    required String password,
  }) async {
    _validatePassword(password);

    if (backup['format'] != 'agenda-aline-encrypted-backup' ||
        backup['version'] != formatVersion ||
        backup['kdf'] != 'PBKDF2-HMAC-SHA256' ||
        backup['cipher'] != 'AES-256-GCM' ||
        backup['iterations'] != _iterations) {
      throw const FormatException('Formato de backup não reconhecido.');
    }

    try {
      final salt = base64Decode(backup['salt'] as String);
      final nonce = base64Decode(backup['nonce'] as String);
      final mac = Mac(base64Decode(backup['mac'] as String));
      final cipherText = base64Decode(backup['data'] as String);

      if (salt.length < 16 || nonce.length != 12 || mac.bytes.length != 16) {
        throw const FormatException('Arquivo de backup inválido.');
      }

      final key = await _kdf.deriveKey(
        secretKey: SecretKey(utf8.encode(password)),
        nonce: salt,
      );

      final clearText = await _cipher.decrypt(
        SecretBox(cipherText, nonce: nonce, mac: mac),
        secretKey: key,
      );

      final decoded = jsonDecode(utf8.decode(clearText));
      if (decoded is! Map) {
        throw const FormatException('Conteúdo do backup inválido.');
      }

      return Map<String, dynamic>.from(decoded);
    } on SecretBoxAuthenticationError {
      throw const BackupPasswordException();
    } on FormatException {
      rethrow;
    } catch (_) {
      throw const BackupPasswordException();
    }
  }

  static void _validatePassword(String password) {
    if (password.length < 8) {
      throw ArgumentError('A senha do backup deve ter pelo menos 8 caracteres.');
    }
  }
}

class BackupPasswordException implements Exception {
  const BackupPasswordException();

  @override
  String toString() => 'Senha incorreta ou backup danificado.';
}
