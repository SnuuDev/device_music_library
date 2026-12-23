// Thrown when a music library call fails.
//
// Values of [code]:
//
// * `permission_denied`: thrown as [MusicLibraryPermissionException].
// * `query_failed`: the MediaStore query failed.
// * `art_failed`: reading an album cover failed.
// * `invalid_argument`: the native side rejected an argument.
// * `no_activity`: a permission request needs a running Activity.
// * `request_in_progress`: a permission request is already running.
// * `cancelled`: the Activity was destroyed during a permission request.
// * `detached`: the plugin is detached from the Flutter engine.
// * `invalid_response`: the data from the native side cannot be parsed.
// * `unsupported_platform`: the plugin is not available on this platform.
class MusicLibraryException implements Exception {
  const MusicLibraryException(this.code, [this.message]);

  final String code;

  final String? message;

  @override
  String toString() =>
      'MusicLibraryException($code${message == null ? '' : ': $message'})';
}

// Thrown when the audio permission is not granted.
//
// Call `DeviceMusicLibrary.requestPermission` and retry.
class MusicLibraryPermissionException extends MusicLibraryException {
  const MusicLibraryPermissionException([String? message])
    : super('permission_denied', message);
}
