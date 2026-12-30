import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'sql_server_settings.dart';

abstract interface class SqlServerBridge {
  Future<void> beginTransaction();
  Future<void> commitTransaction();
  Future<void> rollbackTransaction();
  Future<List<Map<String, Object?>>> query(
    String sql, {
    Map<String, Object?> parameters = const {},
  });
}

class SqlServerBridgeClient implements SqlServerBridge {
  SqlServerBridgeClient._(this._process) {
    _process.stdout.transform(utf8.decoder).transform(const LineSplitter()).listen(
      _handleResponse,
      onError: _failPending,
      onDone: () => _failPending(StateError('SQL Bridge закрывает канал ответа.')),
    );
    _process.stderr.transform(utf8.decoder).listen(_stderr.write);
    unawaited(_process.exitCode.then((code) {
      if (!_closed) {
        _failPending(StateError(
          'SQL Bridge завершился с кодом $code. ${_stderr.toString()}',
        ));
      }
    }));
  }

  final Process _process;
  final StringBuffer _stderr = StringBuffer();
  final Map<int, Completer<Object?>> _pending = {};
  Future<void> _writeQueue = Future<void>.value();
  int _nextId = 1;
  bool _closed = false;

  static Future<SqlServerBridgeClient> start() async {
    if (!Platform.isWindows) {
      throw UnsupportedError('SQL Bridge поддерживается только в Windows.');
    }
    final directory = File(Platform.resolvedExecutable).parent;
    final executable = File('${directory.path}${Platform.pathSeparator}Medialog.SqlBridge.exe');
    if (!await executable.exists()) {
      throw StateError('Рядом с приложением не найден Medialog.SqlBridge.exe.');
    }
    final process = await Process.start(
      executable.path,
      const [],
      mode: ProcessStartMode.normal,
      runInShell: false,
      workingDirectory: directory.path,
    );
    final client = SqlServerBridgeClient._(process);
    try {
      await client._request('ping', const {});
      return client;
    } catch (_) {
      client._closed = true;
      process.kill();
      rethrow;
    }
  }

  Future<Map<String, Object?>> connect(SqlServerSettings settings) async {
    final result = await _request('connect', settings.toBridgeArguments());
    if (result is! Map) throw const FormatException('SQL Bridge вернул некорректный статус подключения.');
    return result.cast<String, Object?>();
  }

  Future<String> protectSecret(String value) async =>
      (await _request('protectSecret', {'value': value})).toString();

  Future<String> unprotectSecret(String value) async =>
      (await _request('unprotectSecret', {'value': value})).toString();

  @override
  Future<void> beginTransaction() async {
    await _request('beginTransaction', const {});
  }

  @override
  Future<void> commitTransaction() async {
    await _request('commitTransaction', const {});
  }

  @override
  Future<void> rollbackTransaction() async {
    await _request('rollbackTransaction', const {});
  }

  @override
  Future<List<Map<String, Object?>>> query(
    String sql, {
    Map<String, Object?> parameters = const {},
  }) async {
    final result = await _request('query', {
      'sql': sql,
      'parameters': parameters,
    });
    if (result is! List) throw const FormatException('SQL Bridge вернул не список строк.');
    return result.map((row) {
      if (row is! Map) throw const FormatException('SQL Bridge вернул некорректную строку.');
      return row.cast<String, Object?>();
    }).toList(growable: false);
  }

  Future<Object?> _request(String method, Map<String, Object?> args) async {
    if (_closed) throw StateError('SQL Bridge уже закрыт.');
    final id = _nextId++;
    final completer = Completer<Object?>();
    _pending[id] = completer;
    final write = _writeQueue.then((_) async {
      if (_closed) throw StateError('SQL Bridge уже закрыт.');
      _process.stdin.writeln(jsonEncode({'id': '$id', 'method': method, 'args': args}));
      await _process.stdin.flush();
    });
    _writeQueue = write.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    try {
      await write;
    } catch (error) {
      _pending.remove(id);
      throw StateError('Не удалось отправить запрос SQL Bridge: $error');
    }
    return completer.future;
  }

  void _handleResponse(String line) {
    try {
      final response = jsonDecode(line);
      if (response is! Map) return;
      final id = int.tryParse(response['id']?.toString() ?? '');
      if (id == null) return;
      final completer = _pending.remove(id);
      if (completer == null || completer.isCompleted) return;
      if (response['ok'] == true) {
        completer.complete(response['result']);
      } else {
        completer.completeError(StateError(
          response['error']?.toString() ?? 'Неизвестная ошибка SQL Bridge.',
        ));
      }
    } catch (error) {
      _failPending(StateError('Некорректный ответ SQL Bridge: $error'));
    }
  }

  void _failPending(Object error) {
    for (final item in _pending.values) {
      if (!item.isCompleted) item.completeError(error);
    }
    _pending.clear();
  }

  Future<void> close() async {
    if (_closed) return;
    try {
      await _request('shutdown', const {});
    } finally {
      _closed = true;
      await _process.stdin.close();
      _process.kill();
    }
  }
}
