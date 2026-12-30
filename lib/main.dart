import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import 'src/database/sql_server_bridge_client.dart';
import 'src/database/sql_server_settings.dart';
import 'src/launch/launch_parameters.dart';
import 'src/planning/planning_models.dart';
import 'src/planning/planning_repository.dart';

void main(List<String> arguments) {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(PlanningTypeSwitcherApp(
    launchParameters: LaunchParameters.parse(arguments),
  ));
}

class PlanningTypeSwitcherApp extends StatelessWidget {
  const PlanningTypeSwitcherApp({required this.launchParameters, super.key});

  final LaunchParameters launchParameters;

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Medialog Planning Type Switcher',
    debugShowCheckedModeBanner: false,
    theme: ThemeData(
      useMaterial3: true,
      colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF1769AA)),
      scaffoldBackgroundColor: const Color(0xFFF4F6F9),
      cardTheme: const CardThemeData(elevation: 0, color: Colors.white, margin: EdgeInsets.zero),
    ),
    home: LaunchArgumentsPage(parameters: launchParameters),
  );
}

class LaunchArgumentsPage extends StatefulWidget {
  const LaunchArgumentsPage({required this.parameters, super.key});
  final LaunchParameters parameters;

  @override
  State<LaunchArgumentsPage> createState() => _LaunchArgumentsPageState();
}

class _LaunchArgumentsPageState extends State<LaunchArgumentsPage> {
  static const MethodChannel _windowChannel = MethodChannel('medialog/window');

  Future<void> _closeWindow() async {
    await _windowChannel.invokeMethod<void>('close');
  }

  Future<void> _startWindowDragging() async {
    await _windowChannel.invokeMethod<void>('startDragging');
  }
  SqlServerBridgeClient? _bridge;
  String? _serverInfo;
  String? _connectionError;
  bool _connecting = false;
  PlanningRecord? _planningRecord;
  List<PlanningExamType> _availableExamTypes = const [];
  bool _loadingPlanning = false;
  String? _planningError;
  String? _medialogUserName;
  int? _selectedExamId;
  bool _savingExamType = false;
  String? _saveError;

  @override
  void initState() {
    super.initState();
    unawaited(_restoreSavedConnection());
  }

  String get _settingsFilePath {
    final root = Platform.environment['APPDATA'] ??
        Platform.environment['LOCALAPPDATA'] ?? Directory.systemTemp.path;
    return [root, 'Medialog', 'PlanningTypeSwitcher', 'connection-settings.json']
        .join(Platform.pathSeparator);
  }

