using System.Buffers.Binary;
using System.Collections.Concurrent;
using System.Globalization;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;

internal sealed class FreeTdsConnection : IAsyncDisposable
{
    private const int Succeed = 1;
    private const int NoMoreResults = 2;
    private const int Row = -1;
    private const int NoMoreRows = -2;
    private const int SybChar = 47;
    private const int SybImage = 34;
    private const int SybText = 35;
    private const int SybBinary = 45;
    private const int SybVarBinary = 37;
    private const int SybIntN = 38;
    private const int SybVarchar = 39;
    private const int SybMsDate = 40;
    private const int SybMsTime = 41;
    private const int SybMsDateTime2 = 42;
    private const int SybMsDateTimeOffset = 43;
    private const int SybInt1 = 48;
    private const int SybDate = 49;
    private const int SybBit = 50;
    private const int SybTime = 51;
    private const int SybInt2 = 52;
    private const int SybInt4 = 56;
    private const int SybDateTime4 = 58;
    private const int SybReal = 59;
    private const int SybMoney = 60;
    private const int SybDateTime = 61;
    private const int SybFloat8 = 62;
    private const int SybInt8 = 127;
    private const int SybNumeric = 108;
    private const int SybDecimal = 106;
    private const int SybFloatN = 109;
    private const int SybMoneyN = 110;
    private const int SybDateTimeN = 111;
    private const int SybMoney4 = 122;
    private const int SybNVarChar = 103;
    private const int SybBitN = 104;
    private const int SybNChar = 239;
    private const int SybNText = 99;
    private const int SybUnique = 36;
    private const int SybXml = 241;
    private const int SybUdt = 240;
    private const int SybBigDateTime = 187;
    private const int SybBigTime = 188;
    private const int SetUser = 2;
    private const int SetPassword = 3;
    private const int SetApplication = 5;
    private const int SetCharset = 10;
    private const int SetDatabase = 14;
    private const int SetNetworkAuthentication = 101;

    private static readonly object RuntimeLock = new();
    private static readonly ConcurrentQueue<string> Errors = new();
    private static readonly ConcurrentQueue<string> Messages = new();
    private static readonly ErrorHandler ErrorCallback = OnError;
    private static readonly MessageHandler MessageCallback = OnMessage;
    private static bool _runtimeInitialized;
    private static bool _runtimeLegacyTlsLogin;
    private static bool _resolverSet;
    private static string? _configDirectory;

    private IntPtr _dbProcess;
    private bool _disposed;

    public bool UsedTds42 { get; private set; }
    public string NegotiatedTdsVersion
    {
        get
        {
            if (_dbProcess == IntPtr.Zero) return "";
            return Native.dbtds(_dbProcess) switch
            {
                1 => "2.0",
                2 => "3.4",
                3 => "4.0",
                4 => "4.2",
                5 => "4.6",
                6 => "4.9.5",
                7 => "5.0",
                8 => "7.0",
                9 => "7.1",
                10 => "7.2",
                11 => "7.3",
                12 => "7.4",
                13 => "8.0",
                var value => $"unknown ({value})"
            };
        }
    }

    public static string VerifyRuntime()
    {
        var probe = new FreeTdsConnection();
        try
        {
            EnsureRuntime(allowLegacyTlsLogin: false);
            var version = Utf8(Native.dbversion());
            if (string.IsNullOrWhiteSpace(version))
                throw new InvalidOperationException("FreeTDS loaded but did not report its version.");
            return version;
        }
        finally
        {
            probe.DisposeAsync().AsTask().GetAwaiter().GetResult();
        }
    }

    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    private delegate int ErrorHandler(IntPtr dbProcess, int severity, int errorCode,
        int osError, IntPtr errorText, IntPtr osErrorText);

    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    private delegate int MessageHandler(IntPtr dbProcess, int messageNumber,
        int messageState, int severity, IntPtr messageText, IntPtr serverName,
        IntPtr procedureName, int lineNumber);

