import 'dart:convert';
import 'package:android_alarm_manager_plus/android_alarm_manager_plus.dart';
import 'auto_completion_service.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'firebase_options.dart';
import 'backup_crypto.dart';
import 'google_drive_backup.dart';
import 'firestore_initial_migration.dart';
import 'firestore_sync_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/data/latest.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
  await NotificationService.initialize();
  await AndroidAlarmManager.initialize();
  runApp(const AgendaApp());
}

class NotificationService {
  static final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();

  static Future<void> initialize() async {
    tz_data.initializeTimeZones();
    tz.setLocalLocation(tz.getLocation('America/Sao_Paulo'));
    const android = AndroidInitializationSettings('@mipmap/ic_launcher');
    const settings = InitializationSettings(android: android);
    await _plugin.initialize(settings);
  }

  static Future<void> requestPermission() async {
    final android = _plugin.resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin>();
    await android?.requestNotificationsPermission();
    // Os lembretes precisam tocar no horário previsto, mesmo em modo de economia.
    await android?.requestExactAlarmsPermission();
  }

  static int _notificationId(String id) {
    final parsed = int.tryParse(id);
    return (parsed ??
            id.codeUnits.fold<int>(0, (sum, value) => sum * 31 + value))
        .abs() %
        2147483647;
  }

  static String _signature(Appointment appointment) {
    return [
      appointment.date.year,
      appointment.date.month,
      appointment.date.day,
      appointment.time,
      appointment.clientId,
      appointment.serviceId,
    ].join('_');
  }

  static Future<void> sync(
    List<Appointment> appointments,
    List<Client> clients,
    List<Service> services,
  ) async {
    final prefs = await SharedPreferences.getInstance();
    final now = DateTime.now();
    final previousIds = (prefs.getStringList('lembretes_ids_ativos') ?? [])
        .map(int.tryParse)
        .whereType<int>()
        .toSet();
    final currentIds = <int>{};

    final details = NotificationDetails(
      android: AndroidNotificationDetails(
        'lembretes_agenda',
        'Lembretes da agenda',
        channelDescription: 'Avisos sobre os horários dos atendimentos',
        importance: Importance.high,
        priority: Priority.high,
      ),
    );

    for (final appointment in appointments) {
      if (appointment.done) continue;

      final parts = appointment.time.split(':');
      if (parts.length != 2) continue;
      final hour = int.tryParse(parts[0]);
      final minute = int.tryParse(parts[1]);
      if (hour == null || minute == null ||
          hour < 0 || hour > 23 || minute < 0 || minute > 59) {
        continue;
      }

      final start = DateTime(
        appointment.date.year,
        appointment.date.month,
        appointment.date.day,
        hour,
        minute,
      );
      if (!start.isAfter(now)) continue;

      final id = _notificationId(appointment.id);
      currentIds.add(id);

      final signature = _signature(appointment);
      final signatureKey = 'lembrete_assinatura_${appointment.id}';
      final previousSignature = prefs.getString(signatureKey);

      // Se os dados não mudaram, preserva o lembrete já agendado.
      if (previousSignature == signature) continue;

      // Se houve alteração, cancela somente o lembrete deste atendimento.
      await _plugin.cancel(id);

      final clientMatches =
          clients.where((c) => c.id == appointment.clientId);
      final serviceMatches =
          services.where((s) => s.id == appointment.serviceId);
      final clientName =
          clientMatches.isEmpty ? 'Cliente' : clientMatches.first.name;
      final serviceName =
          serviceMatches.isEmpty ? 'atendimento' : serviceMatches.first.name;

      final reminder = start.subtract(const Duration(minutes: 30));
      if (reminder.isAfter(now)) {
        await _plugin.zonedSchedule(
          id,
          'Atendimento em 30 minutos',
          '$clientName • $serviceName às ${appointment.time}',
          tz.TZDateTime.from(reminder, tz.local),
          details,
          uiLocalNotificationDateInterpretation:
              UILocalNotificationDateInterpretation.absoluteTime,
          androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
          payload: appointment.id,
        );
      } else {
        // Se o horário está a 30 minutos ou menos, avisa imediatamente
        // uma única vez para esta versão dos dados do atendimento.
        final immediateKey =
            'aviso_imediato_${appointment.id}_${signature}';
        if (prefs.getBool(immediateKey) != true) {
          await _plugin.show(
            id,
            'Atendimento em menos de 30 minutos',
            '$clientName • $serviceName às ${appointment.time}',
            details,
            payload: appointment.id,
          );
          await prefs.setBool(immediateKey, true);
        }
      }

      await prefs.setString(signatureKey, signature);
    }

    // Cancela somente lembretes de atendimentos removidos ou concluídos.
    for (final oldId in previousIds.difference(currentIds)) {
      await _plugin.cancel(oldId);
    }
    await prefs.setStringList(
      'lembretes_ids_ativos',
      currentIds.map((id) => id.toString()).toList(),
    );
  }

}

const gold = Color(0xFFC7A878);
const dark = Color(0xFF101114);
const panel = Color(0xFF1B1D22);
const muted = Color(0xFF9A9BA3);

class AgendaApp extends StatelessWidget {
  const AgendaApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Agenda Aline', debugShowCheckedModeBanner: false,
    locale: const Locale('pt', 'BR'),
    supportedLocales: const [Locale('pt', 'BR')],
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    theme: ThemeData(useMaterial3: true, brightness: Brightness.dark,
      scaffoldBackgroundColor: dark,
      colorScheme: const ColorScheme.dark(primary: gold, secondary: gold, surface: panel),
      appBarTheme: const AppBarTheme(backgroundColor: dark, elevation: 0),
      inputDecorationTheme: InputDecorationTheme(
        filled: true, fillColor: panel,
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide.none),
      )),
    home: const AgendaHome(),
  );
}

class Client {
  Client(this.id, this.name, this.phone, {this.cpf = '', this.email = '', this.emergencyName = '', this.emergencyPhone = ''});
  final String id, name, phone, cpf, email, emergencyName, emergencyPhone;
  Map<String,dynamic> json() => {'id':id,'name':name,'phone':phone,'cpf':cpf,'email':email,'emergencyName':emergencyName,'emergencyPhone':emergencyPhone};
  factory Client.from(Map<String,dynamic> j) => Client(
    j['id'], j['name'], j['phone'] ?? '',
    cpf: j['cpf'] ?? '', email: j['email'] ?? '',
    emergencyName: j['emergencyName'] ?? '',
    emergencyPhone: j['emergencyPhone'] ?? '',
  );
}
class Service {
  Service(this.id,this.name,this.price,this.minutes);
  final String id,name; final double price; final int minutes;
  Map<String,dynamic> json() => {'id':id,'name':name,'price':price,'minutes':minutes};
  factory Service.from(Map<String,dynamic> j) => Service(j['id'],j['name'],(j['price'] as num).toDouble(),(j['minutes'] as num).toInt());
}
class Appointment {
  Appointment(this.id,this.clientId,this.serviceId,this.date,this.time,this.price,{this.done=false,this.pacoteId='',this.pacoteSession=0,this.pacoteTotal=0});
  final String id,clientId,serviceId,time,pacoteId;
  final DateTime date;
  final double price;
  final int pacoteSession,pacoteTotal;
  bool done;
  Map<String,dynamic> json() => {'id':id,'clientId':clientId,'serviceId':serviceId,'date':date.toIso8601String(),'time':time,'price':price,'done':done,'pacoteId':pacoteId,'pacoteSession':pacoteSession,'pacoteTotal':pacoteTotal};
  factory Appointment.from(Map<String,dynamic> j) => Appointment(j['id'],j['clientId'],j['serviceId'],DateTime.parse(j['date']),j['time'],(j['price'] as num).toDouble(),done:j['done'] ?? false,pacoteId:j['pacoteId'] ?? '',pacoteSession:j['pacoteSession'] ?? 0,pacoteTotal:j['pacoteTotal'] ?? 0);
}

class CpfInputFormatter extends TextInputFormatter {
  @override
  TextEditingValue formatEditUpdate(TextEditingValue oldValue, TextEditingValue newValue) {
    final digits = newValue.text.replaceAll(RegExp(r'\D'), '');
    final limited = digits.length > 11 ? digits.substring(0, 11) : digits;
    final out = StringBuffer();
    for (var i = 0; i < limited.length; i++) {
      if (i == 3 || i == 6) out.write('.');
      if (i == 9) out.write('-');
      out.write(limited[i]);
    }
    final text = out.toString();
    return TextEditingValue(text: text, selection: TextSelection.collapsed(offset: text.length));
  }
}