  Future<void> _restoreSavedConnection() async {
    final file = File(_settingsFilePath);
    if (!await file.exists() || !mounted) return;
    try {
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map<String, dynamic>) return;
      final bridge = await SqlServerBridgeClient.start();
      try {
        final protected = decoded['passwordProtected'];
        final password = protected is String && protected.isNotEmpty
            ? await bridge.unprotectSecret(protected) : '';
        final settings = SqlServerSettings(
          host: widget.parameters.server?.isNotEmpty == true
              ? widget.parameters.server! : (decoded['server'] as String? ?? ''),
          database: widget.parameters.database?.isNotEmpty == true
              ? widget.parameters.database! : (decoded['database'] as String? ?? ''),
          port: decoded['port'] is int ? decoded['port'] as int : 1433,
          authentication: decoded['authentication'] == 'sqlServer'
              ? SqlServerAuthentication.sqlServer : SqlServerAuthentication.windowsCurrent,
          username: decoded['username'] as String? ?? '',
          password: password,
          encrypt: decoded['encrypt'] == true,
          trustServerCertificate: decoded['trustServerCertificate'] != false,
          useManagedNetworkingOnWindows: decoded['useManagedNetworkingOnWindows'] == true,
          allowLegacyTlsLogin: decoded['allowLegacyTlsLogin'] == true,
          allowLegacyTds42: decoded['allowLegacyTds42'] == true,
        );
        await bridge.close();
        final credentialsReady = settings.authentication != SqlServerAuthentication.sqlServer ||
            (settings.username.isNotEmpty && protected is String && protected.isNotEmpty);
        if (settings.host.isNotEmpty && settings.database.isNotEmpty && credentialsReady) {
          await _connect(settings);
        }
      } finally {
        // The temporary bridge is closed before _connect starts the live session.
      }
    } catch (error) {
      if (mounted) setState(() => _connectionError = 'Не удалось восстановить сохранённое подключение: $error');
    }
  }

  @override
  void dispose() {
    final bridge = _bridge;
    if (bridge != null) unawaited(bridge.close());
    super.dispose();
  }

  Future<void> _openSettings() async {
    final result = await showDialog<SqlServerSettings>(
      context: context,
      builder: (_) => _ConnectionSettingsDialog(parameters: widget.parameters),
    );
    if (result == null || !mounted) return;
    await _connect(result);
  }

  Future<void> _connect(SqlServerSettings settings) async {
    setState(() {
      _connecting = true;
      _connectionError = null;
      _serverInfo = null;
      _planningRecord = null;
      _availableExamTypes = const [];
      _selectedExamId = null;
      _savingExamType = false;
      _saveError = null;
      _planningError = null;
      _medialogUserName = null;
      _loadingPlanning = false;
    });
    SqlServerBridgeClient? bridge;
    try {
      bridge = await SqlServerBridgeClient.start();
      final connectionInfo = await bridge.connect(settings);
      final rows = await bridge.query('''
        SELECT DB_NAME() AS databaseName,
               CAST(SERVERPROPERTY('ProductVersion') AS varchar(50)) AS productVersion,
               CAST(SERVERPROPERTY('ProductLevel') AS varchar(50)) AS productLevel,
               CAST(SERVERPROPERTY('Edition') AS varchar(100)) AS edition
      ''');
      final serverDetails = rows.isEmpty ? 'Соединение установлено.' : rows.first.entries
          .map((entry) => '${entry.key}: ${entry.value ?? '—'}').join('\n');
      final transport = connectionInfo['transport']?.toString() ?? 'неизвестен';
      final tdsVersion = connectionInfo['tdsVersion']?.toString();
      final protocol = tdsVersion == null ? '' : '\nTDS: $tdsVersion';
      final legacyTls = connectionInfo['usedLegacyTlsLogin'] == true
          ? '\nВ режиме fallback разрешён TLS 1.0.'
          : '';
      final legacyTds42 = connectionInfo['usedLegacyTds42'] == true
          ? '\nИспользован TDS 4.2: login без TLS.'
          : '';
      final info = 'Транспорт: $transport$protocol$legacyTls$legacyTds42\n$serverDetails';
      final old = _bridge;
      _bridge = bridge;
      bridge = null;
      await old?.close();
      if (mounted) setState(() => _serverInfo = info);
      await _loadPlanningContext(_bridge!);
      await _loadMedialogUser(_bridge!);
    } catch (error) {
      await bridge?.close();
      if (mounted) setState(() => _connectionError = error.toString());
    } finally {
      if (mounted) setState(() => _connecting = false);
    }
  }


  Future<void> _loadMedialogUser(SqlServerBridgeClient bridge) async {
    final login2 = widget.parameters.medialogUser?.trim() ?? '';
    try {
      // Automedi resolves the employee using the active SQL login and the
      // local RM_DATABASES_ID. LOGIN2 is an additional discriminator, not
      // a standalone user key.
      final parameters = <String, Object?>{};
      final login2Predicate = login2.isEmpty
          ? ''
          : " AND ISNULL(M.LOGIN2, '') = @medialogUser";
      if (login2.isNotEmpty) parameters['medialogUser'] = login2;

      var rows = await bridge.query('''
        SELECT TOP 2
          M.MEDECINS_ID,
          M.NOM,
          M.PRENOM,
          M.PATRONYME
        FROM MEDECINS M
        WHERE M.LOGIN = SUSER_SNAME()
          AND M.RM_DATABASES_ID = (
            SELECT TOP 1 RM_DATABASES_ID
            FROM RM_DATABASES
            WHERE IS_LOCAL = 1
          )$login2Predicate
      ''', parameters: parameters);

      // Automedi retries the lookup without LOGIN2 when the additional
      // identifier does not produce a match.
      if (rows.isEmpty && login2.isNotEmpty) {
        rows = await bridge.query('''
          SELECT TOP 2
            M.MEDECINS_ID,
            M.NOM,
            M.PRENOM,
            M.PATRONYME
          FROM MEDECINS M
          WHERE M.LOGIN = SUSER_SNAME()
            AND M.RM_DATABASES_ID = (
              SELECT TOP 1 RM_DATABASES_ID
              FROM RM_DATABASES
              WHERE IS_LOCAL = 1
            )
        ''');
      }

      if (!mounted) return;
      if (rows.length == 1) {
        final row = rows.first;
        final name = [
          row['NOM']?.toString().trim() ?? '',
          row['PRENOM']?.toString().trim() ?? '',
          row['PATRONYME']?.toString().trim() ?? '',
        ].where((part) => part.isNotEmpty).join(' ');
        setState(() => _medialogUserName = name.isEmpty ? null : name);
      }
    } catch (_) {
      // User display is supplementary and must not interrupt the planning view.
    }
  }

  Future<void> _loadPlanningContext(SqlServerBridgeClient bridge) async {
    final rawPlanningId = widget.parameters.planningId;
    if (rawPlanningId == null || rawPlanningId.trim().isEmpty) {
      if (mounted) {
        setState(() {
          _planningRecord = null;
          _availableExamTypes = const [];
          _planningError = 'Медиалог не передал AF_CURRENT_PLANNING. Запись для просмотра не определена.';
        });
      }
      return;
    }
    final planningId = int.tryParse(rawPlanningId.trim());
    if (planningId == null || planningId <= 0) {
      if (mounted) {
        setState(() => _planningError =
            'Некорректный идентификатор записи AF_CURRENT_PLANNING: $rawPlanningId');
      }
      return;
    }
    final rawPatientId = widget.parameters.patientId;
    final patientId = rawPatientId == null || rawPatientId.trim().isEmpty
        ? null : int.tryParse(rawPatientId.trim());
    if (rawPatientId != null && rawPatientId.trim().isNotEmpty && patientId == null) {
      if (mounted) {
        setState(() => _planningError =
            'Некорректный идентификатор пациента AF_CURRENT_PLANNING_PATIENT: $rawPatientId');
      }
      return;
    }

    if (mounted) {
      setState(() {
        _loadingPlanning = true;
        _planningError = null;
        _planningRecord = null;
        _availableExamTypes = const [];
      });
    }
    try {
      final repository = PlanningRepository(bridge);
      final record = await repository.loadRecord(
        planningId: planningId,
        expectedPatientId: patientId,
      );
      if (record == null) {
        final message = patientId == null
            ? 'Запись PLANNING_ID=$planningId не найдена.'
            : 'Запись PLANNING_ID=$planningId не найдена или не соответствует пациенту $patientId.';
        throw StateError(message);
      }
      final types = record.subjectId == null
          ? const <PlanningExamType>[]
          : await repository.loadAvailableExamTypes(record.subjectId!);
      if (mounted) {
        setState(() {
          _planningRecord = record;
          _availableExamTypes = types;
          _selectedExamId = record.selectedExamId;
        });
      }
    } catch (error) {
      if (mounted) setState(() => _planningError = error.toString());
    } finally {
      if (mounted) setState(() => _loadingPlanning = false);
    }
  }

  Future<void> _saveExamType() async {
    final record = _planningRecord;
    final selectedExamId = _selectedExamId;
    final bridge = _bridge;
    if (record == null || record.referralId == null || record.referralCount != 1 ||
        selectedExamId == null || bridge == null || _savingExamType ||
        (selectedExamId == record.selectedExamId &&
            selectedExamId == record.planningExamId)) {
      return;
    }

    setState(() {
      _savingExamType = true;
      _saveError = null;
    });
    try {
      await PlanningRepository(bridge).saveExamType(
        planningId: record.id,
        referralId: record.referralId!,
        expectedOldExamId: record.selectedExamId,
        expectedOldPlanningExamId: record.planningExamId,
        newExamId: selectedExamId,
      );
      if (!mounted) return;
      await _closeWindow();
    } catch (error) {
      if (mounted) setState(() => _saveError = error.toString());
    } finally {
      if (mounted) setState(() => _savingExamType = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final parameters = widget.parameters;
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1160),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  GestureDetector(
                    onPanStart: (_) => unawaited(_startWindowDragging()),
                    child: Row(children: [
                    Container(
                      width: 44, height: 44,
                      decoration: BoxDecoration(color: const Color(0xFFE5F0FA), borderRadius: BorderRadius.circular(12)),
                      child: const _AppBrandMark(),
                    ),
                    const SizedBox(width: 14),
                    const Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text('Planning Type Switcher', style: TextStyle(fontSize: 21, fontWeight: FontWeight.w700)),
                      SizedBox(height: 3),
                      Text('Изменение вида направления в документе и записи расписания', style: TextStyle(color: Color(0xFF687586), fontSize: 13)),
                    ])),
                    if (parameters.medialogUser?.isNotEmpty == true)
                      Padding(
                        padding: const EdgeInsets.only(right: 12),
                        child: Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                          Text(
                            _medialogUserName ?? 'Имя пользователя не определено',
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                          Text(
                            parameters.medialogUser!,
                            style: const TextStyle(color: Color(0xFF687586), fontSize: 11),
                          ),
                        ]),
                      ),
                    if (_serverInfo != null)
                      const Padding(
                        padding: EdgeInsets.only(right: 10),
                        child: Tooltip(
                          message: 'Подключено к Медиалогу',
                          child: SizedBox(
                            width: 6,
                            height: 40,
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                color: Color(0xFF22A06B),
                                borderRadius: BorderRadius.all(Radius.circular(999)),
                              ),
                            ),
                          ),
                        ),
                      ),
                    IconButton.filledTonal(
                      tooltip: 'Настройки подключения',
                      onPressed: _connecting ? null : _openSettings,
                      icon: const Icon(Icons.settings_outlined),
                    ),
                    const SizedBox(width: 6),
                    IconButton.filledTonal(
                      tooltip: 'Закрыть',
                      onPressed: _closeWindow,
                      style: IconButton.styleFrom(
                        foregroundColor: const Color(0xFFB42318),
                        backgroundColor: const Color(0xFFFCEBEC),
                      ),
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ]),
                  ),
                  const SizedBox(height: 28),
                  if (_connecting) const LinearProgressIndicator(),
                  if (_serverInfo != null && parameters.showDatabaseConnection)
                    _StatusCard(title: 'Подключение установлено', content: _serverInfo!, icon: Icons.check_circle_outline, color: const Color(0xFF24764D)),
                  if (_connectionError != null && parameters.showDatabaseConnection) _StatusCard(title: 'Ошибка подключения', content: _connectionError!, icon: Icons.error_outline, color: const Color(0xFFB42318)),
                  Expanded(
                    child: _PlanningDetailsPanel(
                      record: _planningRecord,
                      examTypes: _availableExamTypes,
                      loading: _loadingPlanning,
                      error: _planningError,
                      launchParameters: parameters,
                      selectedExamId: _selectedExamId,
                      saving: _savingExamType,
                      saveError: _saveError,
                      onSelectExamType: (id) => setState(() => _selectedExamId = id),
                      onSaveExamType: _saveExamType,
                    ),
                  ),
                  const SizedBox(height: 12),
                  const Text('Изменяется вид направления в документе PATDIREC и синхронизируется PLANNING.', textAlign: TextAlign.center, style: TextStyle(color: Color(0xFF7B8794), fontSize: 11)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}