    private static int OnError(IntPtr dbProcess, int severity, int errorCode,
        int osError, IntPtr errorText, IntPtr osErrorText)
    {
        Errors.Enqueue($"FreeTDS error {errorCode}, severity {severity}, OS {osError}: " +
            $"{Utf8(errorText)} {Utf8(osErrorText)}");
        return 2; // INT_CANCEL. INT_EXIT terminates the host process.
    }

    private static int OnMessage(IntPtr dbProcess, int messageNumber,
        int messageState, int severity, IntPtr messageText, IntPtr serverName,
        IntPtr procedureName, int lineNumber)
    {
        Messages.Enqueue($"SQL message {messageNumber}, severity {severity}, " +
            $"state {messageState}, line {lineNumber}: {Utf8(messageText)}");
        return 0;
    }

    public Task ConnectAsync(string host, int port, string database, string authMode,
        string? username, string? password, string applicationName,
        bool allowLegacyTlsLogin, bool allowLegacyTds42)
    {
        EnsureRuntime(allowLegacyTlsLogin);
        Native.dbsetlogintime(10);
        Native.dbsettime(30);

        var attempts = allowLegacyTds42
            ? new (string Name, byte? Version)[]
              {
                  ("automatic TDS negotiation", null),
                  // FreeTDS auto negotiates the highest 7.x protocol. It deliberately
                  // does not probe TDS 4.2, which is still required by SQL Server 6.x.
                  ("TDS 4.2 compatibility", 3)
              }
            : new (string Name, byte? Version)[]
              {
                  ("automatic TDS negotiation", null)
              };
        var failures = new List<string>();

        foreach (var attempt in attempts)
        {
            DrainDiagnostics();
            var login = Native.dblogin();
            if (login == IntPtr.Zero)
                throw Error("FreeTDS could not allocate a login record.");

            try
            {
                SetLoginString(login, applicationName, SetApplication);
                SetLoginString(login, "UTF-8", SetCharset);
                SetLoginString(login, database, SetDatabase);
                if (authMode == "sqlServer")
                {
                    SetLoginString(login, username ?? "", SetUser);
                    SetLoginString(login, password ?? "", SetPassword);
                }
                else if (authMode == "windowsCurrent")
                {
                    if (Native.dbsetlbool(login, 1, SetNetworkAuthentication) != Succeed)
                        throw Error("FreeTDS could not enable Windows integrated authentication.");
                }
                else
                {
                    throw new InvalidOperationException($"Unsupported authentication mode: {authMode}");
                }

                if (attempt.Version.HasValue &&
                    Native.dbsetlversion(login, attempt.Version.Value) != Succeed)
                    throw Error($"FreeTDS rejected {attempt.Name}.");

                var serverName = host.Contains(':') && !host.StartsWith("[", StringComparison.Ordinal)
                    ? $"[{host}]:{port}"
                    : $"{host}:{port}";
                var server = AllocUtf8(serverName);
                try
                {
                    _dbProcess = Native.tdsdbopen(login, server, 1);
                }
                finally
                {
                    Marshal.FreeHGlobal(server);
                }

                if (_dbProcess != IntPtr.Zero)
                {
                    UsedTds42 = attempt.Version == 3;
                    return Task.CompletedTask;
                }
            }
            finally
            {
                Native.dbloginfree(login);
            }

            var diagnostics = DescribeDiagnostics();
            failures.Add($"{attempt.Name}: {diagnostics}");
            if (diagnostics.Contains("18456", StringComparison.OrdinalIgnoreCase) ||
                diagnostics.Contains("Login failed", StringComparison.OrdinalIgnoreCase) ||
                diagnostics.Contains("login incorrect", StringComparison.OrdinalIgnoreCase))
                break;
        }

        var attemptedProtocols = allowLegacyTds42
            ? "automatic TDS negotiation and TDS 4.2"
            : "automatic TDS negotiation";
        throw new InvalidOperationException(
            $"FreeTDS could not connect using {attemptedProtocols}." +
            Environment.NewLine + string.Join(Environment.NewLine, failures));
    }

