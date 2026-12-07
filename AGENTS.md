# Narzędzia Dart / Flutter

- Do analizy statycznej, formatowania, poprawek i testów Dart/Flutter **zawsze używaj serwera MCP `dart-mcp-server`** zamiast uruchamiać `dart` lub `flutter` przez `run_command` (w trybie Default piaskownica blokuje `dart.bat` oraz dostęp do `AppData\Local\.dartServer`).
- Przed wywołaniem narzędzi z `dart-mcp-server` (np. `analyze_files`, `dart_fix`, `dart_format`, `run_tests`, `pub`) najpierw ustaw root projektu za pomocą `add_roots` dla `file:///c:/Users/kusoj/Desktop/Projekty/GoGoShawk/CameraMobile4Sport`.
- Jeśli konieczne jest użycie CLI (`dart` / `flutter`), nie uruchamiaj go w piaskownicy, tylko wskaż użycie `dart-mcp-server` lub poproś o uruchomienie poza piaskownicą.