class _AppBrandMark extends StatelessWidget {
  const _AppBrandMark();

  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(12),
    child: const CustomPaint(
      size: Size(44, 44),
      painter: _AppBrandMarkPainter(),
    ),
  );
}

class _AppBrandMarkPainter extends CustomPainter {
  const _AppBrandMarkPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final scale = size.width / 256;
    canvas.save();
    canvas.scale(scale);
    canvas.drawRect(
      const Rect.fromLTWH(0, 0, 256, 256),
      Paint()..color = const Color(0xFF0645D8),
    );
    final paint = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.fill
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    final upper = Path()
      ..moveTo(48, 132)
      ..cubicTo(48, 88, 82, 56, 132, 56)
      ..lineTo(156, 56)
      ..lineTo(156, 36)
      ..cubicTo(156, 29, 164, 25, 170, 30)
      ..lineTo(211, 65)
      ..cubicTo(216, 69, 216, 76, 211, 80)
      ..lineTo(170, 114)
      ..cubicTo(164, 119, 156, 115, 156, 108)
      ..lineTo(156, 92)
      ..lineTo(132, 92)
      ..cubicTo(105, 92, 88, 106, 80, 128)
      ..cubicTo(77, 137, 68, 139, 62, 133)
      ..close();
    final lower = Path()
      ..moveTo(208, 124)
      ..cubicTo(208, 168, 174, 200, 124, 200)
      ..lineTo(100, 200)
      ..lineTo(100, 220)
      ..cubicTo(100, 227, 92, 231, 86, 226)
      ..lineTo(45, 191)
      ..cubicTo(40, 187, 40, 180, 45, 176)
      ..lineTo(86, 142)
      ..cubicTo(92, 137, 100, 141, 100, 148)
      ..lineTo(100, 164)
      ..lineTo(124, 164)
      ..cubicTo(151, 164, 168, 150, 176, 128)
      ..cubicTo(179, 119, 188, 117, 194, 123)
      ..close();
    canvas.drawPath(upper, paint);
    canvas.drawPath(lower, paint);
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _AppBrandMarkPainter oldDelegate) => false;
}

