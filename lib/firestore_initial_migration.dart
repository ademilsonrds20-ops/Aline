import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';

/// Migração inicial segura dos dados locais para a área privada do usuário.
///
/// Esta etapa NÃO faz sincronização contínua. Ela apenas prepara uma migração
/// idempotente: se a conexão cair no meio, a execução pode ser retomada sem
/// criar documentos duplicados. Nunca substitui uma nuvem que já tenha dados
/// sem um registro de migração iniciado por este próprio serviço.
class FirestoreInitialMigration {
  FirestoreInitialMigration._();

  static final FirestoreInitialMigration instance =
      FirestoreInitialMigration._();

  final FirebaseFirestore _firestore = FirebaseFirestore.instance;

  CollectionReference<Map<String, dynamic>> _collection(
    String uid,
    String name,
  ) {
    return _firestore.collection('users').doc(uid).collection(name);
  }

  DocumentReference<Map<String, dynamic>> _metadata(String uid) {
    return _firestore
        .collection('users')
        .doc(uid)
        .collection('meta')
        .doc('sync');
  }

  /// Envia os dados locais somente se a área remota estiver vazia.
  ///
  /// Se houver dados remotos sem uma migração em andamento, interrompe a
  /// operação para evitar sobrescrever ou misturar cadastros silenciosamente.
  Future<void> migrateIfCloudIsEmpty({
    required List<Map<String, dynamic>> clients,
    required List<Map<String, dynamic>> services,
    required List<Map<String, dynamic>> appointments,
    required String deviceId,
  }) async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) {
      throw StateError('Entre com sua conta Google antes de migrar os dados.');
    }

    final uid = user.uid;
    final metadataRef = _metadata(uid);

    // Consultas exclusivamente no servidor: não interpretar um cache vazio
    // (por exemplo, em modo offline) como se a nuvem estivesse vazia.
    final metadataSnapshot =
        await metadataRef.get(const GetOptions(source: Source.server));
    final metadata = metadataSnapshot.data();
    final status = metadata?['migrationStatus']?.toString();

    if (status == 'completed') return;

    final migratingAlready = status == 'in_progress';

    if (migratingAlready && metadata?['migrationDeviceId'] != deviceId) {
      throw StateError(
        'A migração inicial foi iniciada em outro celular. '
        'Use o celular principal para concluir essa etapa.',
      );
    }

    if (!migratingAlready) {
      final remoteSnapshots = await Future.wait([
        _collection(uid, 'clients')
            .get(const GetOptions(source: Source.server)),
        _collection(uid, 'services')
            .get(const GetOptions(source: Source.server)),
        _collection(uid, 'appointments')
            .get(const GetOptions(source: Source.server)),
      ]);

      final cloudHasData = remoteSnapshots.any((snapshot) => snapshot.docs.isNotEmpty);
      if (cloudHasData) {
        throw StateError(
          'Já existem dados na nuvem. A migração foi interrompida para '
          'proteger os cadastros existentes.',
        );
      }

      await metadataRef.set({
        'migrationStatus': 'in_progress',
        'startedAt': FieldValue.serverTimestamp(),
        'source': 'local_shared_preferences',
        'migrationDeviceId': deviceId,
      });
    }

    await _writeCollection(uid, 'clients', clients);
    await _writeCollection(uid, 'services', services);
    await _writeCollection(uid, 'appointments', appointments);

    await metadataRef.set({
      'migrationStatus': 'completed',
      'migratedAt': FieldValue.serverTimestamp(),
      'clientCount': clients.length,
      'serviceCount': services.length,
      'appointmentCount': appointments.length,
    }, SetOptions(merge: true));
  }

  Future<void> _writeCollection(
    String uid,
    String collectionName,
    List<Map<String, dynamic>> records,
  ) async {
    final collection = _collection(uid, collectionName);

    // Firestore permite até 500 operações por lote. Usamos 400 para manter
    // margem e repetir os mesmos IDs com segurança em caso de interrupção.
    for (var start = 0; start < records.length; start += 400) {
      final end = (start + 400 < records.length)
          ? start + 400
          : records.length;
      final batch = _firestore.batch();

      for (final record in records.sublist(start, end)) {
        final id = record['id']?.toString();
        if (id == null || id.isEmpty) {
          throw FormatException(
            'Registro sem identificador na coleção $collectionName.',
          );
        }
        batch.set(collection.doc(id), record);
      }

      await batch.commit();
    }
  }
}
