import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';

/// Configuração do aplicativo Android no projeto Firebase Agenda Aline.
class DefaultFirebaseOptions {
  static FirebaseOptions get currentPlatform {
    if (defaultTargetPlatform == TargetPlatform.android) {
      return android;
    }
    throw UnsupportedError(
      'O Agenda Aline está configurado para Android.',
    );
  }

  static const FirebaseOptions android = FirebaseOptions(
    apiKey: 'AIzaSyCCnDWmBInw2oU6Jw6jnzVWlWcfxdFDD0A',
    appId: '1:675360982201:android:eb78e2afcc7a11bc8ac768',
    messagingSenderId: '675360982201',
    projectId: 'agenda-aline-9dd67',
    storageBucket: 'agenda-aline-9dd67.firebasestorage.app',
  );
}