class _PlanningDetailsPanel extends StatelessWidget {
  const _PlanningDetailsPanel({
    required this.record,
    required this.examTypes,
    required this.loading,
    required this.error,
    required this.launchParameters,
    required this.selectedExamId,
    required this.saving,
    required this.saveError,
    required this.onSelectExamType,
    required this.onSaveExamType,
  });

  final PlanningRecord? record;
  final List<PlanningExamType> examTypes;
  final bool loading;
  final String? error;
  final LaunchParameters launchParameters;
  final int? selectedExamId;
  final bool saving;
  final String? saveError;
  final ValueChanged<int> onSelectExamType;
  final VoidCallback onSaveExamType;

  @override
  Widget build(BuildContext context) {
    if (loading && record == null) {
      return const Card(
        child: Center(child: Padding(
          padding: EdgeInsets.all(32),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            CircularProgressIndicator(),
            SizedBox(height: 14),
            Text('Загружаем запись, пациента и доступные виды направления...'),
          ]),
        )),
      );
    }
    if (record == null) {
      return Card(
        child: Center(child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.event_note_outlined, size: 42, color: Color(0xFF8793A1)),
            const SizedBox(height: 12),
            const Text('Контекст записи на приём', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
            const SizedBox(height: 8),
            Text(error ?? 'Ожидание параметров запуска Медиалога.', textAlign: TextAlign.center),
            const SizedBox(height: 18),
            if (launchParameters.showLaunchParameters)
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                title: const Text('Параметры запуска Медиалога'),
                subtitle: Text('${launchParameters.items.length} параметров'),
                children: launchParameters.items.map((item) => ListTile(
                  dense: true,
                  title: SelectableText(item.raw,
                    style: const TextStyle(fontFamily: 'Consolas', fontSize: 12)),
                )).toList(growable: false),
              ),
          ]),
        )),
      );
    }

    final currentTypeIsAvailable = examTypes.any((item) => item.id == record!.selectedExamId);
    final selectedTypeIsAvailable = examTypes.any((item) => item.id == selectedExamId);
    final hasChanges = selectedExamId != null &&
        (selectedExamId != record!.selectedExamId ||
            selectedExamId != record!.planningExamId);
    final hasSingleReferral = record!.referralCount == 1 && record!.referralId != null;
    return Card(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(22),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(children: [
              const Expanded(child: Text('Запись на приём', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700))),
              Text('№ ${record!.id}', style: const TextStyle(color: Color(0xFF687586), fontFamily: 'Consolas')),
            ]),
            const SizedBox(height: 16),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  flex: 5,
                  child: SizedBox(
                    height: 240,
                    child: _PlanningSection(
                      title: 'Пациент',
                      icon: Icons.person_outline,
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(record!.patientName, style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w700)),
                        const SizedBox(height: 8),
                        _PlanningTextField(label: 'ЭМК', value: record!.patientId?.toString() ?? 'не указан'),
                        _PlanningTextField(label: 'Дата рождения', value: formatPlanningDate(record!.patientBirthDate)),
                        _PlanningTextField(label: 'Телефон', value: record!.patientPhone.isEmpty ? 'Не указан' : record!.patientPhone),
                      ]),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  flex: 7,
                  child: SizedBox(
                    height: 240,
                    child: _PlanningSection(
                      title: 'Дата и параметры посещения',
                      icon: Icons.calendar_month_outlined,
                      child: Wrap(
                        spacing: 18,
                        runSpacing: 16,
                        children: [
                          _PlanningValue(label: 'Дата посещения', value: formatPlanningDate(record!.visitDate)),
                          _PlanningValue(label: 'Время', value: formatPlanningTime(record!.visitTime)),
                          _PlanningValue(label: 'Длительность', value: record!.durationText.isNotEmpty
                              ? record!.durationText
                              : (record!.duration == null ? 'Не указана' : '${record!.duration} мин.')),
                          _PlanningValue(label: 'Участник расписания', value: record!.subjectName.isEmpty
                              ? 'ID ${record!.subjectId ?? 'не указан'}' : record!.subjectName),
                          _PlanningValue(label: 'Прибытие пациента', value: record!.patientArrived == null
                              ? 'Не указано' : (record!.patientArrived! ? 'Отмечено' : 'Не отмечено')),
                          _PlanningValue(label: 'Статус записи', value: record!.cancelled == null
                              ? 'Не указан' : (record!.cancelled! ? 'Отменена' : 'Активна')),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            _PlanningSection(
              title: 'Информация о записи',
              icon: Icons.description_outlined,
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                _PlanningTextField(label: 'Назначение / мотив', value: record!.reason),
                _PlanningTextField(label: 'Комментарий', value: record!.comment),
                Row(
                  children: [
                    Expanded(
                      child: _PlanningTextField(
                        label: 'Создана',
                        value: formatPlanningDateTime(record!.createdAt),
                      ),
                    ),
                    const SizedBox(width: 18),
                    Expanded(
                      child: _PlanningTextField(
                        label: 'Создал',
                        value: record!.createdBy,
                      ),
                    ),
                  ],
                ),
              ]),
            ),
            const SizedBox(height: 12),
            _PlanningSection(
              title: 'Вид направления в документе',
              icon: Icons.medical_services_outlined,
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: const Color(0xFFEAF3FC),
                    borderRadius: BorderRadius.circular(9),
                    border: Border.all(color: const Color(0xFFB8D3EC)),
                  ),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    const Text('Сейчас выбран', style: TextStyle(color: Color(0xFF526B83), fontSize: 12)),
                    const SizedBox(height: 4),
                    Text(record!.selectedExamId == null
                        ? 'Вид направления не назначен'
                        : (record!.selectedExamName.isEmpty
                            ? 'Название вида направления не найдено'
                            : record!.selectedExamName),
                      style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
                    if (record!.selectedExamId != null)
                      Text('PL_EXAM_ID: ${record!.selectedExamId}',
                        style: const TextStyle(color: Color(0xFF526B83), fontSize: 12)),
                  ]),
                ),
                if (!hasSingleReferral)
                  Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: Text(
                      record!.referralCount == 0
                          ? 'У этой записи не найден связанный документ PATDIREC. Сохранение недоступно.'
                          : 'Найдено несколько документов PATDIREC для одной записи. Сохранение недоступно во избежание изменения не того документа.',
                      style: const TextStyle(color: Color(0xFFB42318), fontSize: 12),
                    ),
                  ),
                if (record!.planningExamId != record!.selectedExamId)
                  const Padding(
                    padding: EdgeInsets.only(top: 8),
                    child: Text('Вид в документе и записи расписания сейчас различается. При сохранении оба значения будут приведены к выбранному.',
                      style: TextStyle(color: Color(0xFF9A6700), fontSize: 12)),
                  ),
                const SizedBox(height: 16),
                Row(children: [
                  const Expanded(child: Text('Доступные для этого расписания', style: TextStyle(fontWeight: FontWeight.w700))),
                  Text('${examTypes.length}', style: const TextStyle(color: Color(0xFF687586))),
                ]),
                const SizedBox(height: 8),
                if (examTypes.isEmpty)
                  const Text('Для участника расписания не найдено доступных видов направления.',
                    style: TextStyle(color: Color(0xFF687586)))
                else
                  ...examTypes.map((type) {
                    final selected = type.id == selectedExamId;
                    return Container(
                      margin: const EdgeInsets.only(bottom: 6),
                      decoration: BoxDecoration(
                        color: selected ? const Color(0xFFE8F6EE) : const Color(0xFFF6F8FA),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: selected
                            ? const Color(0xFFB8E2C8) : const Color(0xFFE5EAF0)),
                      ),
                      child: ListTile(
                        dense: true,
                        onTap: saving ? null : () => onSelectExamType(type.id),
                        leading: Icon(
                          selectedExamId == type.id
                              ? Icons.radio_button_checked
                              : Icons.radio_button_unchecked,
                          color: selectedExamId == type.id
                              ? const Color(0xFF26845B)
                              : const Color(0xFF8793A1),
                        ),
                        title: Text(type.name, style: TextStyle(
                          fontWeight: selectedExamId == type.id ? FontWeight.w700 : FontWeight.w500)),
                        subtitle: Text('ID: ${type.id}${type.duration.isEmpty ? '' : ' · Длительность: ${type.duration}'}'),
                        trailing: selectedExamId == type.id
                            ? const Text('Выбрано', style: TextStyle(
                                color: Color(0xFF176B43), fontWeight: FontWeight.w700))
                            : null,
                      ),
                    );
                  }),
                if (record!.selectedExamId != null && !currentTypeIsAvailable)
                  const Padding(
                    padding: EdgeInsets.only(top: 8),
                    child: Text('Текущий вид направления не входит в список доступных для этого участника. Выбери один из доступных вариантов.',
                      style: TextStyle(color: Color(0xFF9A6700), fontSize: 12)),
                  ),
                if (selectedExamId != null && !selectedTypeIsAvailable)
                  const Padding(
                    padding: EdgeInsets.only(top: 8),
                    child: Text('Выбранный вариант недоступен. Выбери вид направления из списка.',
                      style: TextStyle(color: Color(0xFFB42318), fontSize: 12)),
                  ),
                if (saveError != null) ...[
                  const SizedBox(height: 14),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: const Color(0xFFFFF1F0),
                      border: Border.all(color: const Color(0xFFE7A6A1)),
                      borderRadius: BorderRadius.circular(9),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(children: [
                          const Icon(Icons.error_outline, color: Color(0xFFB42318), size: 18),
                          const SizedBox(width: 8),
                          const Expanded(
                            child: Text('Ошибка сохранения', style: TextStyle(
                              color: Color(0xFFB42318), fontWeight: FontWeight.w700)),
                          ),
                          TextButton.icon(
                            onPressed: () => Clipboard.setData(ClipboardData(text: saveError!)),
                            icon: const Icon(Icons.copy, size: 16),
                            label: const Text('Копировать'),
                          ),
                        ]),
                        const SizedBox(height: 6),
                        SelectableText(
                          saveError!,
                          style: const TextStyle(
                            fontFamily: 'Consolas',
                            fontSize: 12,
                            color: Color(0xFF7A271A),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 18),
                Align(
                  alignment: Alignment.centerRight,
                  child: FilledButton.icon(
                    onPressed: hasSingleReferral && hasChanges && selectedTypeIsAvailable && !saving
                        ? onSaveExamType
                        : null,
                    icon: saving
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.save_outlined),
                    label: Text(saving ? 'Сохранение…' : 'Сохранить и закрыть'),
                  ),
                ),
              ]),
            ),
            const SizedBox(height: 8),
            const Text('Перед изменением сохраняются полные копии строк PATDIREC и PLANNING. Обе записи обновляются одной транзакцией.',
              style: TextStyle(color: Color(0xFF7B8794), fontSize: 11)),
            const SizedBox(height: 8),
            if (launchParameters.showLaunchParameters)
              ExpansionTile(
              tilePadding: EdgeInsets.zero,
              title: const Text('Параметры запуска Медиалога'),
              subtitle: Text('${launchParameters.items.length} параметров'),
              children: launchParameters.items.map((item) => ListTile(
                dense: true,
                title: SelectableText(item.raw, style: const TextStyle(fontFamily: 'Consolas', fontSize: 12)),
              )).toList(growable: false),
            ),
          ],
        ),
      ),
    );
  }
}

