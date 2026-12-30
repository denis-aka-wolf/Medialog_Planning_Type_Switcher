import 'package:flutter_test/flutter_test.dart';
import 'package:planning_type_switcher/src/launch/launch_parameters.dart';

void main() {
  group('LaunchParameters.parse', () {
    test('retains argument order, duplicates and raw argument text', () {
      final parsed = LaunchParameters.parse([
        'user=ivanov',
        'AF_CURRENT_PLANNING=123',
        'user=petrov',
        'switch',
      ]);

      expect(parsed.items.map((item) => item.raw).toList(), [
        'user=ivanov',
        'AF_CURRENT_PLANNING=123',
        'user=petrov',
        'switch',
      ]);
      expect(parsed.items.map((item) => item.index).toList(), [0, 1, 2, 3]);
      expect(parsed.medialogUser, 'petrov');
      expect(parsed.items.last.hasValue, isFalse);
    });

    test('splits only at the first equals sign', () {
      final parsed = LaunchParameters.parse([
        'token=part-one=part-two',
      ]);

      expect(parsed.items.single.key, 'token');
      expect(parsed.items.single.value, 'part-one=part-two');
    });

    test('removes one matching pair of surrounding quotes', () {
      final parsed = LaunchParameters.parse([
        'ServerName="SQL SERVER 01"',
        "DataBase='Medialog Main'",
      ]);

      expect(parsed.server, 'SQL SERVER 01');
      expect(parsed.database, 'Medialog Main');
    });

    test('matches recognized planning keys case-insensitively', () {
      final parsed = LaunchParameters.parse([
        'af_current_planning=123',
        'AF_CURRENT_PLANNING_PATIENT=456',
      ]);

      expect(parsed.items.every((item) => item.isPlanningParameter), isTrue);
    });

    test('hides both diagnostic panels when display flags are absent', () {
      final parsed = LaunchParameters.parse([
        'AF_CURRENT_PLANNING=123',
      ]);

      expect(parsed.showDatabaseConnection, isFalse);
      expect(parsed.showLaunchParameters, isFalse);
    });

    test('enables each diagnostic panel independently', () {
      final databaseOnly = LaunchParameters.parse([
        'SHOW_DB_CONNECTION=true',
      ]);
      final parametersOnly = LaunchParameters.parse([
        'SHOW_LAUNCH_PARAMETERS=true',
      ]);

      expect(databaseOnly.showDatabaseConnection, isTrue);
      expect(databaseOnly.showLaunchParameters, isFalse);
      expect(parametersOnly.showDatabaseConnection, isFalse);
      expect(parametersOnly.showLaunchParameters, isTrue);
    });

    test('accepts documented true values case-insensitively', () {
      final parsed = LaunchParameters.parse([
        'SHOW_DB_CONNECTION=YES',
        'SHOW_LAUNCH_PARAMETERS=1',
      ]);

      expect(parsed.showDatabaseConnection, isTrue);
      expect(parsed.showLaunchParameters, isTrue);
    });

    test('uses the last occurrence of a repeated display flag', () {
      final parsed = LaunchParameters.parse([
        'SHOW_LAUNCH_PARAMETERS=true',
        'SHOW_LAUNCH_PARAMETERS=false',
      ]);

      expect(parsed.showLaunchParameters, isFalse);
    });
  });
}
