import 'package:flutter_test/flutter_test.dart';
import 'package:planning_type_switcher/src/database/sql_server_settings.dart';

void main() {
  group('SqlServerSettings legacy TLS policy', () {
    test('legacy TLS login fallback is disabled by default', () {
      const settings = SqlServerSettings(
        host: 'sql.example.test',
        database: 'Medialog',
      );

      expect(settings.allowLegacyTlsLogin, isFalse);
      expect(settings.allowLegacyTds42, isFalse);
      expect(settings.toBridgeArguments()['allowLegacyTlsLogin'], isFalse);
      expect(settings.toBridgeArguments()['allowLegacyTds42'], isFalse);
    });

    test('explicit opt-in is passed to the SQL Bridge', () {
      const settings = SqlServerSettings(
        host: 'sql.example.test',
        database: 'Medialog',
        allowLegacyTlsLogin: true,
      );

      expect(settings.toBridgeArguments()['allowLegacyTlsLogin'], isTrue);
    });

    test('TDS 4.2 requires its own explicit opt-in', () {
      const settings = SqlServerSettings(
        host: 'sql.example.test',
        database: 'Medialog',
        allowLegacyTds42: true,
      );

      expect(settings.toBridgeArguments()['allowLegacyTds42'], isTrue);
      expect(settings.toBridgeArguments()['allowLegacyTlsLogin'], isFalse);
    });

    test('managed SNI and legacy TLS remain independent settings', () {
      const settings = SqlServerSettings(
        host: 'sql.example.test',
        database: 'Medialog',
        useManagedNetworkingOnWindows: true,
        allowLegacyTlsLogin: false,
      );

      final args = settings.toBridgeArguments();
      expect(args['useManagedNetworkingOnWindows'], isTrue);
      expect(args['allowLegacyTlsLogin'], isFalse);
    });
  });
}