class _PlanningSection extends StatelessWidget {
  const _PlanningSection({required this.title, required this.icon, required this.child});
  final String title;
  final IconData icon;
  final Widget child;

  @override
  Widget build(BuildContext context) => Container(
    width: double.infinity,
    padding: const EdgeInsets.all(16),
    decoration: BoxDecoration(
      border: Border.all(color: const Color(0xFFE5EAF0)),
      borderRadius: BorderRadius.circular(10),
    ),
    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        Icon(icon, size: 18, color: const Color(0xFF1769AA)),
        const SizedBox(width: 8),
        Text(title, style: const TextStyle(fontWeight: FontWeight.w700)),
      ]),
      const SizedBox(height: 12),
      child,
    ]),
  );
}

class _PlanningValue extends StatelessWidget {
  const _PlanningValue({required this.label, required this.value});
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: 190,
    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(label, style: const TextStyle(color: Color(0xFF687586), fontSize: 11)),
      const SizedBox(height: 3),
      Text(value, style: const TextStyle(fontWeight: FontWeight.w600)),
    ]),
  );
}

class _PlanningTextField extends StatelessWidget {
  const _PlanningTextField({required this.label, required this.value});
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    if (value.trim().isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(label, style: const TextStyle(color: Color(0xFF687586), fontSize: 11)),
        const SizedBox(height: 3),
        SelectableText(value),
      ]),
    );
  }
}

