import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'exceptions.dart';

// An audio file in the Android MediaStore.
@immutable
class Song {
  const Song({
    required this.id,
    required this.title,
    required this.displayName,
    required this.artist,
    required this.album,
    required this.albumId,
    required this.duration,
    required this.uri,
    required this.dateAdded,
    required this.dateModified,
    required this.mimeType,
    required this.sizeBytes,
    required this.folder,
    this.year,
    this.track,
  });

  // Builds a song from a native or [toMap] map. Wrong-typed values become
  // defaults. Null, blank and `<unknown>` text counts as missing.
  //
  // Takes any `Map` because Hive and `jsonDecode` do not return typed maps.
  factory Song.fromMap(Map<Object?, Object?> map) {
    final year = _intOf(map['year']);
    final track = _intOf(map['track']);
    final displayName = _metadataOrNull(map['displayName']) ?? unknownLabel;
    final durationMs = _intOf(map['duration']);

    return Song(
      id: _intOf(map['id']),
      title: _metadataOrNull(map['title']) ?? displayName,
      displayName: displayName,
      artist: _metadataOrNull(map['artist']) ?? unknownLabel,
      album: _metadataOrNull(map['album']) ?? unknownLabel,
      albumId: _intOf(map['albumId']),
      duration: Duration(milliseconds: durationMs < 0 ? 0 : durationMs),
      uri: _stringOf(map['uri']),
      dateAdded: _dateOf(map['dateAdded']),
      dateModified: _dateOf(map['dateModified']),
      year: year > 0 ? year : null,
      track: track > 0 ? track : null,
      mimeType: _stringOf(map['mimeType']),
      sizeBytes: _intOf(map['size']),
      folder: _stringOf(map['folder']),
    );
  }

  // Decodes a JSON array of songs. Skips entries that are not objects or have
  // no `uri`, since they cannot be played.
  //
  // Throws a [MusicLibraryException] with code `invalid_response` if [json] is
  // not a valid JSON array.
  static List<Song> listFromJson(String json) {
    final Object? decoded;
    try {
      decoded = jsonDecode(json);
    } on FormatException catch (e) {
      throw MusicLibraryException(
        'invalid_response',
        'The songs payload is not valid JSON: ${e.message}',
      );
    }
    if (decoded is! List) {
      throw MusicLibraryException(
        'invalid_response',
        'Expected a JSON array of songs but got ${decoded.runtimeType}.',
      );
    }

    final result = <Song>[];
    for (final item in decoded) {
      if (item is! Map) continue;
      final song = Song.fromMap(item);
      if (song.uri.isNotEmpty) result.add(song);
    }
    return result;
  }

  // Used for a missing [title], [displayName], [artist] or [album]. Compare
  // against it to localise your UI.
  static const String unknownLabel = 'Unknown';

  // MediaStore.UNKNOWN_STRING, which Android uses for missing tags.
  static const String _androidUnknown = '<unknown>';

  // Largest value DateTime.fromMillisecondsSinceEpoch accepts.
  static const int _maxDateMillis = 8640000000000000;

  // MediaStore `_ID` of the audio file.
  final int id;

  // Falls back to [displayName] when the title tag is missing.
  final String title;

  // File name, for example `track01.mp3`. [unknownLabel] if the system has
  // none.
  final String displayName;

  // [unknownLabel] when the file has no artist tag.
  final String artist;

  // [unknownLabel] when the file has no album tag.
  final String album;

  // MediaStore album ID. `0` when unknown.
  final int albumId;

  final Duration duration;

  // `content://` URI, used to play the song or load its cover.
  final String uri;

  // When the file was added to the MediaStore. Unix epoch when unknown.
  final DateTime dateAdded;

  // When the file was last modified. Unix epoch when unknown.
  final DateTime dateModified;

  final int? year;

  // Track number on its disc.
  final int? track;

  // For example `audio/mpeg`. Empty when unknown.
  final String mimeType;

  final int sizeBytes;

  // Absolute path of the containing folder. Empty when unknown.
  final String folder;

  // Returns a map with the native side's keys that [Song.fromMap] can read,
  // for example to store in Hive.
  Map<String, Object?> toMap() => <String, Object?>{
    'id': id,
    'title': title,
    'displayName': displayName,
    'artist': artist,
    'album': album,
    'albumId': albumId,
    'duration': duration.inMilliseconds,
    'uri': uri,
    'dateAdded': dateAdded.millisecondsSinceEpoch,
    'dateModified': dateModified.millisecondsSinceEpoch,
    'year': year ?? 0,
    'track': track ?? 0,
    'mimeType': mimeType,
    'size': sizeBytes,
    'folder': folder,
  };

  static String? _metadataOrNull(Object? value) {
    if (value is! String) return null;
    final trimmed = value.trim();
    if (trimmed.isEmpty || trimmed.toLowerCase() == _androidUnknown) {
      return null;
    }
    return value;
  }

  static String _stringOf(Object? value) => value is String ? value : '';

  static int _intOf(Object? value) {
    if (value is int) return value;
    if (value is double && value.isFinite) return value.toInt();
    return 0;
  }

  static DateTime _dateOf(Object? value) {
    final millis = _intOf(value);
    final valid = millis >= 0 && millis <= _maxDateMillis;
    return DateTime.fromMillisecondsSinceEpoch(valid ? millis : 0);
  }

  @override
  bool operator ==(Object other) =>
      other is Song &&
      other.id == id &&
      other.title == title &&
      other.displayName == displayName &&
      other.artist == artist &&
      other.album == album &&
      other.albumId == albumId &&
      other.duration == duration &&
      other.uri == uri &&
      other.dateAdded == dateAdded &&
      other.dateModified == dateModified &&
      other.year == year &&
      other.track == track &&
      other.mimeType == mimeType &&
      other.sizeBytes == sizeBytes &&
      other.folder == folder;

  @override
  int get hashCode => Object.hash(
    id,
    title,
    displayName,
    artist,
    album,
    albumId,
    duration,
    uri,
    dateAdded,
    dateModified,
    year,
    track,
    mimeType,
    sizeBytes,
    folder,
  );

  @override
  String toString() => 'Song($id, "$title" by "$artist", $duration)';
}
