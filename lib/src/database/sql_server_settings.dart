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
    this.useManagedNetworkingOnWindows = false,
    this.allowLegacyTlsLogin = false,
    this.allowLegacyTds42 = false,
  });

  final String host;
  final int port;
  final String database;
  final SqlServerAuthentication authentication;

  /// SQL Browser instance discovery is intentionally not used by the bridge.
  /// A named-instance suffix is removed; configure its TCP port explicitly.
  String get tcpHost {
    final separator = host.indexOf(String.fromCharCode(92));
    return separator < 0 ? host : host.substring(0, separator);
  }
  final String username;
  final String password;
  final bool encrypt;
  final bool trustServerCertificate;
  /// Uses Microsoft.Data.SqlClient Managed SNI instead of its default Windows networking stack.
  /// This is not a legacy TLS 1.0/1.1 fallback.
  final bool useManagedNetworkingOnWindows;
  /// Explicitly permits FreeTDS to negotiate legacy TLS 1.0 during login only.
  /// Disabled by default and incompatible with Encrypt=true.
  final bool allowLegacyTlsLogin;
  /// Explicitly permits a TDS 4.2 login for SQL Server 6.x-era servers.
  /// TDS 4.2 has no TLS-protected login packet and lacks modern data types.
  final bool allowLegacyTds42;

  Map<String, Object?> toBridgeArguments() => {
    'host': tcpHost,
    'port': port,
    'database': database,
    'authMode': authentication == SqlServerAuthentication.sqlServer
        ? 'sqlServer'
        : 'windowsCurrent',
    if (authentication == SqlServerAuthentication.sqlServer) 'username': username,
    if (authentication == SqlServerAuthentication.sqlServer) 'password': password,
    'encrypt': encrypt,
    'trustServerCertificate': trustServerCertificate,
    'useManagedNetworkingOnWindows': useManagedNetworkingOnWindows,
    'allowLegacyTlsLogin': allowLegacyTlsLogin,
    'allowLegacyTds42': allowLegacyTds42,
  };
}
