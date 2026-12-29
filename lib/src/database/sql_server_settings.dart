enum SqlServerAuthentication { windowsCurrent, sqlServer }

class SqlServerSettings {
  const SqlServerSettings({
    required this.host,
    required this.database,
    this.port = 1433,
    this.authentication = SqlServerAuthentication.windowsCurrent,
    this.username = '',
    this.password = '',
    this.encrypt = false,
    this.trustServerCertificate = true,
  });

  final String host;
  final int port;
  final String database;
  final SqlServerAuthentication authentication;
  final String username;
  final String password;
  final bool encrypt;
  final bool trustServerCertificate;

  Map<String, Object?> toBridgeArguments() => {
    'host': host,
    'port': port,
    'database': database,
    'authMode': authentication == SqlServerAuthentication.sqlServer
        ? 'sqlServer'
        : 'windowsCurrent',
    if (authentication == SqlServerAuthentication.sqlServer) 'username': username,
    if (authentication == SqlServerAuthentication.sqlServer) 'password': password,
    'encrypt': encrypt,
    'trustServerCertificate': trustServerCertificate,
  };
}
