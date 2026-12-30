class LaunchParameter {
  const LaunchParameter({
    required this.index,
    required this.raw,
    required this.key,
    required this.value,
    required this.hasValue,
  });

  final int index;
  final String raw;
  final String key;
  final String value;
  final bool hasValue;

  bool get isPlanningParameter => const {
    'AF_CURRENT_PLANNING',
    'AF_CURRENT_PLANNING_DATE',
    'AF_CURRENT_PLANNING_PATIENT',
  }.contains(key.toUpperCase());
}

class LaunchParameters {
  LaunchParameters._(this.items);

  final List<LaunchParameter> items;

  factory LaunchParameters.parse(List<String> arguments) {
    final result = <LaunchParameter>[];
    for (var index = 0; index < arguments.length; index++) {
      final raw = arguments[index];
      final separator = raw.indexOf('=');
      final hasValue = separator >= 0;
      final key = (hasValue ? raw.substring(0, separator) : raw).trim();
      var value = hasValue ? raw.substring(separator + 1) : '';
      if (value.length >= 2 &&
          ((value.startsWith('"') && value.endsWith('"')) ||
           (value.startsWith("'") && value.endsWith("'")))) {
        value = value.substring(1, value.length - 1);
      }
      result.add(LaunchParameter(
        index: index,
        raw: raw,
        key: key,
        value: value,
        hasValue: hasValue,
      ));
    }
    return LaunchParameters._(List.unmodifiable(result));
  }

  String? valueOf(String name) {
    for (final item in items.reversed) {
      if (item.key.toUpperCase() == name.toUpperCase() && item.hasValue) {
        return item.value;
      }
    }
    return null;
  }

  bool _enabled(String name) {
    final value = valueOf(name)?.trim().toLowerCase();
    return value == 'true' || value == '1' || value == 'yes';
  }

  bool get showDatabaseConnection => _enabled('SHOW_DB_CONNECTION');
  bool get showLaunchParameters => _enabled('SHOW_LAUNCH_PARAMETERS');

  String? get server => valueOf('ServerName');
  String? get database => valueOf('DataBase');
  String? get medialogUser => valueOf('user');
  String? get planningId => valueOf('AF_CURRENT_PLANNING');
  String? get planningDate => valueOf('AF_CURRENT_PLANNING_DATE');
  String? get patientId => valueOf('AF_CURRENT_PLANNING_PATIENT');
}
