import 'dart:convert';

import 'package:device_music_library/device_music_library.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

typedef Handler = Future<Object?> Function(MethodCall call);

void mockNative(Handler? handler) {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(DeviceMusicLibrary.methodChannel, handler);
}

Map<String, Object?> rawSong(int id, {String folder = '/m/a'}) =>
    <String, Object?>{
      'id': id,
      'title': 'Song $id',
      'displayName': 'song$id.mp3',
      'artist': 'Artist',
      'album': 'Album',
      'albumId': 1,
      'duration': 200000,
      'uri': 'content://media/external/audio/media/$id',
      'dateAdded': 1700000000000,
      'dateModified': 1700000000000,
      'year': 2000,
      'track': 1,
      'mimeType': 'audio/mpeg',
      'size': 1000,
      'folder': folder,
    };

String songsJson(Iterable<Map<String, Object?>> songs) =>
    jsonEncode(songs.toList());

Matcher libraryException(String code) =>
    throwsA(isA<MusicLibraryException>().having((e) => e.code, 'code', code));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() => mockNative(null));

  group('getSongs', () {
    test('sends the query options, never the folder filter', () async {
      MethodCall? received;
      mockNative((call) async {
        received = call;
        return songsJson([rawSong(1)]);
      });

      await DeviceMusicLibrary.getSongs(
        minDuration: const Duration(seconds: 45),
        onlyMusic: false,
        folderFilter: MusicFolderFilter(blocked: {'/x'}),
      );

      expect(received?.method, 'getSongsJson');
      expect(received?.arguments, <String, Object>{
        'minDurationMs': 45000,
        'onlyMusic': false,
      });
    });

    test('uses 30 seconds and music only by default', () async {
      MethodCall? received;
      mockNative((call) async {
        received = call;
        return '[]';
      });
      await DeviceMusicLibrary.getSongs();
      expect(received?.arguments, <String, Object>{
        'minDurationMs': 30000,
        'onlyMusic': true,
      });
    });

    test('parses songs and applies the folder filter in Dart', () async {
      mockNative(
        (call) async => songsJson([
          rawSong(1, folder: '/m/keep'),
          rawSong(2, folder: '/m/drop'),
          rawSong(3, folder: '/m/keep/sub'),
        ]),
      );

      final all = await DeviceMusicLibrary.getSongs();
      expect(all.map((s) => s.id), [1, 2, 3]);

      final filtered = await DeviceMusicLibrary.getSongs(
        folderFilter: MusicFolderFilter(allowed: {'/m/keep'}),
      );
      expect(filtered.map((s) => s.id), [1, 3]);

      final blocked = await DeviceMusicLibrary.getSongs(
        folderFilter: MusicFolderFilter(blocked: {'/m/drop'}),
      );
      expect(blocked.map((s) => s.id), [1, 3]);
    });

    test('a null or empty native result is an empty library', () async {
      mockNative((call) async => null);
      expect(await DeviceMusicLibrary.getSongs(), isEmpty);
      mockNative((call) async => '');
      expect(await DeviceMusicLibrary.getSongs(), isEmpty);
    });

    test('invalid JSON from native becomes MusicLibraryException', () async {
      mockNative((call) async => 'definitely not json');
      await expectLater(
        DeviceMusicLibrary.getSongs(),
        libraryException('invalid_response'),
      );
      mockNative((call) async => '{"a":1}');
      await expectLater(
        DeviceMusicLibrary.getSongs(),
        libraryException('invalid_response'),
      );
    });

    test(
      'a permission error becomes MusicLibraryPermissionException',
      () async {
        mockNative(
          (call) async => throw PlatformException(
            code: 'permission_denied',
            message: 'nope',
          ),
        );
        await expectLater(
          DeviceMusicLibrary.getSongs(),
          throwsA(
            isA<MusicLibraryPermissionException>()
                .having((e) => e.code, 'code', 'permission_denied')
                .having((e) => e.message, 'message', 'nope'),
          ),
        );
      },
    );

    test('other native errors keep their code', () async {
      mockNative(
        (call) async =>
            throw PlatformException(code: 'query_failed', message: 'boom'),
      );
      await expectLater(
        DeviceMusicLibrary.getSongs(),
        throwsA(
          isA<MusicLibraryException>()
              .having((e) => e.code, 'code', 'query_failed')
              .having((e) => e.message, 'message', 'boom'),
        ),
      );
    });

    test(
      'without a native implementation it reports unsupported_platform',
      () async {
        mockNative(null);
        await expectLater(
          DeviceMusicLibrary.getSongs(),
          libraryException('unsupported_platform'),
        );
        await expectLater(
          DeviceMusicLibrary.getFolders(),
          libraryException('unsupported_platform'),
        );
        await expectLater(
          DeviceMusicLibrary.getPermissionStatus(),
          libraryException('unsupported_platform'),
        );
      },
    );

    test('large libraries give the same result as the direct path', () async {
      final songs = [
        for (var i = 0; i < 2000; i++)
          rawSong(i, folder: i.isEven ? '/m/even' : '/m/odd/deep'),
      ];
      final json = songsJson(songs);
      expect(json.length, greaterThan(DeviceMusicLibrary.isolateThreshold));
      mockNative((call) async => json);

      final all = await DeviceMusicLibrary.getSongs();
      expect(all, Song.listFromJson(json));
      expect(all, hasLength(2000));

      final filter = MusicFolderFilter(
        allowed: {'/m/odd'},
        blocked: {'/m/odd/deep/none'},
      );
      final filtered = await DeviceMusicLibrary.getSongs(folderFilter: filter);
      expect(filtered, filter.apply(Song.listFromJson(json)));
      expect(filtered, hasLength(1000));
      expect(filtered.every((s) => s.id.isOdd), isTrue);
    });

    test('large invalid payloads still throw MusicLibraryException', () async {
      mockNative(
        (call) async => '[${'x' * (DeviceMusicLibrary.isolateThreshold + 10)}',
      );
      await expectLater(
        DeviceMusicLibrary.getSongs(),
        libraryException('invalid_response'),
      );
    });

    test('small libraries do not need an isolate', () async {
      final json = songsJson([rawSong(1)]);
      expect(json.length, lessThan(DeviceMusicLibrary.isolateThreshold));
      mockNative((call) async => json);
      expect(await DeviceMusicLibrary.getSongs(), hasLength(1));
    });
  });

  group('getFolders', () {
    test('parses, sorts by name and skips invalid entries', () async {
      mockNative(
        (call) async => <Object?>[
          <String, Object?>{'path': '/m/b', 'count': 2},
          <String, Object?>{'path': '/storage/emulated/0/Alpha', 'count': 5},
          'junk',
          <String, Object?>{'path': '', 'count': 1},
          <String, Object?>{'count': 3},
          <String, Object?>{'path': '/m/c', 'count': -4},
        ],
      );

      final folders = await DeviceMusicLibrary.getFolders();
      expect(folders, const [
        MusicFolder(path: '/storage/emulated/0/Alpha', count: 5),
        MusicFolder(path: '/m/b', count: 2),
        MusicFolder(path: '/m/c', count: 0),
      ]);
    });

    test('a null result is an empty list', () async {
      mockNative((call) async => null);
      expect(await DeviceMusicLibrary.getFolders(), isEmpty);
    });

    test('sends the query options', () async {
      MethodCall? received;
      mockNative((call) async {
        received = call;
        return <Object?>[];
      });
      await DeviceMusicLibrary.getFolders(
        minDuration: Duration.zero,
        onlyMusic: false,
      );
      expect(received?.method, 'getFolders');
      expect(received?.arguments, <String, Object>{
        'minDurationMs': 0,
        'onlyMusic': false,
      });
    });
  });

  group('getLibrarySignature', () {
    test('without a filter it returns the native value unchanged', () async {
      final calls = <MethodCall>[];
      mockNative((call) async {
        calls.add(call);
        return '1|30000|1|5000|120|';
      });

      expect(
        await DeviceMusicLibrary.getLibrarySignature(),
        '1|30000|1|5000|120|',
      );
      expect(calls.single.method, 'getLibrarySignature');
      expect(calls.single.arguments, <String, Object>{
        'minDurationMs': 30000,
        'onlyMusic': true,
      });
    });

    test('an inactive filter does not change the signature', () async {
      mockNative((call) async => 'sig');
      expect(
        await DeviceMusicLibrary.getLibrarySignature(
          folderFilter: MusicFolderFilter.none,
        ),
        'sig',
      );
      expect(
        await DeviceMusicLibrary.getLibrarySignature(
          folderFilter: MusicFolderFilter(),
        ),
        'sig',
      );
    });

    test(
      'an active filter adds its cache key without another native query',
      () async {
        final calls = <MethodCall>[];
        mockNative((call) async {
          calls.add(call);
          return 'sig';
        });
        final filter = MusicFolderFilter(allowed: {'/m/a'});

        expect(
          await DeviceMusicLibrary.getLibrarySignature(folderFilter: filter),
          'sig|ff:${filter.cacheKey}',
        );
        expect(calls, hasLength(1));
        // The filter is never sent to the native side.
        expect(calls.single.arguments, <String, Object>{
          'minDurationMs': 30000,
          'onlyMusic': true,
        });
      },
    );

    test(
      'different filters give different signatures, equal filters equal ones',
      () async {
        mockNative((call) async => 'sig');
        final a = await DeviceMusicLibrary.getLibrarySignature(
          folderFilter: MusicFolderFilter(allowed: {'/a'}),
        );
        final b = await DeviceMusicLibrary.getLibrarySignature(
          folderFilter: MusicFolderFilter(allowed: {'/b'}),
        );
        final c = await DeviceMusicLibrary.getLibrarySignature(
          folderFilter: MusicFolderFilter(allowed: {'/a/'}),
        );
        final none = await DeviceMusicLibrary.getLibrarySignature();
        expect(a, isNot(b));
        expect(a, c);
        expect(a, isNot(none));
      },
    );

    test('query options are part of what native receives', () async {
      MethodCall? received;
      mockNative((call) async {
        received = call;
        return 'sig';
      });
      await DeviceMusicLibrary.getLibrarySignature(
        minDuration: const Duration(seconds: 5),
        onlyMusic: false,
      );
      expect(received?.arguments, <String, Object>{
        'minDurationMs': 5000,
        'onlyMusic': false,
      });
    });

    test(
      'returns null when native fails, returns null or is missing',
      () async {
        mockNative(
          (call) async => throw PlatformException(code: 'signature_failed'),
        );
        expect(await DeviceMusicLibrary.getLibrarySignature(), isNull);
        mockNative(
          (call) async => throw PlatformException(code: 'permission_denied'),
        );
        expect(await DeviceMusicLibrary.getLibrarySignature(), isNull);
        mockNative((call) async => null);
        expect(
          await DeviceMusicLibrary.getLibrarySignature(
            folderFilter: MusicFolderFilter(allowed: {'/a'}),
          ),
          isNull,
        );
        mockNative(null);
        expect(await DeviceMusicLibrary.getLibrarySignature(), isNull);
      },
    );
  });

  group('permissions', () {
    test('getPermissionStatus maps native values', () async {
      final expected = <String?, MusicLibraryPermission>{
        'granted': MusicLibraryPermission.granted,
        'denied': MusicLibraryPermission.denied,
        'permanentlyDenied': MusicLibraryPermission.permanentlyDenied,
        'something else': MusicLibraryPermission.denied,
        null: MusicLibraryPermission.denied,
      };
      for (final entry in expected.entries) {
        mockNative((call) async => entry.key);
        expect(
          await DeviceMusicLibrary.getPermissionStatus(),
          entry.value,
          reason: '${entry.key}',
        );
      }
    });

    test('requestPermission maps native values', () async {
      MethodCall? received;
      mockNative((call) async {
        received = call;
        return 'permanentlyDenied';
      });
      expect(
        await DeviceMusicLibrary.requestPermission(),
        MusicLibraryPermission.permanentlyDenied,
      );
      expect(received?.method, 'requestPermission');
    });

    test(
      'requestPermission reports native errors as MusicLibraryException',
      () async {
        for (final code in [
          'no_activity',
          'request_in_progress',
          'cancelled',
          'request_failed',
        ]) {
          mockNative(
            (call) async => throw PlatformException(code: code, message: 'm'),
          );
          await expectLater(
            DeviceMusicLibrary.requestPermission(),
            libraryException(code),
          );
        }
      },
    );

    test(
      'openAppSettings returns the native result and false for null',
      () async {
        mockNative((call) async => true);
        expect(await DeviceMusicLibrary.openAppSettings(), isTrue);
        mockNative((call) async => null);
        expect(await DeviceMusicLibrary.openAppSettings(), isFalse);
      },
    );
  });

  group('getAlbumArt', () {
    test('returns the bytes and clamps the size', () async {
      final calls = <MethodCall>[];
      mockNative((call) async {
        calls.add(call);
        return Uint8List.fromList([1, 2, 3]);
      });

      expect(
        await DeviceMusicLibrary.getAlbumArt('content://x/1'),
        Uint8List.fromList([1, 2, 3]),
      );
      await DeviceMusicLibrary.getAlbumArt('content://x/1', size: 5);
      await DeviceMusicLibrary.getAlbumArt('content://x/1', size: 99999);

      expect(calls.map((c) => (c.arguments as Map)['size']), [512, 32, 2048]);
      expect((calls.first.arguments as Map)['uri'], 'content://x/1');
    });

    test('missing art (null or empty bytes) is null', () async {
      mockNative((call) async => null);
      expect(await DeviceMusicLibrary.getAlbumArt('content://x/1'), isNull);
      mockNative((call) async => Uint8List(0));
      expect(await DeviceMusicLibrary.getAlbumArt('content://x/1'), isNull);
    });

    test('an empty uri returns null without asking native', () async {
      var called = false;
      mockNative((call) async {
        called = true;
        return Uint8List.fromList([1]);
      });
      expect(await DeviceMusicLibrary.getAlbumArt(''), isNull);
      expect(called, isFalse);
    });

    test('native failures become MusicLibraryException', () async {
      mockNative(
        (call) async =>
            throw PlatformException(code: 'art_failed', message: 'x'),
      );
      await expectLater(
        DeviceMusicLibrary.getAlbumArt('content://x/1'),
        libraryException('art_failed'),
      );
      mockNative(
        (call) async => throw PlatformException(code: 'invalid_argument'),
      );
      await expectLater(
        DeviceMusicLibrary.getAlbumArt('file:///x'),
        libraryException('invalid_argument'),
      );
    });
  });

  group('exceptions', () {
    test('toString shows code and message', () {
      expect(
        const MusicLibraryException('c').toString(),
        'MusicLibraryException(c)',
      );
      expect(
        const MusicLibraryException('c', 'm').toString(),
        'MusicLibraryException(c: m)',
      );
      expect(
        const MusicLibraryPermissionException('m').code,
        'permission_denied',
      );
    });
  });
}
