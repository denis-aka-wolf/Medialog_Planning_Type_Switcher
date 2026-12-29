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
      expect(settings.toBridgeArguments()['allowLegacyTlsLogin'], isFalse);
    });

    test('explicit opt-in is passed to the SQL Bridge', () {
      const settings = SqlServerSettings(
        host: 'sql.example.test',
        database: 'Medialog',
        allowLegacyTlsLogin: true,
      );

      expect(settings.toBridgeArguments()['allowLegacyTlsLogin'], isTrue);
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
