// Permission to read audio files.
enum MusicLibraryPermission {
  granted,

  // Not granted, but can still be requested.
  denied,

  // The user chose "don't ask again". Send them to the system settings with
  // `DeviceMusicLibrary.openAppSettings`.
  permanentlyDenied,
}