    public Task<List<Dictionary<string, object?>>> QueryAsync(string sql, JsonElement parameters)
    {
        ObjectDisposedException.ThrowIf(_disposed, this);
        if (_dbProcess == IntPtr.Zero)
            throw new InvalidOperationException("FreeTDS is not connected.");

        DrainDiagnostics();
        var commandText = BindParameters(sql, parameters, useUnicodeLiterals: !UsedTds42);
        var command = AllocUtf8(commandText);
        try
        {
            if (Native.dbcmd(_dbProcess, command) != Succeed)
                throw Error("FreeTDS rejected the SQL command.");
            if (Native.dbsqlexec(_dbProcess) != Succeed)
                throw Error("FreeTDS could not execute the SQL command.");

            var rows = new List<Dictionary<string, object?>>();
            while (true)
            {
                var result = Native.dbresults(_dbProcess);
                if (result == NoMoreResults) break;
                if (result != Succeed)
                    throw Error("FreeTDS failed while reading SQL results.");

                var columnCount = Native.dbnumcols(_dbProcess);
                if (columnCount < 0 || columnCount > 4096)
                    throw Error($"FreeTDS returned an invalid column count: {columnCount}.");

                var columnNames = new string[columnCount];
                var columnTypes = new int[columnCount];
                for (var column = 0; column < columnCount; column++)
                {
                    columnNames[column] = Utf8(Native.dbcolname(_dbProcess, column + 1));
                    columnTypes[column] = Native.dbcoltype(_dbProcess, column + 1);
                    if (string.IsNullOrEmpty(columnNames[column]))
                        columnNames[column] = $"Column{column + 1}";
                }

                while (true)
                {
                    var next = Native.dbnextrow(_dbProcess);
                    if (next == NoMoreRows) break;
                    if (next != Row)
                        throw Error($"FreeTDS failed while reading a row (code {next}).");

                    var row = new Dictionary<string, object?>(StringComparer.OrdinalIgnoreCase);
                    for (var column = 0; column < columnCount; column++)
                    {
                        var data = Native.dbdata(_dbProcess, column + 1);
                        if (data == IntPtr.Zero)
                        {
                            row[columnNames[column]] = null;
                            continue;
                        }

                        var length = Native.dbdatlen(_dbProcess, column + 1);
                        if (length < 0 || length > 16 * 1024 * 1024)
                            throw new InvalidOperationException(
                                $"FreeTDS returned an invalid value length ({length}) for {columnNames[column]}.");

                        row[columnNames[column]] = ReadColumnValue(
                            columnTypes[column], data, length, columnNames[column]);
                    }
                    rows.Add(row);
                    if (rows.Count > 250000)
                        throw new InvalidOperationException("The query exceeded the 250,000-row safety limit.");
                }
            }

            return Task.FromResult(rows);
        }
        finally
        {
            Marshal.FreeHGlobal(command);
        }
    }

    private object? ReadColumnValue(int type, IntPtr data, int length, string columnName)
    {
        if (type is SybDateTime or SybDateTime4 or SybDateTimeN or
            SybDate or SybTime or SybMsDate or SybMsTime or
            SybMsDateTime2 or SybMsDateTimeOffset or SybBigDateTime or SybBigTime)
            return ReadDateValue(type, data, columnName);

        var bytes = new byte[length];
        if (length > 0) Marshal.Copy(data, bytes, 0, length);

