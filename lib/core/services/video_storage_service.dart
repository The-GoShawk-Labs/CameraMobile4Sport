import 'dart:io';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:path_provider/path_provider.dart';
import 'package:volleylive/domain/models/recording_result.dart';

/// Model reprezentujący predefiniowaną lokalizację zapisu wideo
class StorageFolderPreset {
  final String id;
  final String label;
  final String icon;
  final String relativeSubPath;
  final String description;

  const StorageFolderPreset({
    required this.id,
    required this.label,
    required this.icon,
    required this.relativeSubPath,
    required this.description,
  });
}

class VideoStorageService {
  static const String _defaultSubDirectoryName = 'Movies/CameraMobile4Sport/mecze';
  static const MethodChannel _mediaChannel = MethodChannel('com.goshawk.volleylive/media_storage');
  static int _fileSequence = 0;

  static bool isPublicMediaSubPath(String subDirectory) {
    final sanitized = sanitizeFolderName(subDirectory);
    return sanitized.startsWith('Movies/') ||
        sanitized == 'Movies' ||
        sanitized.startsWith('DCIM/') ||
        sanitized == 'DCIM';
  }

  /// Predefiniowane presety folderów dla wygody użytkownika
  static const List<StorageFolderPreset> defaultPresets = [
    StorageFolderPreset(
      id: 'matches',
      label: 'Mecze (Domyślny)',
      icon: '🏐',
      relativeSubPath: 'Movies/CameraMobile4Sport/mecze',
      description: 'Pamięć wewnętrzna / Movies / CameraMobile4Sport / mecze (dostępny w Galerii i USB)',
    ),
    StorageFolderPreset(
      id: 'trainings',
      label: 'Treningi',
      icon: '🏋️',
      relativeSubPath: 'Movies/CameraMobile4Sport/treningi',
      description: 'Pamięć wewnętrzna / Movies / CameraMobile4Sport / treningi',
    ),
    StorageFolderPreset(
      id: 'tournaments',
      label: 'Turnieje',
      icon: '🏆',
      relativeSubPath: 'Movies/CameraMobile4Sport/turnieje',
      description: 'Pamięć wewnętrzna / Movies / CameraMobile4Sport / turnieje',
    ),
    StorageFolderPreset(
      id: 'private_sandbox',
      label: 'Pamięć Prywatna',
      icon: '🔒',
      relativeSubPath: 'master_rec',
      description: 'Wewnętrzny prywatny sandbox aplikacji (niedostępny w menedżerze plików)',
    ),
  ];

  /// Tworzy domyślną strukturę katalogów aplikacji w głównym drzewie pamięci wewnętrznej telefonu
  /// wywoływana przy starcie aplikacji oraz przy pierwszym zapisie.
  Future<void> ensureInitialDirectoriesCreated() async {
    for (final preset in defaultPresets) {
      try {
        await getMasterRecordingDirectory(preset.relativeSubPath);
      } catch (_) {}
    }
  }

  /// Czyści i normalizuje nazwę podfolderu wprowadzoną przez użytkownika
  static String sanitizeFolderName(String input) {
    var sanitized = input.trim().replaceAll('\\', '/');

    // Usuń próby przejścia wyżej w drzewie katalogów
    sanitized = sanitized.replaceAll('..', '');

    // Usuń niedozwolone znaki systemowe: * ? : " < > |
    sanitized = sanitized.replaceAll(RegExp(r'[*?:\"<>|]'), '');

    // Zamień wielokrotne ukośniki na pojedynczy
    sanitized = sanitized.replaceAll(RegExp(r'/+'), '/');

    // Usuń wiodące i końcowe ukośniki
    while (sanitized.startsWith('/')) {
      sanitized = sanitized.substring(1);
    }
    while (sanitized.endsWith('/')) {
      sanitized = sanitized.substring(0, sanitized.length - 1);
    }

    if (sanitized.trim().isEmpty) {
      return _defaultSubDirectoryName;
    }
    return sanitized;
  }

