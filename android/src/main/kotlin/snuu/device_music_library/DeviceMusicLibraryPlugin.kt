package snuu.device_music_library

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.util.Log
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.MethodChannel.MethodCallHandler
import io.flutter.plugin.common.MethodChannel.Result
import io.flutter.plugin.common.PluginRegistry
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException

/** Flutter plugin that exposes the device music library (MediaStore). */
class DeviceMusicLibraryPlugin :
    FlutterPlugin,
    MethodCallHandler,
    ActivityAware,
    PluginRegistry.RequestPermissionsResultListener {

    private var channel: MethodChannel? = null
    private var appContext: Context? = null
    private var activityBinding: ActivityPluginBinding? = null
    private var pendingPermissionResult: Result? = null

    private var scanner: MediaStoreScanner? = null
    private var artLoader: AlbumArtLoader? = null

    private val mainHandler = Handler(Looper.getMainLooper())

    // One query at a time (they can be large), and a few covers in parallel.
    // A long songs query delays a signature request queued behind it.
    private var queryExecutor: ExecutorService? = null
    private var artExecutor: ExecutorService? = null

    // Set once the engine is gone, so late results from worker threads are
    // dropped instead of being sent to a dead channel.
    @Volatile
    private var detached = true

    // ---- FlutterPlugin -------------------------------------------------------------------------

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        val context = binding.applicationContext
        appContext = context
        scanner = MediaStoreScanner(context)
        artLoader = AlbumArtLoader(context)
        queryExecutor = Executors.newSingleThreadExecutor()
        artExecutor = Executors.newFixedThreadPool(ART_PARALLELISM)
        detached = false

        channel = MethodChannel(binding.binaryMessenger, CHANNEL_NAME).also {
            it.setMethodCallHandler(this)
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        detached = true
        channel?.setMethodCallHandler(null)
        channel = null
        mainHandler.removeCallbacksAndMessages(null)
        queryExecutor?.shutdownNow()
        artExecutor?.shutdownNow()
        queryExecutor = null
        artExecutor = null
        scanner = null
        artLoader = null
        appContext = null
        activityBinding?.removeRequestPermissionsResultListener(this)
        activityBinding = null
        // The engine is gone, so nobody is waiting for this result any more.
        pendingPermissionResult = null
    }

    // ---- ActivityAware -------------------------------------------------------------------------

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        activityBinding = binding
        binding.addRequestPermissionsResultListener(this)
    }

    override fun onDetachedFromActivityForConfigChanges() {
        // The permission result is delivered to the re-created Activity, so keep the pending result.
        activityBinding?.removeRequestPermissionsResultListener(this)
        activityBinding = null
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
        onAttachedToActivity(binding)
    }

    override fun onDetachedFromActivity() {
        activityBinding?.removeRequestPermissionsResultListener(this)
        activityBinding = null
        pendingPermissionResult?.error("cancelled", "The Activity was destroyed.", null)
        pendingPermissionResult = null
    }

    // ---- MethodCallHandler ---------------------------------------------------------------------

    override fun onMethodCall(call: MethodCall, result: Result) {
        when (call.method) {
            "getPermissionStatus" -> {
                result.success(if (hasPermission()) STATUS_GRANTED else STATUS_DENIED)
            }

            "requestPermission" -> requestPermission(result)

            "openAppSettings" -> result.success(openAppSettings())

            "getSongsJson" -> {
                val s = scanner ?: return replyDetached(result)
                val minMs = call.minDurationMs()
                val onlyMusic = call.argument<Boolean>("onlyMusic") ?: true
                runChecked(queryExecutor, result, "query_failed") {
                    s.songsJson(minMs, onlyMusic)
                }
            }

            "getFolders" -> {
                val s = scanner ?: return replyDetached(result)
                val minMs = call.minDurationMs()
                val onlyMusic = call.argument<Boolean>("onlyMusic") ?: true
                runChecked(queryExecutor, result, "query_failed") {
                    s.folders(minMs, onlyMusic)
                }
            }

            "getLibrarySignature" -> {
                val s = scanner ?: return replyDetached(result)
                val minMs = call.minDurationMs()
                val onlyMusic = call.argument<Boolean>("onlyMusic") ?: true
                runChecked(queryExecutor, result, "signature_failed", nullOnError = true) {
                    s.signature(minMs, onlyMusic)
                }
            }

            "getAlbumArt" -> {
                val loader = artLoader ?: return replyDetached(result)
                val uri = call.argument<String>("uri")
                if (uri.isNullOrEmpty()) {
                    result.error("invalid_argument", "uri is null or empty", null)
                    return
                }
                if (Uri.parse(uri).scheme != "content") {
                    result.error("invalid_argument", "Only content:// URIs are supported", null)
                    return
                }
                val size = (call.argument<Number>("size")?.toInt() ?: DEFAULT_ART_SIZE)
                    .coerceIn(MIN_ART_SIZE, MAX_ART_SIZE)
                runChecked(artExecutor, result, "art_failed") {
                    loader.load(uri, size)
                }
            }

            else -> result.notImplemented()
        }
    }

    private fun MethodCall.minDurationMs(): Long =
        (argument<Number>("minDurationMs")?.toLong() ?: 0L).coerceAtLeast(0L)

    private fun replyDetached(result: Result) {
        result.error("detached", "Plugin is detached from the engine.", null)
    }

    private fun fail(result: Result, nullOnError: Boolean, code: String, message: String?) {
        if (nullOnError) result.success(null) else result.error(code, message, null)
    }

    /** Delivers [action] on the main thread unless the engine is already gone. */
    private fun reply(action: () -> Unit) {
        mainHandler.post {
            if (!detached) action()
        }
    }

    /**
     * Runs [block] on [executor] and posts the outcome to the main thread.
     * Fails fast with `permission_denied` when the audio permission is missing.
     * Every failure, including running out of memory, becomes an error reply;
     * nothing escapes into the worker thread where it would crash the app.
     */
    private fun runChecked(
        executor: ExecutorService?,
        result: Result,
        errorCode: String,
        nullOnError: Boolean = false,
        block: () -> Any?,
    ) {
        if (!hasPermission()) {
            fail(result, nullOnError, ERROR_PERMISSION, "Audio permission has not been granted.")
            return
        }
        if (executor == null) {
            replyDetached(result)
            return
        }
        try {
            executor.execute {
                try {
                    val value = block()
                    reply { result.success(value) }
                } catch (e: SecurityException) {
                    Log.w(TAG, "$errorCode: permission problem: ${e.message}")
                    reply { fail(result, nullOnError, ERROR_PERMISSION, e.message) }
                } catch (e: Exception) {
                    Log.w(TAG, "$errorCode: ${e.message}")
                    reply { fail(result, nullOnError, errorCode, e.message) }
                } catch (e: OutOfMemoryError) {
                    Log.w(TAG, "$errorCode: out of memory")
                    reply { fail(result, nullOnError, errorCode, "Out of memory") }
                }
            }
        } catch (e: RejectedExecutionException) {
            replyDetached(result)
        }
    }

    // ---- Permission ----------------------------------------------------------------------------

    private fun requiredPermission(): String =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            Manifest.permission.READ_MEDIA_AUDIO
        } else {
            Manifest.permission.READ_EXTERNAL_STORAGE
        }

    // Before Android 6 the permission is granted at install time.
    private fun hasPermission(): Boolean {
        val context = appContext ?: return false
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return true
        return context.checkSelfPermission(requiredPermission()) == PackageManager.PERMISSION_GRANTED
    }

    private fun requestPermission(result: Result) {
        if (hasPermission()) {
            result.success(STATUS_GRANTED)
            return
        }
        val activity = activityBinding?.activity
        if (activity == null) {
            result.error("no_activity", "Requesting a permission needs a running Activity.", null)
            return
        }
        if (pendingPermissionResult != null) {
            result.error("request_in_progress", "A permission request is already running.", null)
            return
        }
        // Unreachable in practice (hasPermission() is true before Android 6), but
        // it also tells lint that requestPermissions() below needs API 23.
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) {
            result.success(STATUS_DENIED)
            return
        }
        pendingPermissionResult = result
        try {
            activity.requestPermissions(arrayOf(requiredPermission()), PERMISSION_REQUEST_CODE)
        } catch (e: Exception) {
            pendingPermissionResult = null
            result.error("request_failed", e.message, null)
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ): Boolean {
        if (requestCode != PERMISSION_REQUEST_CODE) return false
        // Not ours (for example another engine attached to the same Activity):
        // do not consume it.
        val pending = pendingPermissionResult ?: return false
        pendingPermissionResult = null

        val status = when {
            grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED ->
                STATUS_GRANTED

            // Empty results mean the dialog was interrupted: not a real answer.
            grantResults.isEmpty() -> STATUS_DENIED

            else -> {
                val activity = activityBinding?.activity
                val canAskAgain = activity != null &&
                    Build.VERSION.SDK_INT >= Build.VERSION_CODES.M &&
                    activity.shouldShowRequestPermissionRationale(requiredPermission())
                if (canAskAgain) STATUS_DENIED else STATUS_PERMANENTLY_DENIED
            }
        }
        pending.success(status)
        return true
    }

    private fun openAppSettings(): Boolean {
        val context: Context = activityBinding?.activity ?: appContext ?: return false
        return try {
            val intent = Intent(
                Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                Uri.fromParts("package", context.packageName, null),
            )
            intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            context.startActivity(intent)
            true
        } catch (e: Exception) {
            Log.w(TAG, "openAppSettings failed: ${e.message}")
            false
        }
    }

    private companion object {
        const val TAG = "DeviceMusicLibrary"
        const val CHANNEL_NAME = "snuu.device_music_library/methods"

        const val PERMISSION_REQUEST_CODE = 0x444D // "DM", must fit in 16 bits
        const val ERROR_PERMISSION = "permission_denied"

        const val STATUS_GRANTED = "granted"
        const val STATUS_DENIED = "denied"
        const val STATUS_PERMANENTLY_DENIED = "permanentlyDenied"

        const val ART_PARALLELISM = 4
        const val DEFAULT_ART_SIZE = 512
        const val MIN_ART_SIZE = 32
        const val MAX_ART_SIZE = 2048
    }
}