        switch (type)
        {
            case SybInt1:
                return bytes.Length == 1 ? bytes[0] : ConvertColumnToText(type, data, length, columnName);
            case SybInt2:
                return bytes.Length == 2 ? BinaryPrimitives.ReadInt16LittleEndian(bytes) : ConvertColumnToText(type, data, length, columnName);
            case SybInt4:
                return bytes.Length == 4 ? BinaryPrimitives.ReadInt32LittleEndian(bytes) : ConvertColumnToText(type, data, length, columnName);
            case SybInt8:
                return bytes.Length == 8 ? BinaryPrimitives.ReadInt64LittleEndian(bytes) : ConvertColumnToText(type, data, length, columnName);
            case SybIntN:
                return bytes.Length switch
                {
                    1 => bytes[0],
                    2 => BinaryPrimitives.ReadInt16LittleEndian(bytes),
                    4 => BinaryPrimitives.ReadInt32LittleEndian(bytes),
                    8 => BinaryPrimitives.ReadInt64LittleEndian(bytes),
                    _ => ConvertColumnToText(type, data, length, columnName)
                };
            case SybBit:
            case SybBitN:
                return bytes.Length > 0 && bytes[0] != 0;
            case SybReal:
                return bytes.Length == 4
                    ? BitConverter.Int32BitsToSingle(BinaryPrimitives.ReadInt32LittleEndian(bytes))
                    : ConvertColumnToText(type, data, length, columnName);
            case SybFloat8:
                return bytes.Length == 8
                    ? BitConverter.Int64BitsToDouble(BinaryPrimitives.ReadInt64LittleEndian(bytes))
                    : ConvertColumnToText(type, data, length, columnName);
            case SybFloatN:
                return bytes.Length switch
                {
                    4 => BitConverter.Int32BitsToSingle(BinaryPrimitives.ReadInt32LittleEndian(bytes)),
                    8 => BitConverter.Int64BitsToDouble(BinaryPrimitives.ReadInt64LittleEndian(bytes)),
                    _ => ConvertColumnToText(type, data, length, columnName)
                };
            case SybImage:
            case SybBinary:
            case SybVarBinary:
            case SybUdt:
                return Convert.ToBase64String(bytes);
            case SybChar:
            case SybVarchar:
            case SybNChar:
            case SybNVarChar:
            case SybText:
            case SybNText:
                return Encoding.UTF8.GetString(bytes).TrimEnd('\0');
            case SybDecimal:
            case SybNumeric:
            case SybMoney:
            case SybMoney4:
            case SybMoneyN:
            {
                var text = ConvertColumnToText(type, data, length, columnName);
                return decimal.TryParse(text, NumberStyles.Number | NumberStyles.AllowExponent,
                    CultureInfo.InvariantCulture, out var number) ? number : text;
            }
            case SybUnique:
            case SybXml:
            default:
                return ConvertColumnToText(type, data, length, columnName);
        }
    }

    private string ConvertColumnToText(int type, IntPtr data, int length, string columnName)
    {
        var capacity = Math.Clamp(length * 4 + 256, 4096, 16 * 1024 * 1024);
        var converted = Marshal.AllocHGlobal(capacity);
        try
        {
            var convertedLength = Native.dbconvert(
                _dbProcess, type, data, length, SybChar, converted, capacity);
            if (convertedLength < 0 || convertedLength > capacity)
                throw Error($"FreeTDS could not convert column {columnName} to text.");
            var bytes = new byte[convertedLength];
            if (convertedLength > 0) Marshal.Copy(converted, bytes, 0, convertedLength);
            return Encoding.UTF8.GetString(bytes).TrimEnd('\0');
        }
        finally
        {
            Marshal.FreeHGlobal(converted);
        }
    }

    private string ReadDateValue(int type, IntPtr data, string columnName)
    {
        const int fields = 12;
        var record = Marshal.AllocHGlobal(fields * sizeof(int));
        try
        {
            if (Native.dbanydatecrack(_dbProcess, record, type, data) != Succeed)
                throw Error($"FreeTDS could not decode date/time column {columnName}.");
            int Field(int index) => Marshal.ReadInt32(record, index * sizeof(int));

            var year = Field(0);
            var month = Field(2);
            var day = Field(3);
            var hour = Field(7);
            var minute = Field(8);
            var second = Field(9);
            var nanosecond = Field(10);
            var timezoneOffsetMinutes = Field(11);
            if (type is SybTime or SybMsTime or SybBigTime)
            {
                var time = new TimeSpan(
                    hour * TimeSpan.TicksPerHour +
                    minute * TimeSpan.TicksPerMinute +
                    second * TimeSpan.TicksPerSecond +
                    nanosecond / 100);
                return time.ToString("c", CultureInfo.InvariantCulture);
            }

            var date = new DateTime(year, month, day, hour, minute, second,
                DateTimeKind.Unspecified).AddTicks(nanosecond / 100);
            if (type is SybDate or SybMsDate)
                return date.ToString("O", CultureInfo.InvariantCulture);
            if (type == SybMsDateTimeOffset)
                return new DateTimeOffset(date, TimeSpan.FromMinutes(timezoneOffsetMinutes))
                    .ToString("O", CultureInfo.InvariantCulture);
            return date.ToString("O", CultureInfo.InvariantCulture);
        }
        finally
        {
            Marshal.FreeHGlobal(record);
        }
    }

