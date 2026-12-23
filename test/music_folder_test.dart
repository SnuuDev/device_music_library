import 'package:device_music_library/device_music_library.dart';
import 'package:flutter_test/flutter_test.dart';

Song songIn(String folder, [int id = 1]) => Song(
  id: id,
  title: 't$id',
  displayName: 't$id.mp3',
  artist: 'a',
  album: 'b',
  albumId: 1,
  duration: const Duration(minutes: 3),
  uri: 'content://media/external/audio/media/$id',
  dateAdded: DateTime.fromMillisecondsSinceEpoch(0),
  dateModified: DateTime.fromMillisecondsSinceEpoch(0),
  mimeType: 'audio/mpeg',
  sizeBytes: 1,
  folder: folder,
);

void main() {
  group('MusicFolder', () {
    test('name', () {
      expect(const MusicFolder(path: '/storage/emulated/0', count: 1).name, 'Internal storage');
      expect(const MusicFolder(path: '/storage/emulated/10', count: 1).name, 'Internal storage');
      expect(const MusicFolder(path: '/storage/self/primary', count: 1).name, 'Internal storage');
      expect(const MusicFolder(path: '/storage/1A2B-3C4D', count: 1).name, 'SD card');
      expect(const MusicFolder(path: '/storage/emulated/0/Music/Rock', count: 1).name, 'Rock');
      expect(const MusicFolder(path: '/storage/emulated/10/Music', count: 1).name, 'Music');
      expect(const MusicFolder(path: '/storage/1A2B-3C4D/Music', count: 1).name, 'Music');
      expect(const MusicFolder(path: '/sdcard/Music', count: 1).name, 'Music');
      expect(const MusicFolder(path: 'Music', count: 1).name, 'Music');
    });

    test('displayPath', () {
      expect(const MusicFolder(path: '/storage/emulated/0', count: 1).displayPath, 'Internal storage');
      expect(const MusicFolder(path: '/storage/emulated/0/Music', count: 1).displayPath, 'Internal storage/Music');
      expect(const MusicFolder(path: '/storage/emulated/10/Music', count: 1).displayPath, 'Internal storage/Music');
      expect(const MusicFolder(path: '/storage/self/primary/Music', count: 1).displayPath, 'Internal storage/Music');
      expect(const MusicFolder(path: '/storage/1A2B-3C4D/Music', count: 1).displayPath, 'SD card/Music');
      expect(const MusicFolder(path: '/data/x', count: 1).displayPath, '/data/x');
    });

    test('has value equality', () {
      const a = MusicFolder(path: '/m', count: 2);
      const b = MusicFolder(path: '/m', count: 2);
      expect(a, b);
      expect(a.hashCode, b.hashCode);
      expect(a, isNot(const MusicFolder(path: '/m', count: 3)));
      expect(a, isNot(const MusicFolder(path: '/n', count: 2)));
    });
  });

  group('MusicFolderFilter immutability', () {
    test('changing the input sets afterwards has no effect', () {
      final allowed = <String>{'/a'};
      final blocked = <String>{'/b'};
      final filter = MusicFolderFilter(allowed: allowed, blocked: blocked);
      allowed
        ..add('/c')
        ..remove('/a');
      blocked.clear();
      expect(filter.allowed, {'/a'});
      expect(filter.blocked, {'/b'});
    });

    test('the exposed sets cannot be modified', () {
      final filter = MusicFolderFilter(allowed: {'/a'}, blocked: {'/b'});
      expect(() => filter.allowed.add('/x'), throwsUnsupportedError);
      expect(() => filter.allowed.clear(), throwsUnsupportedError);
      expect(() => filter.blocked.add('/x'), throwsUnsupportedError);
      expect(() => filter.blocked.remove('/b'), throwsUnsupportedError);
      expect(() => MusicFolderFilter.none.allowed.add('/x'), throwsUnsupportedError);
    });

    test('hashCode and equality do not change when an input set changes', () {
      final source = <String>{'/a'};
      final filter = MusicFolderFilter(allowed: source);
      final hashBefore = filter.hashCode;
      final keyBefore = filter.cacheKey;
      source.add('/b');
      expect(filter.hashCode, hashBefore);
      expect(filter.cacheKey, keyBefore);
      expect(filter, MusicFolderFilter(allowed: {'/a'}));
    });

    test('an empty filter is the shared none instance', () {
      expect(MusicFolderFilter(), same(MusicFolderFilter.none));
      expect(MusicFolderFilter(allowed: {''}), same(MusicFolderFilter.none));
      expect(MusicFolderFilter.none.isActive, isFalse);
    });

    test('withRule returns new filters and leaves the original alone', () {
      final base = MusicFolderFilter(allowed: {'/a'});
      final next = base.withRule('/b', FolderRule.block);
      expect(base.blocked, isEmpty);
      expect(next.blocked, {'/b'});
      expect(next.allowed, {'/a'});
    });
  });

  group('MusicFolderFilter equality and normalisation', () {
    test('is independent of insertion order', () {
      final a = MusicFolderFilter(allowed: {'/a', '/b'}, blocked: {'/c', '/d'});
      final b = MusicFolderFilter(allowed: {'/b', '/a'}, blocked: {'/d', '/c'});
      expect(a, b);
      expect(a.hashCode, b.hashCode);
    });

    test('differs when rules differ', () {
      expect(MusicFolderFilter(allowed: {'/a'}), isNot(MusicFolderFilter(blocked: {'/a'})));
      expect(MusicFolderFilter(allowed: {'/a'}), isNot(MusicFolderFilter(allowed: {'/b'})));
    });

    test('trailing slashes are removed and empty paths dropped', () {
      final filter = MusicFolderFilter(allowed: {'/a/b///', ''}, blocked: {'/c/'});
      expect(filter.allowed, {'/a/b'});
      expect(filter.blocked, {'/c'});
      expect(filter, MusicFolderFilter(allowed: {'/a/b'}, blocked: {'/c'}));
    });

    test('a path in both sets counts as allowed', () {
      final filter = MusicFolderFilter(allowed: {'/a'}, blocked: {'/a', '/b'});
      expect(filter.blocked, {'/b'});
      expect(filter.ruleOf('/a'), FolderRule.allow);
      expect(filter.accepts('/a'), isTrue);
    });
  });

  group('MusicFolderFilter.accepts', () {
    test('no rules accepts everything', () {
      expect(MusicFolderFilter.none.accepts('/x'), isTrue);
      expect(MusicFolderFilter.none.accepts(''), isTrue);
      expect(MusicFolderFilter.none.accepts(null), isTrue);
    });

    test('allowed folders include their sub-folders but not look-alikes', () {
      final filter = MusicFolderFilter(allowed: {'/m/rock'});
      expect(filter.accepts('/m/rock'), isTrue);
      expect(filter.accepts('/m/rock/live'), isTrue);
      expect(filter.accepts('/m/rock/'), isTrue);
      expect(filter.accepts('/m/rockabilly'), isFalse);
      expect(filter.accepts('/m'), isFalse);
      expect(filter.accepts('/other'), isFalse);
    });

    test('unknown folder is hidden when there are allowed folders', () {
      expect(MusicFolderFilter(allowed: {'/m'}).accepts(''), isFalse);
      expect(MusicFolderFilter(allowed: {'/m'}).accepts(null), isFalse);
      expect(MusicFolderFilter(blocked: {'/m'}).accepts(''), isTrue);
    });

    test('blocked folders include their sub-folders', () {
      final filter = MusicFolderFilter(blocked: {'/m/podcasts'});
      expect(filter.accepts('/m/podcasts'), isFalse);
      expect(filter.accepts('/m/podcasts/x'), isFalse);
      expect(filter.accepts('/m/podcastsX'), isTrue);
      expect(filter.accepts('/m/music'), isTrue);
    });

    test('the most specific rule wins', () {
      final filter = MusicFolderFilter(allowed: {'/m', '/m/podcasts/best'}, blocked: {'/m/podcasts'});
      expect(filter.accepts('/m/a'), isTrue);
      expect(filter.accepts('/m/podcasts/x'), isFalse);
      expect(filter.accepts('/m/podcasts/best/ep1'), isTrue);
      expect(filter.accepts('/elsewhere'), isFalse);
    });

    test('the root folder rule covers every absolute path', () {
      final filter = MusicFolderFilter(allowed: {'/'}, blocked: {'/x'});
      expect(filter.accepts('/y/z'), isTrue);
      expect(filter.accepts('/x/z'), isFalse);
    });
  });

  group('MusicFolderFilter.apply', () {
    test('keeps accepted songs in their original order', () {
      final songs = [songIn('/a', 1), songIn('/b', 2), songIn('/a/c', 3), songIn('', 4)];
      final filter = MusicFolderFilter(allowed: {'/a'});
      expect(filter.apply(songs).map((s) => s.id), [1, 3]);
      expect(MusicFolderFilter(blocked: {'/a'}).apply(songs).map((s) => s.id), [2, 4]);
    });

    test('an inactive filter returns an equal, separate list', () {
      final songs = [songIn('/a', 1)];
      final result = MusicFolderFilter.none.apply(songs);
      expect(result, songs);
      expect(identical(result, songs), isFalse);
    });

    test('different filters can be applied to the same unfiltered list', () {
      final songs = [for (var i = 0; i < 100; i++) songIn(i.isEven ? '/even' : '/odd', i)];
      expect(MusicFolderFilter(allowed: {'/even'}).apply(songs), hasLength(50));
      expect(MusicFolderFilter(allowed: {'/odd'}).apply(songs), hasLength(50));
      expect(songs, hasLength(100));
    });
  });

  group('MusicFolderFilter.withRule and ruleOf', () {
    test('sets, changes and clears rules', () {
      var filter = MusicFolderFilter.none;
      filter = filter.withRule('/a', FolderRule.allow);
      expect(filter.ruleOf('/a'), FolderRule.allow);
      filter = filter.withRule('/a', FolderRule.block);
      expect(filter.ruleOf('/a'), FolderRule.block);
      expect(filter.allowed, isEmpty);
      filter = filter.withRule('/a/', FolderRule.auto);
      expect(filter.ruleOf('/a'), FolderRule.auto);
      expect(filter, same(MusicFolderFilter.none));
    });

    test('an empty path changes nothing', () {
      final filter = MusicFolderFilter(allowed: {'/a'});
      expect(filter.withRule('', FolderRule.block), same(filter));
    });
  });

  group('MusicFolderFilter.cacheKey', () {
    test('an inactive filter has the key none', () {
      expect(MusicFolderFilter.none.cacheKey, 'none');
    });

    test('is deterministic across launches (golden values)', () {
      // These values come from an independent implementation of the same
      // algorithm. If they change, persisted caches would be invalidated.
      expect(MusicFolderFilter(allowed: {'/storage/emulated/0/Music'}).cacheKey, 'f1-1-0-3107cae7a827ca17');
      expect(MusicFolderFilter(allowed: {'/b', '/a'}, blocked: {'/c'}).cacheKey, 'f1-2-1-6b6b5b1f8fb9724f');
      expect(MusicFolderFilter(blocked: {'/x'}).cacheKey, 'f1-0-1-be03b5336e8d90e3');
    });

    test('is the same for equal filters and different for different ones', () {
      final a = MusicFolderFilter(allowed: {'/a', '/b'});
      final b = MusicFolderFilter(allowed: {'/b/', '/a'});
      expect(a.cacheKey, b.cacheKey);
      expect(a.cacheKey, isNot(MusicFolderFilter(allowed: {'/a'}).cacheKey));
      expect(a.cacheKey, isNot(MusicFolderFilter(blocked: {'/a', '/b'}).cacheKey));
    });

    test('moving a path between allowed and blocked changes the key', () {
      expect(
        MusicFolderFilter(allowed: {'/a'}, blocked: {'/b'}).cacheKey,
        isNot(MusicFolderFilter(allowed: {'/b'}, blocked: {'/a'}).cacheKey),
      );
    });
  });
}
