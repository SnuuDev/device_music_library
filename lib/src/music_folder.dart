import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'song.dart';

@immutable
class MusicFolder {
  const MusicFolder({required this.path, required this.count});

  // Absolute path of the folder.
  final String path;

  // Number of songs directly inside the folder, excluding sub-folders.
  final int count;

  // Internal storage roots. Android uses one per user (work profiles get IDs
  // such as 10), and `self/primary` is an alias.
  static final RegExp _internalRoot = RegExp(
    r'^/storage/(?:emulated/\d+|self/primary)(?=/|$)',
  );

  // Removable volume roots, such as /storage/1A2B-3C4D.
  static final RegExp _removableRoot = RegExp(
    r'^/storage/(?!emulated(?:/|$)|self(?:/|$))[^/]+(?=/|$)',
  );

  // Last path segment, or `Internal storage` or `SD card` for a storage root.
  String get name {
    final internal = _internalRoot.firstMatch(path);
    if (internal != null && internal.end == path.length) {
      return 'Internal storage';
    }
    final removable = _removableRoot.firstMatch(path);
    if (removable != null && removable.end == path.length) return 'SD card';
    final index = path.lastIndexOf('/');
    if (index == -1 || index == path.length - 1) return path;
    return path.substring(index + 1);
  }

  // [path] with the storage root replaced, for example
  // `Internal storage/Music/Rock`.
  String get displayPath {
    final internal = _internalRoot.firstMatch(path);
    if (internal != null) {
      return 'Internal storage${path.substring(internal.end)}';
    }
    final removable = _removableRoot.firstMatch(path);
    if (removable != null) return 'SD card${path.substring(removable.end)}';
    return path;
  }

  @override
  bool operator ==(Object other) =>
      other is MusicFolder && other.path == path && other.count == count;

  @override
  int get hashCode => Object.hash(path, count);

  @override
  String toString() => 'MusicFolder($path, $count)';
}

enum FolderRule {
  // No rule on this folder. The nearest parent folder's rule applies.
  auto,

  // Shows songs in this folder and its sub-folders.
  allow,

  // Hides songs in this folder and its sub-folders.
  block,
}

// Decides which songs are shown, based on their folder.
//
// * A rule covers its folder and all sub-folders. The longest matching path
//   wins.
// * A path in both [allowed] and [blocked] counts as allowed.
// * If [allowed] is non-empty, songs that no rule covers are hidden, including
//   songs with an unknown folder. Otherwise they are shown.
//
// [allowed] and [blocked] are unmodifiable copies of the constructor
// arguments. Trailing slashes are removed and empty paths are dropped.
@immutable
class MusicFolderFilter {
  factory MusicFolderFilter({
    Set<String> allowed = const <String>{},
    Set<String> blocked = const <String>{},
  }) {
    final allowedPaths = _normalizeAll(allowed);
    final blockedPaths = _normalizeAll(blocked)..removeAll(allowedPaths);
    if (allowedPaths.isEmpty && blockedPaths.isEmpty) return none;
    return MusicFolderFilter._(
      Set<String>.unmodifiable(allowedPaths),
      Set<String>.unmodifiable(blockedPaths),
    );
  }

  const MusicFolderFilter._(this.allowed, this.blocked);

  // Accepts every song.
  static const MusicFolderFilter none = MusicFolderFilter._(
    <String>{},
    <String>{},
  );

  final Set<String> allowed;

  final Set<String> blocked;

  bool get isActive => allowed.isNotEmpty || blocked.isNotEmpty;

  bool accepts(String? folder) {
    if (folder == null || folder.isEmpty) return allowed.isEmpty;
    final target = _normalizePath(folder);

    var bestLength = -1;
    var bestIsAllow = false;
    for (final rule in allowed) {
      if (rule.length > bestLength && _covers(rule, target)) {
        bestLength = rule.length;
        bestIsAllow = true;
      }
    }
    for (final rule in blocked) {
      if (rule.length > bestLength && _covers(rule, target)) {
        bestLength = rule.length;
        bestIsAllow = false;
      }
    }
    if (bestLength == -1) return allowed.isEmpty;
    return bestIsAllow;
  }

