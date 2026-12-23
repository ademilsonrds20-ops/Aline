import 'dart:convert';
import 'dart:ui';

import 'package:android_alarm_manager_plus/android_alarm_manager_plus.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'firebase_options.dart';

class AutoCompletionService {
  static int _alarmId(String appointmentId, Set<int> reserved) {
    var hash = 0;
    for (final unit in appointmentId.codeUnits) {
      hash = (hash * 31 + unit) & 0x7fffffff;
    }
    if (hash == 0) hash = 1;
    while (reserved.contains(hash)) {
      hash = hash == 0x7fffffff ? 1 : hash + 1;
    }
    reserved.add(hash);
    return hash;
  }

  static Future<void> sync(
    List<Map<String, dynamic>> appointments,
    List<Map<String, dynamic>> services,
  ) async {
    final prefs = await SharedPreferences.getInstance();
    final previousIds = (prefs.getStringList('auto_done_alarm_ids') ?? [])
        .map(int.tryParse)
        .whereType<int>()
        .toList();

    for (final id in previousIds) {
      await AndroidAlarmManager.cancel(id);
      await prefs.remove('auto_done_alarm_map_$id');
    }

    final serviceMinutes = <String, int>{
      for (final service in services)
        if (service['id'] != null)
          service['id'].toString(): (service['minutes'] as num?)?.toInt() ?? 60,
    };
    final reserved = <int>{};
    final activeIds = <String>[];

    for (final appointment in appointments) {
      final appointmentId = appointment['id']?.toString();
      if (appointmentId == null || appointmentId.isEmpty ||
          appointment['done'] == true) {
        continue;
      }

      final parts = (appointment['time'] ?? '').toString().split(':');
      if (parts.length != 2) continue;
      final hour = int.tryParse(parts[0]);
      final minute = int.tryParse(parts[1]);
      if (hour == null || minute == null ||
          hour < 0 || hour > 23 || minute < 0 || minute > 59) {
        continue;
      }

      DateTime date;
      try {
        date = DateTime.parse(appointment['date'].toString());
      } catch (_) {
        continue;
      }
      final start = DateTime(date.year, date.month, date.day, hour, minute);
      final duration = serviceMinutes[appointment['serviceId']?.toString()] ?? 60;
      final due = start.add(Duration(minutes: duration + 1));
      final scheduledAt = due.isAfter(DateTime.now())
          ? due
          : DateTime.now().add(const Duration(seconds: 2));

      final alarmId = _alarmId(appointmentId, reserved);
      await prefs.setString('auto_done_alarm_map_$alarmId', appointmentId);
      final scheduled = await AndroidAlarmManager.oneShotAt(
        scheduledAt,
        alarmId,
        autoCompletionAlarmCallback,
        exact: true,
        allowWhileIdle: true,
        wakeup: true,
        rescheduleOnReboot: true,
      );
      if (scheduled) activeIds.add(alarmId.toString());
    }

    await prefs.setStringList('auto_done_alarm_ids', activeIds);
  }

  static Future<void> flushPending() async {
    final prefs = await SharedPreferences.getInstance();
    final pending = prefs.getStringList('auto_done_pending_ids') ?? [];
    if (pending.isEmpty) return;

    final user = FirebaseAuth.instance.currentUser;
    if (user == null) return;

    final raw = prefs.getString('appointments') ?? '[]';
    final records = (jsonDecode(raw) as List)
        .map((item) => Map<String, dynamic>.from(item as Map))
        .toList();
    final byId = <String, Map<String, dynamic>>{
      for (final item in records)
        if (item['id'] != null) item['id'].toString(): item,
    };

    final remaining = <String>[];
    for (final id in pending) {
      final appointment = byId[id];
      if (appointment == null) continue;
      try {
        await FirebaseFirestore.instance
            .collection('users')
            .doc(user.uid)
            .collection('appointments')
            .doc(id)
            .set(appointment)
            .timeout(const Duration(seconds: 10));
      } catch (_) {
        remaining.add(id);
      }
    }
    await prefs.setStringList('auto_done_pending_ids', remaining);
  }
}

@pragma('vm:entry-point')
Future<void> autoCompletionAlarmCallback(int alarmId) async {
  try {
    WidgetsFlutterBinding.ensureInitialized();
    DartPluginRegistrant.ensureInitialized();
    await AndroidAlarmManager.initialize();

    await Firebase.initializeApp(
      options: DefaultFirebaseOptions.currentPlatform,
    );

    final prefs = await SharedPreferences.getInstance();
    final appointmentId = prefs.getString('auto_done_alarm_map_$alarmId');
    if (appointmentId == null || appointmentId.isEmpty) return;

    final rawAppointments = prefs.getString('appointments') ?? '[]';
    final appointments = (jsonDecode(rawAppointments) as List)
        .map((item) => Map<String, dynamic>.from(item as Map))
        .toList();
    final index = appointments.indexWhere(
      (item) => item['id']?.toString() == appointmentId,
    );
    if (index < 0 || appointments[index]['done'] == true) return;

    final appointment = appointments[index];
    final rawServices = prefs.getString('services') ?? '[]';
    final services = (jsonDecode(rawServices) as List)
        .map((item) => Map<String, dynamic>.from(item as Map))
        .toList();
    final matching = services.where(
      (item) => item['id']?.toString() == appointment['serviceId']?.toString(),
    );
    final duration = matching.isEmpty
        ? 60
        : (matching.first['minutes'] as num?)?.toInt() ?? 60;

    final parts = (appointment['time'] ?? '').toString().split(':');
    if (parts.length != 2) return;
    final hour = int.tryParse(parts[0]);
    final minute = int.tryParse(parts[1]);
    if (hour == null || minute == null) return;

    final date = DateTime.parse(appointment['date'].toString());
    final end = DateTime(date.year, date.month, date.day, hour, minute)
        .add(Duration(minutes: duration));
    final due = end.add(const Duration(minutes: 1));
    if (DateTime.now().isBefore(due)) {
      await AndroidAlarmManager.oneShotAt(
        due,
        alarmId,
        autoCompletionAlarmCallback,
        exact: true,
        allowWhileIdle: true,
        wakeup: true,
        rescheduleOnReboot: true,
      );
      return;
    }

    appointment['done'] = true;
    appointments[index] = appointment;
    await prefs.setString('appointments', jsonEncode(appointments));

    final pending = prefs.getStringList('auto_done_pending_ids') ?? [];
    if (!pending.contains(appointmentId)) {
      pending.add(appointmentId);
      await prefs.setStringList('auto_done_pending_ids', pending);
    }

    final user = await FirebaseAuth.instance.authStateChanges().first
        .timeout(const Duration(seconds: 8), onTimeout: () => null);
    if (user != null) {
      await FirebaseFirestore.instance
          .collection('users')
          .doc(user.uid)
          .collection('appointments')
          .doc(appointmentId)
          .set(appointment)
          .timeout(const Duration(seconds: 10));
      pending.remove(appointmentId);
      await prefs.setStringList('auto_done_pending_ids', pending);
    }

    await prefs.remove('auto_done_alarm_map_$alarmId');
    final active = prefs.getStringList('auto_done_alarm_ids') ?? [];
    active.remove(alarmId.toString());
    await prefs.setStringList('auto_done_alarm_ids', active);
  } catch (_) {
    // A próxima abertura do app refaz a sincronização e tenta concluir o registro.
  }
}
