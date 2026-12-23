import 'package:device_music_library/device_music_library.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, Object?> rawSong([Map<String, Object?> overrides = const {}]) {
  return <String, Object?>{
    'id': 42,
    'title': 'Time',
    'displayName': 'time.mp3',
    'artist': 'Pink Floyd',
    'album': 'The Dark Side of the Moon',
    'albumId': 7,
    'duration': 413000,
    'uri': 'content://media/external/audio/media/42',
    'dateAdded': 1700000000000,
    'dateModified': 1700000500000,
    'year': 1973,
    'track': 4,
    'mimeType': 'audio/mpeg',
    'size': 9876543,
    'folder': '/storage/emulated/0/Music',
    ...overrides,
  };
}

Matcher invalidResponse() => throwsA(
  isA<MusicLibraryException>().having((e) => e.code, 'code', 'invalid_response'),
);

void main() {
  group('Song.fromMap', () {
    test('parses every field', () {
      final song = Song.fromMap(rawSong());
      expect(song.id, 42);
      expect(song.title, 'Time');
      expect(song.displayName, 'time.mp3');
      expect(song.artist, 'Pink Floyd');
      expect(song.album, 'The Dark Side of the Moon');
      expect(song.albumId, 7);
      expect(song.duration, const Duration(milliseconds: 413000));
      expect(song.uri, 'content://media/external/audio/media/42');
      expect(song.dateAdded.millisecondsSinceEpoch, 1700000000000);
      expect(song.dateModified.millisecondsSinceEpoch, 1700000500000);
      expect(song.year, 1973);
      expect(song.track, 4);
      expect(song.mimeType, 'audio/mpeg');
      expect(song.sizeBytes, 9876543);
      expect(song.folder, '/storage/emulated/0/Music');
    });

    test('year and track of zero or less become null', () {
      final song = Song.fromMap(rawSong({'year': 0, 'track': -3}));
      expect(song.year, isNull);
      expect(song.track, isNull);
    });

    test('title falls back to the display name when missing', () {
      for (final title in <Object?>[null, '', '   ', '<unknown>', 5]) {
        final song = Song.fromMap(rawSong({'title': title}));
        expect(song.title, 'time.mp3', reason: 'title=$title');
      }
    });

    test('title and display name fall back to Unknown when both are missing', () {
      final song = Song.fromMap(rawSong({'title': '', 'displayName': ' '}));
      expect(song.displayName, Song.unknownLabel);
      expect(song.title, Song.unknownLabel);
    });

    test('missing artist and album become Unknown', () {
      for (final value in <Object?>[null, '', '   ', '\t\n', '<unknown>', '<UNKNOWN>', ' <unknown> ', 12]) {
        final song = Song.fromMap(rawSong({'artist': value, 'album': value}));
        expect(song.artist, Song.unknownLabel, reason: 'artist=$value');
        expect(song.album, Song.unknownLabel, reason: 'album=$value');
      }
    });

    test('real metadata is kept exactly as given', () {
      final song = Song.fromMap(rawSong({'artist': ' Pink Floyd ', 'album': '<Unknown Pleasures>'}));
      expect(song.artist, ' Pink Floyd ');
      expect(song.album, '<Unknown Pleasures>');
    });

    test('values of the wrong type never throw', () {
      final song = Song.fromMap(<String, Object?>{
        'id': 'x',
        'title': 5,
        'duration': 'long',
        'uri': 5,
        'dateAdded': 'yesterday',
        'size': null,
        'folder': <Object?>[],
        'mimeType': 1.5,
      });
      expect(song.id, 0);
      expect(song.uri, '');
      expect(song.duration, Duration.zero);
      expect(song.dateAdded.millisecondsSinceEpoch, 0);
      expect(song.sizeBytes, 0);
      expect(song.folder, '');
      expect(song.mimeType, '');
    });

    test('negative durations and out-of-range dates are clamped', () {
      final song = Song.fromMap(rawSong({'duration': -5, 'dateAdded': -1, 'dateModified': 9000000000000000}));
      expect(song.duration, Duration.zero);
      expect(song.dateAdded.millisecondsSinceEpoch, 0);
      expect(song.dateModified.millisecondsSinceEpoch, 0);
    });

    test('accepts Map<dynamic, dynamic> such as a Hive box returns', () {
      final Map<dynamic, dynamic> stored = <dynamic, dynamic>{...rawSong()};
      expect(Song.fromMap(stored).title, 'Time');
    });

    test('numbers given as doubles are accepted', () {
      final song = Song.fromMap(rawSong({'id': 42.0, 'duration': 1000.0}));
      expect(song.id, 42);
      expect(song.duration, const Duration(seconds: 1));
    });
  });

  group('Song.toMap', () {
    test('round-trips through fromMap', () {
      final song = Song.fromMap(rawSong());
      expect(Song.fromMap(song.toMap()), song);
    });

    test('round-trips songs without year and track', () {
      final song = Song.fromMap(rawSong({'year': 0, 'track': 0}));
      final restored = Song.fromMap(song.toMap());
      expect(restored.year, isNull);
      expect(restored.track, isNull);
      expect(restored, song);
    });
  });

  group('Song.listFromJson', () {
    test('decodes an array', () {
      final songs = Song.listFromJson(
        '[{"id":1,"title":"A","uri":"content://a"},{"id":2,"title":"B","uri":"content://b"}]',
      );
      expect(songs.map((s) => s.id), [1, 2]);
    });

    test('an empty array gives an empty list', () {
      expect(Song.listFromJson('[]'), isEmpty);
    });

    test('skips entries that are not objects or have no uri', () {
      final songs = Song.listFromJson(
        '[1, "x", null, {"id":1,"uri":""}, {"id":2}, {"id":3,"uri":"content://c"}]',
      );
      expect(songs.map((s) => s.id), [3]);
    });

    test('invalid JSON throws MusicLibraryException', () {
      expect(() => Song.listFromJson('not json'), invalidResponse());
      expect(() => Song.listFromJson(''), invalidResponse());
      expect(() => Song.listFromJson('[{"id":'), invalidResponse());
    });

    test('JSON that is not an array throws MusicLibraryException', () {
      expect(() => Song.listFromJson('{"id":1}'), invalidResponse());
      expect(() => Song.listFromJson('"text"'), invalidResponse());
      expect(() => Song.listFromJson('null'), invalidResponse());
    });
  });

  group('Song equality', () {
    test('equal songs have equal hash codes', () {
      final a = Song.fromMap(rawSong());
      final b = Song.fromMap(rawSong());
      expect(a, b);
      expect(a.hashCode, b.hashCode);
    });

    test('any differing field breaks equality', () {
      expect(Song.fromMap(rawSong()), isNot(Song.fromMap(rawSong({'folder': '/x'}))));
      expect(Song.fromMap(rawSong()), isNot(Song.fromMap(rawSong({'dateModified': 1}))));
    });
  });
}