    private static void EnsureRuntime(bool allowLegacyTlsLogin)
    {
        lock (RuntimeLock)
        {
            if (_runtimeInitialized)
            {
                if (_runtimeLegacyTlsLogin != allowLegacyTlsLogin)
                    throw new InvalidOperationException(
                        "The FreeTDS runtime is already initialized with a different legacy TLS policy.");
                return;
            }

            var nativeDirectory = Path.Combine(AppContext.BaseDirectory, "native");
            var nativeLibrary = Path.Combine(nativeDirectory, "sybdb.dll");
            if (!File.Exists(nativeLibrary))
                throw new FileNotFoundException(
                    "The bundled FreeTDS DB-Library was not found. Expected: " + nativeLibrary,
                    nativeLibrary);
            VerifyRequiredExports(nativeLibrary);

            if (!_resolverSet)
            {
                NativeLibrary.SetDllImportResolver(typeof(FreeTdsConnection).Assembly,
                    (name, assembly, searchPath) =>
                    {
                        if (name.Equals("sybdb.dll", StringComparison.OrdinalIgnoreCase))
                            return NativeLibrary.Load(nativeLibrary);
                        return IntPtr.Zero;
                    });
                _resolverSet = true;
            }

            var configPaths = CreateDbLibraryConfigPath(Guid.NewGuid().ToString("N"));
            _configDirectory = configPaths.Directory;
            var configPath = configPaths.FilePath;
            var nativeConfigPath = configPaths.NativePath;
            var config = new StringBuilder()
                .AppendLine("[global]")
                .AppendLine("    tds version = auto");
            if (allowLegacyTlsLogin)
            {
                config.AppendLine("    enable tls v1 = yes");
                config.AppendLine("    openssl ciphers = DEFAULT@SECLEVEL=0");
            }
            File.WriteAllText(configPath, config.ToString(), new UTF8Encoding(false));

            Environment.SetEnvironmentVariable("FREETDSCONF", nativeConfigPath);
            var configPointer = AllocUtf8(nativeConfigPath);
            try { Native.dbsetifile(configPointer); }
            finally { Marshal.FreeHGlobal(configPointer); }
            if (Native.dbinit() != Succeed)
            {
                if (_configDirectory is not null)
                {
                    try { Directory.Delete(_configDirectory, recursive: true); }
                    catch { }
                    _configDirectory = null;
                }
                throw new InvalidOperationException("FreeTDS dbinit() failed.");
            }
            Native.dberrhandle(Marshal.GetFunctionPointerForDelegate(ErrorCallback));
            Native.dbmsghandle(Marshal.GetFunctionPointerForDelegate(MessageCallback));
            _runtimeLegacyTlsLogin = allowLegacyTlsLogin;
            _runtimeInitialized = true;
        }
    }