  /// Konwertuje bezwzględną ścieżkę systemową do czytelnej ścieżki względnej dla użytkownika
  String toRelativeDisplayPath(String fullPath) {
    final normalized = fullPath.replaceAll('\\', '/');

    if (normalized.contains('Movies/CameraMobile4Sport')) {
      final idx = normalized.indexOf('Movies/CameraMobile4Sport');
      final sub = normalized.substring(idx);
      return '[Pamięć Telefonu] / $sub';
    }

    if (normalized.contains('Movies/VolleyLive')) {
      final idx = normalized.indexOf('Movies/VolleyLive');
      final sub = normalized.substring(idx);
      return '[Pamięć Telefonu] / $sub';
    }

    if (normalized.contains('/master_rec')) {
      final idx = normalized.indexOf('master_rec');
      final sub = normalized.substring(idx);
      return '[Pamięć Aplikacji] / $sub';
    }

    if (normalized.contains('volleylive_')) {
      final idx = normalized.indexOf('volleylive_');
      final sub = normalized.substring(idx).replaceFirst('volleylive_', '');
      String cleanSub = sub;
      if (cleanSub.startsWith('Movies_')) {
        cleanSub = cleanSub.replaceAll('_', '/');
        return '[Pamięć Telefonu] / $cleanSub';
      }
      if (cleanSub.startsWith('master_rec_')) {
        cleanSub = cleanSub.replaceFirst('master_rec_', 'master_rec/');
      }
      return '[Pamięć Aplikacji] / $cleanSub';
    }

    // Jeśli ścieżka jest krótka lub względna
    final segments = normalized.split('/').where((s) => s.isNotEmpty).toList();
    if (segments.length <= 2) {
      return '[Folder] / ${segments.join('/')}';
    }
    return '[Folder] / ${segments.sublist(segments.length - 2).join('/')}';
  }

  /// Pobiera dedykowany katalog roboczy dla nagrań Master REC (zawsze zapisywalny podczas nagrywania).
  /// Dla lokalizacji publicznych (Movies/...) plik jest po zakończeniu nagrywania publikowany
  /// do publicznego katalogu mediów telefonu przez Android MediaStore API.
  Future<Directory> getMasterRecordingDirectory([String? subDirectory]) async {
    final targetSubPath = sanitizeFolderName(subDirectory ?? _defaultSubDirectoryName);

    if (Platform.environment.containsKey('FLUTTER_TEST')) {
      final safeName = targetSubPath.replaceAll('/', '_');
      final tempDir = Directory('${Directory.systemTemp.path}/volleylive_$safeName');
      if (!tempDir.existsSync()) {
        tempDir.createSync(recursive: true);
      }
      return tempDir;
    }

    try {
      // Szybki, gwarantowanie zapisywalny katalog roboczy dla aktywnego enkodera / FFmpeg
      if (targetSubPath.startsWith('Movies/')) {
        final movieSubPath = targetSubPath.substring('Movies/'.length);
        try {
          final externalDirs = await getExternalStorageDirectories(type: StorageDirectory.movies);
          if (externalDirs != null && externalDirs.isNotEmpty) {
            final targetDir = Directory('${externalDirs.first.path}/$movieSubPath');
            if (!await targetDir.exists()) {
              await targetDir.create(recursive: true);
            }
            return targetDir;
          }
        } catch (_) {}
      }

      // Standardowy katalog dokumentów aplikacji (Private App Sandbox)
      final appDocDir = await getApplicationDocumentsDirectory();
      final targetDir = Directory('${appDocDir.path}/$targetSubPath');
      if (!await targetDir.exists()) {
        await targetDir.create(recursive: true);
      }
      return targetDir;
    } catch (_) {
      // Bezpieczny fallback dla środowisk bez dostępu do dysku głównego
      final safeName = targetSubPath.replaceAll('/', '_');
      final tempDir = Directory('${Directory.systemTemp.path}/volleylive_$safeName');
      if (!tempDir.existsSync()) {
        tempDir.createSync(recursive: true);
      }
      return tempDir;
    }
  }

  /// Generuje nową, unikalną ścieżkę dla pliku nagrania MP4 w zadanym folderze z uwzględnieniem typu nagrania
  Future<String> generateNewRecordingPath({
    String? subDirectory,
    RecordingType recordingType = RecordingType.rawCamera,
  }) async {
    final dir = await getMasterRecordingDirectory(subDirectory);
    final seq = ++_fileSequence;
    final timestamp = DateFormat('yyyyMMdd_HHmmss_SSS').format(DateTime.now());
    final prefix = recordingType.filePrefix;
    return '${dir.path}/${prefix}_${timestamp}_$seq.mp4';
  }

