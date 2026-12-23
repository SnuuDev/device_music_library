import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'exceptions.dart';
import 'library_parser.dart';
import 'music_folder.dart';
import 'permission_status.dart';
import 'song.dart';

// Read-only access to the device's music library. Android only.
//
// Reading the library requires the audio permission. Errors are thrown as
// [MusicLibraryException], a missing permission as
// [MusicLibraryPermissionException].
class DeviceMusicLibrary {
  const DeviceMusicLibrary._();

  @visibleForTesting
  static const MethodChannel methodChannel = MethodChannel(
    'snuu.device_music_library/methods',
  );

  // Default `minDuration`. Meant to skip ringtones, notification sounds and
  // voice notes.
  static const Duration defaultMinDuration = Duration(seconds: 30);

  // JSON length in characters (about 800 songs) above which decoding runs in a
  // background isolate. Below it, starting an isolate costs more than
  // decoding.
  @visibleForTesting
  static const int isolateThreshold = 256 * 1000;

  // Returns the audio files on the device, sorted by title.
  //
  // * [minDuration]: files shorter than this are skipped.
  // * [onlyMusic]: set to `false` to include podcasts, audiobooks and other
  //   audio.
  // * [folderFilter]: applied in Dart after the MediaStore query. To change
  //   filters without rescanning, cache the unfiltered result and call
  //   [MusicFolderFilter.apply].
  //
  // Throws [MusicLibraryPermissionException] without permission and
  // [MusicLibraryException] for other failures.
  static Future<List<Song>> getSongs({
    Duration minDuration = defaultMinDuration,
    bool onlyMusic = true,
    MusicFolderFilter? folderFilter,
  }) async {
    final json = await _invoke(
      () => methodChannel.invokeMethod<String>('getSongsJson', <String, Object>{
        'minDurationMs': minDuration.inMilliseconds,
        'onlyMusic': onlyMusic,
      }),
    );
    if (json == null || json.isEmpty) return const <Song>[];

    final filter = folderFilter != null && folderFilter.isActive
        ? folderFilter
        : null;
    if (json.length <= isolateThreshold) return parseSongs(json, filter);

    // Isolate.run returns the result without copying it.
    final allowed = filter?.allowed.toList(growable: false) ?? const <String>[];
    final blocked = filter?.blocked.toList(growable: false) ?? const <String>[];
    try {
      return await Isolate.run(
        () => parseSongsWithRules(json, allowed, blocked),
      );
    } on RemoteError catch (e) {
      // Isolate.run throws RemoteError when the original error object cannot be
      // sent between isolates.
      throw MusicLibraryException('invalid_response', e.toString());
    }
  }

  // Returns the folders that contain music, sorted by name.
  //
  // [minDuration] and [onlyMusic] work as in [getSongs]. Counts include songs
  // that a [MusicFolderFilter] would hide.
  static Future<List<MusicFolder>> getFolders({
    Duration minDuration = defaultMinDuration,
    bool onlyMusic = true,
  }) async {
    final raw = await _invoke(
      () => methodChannel.invokeMethod<List<Object?>>(
        'getFolders',
        <String, Object>{
          'minDurationMs': minDuration.inMilliseconds,
          'onlyMusic': onlyMusic,
        },
      ),
    );
    if (raw == null) return const <MusicFolder>[];

    final folders = <MusicFolder>[];
    for (final item in raw) {
      if (item is! Map) continue;
      final path = item['path'];
      if (path is! String || path.isEmpty) continue;
      final count = item['count'];
      folders.add(
        MusicFolder(
          path: path,
          count: count is num && count > 0 ? count.toInt() : 0,
        ),
      );
    }
    folders.sort((a, b) {
      final byName = a.name.toLowerCase().compareTo(b.name.toLowerCase());
      return byName != 0 ? byName : a.path.compareTo(b.path);
    });
    return folders;
  }

  // Returns a string that changes when the music library changes. Cache it
  // with the result of [getSongs] and rescan only when it differs.
  //
  // The value depends on [minDuration] and [onlyMusic]. An active
  // [folderFilter] appends `|ff:` and its [MusicFolderFilter.cacheKey]. Pass
  // one only if you cache filtered songs.
  //
  // Returns `null` without permission, on errors and on unsupported platforms.
  // Treat `null` as an invalid cache.
  //
  // On Android 10 and older the signature uses the file count and newest
  // modification time, so it misses changes that keep both the same.
  static Future<String?> getLibrarySignature({
    Duration minDuration = defaultMinDuration,
    bool onlyMusic = true,
    MusicFolderFilter? folderFilter,
  }) async {
    final String? base;
    try {
      base = await methodChannel.invokeMethod<String>(
        'getLibrarySignature',
        <String, Object>{
          'minDurationMs': minDuration.inMilliseconds,
          'onlyMusic': onlyMusic,
        },
      );
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
    if (base == null) return null;
    if (folderFilter == null || !folderFilter.isActive) return base;
    return '$base|ff:${folderFilter.cacheKey}';
  }

  // Returns the cover of the song at [uri] (see [Song.uri]) as JPEG bytes.
  //
  // [size] is the maximum length of the longest side in pixels, clamped to
  // 32..2048. Returns `null` when there is no cover or it cannot be decoded.
  static Future<Uint8List?> getAlbumArt(String uri, {int size = 512}) async {
    if (uri.isEmpty) return null;
    final bytes = await _invoke(
      () => methodChannel.invokeMethod<Uint8List>(
        'getAlbumArt',
        <String, Object>{'uri': uri, 'size': size.clamp(32, 2048).toInt()},
      ),
    );
    return bytes == null || bytes.isEmpty ? null : bytes;
  }

  // Returns the permission state without showing a dialog.
  //
  // Does not report [MusicLibraryPermission.permanentlyDenied], because
  // Android only reveals it after [requestPermission].
  static Future<MusicLibraryPermission> getPermissionStatus() async {
    final value = await _invoke(
      () => methodChannel.invokeMethod<String>('getPermissionStatus'),
    );
    return _parseStatus(value);
  }

  // Shows the system permission dialog if needed and returns the result.
  //
  // Throws a [MusicLibraryException] with code `no_activity` if no Activity is
  // running, or `request_in_progress` if a request is already running.
  static Future<MusicLibraryPermission> requestPermission() async {
    final value = await _invoke(
      () => methodChannel.invokeMethod<String>('requestPermission'),
    );
    return _parseStatus(value);
  }

  // Opens this app's page in the system settings. Returns `false` if it cannot
  // be opened.
  static Future<bool> openAppSettings() async {
    final opened = await _invoke(
      () => methodChannel.invokeMethod<bool>('openAppSettings'),
    );
    return opened ?? false;
  }

  static MusicLibraryPermission _parseStatus(String? value) {
    switch (value) {
      case 'granted':
        return MusicLibraryPermission.granted;
      case 'permanentlyDenied':
        return MusicLibraryPermission.permanentlyDenied;
      default:
        return MusicLibraryPermission.denied;
    }
  }

  static Future<T> _invoke<T>(Future<T> Function() call) async {
    try {
      return await call();
    } on PlatformException catch (e) {
      if (e.code == 'permission_denied') {
        throw MusicLibraryPermissionException(e.message);
      }
      throw MusicLibraryException(e.code, e.message);
    } on MissingPluginException {
      throw const MusicLibraryException(
        'unsupported_platform',
        'device_music_library is only available on Android.',
      );
    }
  }
}
