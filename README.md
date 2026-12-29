# Medialog Planning Type Switcher

A Windows desktop utility for working with planning types.

## Current prototype

The first prototype verifies command-line argument delivery from the calling application.

Recognized arguments:

- `AF_CURRENT_PLANNING`
- `AF_CURRENT_PLANNING_DATE`
- `AF_CURRENT_PLANNING_PATIENT`

All received command-line arguments are displayed in the main window. The settings icon opens a prototype database connection dialog.

Database connectivity, persistent settings, data loading, and record modification are not enabled in this prototype.

## Development

Requirements:

- Flutter SDK with Windows desktop support
- Visual Studio with the Desktop development with C++ workload

Generate the Windows runner once:

```powershell
flutter create --platforms=windows --project-name planning_type_switcher .
```

Run:

```powershell
flutter pub get
flutter run -d windows -- AF_CURRENT_PLANNING=1381930 AF_CURRENT_PLANNING_DATE=12.01.2027 AF_CURRENT_PLANNING_PATIENT=70255
```

Build:

```powershell
flutter build windows --release
```