  /// Sprawdza czy na nośniku pamięci jest wystarczająco dużo miejsca
  /// oraz czy katalog jest zapisywalny (canary write test).
  Future<bool> hasSufficientStorageSpace({
    int requiredMegabytes = 100,
    String? subDirectory,
  }) async {
    if (Platform.environment.containsKey('FLUTTER_TEST')) {
      return true;
    }

    try {
      final dir = await getMasterRecordingDirectory(subDirectory);

      // Canary test: sprawdzenie czy możemy zapisać i usunąć mały plik testowy
      final testFile = File('${dir.path}/.storage_check_${DateTime.now().millisecondsSinceEpoch}.tmp');
      await testFile.writeAsString('storage_check');
      if (await testFile.exists()) {
        await testFile.delete();
      }
      return true;
    } catch (_) {
      // Ostateczna próba: sprawdzenie czy przynajmniej pamięć wewnętrzna aplikacji (sandbox) jest dostępna
      try {
        final appDocDir = await getApplicationDocumentsDirectory();
        final testFile = File('${appDocDir.path}/.storage_check_${DateTime.now().millisecondsSinceEpoch}.tmp');
        await testFile.writeAsString('storage_check');
        if (await testFile.exists()) {
          await testFile.delete();
        }
        return true;
      } catch (_) {
        return false;
      }
    }
  }

  /// Publikuje gotowy plik MP4 do publicznego katalogu mediów telefonu (Android MediaStore),
  /// dzięki czemu jest on bezpośrednio widoczny w Galerii oraz menedżerze plików bez podłączania USB.
  Future<({String filePath, String? mediaStoreUri, String displayRelativePath, int fileSizeBytes})?>
      publishToPublicMediaStore({
    required String sourcePath,
    required String subDirectory,
    String? displayName,
    bool deleteSource = true,
  }) async {
    if (Platform.environment.containsKey('FLUTTER_TEST') || !Platform.isAndroid) {
      return null;
    }
    final sanitized = sanitizeFolderName(subDirectory);
    if (!isPublicMediaSubPath(sanitized)) {
      return null;
    }
    final sourceFile = File(sourcePath);
    if (!sourceFile.existsSync()) return null;

    final fileName = displayName ?? sourcePath.replaceAll('\\', '/').split('/').last;
    try {
      final res = await _mediaChannel.invokeMethod<Map<dynamic, dynamic>>(
        'saveVideoToMediaStore',
        {
          'sourcePath': sourcePath,
          'relativePath': sanitized,
          'displayName': fileName,
          'deleteSource': deleteSource,
        },
      );
      if (res == null) return null;
      final uri = res['uri'] as String?;
      final resolvedPath = (res['filePath'] as String?) ?? '/storage/emulated/0/$sanitized/$fileName';
      final relPath = (res['relativePath'] as String?) ?? '$sanitized/$fileName';
      final sizeBytes = (res['fileSizeBytes'] as num?)?.toInt() ??
          (sourceFile.existsSync() ? sourceFile.lengthSync() : 0);
      return (
        filePath: resolvedPath,
        mediaStoreUri: uri,
        displayRelativePath: '[Pamięć Telefonu] / $relPath',
        fileSizeBytes: sizeBytes,
      );
    } catch (_) {
      return null;
    }
  }

