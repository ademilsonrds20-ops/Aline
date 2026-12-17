import 'dart:convert';

import 'package:google_sign_in/google_sign_in.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:http/http.dart' as http;

/// Serviço de autenticação e armazenamento de backups no espaço privado
/// appDataFolder do Google Drive.
class GoogleDriveBackup {
  GoogleDriveBackup._();

  static final GoogleDriveBackup instance = GoogleDriveBackup._();

  static const String _webClientId =
      '675360982201-imucdsfc4bmo8jc670hcasn0soktmp59.apps.googleusercontent.com';
  static const List<String> _scopes = <String>[
    'https://www.googleapis.com/auth/drive.appdata',
  ];
  static const String _baseUrl = 'https://www.googleapis.com/drive/v3';

  final GoogleSignIn _googleSignIn = GoogleSignIn.instance;
  Future<void>? _initialization;
  GoogleSignInAccount? _account;
  String? _accessToken;

  String? get accountEmail => _account?.email;
  bool get isSignedIn => _account != null;

  Future<void> _initialize() {
    return _initialization ??= _googleSignIn.initialize(
      serverClientId: _webClientId,
    );
  }

  /// Abre a seleção de conta Google e solicita acesso somente aos dados
  /// privados deste aplicativo no Drive.
  Future<String> signIn() async {
    await _initialize();

    if (!_googleSignIn.supportsAuthenticate()) {
      throw Exception('Este dispositivo não oferece autenticação Google compatível.');
    }

    final GoogleSignInAccount account =
        await _googleSignIn.authenticate();

    // Usa a mesma conta Google para autenticar também no Firebase.
    // O UID do Firebase será a identidade usada para separar os dados
    // de cada profissional no Firestore.
    final String? idToken = account.authentication.idToken;
    if (idToken == null || idToken.isEmpty) {
      throw Exception(
        'O Google não retornou o token de identificação. '
        'Confira a configuração OAuth do aplicativo no Firebase.',
      );
    }

    await FirebaseAuth.instance.signInWithCredential(
      GoogleAuthProvider.credential(idToken: idToken),
    );

    // Mantém a autorização do Drive separada, pois ela é necessária
    // apenas para criar e restaurar os backups.
    final GoogleSignInClientAuthorization authorization =
        await account.authorizationClient.authorizeScopes(_scopes);

    _account = account;
    _accessToken = authorization.accessToken;
    return account.email;
  }

  Future<String> _token() async {
    await _initialize();

    final GoogleSignInAccount? account = _account;
    if (account == null) {
      throw Exception('Conecte uma conta Google antes de continuar.');
    }

    final GoogleSignInClientAuthorization? existing =
        await account.authorizationClient.authorizationForScopes(_scopes);
    final GoogleSignInClientAuthorization authorization =
        existing ??
        await account.authorizationClient.authorizeScopes(_scopes);

    _account = account;
    _accessToken = authorization.accessToken;
    return _accessToken!;
  }

  Future<Map<String, String>> _headers() async {
    return <String, String>{
      'Authorization': 'Bearer ${await _token()}',
    };
  }

  /// Cria uma nova versão do backup. Não substitui backups anteriores.
  Future<Map<String, dynamic>> uploadBackup(String encryptedBackupJson) async {
    final String boundary =
        'agenda_aline_${DateTime.now().microsecondsSinceEpoch}';
    final Uri uri = Uri.parse(
      'https://www.googleapis.com/upload/drive/v3/files?uploadType=multipart&fields=id,name,createdTime,size',
    );

    final Map<String, dynamic> metadata = <String, dynamic>{
      'name':
          'agenda_aline_backup_${DateTime.now().toUtc().toIso8601String().replaceAll(':', '-')}.json',
      'mimeType': 'application/json',
      'parents': <String>['appDataFolder'],
    };

    final String body = '--$boundary\r\n'
        'Content-Type: application/json; charset=UTF-8\r\n\r\n'
        '${jsonEncode(metadata)}\r\n'
        '--$boundary\r\n'
        'Content-Type: application/json; charset=UTF-8\r\n\r\n'
        '$encryptedBackupJson\r\n'
        '--$boundary--';

    final http.Response response = await http.post(
      uri,
      headers: <String, String>{
        ...await _headers(),
        'Content-Type': 'multipart/related; boundary=$boundary',
      },
      body: body,
    );

    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw Exception('Não foi possível enviar o backup ao Google Drive '
          '(${response.statusCode}): ${response.body}');
    }

    return jsonDecode(response.body) as Map<String, dynamic>;
  }

  /// Lista as versões de backup disponíveis na área privada do aplicativo.
  Future<List<Map<String, dynamic>>> listBackups() async {
    final Uri uri = Uri.https(
      'www.googleapis.com',
      '/drive/v3/files',
      <String, String>{
        'spaces': 'appDataFolder',
        'q': "trashed = false and name contains 'agenda_aline_backup_'",
        'orderBy': 'createdTime desc',
        'pageSize': '100',
        'fields': 'files(id,name,createdTime,size)',
      },
    );

    final http.Response response = await http.get(
      uri,
      headers: await _headers(),
    );

    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw Exception('Não foi possível consultar os backups '
          '(${response.statusCode}): ${response.body}');
    }

    final Map<String, dynamic> data =
        jsonDecode(response.body) as Map<String, dynamic>;
    final List<dynamic> files = data['files'] as List<dynamic>? ?? <dynamic>[];
    return files
        .map((dynamic item) => Map<String, dynamic>.from(item as Map))
        .toList();
  }

  /// Baixa o conteúdo criptografado de uma versão selecionada.
  Future<String> downloadBackup(String fileId) async {
    final Uri uri = Uri.https(
      'www.googleapis.com',
      '/drive/v3/files/$fileId',
      <String, String>{'alt': 'media'},
    );

    final http.Response response = await http.get(
      uri,
      headers: await _headers(),
    );

    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw Exception('Não foi possível baixar o backup '
          '(${response.statusCode}): ${response.body}');
    }
    return response.body;
  }

  Future<void> signOut() async {
    await _initialize();
    await _googleSignIn.signOut();
    _account = null;
    _accessToken = null;
  }
}
