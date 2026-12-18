import 'dart:async';
import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';

typedef RemoteCollectionHandler = Future<void> Function(
  String collection,
  List<Map<String, dynamic>> records,
);
typedef SyncStatusHandler = void Function(bool hasError);

/// Sincronização contínua das três coleções que compõem os dados do app.
class FirestoreSyncService {
  FirestoreSyncService._();

  static final FirestoreSyncService instance = FirestoreSyncService._();

  final FirebaseFirestore _firestore = FirebaseFirestore.instance;
  final List<StreamSubscription<QuerySnapshot<Map<String, dynamic>>>> _subscriptions = [];
  String? _uid;
  bool get isActive => _uid != null;

  CollectionReference<Map<String, dynamic>> _collection(
    String uid,
    String name,
  ) =>
      _firestore.collection('users').doc(uid).collection(name);

  /// Inicia os ouvintes somente depois que a migração inicial foi concluída.
  Future<void> start({
    required RemoteCollectionHandler onRemoteCollection,
    required SyncStatusHandler onStatus,
  }) async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) {
      throw StateError('Conecte sua conta Google antes de sincronizar.');
    }
    if (_uid == user.uid && _subscriptions.isNotEmpty) return;
    await stop();
    _uid = user.uid;

    for (final name in ['clients', 'services', 'appointments']) {
      final subscription = _collection(user.uid, name)
          .snapshots(includeMetadataChanges: true)
          .listen((snapshot) async {
        // Não deixe um cache local vazio apagar os dados já existentes no aparelho.
        if (snapshot.metadata.isFromCache && snapshot.docs.isEmpty) return;
        final records = snapshot.docs
            .map((doc) => <String, dynamic>{...doc.data(), 'id': doc.id})
            .toList();
        try {
          await onRemoteCollection(name, records);
          onStatus(false);
        } catch (_) {
          onStatus(true);
          rethrow;
        }
      }, onError: (Object error, StackTrace stackTrace) {
        onStatus(true);
      });
      _subscriptions.add(subscription);
    }
  }

  /// Envia somente inclusões, alterações e exclusões feitas localmente.
  /// Os dados locais já devem ter sido gravados antes desta chamada.
  Future<void> syncChanges({
    required String collection,
    required List<Map<String, dynamic>> previous,
    required List<Map<String, dynamic>> current,
  }) async {
    final uid = _uid;
    if (uid == null) return;

    final oldById = <String, Map<String, dynamic>>{
      for (final item in previous)
        if (item['id'] != null) item['id'].toString(): item,
    };
    final newById = <String, Map<String, dynamic>>{
      for (final item in current)
        if (item['id'] != null) item['id'].toString(): item,
    };

    final changed = <MapEntry<String, Map<String, dynamic>>>[];
    for (final entry in newById.entries) {
      final old = oldById[entry.key];
      if (old == null || jsonEncode(old) != jsonEncode(entry.value)) {
        changed.add(entry);
      }
    }
    final deletedIds = oldById.keys.where((id) => !newById.containsKey(id)).toList();
    if (changed.isEmpty && deletedIds.isEmpty) return;

    final ref = _collection(uid, collection);
    // Divide em lotes para respeitar o limite do Firestore.
    final operations = <void Function(WriteBatch)>[];
    for (final entry in changed) {
      operations.add((batch) => batch.set(ref.doc(entry.key), entry.value));
    }
    for (final id in deletedIds) {
      operations.add((batch) => batch.delete(ref.doc(id)));
    }
    for (var start = 0; start < operations.length; start += 400) {
      final batch = _firestore.batch();
      final end = (start + 400 < operations.length)
          ? start + 400
          : operations.length;
      for (final operation in operations.sublist(start, end)) {
        operation(batch);
      }
      await batch.commit();
    }
  }

  Future<void> stop() async {
    for (final subscription in _subscriptions) {
      await subscription.cancel();
    }
    _subscriptions.clear();
    _uid = null;
  }
}
