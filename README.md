# Medialog Planning Type Switcher

Windows desktop utility for inspecting launch parameters and working with planning types.

## Использование

Приложение запускается из Медиалога для изменения вида направления, связанного с выбранным приёмом пациента. После запуска отображаются данные пациента и приёма, текущий вид направления и доступные варианты. Выберите нужный вид и сохраните изменение.

![Использование приложения](docs/Использование.PNG)

## Настройка кнопки в тулбаре Медиалога

Чтобы запускать приложение непосредственно из интерфейса Медиалога, добавьте кнопку в тулбар и укажите параметры запуска, как показано на изображении ниже. В качестве команды запуска укажите исполняемый файл приложения, а в параметры передайте контекст текущего приёма и пациента.

![Настройки тулбара для кнопки «Сменить вид приёма пациенту»](docs/Настройки%20тулбара%20для%20кнопки%20Сменить%20вид%20приема%20пациенту.PNG)

## Launch parameters

The complete launch contract, including diagnostic flags and examples, is documented in [docs/launch-parameters.md](docs/launch-parameters.md).

The application retains every argument in its original order, including repeated keys, arguments without an equals sign, and the complete value after the first equals sign.

Recognized parameters:

- `AF_CURRENT_PLANNING`
- `AF_CURRENT_PLANNING_DATE`
- `AF_CURRENT_PLANNING_PATIENT`
- `ServerName`
- `DataBase`
- `user`
- `SHOW_DB_CONNECTION=true` (optional) displays the successful SQL Server connection details.
- `SHOW_LAUNCH_PARAMETERS=true` (optional) displays the complete list of arguments received from Medialog.

Both diagnostic panels are hidden by default and controlled independently. The values `true`, `1`, and `yes` enable the corresponding panel (case-insensitive).

The three `AF_CURRENT_PLANNING...` values are highlighted in the diagnostic view. `ServerName` and `DataBase` provide connection defaults. `user` is the Medialog application user's login. It is not a SQL Server authentication login and is never used as one.

Quote values that may contain spaces in the calling application's command line:

```text
AF_CURRENT_PLANNING=%AF_CURRENT_PLANNING% AF_CURRENT_PLANNING_DATE="%AF_CURRENT_PLANNING_DATE%" AF_CURRENT_PLANNING_PATIENT=%AF_CURRENT_PLANNING_PATIENT% ServerName="%Имя сервера БД%" DataBase="%Имя БД%" user="%Имя пользователя%"
```

## SQL Bridge

The Flutter application starts `Medialog.SqlBridge.exe` automatically. The bridge is a self-contained Windows x64 .NET process and is shipped next to the main executable. No separate .NET Runtime installation is required on the target workstation.

All SQL Server communication is routed through this bridge using a JSON Lines protocol over standard input/output. Diagnostic output is written to standard error. The Dart application does not use a SQL Server driver.

The SQL Bridge supports parameterized queries and transaction begin/commit/rollback. The application can now change the type on an existing referral document and synchronize its linked planning row in one transaction.

The planning screen now reads the launch-context appointment from `PLANNING` using `AF_CURRENT_PLANNING` and, when supplied, verifies `AF_CURRENT_PLANNING_PATIENT`. It displays the visit date/time, duration, patient identity snapshot, planning subject, reason, comments, arrival/cancellation state, and the referral document type resolved through `PATDIREC.PL_EXAM_ID`. The linked `PLANNING.PL_EXAM_ID` is shown as a consistency value.

Available appointment/referral types are loaded from `PL_EXAM` through `PL_SUBJ_EXAM` for the appointment's `PL_SUBJ_ID`. The eligibility query applies the `PL_SUROL` / `PL_EXROL` role filter and orders results by `EXAM_ORDER`. The current type is marked separately from the available list if it is no longer eligible. On save, the application backs up the complete `PATDIREC` and `PLANNING` rows into `MYMED_PATDIREC_BACKUP` and `MYMED_PLANNING_BACKUP`, updates both `PL_EXAM_ID` values atomically, verifies both values, and closes the popup only after commit. If zero or multiple referral documents are linked to the planning row, saving is disabled.