class AgendaHome extends StatefulWidget {
  const AgendaHome({super.key});
  @override State<AgendaHome> createState() => _AgendaHomeState();
}
class _AgendaHomeState extends State<AgendaHome> {
  int page=0; bool loading=true; DateTime day=DateTime.now();
  bool _cloudSyncActive=false;
  bool _cloudSyncHasError=false;
  String _appVersion = 'Carregando...';
  final PageController _calendarController=PageController(initialPage:10000,viewportFraction:1/7);
  int _calendarPageIndex=10000;
  String clientSearch = '';
  List<Client> clients=[]; List<Service> services=[]; List<Appointment> appointments=[];
  @override void initState(){super.initState(); load(); _loadAppVersion();}
  Future<void> _loadAppVersion() async {
    try {
      final info = await PackageInfo.fromPlatform();
      if (mounted) setState(() => _appVersion = '${info.version}+${info.buildNumber}');
    } catch (_) {
      if (mounted) setState(() => _appVersion = 'Indisponível');
    }
  }
  @override void dispose(){_calendarController.dispose();super.dispose();}
  void _moveCalendar(int days){_calendarController.animateToPage(_calendarPageIndex+days,duration:const Duration(milliseconds:280),curve:Curves.easeInOutCubic);}
  void _goToToday(){
    final today=DateUtils.dateOnly(DateTime.now());
    final selected=DateUtils.dateOnly(day);
    final target=_calendarPageIndex+today.difference(selected).inDays;
    if(!_calendarController.hasClients){setState(()=>day=today);return;}
    _calendarController.animateToPage(target,duration:const Duration(milliseconds:280),curve:Curves.easeInOutCubic);
  }
  Future<void> load() async {
    final p=await SharedPreferences.getInstance();
    try {
      clients=(jsonDecode(p.getString('clients') ?? '[]') as List).map((e)=>Client.from(Map<String,dynamic>.from(e))).toList();
      services=(jsonDecode(p.getString('services') ?? '[]') as List).map((e)=>Service.from(Map<String,dynamic>.from(e))).toList();
      appointments=(jsonDecode(p.getString('appointments') ?? '[]') as List).map((e)=>Appointment.from(Map<String,dynamic>.from(e))).toList();
    } catch (_) { clients=[]; services=[]; appointments=[]; }
    if(mounted)setState(()=>loading=false);
    await NotificationService.requestPermission();
    await NotificationService.sync(appointments, clients, services);
    await AutoCompletionService.sync(
      appointments.map((item) => item.json()).toList(),
      services.map((item) => item.json()).toList(),
    );
    // Retoma a sincronização automaticamente nas próximas aberturas do app.
    if (FirebaseAuth.instance.currentUser != null) {
      await _activateCloudSync();
    }
  }
  List<Map<String, dynamic>> _readSyncBaseline(
    SharedPreferences prefs,
    String key,
  ) {
    try {
      final decoded = jsonDecode(prefs.getString(key) ?? '[]') as List;
      return decoded
          .map((item) => Map<String, dynamic>.from(item as Map))
          .toList();
    } catch (_) {
      return <Map<String, dynamic>>[];
    }
  }

  Future<void> save() async {
    final p = await SharedPreferences.getInstance();
    final currentClients = clients.map((e) => e.json()).toList();
    final currentServices = services.map((e) => e.json()).toList();
    final currentAppointments = appointments.map((e) => e.json()).toList();

    final oldClients = _readSyncBaseline(p, 'cloud_baseline_clients');
    final oldServices = _readSyncBaseline(p, 'cloud_baseline_services');
    final oldAppointments = _readSyncBaseline(p, 'cloud_baseline_appointments');

    await p.setString('clients', jsonEncode(currentClients));
    await p.setString('services', jsonEncode(currentServices));
    await p.setString('appointments', jsonEncode(currentAppointments));
    await AutoCompletionService.sync(currentAppointments, currentServices);

    if (FirestoreSyncService.instance.isActive) {
      try {
        await FirestoreSyncService.instance.syncChanges(
          collection: 'clients',
          previous: oldClients,
          current: currentClients,
        );
        await FirestoreSyncService.instance.syncChanges(
          collection: 'services',
          previous: oldServices,
          current: currentServices,
        );
        await FirestoreSyncService.instance.syncChanges(
          collection: 'appointments',
          previous: oldAppointments,
          current: currentAppointments,
        );
        await p.setString('cloud_baseline_clients', jsonEncode(currentClients));
        await p.setString('cloud_baseline_services', jsonEncode(currentServices));
        await p.setString('cloud_baseline_appointments', jsonEncode(currentAppointments));
        if (mounted) setState((){_cloudSyncActive=true;_cloudSyncHasError=false;});
      } catch (error) {
        // Mantém o último estado confirmado para tentar novamente no próximo save.
        if (mounted) setState(()=>_cloudSyncHasError=true);
        if (mounted) msg('Dados salvos neste celular. A sincronização será tentada novamente: $error');
      }
    }
  }

  Future<void> _applyRemoteCollection(
    String collection,
    List<Map<String, dynamic>> records,
  ) async {
    final p = await SharedPreferences.getInstance();
    final encoded = jsonEncode(records);
    switch (collection) {
      case 'clients':
        clients = records.map((item) => Client.from(item)).toList();
        await p.setString('clients', encoded);
        await p.setString('cloud_baseline_clients', encoded);
        break;
      case 'services':
        services = records.map((item) => Service.from(item)).toList();
        await p.setString('services', encoded);
        await p.setString('cloud_baseline_services', encoded);
        break;
      case 'appointments':
        appointments = records.map((item) => Appointment.from(item)).toList();
        await p.setString('appointments', encoded);
        await p.setString('cloud_baseline_appointments', encoded);
        await NotificationService.sync(appointments, clients, services);
        await AutoCompletionService.sync(
          appointments.map((item) => item.json()).toList(),
          services.map((item) => item.json()).toList(),
        );
        break;
    }
    if (mounted) setState(() {});
  }

  Future<String> _syncDeviceId() async {
    final p = await SharedPreferences.getInstance();
    var id = p.getString('agenda_sync_device_id');
    if (id == null || id.isEmpty) {
      id = DateTime.now().microsecondsSinceEpoch.toString();
      await p.setString('agenda_sync_device_id', id);
    }
    return id;
  }