    private static void VerifyRequiredExports(string nativeLibrary)
    {
        var required = new[]
        {
            "dbsetifile", "dbinit", "dberrhandle", "dbmsghandle", "dbversion",
            "dbtds", "dblogin", "dbsetlname", "dbsetlbool", "dbsetlversion",
            "tdsdbopen", "dbloginfree", "dbcmd", "dbsqlexec", "dbresults",
            "dbnumcols", "dbcolname", "dbcoltype", "dbnextrow", "dbdata",
            "dbdatlen", "dbanydatecrack", "dbconvert", "dbclose", "dbexit",
            "dbsetlogintime", "dbsettime"
        };
        var handle = NativeLibrary.Load(nativeLibrary);
        try
        {
            foreach (var symbol in required)
            {
                if (!NativeLibrary.TryGetExport(handle, symbol, out _))
                    throw new EntryPointNotFoundException(
                        $"The bundled FreeTDS DB-Library is missing required export '{symbol}'.");
            }
        }
        finally
        {
            NativeLibrary.Free(handle);
        }
    }

    private static (string Directory, string FilePath, string NativePath)
        CreateDbLibraryConfigPath(string id)
    {
        var preferredDirectory = Path.Combine(Path.GetTempPath(), "Medialog.SqlBridge", id);
        Directory.CreateDirectory(preferredDirectory);
        var preferredPath = Path.Combine(preferredDirectory, "freetds.conf");
        if (preferredPath.All(character => character <= 0x7f))
            return (preferredDirectory, preferredPath, preferredPath);

        var buffer = new StringBuilder(32768);
        var length = GetShortPathName(preferredDirectory, buffer, (uint)buffer.Capacity);
        if (length > 0 && length < buffer.Capacity)
        {
            var shortPath = Path.Combine(buffer.ToString(), "freetds.conf");
            if (shortPath.All(character => character <= 0x7f))
                return (preferredDirectory, preferredPath, shortPath);
        }

        // Some Windows installations disable 8.3 names on the user profile
        // volume. Try the system Temp directory, which normally has an ASCII
        // path and grants standard users create-file access.
        var windowsDirectory = Environment.GetFolderPath(Environment.SpecialFolder.Windows);
        var fallbackDirectory = Path.Combine(windowsDirectory, "Temp",
            "Medialog.SqlBridge", id);
        try
        {
            Directory.CreateDirectory(fallbackDirectory);
            var fallbackPath = Path.Combine(fallbackDirectory, "freetds.conf");
            if (fallbackPath.All(character => character <= 0x7f))
                return (fallbackDirectory, fallbackPath, fallbackPath);
        }
        catch (UnauthorizedAccessException)
        {
            // Fall through to the explicit error below.
        }

        throw new IOException(
            "FreeTDS needs an ASCII path for freetds.conf on Windows, but this " +
            "machine has no usable 8.3 short path and the system Temp directory " +
            "is not writable. Enable 8.3 names or grant write access to C:\\Windows\\Temp.");
    }