  // Returns the accepted songs in their original order. Runs in Dart, so it
  // works on a cached list without querying Android.
  List<Song> apply(Iterable<Song> songs) {
    if (!isActive) return List<Song>.of(songs);
    final decisions = <String, bool>{};
    return <Song>[
      for (final song in songs)
        if (decisions.putIfAbsent(song.folder, () => accepts(song.folder)))
          song,
    ];
  }

  // Returns the rule set on [path] itself, ignoring parent folders.
  FolderRule ruleOf(String path) {
    final normalized = _normalizePath(path);
    if (allowed.contains(normalized)) return FolderRule.allow;
    if (blocked.contains(normalized)) return FolderRule.block;
    return FolderRule.auto;
  }

  // Returns a copy with [rule] set on [path]. [FolderRule.auto] removes the
  // rule.
  MusicFolderFilter withRule(String path, FolderRule rule) {
    final normalized = _normalizePath(path);
    if (normalized.isEmpty) return this;
    final nextAllowed = <String>{...allowed}..remove(normalized);
    final nextBlocked = <String>{...blocked}..remove(normalized);
    switch (rule) {
      case FolderRule.allow:
        nextAllowed.add(normalized);
      case FolderRule.block:
        nextBlocked.add(normalized);
      case FolderRule.auto:
        break;
    }
    return MusicFolderFilter(allowed: nextAllowed, blocked: nextBlocked);
  }

  // A key for the filter rules, or `none` if there are no rules.
  //
  // Equal filters get the same key on every launch, so unlike [hashCode] it
  // can be stored. Collisions between different filters are unlikely but
  // possible.
  String get cacheKey {
    if (!isActive) return 'none';
    final sortedAllowed = allowed.toList()..sort();
    final sortedBlocked = blocked.toList()..sort();
    final canonical =
        '${sortedAllowed.join('\u0000')}\u0001${sortedBlocked.join('\u0000')}';
    final bytes = utf8.encode(canonical);
    final first = _fnv1a32(bytes, 0x811c9dc5).toRadixString(16).padLeft(8, '0');
    final second = _fnv1a32(
      bytes,
      0x2c9277b5,
    ).toRadixString(16).padLeft(8, '0');
    return 'f1-${allowed.length}-${blocked.length}-$first$second';
  }

  static int _fnv1a32(List<int> bytes, int basis) {
    var hash = basis;
    for (final byte in bytes) {
      hash ^= byte;
      // The product is below 2^57, so it fits in a 64-bit int.
      hash = (hash * 0x01000193) & 0xFFFFFFFF;
    }
    return hash;
  }

  static String _normalizePath(String path) {
    var result = path;
    while (result.length > 1 && result.endsWith('/')) {
      result = result.substring(0, result.length - 1);
    }
    return result;
  }

  static Set<String> _normalizeAll(Iterable<String> paths) {
    final result = <String>{};
    for (final path in paths) {
      final normalized = _normalizePath(path);
      if (normalized.isNotEmpty) result.add(normalized);
    }
    return result;
  }

  static bool _covers(String rule, String folder) {
    if (rule == '/') return folder.startsWith('/');
    return folder == rule || folder.startsWith('$rule/');
  }

  @override
  bool operator ==(Object other) =>
      other is MusicFolderFilter &&
      setEquals(other.allowed, allowed) &&
      setEquals(other.blocked, blocked);

  @override
  int get hashCode => Object.hash(
    Object.hashAllUnordered(allowed),
    Object.hashAllUnordered(blocked),
  );

  @override
  String toString() =>
      'MusicFolderFilter(allowed: $allowed, blocked: $blocked)';
}
