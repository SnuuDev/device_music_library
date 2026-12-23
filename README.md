<div align="center">

<img src="https://raw.githubusercontent.com/SnuuDev/device_music_library/main/docs/head_banner.png" alt="device_music_library" width="100%">

# device_music_library

**Fast, read-only access to the Android MediaStore for Flutter music apps.**

[![pub package](https://img.shields.io/pub/v/device_music_library?style=flat-square)](https://pub.dev/packages/device_music_library)
[![Platform](https://img.shields.io/badge/platform-Android-3DDC84?style=flat-square&logo=android&logoColor=white)](#requirements)
[![Flutter](https://img.shields.io/badge/Flutter-3.47%2B-02569B?style=flat-square&logo=flutter&logoColor=white)](#requirements)
[![Dart](https://img.shields.io/badge/Dart-3.13%2B-0175C2?style=flat-square&logo=dart&logoColor=white)](#requirements)
[![minSdk](https://img.shields.io/badge/minSdk-21-blueviolet?style=flat-square)](#requirements)
[![License](https://img.shields.io/badge/license-MIT-blue?style=flat-square)](LICENSE)

</div>

[Quick start](#quick-start) · [Permissions](#permissions) · [Folder filter](#folder-filter) · [Caching](#caching-the-library) · [API](#api-at-a-glance) · [Errors](#errors)

## Why device_music_library?

|     | Feature           | What you get                                                      |
| :-: | ----------------- | ----------------------------------------------------------------- |
| 🎵  | **Songs**         | Title, artist, album, duration, `content://` URI, folder and more |
| 📁  | **Folders**       | List music folders, then allow or block any of them               |
| 🖼️  | **Album art**     | JPEG bytes at the size you ask for                                |
| ⚡  | **Smart caching** | A cheap library signature tells you when to rescan                |
| 🧵  | **Smooth UI**     | Large libraries are decoded and filtered in a background isolate  |
| 🔐  | **Permissions**   | Check, request and open app settings, no extra package needed     |

It does **not** play audio, download anything or write to the library. Pair it with a player such as [`just_audio`](https://pub.dev/packages/just_audio).

## Quick start

Install the package:

```sh
flutter pub add device_music_library
```

Ask for permission and load the library:

```dart
import 'package:device_music_library/device_music_library.dart';

Future<List<Song>> loadLibrary() async {
  var status = await DeviceMusicLibrary.getPermissionStatus();
  if (status != MusicLibraryPermission.granted) {
    status = await DeviceMusicLibrary.requestPermission();
  }
  if (status != MusicLibraryPermission.granted) return const <Song>[];

  return DeviceMusicLibrary.getSongs(); // sorted by title
}
```

Play a song with `just_audio` (add it to your app separately):

```dart
final player = AudioPlayer();
await player.setAudioSource(AudioSource.uri(Uri.parse(song.uri)));
await player.play();
```

Get folders and a cover:

```dart
final folders = await DeviceMusicLibrary.getFolders();
final cover = await DeviceMusicLibrary.getAlbumArt(song.uri, size: 256);
```

`getSongs` and `getFolders` accept `minDuration` (default 30 seconds, to skip ringtones and voice notes) and `onlyMusic` (default `true`).

## API at a glance

| Method on `DeviceMusicLibrary`                                | Returns                          |
| ------------------------------------------------------------- | -------------------------------- |
| `getSongs({minDuration, onlyMusic, folderFilter})`            | `Future<List<Song>>`             |
| `getFolders({minDuration, onlyMusic})`                        | `Future<List<MusicFolder>>`      |
| `getAlbumArt(uri, {size})`                                    | `Future<Uint8List?>`             |
| `getLibrarySignature({minDuration, onlyMusic, folderFilter})` | `Future<String?>`                |
| `getPermissionStatus()`                                       | `Future<MusicLibraryPermission>` |
| `requestPermission()`                                         | `Future<MusicLibraryPermission>` |
| `openAppSettings()`                                           | `Future<bool>`                   |

## Requirements

| Platform          | Supported                                                                                               |
| ----------------- | ------------------------------------------------------------------------------------------------------- |
| Android           | Yes                                                                                                     |
| iOS, web, desktop | No. Calls throw `MusicLibraryException('unsupported_platform')` (`getLibrarySignature` returns `null`). |

|                                             | Version                                                         |
| ------------------------------------------- | --------------------------------------------------------------- |
| Flutter                                     | 3.47 or newer                                                   |
| Dart                                        | 3.13 or newer                                                   |
| Android `minSdk` of the plugin              | 21 (Android 5.0)                                                |
| Android `compileSdk`                        | 36                                                              |
| Android Gradle Plugin / Kotlin / JVM target | 9.1.0 / 2.4.0 / 17 (as generated by Flutter 3.47.2 for plugins) |

The plugin code works from Android 5.0, but your app's own `minSdk` decides the
effective minimum. Flutter's current app template uses API 24.

## Permissions

The plugin's manifest already declares what it needs and Gradle merges it into
your app. You do not have to add anything.

| Android version            | Permission requested at runtime                              |
| -------------------------- | ------------------------------------------------------------ |
| 13 (API 33) and newer      | `READ_MEDIA_AUDIO`                                           |
| 6 (API 23) to 12L (API 32) | `READ_EXTERNAL_STORAGE` (declared with `maxSdkVersion="32"`) |
| 5.x (API 21-22)            | none, granted at install time                                |

No broad storage permission (`MANAGE_EXTERNAL_STORAGE`) is used or needed.

```dart
var status = await DeviceMusicLibrary.getPermissionStatus();
if (status != MusicLibraryPermission.granted) {
  status = await DeviceMusicLibrary.requestPermission();
}
if (status == MusicLibraryPermission.permanentlyDenied) {
  await DeviceMusicLibrary.openAppSettings();
}
```

`getPermissionStatus` never returns `permanentlyDenied`; Android only reveals
that after a request. If the user revokes the permission while the app runs,
the next call throws `MusicLibraryPermissionException` (and
`getLibrarySignature` returns `null`).

## Missing metadata

`artist` and `album` are never empty or `null`. When a file has no usable value
(`null`, empty, whitespace-only, or the `<unknown>` placeholder Android uses)
they are `Song.unknownLabel`, which is `'Unknown'`. Compare against it if you
want to localise the text. `title` falls back to the file name, then to
`Song.unknownLabel`. Other text values you get are exactly what Android
reports.

## Folder filter

```dart
final filter = MusicFolderFilter(
  allowed: {'/storage/emulated/0/Music'},
  blocked: {'/storage/emulated/0/Music/Podcasts'},
);
final songs = await DeviceMusicLibrary.getSongs(folderFilter: filter);
```

- If `allowed` is not empty, only songs in an allowed folder (or its
  sub-folders) are shown.
- Songs in a blocked folder (or its sub-folders) are hidden.
- The most specific rule wins. A path in both sets counts as allowed.
- Songs with an unknown folder are hidden when `allowed` is not empty.
- Trailing slashes are ignored.

`MusicFolderFilter` is immutable: the constructor copies the sets, and
`filter.allowed` / `filter.blocked` are unmodifiable. Use `withRule` to derive
a changed filter, and `MusicFolderFilter.none` for "no filter". The constructor
is a factory, so it cannot be used in a `const` expression.

The filter is applied in Dart, **not** by MediaStore. Large libraries are
decoded and filtered in a background isolate.

## Caching the library

Reading a big library takes a moment. Cache it and use the signature to know
whether the cache is still valid:

```dart
final signature = await DeviceMusicLibrary.getLibrarySignature();
if (signature != null && signature == cachedSignature) {
  songs = cachedSongs;
} else {
  songs = await DeviceMusicLibrary.getSongs();
  // store songs (Song.toMap) and signature
}
```

The signature is cheap (no full scan), stable across launches, and changes when
the library or the query options (`minDuration`, `onlyMusic`) change. Treat
`null` as "cache invalid".

There are two ways to deal with a folder filter. Pick one:

1. **Cache the unfiltered library (recommended).** Call `getSongs()` and
   `getLibrarySignature()` without a filter, and apply the filter locally:

   ```dart
   final visible = filter.apply(songs);
   ```

   Changing the filter touches neither the MediaStore nor the cache, so it can
   never show stale results. The cost is storing songs you may hide.

2. **Cache the filtered result.** Pass the same filter to both calls:

   ```dart
   final signature = await DeviceMusicLibrary.getLibrarySignature(folderFilter: filter);
   ```

   For a filter with rules the signature is `<media signature>|ff:<key>`, where
   the key is `filter.cacheKey`. A different filter gives a different
   signature, so a cache built with another filter does not match. Without a
   filter (or with `MusicFolderFilter.none`) the value is the plain media
   signature. The key is computed in Dart and costs nothing; it is a 64-bit
   digest, so a collision between two different filters is theoretically
   possible but about 1 in 2^64.

On Android 10 and older the signature uses the song count and the newest
modification time, so it can miss a change that keeps both identical (for
example replacing a file by an older one). From Android 11 it uses the
MediaStore generation, which changes on every media change (including photos
and videos, so it can invalidate more often than strictly needed).

## Album art

`getAlbumArt(song.uri, size: 256)` returns JPEG bytes whose longest side is at
most `size` (32 to 2048; smaller images are not enlarged), or `null` when the
song has no cover or the cover cannot be decoded. The bytes are never in
another format. Transparent covers are placed on a white background. The cover
is taken from the embedded picture, then from the ID3 tag (the front cover is
preferred when a file has several pictures), then from the system thumbnail.
Only `content://` URIs are accepted.

Covers are not cached by the plugin and each request opens the file, so cache
the bytes in your app (or use `Image.memory` in a widget that keeps its
`Future`, as in the example).

## Errors

Every failure is a `MusicLibraryException` with a `code`. A missing permission
is the subclass `MusicLibraryPermissionException`.

| Code                   | Meaning                                                        |
| ---------------------- | -------------------------------------------------------------- |
| `permission_denied`    | The audio permission is not granted.                           |
| `query_failed`         | The MediaStore query failed.                                   |
| `art_failed`           | Reading a cover failed.                                        |
| `invalid_argument`     | An argument was rejected (for example a non-`content://` URI). |
| `no_activity`          | A permission request needs a running Activity.                 |
| `request_in_progress`  | A permission request is already running.                       |
| `cancelled`            | The Activity was destroyed during a permission request.        |
| `request_failed`       | The permission request could not be started.                   |
| `detached`             | The plugin is detached from the Flutter engine.                |
| `invalid_response`     | The native side returned data that cannot be parsed.           |
| `unsupported_platform` | Not running on Android.                                        |

`Song.listFromJson` skips entries that are not JSON objects or have no `uri`.

## Known limitations

- The folder of a song comes from the MediaStore `DATA` column. If a device
  reports no path, `Song.folder` is empty and the folder rules cannot match it.
- Songs are sorted by the MediaStore (`ORDER BY title`); the exact order for
  mixed-case or accented titles depends on the device.
- ID3v2.2 tags and compressed or encrypted ID3 frames are not read for covers
  (the system's own cover extraction still applies).
- `getLibrarySignature` waits behind a running `getSongs` call.
- Songs are loaded as one list, so the library has to fit in memory.

## Tests

Run from the repository root:

```sh
flutter test                                              # Dart tests
cd example && flutter create --platforms=android . && cd .. # once
cd example/android && ./gradlew :device_music_library:testDebugUnitTest   # Kotlin tests
```

## License

MIT. See [LICENSE](LICENSE).

With Love [Snuu](https://gitgub.com/SnuuDev)