    [DllImport("kernel32.dll", EntryPoint = "GetShortPathNameW",
        CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern uint GetShortPathName(
        string longPath, StringBuilder shortPath, uint bufferLength);

    private static void SetLoginString(IntPtr login, string value, int field)
    {
        var pointer = AllocUtf8(value);
        try
        {
            if (Native.dbsetlname(login, pointer, field) != Succeed)
                throw Error($"FreeTDS rejected login property {field}.");
        }
        finally
        {
            Marshal.FreeHGlobal(pointer);
        }
    }

    private static string BindParameters(string sql, JsonElement parameters, bool useUnicodeLiterals)
    {
        if (parameters.ValueKind != JsonValueKind.Object ||
            !parameters.EnumerateObject().Any())
            return sql;

        var values = parameters.EnumerateObject()
            .ToDictionary(item => item.Name.TrimStart('@'), item => ToSqlLiteral(item.Value, useUnicodeLiterals),
                StringComparer.OrdinalIgnoreCase);

        var output = new StringBuilder(sql.Length + 128);
        var index = 0;
        while (index < sql.Length)
        {
            var current = sql[index];
            if (current == '\'' || current == '"' || current == '[')
            {
                var close = current == '[' ? ']' : current;
                output.Append(current);
                index++;
                while (index < sql.Length)
                {
                    output.Append(sql[index]);
                    if (sql[index] == close)
                    {
                        if (index + 1 < sql.Length && sql[index + 1] == close)
                        {
                            output.Append(sql[++index]);
                            index++;
                            continue;
                        }
                        index++;
                        break;
                    }
                    index++;
                }
                continue;
            }

            if (current == '-' && index + 1 < sql.Length && sql[index + 1] == '-')
            {
                while (index < sql.Length)
                {
                    output.Append(sql[index]);
                    if (sql[index++] == '\n') break;
                }
                continue;
            }

            if (current == '/' && index + 1 < sql.Length && sql[index + 1] == '*')
            {
                output.Append("/*");
                index += 2;
                while (index < sql.Length)
                {
                    if (index + 1 < sql.Length && sql[index] == '*' && sql[index + 1] == '/')
                    {
                        output.Append("*/");
                        index += 2;
                        break;
                    }
                    output.Append(sql[index++]);
                }
                continue;
            }

            if (current == '@' && (index == 0 || sql[index - 1] != '@'))
            {
                var end = index + 1;
                while (end < sql.Length &&
                    (char.IsLetterOrDigit(sql[end]) || sql[end] == '_' || sql[end] == '#'))
                    end++;
                if (end > index + 1 &&
                    values.TryGetValue(sql[(index + 1)..end], out var literal))
                {
                    output.Append(literal);
                    index = end;
                    continue;
                }
            }

            output.Append(current);
            index++;
        }

        return output.ToString();
    }

    private static string ToSqlLiteral(JsonElement value, bool useUnicodeLiterals) => value.ValueKind switch
    {
        JsonValueKind.Null => "NULL",
        JsonValueKind.True => "1",
        JsonValueKind.False => "0",
        JsonValueKind.Number => value.GetRawText(),
        JsonValueKind.String => (useUnicodeLiterals ? "N'" : "'") + (value.GetString() ?? "").Replace("'", "''") + "'",
        _ => throw new NotSupportedException(
            "FreeTDS fallback accepts scalar SQL parameters only (string, number, boolean or null).")
    };

    private static string DescribeDiagnostics()
    {
        var entries = new List<string>();
        while (Errors.TryDequeue(out var error)) entries.Add(error);
        while (Messages.TryDequeue(out var message)) entries.Add(message);
        return entries.Count == 0 ? "" : Environment.NewLine + string.Join(Environment.NewLine, entries);
    }

    private static void DrainDiagnostics()
    {
        while (Errors.TryDequeue(out _)) { }
        while (Messages.TryDequeue(out _)) { }
    }

    private static Exception Error(string message) =>
        new InvalidOperationException(message + DescribeDiagnostics());

    private static IntPtr AllocUtf8(string value)
    {
        var bytes = Encoding.UTF8.GetBytes(value);
        var pointer = Marshal.AllocHGlobal(bytes.Length + 1);
        Marshal.Copy(bytes, 0, pointer, bytes.Length);
        Marshal.WriteByte(pointer, bytes.Length, 0);
        return pointer;
    }

    private static string Utf8(IntPtr pointer) =>
        pointer == IntPtr.Zero ? "" : Marshal.PtrToStringUTF8(pointer) ?? "";

    public ValueTask DisposeAsync()
    {
        if (_disposed) return ValueTask.CompletedTask;
        _disposed = true;
        if (_dbProcess != IntPtr.Zero)
        {
            Native.dbclose(_dbProcess);
            _dbProcess = IntPtr.Zero;
        }

        lock (RuntimeLock)
        {
            if (_runtimeInitialized)
            {
                Native.dbexit();
                _runtimeInitialized = false;
                _runtimeLegacyTlsLogin = false;
                if (_configDirectory is not null)
                {
                    try { Directory.Delete(_configDirectory, recursive: true); }
                    catch { /* The OS may still hold the configuration file open. */ }
                    _configDirectory = null;
                }
            }
        }
        return ValueTask.CompletedTask;
    }

    private static class Native
    {
        private const string Library = "sybdb.dll";

        [DllImport(Library, CallingConvention = CallingConvention.Cdecl)]
        internal static extern void dbsetifile(IntPtr path);
        [DllImport(Library, CallingConvention = CallingConvention.Cdecl)]
        internal static extern int dbinit();
        [DllImport(Library, CallingConvention = CallingConvention.Cdecl)]
        internal static extern void dbexit();
        [DllImport(Library, CallingConvention = CallingConvention.Cdecl)]
        internal static extern IntPtr dblogin();
        [DllImport(Library, CallingConvention = CallingConvention.Cdecl)]
        internal static extern void dbloginfree(IntPtr login);
        [DllImport(Library, CallingConvention = CallingConvention.Cdecl)]
        internal static extern IntPtr dbversion();
        [DllImport(Library, CallingConvention = CallingConvention.Cdecl)]
        internal static extern int dbtds(IntPtr dbProcess);
        [DllImport(Library, CallingConvention = CallingConvention.Cdecl)]
        internal static extern int dbsetlname(IntPtr login, IntPtr value, int which);
        [DllImport(Library, CallingConvention = CallingConvention.Cdecl)]
        internal static extern int dbsetlbool(IntPtr login, int value, int which);
        [DllImport(Library, CallingConvention = CallingConvention.Cdecl)]
        internal static extern int dbsetlversion(IntPtr login, byte version);
        [DllImport(Library, CallingConvention = CallingConvention.Cdecl)]
        internal static extern int dbsetlogintime(int seconds);
        [DllImport(Library, CallingConvention = CallingConvention.Cdecl)]
        internal static extern int dbsettime(int seconds);
        [DllImport(Library, CallingConvention = CallingConvention.Cdecl, EntryPoint = "tdsdbopen")]
        internal static extern IntPtr tdsdbopen(IntPtr login, IntPtr server, int msdblib);
        [DllImport(Library, CallingConvention = CallingConvention.Cdecl)]
        internal static extern void dbclose(IntPtr dbProcess);
        [DllImport(Library, CallingConvention = CallingConvention.Cdecl)]
        internal static extern int dbcmd(IntPtr dbProcess, IntPtr command);
        [DllImport(Library, CallingConvention = CallingConvention.Cdecl)]
        internal static extern int dbsqlexec(IntPtr dbProcess);
        [DllImport(Library, CallingConvention = CallingConvention.Cdecl)]
        internal static extern int dbresults(IntPtr dbProcess);
        [DllImport(Library, CallingConvention = CallingConvention.Cdecl)]
        internal static extern int dbnumcols(IntPtr dbProcess);
        [DllImport(Library, CallingConvention = CallingConvention.Cdecl)]
        internal static extern IntPtr dbcolname(IntPtr dbProcess, int column);
        [DllImport(Library, CallingConvention = CallingConvention.Cdecl)]
        internal static extern int dbcoltype(IntPtr dbProcess, int column);
        [DllImport(Library, CallingConvention = CallingConvention.Cdecl)]
        internal static extern int dbnextrow(IntPtr dbProcess);
        [DllImport(Library, CallingConvention = CallingConvention.Cdecl)]
        internal static extern IntPtr dbdata(IntPtr dbProcess, int column);
        [DllImport(Library, CallingConvention = CallingConvention.Cdecl)]
        internal static extern int dbdatlen(IntPtr dbProcess, int column);
        [DllImport(Library, CallingConvention = CallingConvention.Cdecl)]
        internal static extern int dbanydatecrack(IntPtr dbProcess, IntPtr record, int type, IntPtr data);
        [DllImport(Library, CallingConvention = CallingConvention.Cdecl)]
        internal static extern int dbconvert(IntPtr dbProcess, int sourceType,
            IntPtr source, int sourceLength, int destinationType,
            IntPtr destination, int destinationLength);
        [DllImport(Library, CallingConvention = CallingConvention.Cdecl)]
        internal static extern IntPtr dberrhandle(IntPtr handler);
        [DllImport(Library, CallingConvention = CallingConvention.Cdecl)]
        internal static extern IntPtr dbmsghandle(IntPtr handler);
    }
}