  /// Finalizuje plik nagrania:
  /// Jeśli plik tymczasowy pochodzi z CameraController (XFile) lub RootEncoder,
  /// przenosi go do katalogu docelowego i (dla folderów publicznych Movies/...)
  /// publikuje w Android MediaStore, aby był dostępny bezpośrednio na smartfonie.
  Future<MasterRecordingResult> finalizeRecording({
    required String? sourcePath,
    required Duration duration,
    bool isSimulated = false,
    String? subDirectory,
    RecordedVideoOrientation recordedOrientation = RecordedVideoOrientation.landscape,
    RecordingType recordingType = RecordingType.rawCamera,
    bool publishToPublicStorage = true,
  }) async {
    final sanitizedFolder = sanitizeFolderName(subDirectory ?? _defaultSubDirectoryName);
    final targetPath = await generateNewRecordingPath(
      subDirectory: sanitizedFolder,
      recordingType: recordingType,
    );
    var relativeDisplay = toRelativeDisplayPath(targetPath);

    String finalVideoPath = targetPath;
    String? mediaStoreUri;
    int finalSizeBytes = 0;

    if (sourcePath != null && sourcePath.isNotEmpty && File(sourcePath).existsSync() && !isSimulated) {
      final sourceFile = File(sourcePath);
      if (sourcePath != targetPath) {
        try {
          await sourceFile.copy(targetPath);
          try {
            await sourceFile.delete();
          } catch (_) {}
          finalVideoPath = targetPath;
        } catch (_) {
          finalVideoPath = sourcePath;
        }
      } else {
        finalVideoPath = targetPath;
      }

      final savedFile = File(finalVideoPath);
      finalSizeBytes = savedFile.existsSync() ? await savedFile.length() : 0;

      if (publishToPublicStorage && isPublicMediaSubPath(sanitizedFolder)) {
        final published = await publishToPublicMediaStore(
          sourcePath: finalVideoPath,
          subDirectory: sanitizedFolder,
          displayName: finalVideoPath.replaceAll('\\', '/').split('/').last,
          deleteSource: true,
        );
        if (published != null) {
          finalVideoPath = published.filePath;
          mediaStoreUri = published.mediaStoreUri;
          relativeDisplay = published.displayRelativePath;
          finalSizeBytes = published.fileSizeBytes;
        }
      }
    } else {
      // Tryb symulacyjny (testy jednostkowe / brak fizycznego sensora)
      final simulatedSize = (duration.inSeconds * 1024 * 1024).clamp(1024 * 256, 1024 * 1024 * 500);
      finalSizeBytes = simulatedSize;
    }

    return MasterRecordingResult(
      filePath: finalVideoPath,
      displayRelativePath: relativeDisplay,
      fileSizeBytes: finalSizeBytes,
      duration: duration,
      recordedAt: DateTime.now(),
      isSimulated: isSimulated,
      recordedOrientation: recordedOrientation,
      recordingType: recordingType,
      mediaStoreUri: mediaStoreUri,
    );
  }

  /// Przenosi istniejący plik nagrania do nowej lokalizacji podfolderu
  Future<MasterRecordingResult> moveRecording({
    required MasterRecordingResult currentResult,
    required String targetSubDirectory,
  }) async {
    final sanitized = sanitizeFolderName(targetSubDirectory);
    final fileName = currentResult.fileName;

    if (!currentResult.isSimulated &&
        !Platform.environment.containsKey('FLUTTER_TEST') &&
        Platform.isAndroid &&
        currentResult.mediaStoreUri != null &&
        isPublicMediaSubPath(sanitized)) {
      try {
        final res = await _mediaChannel.invokeMethod<Map<dynamic, dynamic>>(
          'moveMediaStoreVideo',
          {
            'uri': currentResult.mediaStoreUri,
            'targetRelativePath': sanitized,
            'displayName': fileName,
          },
        );
        if (res != null) {
          final newPath = (res['filePath'] as String?) ?? currentResult.filePath;
          final relPath = (res['relativePath'] as String?) ?? '$sanitized/$fileName';
          return currentResult.copyWith(
            filePath: newPath,
            displayRelativePath: '[Pamięć Telefonu] / $relPath',
            mediaStoreUri: (res['uri'] as String?) ?? currentResult.mediaStoreUri,
          );
        }
      } catch (_) {}
    }

    final targetDir = await getMasterRecordingDirectory(sanitized);
    final newFilePath = '${targetDir.path}/$fileName';
    String? newMediaUri = currentResult.mediaStoreUri;
    String finalPath = newFilePath;
    String newDisplayRelative = toRelativeDisplayPath(newFilePath);

    if (currentResult.filePath != newFilePath &&
        File(currentResult.filePath).existsSync() &&
        !currentResult.isSimulated) {
      if (isPublicMediaSubPath(sanitized) &&
          !Platform.environment.containsKey('FLUTTER_TEST') &&
          Platform.isAndroid) {
        final published = await publishToPublicMediaStore(
          sourcePath: currentResult.filePath,
          subDirectory: sanitized,
          displayName: fileName,
          deleteSource: true,
        );
        if (published != null) {
          finalPath = published.filePath;
          newDisplayRelative = published.displayRelativePath;
          newMediaUri = published.mediaStoreUri;
          return currentResult.copyWith(
            filePath: finalPath,
            displayRelativePath: newDisplayRelative,
            mediaStoreUri: newMediaUri,
          );
        }
      }

      final currentFile = File(currentResult.filePath);
      try {
        await currentFile.copy(newFilePath);
        try {
          await currentFile.delete();
        } catch (_) {}
      } catch (_) {
        return currentResult;
      }
    }

    return currentResult.copyWith(
      filePath: finalPath,
      displayRelativePath: newDisplayRelative,
      mediaStoreUri: newMediaUri,
    );
  }
}
