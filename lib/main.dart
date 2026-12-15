import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/data/latest.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await NotificationService.initialize();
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
  }

  static Future<String> testNow() async {
    try {
      await _plugin.show(
        2147483000,
        'Teste de notificação',
        'As notificações da Agenda Aline estão funcionando.',
        const NotificationDetails(
          android: AndroidNotificationDetails(
            'lembretes_agenda',
            'Lembretes da agenda',
            channelDescription: 'Avisos sobre os horários dos atendimentos',
            importance: Importance.high,
            priority: Priority.high,
          ),
        ),
      );
      final pending = await _plugin.pendingNotificationRequests();
      return 'Teste enviado. Lembretes agendados no aparelho: ${pending.length}.';
    } catch (e) {
      return 'Erro ao enviar o teste: $e';
    }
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
    final pending = await _plugin.pendingNotificationRequests();
    final pendingIds = pending.map((request) => request.id).toSet();
    final desiredIds = <int>{};
    final now = DateTime.now();

    final details = NotificationDetails(
      android: AndroidNotificationDetails(
        'lembretes_agenda',
        'Lembretes da agenda',
        channelDescription: 'Avisos sobre os horários dos atendimentos',
        importance: Importance.high,
        priority: Priority.high,
      ),
    );

    // Cada atendimento mantém seu próprio ID. Só cancelamos o lembrete
    // quando aquele atendimento foi removido, concluído ou alterado.
    for (final appointment in appointments) {
      if (appointment.done) continue;

      final parts = appointment.time.split(':');
      if (parts.length < 2) continue;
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
      desiredIds.add(id);

      final signature = _signature(appointment);
      final signatureKey = 'lembrete_assinatura_${appointment.id}';
      final previousSignature = prefs.getString(signatureKey);
      final unchanged = previousSignature == signature;

      // Se o lembrete deste atendimento já está agendado e não mudou,
      // preservamos esse lembrete sem tocar nos demais.
      if (unchanged && pendingIds.contains(id)) continue;

      // Um horário/dado alterado afeta somente a notificação deste ID.
      if (!unchanged && pendingIds.contains(id)) {
        await _plugin.cancel(id);
      }

      final clientMatches =
          clients.where((c) => c.id == appointment.clientId);
      final serviceMatches =
          services.where((s) => s.id == appointment.serviceId);
      final clientName =
          clientMatches.isEmpty ? 'Cliente' : clientMatches.first.name;
      final serviceName =
          serviceMatches.isEmpty ? 'atendimento' : serviceMatches.first.name;

      if (start.difference(now) <= const Duration(minutes: 30)) {
        // Para atendimentos próximos, avisamos uma única vez. A chave usa
        // a assinatura para permitir novo aviso se data/horário mudar.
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
        await prefs.setString(signatureKey, signature);
      } else {
        final reminder = start.subtract(const Duration(minutes: 30));
        await _plugin.zonedSchedule(
          id,
          'Atendimento em 30 minutos',
          '$clientName • $serviceName às ${appointment.time}',
          tz.TZDateTime.from(reminder, tz.local),
          details,
          uiLocalNotificationDateInterpretation:
              UILocalNotificationDateInterpretation.absoluteTime,
          androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
          payload: appointment.id,
        );
        await prefs.setString(signatureKey, signature);
      }
    }

    // Remove apenas lembretes que não correspondem mais a atendimentos
    // futuros ativos. Os lembretes dos outros atendimentos são preservados.
    for (final request in pending) {
      if (!desiredIds.contains(request.id)) {
        await _plugin.cancel(request.id);
      }
    }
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
  Appointment(this.id,this.clientId,this.serviceId,this.date,this.time,this.price,{this.done=false,this.comboId='',this.comboSession=0,this.comboTotal=0});
  final String id,clientId,serviceId,time,comboId;
  final DateTime date;
  final double price;
  final int comboSession,comboTotal;
  bool done;
  Map<String,dynamic> json() => {'id':id,'clientId':clientId,'serviceId':serviceId,'date':date.toIso8601String(),'time':time,'price':price,'done':done,'comboId':comboId,'comboSession':comboSession,'comboTotal':comboTotal};
  factory Appointment.from(Map<String,dynamic> j) => Appointment(j['id'],j['clientId'],j['serviceId'],DateTime.parse(j['date']),j['time'],(j['price'] as num).toDouble(),done:j['done'] ?? false,comboId:j['comboId'] ?? '',comboSession:j['comboSession'] ?? 0,comboTotal:j['comboTotal'] ?? 0);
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
  String clientSearch = '';
  List<Client> clients=[]; List<Service> services=[]; List<Appointment> appointments=[];
  @override void initState(){super.initState(); load();}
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
  }
  Future<void> save() async {
    final p=await SharedPreferences.getInstance();
    await p.setString('clients',jsonEncode(clients.map((e)=>e.json()).toList()));
    await p.setString('services',jsonEncode(services.map((e)=>e.json()).toList()));
    await p.setString('appointments',jsonEncode(appointments.map((e)=>e.json()).toList()));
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
    bool comboMode=false;
    int comboSessions=10;
    final sessionsController=TextEditingController(text:'10');
    final comboPriceController=TextEditingController();
    final weekdays=<int>{};
    const weekdayLabels=['Segunda','Terça','Quarta','Quinta','Sexta','Sábado','Domingo'];
    final ok=await showDialog<bool>(context:context,builder:(c)=>StatefulBuilder(builder:(c,refresh)=>AlertDialog(
      title:const Text('Novo agendamento'),
      content:SingleChildScrollView(child:Column(mainAxisSize:MainAxisSize.min,children:[
        DropdownButtonFormField<Client>(value:selectedClient,isExpanded:true,decoration:const InputDecoration(labelText:'Cliente'),items:clients.map((e)=>DropdownMenuItem(value:e,child:Text(e.name))).toList(),onChanged:(v){if(v!=null)refresh(()=>selectedClient=v);}),
        const SizedBox(height:12),
        DropdownButtonFormField<Service>(value:selectedService,isExpanded:true,decoration:const InputDecoration(labelText:'Serviço'),items:services.map((e)=>DropdownMenuItem(value:e,child:Text(e.name+' • '+cash(e.price)))).toList(),onChanged:(v){if(v!=null)refresh(()=>selectedService=v);}),
        ListTile(contentPadding:EdgeInsets.zero,title:const Text('Data'),subtitle:Text(dateText(selectedDate)+' • mês do combo'),trailing:const Icon(Icons.calendar_month,color:gold),onTap:()async{final d=await showDatePicker(context:c,initialDate:selectedDate,firstDate:DateTime(2020),lastDate:DateTime(2100));if(d!=null)refresh(()=>selectedDate=d);}),
        ListTile(contentPadding:EdgeInsets.zero,title:const Text('Horário'),subtitle:Text(selectedTime.format(c)),trailing:const Icon(Icons.schedule,color:gold),onTap:()async{final t=await showTimePicker(context:c,initialTime:selectedTime);if(t!=null)refresh(()=>selectedTime=t);}),
        const Divider(height:24),
        SwitchListTile(contentPadding:EdgeInsets.zero,title:const Text('Combo de sessões'),subtitle:const Text('Agendar várias sessões no mesmo mês'),value:comboMode,onChanged:(v)=>refresh(()=>comboMode=v)),
        if(comboMode)...[
          TextField(controller:sessionsController,keyboardType:TextInputType.number,decoration:const InputDecoration(labelText:'Quantidade de sessões',hintText:'Ex.: 10'),onChanged:(v)=>comboSessions=int.tryParse(v)??0),
          const SizedBox(height:12),
          const Align(alignment:Alignment.centerLeft,child:Text('Dias da semana (obrigatório)',style:TextStyle(color:muted,fontSize:13))),
          const SizedBox(height:8),
          Wrap(spacing:6,runSpacing:4,children:List.generate(7,(i){
            final weekday=i+1;
            return FilterChip(label:Text(weekdayLabels[i]),selected:weekdays.contains(weekday),onSelected:(selected)=>refresh(()=>selected?weekdays.add(weekday):weekdays.remove(weekday)));
          })),
          const SizedBox(height:12),
          TextField(controller:comboPriceController,keyboardType:const TextInputType.numberWithOptions(decimal:true),decoration:InputDecoration(labelText:'Valor total do combo (R\$)',hintText:'Padrão: '+cash(selectedService.price*(int.tryParse(sessionsController.text)??10)))),
          const SizedBox(height:6),
          const Text('O app distribuirá as sessões nos dias escolhidos, a partir da data selecionada, inclusive nos meses seguintes até completar a quantidade, e impedirá horários conflitantes.',style:TextStyle(color:muted,fontSize:12)),
        ],
      ])),
      actions:[TextButton(onPressed:()=>Navigator.pop(c,false),child:const Text('Cancelar')),FilledButton(onPressed:()=>Navigator.pop(c,true),child:Text(comboMode?'Gerar sessões':'Agendar'))],
    )));
    if(ok==true){
      final d=DateTime(selectedDate.year,selectedDate.month,selectedDate.day);
      final time=selectedTime.hour.toString().padLeft(2,'0')+':'+selectedTime.minute.toString().padLeft(2,'0');
      if(!comboMode){
        if(hasScheduleConflict(d,time,selectedService)){msg('Esse horário já está ocupado. Escolha outro horário.');return;}
        setState((){day=d;appointments.add(Appointment(DateTime.now().microsecondsSinceEpoch.toString(),selectedClient.id,selectedService.id,d,time,selectedService.price));});
      } else {
        comboSessions=int.tryParse(sessionsController.text)??0;
        if(comboSessions<1||comboSessions>60){msg('Informe de 1 a 60 sessões para o combo.');return;}
        if(weekdays.isEmpty){msg('Selecione pelo menos um dia da semana.');return;}
        final totalText=comboPriceController.text.trim().replaceAll(',','.');
        final totalPrice=totalText.isEmpty?selectedService.price*comboSessions:double.tryParse(totalText);
        if(totalPrice==null||totalPrice<0){msg('Informe um valor total válido para o combo.');return;}
        // Gera as sessões nos dias escolhidos, atravessando os meses
        // necessários até completar a quantidade contratada.
        final selectedDates=<DateTime>[];
        for(var current=d;selectedDates.length<comboSessions;current=current.add(const Duration(days:1))){
          if(weekdays.contains(current.weekday))selectedDates.add(current);
        }
        for(final date in selectedDates){
          if(hasScheduleConflict(date,time,selectedService)){
            msg('Conflito na data ${dateText(date)} às $time. Nenhuma sessão foi criada. Escolha outro horário ou dias.');
            return;
          }
        }
        final comboId=DateTime.now().microsecondsSinceEpoch.toString();
        final perSession=totalPrice/comboSessions;
        setState((){
          // Abre a agenda na primeira data efetivamente gerada.
          day=selectedDates.first;
          for(var i=0;i<selectedDates.length;i++){
            final date=selectedDates[i];
            appointments.add(Appointment('${comboId}_$i',selectedClient.id,selectedService.id,date,time,perSession,comboId:comboId,comboSession:i+1,comboTotal:comboSessions));
          }
        });
      }
      await save();await NotificationService.sync(appointments, clients, services);
      msg(comboMode?'Combo criado com ${comboSessions} sessões.':'Agendamento realizado.');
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
        ListTile(contentPadding:EdgeInsets.zero,title:const Text('Horário'),subtitle:Text(selectedTime.format(c)),trailing:const Icon(Icons.schedule,color:gold),onTap:()async{final t=await showTimePicker(context:c,initialTime:selectedTime);if(t!=null)refresh(()=>selectedTime=t);}),
      ])),
      actions:[TextButton(onPressed:()=>Navigator.pop(c,false),child:const Text('Cancelar')),FilledButton(onPressed:()=>Navigator.pop(c,true),child:const Text('Salvar alterações'))],
    )));
    if(ok==true){
      final date=DateTime(selectedDate.year,selectedDate.month,selectedDate.day);
      final time=selectedTime.hour.toString().padLeft(2,'0')+':'+selectedTime.minute.toString().padLeft(2,'0');
      if(hasScheduleConflict(date,time,selectedService,exceptId:current.id)){msg('Esse horário já está ocupado. Escolha outro horário.');return;}
      setState((){
        final i=appointments.indexWhere((e)=>e.id==current.id);
        if(i>=0)appointments[i]=Appointment(current.id,selectedClient.id,selectedService.id,date,time,selectedService.price,done:current.done,comboId:current.comboId,comboSession:current.comboSession,comboTotal:current.comboTotal);
        day=date;
      });
      await save();await NotificationService.sync(appointments, clients, services);msg('Agendamento atualizado.');
    }
  }
  Future<void> cancelCombo(Appointment appointment) async {
    if (appointment.comboId.isEmpty) return;

    final comboAppointments = appointments
        .where((item) => item.comboId == appointment.comboId)
        .toList();
    final remaining = comboAppointments.where((item) => !item.done).length;
    final completed = comboAppointments.where((item) => item.done).length;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Cancelar contrato do combo?'),
        content: Text(
          'Serão removidas as $remaining sessões ainda não concluídas deste combo. '
          '${completed > 0 ? 'As $completed sessões já concluídas serão mantidas no histórico e no financeiro.' : 'Nenhuma sessão concluída será removida.'} '
          'Essa ação não poderá ser desfeita.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Manter combo'),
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
        (item) => item.comboId == appointment.comboId && !item.done,
      );
    });
    await save();
    await NotificationService.sync(appointments, clients, services);
    msg('Contrato do combo cancelado. As sessões concluídas foram preservadas.');
  }

  Future<void> toggle(Appointment a) async {setState(()=>a.done=!a.done);await save();await NotificationService.sync(appointments, clients, services);}
  Future<void> delete(Appointment a) async {setState(()=>appointments.removeWhere((e)=>e.id==a.id));await save();await NotificationService.sync(appointments, clients, services);}

  @override Widget build(BuildContext context){
    const titles=['Agenda','Clientes','Serviços','Histórico','Financeiro'];
    return Scaffold(
      appBar:AppBar(title:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[const Text('Aline Massoterapeuta',style:TextStyle(fontWeight:FontWeight.bold,fontSize:18)),Text(titles[page],style:const TextStyle(fontSize:12,color:muted))]),
        actions:[
          IconButton(
            tooltip: 'Testar notificações',
            onPressed: () async {
              await NotificationService.requestPermission();
              final result = await NotificationService.testNow();
              if (mounted) msg(result);
            },
            icon: const Icon(Icons.notifications_active_outlined),
          ),
          if(page==0)IconButton(onPressed:()async{final d=await showDatePicker(context:context,initialDate:day,firstDate:DateTime(2020),lastDate:DateTime(2100));if(d!=null)setState(()=>day=d);},icon:const Icon(Icons.calendar_month))
        ]),
      body:loading?const Center(child:CircularProgressIndicator(color:gold)):IndexedStack(index:page,children:[agenda(),clientsPage(),servicesPage(),historyPage(),financePage()]),
      floatingActionButton:page<3?FloatingActionButton(backgroundColor:gold,foregroundColor:dark,onPressed:page==0?addAppointment:page==1?addClient:addService,child:const Icon(Icons.add)):null,
      bottomNavigationBar:NavigationBar(backgroundColor:panel,selectedIndex:page,indicatorColor:gold.withOpacity(.18),onDestinationSelected:(i)=>setState(()=>page=i),destinations:const[
        NavigationDestination(icon:Icon(Icons.calendar_today_outlined),label:'Agenda'),
        NavigationDestination(icon:Icon(Icons.people_outline),label:'Clientes'),
        NavigationDestination(icon:Icon(Icons.spa_outlined),label:'Serviços'),
        NavigationDestination(icon:Icon(Icons.history),label:'Histórico'),
        NavigationDestination(icon:Icon(Icons.payments_outlined),label:'Financeiro'),
      ]),
    );
  }

  Widget agenda(){
    final list=daily;
    return ListView(padding:const EdgeInsets.fromLTRB(20,10,20,100),children:[
      Container(padding:const EdgeInsets.all(21),decoration:BoxDecoration(gradient:const LinearGradient(colors:[Color(0xFF302A22),Color(0xFF1C1D21)]),borderRadius:BorderRadius.circular(22),border:Border.all(color:gold.withOpacity(.25))),
        child:const Column(crossAxisAlignment:CrossAxisAlignment.start,children:[Text('SEU ESPAÇO DE CUIDADO',style:TextStyle(color:gold,fontSize:10,letterSpacing:1.8)),SizedBox(height:9),Text('Organize seu dia\ncom tranquilidade.',style:TextStyle(fontSize:23,fontWeight:FontWeight.w600,height:1.2))])),
      const SizedBox(height:20),
      Row(mainAxisAlignment:MainAxisAlignment.spaceBetween,children:[const Text('Agenda do dia',style:TextStyle(fontSize:18,fontWeight:FontWeight.bold)),TextButton(onPressed:()=>setState(()=>day=DateTime.now()),child:const Text('Hoje'))]),
      Row(children:[IconButton(onPressed:()=>setState(()=>day=day.subtract(const Duration(days:1))),icon:const Icon(Icons.chevron_left)),Expanded(child:Center(child:Text(dateText(day),style:const TextStyle(fontWeight:FontWeight.w600)))),IconButton(onPressed:()=>setState(()=>day=day.add(const Duration(days:1))),icon:const Icon(Icons.chevron_right))]),
      Builder(builder:(context){
        final start=day.subtract(Duration(days:day.weekday-1));
        const labels=['SEG','TER','QUA','QUI','SEX','SÁB','DOM'];
        return Row(children:List.generate(7,(i){
          final d=start.add(Duration(days:i));
          final selected=d.year==day.year&&d.month==day.month&&d.day==day.day;
          final count=appointments.where((a)=>a.date.year==d.year&&a.date.month==d.month&&a.date.day==d.day).length;
          return Expanded(child:Padding(padding:const EdgeInsets.symmetric(horizontal:2),child:InkWell(
            borderRadius:BorderRadius.circular(12),
            onTap:()=>setState(()=>day=d),
            child:Container(padding:const EdgeInsets.symmetric(vertical:10),decoration:BoxDecoration(color:selected?gold.withOpacity(.18):panel,borderRadius:BorderRadius.circular(12),border:selected?Border.all(color:gold):null),
              child:Column(children:[
                Text(labels[i],style:TextStyle(fontSize:9,color:selected?gold:muted,fontWeight:FontWeight.w600)),
                const SizedBox(height:5),
                Text(d.day.toString(),style:TextStyle(fontWeight:FontWeight.bold,color:selected?gold:Colors.white)),
                const SizedBox(height:4),
                Container(width:5,height:5,decoration:BoxDecoration(color:count>0?gold:Colors.transparent,shape:BoxShape.circle)),
              ]),
            ),
          )));
        }));
      }),
      const SizedBox(height:12),
      Text(list.length.toString()+(list.length==1?' atendimento':' atendimentos'),style:const TextStyle(color:muted)),
      const SizedBox(height:12),
      if(list.isEmpty) empty(Icons.event_available,'Dia livre por aqui','Toque no botão + para adicionar um agendamento.')
      else ...list.map((a)=>Container(margin:const EdgeInsets.only(bottom:11),padding:const EdgeInsets.all(15),decoration:BoxDecoration(color:panel,borderRadius:BorderRadius.circular(17),border:Border.all(color:const Color(0xFF303239))),child:Row(children:[
        Container(width:4,height:60,decoration:BoxDecoration(color:a.done?Colors.greenAccent:gold,borderRadius:BorderRadius.circular(5))),
        const SizedBox(width:13),Column(crossAxisAlignment:CrossAxisAlignment.start,children:[Text(a.time,style:const TextStyle(color:gold,fontWeight:FontWeight.bold)),const SizedBox(height:5),Text(cash(a.price),style:const TextStyle(color:muted,fontSize:12))]),
        const SizedBox(width:15),Expanded(child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[Text(client(a.clientId),style:const TextStyle(fontWeight:FontWeight.bold)),const SizedBox(height:4),Text(service(a.serviceId),style:const TextStyle(color:muted,fontSize:12)),if(a.comboTotal>0)Text('Combo • sessão ${a.comboSession}/${a.comboTotal}',style:const TextStyle(color:gold,fontSize:11)),if(a.done)const Text('Concluído',style:TextStyle(color:Colors.greenAccent,fontSize:11))])),
        PopupMenuButton<String>(onSelected:(v){if(v=='edit')editAppointment(a);if(v=='done')toggle(a);if(v=='delete')delete(a);if(v=='cancelCombo')cancelCombo(a);},itemBuilder:(_)=>[const PopupMenuItem(value:'edit',child:Text('Editar agendamento')),PopupMenuItem(value:'done',child:Text(a.done?'Reabrir':'Marcar concluído')),if(a.comboId.isNotEmpty)const PopupMenuItem(value:'cancelCombo',child:Row(children:[Icon(Icons.cancel_outlined,size:18,color:Colors.redAccent),SizedBox(width:8),Text('Cancelar contrato do combo',style:TextStyle(color:Colors.redAccent))])),const PopupMenuItem(value:'delete',child:Text('Excluir'))]),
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
            Text(dateText(a.date)+' • '+a.time,style:const TextStyle(color:muted,fontSize:11)),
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