  Future<void> _activateCloudSync() async {
    try {
      final deviceId = await _syncDeviceId();
      await FirestoreInitialMigration.instance.migrateIfCloudIsEmpty(
        clients: clients.map((item) => item.json()).toList(),
        services: services.map((item) => item.json()).toList(),
        appointments: appointments.map((item) => item.json()).toList(),
        deviceId: deviceId,
      );
      await AutoCompletionService.flushPending();
      final p = await SharedPreferences.getInstance();
      // Guarda uma referência local para detectar alterações e exclusões futuras.
      await p.setString('cloud_baseline_clients', jsonEncode(clients.map((e) => e.json()).toList()));
      await p.setString('cloud_baseline_services', jsonEncode(services.map((e) => e.json()).toList()));
      await p.setString('cloud_baseline_appointments', jsonEncode(appointments.map((e) => e.json()).toList()));
      await FirestoreSyncService.instance.start(
        onRemoteCollection: _applyRemoteCollection,
        onStatus: (hasError) {
          if (mounted) setState((){_cloudSyncActive=!hasError;_cloudSyncHasError=hasError;});
        },
      );
      if (mounted) setState((){_cloudSyncActive=true;_cloudSyncHasError=false;});
      if (mounted) msg('Sincronização com a nuvem ativada.');
    } catch (error) {
      if (mounted) setState(()=>_cloudSyncHasError=true);
      if (mounted) msg('Não foi possível ativar a sincronização: $error');
    }
  }
  String cash(double n)=>'R\$ '+n.toStringAsFixed(2).replaceAll('.',',');
  String dateText(DateTime d)=>d.day.toString().padLeft(2,'0')+'/'+d.month.toString().padLeft(2,'0')+'/'+d.year.toString();
  String client(String id){for(final c in clients){if(c.id==id)return c.name;}return 'Cliente';}
  String service(String id){for(final s in services){if(s.id==id)return s.name;}return 'Serviço';}
  List<Appointment> get daily {
    final a=appointments.where((e)=>e.date.year==day.year&&e.date.month==day.month&&e.date.day==day.day).toList();
    a.sort((x,y) {
      if (x.done != y.done) return x.done ? 1 : -1;
      return x.time.compareTo(y.time);
    });
    return a;
  }
  void msg(String s)=>ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text(s)));

  String digits(String value) => value.replaceAll(RegExp(r'\D'), '');
  String formatCpf(String value) {
    final d = digits(value);
    final limited = d.length > 11 ? d.substring(0, 11) : d;
    final out = StringBuffer();
    for (var i = 0; i < limited.length; i++) {
      if (i == 3 || i == 6) out.write('.');
      if (i == 9) out.write('-');
      out.write(limited[i]);
    }
    return out.toString();
  }
  bool hasDuplicateClient({required String cpf, required String email, required String phone, String? exceptId}) {
    final cpfValue = digits(cpf);
    final emailValue = email.trim().toLowerCase();
    final phoneValue = digits(phone);
    return clients.any((c) {
      if (c.id == exceptId) return false;
      return (cpfValue.isNotEmpty && digits(c.cpf) == cpfValue) ||
          (emailValue.isNotEmpty && c.email.trim().toLowerCase() == emailValue) ||
          (phoneValue.isNotEmpty && digits(c.phone) == phoneValue);
    });
  }

  Future<void> addClient() async {
    final n=TextEditingController(), p=TextEditingController();
    final cpf=TextEditingController(), email=TextEditingController();
    final emergencyName=TextEditingController(), emergencyPhone=TextEditingController();
    final ok=await showDialog<bool>(context:context,builder:(c)=>AlertDialog(
      title:const Text('Nova cliente'),
      content:SingleChildScrollView(child:Column(mainAxisSize:MainAxisSize.min,children:[
        TextField(controller:n,textCapitalization:TextCapitalization.words,decoration:const InputDecoration(labelText:'Nome completo')),
        const SizedBox(height:12),
        TextField(controller:p,keyboardType:TextInputType.phone,decoration:const InputDecoration(labelText:'Telefone / WhatsApp')),
        const SizedBox(height:12),
        TextField(controller:cpf,keyboardType:TextInputType.number,inputFormatters:[CpfInputFormatter()],decoration:const InputDecoration(labelText:'CPF')),
        const SizedBox(height:12),
        TextField(controller:email,keyboardType:TextInputType.emailAddress,decoration:const InputDecoration(labelText:'E-mail')),
        const SizedBox(height:12),
        TextField(controller:emergencyName,textCapitalization:TextCapitalization.words,decoration:const InputDecoration(labelText:'Contato de emergência')),
        const SizedBox(height:12),
        TextField(controller:emergencyPhone,keyboardType:TextInputType.phone,decoration:const InputDecoration(labelText:'Telefone do contato de emergência')),
      ])),
      actions:[TextButton(onPressed:()=>Navigator.pop(c,false),child:const Text('Cancelar')),FilledButton(onPressed:()=>Navigator.pop(c,true),child:const Text('Salvar'))],
    ));
    if(ok==true) {
      if(n.text.trim().isEmpty){msg('Informe o nome da cliente.');return;}
      if(hasDuplicateClient(cpf:cpf.text,email:email.text,phone:p.text)){
        msg('Já existe uma cliente cadastrada com esse CPF, e-mail ou telefone.');
        return;
      }
      setState(()=>clients.add(Client(DateTime.now().microsecondsSinceEpoch.toString(),n.text.trim(),p.text.trim(),cpf:cpf.text.trim(),email:email.text.trim(),emergencyName:emergencyName.text.trim(),emergencyPhone:emergencyPhone.text.trim())));
      await save();msg('Cliente cadastrada.');
    }
  }
  Future<void> editClient(Client current) async {
    final n=TextEditingController(text:current.name);
    final p=TextEditingController(text:current.phone);
    final cpf=TextEditingController(text:formatCpf(current.cpf));
    final email=TextEditingController(text:current.email);
    final emergencyName=TextEditingController(text:current.emergencyName);
    final emergencyPhone=TextEditingController(text:current.emergencyPhone);
    final ok=await showDialog<bool>(context:context,builder:(c)=>AlertDialog(
      title:const Text('Editar cliente'),
      content:SingleChildScrollView(child:Column(mainAxisSize:MainAxisSize.min,children:[
        TextField(controller:n,textCapitalization:TextCapitalization.words,decoration:const InputDecoration(labelText:'Nome completo')),
        const SizedBox(height:12),
        TextField(controller:p,keyboardType:TextInputType.phone,decoration:const InputDecoration(labelText:'Telefone / WhatsApp')),
        const SizedBox(height:12),
        TextField(controller:cpf,keyboardType:TextInputType.number,inputFormatters:[CpfInputFormatter()],decoration:const InputDecoration(labelText:'CPF')),
        const SizedBox(height:12),
        TextField(controller:email,keyboardType:TextInputType.emailAddress,decoration:const InputDecoration(labelText:'E-mail')),
        const SizedBox(height:12),
        TextField(controller:emergencyName,textCapitalization:TextCapitalization.words,decoration:const InputDecoration(labelText:'Contato de emergência')),
        const SizedBox(height:12),
        TextField(controller:emergencyPhone,keyboardType:TextInputType.phone,decoration:const InputDecoration(labelText:'Telefone do contato de emergência')),
      ])),
      actions:[TextButton(onPressed:()=>Navigator.pop(c,false),child:const Text('Cancelar')),FilledButton(onPressed:()=>Navigator.pop(c,true),child:const Text('Salvar alterações'))],
    ));
    if(ok==true) {
      if(n.text.trim().isEmpty){msg('Informe o nome da cliente.');return;}
      if(hasDuplicateClient(cpf:cpf.text,email:email.text,phone:p.text,exceptId:current.id)){
        msg('Já existe outra cliente cadastrada com esse CPF, e-mail ou telefone.');
        return;
      }
      setState((){final i=clients.indexWhere((e)=>e.id==current.id);if(i>=0)clients[i]=Client(current.id,n.text.trim(),p.text.trim(),cpf:cpf.text.trim(),email:email.text.trim(),emergencyName:emergencyName.text.trim(),emergencyPhone:emergencyPhone.text.trim());});
      await save();msg('Cliente atualizada.');
    }
  }
  Future<void> deleteClient(Client current) async {
    if(appointments.any((a)=>a.clientId==current.id)){
      msg('Esta cliente possui agendamentos no histórico. Edite o cadastro ou remova os agendamentos antes de excluir.');
      return;
    }
    final ok=await showDialog<bool>(context:context,builder:(c)=>AlertDialog(
      title:const Text('Excluir cliente?'),
      content:const Text('Esta ação não poderá ser desfeita.'),
      actions:[TextButton(onPressed:()=>Navigator.pop(c,false),child:const Text('Cancelar')),FilledButton(onPressed:()=>Navigator.pop(c,true),style:FilledButton.styleFrom(backgroundColor:Colors.red.shade700),child:const Text('Excluir'))],
    ));
    if(ok==true){setState(()=>clients.removeWhere((e)=>e.id==current.id));await save();msg('Cliente excluída.');}
  }
  Future<void> addService() async {
    final n=TextEditingController(), p=TextEditingController(), m=TextEditingController(text:'60');
    final ok=await showDialog<bool>(context:context,builder:(c)=>AlertDialog(title:const Text('Novo serviço'),content:Column(mainAxisSize:MainAxisSize.min,children:[
      TextField(controller:n,decoration:const InputDecoration(labelText:'Nome do serviço')),
      const SizedBox(height:12),TextField(controller:p,keyboardType:const TextInputType.numberWithOptions(decimal:true),decoration:const InputDecoration(labelText:'Preço em reais')),
      const SizedBox(height:12),TextField(controller:m,keyboardType:TextInputType.number,decoration:const InputDecoration(labelText:'Duração em minutos')),
    ]),actions:[TextButton(onPressed:()=>Navigator.pop(c,false),child:const Text('Cancelar')),FilledButton(onPressed:()=>Navigator.pop(c,true),child:const Text('Salvar'))]));
    final price=double.tryParse(p.text.replaceAll(',','.')); final mins=int.tryParse(m.text);
    if(ok==true&&n.text.trim().isNotEmpty&&price!=null&&mins!=null&&mins>0){setState(()=>services.add(Service(DateTime.now().microsecondsSinceEpoch.toString(),n.text.trim(),price,mins)));await save();}
  }
  Future<void> editService(Service current) async {
    final n=TextEditingController(text:current.name);
    final p=TextEditingController(text:current.price.toStringAsFixed(2).replaceAll('.',','));
    final m=TextEditingController(text:current.minutes.toString());
    final ok=await showDialog<bool>(context:context,builder:(c)=>AlertDialog(
      title:const Text('Editar serviço'),
      content:Column(mainAxisSize:MainAxisSize.min,children:[
        TextField(controller:n,decoration:const InputDecoration(labelText:'Nome do serviço')),
        const SizedBox(height:12),
        TextField(controller:p,keyboardType:const TextInputType.numberWithOptions(decimal:true),decoration:const InputDecoration(labelText:'Preço em reais')),
        const SizedBox(height:12),
        TextField(controller:m,keyboardType:TextInputType.number,decoration:const InputDecoration(labelText:'Duração em minutos')),
      ]),
      actions:[TextButton(onPressed:()=>Navigator.pop(c,false),child:const Text('Cancelar')),FilledButton(onPressed:()=>Navigator.pop(c,true),child:const Text('Salvar alterações'))],
    ));
    final price=double.tryParse(p.text.replaceAll(',','.'));
    final mins=int.tryParse(m.text);
    if(ok==true&&n.text.trim().isNotEmpty&&price!=null&&price>=0&&mins!=null&&mins>0){
      setState((){final i=services.indexWhere((e)=>e.id==current.id);if(i>=0)services[i]=Service(current.id,n.text.trim(),price,mins);});
      await save();msg('Serviço atualizado. O valor dos agendamentos antigos foi preservado.');
    } else if(ok==true){msg('Confira o nome, o preço e a duração informados.');}
  }
  Future<void> deleteService(Service current) async {
    if(appointments.any((a)=>a.serviceId==current.id)){
      msg('Este serviço possui agendamentos no histórico. Edite o cadastro ou remova os agendamentos antes de excluir.');
      return;
    }
    final ok=await showDialog<bool>(context:context,builder:(c)=>AlertDialog(
      title:const Text('Excluir serviço?'),
      content:const Text('Esta ação não poderá ser desfeita.'),
      actions:[TextButton(onPressed:()=>Navigator.pop(c,false),child:const Text('Cancelar')),FilledButton(onPressed:()=>Navigator.pop(c,true),style:FilledButton.styleFrom(backgroundColor:Colors.red.shade700),child:const Text('Excluir'))],
    ));
    if(ok==true){setState(()=>services.removeWhere((e)=>e.id==current.id));await save();msg('Serviço excluído.');}
  }
  String _calculatedEndTime(TimeOfDay start, Service service) {
    final totalMinutes = start.hour * 60 + start.minute + service.minutes;
    final endHour = (totalMinutes ~/ 60) % 24;
    final endMinute = totalMinutes % 60;
    return '${endHour.toString().padLeft(2, '0')}:${endMinute.toString().padLeft(2, '0')}';
  }

  String _appointmentEndTime(Appointment appointment) {
    final matching = services.where((item) => item.id == appointment.serviceId);
    final duration = matching.isEmpty ? 60 : matching.first.minutes;
    final parts = appointment.time.split(':');
    final start = TimeOfDay(
      hour: int.tryParse(parts.first) ?? 0,
      minute: parts.length > 1 ? (int.tryParse(parts[1]) ?? 0) : 0,
    );
    final totalMinutes = start.hour * 60 + start.minute + duration;
    final endHour = (totalMinutes ~/ 60) % 24;
    final endMinute = totalMinutes % 60;
    return '${endHour.toString().padLeft(2, '0')}:${endMinute.toString().padLeft(2, '0')}';
  }

  bool hasScheduleConflict(DateTime date, String time, Service service, {String? exceptId}) {
    final parts = time.split(':');
    final start = (int.tryParse(parts[0]) ?? 0) * 60 + (parts.length > 1 ? int.tryParse(parts[1]) ?? 0 : 0);
    final end = start + service.minutes;
    return appointments.any((a) {
      if (a.id == exceptId || a.date.year != date.year || a.date.month != date.month || a.date.day != date.day) return false;
      final otherParts = a.time.split(':');
      final otherStart = (int.tryParse(otherParts[0]) ?? 0) * 60 + (otherParts.length > 1 ? int.tryParse(otherParts[1]) ?? 0 : 0);
      final matching = services.where((item) => item.id == a.serviceId);
      final otherEnd = otherStart + (matching.isEmpty ? 60 : matching.first.minutes);
      return start < otherEnd && otherStart < end;
    });
  }

  Future<void> addAppointment() async {
    if(clients.isEmpty||services.isEmpty){msg('Cadastre uma cliente e um serviço antes de agendar.');return;}
    Client selectedClient=clients.first; Service selectedService=services.first;
    DateTime selectedDate=day; TimeOfDay selectedTime=TimeOfDay.now();
    bool pacoteMode=false;
    int pacoteSessions=10;
    final sessionsController=TextEditingController(text:'10');
    final pacotePriceController=TextEditingController();
    final weekdays=<int>{};
    final weekdayTimes=<int,TimeOfDay>{};
    const weekdayLabels=['Segunda','Terça','Quarta','Quinta','Sexta','Sábado','Domingo'];
    final ok=await showDialog<bool>(context:context,builder:(c)=>StatefulBuilder(builder:(c,refresh)=>AlertDialog(
      title:const Text('Novo agendamento'),
      content:SingleChildScrollView(child:Column(mainAxisSize:MainAxisSize.min,children:[
        DropdownButtonFormField<Client>(value:selectedClient,isExpanded:true,decoration:const InputDecoration(labelText:'Cliente'),items:clients.map((e)=>DropdownMenuItem(value:e,child:Text(e.name))).toList(),onChanged:(v){if(v!=null)refresh(()=>selectedClient=v);}),
        const SizedBox(height:12),
        DropdownButtonFormField<Service>(value:selectedService,isExpanded:true,decoration:const InputDecoration(labelText:'Serviço'),items:services.map((e)=>DropdownMenuItem(value:e,child:Text(e.name+' • '+cash(e.price)))).toList(),onChanged:(v){if(v!=null)refresh(()=>selectedService=v);}),
        ListTile(contentPadding:EdgeInsets.zero,title:const Text('Data'),subtitle:Text(dateText(selectedDate)+' • período do pacote'),trailing:const Icon(Icons.calendar_month,color:gold),onTap:()async{final d=await showDatePicker(context:c,initialDate:selectedDate,firstDate:DateTime(2020),lastDate:DateTime(2100));if(d!=null)refresh(()=>selectedDate=d);}),
        if(!pacoteMode) ListTile(contentPadding:EdgeInsets.zero,title:const Text('Horário de início'),subtitle:Text('${selectedTime.format(c)} • Encerramento: ${_calculatedEndTime(selectedTime, selectedService)}'),trailing:const Icon(Icons.schedule,color:gold),onTap:()async{final t=await showTimePicker(context:c,initialTime:selectedTime);if(t!=null)refresh(()=>selectedTime=t);}),
        const Divider(height:24),
        SwitchListTile(contentPadding:EdgeInsets.zero,title:const Text('Pacote de sessões'),subtitle:const Text('Agendar várias sessões no mesmo mês'),value:pacoteMode,onChanged:(v)=>refresh(()=>pacoteMode=v)),
        if(pacoteMode)...[
          TextField(controller:sessionsController,keyboardType:TextInputType.number,decoration:const InputDecoration(labelText:'Quantidade de sessões',hintText:'Ex.: 10'),onChanged:(v)=>pacoteSessions=int.tryParse(v)??0),
          const SizedBox(height:12),
          const Align(alignment:Alignment.centerLeft,child:Text('Dias da semana (obrigatório)',style:TextStyle(color:muted,fontSize:13))),
          const SizedBox(height:8),
          Wrap(spacing:6,runSpacing:4,children:List.generate(7,(i){
            final weekday=i+1;
            return FilterChip(
              label:Text(weekdayLabels[i]),
              selected:weekdays.contains(weekday),
              onSelected:(selected)=>refresh((){
                if(selected){
                  weekdays.add(weekday);
                  weekdayTimes.putIfAbsent(weekday,()=>selectedTime);
                }else{
                  weekdays.remove(weekday);
                  weekdayTimes.remove(weekday);
                }
              }),
            );
          })),
          if(weekdays.isNotEmpty)...[
            const SizedBox(height:8),
            const Align(alignment:Alignment.centerLeft,child:Text('Horário de cada dia',style:TextStyle(color:muted,fontSize:13))),
            ...(weekdays.toList()..sort()).map((weekday)=>ListTile(
              contentPadding:EdgeInsets.zero,
              dense:true,
              title:Text(weekdayLabels[weekday-1]),
              subtitle:Text((weekdayTimes[weekday]??selectedTime).format(c)),
              trailing:const Icon(Icons.schedule,color:gold),
              onTap:()async{
                final chosen=await showTimePicker(context:c,initialTime:weekdayTimes[weekday]??selectedTime);
                if(chosen!=null)refresh(()=>weekdayTimes[weekday]=chosen);
              },
            )),
          ],
          const SizedBox(height:12),
          TextField(controller:pacotePriceController,keyboardType:const TextInputType.numberWithOptions(decimal:true),decoration:InputDecoration(labelText:'Valor total do pacote (R\$)',hintText:'Padrão: '+cash(selectedService.price*(int.tryParse(sessionsController.text)??10)))),
          const SizedBox(height:6),
          const Text('O app distribuirá as sessões nos dias escolhidos, a partir da data selecionada, inclusive nos meses seguintes até completar a quantidade, e impedirá horários conflitantes.',style:TextStyle(color:muted,fontSize:12)),
        ],
      ])),
      actions:[TextButton(onPressed:()=>Navigator.pop(c,false),child:const Text('Cancelar')),FilledButton(onPressed:()=>Navigator.pop(c,true),child:Text(pacoteMode?'Gerar sessões':'Agendar'))],
    )));
    if(ok==true){
      final d=DateTime(selectedDate.year,selectedDate.month,selectedDate.day);
      final time=selectedTime.hour.toString().padLeft(2,'0')+':'+selectedTime.minute.toString().padLeft(2,'0');
      if(!pacoteMode){
        if(hasScheduleConflict(d,time,selectedService)){msg('Esse horário já está ocupado. Escolha outro horário.');return;}
        setState((){day=d;appointments.add(Appointment(DateTime.now().microsecondsSinceEpoch.toString(),selectedClient.id,selectedService.id,d,time,selectedService.price));});
      } else {
        pacoteSessions=int.tryParse(sessionsController.text)??0;
        if(pacoteSessions<1||pacoteSessions>60){msg('Informe de 1 a 60 sessões para o pacote.');return;}
        if(weekdays.isEmpty){msg('Selecione pelo menos um dia da semana.');return;}
        final totalText=pacotePriceController.text.trim().replaceAll(',','.');
        final totalPrice=totalText.isEmpty?selectedService.price*pacoteSessions:double.tryParse(totalText);
        if(totalPrice==null||totalPrice<0){msg('Informe um valor total válido para o pacote.');return;}
        // Gera as sessões nos dias escolhidos, atravessando os meses
        // necessários até completar a quantidade contratada.
        final selectedSessions=<MapEntry<DateTime,String>>[];
        for(var current=d;selectedSessions.length<pacoteSessions;current=current.add(const Duration(days:1))){
          if(weekdays.contains(current.weekday)){
            final selectedWeekdayTime=weekdayTimes[current.weekday]??selectedTime;
            final sessionTime=selectedWeekdayTime.hour.toString().padLeft(2,'0')+':'+selectedWeekdayTime.minute.toString().padLeft(2,'0');
            selectedSessions.add(MapEntry(current,sessionTime));
          }
        }
        for(final session in selectedSessions){
          if(hasScheduleConflict(session.key,session.value,selectedService)){
            msg('Conflito na data ${dateText(session.key)} às ${session.value}. Nenhuma sessão foi criada. Ajuste o horário desse dia ou escolha outra data.');
            return;
          }
        }
        final pacoteId=DateTime.now().microsecondsSinceEpoch.toString();
        final perSession=totalPrice/pacoteSessions;
        setState((){
          // Abre a agenda na primeira data efetivamente gerada.
          day=selectedSessions.first.key;
          for(var i=0;i<selectedSessions.length;i++){
            final session=selectedSessions[i];
            appointments.add(Appointment('${pacoteId}_$i',selectedClient.id,selectedService.id,session.key,session.value,perSession,pacoteId:pacoteId,pacoteSession:i+1,pacoteTotal:pacoteSessions));
          }
        });
      }
      await save();await NotificationService.sync(appointments, clients, services);
      msg(pacoteMode?'Pacote criado com ${pacoteSessions} sessões.':'Agendamento realizado.');
    }
  }
  Future<void> editAppointment(Appointment current) async {
    if(clients.isEmpty||services.isEmpty){msg('Cadastre uma cliente e um serviço para editar este agendamento.');return;}
    Client selectedClient=clients.firstWhere((e)=>e.id==current.clientId,orElse:()=>clients.first);
    Service selectedService=services.firstWhere((e)=>e.id==current.serviceId,orElse:()=>services.first);
    DateTime selectedDate=current.date;
    final parts=current.time.split(':');
    TimeOfDay selectedTime=TimeOfDay(hour:int.tryParse(parts.first)??9,minute:parts.length>1?(int.tryParse(parts[1])??0):0);
    final ok=await showDialog<bool>(context:context,builder:(c)=>StatefulBuilder(builder:(c,refresh)=>AlertDialog(
      title:const Text('Editar agendamento'),
      content:SingleChildScrollView(child:Column(mainAxisSize:MainAxisSize.min,children:[
        DropdownButtonFormField<Client>(value:selectedClient,isExpanded:true,decoration:const InputDecoration(labelText:'Cliente'),items:clients.map((e)=>DropdownMenuItem(value:e,child:Text(e.name))).toList(),onChanged:(v){if(v!=null)refresh(()=>selectedClient=v);}),
        const SizedBox(height:12),
        DropdownButtonFormField<Service>(value:selectedService,isExpanded:true,decoration:const InputDecoration(labelText:'Serviço'),items:services.map((e)=>DropdownMenuItem(value:e,child:Text(e.name+' • '+cash(e.price)))).toList(),onChanged:(v){if(v!=null)refresh(()=>selectedService=v);}),
        ListTile(contentPadding:EdgeInsets.zero,title:const Text('Data'),subtitle:Text(dateText(selectedDate)),trailing:const Icon(Icons.calendar_month,color:gold),onTap:()async{final d=await showDatePicker(context:c,initialDate:selectedDate,firstDate:DateTime(2020),lastDate:DateTime(2100));if(d!=null)refresh(()=>selectedDate=d);}),
        ListTile(contentPadding:EdgeInsets.zero,title:const Text('Horário de início'),subtitle:Text('${selectedTime.format(c)} • Encerramento: ${_calculatedEndTime(selectedTime, selectedService)}'),trailing:const Icon(Icons.schedule,color:gold),onTap:()async{final t=await showTimePicker(context:c,initialTime:selectedTime);if(t!=null)refresh(()=>selectedTime=t);}),
      ])),
      actions:[TextButton(onPressed:()=>Navigator.pop(c,false),child:const Text('Cancelar')),FilledButton(onPressed:()=>Navigator.pop(c,true),child:const Text('Salvar alterações'))],
    )));
    if(ok==true){
      final date=DateTime(selectedDate.year,selectedDate.month,selectedDate.day);
      final time=selectedTime.hour.toString().padLeft(2,'0')+':'+selectedTime.minute.toString().padLeft(2,'0');
      if(hasScheduleConflict(date,time,selectedService,exceptId:current.id)){msg('Esse horário já está ocupado. Escolha outro horário.');return;}
      setState((){
        final i=appointments.indexWhere((e)=>e.id==current.id);
        if(i>=0)appointments[i]=Appointment(current.id,selectedClient.id,selectedService.id,date,time,selectedService.price,done:current.done,pacoteId:current.pacoteId,pacoteSession:current.pacoteSession,pacoteTotal:current.pacoteTotal);
        day=date;
      });
      await save();await NotificationService.sync(appointments, clients, services);msg('Agendamento atualizado.');
    }
  }
  Future<void> cancelPacote(Appointment appointment) async {
    if (appointment.pacoteId.isEmpty) return;

    final pacoteAppointments = appointments
        .where((item) => item.pacoteId == appointment.pacoteId)
        .toList();
    final remaining = pacoteAppointments.where((item) => !item.done).length;
    final completed = pacoteAppointments.where((item) => item.done).length;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Cancelar contrato do pacote?'),
        content: Text(
          'Serão removidas as $remaining sessões ainda não concluídas deste pacote. '
          '${completed > 0 ? 'As $completed sessões já concluídas serão mantidas no histórico e no financeiro.' : 'Nenhuma sessão concluída será removida.'} '
          'Essa ação não poderá ser desfeita.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Manter pacote'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            style: FilledButton.styleFrom(
              backgroundColor: Colors.red.shade700,
            ),
            child: const Text('Cancelar contrato'),
          ),
        ],
      ),
    );

    if (confirmed != true) return;

    setState(() {
      appointments.removeWhere(
        (item) => item.pacoteId == appointment.pacoteId && !item.done,
      );
    });
    await save();
    await NotificationService.sync(appointments, clients, services);
    msg('Contrato do pacote cancelado. As sessões concluídas foram preservadas.');
  }

  Future<void> toggle(Appointment a) async {setState(()=>a.done=!a.done);await save();await NotificationService.sync(appointments, clients, services);}
  Future<void> delete(Appointment a) async {setState(()=>appointments.removeWhere((e)=>e.id==a.id));await save();await NotificationService.sync(appointments, clients, services);}

  Future<String?> _askBackupPassword({required bool confirm}) async {
    final passwordController = TextEditingController();
    final confirmController = TextEditingController();
    final result = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(confirm ? 'Proteger backup' : 'Restaurar backup'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: passwordController, obscureText: true, autofocus: true,
            decoration: const InputDecoration(labelText: 'Senha do backup', helperText: 'Use pelo menos 8 caracteres.')),
          if (confirm) TextField(controller: confirmController, obscureText: true,
            decoration: const InputDecoration(labelText: 'Confirme a senha')),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Cancelar')),
          FilledButton(onPressed: () {
            final password = passwordController.text;
            if (password.length < 8) {
              ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('A senha precisa ter pelo menos 8 caracteres.')));
              return;
            }
            if (confirm && password != confirmController.text) {
              ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('As senhas não conferem.')));
              return;
            }
            Navigator.pop(dialogContext, password);
          }, child: const Text('Continuar')),
        ],
      ),
    );
    passwordController.dispose();
    confirmController.dispose();
    return result;
  }

  Future<void> _connectDrive() async {
    try {
      final email = await GoogleDriveBackup.instance.signIn();
      if (mounted) msg('Google conectado: $email. Preparando sincronização...');
      await _activateCloudSync();
    } catch (error) {
      if (mounted) msg('Não foi possível conectar ao Google: $error');
    }
  }

  Future<void> _createDriveBackup() async {
    try {
      if (!GoogleDriveBackup.instance.isSignedIn) await GoogleDriveBackup.instance.signIn();
      final password = await _askBackupPassword(confirm: true);
      if (password == null) return;
      final snapshot = <String, dynamic>{
        'clients': clients.map((item) => item.json()).toList(),
        'services': services.map((item) => item.json()).toList(),
        'appointments': appointments.map((item) => item.json()).toList(),
      };
      final encrypted = await BackupCrypto.encrypt(data: snapshot, password: password);
      await GoogleDriveBackup.instance.uploadBackup(jsonEncode(encrypted));
      if (mounted) msg('Backup protegido salvo no Google Drive.');
    } catch (error) {
      if (mounted) msg('Falha ao criar backup: $error');
    }
  }

  Future<void> _restoreDriveBackup() async {
    try {
      if (!GoogleDriveBackup.instance.isSignedIn) await GoogleDriveBackup.instance.signIn();
      final backups = await GoogleDriveBackup.instance.listBackups();
      if (!mounted) return;
      if (backups.isEmpty) { msg('Não há backups nesta conta Google.'); return; }
      final selected = await showDialog<Map<String, dynamic>>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Escolher backup'),
          content: SizedBox(width: double.maxFinite, child: ListView(shrinkWrap: true,
            children: backups.map((item) {
              final rawDate = item['createdTime']?.toString();
              final parsedDate = rawDate == null ? null : DateTime.tryParse(rawDate)?.toLocal();
              final label = parsedDate == null ? (item['name']?.toString() ?? 'Backup')
                : '${parsedDate.day.toString().padLeft(2, '0')}/${parsedDate.month.toString().padLeft(2, '0')}/${parsedDate.year} às ${parsedDate.hour.toString().padLeft(2, '0')}:${parsedDate.minute.toString().padLeft(2, '0')}';
              return ListTile(
                leading: const Icon(Icons.cloud_download_outlined),
                title: Text(label),
                subtitle: Text(item['name']?.toString() ?? ''),
                onTap: () => Navigator.pop(dialogContext, item),
              );
            }).toList(),
          )),
          actions: [TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Cancelar'))],
        ),
      );
      if (selected == null) return;
      final password = await _askBackupPassword(confirm: false);
      if (password == null) return;
      final fileId = selected['id']?.toString();
      if (fileId == null || fileId.isEmpty) throw Exception('Identificação do backup inválida.');
      final encryptedJson = await GoogleDriveBackup.instance.downloadBackup(fileId);
      final encrypted = jsonDecode(encryptedJson);
      if (encrypted is! Map) throw const FormatException('Arquivo de backup inválido.');
      final data = await BackupCrypto.decrypt(backup: Map<String, dynamic>.from(encrypted), password: password);
      final rawClients = data['clients'];
      final rawServices = data['services'];
      final rawAppointments = data['appointments'];
      if (rawClients is! List || rawServices is! List || rawAppointments is! List) {
        throw const FormatException('O backup não contém todos os dados necessários.');
      }
      final restoredClients = rawClients.map((item) => Client.from(Map<String, dynamic>.from(item as Map))).toList();
      final restoredServices = rawServices.map((item) => Service.from(Map<String, dynamic>.from(item as Map))).toList();
      final restoredAppointments = rawAppointments.map((item) => Appointment.from(Map<String, dynamic>.from(item as Map))).toList();
      if (!mounted) return;
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Substituir dados deste celular?'),
          content: Text('O backup contém ${restoredClients.length} clientes, ${restoredServices.length} serviços e ${restoredAppointments.length} agendamentos. Os dados atuais deste celular serão substituídos. Esta ação não pode ser desfeita.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Cancelar')),
            FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Restaurar backup')),
          ],
        ),
      );
      if (confirmed != true) return;
      setState(() {
        clients = restoredClients;
        services = restoredServices;
        appointments = restoredAppointments;
      });
      await save();
      await NotificationService.sync(appointments, clients, services);
      if (mounted) msg('Backup restaurado com sucesso.');
    } catch (error) {
      if (mounted) msg('Falha ao restaurar backup: $error');
    }
  }

  Future<void> _showBackupOptions() async {
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Backup na nuvem'),
        content: Text(GoogleDriveBackup.instance.accountEmail == null
          ? 'Conecte sua conta Google para guardar uma cópia protegida dos dados.'
          : 'Conta conectada: ${GoogleDriveBackup.instance.accountEmail}'),
        actions: [
          TextButton(onPressed: () { Navigator.pop(dialogContext); _connectDrive(); }, child: const Text('Conectar Google')),
          TextButton(onPressed: () { Navigator.pop(dialogContext); _restoreDriveBackup(); }, child: const Text('Restaurar')),
          FilledButton(onPressed: () { Navigator.pop(dialogContext); _createDriveBackup(); }, child: const Text('Fazer backup')),
        ],
      ),
    );
  }

  @override Widget build(BuildContext context){
    const titles=['Agenda','Clientes','Serviços','Histórico','Financeiro','Pacotes vendidos'];
    return Scaffold(
      drawer: Drawer(
        backgroundColor: dark,
        child: SafeArea(
          child: Column(
            children: [
              Container(
                width: double.infinity,
                padding: const EdgeInsets.fromLTRB(22, 28, 22, 24),
                decoration: const BoxDecoration(
                  color: panel,
                  border: Border(bottom: BorderSide(color: Color(0x33C7A878))),
                ),
                child: const Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.spa_outlined, color: gold, size: 32),
                    SizedBox(height: 12),
                    Text('Aline Massoterapeuta',
                      style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                    SizedBox(height: 4),
                    Text('Menu', style: TextStyle(color: muted, fontSize: 12)),
                  ],
                ),
              ),
              ListTile(
                leading: const Icon(Icons.payments_outlined, color: gold),
                title: const Text('Financeiro'),
                selected: page == 4,
                selectedTileColor: gold.withOpacity(.12),
                onTap: () {
                  Navigator.pop(context);
                  setState(() => page = 4);
                },
              ),
              const Spacer(),
              const Divider(color: Color(0x33FFFFFF), height: 1),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 14, 20, 18),
                child: Row(
                  children: [
                    const Icon(Icons.info_outline, color: muted, size: 17),
                    const SizedBox(width: 9),
                    Expanded(
                      child: Text('Versão $_appVersion',
                        style: const TextStyle(color: muted, fontSize: 12)),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
      appBar:AppBar(title:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[const Text('Aline Massoterapeuta',style:TextStyle(fontWeight:FontWeight.bold,fontSize:18)),Text(titles[page],style:const TextStyle(fontSize:12,color:muted))]),
        actions:[
          IconButton(
            onPressed:_showBackupOptions,
            tooltip:_cloudSyncHasError?'Erro na sincronização':_cloudSyncActive?'Sincronização ativa':'Nuvem desconectada',
            icon:Icon(Icons.cloud_sync_outlined,color:_cloudSyncHasError?Colors.redAccent:_cloudSyncActive?Colors.greenAccent:muted),
          ),
          if(page==0)IconButton(onPressed:()async{final d=await showDatePicker(context:context,initialDate:day,firstDate:DateTime(2020),lastDate:DateTime(2100));if(d!=null)setState(()=>day=d);},icon:const Icon(Icons.calendar_month))
        ]),
      body:loading?const Center(child:CircularProgressIndicator(color:gold)):IndexedStack(index:page,children:[agenda(),clientsPage(),servicesPage(),historyPage(),financePage(),packagesPage()]),
      floatingActionButton:page<3?FloatingActionButton(backgroundColor:gold,foregroundColor:dark,onPressed:page==0?addAppointment:page==1?addClient:addService,child:const Icon(Icons.add)):null,
      bottomNavigationBar:page == 4 ? null : NavigationBar(
        backgroundColor:panel,
        selectedIndex:page == 5 ? 4 : page,
        indicatorColor:gold.withOpacity(.18),
        onDestinationSelected:(i)=>setState(()=>page=i == 4 ? 5 : i),
        destinations:const[
          NavigationDestination(icon:Icon(Icons.calendar_today_outlined),label:'Agenda'),
          NavigationDestination(icon:Icon(Icons.people_outline),label:'Clientes'),
          NavigationDestination(icon:Icon(Icons.spa_outlined),label:'Serviços'),
          NavigationDestination(icon:Icon(Icons.history),label:'Histórico'),
          NavigationDestination(icon:Icon(Icons.card_membership_outlined),label:'Pacotes'),
        ],
      ),
    );
  }

  Widget agenda(){
    final list=daily;
    return ListView(padding:const EdgeInsets.fromLTRB(20,10,20,100),children:[
      Container(padding:const EdgeInsets.all(21),decoration:BoxDecoration(gradient:const LinearGradient(colors:[Color(0xFF302A22),Color(0xFF1C1D21)]),borderRadius:BorderRadius.circular(22),border:Border.all(color:gold.withOpacity(.25))),
        child:const Column(crossAxisAlignment:CrossAxisAlignment.start,children:[Text('SEU ESPAÇO DE CUIDADO',style:TextStyle(color:gold,fontSize:10,letterSpacing:1.8)),SizedBox(height:9),Text('Organize seu dia\ncom tranquilidade.',style:TextStyle(fontSize:23,fontWeight:FontWeight.w600,height:1.2))])),
      const SizedBox(height:20),
      Row(mainAxisAlignment:MainAxisAlignment.spaceBetween,children:[
        const Text('Agenda do dia',style:TextStyle(fontSize:18,fontWeight:FontWeight.bold)),
        TextButton(onPressed:_goToToday,child:const Text('Hoje'))
      ]),
      Row(children:[
        IconButton(onPressed:()=>_moveCalendar(-1),icon:const Icon(Icons.chevron_left)),
        Expanded(child:Center(child:Text(dateText(day),style:const TextStyle(fontWeight:FontWeight.w600)))),
        IconButton(onPressed:()=>_moveCalendar(1),icon:const Icon(Icons.chevron_right))
      ]),
      SizedBox(
        height:68,
        child:ClipRect(
          child:LayoutBuilder(builder:(context,constraints){
            final tileWidth=constraints.maxWidth/7;
            return Stack(
              alignment:Alignment.center,
              children:[
                PageView.builder(
                  controller:_calendarController,
                  itemCount:20000,
                  onPageChanged:(index){
                    final difference=index-_calendarPageIndex;
                    if(difference!=0)setState((){
                      day=day.add(Duration(days:difference));
                      _calendarPageIndex=index;
                    });
                  },
                  itemBuilder:(context,index){
                    final d=day.add(Duration(days:index-_calendarPageIndex));
                    final count=appointments.where((a)=>a.date.year==d.year&&a.date.month==d.month&&a.date.day==d.day).length;
                    return Padding(
                      padding:const EdgeInsets.symmetric(horizontal:2),
                      child:InkWell(
                        borderRadius:BorderRadius.circular(12),
                        onTap:(){
                          final delta=index-_calendarPageIndex;
                          if(delta!=0)_moveCalendar(delta);
                        },
                        child:Container(
                          padding:const EdgeInsets.symmetric(vertical:10),
                          decoration:BoxDecoration(
                            color:panel,
                            borderRadius:BorderRadius.circular(12),
                          ),
                          child:Column(children:[
                            Text(const ['SEG','TER','QUA','QUI','SEX','SÁB','DOM'][d.weekday-1],style:const TextStyle(fontSize:9,color:muted,fontWeight:FontWeight.w600)),
                            const SizedBox(height:5),
                            Text(d.day.toString(),style:const TextStyle(fontWeight:FontWeight.bold,color:Colors.white)),
                            const SizedBox(height:4),
                            Container(width:5,height:5,decoration:BoxDecoration(color:count>0?gold:Colors.transparent,shape:BoxShape.circle)),
                          ])
                        )
                      )
                    );
                  }
                ),
                IgnorePointer(
                  child:SizedBox(
                    width:tileWidth-4,
                    height:68,
                    child:Container(
                      decoration:BoxDecoration(
                        color:gold.withOpacity(.18),
                        borderRadius:BorderRadius.circular(12),
                        border:Border.all(color:gold,width:1.4),
                      ),
                    ),
                  ),
                ),
              ],
            );
          })
        )
      ),
      const SizedBox(height:12),
      Text(list.length.toString()+(list.length==1?' atendimento':' atendimentos'),style:const TextStyle(color:muted)),
      const SizedBox(height:12),
      if(list.isEmpty) empty(Icons.event_available,'Dia livre por aqui','Toque no botão + para adicionar um agendamento.')
      else ...list.map((a)=>Container(margin:const EdgeInsets.only(bottom:11),padding:const EdgeInsets.all(15),decoration:BoxDecoration(color:panel,borderRadius:BorderRadius.circular(17),border:Border.all(color:const Color(0xFF303239))),child:Row(children:[
        Container(width:4,height:60,decoration:BoxDecoration(color:a.done?Colors.greenAccent:gold,borderRadius:BorderRadius.circular(5))),
        const SizedBox(width:13),Column(crossAxisAlignment:CrossAxisAlignment.start,children:[Text(a.time,style:const TextStyle(color:gold,fontWeight:FontWeight.bold)),const SizedBox(height:3),Text('Até ${_appointmentEndTime(a)}',style:const TextStyle(color:muted,fontSize:11)),const SizedBox(height:5),Text(cash(a.price),style:const TextStyle(color:muted,fontSize:12))]),
        const SizedBox(width:15),Expanded(child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[Text(client(a.clientId),style:const TextStyle(fontWeight:FontWeight.bold)),const SizedBox(height:4),Text(service(a.serviceId),style:const TextStyle(color:muted,fontSize:12)),if(a.pacoteTotal>0)Container(
          margin:const EdgeInsets.only(top:6),
          padding:const EdgeInsets.symmetric(horizontal:8,vertical:5),
          decoration:BoxDecoration(color:gold.withOpacity(.16),borderRadius:BorderRadius.circular(8),border:Border.all(color:gold.withOpacity(.55))),
          child:Row(mainAxisSize:MainAxisSize.min,children:[
            const Icon(Icons.workspace_premium,color:gold,size:13),
            const SizedBox(width:5),
            Text('PACOTE VENDIDO • ${a.pacoteSession}/${a.pacoteTotal}',style:const TextStyle(color:gold,fontSize:10,fontWeight:FontWeight.bold)),
          ]),
        ),if(a.done)const Text('Concluído',style:TextStyle(color:Colors.greenAccent,fontSize:11))])),
        PopupMenuButton<String>(onSelected:(v){if(v=='edit')editAppointment(a);if(v=='done')toggle(a);if(v=='delete')delete(a);if(v=='cancelPacote')cancelPacote(a);},itemBuilder:(_)=>[const PopupMenuItem(value:'edit',child:Text('Editar agendamento')),PopupMenuItem(value:'done',child:Text(a.done?'Reabrir':'Marcar concluído')),if(a.pacoteId.isNotEmpty)const PopupMenuItem(value:'cancelPacote',child:Row(children:[Icon(Icons.cancel_outlined,size:18,color:Colors.redAccent),SizedBox(width:8),Text('Cancelar contrato do pacote',style:TextStyle(color:Colors.redAccent))])),const PopupMenuItem(value:'delete',child:Text('Excluir'))]),
      ]))),
    ]);
  }
  Widget clientsPage() {
    final query = clientSearch.trim().toLowerCase();
    final queryDigits = digits(query);
    final filtered = clients.where((c) {
      if (query.isEmpty) return true;
      final searchable = [
        c.name, c.phone, c.cpf, c.email, c.emergencyName, c.emergencyPhone,
      ].join(' ').toLowerCase();
      return searchable.contains(query) ||
          (queryDigits.isNotEmpty &&
              [
                digits(c.phone), digits(c.cpf), digits(c.emergencyPhone),
              ].any((value) => value.contains(queryDigits)));
    }).toList();

    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
        child: TextField(
          onChanged: (value) => setState(() => clientSearch = value),
          decoration: InputDecoration(
            hintText: 'Pesquisar por nome, CPF, telefone ou e-mail',
            prefixIcon: const Icon(Icons.search, color: gold),
            suffixIcon: clientSearch.isEmpty
                ? null
                : IconButton(
                    tooltip: 'Limpar pesquisa',
                    icon: const Icon(Icons.close),
                    onPressed: () => setState(() => clientSearch = ''),
                  ),
          ),
        ),
      ),
      Expanded(
        child: clients.isEmpty
            ? empty(Icons.people_outline, 'Nenhuma cliente cadastrada',
                'Adicione suas clientes para organizar os atendimentos.')
            : filtered.isEmpty
                ? empty(Icons.search_off, 'Nenhuma cliente encontrada',
                    'Tente pesquisar usando outro nome ou informação cadastrada.')
                : ListView(
                    padding: const EdgeInsets.fromLTRB(20, 8, 20, 100),
                    children: [
                      Text(
                        query.isEmpty
                            ? '${clients.length} clientes cadastradas'
                            : '${filtered.length} de ${clients.length} clientes',
                        style: const TextStyle(color: muted),
                      ),
                      const SizedBox(height: 12),
                      ...filtered.map((c) => Container(
                        margin: const EdgeInsets.only(bottom: 10),
                        padding: const EdgeInsets.all(15),
                        decoration: BoxDecoration(
                            color: panel,
                            borderRadius: BorderRadius.circular(16)),
                        child: Row(children: [
                          CircleAvatar(
                            backgroundColor: gold.withOpacity(.15),
                            foregroundColor: gold,
                            child: Text(c.name.isEmpty
                                ? '?'
                                : c.name[0].toUpperCase()),
                          ),
                          const SizedBox(width: 13),
                          Expanded(child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(c.name,
                                  style: const TextStyle(
                                      fontWeight: FontWeight.w600)),
                              const SizedBox(height: 4),
                              Text(c.phone.isEmpty
                                  ? 'Sem telefone informado'
                                  : c.phone,
                                  style: const TextStyle(
                                      color: muted, fontSize: 12)),
                              ...appointments
                                  .where((a) =>
                                      a.clientId == c.id &&
                                      a.pacoteId.isNotEmpty &&
                                      appointments.indexWhere((item) =>
                                          item.pacoteId == a.pacoteId) ==
                                      appointments.indexOf(a))
                                  .map((pacote) {
                                final sessoesConcluidas = appointments
                                    .where((item) =>
                                        item.pacoteId == pacote.pacoteId &&
                                        item.done)
                                    .length;
                                return Container(
                                  width: double.infinity,
                                  margin: const EdgeInsets.only(top: 10),
                                  padding: const EdgeInsets.all(10),
                                  decoration: BoxDecoration(
                                    color: gold.withOpacity(.12),
                                    borderRadius: BorderRadius.circular(10),
                                    border: Border.all(
                                        color: gold.withOpacity(.65)),
                                  ),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      const Row(children: [
                                        Icon(Icons.workspace_premium,
                                            color: gold, size: 16),
                                        SizedBox(width: 6),
                                        Text('PACOTE VENDIDO',
                                            style: TextStyle(
                                                color: gold,
                                                fontSize: 11,
                                                fontWeight: FontWeight.bold,
                                                letterSpacing: .5)),
                                      ]),
                                      const SizedBox(height: 5),
                                      Text(
                                        '${pacote.pacoteTotal} sessões contratadas',
                                        style: const TextStyle(
                                            color: Colors.white,
                                            fontSize: 12,
                                            fontWeight: FontWeight.w600),
                                      ),
                                      Text(
                                        '$sessoesConcluidas de ${pacote.pacoteTotal} sessões concluídas',
                                        style: const TextStyle(
                                            color: muted, fontSize: 11),
                                      ),
                                    ],
                                  ),
                                );
                              }),
                              if (c.cpf.isNotEmpty)
                                Text('CPF: ${c.cpf}',
                                    style: const TextStyle(
                                        color: muted, fontSize: 12)),
                              if (c.email.isNotEmpty)
                                Text(c.email,
                                    style: const TextStyle(
                                        color: muted, fontSize: 12)),
                              if (c.emergencyName.isNotEmpty)
                                Text('Emergência: ${c.emergencyName}',
                                    style: const TextStyle(
                                        color: muted, fontSize: 12)),
                              if (c.emergencyPhone.isNotEmpty)
                                Text('Telefone de emergência: ${c.emergencyPhone}',
                                    style: const TextStyle(
                                        color: muted, fontSize: 12)),
                            ],
                          )),
                          PopupMenuButton<String>(
                            onSelected: (v) {
                              if (v == 'edit') editClient(c);
                              if (v == 'delete') deleteClient(c);
                            },
                            itemBuilder: (_) => const [
                              PopupMenuItem(
                                  value: 'edit',
                                  child: Row(children: [
                                    Icon(Icons.edit_outlined, size: 18),
                                    SizedBox(width: 8),
                                    Text('Editar')
                                  ])),
                              PopupMenuItem(
                                  value: 'delete',
                                  child: Row(children: [
                                    Icon(Icons.delete_outline,
                                        size: 18, color: Colors.redAccent),
                                    SizedBox(width: 8),
                                    Text('Excluir')
                                  ])),
                            ],
                          ),
                        ]),
                      )),
                    ],
                  ),
      ),
    ]);
  }
  Widget servicesPage()=>services.isEmpty?empty(Icons.spa_outlined,'Cadastre seus serviços','Informe o nome, o preço e a duração de cada atendimento.'):ListView(padding:const EdgeInsets.all(20),children:[
    ...services.map((s)=>Container(margin:const EdgeInsets.only(bottom:10),padding:const EdgeInsets.all(16),decoration:BoxDecoration(color:panel,borderRadius:BorderRadius.circular(16)),child:Row(children:[
      CircleAvatar(backgroundColor:gold.withOpacity(.13),child:const Icon(Icons.spa,color:gold)),const SizedBox(width:13),
      Expanded(child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[Text(s.name,style:const TextStyle(fontWeight:FontWeight.w600)),Text(s.minutes.toString()+' minutos',style:const TextStyle(color:muted,fontSize:12))])),
      Text(cash(s.price),style:const TextStyle(color:gold,fontWeight:FontWeight.bold)),
      PopupMenuButton<String>(onSelected:(v){if(v=='edit')editService(s);if(v=='delete')deleteService(s);},itemBuilder:(_)=>const [
        PopupMenuItem(value:'edit',child:Row(children:[Icon(Icons.edit_outlined,size:18),SizedBox(width:8),Text('Editar')])),
        PopupMenuItem(value:'delete',child:Row(children:[Icon(Icons.delete_outline,size:18,color:Colors.redAccent),SizedBox(width:8),Text('Excluir')])),
      ]),
    ]))),
  ]);

  void showPackageDetails(String packageId) {
    final sessions = appointments.where((a) => a.pacoteId == packageId).toList()
      ..sort((a, b) => a.pacoteSession.compareTo(b.pacoteSession));
    if (sessions.isEmpty) return;
    final first = sessions.first;
    final completed = sessions.where((a) => a.done).length;
    final totalValue = sessions.fold<double>(0, (sum, a) => sum + a.price);
    final customer = clients.where((c) => c.id == first.clientId);
    final customerName = customer.isEmpty ? 'Cliente não encontrada' : customer.first.name;
    final customerPhone = customer.isEmpty ? '' : customer.first.phone;
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Row(children: const [
          Icon(Icons.card_membership, color: gold),
          SizedBox(width: 9),
          Expanded(child: Text('Detalhes do pacote')),
        ]),
        content: SizedBox(
          width: double.maxFinite,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text('QUEM COMPROU', style: TextStyle(color: gold, fontSize: 11, letterSpacing: 1.2)),
                const SizedBox(height: 6),
                Text(customerName, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                if (customerPhone.isNotEmpty) Text(customerPhone, style: const TextStyle(color: muted)),
                const SizedBox(height: 16),
                Text('Serviço: ${service(first.serviceId)}'),
                Text('Sessões contratadas: ${first.pacoteTotal}'),
                Text('Concluídas: $completed'),
                Text('Restantes: ${(first.pacoteTotal - completed).clamp(0, first.pacoteTotal)}'),
                Text('Valor total: ${cash(totalValue)}'),
                const SizedBox(height: 14),
                const Text('SESSÕES DO PACOTE', style: TextStyle(color: gold, fontSize: 11, letterSpacing: 1.2)),
                const SizedBox(height: 6),
                ...sessions.map((a) => Padding(
                  padding: const EdgeInsets.symmetric(vertical: 5),
                  child: Row(children: [
                    Icon(a.done ? Icons.check_circle : Icons.radio_button_unchecked, color: a.done ? gold : muted, size: 18),
                    const SizedBox(width: 8),
                    Expanded(child: Text('Sessão ${a.pacoteSession} • ${dateText(a.date)} • ${a.time}–${_appointmentEndTime(a)}')),
                    Text(a.done ? 'Concluída' : 'Pendente', style: TextStyle(color: a.done ? gold : muted, fontSize: 11)),
                  ]),
                )),
              ],
            ),
          ),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Fechar'))],
      ),
    );
  }

  Widget packagesPage() {
    final grouped = <String, List<Appointment>>{};
    for (final appointment in appointments) {
      if (appointment.pacoteId.isEmpty || appointment.pacoteTotal <= 0) continue;
      grouped.putIfAbsent(appointment.pacoteId, () => []).add(appointment);
    }
    final packages = grouped.entries.toList()
      ..sort((a, b) => b.value.first.date.compareTo(a.value.first.date));
    if (packages.isEmpty) {
      return empty(Icons.card_membership_outlined, 'Nenhum pacote vendido',
        'Quando um pacote de sessões for cadastrado, ele aparecerá aqui.');
    }
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 100),
      children: [
        Text('${packages.length} pacote(s) vendido(s)', style: const TextStyle(color: muted)),
        const SizedBox(height: 12),
        ...packages.map((entry) {
          final sessions = entry.value..sort((a, b) => a.pacoteSession.compareTo(b.pacoteSession));
          final first = sessions.first;
          final completed = sessions.where((a) => a.done).length;
          final customer = clients.where((c) => c.id == first.clientId);
          final customerName = customer.isEmpty ? 'Cliente não encontrada' : customer.first.name;
          final totalValue = sessions.fold<double>(0, (sum, a) => sum + a.price);
          final progress = first.pacoteTotal > 0 ? completed / first.pacoteTotal : 0.0;
          return InkWell(
            onTap: () => showPackageDetails(entry.key),
            borderRadius: BorderRadius.circular(17),
            child: Container(
              margin: const EdgeInsets.only(bottom: 11),
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(color: panel, borderRadius: BorderRadius.circular(17), border: Border.all(color: gold.withOpacity(.55))),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  const Icon(Icons.card_membership, color: gold),
                  const SizedBox(width: 9),
                  const Expanded(child: Text('PACOTE VENDIDO', style: TextStyle(color: gold, fontSize: 11, fontWeight: FontWeight.bold, letterSpacing: 1.1))),
                  const Icon(Icons.chevron_right, color: muted),
                ]),
                const SizedBox(height: 10),
                Text(customerName, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
                const SizedBox(height: 4),
                Text(service(first.serviceId), style: const TextStyle(color: muted, fontSize: 12)),
                const SizedBox(height: 12),
                Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                  Text('${first.pacoteTotal} sessões contratadas', style: const TextStyle(fontSize: 12)),
                  Text('${completed}/${first.pacoteTotal} concluídas', style: const TextStyle(color: gold, fontSize: 12)),
                ]),
                const SizedBox(height: 7),
                ClipRRect(borderRadius: BorderRadius.circular(8), child: LinearProgressIndicator(value: progress, minHeight: 6, backgroundColor: dark, color: gold)),
                const SizedBox(height: 9),
                Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                  Text('Valor: ${cash(totalValue)}', style: const TextStyle(color: gold, fontWeight: FontWeight.w600)),
                  const Text('Toque para ver detalhes', style: TextStyle(color: muted, fontSize: 10)),
                ]),
              ]),
            ),
          );
        }),
      ],
    );
  }

  Widget historyPage(){
    final list=appointments.where((a)=>a.done).toList();
    list.sort((a,b){
      final byDate=b.date.compareTo(a.date);
      return byDate!=0?byDate:b.time.compareTo(a.time);
    });
    if(list.isEmpty)return empty(Icons.history,'Seu histórico aparecerá aqui','Quando marcar um atendimento como concluído, ele ficará registrado nesta tela.');
    return ListView(padding:const EdgeInsets.all(20),children:[
      Text(list.length.toString()+' atendimentos concluídos',style:const TextStyle(color:muted)),
      const SizedBox(height:12),
      ...list.map((a)=>Container(
        margin:const EdgeInsets.only(bottom:10),
        padding:const EdgeInsets.all(15),
        decoration:BoxDecoration(color:panel,borderRadius:BorderRadius.circular(16)),
        child:Row(children:[
          CircleAvatar(backgroundColor:gold.withOpacity(.13),child:const Icon(Icons.check,color:gold)),
          const SizedBox(width:12),
          Expanded(child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
            Text(client(a.clientId),style:const TextStyle(fontWeight:FontWeight.w600)),
            const SizedBox(height:4),
            Text(service(a.serviceId),style:const TextStyle(color:muted,fontSize:12)),
            Text(dateText(a.date)+' • '+a.time+'–'+_appointmentEndTime(a),style:const TextStyle(color:muted,fontSize:11)),
          ])),
          Text(cash(a.price),style:const TextStyle(color:gold,fontWeight:FontWeight.bold)),
        ]),
      )),
    ]);
  }

  Widget financePage(){
    final now=DateTime.now();final done=appointments.where((a)=>a.done&&a.date.year==now.year&&a.date.month==now.month).toList();
    final total=done.fold<double>(0,(sum,a)=>sum+a.price);
    final pending=appointments.where((a)=>!a.done&&!a.date.isBefore(DateTime(now.year,now.month,now.day))).length;
    return ListView(padding:const EdgeInsets.all(20),children:[
      Text('Resumo do mês',style:const TextStyle(color:muted)),const SizedBox(height:14),
      Container(padding:const EdgeInsets.all(22),decoration:BoxDecoration(color:panel,borderRadius:BorderRadius.circular(20),border:Border.all(color:gold.withOpacity(.3))),child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
        const Text('FATURAMENTO REGISTRADO',style:TextStyle(color:muted,fontSize:10,letterSpacing:1.5)),const SizedBox(height:10),Text(cash(total),style:const TextStyle(fontSize:30,fontWeight:FontWeight.bold,color:gold)),Text(done.length.toString()+' atendimentos concluídos',style:const TextStyle(color:muted)),
      ])),
      const SizedBox(height:13),Row(children:[Expanded(child:stat('Agendados',pending.toString(),Icons.event_note)),const SizedBox(width:12),Expanded(child:stat('Clientes',clients.length.toString(),Icons.people_outline))]),
      const SizedBox(height:20),const Text('Como funciona',style:TextStyle(fontSize:17,fontWeight:FontWeight.bold)),const SizedBox(height:8),
      const Text('O faturamento considera os atendimentos marcados como concluídos neste mês. Na Agenda, abra o menu do atendimento e escolha “Marcar concluído”.',style:TextStyle(color:muted,height:1.5)),
    ]);
  }
  Widget stat(String title,String value,IconData icon)=>Container(padding:const EdgeInsets.all(17),decoration:BoxDecoration(color:panel,borderRadius:BorderRadius.circular(17)),child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[Icon(icon,color:gold),const SizedBox(height:12),Text(value,style:const TextStyle(fontSize:24,fontWeight:FontWeight.bold)),Text(title,style:const TextStyle(color:muted,fontSize:12))]));
  Widget empty(IconData icon,String title,String subtitle)=>Center(child:Padding(padding:const EdgeInsets.all(30),child:Column(mainAxisSize:MainAxisSize.min,children:[
    Icon(icon,size:52,color:gold),const SizedBox(height:16),Text(title,textAlign:TextAlign.center,style:const TextStyle(fontSize:18,fontWeight:FontWeight.bold)),const SizedBox(height:8),Text(subtitle,textAlign:TextAlign.center,style:const TextStyle(color:muted,height:1.5)),
  ])));
}