class _StatusCard extends StatelessWidget {
  const _StatusCard({required this.title, required this.content, required this.icon, required this.color});
  final String title;
  final String content;
  final IconData icon;
  final Color color;

  @override
  Widget build(BuildContext context) => Card(
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(icon, color: color),
        const SizedBox(width: 12),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title, style: TextStyle(fontWeight: FontWeight.w700, color: color)),
          const SizedBox(height: 6),
          SelectableText(content, style: const TextStyle(fontFamily: 'Consolas', fontSize: 12)),
        ])),
      ]),
    ),
  );
}

class _ConnectionSettingsDialog extends StatefulWidget {
  const _ConnectionSettingsDialog({required this.parameters});
  final LaunchParameters parameters;

  @override
  State<_ConnectionSettingsDialog> createState() => _ConnectionSettingsDialogState();
}

class _ConnectionSettingsDialogState extends State<_ConnectionSettingsDialog> {
  late final TextEditingController _server = TextEditingController(text: widget.parameters.server ?? '');
  late final TextEditingController _database = TextEditingController(text: widget.parameters.database ?? '');
  final _port = TextEditingController(text: '1433');
  final _username = TextEditingController();
  final _password = TextEditingController();
  SqlServerAuthentication _authentication = SqlServerAuthentication.windowsCurrent;
  bool _encrypt = false;
  bool _trustCertificate = true;
  bool _useManagedNetworking = false;
  bool _allowLegacyTlsLogin = false;
  bool _allowLegacyTds42 = false;
  bool _loadingSettings = true;