The connection dialog saves connection preferences in the current Windows user's AppData profile. Server, port, database, authentication mode, username and compatibility switches are remembered. SQL passwords are protected with Windows DPAPI for the current Windows user before being written to the settings file. On application startup, saved credentials are decrypted by the SQL Bridge and an automatic connection is attempted. A small green status indicator appears when the connection is established. The detailed connection card is shown only when `SHOW_DB_CONNECTION=true` is passed at launch.

The connection dialog exposes two independent compatibility controls:

- Managed SNI selects the alternate Windows networking implementation built into Microsoft.Data.SqlClient. It does not enable TLS 1.0/1.1.
- Legacy TLS compatibility is disabled by default. When explicitly enabled, FreeTDS may negotiate TLS 1.0 and lowers OpenSSL's cipher security level. This retry is limited to the SSL Provider socket-reset error 10054.
- TDS 4.2 compatibility is a separate, disabled-by-default option for SQL Server 6.x-era endpoints. TDS 4.2 sends the login packet without TLS protection and lacks modern data types. When enabled, it permits a FreeTDS retry after a SQL connection failure and adds TDS 4.2 after automatic negotiation.
- Both options are refused when Encrypt=true or TrustServerCertificate=false. FreeTDS first negotiates the highest supported TDS 7.x protocol.

The FreeTDS transport lives inside the SQL Bridge process. It supports SQL Server authentication and current-process Windows integrated authentication, executes SQL commands through DB-Library, decodes integer, floating-point, decimal, date/time, GUID, text and binary results, and supports transaction begin/commit/rollback. Fallback query parameters accept scalar JSON values (string, number, boolean or null); arrays and objects are rejected rather than coerced. The Flutter application still uses only the JSON Lines bridge protocol and does not load a Dart SQL driver.

The TLS compatibility option permits TLS 1.0 and lowers OpenSSL's cipher security level in the FreeTDS process. If the server forces session encryption, the negotiated TLS policy can also affect that encrypted session. The separate TDS 4.2 option permits a protocol whose login packet is not TLS-protected and which has fewer data types than TDS 7.x. TDS 4.2 sessions have no TLS protection. These are compatibility escape hatches, not security upgrades. Prefer updating the SQL Server TLS stack. No claim is made that every historical SQL Server release has been tested.

The build script downloads a pinned x64 FreeTDS DB-Library, verifies the binary's Git object id, includes the exact LGPL license text from the pinned FreeTDS 1.5.16 release, then load-tests the native library from the published bridge before assembling the release. The native DLL, corresponding FreeTDS source replacement file, OpenSSL license, FreeTDS license and third-party notices are included under the release's `native` directory.

## Build requirements

- Flutter SDK with Windows desktop support
- Visual Studio with the Desktop development with C++ workload
- .NET 10 SDK (used at build time only)
- Internet access for the first release build. No external archive extractor is required.

Build the release:

```powershell
.\\scripts\\build_release.ps1
```

The script publishes the self-contained SQL Bridge, analyzes and builds the Flutter application, and assembles the complete release in:

```text
out\\Medialog_Planning_Type_Switcher_v<version>
```

Only after all build and artifact checks succeed does the script increment the version in `pubspec.yaml`, commit that version change, and push it.

## Development

Generate the Windows runner once if it is absent:

```powershell
flutter create --platforms=windows --project-name planning_type_switcher .
```

Resolve dependencies and run:

```powershell
flutter pub get
flutter run -d windows -- AF_CURRENT_PLANNING=1381930 AF_CURRENT_PLANNING_DATE=12.01.2027 AF_CURRENT_PLANNING_PATIENT=70255
```

## Безопасность изменения записи

Порядок резервирования и изменения вида направления описан в [документе безопасности записи](docs/database-write-safety.md).
