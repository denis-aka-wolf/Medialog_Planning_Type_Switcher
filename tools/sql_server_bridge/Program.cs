using System.Data;
using System.Text.Json;
using System.Text.Json.Serialization;
using Microsoft.Data.SqlClient;

internal static class Program
{
    private static readonly TextWriter ProtocolOutput = Console.Out;
    private static readonly JsonSerializerOptions JsonOptions = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull
    };
    private static SqlConnection? _connection;
    private static FreeTdsConnection? _legacyConnection;
    private static bool _usedLegacyTlsLogin;
    private static bool _usedLegacyTds42;
    private static SqlTransaction? _transaction;
    private static bool _legacyTransactionOpen;

    static Program() => Console.SetOut(Console.Error);

    private static async Task<int> Main()
    {
        while (await Console.In.ReadLineAsync() is { } line)
        {
            var id = "";
            try
            {
                using var document = JsonDocument.Parse(line);
                var request = document.RootElement;
                id = GetString(request, "id") ?? "";
                var method = RequiredString(request, "method");
                var args = request.TryGetProperty("args", out var value) ? value : default;
                var result = await DispatchAsync(method, args);
                WriteResponse(id, true, result, null);
                if (method == "shutdown") break;
            }
            catch (Exception error)
            {
                WriteResponse(id, false, null, DescribeError(error));
            }
        }

        await CloseAsync();
        return 0;
    }

    private static async Task<object?> DispatchAsync(string method, JsonElement args)
    {
        switch (method)
        {
            case "ping":
                return new { bridge = "Medialog.SqlBridge", protocolVersion = 1, managedNetworkingSwitchAvailable = true };
            case "verifyFreeTds":
                return new { freeTdsVersion = FreeTdsConnection.VerifyRuntime() };
            case "protectSecret":
                return DpapiSecret.Protect(RequiredString(args, "value"));
            case "unprotectSecret":
                return DpapiSecret.Unprotect(RequiredString(args, "value"));
            case "connect":
                await ConnectAsync(args);
                return new { connected = true, transport = _legacyConnection is not null ? "FreeTDS" : "Microsoft.Data.SqlClient", usedLegacyTlsLogin = _usedLegacyTlsLogin, usedLegacyTds42 = _usedLegacyTds42, tdsVersion = _legacyConnection?.NegotiatedTdsVersion };
            case "query":
                return await QueryAsync(args);
            case "beginTransaction":
                await BeginTransactionAsync();
                return new { transactionOpen = true };
            case "commitTransaction":
                await CommitTransactionAsync();
                return new { transactionOpen = false };
            case "rollbackTransaction":
                await RollbackTransactionAsync();
                return new { transactionOpen = false };
            case "serverInfo":
            {
                using var document = JsonDocument.Parse("""
                    {"sql":"SELECT @@VERSION AS serverVersion"}
                    """);
                return await QueryAsync(document.RootElement);
            }
            case "close":
                await CloseAsync();
                return new { closed = true };
            case "shutdown":
                await CloseAsync();
                return new { stopped = true };
            default:
                throw new InvalidOperationException($"Unknown bridge method '{method}'.");
        }
    }

    private static async Task ConnectAsync(JsonElement args)
    {
        if (_connection is not null || _legacyConnection is not null)
            throw new InvalidOperationException("A SQL Server connection is already open.");
        _usedLegacyTlsLogin = false;
        _usedLegacyTds42 = false;

        var host = RequiredString(args, "host");
        var database = RequiredString(args, "database");
        var port = args.TryGetProperty("port", out var portValue) && portValue.TryGetInt32(out var parsedPort)
            ? parsedPort : 1433;
        if (port is < 1 or > 65535)
            throw new ArgumentOutOfRangeException(nameof(port), "Port must be between 1 and 65535.");

        // Managed SNI is an alternate networking implementation inside the same
        // Microsoft.Data.SqlClient provider. It does not enable legacy TLS versions.
        var useManagedNetworking = args.TryGetProperty("useManagedNetworkingOnWindows", out var managed) &&
                                   managed.ValueKind == JsonValueKind.True;
        AppContext.SetSwitch(
            "Switch.Microsoft.Data.SqlClient.UseManagedNetworkingOnWindows",
            useManagedNetworking);

        var authMode = GetString(args, "authMode") ?? "windowsCurrent";
        var builder = new SqlConnectionStringBuilder
        {
            DataSource = $"tcp:{host},{port}",
            InitialCatalog = database,
            ApplicationName = "Medialog Planning Type Switcher",
            ConnectTimeout = 15,
            PersistSecurityInfo = false,
            Encrypt = args.TryGetProperty("encrypt", out var encrypt) && encrypt.ValueKind == JsonValueKind.True,
            TrustServerCertificate = !args.TryGetProperty("trustServerCertificate", out var trust) ||
                                     trust.ValueKind == JsonValueKind.True
        };

        if (authMode == "sqlServer")
        {
            builder.IntegratedSecurity = false;
            builder.UserID = RequiredString(args, "username");
            builder.Password = RequiredString(args, "password");
        }
        else if (authMode == "windowsCurrent")
        {
            builder.IntegratedSecurity = true;
        }
        else
        {
            throw new InvalidOperationException(
                "Supported authentication modes are sqlServer and windowsCurrent.");
        }

        var connection = new SqlConnection(builder.ConnectionString);
        try
        {
            await connection.OpenAsync();
            _connection = connection;
        }
        catch (Exception error)
        {
            await connection.DisposeAsync();
            var allowLegacyTls = args.TryGetProperty("allowLegacyTlsLogin", out var allowTls) &&
                                 allowTls.ValueKind == JsonValueKind.True;
            var allowTds42 = args.TryGetProperty("allowLegacyTds42", out var allowTds) &&
                             allowTds.ValueKind == JsonValueKind.True;
            var legacyTlsFailure = allowLegacyTls && IsLegacyTlsLoginFailure(error);
            var legacyTdsFailure = allowTds42 && error is SqlException;
            if (!legacyTlsFailure && !legacyTdsFailure)
                throw;
            if (builder.Encrypt)
                throw new InvalidOperationException(
                    "Legacy transport fallback is disabled when session encryption is requested.", error);
            if (!builder.TrustServerCertificate)
                throw new InvalidOperationException(
                    "Legacy transport fallback currently requires TrustServerCertificate=true.", error);
            try
            {
                await ConnectWithFreeTdsAsync(args, authMode, host, port, database,
                    allowLegacyTls, allowTds42);
            }
            catch (Exception fallbackError)
            {
                throw new InvalidOperationException(
                    $"Microsoft.Data.SqlClient connection failed: {error.Message}{Environment.NewLine}" +
                    $"The explicitly enabled FreeTDS fallback also failed: {fallbackError.Message}",
                    fallbackError);
            }
        }
    }

    private static async Task ConnectWithFreeTdsAsync(
        JsonElement args, string authMode, string host, int port, string database,
        bool allowLegacyTls, bool allowTds42)
    {
        var connection = new FreeTdsConnection();
        try
        {
            await connection.ConnectAsync(
                host, port, database, authMode,
                GetString(args, "username"), GetString(args, "password"),
                "Medialog Planning Type Switcher", allowLegacyTls, allowTds42);
            _legacyConnection = connection;
            _usedLegacyTlsLogin = allowLegacyTls;
            _usedLegacyTds42 = connection.UsedTds42;
        }
        catch
        {
            await connection.DisposeAsync();
            throw;
        }
    }

    private static bool IsLegacyTlsLoginFailure(Exception error)
    {
        var messages = new List<string>();
        var hasSocketReset = false;
        for (Exception? current = error; current is not null; current = current.InnerException)
        {
            messages.Add(current.Message);
            if (current is System.ComponentModel.Win32Exception win32 &&
                win32.NativeErrorCode == 10054)
                hasSocketReset = true;
        }

        var combined = string.Join(" ", messages);
        var exactSocketReset = combined.Contains("10054", StringComparison.OrdinalIgnoreCase) ||
                               hasSocketReset;
        var sslProvider = combined.Contains("SSL Provider", StringComparison.OrdinalIgnoreCase) ||
                         combined.Contains("SSL", StringComparison.OrdinalIgnoreCase);
        return exactSocketReset && sslProvider;
    }

    private static async Task<object> QueryAsync(JsonElement args)
    {
        if (_legacyConnection is not null)
            return await _legacyConnection.QueryAsync(
                RequiredString(args, "sql"),
                args.TryGetProperty("parameters", out var legacyParameters)
                    ? legacyParameters : default);
        var connection = _connection
            ?? throw new InvalidOperationException("SQL Server is not connected.");
        var sql = RequiredString(args, "sql");
        await using var command = connection.CreateCommand();
        command.CommandText = sql;
        command.CommandTimeout = 30;
        command.Transaction = _transaction;

        if (args.TryGetProperty("parameters", out var parameters) &&
            parameters.ValueKind == JsonValueKind.Object)
        {
            foreach (var property in parameters.EnumerateObject())
            {
                var name = property.Name.StartsWith('@') ? property.Name : "@" + property.Name;
                object? value = property.Value.ValueKind switch
                {
                    JsonValueKind.String => property.Value.GetString(),
                    JsonValueKind.Number when property.Value.TryGetInt64(out var number) => number,
                    JsonValueKind.True => true,
                    JsonValueKind.False => false,
                    JsonValueKind.Null => DBNull.Value,
                    _ => property.Value.GetRawText()
                };
                command.Parameters.AddWithValue(name, value ?? DBNull.Value);
            }
        }

        await using var reader = await command.ExecuteReaderAsync();
        var rows = new List<Dictionary<string, object?>>();
        // Match the FreeTDS path: collect rows from every result set in a
        // batch. DML, triggers and the final @@ROWCOUNT SELECT may produce
        // separate result tokens.
        do
        {
            while (await reader.ReadAsync())
            {
                var row = new Dictionary<string, object?>(StringComparer.OrdinalIgnoreCase);
                for (var index = 0; index < reader.FieldCount; index++)
                    row[reader.GetName(index)] = Normalize(reader.GetValue(index));
                rows.Add(row);
            }
        }
        while (await reader.NextResultAsync());

        return rows;
    }

    private static object? Normalize(object value) => value switch
    {
        DBNull => null,
        DateTime date => date.ToString("O"),
        DateTimeOffset date => date.ToString("O"),
        Guid guid => guid.ToString(),
        byte[] bytes => Convert.ToBase64String(bytes),
        _ => value
    };

    private static async Task BeginTransactionAsync()
    {
        if (_transaction is not null || _legacyTransactionOpen)
            throw new InvalidOperationException("A transaction is already active.");
        if (_legacyConnection is not null)
        {
            await _legacyConnection.QueryAsync("BEGIN TRANSACTION", default);
            _legacyTransactionOpen = true;
            return;
        }
        var connection = _connection
            ?? throw new InvalidOperationException("SQL Server is not connected.");
        _transaction = connection.BeginTransaction();
    }

    private static async Task CommitTransactionAsync()
    {
        if (_legacyTransactionOpen)
        {
            await _legacyConnection!.QueryAsync("COMMIT TRANSACTION", default);
            _legacyTransactionOpen = false;
            return;
        }
        var transaction = _transaction
            ?? throw new InvalidOperationException("No transaction is active.");
        await transaction.CommitAsync();
        _transaction = null;
        await transaction.DisposeAsync();
    }

    private static async Task RollbackTransactionAsync()
    {
        if (_legacyTransactionOpen)
        {
            await _legacyConnection!.QueryAsync("ROLLBACK TRANSACTION", default);
            _legacyTransactionOpen = false;
            return;
        }
        var transaction = _transaction;
        if (transaction is null)
            throw new InvalidOperationException("No transaction is active.");
        await transaction.RollbackAsync();
        _transaction = null;
        await transaction.DisposeAsync();
    }

    private static async Task CloseAsync()
    {
        if (_transaction is not null)
        {
            try { await RollbackTransactionAsync(); }
            catch { _transaction = null; }
        }
        if (_legacyTransactionOpen)
        {
            try { await RollbackTransactionAsync(); }
            catch { _legacyTransactionOpen = false; }
        }
        var connection = _connection;
        var legacy = _legacyConnection;
        _connection = null;
        _legacyConnection = null;
        _usedLegacyTlsLogin = false;
        _usedLegacyTds42 = false;
        _transaction = null;
        _legacyTransactionOpen = false;
        if (connection is not null) await connection.DisposeAsync();
        if (legacy is not null) await legacy.DisposeAsync();
    }

    private static string RequiredString(JsonElement element, string name) =>
        GetString(element, name) is { Length: > 0 } value
            ? value
            : throw new InvalidOperationException($"Required field '{name}' is missing.");

    private static string? GetString(JsonElement element, string name) =>
        element.ValueKind == JsonValueKind.Object &&
        element.TryGetProperty(name, out var value) &&
        value.ValueKind == JsonValueKind.String ? value.GetString() : null;

    private static string DescribeError(Exception error)
    {
        var details = new List<string> { $"{error.GetType().FullName}: {error.Message}" };
        if (error is SqlException sql)
        {
            details.Insert(0, $"SQL Server error {sql.Number}, state {sql.State}, class {sql.Class}: {sql.Message}");
            foreach (SqlError item in sql.Errors)
                details.Add($"SQL detail {item.Number}/{item.State}: {item.Message}");
        }
        for (var inner = error.InnerException; inner is not null; inner = inner.InnerException)
            details.Add($"Inner ({inner.GetType().FullName}, 0x{inner.HResult:X8}): {inner.Message}");
        return string.Join(Environment.NewLine, details);
    }

    private static void WriteResponse(string id, bool ok, object? result, string? error)
    {
        ProtocolOutput.WriteLine(JsonSerializer.Serialize(new { id, ok, result, error }, JsonOptions));
        ProtocolOutput.Flush();
    }
}
