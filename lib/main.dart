import 'package:flutter/material.dart';

void main(List<String> arguments) {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(PlanningTypeSwitcherApp(
    launchArguments: List<String>.unmodifiable(arguments),
  ));
}

class PlanningTypeSwitcherApp extends StatelessWidget {
  const PlanningTypeSwitcherApp({
    required this.launchArguments,
    super.key,
  });

  final List<String> launchArguments;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Medialog Planning Type Switcher',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF1769AA),
          brightness: Brightness.light,
        ),
        scaffoldBackgroundColor: const Color(0xFFF4F6F9),
        cardTheme: const CardThemeData(
          elevation: 0,
          color: Colors.white,
          margin: EdgeInsets.zero,
        ),
      ),
      home: LaunchArgumentsPage(arguments: launchArguments),
    );
  }
}

class LaunchArgumentsPage extends StatelessWidget {
  const LaunchArgumentsPage({
    required this.arguments,
    super.key,
  });

  final List<String> arguments;

  static const _requiredKeys = <String>[
    'AF_CURRENT_PLANNING',
    'AF_CURRENT_PLANNING_DATE',
    'AF_CURRENT_PLANNING_PATIENT',
  ];

  Map<String, String> get _parsedArguments {
    final result = <String, String>{};
    for (final argument in arguments) {
      final separator = argument.indexOf('=');
      if (separator <= 0) continue;
      final key = argument.substring(0, separator).trim();
      final value = argument.substring(separator + 1).trim();
      if (key.isNotEmpty) result[key] = value;
    }
    return result;
  }

  @override
  Widget build(BuildContext context) {
    final parsed = _parsedArguments;

    return Scaffold(
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 980),
            child: Padding(
              padding: const EdgeInsets.all(28),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Container(
                        width: 44,
                        height: 44,
                        decoration: BoxDecoration(
                          color: const Color(0xFFE5F0FA),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: const Icon(
                          Icons.swap_horiz_rounded,
                          color: Color(0xFF1769AA),
                          size: 26,
                        ),
                      ),
                      const SizedBox(width: 14),
                      const Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Planning Type Switcher',
                              style: TextStyle(
                                fontSize: 21,
                                fontWeight: FontWeight.w700,
                                letterSpacing: -0.4,
                              ),
                            ),
                            SizedBox(height: 3),
                            Text(
                              'Проверка параметров запуска',
                              style: TextStyle(
                                color: Color(0xFF687586),
                                fontSize: 13,
                              ),
                            ),
                          ],
                        ),
                      ),
                      IconButton.filledTonal(
                        tooltip: 'Настройки подключения',
                        onPressed: () => _showConnectionSettings(context),
                        icon: const Icon(Icons.settings_outlined),
                      ),
                    ],
                  ),
                  const SizedBox(height: 30),
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(22),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'Контекст запуска',
                            style: TextStyle(
                              fontSize: 17,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 6),
                          const Text(
                            'Значения, полученные приложением при запуске.',
                            style: TextStyle(color: Color(0xFF687586)),
                          ),
                          const SizedBox(height: 20),
                          for (final key in _requiredKeys)
                            _ArgumentRow(
                              name: key,
                              value: parsed[key],
                              requiredArgument: true,
                            ),
                          const Divider(height: 28),
                          Row(
                            children: [
                              const Expanded(
                                child: Text(
                                  'Все аргументы командной строки',
                                  style: TextStyle(
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                              Text(
                                '${arguments.length}',
                                style: const TextStyle(
                                  color: Color(0xFF687586),
                                  fontFeatures: [FontFeature.tabularFigures()],
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          if (arguments.isEmpty)
                            const _EmptyArguments()
                          else
                            ...arguments.asMap().entries.map(
                                  (entry) => Padding(
                                    padding: const EdgeInsets.only(bottom: 8),
                                    child: SelectableText(
                                      '${entry.key + 1}. ${entry.value}',
                                      style: const TextStyle(
                                        fontFamily: 'Consolas',
                                        fontSize: 13,
                                      ),
                                    ),
                                  ),
                                ),
                        ],
                      ),
                    ),
                  ),
                  const Spacer(),
                  const Text(
                    'Тестовая сборка. Подключение к базе данных и изменение записей отключены.',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: Color(0xFF7B8794),
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _showConnectionSettings(BuildContext context) {
    return showDialog<void>(
      context: context,
      builder: (context) => const _ConnectionSettingsDialog(),
    );
  }
}

class _ArgumentRow extends StatelessWidget {
  const _ArgumentRow({
    required this.name,
    required this.value,
    required this.requiredArgument,
  });

  final String name;
  final String? value;
  final bool requiredArgument;

  @override
  Widget build(BuildContext context) {
    final hasValue = value != null && value!.isNotEmpty;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            flex: 5,
            child: Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                name,
                style: const TextStyle(
                  fontFamily: 'Consolas',
                  fontSize: 12,
                  color: Color(0xFF526173),
                ),
              ),
            ),
          ),
          Expanded(
            flex: 4,
            child: Row(
              children: [
                Expanded(
                  child: SelectableText(
                    hasValue ? value! : 'Не передан',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: hasValue
                          ? const Color(0xFF202B38)
                          : const Color(0xFFB54747),
                    ),
                  ),
                ),
                Icon(
                  hasValue ? Icons.check_circle_outline : Icons.error_outline,
                  size: 17,
                  color: hasValue
                      ? const Color(0xFF26845B)
                      : const Color(0xFFB54747),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _EmptyArguments extends StatelessWidget {
  const _EmptyArguments();

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: const Color(0xFFF6F8FA),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0xFFE5EAF0)),
      ),
      child: const Text(
        'Приложение запущено без аргументов.',
        style: TextStyle(color: Color(0xFF687586), fontSize: 13),
      ),
    );
  }
}

