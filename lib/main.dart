import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

import 'src/database/sql_server_bridge_client.dart';
import 'src/database/sql_server_settings.dart';
import 'src/launch/launch_parameters.dart';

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
  SqlServerBridgeClient? _bridge;
  String? _serverInfo;
  String? _connectionError;
  bool _connecting = false;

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
    } catch (error) {
      await bridge?.close();
      if (mounted) setState(() => _connectionError = error.toString());
    } finally {
      if (mounted) setState(() => _connecting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final parameters = widget.parameters;
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1000),
            child: Padding(
              padding: const EdgeInsets.all(28),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(children: [
                    Container(
                      width: 44, height: 44,
                      decoration: BoxDecoration(color: const Color(0xFFE5F0FA), borderRadius: BorderRadius.circular(12)),
                      child: const Icon(Icons.swap_horiz_rounded, color: Color(0xFF1769AA), size: 26),
                    ),
                    const SizedBox(width: 14),
                    const Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text('Planning Type Switcher', style: TextStyle(fontSize: 21, fontWeight: FontWeight.w700)),
                      SizedBox(height: 3),
                      Text('Параметры запуска и подключение к SQL Server', style: TextStyle(color: Color(0xFF687586), fontSize: 13)),
                    ])),
                    if (parameters.medialogUser?.isNotEmpty == true)
                      Padding(
                        padding: const EdgeInsets.only(right: 12),
                        child: Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                          const Text('Пользователь Медиалога', style: TextStyle(color: Color(0xFF687586), fontSize: 11)),
                          Text(parameters.medialogUser!, style: const TextStyle(fontWeight: FontWeight.w600)),
                        ]),
                      ),
                    if (_serverInfo != null)
                      const Padding(
                        padding: EdgeInsets.only(right: 10),
                        child: Tooltip(
                          message: 'Подключено к SQL Server',
                          child: SizedBox(
                            width: 10, height: 10,
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                color: Color(0xFFFFC533),
                                shape: BoxShape.circle,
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
                  ]),
                  const SizedBox(height: 28),
                  if (_connecting) const LinearProgressIndicator(),
                  if (_serverInfo != null) _StatusCard(title: 'Подключение установлено', content: _serverInfo!, icon: Icons.check_circle_outline, color: const Color(0xFF24764D)),
                  if (_connectionError != null) _StatusCard(title: 'Ошибка подключения', content: _connectionError!, icon: Icons.error_outline, color: const Color(0xFFB42318)),
                  Expanded(
                    child: Card(
                      child: Padding(
                        padding: const EdgeInsets.all(22),
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Row(children: [
                            const Expanded(child: Text('Все параметры командной строки', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700))),
                            Text('${parameters.items.length}', style: const TextStyle(color: Color(0xFF687586))),
                          ]),
                          const SizedBox(height: 6),
                          const Text('Порядок, повторяющиеся ключи и исходное содержимое аргументов сохраняются.', style: TextStyle(color: Color(0xFF687586), fontSize: 12)),
                          const SizedBox(height: 18),
                          Expanded(
                            child: parameters.items.isEmpty
                              ? const Center(child: Text('Приложение запущено без аргументов.', style: TextStyle(color: Color(0xFF687586))))
                              : ListView.builder(
                                  itemCount: parameters.items.length,
                                  itemBuilder: (context, index) {
                                    final item = parameters.items[index];
                                    final active = item.isPlanningParameter;
                                    return Container(
                                      margin: const EdgeInsets.only(bottom: 7),
                                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                                      decoration: BoxDecoration(
                                        color: active ? const Color(0xFFE8F6EE) : const Color(0xFFF6F8FA),
                                        borderRadius: BorderRadius.circular(8),
                                        border: Border.all(color: active ? const Color(0xFFB8E2C8) : const Color(0xFFE5EAF0)),
                                      ),
                                      child: Row(children: [
                                        SizedBox(width: 32, child: Text('${index + 1}.', style: const TextStyle(color: Color(0xFF8793A1), fontFamily: 'Consolas', fontSize: 12))),
                                        Expanded(child: SelectableText(item.raw, style: TextStyle(
                                          color: active ? const Color(0xFF176B43) : const Color(0xFF263445),
                                          fontWeight: active ? FontWeight.w700 : FontWeight.w400,
                                          fontFamily: 'Consolas', fontSize: 13,
                                        ))),
                                        if (active) const Icon(Icons.check_circle, size: 16, color: Color(0xFF26845B)),
                                      ]),
                                    );
                                  },
                                ),
                          ),
                        ]),
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  const Text('Изменение записей расписания пока отключено. Подключение и диагностическое чтение выполняются через отдельный SQL Bridge.', textAlign: TextAlign.center, style: TextStyle(color: Color(0xFF7B8794), fontSize: 11)),
                ],
              ),
            ),
          ),
        ),
      ),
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