  @override
  void initState() {
    super.initState();
    unawaited(_loadSavedSettings());
  }

  String get _settingsFilePath {
    final root = Platform.environment['APPDATA'] ??
        Platform.environment['LOCALAPPDATA'] ??
        Directory.systemTemp.path;
    return [
      root,
      'Medialog',
      'PlanningTypeSwitcher',
      'connection-settings.json',
    ].join(Platform.pathSeparator);
  }

  Future<void> _loadSavedSettings() async {
    try {
      final file = File(_settingsFilePath);
      if (!await file.exists() || !mounted) return;
      final decoded = jsonDecode(await file.readAsString());
      if (!mounted || decoded is! Map<String, dynamic>) return;

      if (widget.parameters.server?.isNotEmpty != true) {
        _server.text = decoded['server'] is String ? decoded['server'] as String : _server.text;
      }
      if (widget.parameters.database?.isNotEmpty != true) {
        _database.text = decoded['database'] is String ? decoded['database'] as String : _database.text;
      }
      _port.text = decoded['port']?.toString() ?? _port.text;
      _username.text = decoded['username'] is String ? decoded['username'] as String : '';
      final protectedPassword = decoded['passwordProtected'];
      if (protectedPassword is String && protectedPassword.isNotEmpty) {
        final bridge = await SqlServerBridgeClient.start();
        try { _password.text = await bridge.unprotectSecret(protectedPassword); }
        finally { await bridge.close(); }
      }
      _authentication = decoded['authentication'] == 'sqlServer'
          ? SqlServerAuthentication.sqlServer
          : SqlServerAuthentication.windowsCurrent;
      _encrypt = decoded['encrypt'] == true;
      _trustCertificate = decoded['trustServerCertificate'] != false;
      _useManagedNetworking = decoded['useManagedNetworkingOnWindows'] == true;
      _allowLegacyTlsLogin = decoded['allowLegacyTlsLogin'] == true;
      _allowLegacyTds42 = decoded['allowLegacyTds42'] == true;
      if (_encrypt || !_trustCertificate) {
        _allowLegacyTlsLogin = false;
        _allowLegacyTds42 = false;
      }
    } catch (_) {
      // A damaged or inaccessible preference file must not block connection setup.
    } finally {
      if (mounted) setState(() => _loadingSettings = false);
    }
  }

  Future<void> _saveSettings() async {
    final file = File(_settingsFilePath);
    await file.parent.create(recursive: true);
    var protectedPassword = '';
    if (_authentication == SqlServerAuthentication.sqlServer && _password.text.isNotEmpty) {
      final bridge = await SqlServerBridgeClient.start();
      try { protectedPassword = await bridge.protectSecret(_password.text); }
      finally { await bridge.close(); }
    }
    await file.writeAsString(jsonEncode({
      'server': _server.text.trim(),
      'port': int.tryParse(_port.text.trim()) ?? 1433,
      'database': _database.text.trim(),
      'authentication': _authentication.name,
      'username': _username.text,
      'passwordProtected': protectedPassword,
      'encrypt': _encrypt,
      'trustServerCertificate': _trustCertificate,
      'useManagedNetworkingOnWindows': _useManagedNetworking,
      'allowLegacyTlsLogin': _allowLegacyTlsLogin,
      'allowLegacyTds42': _allowLegacyTds42,
    }));
  }

