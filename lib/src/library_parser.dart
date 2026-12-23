import 'music_folder.dart';
import 'song.dart';

List<Song> parseSongs(String json, MusicFolderFilter? filter) {
  final songs = Song.listFromJson(json);
  if (filter == null || !filter.isActive) return songs;
  return filter.apply(songs);
}

// Takes lists instead of a [MusicFolderFilter] so that only simple values are
// copied into the isolate.
List<Song> parseSongsWithRules(
  String json,
  List<String> allowed,
  List<String> blocked,
) {
  return parseSongs(
    json,
    MusicFolderFilter(allowed: allowed.toSet(), blocked: blocked.toSet()),
  );
}