class _ConnectionSettingsDialog extends StatefulWidget {
  const _ConnectionSettingsDialog();

  @override
  State<_ConnectionSettingsDialog> createState() =>
      _ConnectionSettingsDialogState();
}

class _ConnectionSettingsDialogState
    extends State<_ConnectionSettingsDialog> {
  final _serverController = TextEditingController();
  final _portController = TextEditingController(text: '1433');
  final _databaseController = TextEditingController();
  final _usernameController = TextEditingController();
  final _passwordController = TextEditingController();
  bool _sqlAuthentication = true;
  bool _encrypt = false;
  bool _trustServerCertificate = true;

  @override
  void dispose() {
    _serverController.dispose();
    _portController.dispose();
    _databaseController.dispose();
    _usernameController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Row(
        children: [
          Icon(Icons.storage_outlined, color: Color(0xFF1769AA)),
          SizedBox(width: 10),
          Text('Подключение к базе данных'),
        ],
      ),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: _serverController,
                decoration: const InputDecoration(
                  labelText: 'Сервер',
                  hintText: 'Например, MEDIALOG',
                  prefixIcon: Icon(Icons.dns_outlined),
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _portController,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(labelText: 'TCP-порт'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: TextField(
                      controller: _databaseController,
                      decoration: const InputDecoration(labelText: 'База данных'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Авторизация SQL Server'),
                value: _sqlAuthentication,
                onChanged: (value) => setState(() => _sqlAuthentication = value),
              ),
              if (_sqlAuthentication) ...[
                const SizedBox(height: 8),
                TextField(
                  controller: _usernameController,
                  decoration: const InputDecoration(labelText: 'Пользователь'),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _passwordController,
                  obscureText: true,
                  decoration: const InputDecoration(labelText: 'Пароль'),
                ),
              ],
              const Divider(height: 28),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Шифрование соединения'),
                value: _encrypt,
                onChanged: (value) => setState(() => _encrypt = value),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Доверять сертификату сервера'),
                value: _trustServerCertificate,
                onChanged: (value) =>
                    setState(() => _trustServerCertificate = value),
              ),
              const SizedBox(height: 8),
              const Text(
                'Это окно пока демонстрационное: параметры не сохраняются, '
                'проверка соединения ещё не подключена.',
                style: TextStyle(
                  color: Color(0xFF7B8794),
                  fontSize: 12,
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Закрыть'),
        ),
      ],
    );
  }
}