  @override
  void dispose() {
    _server.dispose(); _database.dispose(); _port.dispose(); _username.dispose(); _password.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final port = int.tryParse(_port.text.trim());
    if (_server.text.trim().isEmpty || _database.text.trim().isEmpty || port == null || port < 1 || port > 65535) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Проверь сервер, базу данных и TCP-порт.')));
      return;
    }
    if (_authentication == SqlServerAuthentication.sqlServer && _username.text.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Укажи SQL-логин. Параметр user из запуска для этого не используется.')));
      return;
    }
    try {
      await _saveSettings();
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось сохранить настройки: $error')),
        );
      }
    }
    if (!mounted) return;
    Navigator.pop(context, SqlServerSettings(
      host: _server.text.trim(), database: _database.text.trim(), port: port,
      authentication: _authentication, username: _username.text, password: _password.text,
      encrypt: _encrypt, trustServerCertificate: _trustCertificate,
      useManagedNetworkingOnWindows: _useManagedNetworking,
      allowLegacyTlsLogin: _allowLegacyTlsLogin,
      allowLegacyTds42: _allowLegacyTds42,
    ));
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Подключение к SQL Server'),
    content: SizedBox(
      width: 440,
      child: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
        TextField(controller: _server, decoration: const InputDecoration(labelText: 'Сервер', prefixIcon: Icon(Icons.dns_outlined))),
        const SizedBox(height: 12),
        Row(children: [
          Expanded(child: TextField(controller: _port, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'TCP-порт'))),
          const SizedBox(width: 12),
          Expanded(child: TextField(controller: _database, decoration: const InputDecoration(labelText: 'База данных'))),
        ]),
        const SizedBox(height: 14),
        DropdownButtonFormField<SqlServerAuthentication>(
          initialValue: _authentication,
          decoration: const InputDecoration(labelText: 'Способ SQL-аутентификации'),
          items: const [
            DropdownMenuItem(value: SqlServerAuthentication.windowsCurrent, child: Text('Текущая учётная запись Windows')),
            DropdownMenuItem(value: SqlServerAuthentication.sqlServer, child: Text('SQL Server Authentication')),
          ],
          onChanged: (value) => setState(() => _authentication = value ?? SqlServerAuthentication.windowsCurrent),
        ),
        if (_authentication == SqlServerAuthentication.sqlServer) ...[
          const SizedBox(height: 12),
          TextField(controller: _username, decoration: const InputDecoration(labelText: 'SQL-логин')),
          const SizedBox(height: 12),
          TextField(controller: _password, obscureText: true, decoration: const InputDecoration(labelText: 'SQL-пароль', helperText: 'Пароль хранится в зашифрованном виде средствами Windows DPAPI.')),
        ],
        const Divider(height: 28),
        SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('Шифрование соединения'), value: _encrypt, onChanged: (value) => setState(() { _encrypt = value; if (value) { _allowLegacyTlsLogin = false; _allowLegacyTds42 = false; } })),
        SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('Доверять сертификату сервера'), value: _trustCertificate, onChanged: (value) => setState(() { _trustCertificate = value; if (!value) { _allowLegacyTlsLogin = false; _allowLegacyTds42 = false; } })),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Альтернативный сетевой механизм (Managed SNI)'),
          subtitle: const Text('Переключает сетевую реализацию Microsoft.Data.SqlClient. Не включает TLS 1.0/1.1.', style: TextStyle(fontSize: 11)),
          value: _useManagedNetworking,
          onChanged: (value) => setState(() => _useManagedNetworking = value),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Разрешить TLS 1.0 для FreeTDS'),
          subtitle: const Text('Разрешает TLS 1.0 и снижает уровень криптографической политики OpenSSL в FreeTDS. По умолчанию выключено.', style: TextStyle(fontSize: 11)),
          value: _allowLegacyTlsLogin,
          onChanged: (_encrypt || !_trustCertificate) ? null : (value) => setState(() => _allowLegacyTlsLogin = value),
        ),
        if (_allowLegacyTlsLogin)
          const Padding(
            padding: EdgeInsets.only(bottom: 8),
            child: Text(
              'ВНИМАНИЕ: ослабляется TLS negotiation. Если сервер принудительно шифрует сессию, она также может использовать устаревший TLS. Включай только для старых серверов.',
              style: TextStyle(color: Color(0xFFB42318), fontSize: 11, fontWeight: FontWeight.w600),
            ),
          ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Разрешить устаревший TDS 4.2'),
          subtitle: const Text('Резервная попытка для SQL Server 6.x. В этом протоколе login не защищён TLS, а современные типы данных недоступны. По умолчанию выключено.', style: TextStyle(fontSize: 11)),
          value: _allowLegacyTds42,
          onChanged: (_encrypt || !_trustCertificate) ? null : (value) => setState(() => _allowLegacyTds42 = value),
        ),
        if (_allowLegacyTds42)
          const Padding(
            padding: EdgeInsets.only(bottom: 8),
            child: Text(
              'ВНИМАНИЕ: TDS 4.2 не поддерживает TLS. Логин и данные не защищены транспортным шифрованием. Не используй через недоверенные сети.',
              style: TextStyle(color: Color(0xFFB42318), fontSize: 11, fontWeight: FontWeight.w600),
            ),
          ),
        const SizedBox(height: 8),
        const Text('Параметр user из Automedi является логином пользователя приложения, а не SQL-логином.', style: TextStyle(color: Color(0xFF687586), fontSize: 12)),
      ])),
    ),
    actions: [
      TextButton(onPressed: _loadingSettings ? null : () => Navigator.pop(context), child: const Text('Отмена')),
      FilledButton(onPressed: _loadingSettings ? null : _submit, child: const Text('Подключиться')),
    ],
  );
}
