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
    apiKey: 'AIzaSyDTwUl_NLWs3JRmBSpk-y-eDeWI9tqCoag',
    appId: '1:361465624105:android:26f2e2c26ef83a0b044e38',
    messagingSenderId: '361465624105',
    projectId: 'agenda-aline-8f108',
    storageBucket: 'agenda-aline-8f108.firebasestorage.app',
  );
}
