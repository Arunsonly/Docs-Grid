package com.docsgrid.docs_grid

import android.app.Activity
import android.content.Intent
import android.content.ClipData
import androidx.core.content.FileProvider
import android.database.ContentObserver
import android.database.Cursor
import android.net.Uri
import android.content.ContentUris
import android.content.ContentValues
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.os.Bundle
import android.os.FileObserver
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.system.Os
import android.provider.DocumentsContract
import org.json.JSONObject
import java.security.MessageDigest
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit

private class MissingStorageChildException(message: String) : IllegalStateException(message)

class MainActivity : FlutterActivity() {
    // Android 10 and earlier have runtime storage permissions, not the
    // special all-files switch. Never treat denial as an empty library.
    private fun hasSharedStorageAccess(): Boolean {
        if (android.os.Build.VERSION.SDK_INT >= 30) return Environment.isExternalStorageManager()
        if (android.os.Build.VERSION.SDK_INT == 29 && !Environment.isExternalStorageLegacy()) return false
        return checkSelfPermission(android.Manifest.permission.READ_EXTERNAL_STORAGE) ==
            android.content.pm.PackageManager.PERMISSION_GRANTED &&
            checkSelfPermission(android.Manifest.permission.WRITE_EXTERNAL_STORAGE) ==
            android.content.pm.PackageManager.PERMISSION_GRANTED
    }

    private var fullDisplayReported = false

    // FlutterActivity normally reports fully drawn on its first Flutter frame.
    // DocsGrid reports it only after the authoritative Home readiness handshake.
    // Do not invoke the base implementation: that would measure TTID as TTFD.
    override fun onFlutterUiDisplayed() {
        // Rendering/first-frame dispatch remains owned by Flutter's delegate.
    }

    // Storage providers may perform a remote query for every directory.
    // A small bounded pool keeps scans responsive without creating unbounded IO.
    private val storageExecutor = ThreadPoolExecutor(4, 4, 0L, TimeUnit.MILLISECONDS, ArrayBlockingQueue<Runnable>(64))
    // Cheap Grid directory checks must not queue behind PDF scans or copies.
    private val gridDirectoryExecutor = ThreadPoolExecutor(2, 2, 0L, TimeUnit.MILLISECONDS, ArrayBlockingQueue<Runnable>(32))
    // Lazy single background worker: duplicate checks cannot occupy the
    // foreground storage or Grid-directory executors.
    private val duplicateExecutor = ThreadPoolExecutor(1, 1, 0L, TimeUnit.MILLISECONDS, ArrayBlockingQueue<Runnable>(2))
    private val mainHandler = Handler(Looper.getMainLooper())
    private val channelName = "docsgrid/storage"
    private val requestChooseFolder = 4817
    private val requestMediaStoreRename = 4818
    private val requestAppLockCredential = 4819
    private var appLockResult: MethodChannel.Result? = null
    private var appLockCancellation: android.os.CancellationSignal? = null
    private data class PendingMediaRename(
        val uri: Uri,
        val name: String,
        val result: MethodChannel.Result,
    )
    private var pendingMediaRename: PendingMediaRename? = null
    private var pendingFolderResult: MethodChannel.Result? = null
    private var pendingRecoverySelection = false
    private var pendingPdfRecoverySelection = false
    private var pendingBackupChainSelection = false
    private var pendingBackupExportSelection = false
    private var storageChangeSink: EventChannel.EventSink? = null
    private val storageObservers = mutableListOf<ContentObserver>()
    private var storageObserversRegistered = false
    private var storageObservationForeground = false
    private var storageChangeRunnable: Runnable? = null
    private val pendingMediaUris = linkedSetOf<String>()
    private val pendingLocalPaths = linkedSetOf<String>()
    private var pendingUnscopedChange = false
    // FileObserver complements MediaStore/SAF ContentObservers: a bounded,
    // non-recursive, foreground-only watch on common local PDF locations.
    private val localPdfFileObservers = mutableListOf<FileObserver>()
    private val localPdfWatchEvents = FileObserver.CLOSE_WRITE or FileObserver.MOVED_TO or
        FileObserver.MOVED_FROM or FileObserver.DELETE

    @Volatile private var gridWatchSink: EventChannel.EventSink? = null
    private val gridWatchLock = Any()
    private val gridWatchers = linkedMapOf<String, FileObserver>()
    private val gridSafWatchers = linkedMapOf<String, ContentObserver>()
    private val gridWatchMask = FileObserver.CLOSE_WRITE or FileObserver.MOVED_TO or
        FileObserver.MOVED_FROM or FileObserver.DELETE or FileObserver.DELETE_SELF or FileObserver.MOVE_SELF

    // Restrict the observer to managed user-visible documents; never watch
    // System, backup, temporary, thumbnail, or private operational folders.
    private fun gridLocalRoots(): List<java.io.File> {
        if (!hasSharedStorageAccess()) return emptyList()
        val saved = getSharedPreferences("docsgrid_storage", MODE_PRIVATE)
            .getString("docsgrid_uri", null) ?: return emptyList()
        val uri = Uri.parse(saved)
        if (uri.scheme != "file") return emptyList()
        val root = java.io.File(uri.path ?: return emptyList()).canonicalFile
        return listOf("My Files", "Folders", "Documents").map { java.io.File(root, it).canonicalFile }
    }

    private fun isGridLocalPath(file: java.io.File, roots: List<java.io.File>): Boolean =
        roots.any { root -> file == root || file.path.startsWith(root.path + java.io.File.separator) }

    private fun stopGridWatches() {
        synchronized(gridWatchLock) {
            for (observer in gridWatchers.values) {
                try { observer.stopWatching() } catch (_: Exception) {}
            }
            gridWatchers.clear()
            for (observer in gridSafWatchers.values) {
                try { contentResolver.unregisterContentObserver(observer) } catch (_: Exception) {}
            }
            gridSafWatchers.clear()
        }
    }

    private fun setGridWatches(paths: List<String>): Map<String, Any> {
        val roots = gridLocalRoots()
        val prefs = getSharedPreferences("docsgrid_storage", MODE_PRIVATE)
        val candidates = linkedSetOf<String>()
        val unfiled = prefs.getString("documents_uri", null)
            ?: prefs.getString("tree_uri", null)
        for (saved in listOfNotNull(unfiled, prefs.getString("folders_uri", null))) {
            val uri = Uri.parse(saved)
            if (uri.scheme == "file") uri.path?.let { candidates.add(it) }
            else if (uri.scheme == "content") candidates.add(saved)
        }
        candidates.addAll(paths)
        val desired = linkedSetOf<String>()
        val safDesired = linkedSetOf<String>()
        for (path in candidates) {
            if (desired.size + safDesired.size >= 1024) break
            try {
                if (path.startsWith("content://")) {
                    if (gridSafAllowed(Uri.parse(path))) safDesired.add(path)
                    continue
                }
                val dir = java.io.File(path).canonicalFile
                if (isGridLocalPath(dir, roots) && dir.isDirectory && dir.canRead()) desired.add(dir.path)
            } catch (_: Exception) {}
        }
        synchronized(gridWatchLock) {
            if (gridWatchSink == null) return mapOf("watched" to 0)
            val newlyWatched = mutableListOf<String>()
            for (path in gridWatchers.keys.toList()) {
                if (path !in desired) {
                    try { gridWatchers.remove(path)?.stopWatching() } catch (_: Exception) {}
                }
            }
            for (path in desired) {
                if (gridWatchers.containsKey(path)) continue
                try {
                    @Suppress("DEPRECATION")
                    val observer = object : FileObserver(path, gridWatchMask) {
                        override fun onEvent(event: Int, child: String?) {
                            if ((event and (FileObserver.DELETE_SELF or FileObserver.MOVE_SELF)) != 0) {
                                synchronized(gridWatchLock) {
                                    if (gridWatchers[path] === this) {
                                        gridWatchers.remove(path)
                                        try { stopWatching() } catch (_: Exception) {}
                                    }
                                }
                                mainHandler.post { gridWatchSink?.success(mapOf("directory" to path)) }
                                return
                            }
                            if (child == null || !child.endsWith(".pdf", true) ||
                                child.contains('/') || child == "." || child == "..") return
                            val changed = java.io.File(path, child).absolutePath
                            mainHandler.post { gridWatchSink?.success(changed) }
                        }
                    }
                    observer.startWatching()
                    gridWatchers[path] = observer
                    newlyWatched.add(path)
                } catch (_: Exception) {
                    // No inference about missing files from an unavailable observer.
                }
            }
            for (uri in gridSafWatchers.keys.toList()) {
                if (uri !in safDesired) {
                    try { gridSafWatchers.remove(uri)?.let { contentResolver.unregisterContentObserver(it) } } catch (_: Exception) {}
                }
            }
            for (value in safDesired) {
                if (gridSafWatchers.containsKey(value)) continue
                try {
                    val uri = Uri.parse(value)
                    val parent = resolveParentUri(uri)
                    val children = DocumentsContract.buildChildDocumentsUriUsingTree(uri, DocumentsContract.getDocumentId(parent))
                    val observer = object : ContentObserver(mainHandler) {
                        override fun onChange(selfChange: Boolean) {
                            gridWatchSink?.success(mapOf("directory" to value))
                        }
                        override fun onChange(selfChange: Boolean, changedUri: Uri?) {
                            gridWatchSink?.success(mapOf("directory" to value))
                        }
                    }
                    contentResolver.registerContentObserver(children, true, observer)
                    try {
                        contentResolver.registerContentObserver(parent, true, observer)
                    } catch (_: Exception) {}
                    gridSafWatchers[value] = observer
                } catch (_: Exception) {}
            }
            return mapOf("watched" to gridWatchers.size, "safWatched" to gridSafWatchers.size,
                "watchedPaths" to gridWatchers.keys.toList(), "newlyWatchedPaths" to newlyWatched,
                "candidates" to candidates.size, "unfiled" to (unfiled ?: ""))
        }
    }

    private fun gridSafAllowed(uri: Uri): Boolean {
        if (uri.scheme != "content" || !(uri.pathSegments.firstOrNull() == "tree")) return false
        return try {
            val treeId = DocumentsContract.getTreeDocumentId(uri)
            val prefs = getSharedPreferences("docsgrid_storage", MODE_PRIVATE)
            val roots = listOfNotNull(prefs.getString("docsgrid_uri", null),
                prefs.getString("documents_uri", null), prefs.getString("tree_uri", null))
            val configured = roots.any { value ->
                val root = Uri.parse(value)
                root.scheme == "content" && root.authority == uri.authority &&
                    (root.pathSegments.firstOrNull() == "tree") && DocumentsContract.getTreeDocumentId(root) == treeId
            }
            configured && contentResolver.persistedUriPermissions.any {
                it.isReadPermission && it.uri.authority == uri.authority &&
                    (it.uri.pathSegments.firstOrNull() == "tree") && DocumentsContract.getTreeDocumentId(it.uri) == treeId
            }
        } catch (_: Exception) { false }
    }

    // A complete scoped metadata snapshot, never a recursive walk or PDF read.
    // Local directory stamps avoid re-enumeration after a cold process restart.
    private fun snapshotGridDirectory(value: String, knownStamp: String?): Map<String, Any> {
        val incomplete = mapOf("complete" to false)
        try {
            if (value.startsWith("content://")) {
                val uri = Uri.parse(value)
                if (!gridSafAllowed(uri)) return incomplete
                val parent = resolveParentUri(uri)
                val parentOk = contentResolver.query(parent,
                    arrayOf(DocumentsContract.Document.COLUMN_MIME_TYPE), null, null, null)?.use {
                    it.moveToFirst() && it.getString(0) == DocumentsContract.Document.MIME_TYPE_DIR &&
                        !it.extras.getBoolean("loading", false) && it.extras.getString("error").isNullOrEmpty()
                } ?: false
                if (!parentOk) return incomplete
                val children = DocumentsContract.buildChildDocumentsUriUsingTree(uri, DocumentsContract.getDocumentId(parent))
                val entries = mutableListOf<Map<String, Any>>()
                val complete = contentResolver.query(children, arrayOf(
                    DocumentsContract.Document.COLUMN_DOCUMENT_ID,
                    DocumentsContract.Document.COLUMN_DISPLAY_NAME,
                    DocumentsContract.Document.COLUMN_MIME_TYPE,
                    DocumentsContract.Document.COLUMN_SIZE,
                    DocumentsContract.Document.COLUMN_LAST_MODIFIED), null, null, null)?.use { cursor ->
                    if (cursor.extras.getBoolean("loading", false) || !cursor.extras.getString("error").isNullOrEmpty()) return@use false
                    val id = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_DOCUMENT_ID)
                    val name = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_DISPLAY_NAME)
                    val mime = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_MIME_TYPE)
                    val size = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_SIZE)
                    val modified = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_LAST_MODIFIED)
                    if (id < 0 || name < 0 || mime < 0) return@use false
                    while (cursor.moveToNext()) {
                        if (cursor.isNull(id) || cursor.isNull(name) || cursor.isNull(mime)) return@use false
                        val filename = cursor.getString(name)
                        val kind = cursor.getString(mime)
                        if (kind == DocumentsContract.Document.MIME_TYPE_DIR ||
                            (!filename.endsWith(".pdf", true) && kind != "application/pdf")) continue
                        if (entries.size >= 20000) return@use false
                        val hasSize = size >= 0 && !cursor.isNull(size) && cursor.getLong(size) >= 0
                        entries.add(mapOf("uri" to DocumentsContract.buildDocumentUriUsingTree(uri, cursor.getString(id)).toString(),
                            "name" to filename, "size" to (if (hasSize) cursor.getLong(size) else 0L),
                            "sizeKnown" to hasSize,
                            "lastModified" to (if (modified >= 0 && !cursor.isNull(modified)) cursor.getLong(modified) else 0L)))
                    }
                    !cursor.extras.getBoolean("loading", false) && cursor.extras.getString("error").isNullOrEmpty()
                } ?: false
                return if (complete) mapOf("complete" to true, "entries" to entries, "stamp" to "") else incomplete
            }
            val directory = java.io.File(value).canonicalFile
            if (!isGridLocalPath(directory, gridLocalRoots()) || !directory.isDirectory ||
                !Os.access(directory.path, android.system.OsConstants.R_OK or android.system.OsConstants.X_OK)) return incomplete
            fun stamp(): String {
                val st = Os.stat(directory.path)
                return "${st.st_dev}:${st.st_ino}:${st.st_mtime}:${st.st_ctime}:${directory.lastModified()}"
            }
            val before = stamp()
            // Timestamp granularity can hide changes made within the same tick.
            // Avoid skipping a recently modified directory.
            if (knownStamp == before && System.currentTimeMillis() - directory.lastModified() > 2000L) {
                return mapOf("complete" to true, "unchanged" to true, "stamp" to before)
            }
            val children = directory.listFiles() ?: return incomplete
            val entries = mutableListOf<Map<String, Any>>()
            for (child in children) {
                if (!child.name.endsWith(".pdf", true)) continue
                val st = Os.stat(child.path)
                if (!android.system.OsConstants.S_ISREG(st.st_mode)) continue
                if (entries.size >= 20000) return incomplete
                entries.add(mapOf("uri" to Uri.fromFile(child).toString(), "name" to child.name,
                    "size" to st.st_size, "sizeKnown" to true, "lastModified" to child.lastModified()))
            }
            if (before != stamp()) return incomplete
            val safeStamp = if (System.currentTimeMillis() - directory.lastModified() > 2000L) before else ""
            return mapOf("complete" to true, "stamp" to safeStamp, "entries" to entries)
        } catch (_: Exception) { return incomplete }
    }

    private fun probeGridPdf(path: String): Map<String, Any> {
        val unknown = mapOf("state" to "unknown")
        try {
            val file = java.io.File(path).canonicalFile
            if (!file.name.endsWith(".pdf", true) || !isGridLocalPath(file, gridLocalRoots())) return unknown
            val parent = file.parentFile ?: return unknown
            // Missing permission, an inaccessible provider, or a missing parent
            // is not evidence that this individual PDF has been deleted.
            if (!Os.access(parent.path, android.system.OsConstants.R_OK or android.system.OsConstants.X_OK)) return unknown
            val uri = Uri.fromFile(file).toString()
            val stat = try { Os.stat(file.path) } catch (error: android.system.ErrnoException) {
                if (error.errno == android.system.OsConstants.ENOENT &&
                    Os.access(parent.path, android.system.OsConstants.R_OK or android.system.OsConstants.X_OK)) {
                    return mapOf("state" to "missing", "uri" to uri)
                }
                return unknown
            }
            if (!android.system.OsConstants.S_ISREG(stat.st_mode) ||
                !Os.access(file.path, android.system.OsConstants.R_OK)) return unknown
            return mapOf("state" to "available", "uri" to uri, "size" to stat.st_size, "modified" to stat.st_mtime)
        } catch (_: Exception) { return unknown }
    }

    private fun finishAppLock(success: Boolean) {
        val result = appLockResult
        appLockResult = null
        appLockCancellation = null
        result?.success(success)
    }

    @Suppress("DEPRECATION")
    private fun authenticateAppLock(result: MethodChannel.Result) {
        if (appLockResult != null) {
            result.error("BUSY", "Authentication is already in progress.", null)
            return
        }
        val keyguard = getSystemService(android.app.KeyguardManager::class.java)
        if (keyguard == null || !keyguard.isDeviceSecure) {
            result.success(false)
            return
        }
        appLockResult = result
        try {
            if (android.os.Build.VERSION.SDK_INT >= 30) {
                val allowed = android.hardware.biometrics.BiometricManager.Authenticators.BIOMETRIC_STRONG or
                    android.hardware.biometrics.BiometricManager.Authenticators.DEVICE_CREDENTIAL
                val biometric = getSystemService(android.hardware.biometrics.BiometricManager::class.java)
                if (biometric != null && biometric.canAuthenticate(allowed) ==
                    android.hardware.biometrics.BiometricManager.BIOMETRIC_SUCCESS) {
                    val cancellation = android.os.CancellationSignal()
                    appLockCancellation = cancellation
                    val prompt = android.hardware.biometrics.BiometricPrompt.Builder(this)
                        .setTitle("Unlock DocsGrid")
                        .setSubtitle("Use your device authentication")
                        .setAllowedAuthenticators(allowed)
                        .build()
                    prompt.authenticate(cancellation, mainExecutor,
                        object : android.hardware.biometrics.BiometricPrompt.AuthenticationCallback() {
                            override fun onAuthenticationSucceeded(value: android.hardware.biometrics.BiometricPrompt.AuthenticationResult) {
                                if (appLockCancellation === cancellation) finishAppLock(true)
                            }
                            override fun onAuthenticationError(errorCode: Int, errString: CharSequence) {
                                if (appLockCancellation === cancellation) finishAppLock(false)
                            }
                        })
                    return
                }
            }
            // Older Android releases use the system credential confirmation
            // activity; never substitute a custom PIN or bypass authentication.
            val credential = keyguard.createConfirmDeviceCredentialIntent("Unlock DocsGrid", "Confirm your screen lock")
            if (credential == null) finishAppLock(false)
            else startActivityForResult(credential, requestAppLockCredential)
        } catch (_: Exception) {
            finishAppLock(false)
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "docsgrid/about")
            .setMethodCallHandler { call, result ->
                if (call.method == "openPrivacyPolicy") {
                    val url = call.arguments as? String
                    if (url != "https://arunsonly.github.io/Docs-Grid/privacy.html?v=2") {
                        result.success(false)
                    } else {
                        try {
                            startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url)))
                            result.success(true)
                        } catch (_: android.content.ActivityNotFoundException) {
                            result.success(false)
                        } catch (_: SecurityException) {
                            result.success(false)
                        }
                    }
                } else if (call.method != "installedVersion") {
                    result.notImplemented()
                } else {
                    try {
                        @Suppress("DEPRECATION")
                        val info = packageManager.getPackageInfo(packageName, 0)
                        @Suppress("DEPRECATION")
                        val build = if (android.os.Build.VERSION.SDK_INT >= 28) info.longVersionCode else info.versionCode.toLong()
                        result.success(mapOf("version" to (info.versionName ?: ""), "build" to build.toString()))
                    } catch (error: Exception) {
                        result.error("VERSION_UNAVAILABLE", "Installed version is unavailable", null)
                    }
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "docsgrid/app_lock")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "available" -> result.success(getSystemService(android.app.KeyguardManager::class.java)?.isDeviceSecure == true)
                    "authenticate" -> authenticateAppLock(result)
                    else -> result.notImplemented()
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "docsgrid/app_lifecycle")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "reportFullDisplay" -> {
                        // Called after Flutter's authoritative Home state is
                        // rendered, not on first frame or a cached summary.
                        if (!fullDisplayReported) {
                            fullDisplayReported = true
                            android.util.Log.i("DocsGridFullDisplay", "core_home_ready")
                            reportFullyDrawn()
                        }
                        result.success(null)
                    }
                    "moveTaskToBack" -> {
                        // Match the Android Home gesture at DocsGrid's tab root.
                        // This keeps the Activity, SQLite handle and tab state
                        // available for an instant warm resume.
                        result.success(moveTaskToBack(true))
                    }
                    else -> result.notImplemented()
                }
            }
        // A new channel is required because Android cannot change the sound of
        // an already-created channel. Respect subsequent user sound settings.
        if (android.os.Build.VERSION.SDK_INT >= 26) {
            val manager = getSystemService(android.app.NotificationManager::class.java)
            if (manager.getNotificationChannel("docsgrid_reminders_v4") == null) {
                val channel = android.app.NotificationChannel("docsgrid_reminders_v4",
                    "Document reminders", android.app.NotificationManager.IMPORTANCE_HIGH)
                channel.description = "Audible local reminders for your documents"
                channel.enableVibration(true)
                channel.setSound(android.provider.Settings.System.DEFAULT_NOTIFICATION_URI,
                    android.media.AudioAttributes.Builder()
                        .setUsage(android.media.AudioAttributes.USAGE_NOTIFICATION)
                        .setContentType(android.media.AudioAttributes.CONTENT_TYPE_SONIFICATION).build())
                manager.createNotificationChannel(channel)
            }
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "docsgrid/notifications")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "reminderSoundName" -> {
                        try {
                            if (android.os.Build.VERSION.SDK_INT < 26) {
                                result.success("Default")
                            } else {
                                val channel = getSystemService(android.app.NotificationManager::class.java)
                                    .getNotificationChannel("docsgrid_reminders_v4")
                                val uri = channel?.sound
                                val name = when {
                                    channel == null -> "Default"
                                    uri == null || channel.importance < android.app.NotificationManager.IMPORTANCE_DEFAULT -> "Silent"
                                    android.media.RingtoneManager.isDefault(uri) -> "Default"
                                    else -> android.media.RingtoneManager.getRingtone(this, uri)?.getTitle(this) ?: "Custom"
                                }
                                result.success(name)
                            }
                        } catch (_: Exception) {
                            result.success("System settings")
                        }
                    }
                    "isReminderSoundEnabled" -> {
                        val audio = getSystemService(android.content.Context.AUDIO_SERVICE) as android.media.AudioManager
                        val volume = audio.getStreamVolume(android.media.AudioManager.STREAM_NOTIFICATION)
                        val audible = if (android.os.Build.VERSION.SDK_INT >= 26) {
                            val channel = getSystemService(android.app.NotificationManager::class.java)
                                .getNotificationChannel("docsgrid_reminders_v4")
                            channel != null && channel.sound != null &&
                                channel.importance >= android.app.NotificationManager.IMPORTANCE_DEFAULT
                        } else true
                        result.success(audible && volume > 0 &&
                            audio.ringerMode == android.media.AudioManager.RINGER_MODE_NORMAL)
                    }
                    "openAppNotifications", "openSettings" -> {
                        try {
                            val settingsIntent = if (android.os.Build.VERSION.SDK_INT >= 26 &&
                                call.method == "openAppNotifications" &&
                                !getSystemService(android.app.NotificationManager::class.java).areNotificationsEnabled()) {
                                Intent(android.provider.Settings.ACTION_APP_NOTIFICATION_SETTINGS).apply {
                                    putExtra(android.provider.Settings.EXTRA_APP_PACKAGE, packageName)
                                }
                            } else if (android.os.Build.VERSION.SDK_INT >= 26) {
                                Intent(android.provider.Settings.ACTION_CHANNEL_NOTIFICATION_SETTINGS).apply {
                                    putExtra(android.provider.Settings.EXTRA_APP_PACKAGE, packageName)
                                    putExtra(android.provider.Settings.EXTRA_CHANNEL_ID, "docsgrid_reminders_v4")
                                }
                            } else {
                                Intent(android.provider.Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                                    data = Uri.parse("package:$packageName")
                                }
                            }
                            startActivity(settingsIntent)
                            result.success(true)
                        } catch (error: Exception) {
                            result.error("SETTINGS_ERROR", error.message ?: "Could not open notification settings.", null)
                        }
                    }
                    else -> result.notImplemented()
                }
            }
        // Grid watchers remain active during Activity pause while the process
        // survives. They are independent of Phone's foreground-only observer.
        EventChannel(flutterEngine.dartExecutor.binaryMessenger, "docsgrid/grid_external_events")
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) { gridWatchSink = events }
                override fun onCancel(arguments: Any?) { gridWatchSink = null; stopGridWatches() }
            })
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "docsgrid/grid_external")
            .setMethodCallHandler { call, result ->
                if (call.method != "setWatches" && call.method != "probe" && call.method != "snapshotDirectory") {
                    result.notImplemented()
                } else {
                    try {
                        gridDirectoryExecutor.execute {
                            val reply = onMainThreadResult(result)
                            try {
                                when (call.method) {
                                    "setWatches" -> {
                                        val paths = (call.arguments as? List<*>)?.filterIsInstance<String>() ?: emptyList()
                                        reply.success(setGridWatches(paths))
                                    }
                                    "probe" -> reply.success(probeGridPdf(call.arguments as? String ?: ""))
                                    "snapshotDirectory" -> reply.success(snapshotGridDirectory(
                                        call.argument<String>("directory") ?: "", call.argument<String>("knownStamp")))
                                    else -> reply.notImplemented()
                                }
                            } catch (error: Exception) { reply.error("GRID_STORAGE_ERROR", error.message, null) }
                        }
                    } catch (_: RejectedExecutionException) {
                        result.error("BUSY", "Grid storage observer is busy.", null)
                    }
                }
            }
        EventChannel(flutterEngine.dartExecutor.binaryMessenger, "docsgrid/storage_changes")
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    storageChangeSink = events
                    registerStorageChangeObservers()
                }

                override fun onCancel(arguments: Any?) {
                    storageChangeSink = null
                    unregisterStorageChangeObservers()
                }
            })
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "docsgrid/duplicates")
            .setMethodCallHandler { call, result ->
                if (call.method != "probe") {
                    result.notImplemented()
                } else {
                    try {
                        duplicateExecutor.execute {
                            val reply = onMainThreadResult(result)
                            try {
                                android.os.Process.setThreadPriority(android.os.Process.THREAD_PRIORITY_BACKGROUND)
                                val uri = Uri.parse(call.argument<String>("uri") ?: throw IllegalArgumentException("Missing PDF URI"))
                                reply.success(duplicateProbe(uri, call.argument<Boolean>("hash") == true))
                            } catch (error: Exception) {
                                reply.error("DUPLICATE_PROBE", error.message, null)
                            }
                        }
                    } catch (_: RejectedExecutionException) {
                        result.error("BUSY", "Duplicate worker is busy.", null)
                    }
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
            .setMethodCallHandler { call, result ->
                val mainThreadOnly = call.method == "chooseFolder" || call.method == "chooseRecoveryFolder" ||
                    call.method == "choosePdfRecoveryFolder" || call.method == "chooseBackupChainFolder" ||
                    call.method == "chooseBackupExportFolder" || call.method == "openPdf"
                if (mainThreadOnly) {
                    handleStorageCall(call, result)
                } else if (call.method == "checkLocalGridDirectory") {
                    try {
                        gridDirectoryExecutor.execute {
                            handleStorageCall(call, onMainThreadResult(result))
                        }
                    } catch (_: RejectedExecutionException) {
                        result.error("BUSY", "Grid directory checks are busy. Please retry.", null)
                    }
                } else if (call.method == "consumeSharedPdfs") {
                    // Clear the Activity intent only after the bounded queue
                    // accepts the work, so an incoming share is not discarded.
                    val incomingIntent = intent
                    val accepted = enqueueStorageCall(result) {
                        handleStorageCall(call, onMainThreadResult(result), incomingIntent)
                    }
                    if (accepted) setIntent(Intent())
                } else {
                    enqueueStorageCall(result) {
                        handleStorageCall(call, onMainThreadResult(result))
                    }
                }
            }
    }

    override fun onResume() {
        super.onResume()
        storageObservationForeground = true
        registerStorageChangeObservers()
    }

    override fun onPause() {
        storageObservationForeground = false
        unregisterStorageChangeObservers()
        super.onPause()
    }

    private fun registerStorageChangeObservers() {
        if (!storageObservationForeground ||
            storageObserversRegistered || storageChangeSink == null) return
        val observedUris = linkedMapOf<String, Uri>()
        observedUris["media"] = MediaStore.Files.getContentUri("external")
        if (android.os.Build.VERSION.SDK_INT >= 29) {
            try {
                MediaStore.getExternalVolumeNames(this).forEach { volume ->
                    observedUris["volume:$volume"] = MediaStore.Files.getContentUri(volume)
                }
            } catch (_: Exception) {
                // The aggregate external observer above remains as a fallback.
            }
        }
        try {
            contentResolver.persistedUriPermissions
                .filter { it.isReadPermission }
                .forEach { permission ->
                    observedUris[permission.uri.toString()] = permission.uri
                }
        } catch (_: Exception) {
            // MediaStore observation remains available when SAF grants cannot be read.
        }

        observedUris.values.forEach { uri ->
            try {
                val observer = object : ContentObserver(mainHandler) {
                    override fun onChange(selfChange: Boolean) {
                        scheduleStorageChangeEvent()
                    }

                    override fun onChange(selfChange: Boolean, changedUri: Uri?) {
                        scheduleStorageChangeEvent(changedUri = changedUri)
                    }
                }
                contentResolver.registerContentObserver(uri, true, observer)
                storageObservers.add(observer)
            } catch (_: Exception) {
                // A provider can reject observation. Resume reconciliation still runs.
            }
        }
        storageObserversRegistered = true
        startLocalPdfFileObservers()
    }

    private fun unregisterStorageChangeObservers() {
        stopLocalPdfFileObservers()
        storageChangeRunnable?.let { mainHandler.removeCallbacks(it) }
        storageChangeRunnable = null
        pendingMediaUris.clear()
        pendingLocalPaths.clear()
        pendingUnscopedChange = false
        storageObservers.forEach { observer ->
            try { contentResolver.unregisterContentObserver(observer) } catch (_: Exception) {}
        }
        storageObservers.clear()
        storageObserversRegistered = false
    }

    private fun startLocalPdfFileObservers() {
        if (localPdfFileObservers.isNotEmpty()) return
        // Do not request any additional permission. Without access, the
        // existing ContentObservers and resume refresh remain authoritative.
        if (!hasSharedStorageAccess()) return

        val root = try {
            Environment.getExternalStorageDirectory().canonicalFile
        } catch (_: Exception) {
            return
        }
        if (!root.isDirectory || !root.canRead()) return

        // Android FileObserver does not watch subdirectories recursively.
        // Restrict its scope to known, high-value PDF download locations;
        // MediaStore/SAF and resume reconciliation still cover other paths.
        // Never monitor DocsGrid's own portable data or backup directories.
        val relativeDirectories = listOf(
            "", "Download", "Downloads", "Documents", "Bluetooth",
            "DCIM", "Pictures",
            "WhatsApp/Media/WhatsApp Documents",
            "Android/media/com.whatsapp/WhatsApp/Media/WhatsApp Documents",
            "Android/media/com.whatsapp.w4b/WhatsApp Business/Media/WhatsApp Business Documents",
            "Telegram/Telegram Documents",
            "Android/media/org.telegram.messenger/Telegram/Telegram Documents"
        )
        val rootPrefix = root.path + java.io.File.separator
        val seen = hashSetOf<String>()
        for (relative in relativeDirectories) {
            if (localPdfFileObservers.size >= 16) break
            val directory = try {
                java.io.File(root, relative).canonicalFile
            } catch (_: Exception) {
                continue
            }
            if ((directory != root && !directory.path.startsWith(rootPrefix)) ||
                !directory.isDirectory || !directory.canRead() ||
                !seen.add(directory.path)) continue
            try {
                // String constructor remains available on older Android
                // releases; FileObserver(File, mask) requires API 29.
                @Suppress("DEPRECATION")
                val observer = object : FileObserver(directory.path, localPdfWatchEvents) {
                    override fun onEvent(event: Int, path: String?) {
                        if (path == null || !path.endsWith(".pdf", ignoreCase = true) ||
                            (event and localPdfWatchEvents) == 0) return
                        // Callbacks arrive off the UI thread. Reuse the
                        // existing 650 ms ContentObserver debounce, never
                        // perform a file scan or filesystem write here.
                        mainHandler.post {
                            if (storageObservationForeground &&
                                storageObserversRegistered &&
                                storageChangeSink != null) {
                                scheduleStorageChangeEvent(
                                    localPath = java.io.File(directory, path).absolutePath
                                )
                            }
                        }
                    }
                }
                observer.startWatching()
                localPdfFileObservers.add(observer) // strong ref until stopWatching
            } catch (_: Exception) {
                // An inaccessible/OEM-specific directory must not break the app.
            }
        }
    }

    private fun stopLocalPdfFileObservers() {
        for (observer in localPdfFileObservers) {
            try {
                observer.stopWatching()
            } catch (_: Exception) {
                // Failure to stop a single watch must not interrupt lifecycle.
            }
        }
        localPdfFileObservers.clear()
    }

    private fun scheduleStorageChangeEvent(
        changedUri: Uri? = null,
        localPath: String? = null
    ) {
        // Precise MediaStore item URIs and local paths can be refreshed without
        // querying the entire PDF library. All other events reconcile fully.
        if (!pendingUnscopedChange) {
            if (localPath != null) {
                pendingLocalPaths.add(localPath)
            } else if (changedUri != null && changedUri.authority == "media" &&
                changedUri.pathSegments.size == 3 &&
                changedUri.pathSegments[1] == "file" &&
                changedUri.lastPathSegment?.toLongOrNull() != null) {
                pendingMediaUris.add(changedUri.toString())
            } else {
                pendingUnscopedChange = true
            }
            if (pendingMediaUris.size + pendingLocalPaths.size > 48) {
                pendingUnscopedChange = true
            }
            if (pendingUnscopedChange) {
                // Never retain an unbounded burst of per-file paths/URIs.
                // An opaque/overflowed event will get one full reconciliation.
                pendingMediaUris.clear()
                pendingLocalPaths.clear()
            }
        }
        storageChangeRunnable?.let { mainHandler.removeCallbacks(it) }
        val task = Runnable {
            storageChangeSink?.success(mapOf(
                "changedAt" to System.currentTimeMillis(),
                "mediaUris" to pendingMediaUris.toList(),
                "paths" to pendingLocalPaths.toList(),
                "requiresFullRefresh" to pendingUnscopedChange
            ))
            pendingMediaUris.clear()
            pendingLocalPaths.clear()
            pendingUnscopedChange = false
        }
        storageChangeRunnable = task
        mainHandler.postDelayed(task, 650L)
    }

    private fun queryPhonePdfChanges(
        mediaUris: List<String>, localPaths: List<String>
    ): Map<String, Any> {
        // A bounded, fail-closed fast path. Never modify the filesystem here.
        if (android.os.Build.VERSION.SDK_INT < 29 ||
            (!hasSharedStorageAccess()) ||
            mediaUris.size + localPaths.size !in 1..48) {
            return mapOf("complete" to false)
        }
        val volumeNames = MediaStore.getExternalVolumeNames(this)
        val targets = linkedMapOf<String, MutableList<Pair<String, List<String>>>>()
        val touchedUris = linkedSetOf<String>()
        val touchedPaths = linkedSetOf<String>()
        val watchedFiles = linkedMapOf<String, java.io.File>()

        for (value in mediaUris) {
            val uri = try { Uri.parse(value) }
                catch (_: Exception) { return mapOf("complete" to false) }
            val parts = uri.pathSegments
            if (uri.scheme != "content" || uri.authority != "media" ||
                parts.size != 3 || parts[1] != "file" ||
                parts[2].toLongOrNull() == null || parts[0] !in volumeNames) {
                return mapOf("complete" to false)
            }
            touchedUris.add(value)
            targets.getOrPut(parts[0]) { mutableListOf() }
                .add(MediaStore.MediaColumns._ID + " = ?" to listOf(parts[2]))
        }

        if (localPaths.isNotEmpty()) {
            val root = try { Environment.getExternalStorageDirectory().canonicalFile }
                catch (_: Exception) { return mapOf("complete" to false) }
            val prefix = root.path + java.io.File.separator
            if (!root.isDirectory || MediaStore.VOLUME_EXTERNAL_PRIMARY !in volumeNames) {
                return mapOf("complete" to false)
            }
            for (raw in localPaths) {
                val file = try { java.io.File(raw).canonicalFile }
                    catch (_: Exception) { return mapOf("complete" to false) }
                if (!file.path.startsWith(prefix) || !file.name.endsWith(".pdf", true) ||
                    file.name.length > 255) return mapOf("complete" to false)
                val relative = file.path.substring(prefix.length)
                    .replace(java.io.File.separatorChar, '/')
                val folder = relative.substringBeforeLast('/', "")
                val relativeFolder = if (folder.isEmpty()) "" else "$folder/"
                val key = "Internal/$relative"
                touchedPaths.add(key)
                watchedFiles[key] = file
                targets.getOrPut(MediaStore.VOLUME_EXTERNAL_PRIMARY) { mutableListOf() }
                    .add(
                        "(" + MediaStore.MediaColumns.RELATIVE_PATH + " = ? AND " +
                            MediaStore.MediaColumns.DISPLAY_NAME + " = ?)" to
                            listOf(relativeFolder, file.name)
                    )
            }
        }
        if (targets.isEmpty()) return mapOf("complete" to false)
        val scoped = targets.mapValues { (_, predicates) ->
            Pair(predicates.joinToString(" OR ", "(", ")") { it.first },
                predicates.flatMap { it.second })
        }
        val result = queryPhonePdfIndex(scoped)
        if (result["complete"] != true) return mapOf("complete" to false)
        @Suppress("UNCHECKED_CAST")
        val found = result["entries"] as List<Map<String, Any>>

        // MediaStore occasionally retains rows for recently deleted files.
        // Do not re-add a row for an absent path merely because it is indexed.
        val absentPaths = watchedFiles.filterValues { !it.isFile }.keys
        val entries = found.filterNot { item ->
            val folder = (item["folderPath"] as? String).orEmpty().ifEmpty { "Internal" }
            val name = item["name"] as? String ?: ""
            "$folder/$name" in absentPaths
        }

        // File creation may precede MediaStore indexing. An existing local
        // PDF without a matching row is NOT proof of deletion: reconcile.
        for ((key, file) in watchedFiles) {
            if (file.isFile && entries.none { item ->
                val folder = (item["folderPath"] as? String).orEmpty().ifEmpty { "Internal" }
                "$folder/${item["name"]}" == key
            }) return mapOf("complete" to false)
        }
        return mapOf(
            "complete" to true,
            "entries" to entries,
            "touchedUris" to touchedUris.toList(),
            "touchedPaths" to touchedPaths.toList(),
            "mountedVolumes" to volumeNames.toList().sorted(),
            "volumes" to (result["volumes"] ?: emptyMap<String, Any>())
        )
    }

    // Lightweight invalidation token, no PDF row query or filesystem walk.
    private fun phonePdfVolumeSnapshot(): Map<String, Any> {
        if (android.os.Build.VERSION.SDK_INT < 30 ||
            !Environment.isExternalStorageManager()) return mapOf("complete" to false)
        return try {
            val volumes = MediaStore.getExternalVolumeNames(this).toList().sorted()
            val states = linkedMapOf<String, Map<String, Any>>()
            volumes.forEachIndexed { index, volume ->
                states[volume] = mapOf(
                    "version" to MediaStore.getVersion(this, volume),
                    "generation" to MediaStore.getGeneration(this, volume),
                    "label" to if (volume == MediaStore.VOLUME_EXTERNAL_PRIMARY)
                        "Internal" else "External storage $index"
                )
            }
            mapOf("complete" to volumes.isNotEmpty(), "volumes" to states)
        } catch (_: Exception) {
            mapOf("complete" to false)
        }
    }

    private fun queryPhonePdfIndex(
        scopedSelections: Map<String, Pair<String, List<String>>>? = null
    ): Map<String, Any> {
        if (!hasSharedStorageAccess()) {
            throw SecurityException("Allow Full internal storage access to index all shared PDF files.")
        }

        val entries = mutableListOf<Map<String, Any>>()
        val volumeStates = linkedMapOf<String, Map<String, Any>>()
        // A user-chosen SAF folder and the top-level Internal Storage/DocsGrid
        // must be excluded just like the old Android/media Grid location.
        // Resolve the exact managed root, never infer it from a folder name.
        val activeGridRoot = getSharedPreferences("docsgrid_storage", MODE_PRIVATE)
            .getString("docsgrid_uri", null)
        val managedPrimaryRelative = activeGridRoot?.let { raw ->
            runCatching {
                val parsed = Uri.parse(raw)
                when (parsed.scheme) {
                    "file" -> {
                        val primary = Environment.getExternalStorageDirectory().canonicalFile
                        val actual = java.io.File(parsed.path ?: "").canonicalFile
                        val prefix = primary.path.trimEnd('/') + "/"
                        if (actual.path.startsWith(prefix))
                            actual.path.removePrefix(prefix).trim('/').lowercase(java.util.Locale.ROOT)
                        else null
                    }
                    "content" -> {
                        val id = runCatching {
                            DocumentsContract.getDocumentId(parsed)
                        }.getOrNull() ?: runCatching {
                            DocumentsContract.getTreeDocumentId(parsed)
                        }.getOrNull()
                        id?.takeIf { it.startsWith("primary:", ignoreCase = true) }
                            ?.substringAfter(':')?.trim('/')?.lowercase(java.util.Locale.ROOT)
                    }
                    else -> null
                }
            }.getOrNull()
        }?.takeIf { it.isNotEmpty() }
        val volumes = if (android.os.Build.VERSION.SDK_INT >= 29) {
            MediaStore.getExternalVolumeNames(this).toList().sorted()
        } else {
            listOf("external")
        }
        // Android 9 and earlier do not expose RELATIVE_PATH or per-volume
        // generation values consistently. The caller will use the verified
        // recursive scan on those releases instead of mis-grouping every PDF.
        var complete = android.os.Build.VERSION.SDK_INT >= 29

        volumes.forEachIndexed { volumeIndex, volumeName ->
            if (scopedSelections != null && volumeName !in scopedSelections) return@forEachIndexed
            try {
                val collection = if (android.os.Build.VERSION.SDK_INT >= 29) {
                    MediaStore.Files.getContentUri(volumeName)
                } else {
                    MediaStore.Files.getContentUri("external")
                }
                val relativePathColumn = if (android.os.Build.VERSION.SDK_INT >= 29) {
                    MediaStore.MediaColumns.RELATIVE_PATH
                } else {
                    null
                }
                val projection = mutableListOf(
                    MediaStore.MediaColumns._ID,
                    MediaStore.MediaColumns.DISPLAY_NAME,
                    MediaStore.MediaColumns.MIME_TYPE,
                    MediaStore.MediaColumns.SIZE,
                    MediaStore.MediaColumns.DATE_MODIFIED
                )
                relativePathColumn?.let { projection.add(it) }
                if (android.os.Build.VERSION.SDK_INT >= 30) {
                    projection.add(MediaStore.MediaColumns.GENERATION_MODIFIED)
                    projection.add(MediaStore.MediaColumns.IS_TRASHED)
                }

                val version = if (android.os.Build.VERSION.SDK_INT >= 30) {
                    MediaStore.getVersion(this, volumeName)
                } else {
                    "legacy"
                }
                val generation = if (android.os.Build.VERSION.SDK_INT >= 30) {
                    MediaStore.getGeneration(this, volumeName)
                } else {
                    0L
                }
                volumeStates[volumeName] = mapOf(
                    "version" to version,
                    "generation" to generation,
                    "label" to if (volumeName == MediaStore.VOLUME_EXTERNAL_PRIMARY) {
                        "Internal"
                    } else {
                        "External storage ${volumeIndex}"
                    }
                )

                val idIndexName = MediaStore.MediaColumns._ID
                val nameIndexName = MediaStore.MediaColumns.DISPLAY_NAME
                val mimeIndexName = MediaStore.MediaColumns.MIME_TYPE
                val sizeIndexName = MediaStore.MediaColumns.SIZE
                val modifiedIndexName = MediaStore.MediaColumns.DATE_MODIFIED
                val relativeIndexName = relativePathColumn
                // Exclude MediaStore's own trash flag; OEMs that implement trash
                // as a hidden directory are filtered by relativePath below.
                val pdfSelection = if (android.os.Build.VERSION.SDK_INT >= 30) {
                    "($mimeIndexName = ? OR $nameIndexName LIKE ?) AND " +
                        MediaStore.MediaColumns.IS_TRASHED + " = 0"
                } else {
                    "$mimeIndexName = ? OR $nameIndexName LIKE ?"
                }
                val scoped = scopedSelections?.get(volumeName)
                contentResolver.query(
                    collection,
                    projection.toTypedArray(),
                    if (scoped == null) pdfSelection else "$pdfSelection AND (${scoped.first})",
                    if (scoped == null) arrayOf("application/pdf", "%.pdf") else
                        arrayOf("application/pdf", "%.pdf") + scoped.second.toTypedArray(),
                    "$modifiedIndexName DESC"
                )?.use { cursor ->
                    val idIndex = cursor.getColumnIndex(idIndexName)
                    val nameIndex = cursor.getColumnIndex(nameIndexName)
                    val mimeIndex = cursor.getColumnIndex(mimeIndexName)
                    val sizeIndex = cursor.getColumnIndex(sizeIndexName)
                    val modifiedIndex = cursor.getColumnIndex(modifiedIndexName)
                    val relativeIndex = relativeIndexName?.let {
                        cursor.getColumnIndex(it)
                    } ?: -1
                    val generationIndex = if (android.os.Build.VERSION.SDK_INT >= 30) {
                        cursor.getColumnIndex(MediaStore.MediaColumns.GENERATION_MODIFIED)
                    } else {
                        -1
                    }
                    if (idIndex < 0 || nameIndex < 0) {
                        throw IllegalStateException("MediaStore returned incomplete PDF columns.")
                    }
                    while (cursor.moveToNext()) {
                        val name = cursor.getString(nameIndex) ?: continue
                        if (!name.lowercase().endsWith(".pdf")) continue
                        val relativePath = if (relativeIndex >= 0 && !cursor.isNull(relativeIndex)) {
                            cursor.getString(relativeIndex).orEmpty()
                                .replace('\\', '/').trim('/')
                        } else {
                            ""
                        }
                        val normalized = relativePath.lowercase()
                        // Android/Samsung file-manager trash folders are not live Phone files.
                        val pathSegments = normalized.split('/').filter { it.isNotBlank() }
                        if (pathSegments.any {
                            it == ".trash" || it == ".trashed" || it == ".recycle" ||
                                it == "recycle_bin" || it == "recycle bin"
                        }) continue
                        // DocsGrid-managed files belong to the Grid library, not Phone storage.
                        // Match the installed applicationId, not the Kotlin namespace.
                        // Keep former managed roots excluded from Phone results too.
                        val activeManagedRoot = "android/media/${packageName.lowercase(java.util.Locale.ROOT)}"
                        if ((volumeName == MediaStore.VOLUME_EXTERNAL_PRIMARY &&
                             managedPrimaryRelative != null &&
                             (normalized == managedPrimaryRelative ||
                              normalized.startsWith("$managedPrimaryRelative/"))) ||
                            normalized.startsWith("$activeManagedRoot/") ||
                            normalized == activeManagedRoot ||
                            normalized.startsWith("android/media/com.docsgrid/") ||
                            normalized == "android/media/com.docsgrid" ||
                            normalized.startsWith("android/media/docsgrid/") ||
                            normalized == "android/media/docsgrid") {
                            continue
                        }
                        var sizeKnown = sizeIndex >= 0 && !cursor.isNull(sizeIndex) &&
                            cursor.getLong(sizeIndex) >= 0L
                        var size = if (sizeKnown) cursor.getLong(sizeIndex) else 0L
                        var modifiedMillis = if (modifiedIndex >= 0 && !cursor.isNull(modifiedIndex)) {
                            cursor.getLong(modifiedIndex).coerceAtLeast(0L) * 1000L
                        } else {
                            0L
                        }
                        val itemUri = ContentUris.withAppendedId(collection, cursor.getLong(idIndex))
                        if (!sizeKnown || size <= 0L || modifiedMillis <= 0L) {
                            val actual = phoneStat(itemUri)
                            if (actual != null && actual.st_size >= 0L) {
                                size = actual.st_size
                                sizeKnown = true
                                if (actual.st_mtime > 0L) modifiedMillis = actual.st_mtime * 1000L
                            } else if (size == 0L) {
                                sizeKnown = false
                            }
                        }
                        val label = if (volumeName == MediaStore.VOLUME_EXTERNAL_PRIMARY) {
                            "Internal"
                        } else {
                            "External storage ${volumeIndex}"
                        }
                        val folderPath = when {
                            relativePath.isEmpty() -> ""
                            label == "Internal" -> "Internal/$relativePath"
                            else -> "$label/$relativePath"
                        }
                        val item = mutableMapOf<String, Any>(
                            "name" to name,
                            "uri" to itemUri.toString(),
                            "isDirectory" to false,
                            "sizeBytes" to size,
                            "sizeKnown" to sizeKnown,
                            "lastModified" to modifiedMillis,
                            "folderPath" to folderPath,
                            "volumeName" to volumeName
                        )
                        if (generationIndex >= 0 && !cursor.isNull(generationIndex)) {
                            item["generationModified"] = cursor.getLong(generationIndex)
                        }
                        entries.add(item)
                    }
                } ?: throw IllegalStateException("MediaStore could not query volume $volumeName.")
            } catch (error: Exception) {
                complete = false
                volumeStates[volumeName] = mapOf(
                    "error" to (error.message ?: "Volume query failed"),
                    "label" to if (volumeName == MediaStore.VOLUME_EXTERNAL_PRIMARY) {
                        "Internal"
                    } else {
                        "External storage ${volumeIndex}"
                    }
                )
            }
        }

        entries.sortByDescending { it["lastModified"] as Long }
        return mapOf(
            "entries" to entries,
            "volumes" to volumeStates,
            "complete" to complete
        )
    }

    private fun enqueueStorageCall(result: MethodChannel.Result, task: () -> Unit): Boolean {
        return try {
            storageExecutor.execute { task() }
            true
        } catch (_: RejectedExecutionException) {
            result.error("BUSY", "DocsGrid storage is busy. Please retry after the current file operation finishes.", null)
            false
        }
    }

    private fun onMainThreadResult(result: MethodChannel.Result): MethodChannel.Result =
        object : MethodChannel.Result {
            override fun success(value: Any?) { mainHandler.post { result.success(value) } }
            override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) {
                mainHandler.post { result.error(errorCode, errorMessage, errorDetails) }
            }
            override fun notImplemented() { mainHandler.post { result.notImplemented() } }
        }

    private fun handleStorageCall(
        call: MethodCall,
        result: MethodChannel.Result,
        incomingShareIntent: Intent? = null,
    ) {
                    try {
                        when (call.method) {
                            "chooseFolder", "chooseRecoveryFolder", "choosePdfRecoveryFolder", "chooseBackupChainFolder", "chooseBackupExportFolder" -> {
                                if (pendingFolderResult != null) {
                                    result.error("BUSY", "Folder picker is already open.", null)
                                } else {
                                    pendingFolderResult = result
                                    pendingRecoverySelection = call.method == "chooseRecoveryFolder"
                                    pendingPdfRecoverySelection = call.method == "choosePdfRecoveryFolder"
                                    pendingBackupChainSelection = call.method == "chooseBackupChainFolder"
                                    pendingBackupExportSelection = call.method == "chooseBackupExportFolder"
                                    val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE)
                                    intent.addFlags(
                                        Intent.FLAG_GRANT_READ_URI_PERMISSION or
                                            Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
                                            Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION
                                    )
                                    startActivityForResult(intent, requestChooseFolder)
                                }
                            }
                            "getFreeStorageBytes" -> {
                                result.success(android.os.StatFs(android.os.Environment.getDataDirectory().path).availableBytes)
                            }
                            "getOldDocsGridRoots" -> {
                                // Discovery must never call getPortableDataLocations:
                                // that method creates directories and updates storage preferences.
                                if (!hasSharedStorageAccess()) {
                                    throw SecurityException("Allow Full internal storage access before checking previous DocsGrid data.")
                                }
                                val internal = Environment.getExternalStorageDirectory().canonicalFile
                                val media = java.io.File(internal, "Android/media")
                                result.success(listOf(
                                    java.io.File(internal, "DocsGrid"),
                                    java.io.File(media, packageName),
                                    java.io.File(media, "DocsGrid")
                                ).map { Uri.fromFile(it).toString() }.distinct())
                            }
                            "getDocsGridInstallTime" -> {
                                @Suppress("DEPRECATION")
                                val info = packageManager.getPackageInfo(packageName, 0)
                                result.success(info.firstInstallTime)
                            }
                            "getPortableDataLocations" -> {
                                // A user-selected SAF recovery tree remains usable without
                                // MANAGE_EXTERNAL_STORAGE. Return its persisted opaque URIs
                                // before attempting the automatic Android/media layout.
                                val saved = getSharedPreferences("docsgrid_storage", MODE_PRIVATE)
                                val savedRoot = saved.getString("docsgrid_uri", null)
                                val savedDatabase = saved.getString("database_uri", null)
                                val savedRecovery = saved.getString("recovery_uri", null)
                                val savedLibrary = saved.getString("folders_uri", null)
                                    ?: saved.getString("my_files_uri", null)
                                val savedDocuments = saved.getString("documents_uri", null)
                                val hasAllFilesAccess = hasSharedStorageAccess()
                                val savedRootDocumentId = savedRoot
                                    ?.takeIf { it.startsWith("content://") }
                                    ?.let { rootUri ->
                                        val parsed = Uri.parse(rootUri)
                                        // Picker may select Android/media parent: the
                                        // tree ID then names the parent, while the
                                        // document ID names its DocsGrid child.
                                        runCatching {
                                            DocumentsContract.getDocumentId(parsed)
                                        }.getOrNull() ?: runCatching {
                                            DocumentsContract.getTreeDocumentId(parsed)
                                        }.getOrNull()
                                    }
                                    ?.replace('\\', '/')
                                    ?.lowercase()
                                    .orEmpty()
                                val savedRootIsLegacyDocsGrid =
                                    savedRootDocumentId.contains("android/media/docsgrid")
                                // Previous "Existing DocsGrid folder" recovery wrongly
                                // replaced active local file:// preferences with a SAF
                                // view of that SAME primary-volume directory. Full
                                // incremental backup only supports file://, so its
                                // archives disappeared from Usage and new backups failed.
                                // Rebind only verified primary-volume canonical paths;
                                // never redirect a genuinely selected SD-card tree.
                                val savedRootIsPrimaryCanonical =
                                    savedRootDocumentId.startsWith(
                                        "primary:android/media/${packageName.lowercase()}"
                                    )
                                if (savedRoot?.startsWith("content://") == true &&
                                    savedRecovery?.startsWith("content://") == true &&
                                    savedLibrary?.startsWith("content://") == true &&
                                    !(hasAllFilesAccess &&
                                      (savedRootIsLegacyDocsGrid || savedRootIsPrimaryCanonical))) {
                                    val selectedLocations = mutableMapOf<String, String>(
                                        "rootUri" to savedRoot,
                                        "recoveryUri" to savedRecovery,
                                        "libraryUri" to savedLibrary
                                    )
                                    if (savedDocuments?.startsWith("content://") == true) {
                                        selectedLocations["documentsUri"] = savedDocuments
                                    }
                                    // Extend an existing, user-selected portable tree in place.
                                    // All additions are idempotent; no old recovery data is moved.
                                    try {
                                        val rootUri = Uri.parse(savedRoot)
                                        val systemUri = ensureDirectory(rootUri, "System")
                                        // Database snapshots and ZIP backups must share this
                                        // same selected DocsGrid root. Do not reuse a stale
                                        // database_uri that may point at Android/media/com.docsgrid.
                                        val databaseUri = ensureDirectory(systemUri, "Database")
                                        selectedLocations["databaseUri"] = databaseUri.toString()
                                        val backupsUri = ensureDirectory(systemUri, "Backups")
                                        val fullBackupsUri = ensureDirectory(backupsUri, "Full")
                                        val databaseBackupsUri = ensureDirectory(backupsUri, "Database")
                                        val recoveryUri = Uri.parse(savedRecovery)
                                        val restoreReportsUri = ensureDirectory(recoveryUri, "Reports")
                                        val restoreCheckpointsUri = ensureDirectory(recoveryUri, "Checkpoints")
                                        selectedLocations["backupsUri"] = backupsUri.toString()
                                        selectedLocations["fullBackupsUri"] = fullBackupsUri.toString()
                                        selectedLocations["databaseBackupsUri"] = databaseBackupsUri.toString()
                                        selectedLocations["restoreReportsUri"] = restoreReportsUri.toString()
                                        selectedLocations["restoreCheckpointsUri"] = restoreCheckpointsUri.toString()
                                        saved.edit()
                                            .putString("database_uri", databaseUri.toString())
                                            .putString("backups_uri", backupsUri.toString())
                                            .putString("full_backups_uri", fullBackupsUri.toString())
                                            .putString("database_backups_uri", databaseBackupsUri.toString())
                                            .putString("restore_reports_uri", restoreReportsUri.toString())
                                            .putString("restore_checkpoints_uri", restoreCheckpointsUri.toString())
                                            .apply()
                                    } catch (_: Exception) {
                                        // Older or limited SAF providers may not support all
                                        // optional subfolders. Existing core URIs remain valid.
                                    }
                                    selectedLocations.putAll(privateOperationalLocations())
                                    result.success(selectedLocations)
                                    return
                                }
                                // Initialize the automatic portable tree independently of backup discovery.
                                // A fresh install must never require an old snapshot to create storage.
                                if (!hasAllFilesAccess) {
                                    throw IllegalStateException("Allow Full internal storage access in DocsGrid Settings, then retry portable storage setup.")
                                }
                                // Fresh Android installations use the top-level shared
                                // Internal Storage/DocsGrid folder, not Documents/DocsGrid
                                // or Android/media. Existing installations must keep
                                // their current, populated storage until an explicit
                                // verified migration; do not move or delete old PDFs.
                                val internalRoot = android.os.Environment
                                    .getExternalStorageDirectory().canonicalFile
                                val mediaRoot = java.io.File(internalRoot, "Android/media")
                                val legacyRoot = java.io.File(mediaRoot, "DocsGrid")
                                val previousRoot = java.io.File(mediaRoot, packageName).canonicalFile
                                val preferredRoot = java.io.File(internalRoot, "DocsGrid").canonicalFile
                                val existingSavedRoot = savedRoot
                                    ?.takeIf { it.startsWith("file://") }
                                    ?.let { uri -> runCatching {
                                        java.io.File(Uri.parse(uri).path ?: "").canonicalFile
                                    }.getOrNull() }
                                    ?.takeIf { it == previousRoot || it == preferredRoot }
                                val root = when {
                                    existingSavedRoot != null && existingSavedRoot.isDirectory -> existingSavedRoot
                                    preferredRoot.isDirectory &&
                                        (java.io.File(preferredRoot, "My Files").exists() ||
                                         java.io.File(preferredRoot, "System").exists()) -> preferredRoot
                                    previousRoot.isDirectory &&
                                        listOf("My Files", "System", "Documents",
                                            "Folders", "Database", "Recovery").any { child ->
                                            java.io.File(previousRoot, child).isDirectory
                                        } -> previousRoot
                                    else -> preferredRoot
                                }
                                val myFiles = java.io.File(root, "My Files")
                                val unfiled = java.io.File(myFiles, "Unfiled")
                                val folders = java.io.File(myFiles, "Folders")
                                val shared = java.io.File(myFiles, "Shared")
                                val system = java.io.File(root, "System")
                                val databaseFolder = java.io.File(system, "Database")
                                val recoveryFolder = java.io.File(system, "Recovery")
                                val backupsFolder = java.io.File(system, "Backups")
                                val fullBackupsFolder = java.io.File(backupsFolder, "Full")
                                val databaseBackupsFolder = java.io.File(backupsFolder, "Database")
                                val restoreReportsFolder = java.io.File(recoveryFolder, "Reports")
                                val restoreCheckpointsFolder = java.io.File(recoveryFolder, "Checkpoints")
                                val required = listOf(root, myFiles, unfiled, folders, shared, system,
                                    databaseFolder, recoveryFolder, backupsFolder, fullBackupsFolder,
                                    databaseBackupsFolder, restoreReportsFolder, restoreCheckpointsFolder)
                                required.forEach { directory ->
                                    if (!directory.exists() && !directory.mkdirs() && !directory.isDirectory) {
                                        throw IllegalStateException("Could not create DocsGrid storage folder: ${directory.name}")
                                    }
                                    if (!directory.isDirectory) {
                                        throw IllegalStateException("DocsGrid storage path is not a directory: ${directory.name}")
                                    }
                                }
                                val database = Uri.fromFile(databaseFolder).toString()
                                val recovery = Uri.fromFile(recoveryFolder).toString()
                                val library = Uri.fromFile(folders).toString()
                                val documents = Uri.fromFile(unfiled).toString()
                                val prefs = getSharedPreferences("docsgrid_storage", MODE_PRIVATE)
                                prefs.edit()
                                    .putString("docsgrid_uri", Uri.fromFile(root).toString())
                                    .putString("database_uri", database)
                                    .putString("recovery_uri", recovery)
                                    .putString("folders_uri", library)
                                    .putString("my_files_uri", library)
                                    .putString("documents_uri", documents)
                                    .putString("shared_uri", Uri.fromFile(shared).toString())
                                    .putString("backups_uri", Uri.fromFile(backupsFolder).toString())
                                    .putString("full_backups_uri", Uri.fromFile(fullBackupsFolder).toString())
                                    .putString("database_backups_uri", Uri.fromFile(databaseBackupsFolder).toString())
                                    .putString("restore_reports_uri", Uri.fromFile(restoreReportsFolder).toString())
                                    .putString("restore_checkpoints_uri", Uri.fromFile(restoreCheckpointsFolder).toString())
                                    .apply()
                                pruneEmptyLegacyOperationalFolders(system)
                                result.success(mapOf(
                                    "rootUri" to Uri.fromFile(root).toString(),
                                    "legacyRootUri" to Uri.fromFile(legacyRoot).toString(),
                                    "databaseUri" to database,
                                    "recoveryUri" to recovery,
                                    "libraryUri" to library,
                                    "documentsUri" to documents,
                                    "sharedUri" to Uri.fromFile(shared).toString(),
                                    "backupsUri" to Uri.fromFile(backupsFolder).toString(),
                                    "fullBackupsUri" to Uri.fromFile(fullBackupsFolder).toString(),
                                    "databaseBackupsUri" to Uri.fromFile(databaseBackupsFolder).toString(),
                                    "restoreReportsUri" to Uri.fromFile(restoreReportsFolder).toString(),
                                    "restoreCheckpointsUri" to Uri.fromFile(restoreCheckpointsFolder).toString()
                                ) + privateOperationalLocations())
                            }
                            "getSelectedFolder" -> {
                                val prefs = getSharedPreferences("docsgrid_storage", MODE_PRIVATE)
                                val uri = prefs.getString("folders_uri", null) ?: prefs.getString("my_files_uri", null)
                                val hasAllFiles = hasSharedStorageAccess()
                                val selected = if (hasAllFiles) {
                                    Uri.fromFile(android.os.Environment.getExternalStorageDirectory()).toString()
                                } else uri
                                result.success(selected?.let {
                                    mapOf("uri" to it, "name" to if (hasAllFiles) "Internal storage" else "DocsGrid/Folders")
                                })
                            }
                            "phonePdfVolumeSnapshot" -> result.success(phonePdfVolumeSnapshot())
                            "queryPhonePdfIndex" -> result.success(queryPhonePdfIndex())
                            "queryPhonePdfChanges" -> {
                                val mediaUris = call.argument<List<String>>("mediaUris") ?: emptyList()
                                val paths = call.argument<List<String>>("paths") ?: emptyList()
                                result.success(queryPhonePdfChanges(mediaUris, paths))
                            }
                            "getAccessibleScanRoots" -> {
                                val roots = linkedMapOf<String, Map<String, String>>()
                                val hasAllFiles = hasSharedStorageAccess()
                                if (hasAllFiles) {
                                    // getExternalFilesDirs exposes the app-specific directory on
                                    // each mounted shared-storage volume. Walk back to each volume
                                    // root so removable SD cards are included when Android grants
                                    // MANAGE_EXTERNAL_STORAGE.
                                    getExternalFilesDirs(null).filterNotNull().forEachIndexed { index, appDirectory ->
                                        val appPath = appDirectory.canonicalPath
                                        val marker = "/Android/data/$packageName"
                                        val markerIndex = appPath.indexOf(marker)
                                        if (markerIndex >= 0) {
                                            val volumeRoot = java.io.File(appPath.substring(0, markerIndex))
                                            if (volumeRoot.isDirectory && volumeRoot.canRead()) {
                                                val label = if (index == 0) "Internal storage" else "External storage $index"
                                                roots[volumeRoot.canonicalPath] = mapOf(
                                                    "uri" to Uri.fromFile(volumeRoot).toString(),
                                                    "name" to label
                                                )
                                            }
                                        }
                                    }
                                }
                                val prefs = getSharedPreferences("docsgrid_storage", MODE_PRIVATE)
                                val docsGridRoots = listOfNotNull(
                                    prefs.getString("docsgrid_uri", null),
                                    prefs.getString("folders_uri", null),
                                    prefs.getString("my_files_uri", null),
                                    prefs.getString("documents_uri", null),
                                    prefs.getString("database_uri", null),
                                    prefs.getString("recovery_uri", null)
                                ).toSet()
                                contentResolver.persistedUriPermissions.filter { it.isReadPermission }
                                    .forEachIndexed { index, permission ->
                                        val uri = permission.uri
                                        if (uri.toString() in docsGridRoots) return@forEachIndexed
                                        // When full shared-storage access is already available, the
                                        // primary: SAF subtree is covered by the file root. Keep
                                        // non-primary/removable SAF roots as independent locations.
                                        if (hasAllFiles) {
                                            val treeId = try { DocumentsContract.getTreeDocumentId(uri) } catch (_: Exception) { "" }
                                            if (treeId.startsWith("primary:")) return@forEachIndexed
                                        }
                                        roots.putIfAbsent(uri.toString(), mapOf("uri" to uri.toString(), "name" to "Granted folder ${index + 1}"))
                                    }
                                result.success(roots.values.toList())
                            }
                            "consumeSharedPdfs" -> result.success(consumeSharedPdfs(incomingShareIntent))
                            "finishSharedPdf" -> {
                                val path = call.argument<String>("path")
                                    ?: throw IllegalArgumentException("Staged PDF path missing")
                                val outcome = call.argument<String>("outcome")
                                    ?: throw IllegalArgumentException("Staged PDF outcome missing")
                                result.success(finishSharedPdf(path, outcome))
                            }
                            "checkStorageAccess" -> result.success(checkStorageAccess())
                            "resolveZipRestoreFileLocations" -> {
                                // ZIP extraction uses dart:io. Only identify the *same*
                                // existing user-selected primary-storage directories as
                                // file-backed paths, without changing any saved preferences.
                                val allowed = hasSharedStorageAccess()
                                if (!allowed) {
                                    result.error("RESTORE_PERMISSION_REQUIRED",
                                        "Full internal storage access is not currently granted to DocsGrid.", null)
                                } else {
                                    val selectedDocuments = call.argument<String>("documentsUri")
                                    val selectedLibrary = call.argument<String>("libraryUri")
                                    val prefs = getSharedPreferences("docsgrid_storage", MODE_PRIVATE)
                                    val savedLibrary = prefs.getString("folders_uri", null)
                                        ?: prefs.getString("my_files_uri", null)
                                    if (selectedDocuments == null || selectedLibrary == null ||
                                        selectedDocuments != prefs.getString("documents_uri", null) ||
                                        selectedLibrary != savedLibrary) {
                                        result.error("RESTORE_LOCATION_CHANGED",
                                            "DocsGrid storage locations changed during restore preparation. Reopen Backup & Recovery.", null)
                                    } else {
                                        val documents = localFileBackedRestoreDirectory(selectedDocuments)
                                        val folders = localFileBackedRestoreDirectory(selectedLibrary)
                                        if (documents == null || folders == null) {
                                            result.error("RESTORE_UNSUPPORTED_PROVIDER",
                                                "The selected DocsGrid storage folder is not a writable local primary-storage folder. No PDF or database was changed.", null)
                                        } else {
                                            result.success(mapOf(
                                                "documentsUri" to documents,
                                                "libraryUri" to folders
                                            ))
                                        }
                                    }
                                }
                            }
                            "hasAllFilesAccess" -> result.success(
                                hasSharedStorageAccess()
                            )
                            "getStorageUsage" -> {
                                val stats = android.os.StatFs(
                                    android.os.Environment.getExternalStorageDirectory().absolutePath
                                )
                                val totalBytes = stats.totalBytes.coerceAtLeast(0L)
                                val availableBytes = stats.availableBytes.coerceIn(0L, totalBytes)
                                result.success(mapOf(
                                    "totalBytes" to totalBytes,
                                    "availableBytes" to availableBytes,
                                    "usedBytes" to (totalBytes - availableBytes)
                                ))
                            }
                            "requestAllFilesAccess" -> {
                                if (hasSharedStorageAccess()) {
                                    result.success(true)
                                } else {
                                    val settingsIntent = Intent(
                                        if (android.os.Build.VERSION.SDK_INT >= 30)
                                            android.provider.Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION
                                        else android.provider.Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                                        Uri.parse("package:$packageName")
                                    )
                                    startActivity(settingsIntent)
                                    result.success(false)
                                }
                            }
                            "savePdf" -> {
                                val tree = Uri.parse(call.argument<String>("treeUri")!!)
                                val name = call.argument<String>("name")!!
                                val bytes = call.argument<ByteArray>("bytes")!!
                                result.success((if (tree.scheme == "file") createFilePdf(tree, name, bytes) else createPdf(tree, name, bytes)).toString())
                            }
                            "createDirectory" -> {
                                val parent = Uri.parse(call.argument<String>("parentUri")!!)
                                val name = call.argument<String>("name")!!
                                result.success((if (parent.scheme == "file") createFileDirectory(parent, name) else createDirectory(parent, name)).toString())
                            }
                            "movePhoneLocal" -> result.success(movePhoneLocal(
                                Uri.parse(call.argument<String>("sourceUri")!!),
                                Uri.parse(call.argument<String>("parentUri")!!),
                                call.argument<String>("name")!!))
                            "copyPdf" -> {
                                val source = Uri.parse(call.argument<String>("sourceUri")!!)
                                val parent = Uri.parse(call.argument<String>("parentUri")!!)
                                val name = call.argument<String>("name")!!
                                val preserveTime = call.argument<Boolean>("preserveLastModified") == true
                                result.success((if (parent.scheme == "file") copyFilePdf(source, parent, name, preserveTime) else copyPdf(source, parent, name, preserveTime)).toString())
                            }
                            "pdfMoveMetadata" -> {
                                val uri = Uri.parse(call.argument<String>("uri")!!)
                                result.success(pdfMoveMetadata(uri))
                            }
                            "thumbnailSourceRevision" -> {
                                val uri = Uri.parse(call.argument<String>("uri")!!)
                                result.success(thumbnailSourceRevision(uri))
                            }
                            "phonePdfLastModifiedMillis" -> {
                                val uri = Uri.parse(call.argument<String>("uri")!!)
                                val modified = if (uri.scheme == "file") {
                                    val file = fileForUri(uri)
                                    if (file.isFile) file.lastModified() else 0L
                                } else {
                                    val media = uri.authority == "media"
                                    val column = if (media) MediaStore.MediaColumns.DATE_MODIFIED
                                        else DocumentsContract.Document.COLUMN_LAST_MODIFIED
                                    contentResolver.query(uri, arrayOf(column), null, null, null)?.use { cursor ->
                                        if (cursor.moveToFirst() && !cursor.isNull(0)) {
                                            val value = cursor.getLong(0)
                                            if (media) value * 1000L else value
                                        } else 0L
                                    } ?: 0L
                                }
                                result.success(modified.takeIf { it > 0L })
                            }
                            "copyFileToStorage" -> {
                                val sourcePath = call.argument<String>("sourcePath")!!
                                val parent = Uri.parse(call.argument<String>("parentUri")!!)
                                val name = call.argument<String>("name")!!
                                val mimeType = call.argument<String>("mimeType") ?: "application/octet-stream"
                                val originalModified = call.argument<Number>("originalLastModifiedMillis")
                                    ?.toLong()?.takeIf { it > 0L }
                                result.success(copyPrivateFileToStorage(sourcePath, parent, name, mimeType, originalModified).toString())
                            }
                            "copyStorageFileToPath" -> {
                                val source = Uri.parse(call.argument<String>("sourceUri")!!)
                                val destinationPath = call.argument<String>("destinationPath")!!
                                result.success(copyStorageFileToPrivatePath(source, destinationPath))
                            }
                            "copyPdfToPath" -> {
                                val source = Uri.parse(call.argument<String>("sourceUri")!!)
                                val destinationPath = call.argument<String>("destinationPath")!!
                                val destination = java.io.File(destinationPath)
                                val parent = destination.parentFile
                                    ?: throw IllegalArgumentException("Destination folder is invalid.")
                                if (!parent.exists() && !parent.mkdirs()) {
                                    throw IllegalStateException("Could not create the destination folder.")
                                }
                                if (destination.exists()) {
                                    throw IllegalStateException("The destination file already exists.")
                                }
                                val temporary = java.io.File(parent, ".docsgrid-copy-${java.util.UUID.randomUUID()}.tmp")
                                val stamp = if (call.argument<Boolean>("preserveLastModified") == true)
                                    pdfModifiedMillisForMove(source) else null
                                try {
                                    // Source may be a granted content URI, a shared file URI,
                                    // or a DocsGrid-owned private file. The same validated
                                    // reader must be used for hashing and copying.
                                    val sourceDigest = digest(source, allowAppPrivateFile = true)
                                    openPdfSource(source, allowAppPrivateFile = true)?.use { input ->
                                        temporary.outputStream().buffered().use { output ->
                                            input.copyTo(output, 64 * 1024)
                                            output.flush()
                                        }
                                    } ?: throw IllegalStateException("Could not read the source PDF.")
                                    // The temporary copy is in app-private cache; the
                                    // permission flag is essential for SHA-256 verification.
                                    if (!sourceDigest.contentEquals(
                                            digest(Uri.fromFile(temporary), allowAppPrivateFile = true)
                                        )) {
                                        throw IllegalStateException("The temporary PDF copy failed SHA-256 verification.")
                                    }
                                    if (stamp != null && !temporary.setLastModified(stamp)) {
                                        throw IllegalStateException("Could not preserve original PDF modification time.")
                                    }
                                    if (destination.exists() || !temporary.renameTo(destination)) {
                                        throw IllegalStateException("Could not safely publish the copied PDF.")
                                    }
                                } finally {
                                    if (temporary.exists()) temporary.delete()
                                }
                                result.success(true)
                            }
                            "sha256Pdf" -> {
                                val uri = Uri.parse(call.argument<String>("uri")!!)
                                result.success(digest(uri).joinToString("") { "%02x".format(it) })
                            }
                            "samePhysicalPdf" -> {
                                val source = Uri.parse(call.argument<String>("sourceUri")!!)
                                val other = Uri.parse(call.argument<String>("otherUri")!!)
                                result.success(samePhysicalPdf(source, other))
                            }
                            "writeTextFile" -> {
                                val parent = Uri.parse(call.argument<String>("parentUri")!!)
                                val name = call.argument<String>("name")!!
                                val contents = call.argument<String>("contents")!!
                                result.success((if (parent.scheme == "file") writeFileText(parent, name, contents) else writeTextFile(parent, name, contents)).toString())
                            }
                            "readTextFile" -> {
                                val uri = Uri.parse(call.argument<String>("uri")!!)
                                // Never read attacker-controlled metadata without a bound.
                                // The 64 MiB ceiling also applies when SAF size is unknown.
                                val maxBytes = 64L * 1024 * 1024
                                val input = if (uri.scheme == "file") {
                                    fileForUri(uri).inputStream()
                                } else {
                                    contentResolver.openInputStream(uri)
                                } ?: throw IllegalStateException("Could not read metadata file.")
                                val bytes = input.use { stream ->
                                    val output = java.io.ByteArrayOutputStream()
                                    val chunk = ByteArray(64 * 1024)
                                    var total = 0L
                                    while (true) {
                                        val read = stream.read(chunk)
                                        if (read < 0) break
                                        total += read
                                        if (total > maxBytes) {
                                            throw IllegalStateException("Metadata exceeds the supported 64 MiB read limit.")
                                        }
                                        output.write(chunk, 0, read)
                                    }
                                    output.toByteArray()
                                }
                                result.success(String(bytes, Charsets.UTF_8))
                            }
                            "checkLocalGridDirectory" -> {
                                val uri = Uri.parse(call.argument<String>("uri")!!)
                                val directory = fileForUri(uri)
                                // Check permissions and directory type without enumerating children.
                                val stat = try {
                                    Os.stat(directory.path)
                                } catch (error: android.system.ErrnoException) {
                                    if (error.errno == android.system.OsConstants.ENOENT ||
                                        error.errno == android.system.OsConstants.ENOTDIR) {
                                        throw java.io.FileNotFoundException("Missing directory: ${directory.path}")
                                    }
                                    throw error
                                }
                                if (!android.system.OsConstants.S_ISDIR(stat.st_mode)) {
                                    throw IllegalStateException("The selected storage item is not a folder.")
                                }
                                if (!Os.access(directory.path, android.system.OsConstants.R_OK or android.system.OsConstants.X_OK)) {
                                    throw SecurityException("Android could not access this directory.")
                                }
                                result.success(true)
                            }
                            "listDirectory" -> {
                                val uri = Uri.parse(call.argument<String>("uri")!!)
                                result.success(if (uri.scheme == "file") listFileDirectory(uri) else listDirectory(uri))
                            }
                            "readPdf" -> {
                                val uri = Uri.parse(call.argument<String>("uri")!!)
                                val bytes = if (uri.scheme == "file") {
                                    fileForUri(uri).readBytes()
                                } else {
                                    contentResolver.openInputStream(uri)?.use { it.readBytes() }
                                        ?: throw IllegalStateException("Could not read the selected PDF.")
                                }
                                result.success(bytes)
                            }
                            "findChildUri" -> {
                                val parent = Uri.parse(call.argument<String>("parentUri")!!)
                                val name = call.argument<String>("name")!!
                                result.success((if (parent.scheme == "file") findFileChild(parent, name) else findChildUri(parent, name)).toString())
                            }
                            "renamePdf" -> {
                                val uri = Uri.parse(call.argument<String>("uri")!!)
                                val name = call.argument<String>("name")!!
                                validateLeafName(name)
                                val renamed = if (uri.scheme == "file") {
                                    val source = fileForUri(uri)
                                    val target = java.io.File(source.parentFile, name)
                                    if (target.exists() || !source.renameTo(target)) {
                                        throw IllegalStateException("Android could not rename this PDF.")
                                    }
                                    Uri.fromFile(target)
                                } else if (uri.authority == MediaStore.AUTHORITY) {
                                    // MediaStore content://media items are NOT DocumentsProvider URIs.
                                    val values = ContentValues().apply {
                                        put(MediaStore.MediaColumns.DISPLAY_NAME, name)
                                    }
                                    try {
                                        if (contentResolver.update(uri, values, null, null) != 1) {
                                            throw IllegalStateException("MediaStore did not rename this PDF.")
                                        }
                                    } catch (permission: SecurityException) {
                                        if (android.os.Build.VERSION.SDK_INT < 29) throw permission
                                        val consent = if (android.os.Build.VERSION.SDK_INT >= 30) {
                                            MediaStore.createWriteRequest(contentResolver, listOf(uri))
                                        } else {
                                            (permission as? android.app.RecoverableSecurityException)
                                                ?.userAction?.actionIntent
                                                ?: throw permission
                                        }
                                        // Only the requesting user may grant a MediaStore write.
                                        // The native call remains pending until Activity result.
                                        mainHandler.post {
                                            if (pendingMediaRename != null) {
                                                result.error("BUSY", "Another PDF rename permission request is active.", null)
                                            } else {
                                                pendingMediaRename = PendingMediaRename(uri, name, result)
                                                try {
                                                    startIntentSenderForResult(
                                                        consent.intentSender,
                                                        requestMediaStoreRename,
                                                        null, 0, 0, 0,
                                                    )
                                                } catch (error: Exception) {
                                                    pendingMediaRename = null
                                                    result.error("RENAME_PERMISSION", error.message ?: "Rename permission could not be requested.", null)
                                                }
                                            }
                                        }
                                        return
                                    }
                                    uri
                                } else {
                                    DocumentsContract.renameDocument(contentResolver, uri, name)
                                        ?: throw IllegalStateException("Android could not rename this PDF.")
                                }
                                result.success(renamed.toString())
                            }
                            "deletePdf" -> {
                                val uri = Uri.parse(call.argument<String>("uri")!!)
                                // Guard only verified moves; other deletion behavior is unchanged.
                                call.argument<String>("expectedSha256")?.let { expected ->
                                    require(Regex("^[a-f0-9]{64}$").matches(expected))
                                    val before = phoneStat(uri)
                                    check(digest(uri).joinToString("") { "%02x".format(it) } == expected) {
                                        "Phone PDF changed during Move. Original retained."
                                    }
                                    if (before != null) {
                                        val after = phoneStat(uri)
                                        check(after != null && before.st_dev == after.st_dev &&
                                            before.st_ino == after.st_ino && before.st_size == after.st_size &&
                                            before.st_mtime == after.st_mtime && before.st_ctime == after.st_ctime) {
                                            "Phone PDF changed during Move. Original retained."
                                        }
                                    }
                                }
                                if (uri.scheme == "file") {
                                val target = fileForUri(uri)
                                if (target.isDirectory && target.listFiles()?.isNotEmpty() == true) {
                                    throw IllegalStateException("Folder contains files or subfolders and cannot be deleted.")
                                }
                                result.success(target.delete())
                            } else {
                                if (uri.authority == "media") {
                                    // MediaStore item URIs are not SAF document URIs.
                                    result.success(contentResolver.delete(uri, null, null) > 0)
                                } else {
                                    val documentUri = resolveParentUri(uri)
                                    val metadata = contentResolver.query(
                                        documentUri, arrayOf(DocumentsContract.Document.COLUMN_MIME_TYPE),
                                        null, null, null
                                    ) ?: throw IllegalStateException("Could not inspect the selected storage item.")
                                    val mime = metadata.use { if (it.moveToFirst()) it.getString(0) else null }
                                    if (mime == DocumentsContract.Document.MIME_TYPE_DIR) {
                                        val documentId = DocumentsContract.getDocumentId(documentUri)
                                        val children = DocumentsContract.buildChildDocumentsUriUsingTree(uri, documentId)
                                        val cursor = contentResolver.query(
                                            children, arrayOf(DocumentsContract.Document.COLUMN_DOCUMENT_ID),
                                            null, null, null
                                        ) ?: throw IllegalStateException("Could not verify whether the folder is empty.")
                                        cursor.use {
                                            if (it.moveToFirst()) {
                                                throw IllegalStateException("Folder contains files or subfolders and cannot be deleted.")
                                            }
                                        }
                                    }
                                    result.success(DocumentsContract.deleteDocument(contentResolver, uri))
                                }
                            }
                            }
                            "openPdf" -> {
                                val requestedUri = Uri.parse(call.argument<String>("uri")!!)
                                val isGridPdf = call.argument<Boolean>("gridPdf") == true
                                // Grid uses a verified app-cache copy supplied by Dart.
                                // Export its FileProvider content URI, not a SAF tree or
                                // private file URI that the chosen reader cannot access.
                                val viewUri = if (isGridPdf) {
                                    val sharedCache = java.io.File(cacheDir, "docsgrid_grid_pdf").canonicalFile
                                    val staged = java.io.File(
                                        requestedUri.path ?: throw IllegalArgumentException("Invalid Grid PDF URI.")
                                    ).canonicalFile
                                    if (requestedUri.scheme != "file" ||
                                        staged.parentFile != sharedCache ||
                                        !staged.isFile ||
                                        !staged.name.startsWith("grid_") ||
                                        !staged.name.endsWith(".pdf")) {
                                        throw SecurityException("Only a verified temporary Grid PDF can be opened.")
                                    }
                                    FileProvider.getUriForFile(
                                        this,
                                        "$packageName.docsgrid_grid_pdf",
                                        staged
                                    )
                                } else {
                                    // Keep the existing Phone Storage URI untouched.
                                    requestedUri
                                }
                                val intent = Intent(Intent.ACTION_VIEW).apply {
                                    setDataAndType(viewUri, "application/pdf")
                                    addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                                    if (isGridPdf) {
                                        clipData = ClipData.newUri(contentResolver, "PDF", viewUri)
                                    }
                                }
                                // Use Android's normal resolver instead of a forced
                                // chooser: the system can offer Just once / Always
                                // or launch an already selected default PDF reader.
                                startActivity(intent)
                                result.success(true)
                            }
                            else -> result.notImplemented()
                        }
                    } catch (error: MissingStorageChildException) {
                        result.error("NOT_FOUND", error.message ?: "The requested child does not exist.", null)
                    } catch (error: Exception) {
                        result.error("STORAGE_ERROR", error.message ?: "Storage operation failed.", null)
                    }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
    }

    override fun onDestroy() {
        appLockCancellation?.cancel()
        finishAppLock(false)
        gridWatchSink = null
        stopGridWatches()
        storageObservationForeground = false
        unregisterStorageChangeObservers()
        gridDirectoryExecutor.shutdown()
        duplicateExecutor.shutdownNow()
        storageExecutor.shutdown()
        super.onDestroy()
    }

    private fun consumeSharedPdfs(incomingIntent: Intent? = intent): List<Map<String, String>> {
        // Restart must enumerate existing private staged PDFs even when
        // Android did not provide a new share intent to this Activity.
        val incoming = incomingIntent ?: Intent()
        val uris = linkedSetOf<Uri>()
        if (incoming.action == Intent.ACTION_SEND) {
            val single = if (android.os.Build.VERSION.SDK_INT >= 33) {
                incoming.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
            } else {
                @Suppress("DEPRECATION")
                incoming.getParcelableExtra(Intent.EXTRA_STREAM) as? Uri
            }
            if (single != null) uris.add(single)
        } else if (incoming.action == Intent.ACTION_SEND_MULTIPLE) {
            @Suppress("DEPRECATION")
            val many = incoming.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM)
            many?.let { uris.addAll(it) }
        }
        incoming.clipData?.let { clip ->
            for (index in 0 until clip.itemCount) clip.getItemAt(index).uri?.let { uris.add(it) }
        }
        val output = mutableListOf<Map<String, String>>()
        // Hand-off files must survive activity resume and process restart.
        // cacheDir may be cleared by Android; keep only these private staged
        // imports in the app's managed files directory until user completion.
        val shareDir = java.io.File(filesDir, "incoming_docs").apply { mkdirs() }
        // Never blindly delete a previously accepted but uncommitted import.
        // Incomplete .part copies are ignored, not presented as valid PDFs.
        val pendingSources = mutableSetOf<String>()
        val metadata = shareDir.listFiles()?.filter {
            it.isFile && it.name.endsWith(".json")
        } ?: emptyList()
        val restoredNames = mutableMapOf<String, String>()
        for (record in metadata) {
            try {
                val json = JSONObject(record.readText())
                val id = record.name.removeSuffix(".json")
                val pendingFile = shareDir.listFiles()?.firstOrNull {
                    it.isFile && it.name.startsWith("${id}_") && it.name.endsWith(".pdf")
                }
                if (pendingFile != null) {
                    restoredNames[pendingFile.name] = json.optString("name", "Shared document.pdf")
                    pendingSources.add(json.optString("sourceUri"))
                }
            } catch (_: Exception) { /* Old staged bytes remain discoverable. */ }
        }
        shareDir.listFiles()?.filter {
            it.isFile && it.name.endsWith(".pdf")
        }?.forEach {
            output.add(mapOf("path" to it.absolutePath, "name" to
                (restoredNames[it.name] ?: it.name.substringAfter('_', "Shared document.pdf"))))
        }
        uris.forEachIndexed { index, uri ->
            if (pendingSources.contains(uri.toString())) return@forEachIndexed
            try {
                val mime = contentResolver.getType(uri)
                var displayName: String? = null
                contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { cursor ->
                    if (cursor.moveToFirst()) {
                        val column = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                        if (column >= 0) displayName = cursor.getString(column)
                    }
                }
                val name = displayName ?: "Shared_Document_${index + 1}.pdf"
                if (mime != "application/pdf" && !name.lowercase().endsWith(".pdf")) return@forEachIndexed
                val safe = name.replace(Regex("[^A-Za-z0-9._ -]"), "_")
                    .let { if (it.lowercase().endsWith(".pdf")) it else "$it.pdf" }
                val fileId = java.util.UUID.randomUUID().toString()
                val target = java.io.File(shareDir, "${fileId}_$safe")
                val partial = java.io.File(shareDir, "${fileId}.part")
                try {
                    contentResolver.openInputStream(uri)?.use { input ->
                        partial.outputStream().buffered().use { outputStream ->
                            input.copyTo(outputStream, 64 * 1024)
                            outputStream.flush()
                        }
                    } ?: return@forEachIndexed
                    val validPdf = partial.inputStream().use { input ->
                        val header = ByteArray(5)
                        input.read(header) == 5 && String(header) == "%PDF-"
                    }
                    if (validPdf && partial.renameTo(target)) {
                        // The private sidecar is the durable import ledger.
                        // Commit/cancel removes it only after the Dart result.
                        val record = JSONObject()
                            .put("format", "DocsGridIncomingShare")
                            .put("version", 1)
                            .put("id", fileId)
                            .put("name", name)
                            .put("sourceUri", uri.toString())
                            .put("state", "staged")
                        val sidecar = java.io.File(shareDir, "$fileId.json")
                        sidecar.outputStream().use { outputStream ->
                            outputStream.write(record.toString().toByteArray(Charsets.UTF_8))
                            outputStream.flush()
                            outputStream.fd.sync()
                        }
                        output.add(mapOf("path" to target.absolutePath, "name" to name))
                    }
                } finally {
                    if (partial.exists()) partial.delete()
                }
            } catch (_: Exception) { }
        }
        return output
    }

    /**
     * A SAF URI is not a filesystem path. Only Android's own primary shared
     * storage DocumentsProvider has a reliable local equivalent here.
     * Do not manufacture paths for USB, SD, cloud or arbitrary providers.
     *
     * This does not create, move, delete, or change any selected storage root.
     */
    private fun localFileBackedRestoreDirectory(rawUri: String): String? {
        return try {
            val uri = Uri.parse(rawUri)
            if (uri.scheme != "content" ||
                uri.authority != "com.android.externalstorage.documents") return null
            val documentId = DocumentsContract.getDocumentId(uri)
            if (!documentId.startsWith("primary:", ignoreCase = true)) return null
            val relative = documentId.substringAfter(':').replace('\\', '/')
            if (relative.isBlank() || relative.startsWith("/") ||
                relative.split('/').any { it.isBlank() || it == "." || it == ".." }) return null
            val sharedRoot = Environment.getExternalStorageDirectory().canonicalFile
            val directory = java.io.File(sharedRoot, relative).canonicalFile
            if (!directory.path.startsWith(sharedRoot.path + java.io.File.separator) ||
                !directory.isDirectory || !directory.canRead() || !directory.canWrite()) return null
            Uri.fromFile(directory).toString()
        } catch (_: Exception) {
            null
        }
    }

    /** Only terminal outcomes may delete an app-owned staged PDF. */
    private fun finishSharedPdf(path: String, outcome: String): Boolean {
        if (outcome != "committed" && outcome != "cancelled") {
            throw IllegalArgumentException("Unsupported staged import outcome")
        }
        val root = java.io.File(filesDir, "incoming_docs").canonicalFile
        val candidate = java.io.File(path).canonicalFile
        if (candidate.parentFile != root || !candidate.name.endsWith(".pdf")) {
            throw SecurityException("Not a DocsGrid staged import")
        }
        val id = candidate.name.substringBefore('_')
        if (!Regex("^[0-9a-fA-F-]{36}$").matches(id)) {
            throw SecurityException("Invalid DocsGrid staged import identity")
        }
        if (candidate.exists() && !candidate.delete()) {
            throw IllegalStateException("Could not clear completed staged PDF")
        }
        val sidecar = java.io.File(root, "$id.json")
        if (sidecar.exists() && !sidecar.delete()) {
            throw IllegalStateException("Could not clear completed import ledger")
        }
        return true
    }

    private fun checkStorageAccess(): Map<String, String> {
        val saved = getSharedPreferences("docsgrid_storage", MODE_PRIVATE)
            .getString("tree_uri", null)
            ?: return mapOf("status" to "not_configured", "message" to "No external folder has been selected. App-private storage is available.")
        val uri = Uri.parse(saved)
        val grant = contentResolver.persistedUriPermissions.firstOrNull {
            it.uri == uri && it.isReadPermission && it.isWritePermission
        }
        if (grant == null) {
            return mapOf("status" to "revoked", "message" to "Android no longer has the saved folder permission. Select the folder again to restore access.")
        }
        return try {
            contentResolver.query(
                DocumentsContract.buildDocumentUriUsingTree(uri, DocumentsContract.getTreeDocumentId(uri)),
                arrayOf(DocumentsContract.Document.COLUMN_DOCUMENT_ID),
                null, null, null
            )?.use { cursor ->
                if (cursor.moveToFirst()) {
                    mapOf("status" to "available", "message" to "Saved folder permission is active.")
                } else {
                    mapOf("status" to "revoked", "message" to "The selected folder is no longer available. Select it again.")
                }
            } ?: mapOf("status" to "revoked", "message" to "The selected storage provider did not respond. Re-select the folder.")
        } catch (_: Exception) {
            mapOf("status" to "revoked", "message" to "Folder access failed. Select the folder again; existing PDF records will be preserved.")
        }
    }

    private fun sharedStorageVolumeRoots(): List<java.io.File> {
        val marker = "/Android/data/$packageName"
        val roots = getExternalFilesDirs(null).filterNotNull().mapNotNull { appDirectory ->
            try {
                val path = appDirectory.canonicalPath
                val markerIndex = path.indexOf(marker)
                if (markerIndex < 0) null
                else java.io.File(path.substring(0, markerIndex)).canonicalFile
            } catch (_: Exception) {
                null
            }
        }.toMutableList()
        // Include mounted shared volumes even when an OEM omits the app-specific
        // Android/data path from getExternalFilesDirs().
        try {
            roots.add(android.os.Environment.getExternalStorageDirectory().canonicalFile)
        } catch (_: Exception) {}
        // StorageVolume.getDirectory() was added in API 30. Older devices use the roots above.
        if (android.os.Build.VERSION.SDK_INT >= 30) {
            try {
                val manager = getSystemService(android.os.storage.StorageManager::class.java)
                manager.storageVolumes.mapNotNull { volume ->
                    try { volume.directory?.canonicalFile } catch (_: Exception) { null }
                }.forEach { roots.add(it) }
            } catch (_: Exception) {}
        }
        return roots.distinctBy { it.path }
    }

    private fun appPrivateStorageRoots(): List<java.io.File> {
        val roots = mutableListOf(filesDir, cacheDir, codeCacheDir, noBackupFilesDir)
        externalCacheDir?.let { roots.add(it) }
        getExternalFilesDirs(null).filterNotNull().forEach { roots.add(it) }
        return roots.mapNotNull { directory ->
            try { directory.canonicalFile } catch (_: Exception) { null }
        }
    }

    private fun fileForUri(uri: Uri, allowAppPrivate: Boolean = false): java.io.File {
        if (uri.scheme != "file") throw IllegalArgumentException("Expected a local file URI.")
        val file = java.io.File(uri.path ?: throw IllegalArgumentException("Invalid file URI."))
        val canonical = file.canonicalFile
        val separator = java.io.File.separator
        if (allowAppPrivate) {
            val isAppPrivate = appPrivateStorageRoots().any { root ->
                canonical.path == root.path || canonical.path.startsWith(root.path + separator)
            }
            if (isAppPrivate) return canonical
        }
        if (!hasSharedStorageAccess()) {
            throw SecurityException("Allow Full internal storage access in DocsGrid Settings.")
        }
        val allowed = sharedStorageVolumeRoots().any { root ->
            canonical.path == root.path || canonical.path.startsWith(root.path + separator)
        }
        if (!allowed) {
            throw SecurityException("DocsGrid file access is limited to Android shared-storage volumes.")
        }
        return canonical
    }

    private fun listFileDirectory(uri: Uri): List<Map<String, Any>> {
        val directory = fileForUri(uri)
        if (!directory.exists()) throw java.io.FileNotFoundException("Missing directory: ${directory.path}")
        if (!directory.isDirectory) throw IllegalStateException("The selected storage item is not a folder.")
        // Do not disguise inaccessible directories as empty.
        val children = directory.listFiles()
            ?: throw SecurityException("Android could not enumerate this directory: ${directory.name}")
        return children.sortedBy { it.name.lowercase() }.map { child ->
            mapOf(
                "name" to child.name,
                "uri" to Uri.fromFile(child).toString(),
                "isDirectory" to child.isDirectory,
                "size" to if (child.isFile) child.length() else 0L,
                "sizeKnown" to (!child.isFile || child.length() >= 0L),
                "lastModified" to child.lastModified()
            )
        }
    }

    private fun createFilePdf(parent: Uri, requestedName: String, bytes: ByteArray): Uri {
        validateLeafName(requestedName)
        val directory = fileForUri(parent)
        val base = requestedName.removeSuffix(".pdf")
        var candidate = "$base.pdf"
        var suffix = 1
        while (java.io.File(directory, candidate).exists()) {
            candidate = "$base ($suffix).pdf"
            suffix++
        }
        val target = java.io.File(directory, candidate)
        target.outputStream().buffered().use { it.write(bytes); it.flush() }
        if (!target.isFile || target.length() != bytes.size.toLong()) {
            target.delete()
            throw IllegalStateException("Could not verify the saved PDF.")
        }
        return Uri.fromFile(target)
    }

    // A scan notification does not guarantee that SIZE and DATE_MODIFIED
    // have been populated. Read only incomplete rows on the storage worker.
    private fun phoneStat(uri: Uri): android.system.StructStat? = runCatching {
        val stat = if (uri.scheme == "file") Os.stat(fileForUri(uri).path)
            else contentResolver.openFileDescriptor(uri, "r")?.use { Os.fstat(it.fileDescriptor) }
        stat?.takeIf { android.system.OsConstants.S_ISREG(it.st_mode) }
    }.getOrNull()

    private val phoneMoveLock = Any()

    // Never derive a writable path from arbitrary provider text. A media
    // row must resolve to the exact shared file opened by the resolver.
    private fun phoneLocalSource(uri: Uri): java.io.File? {
        if (uri.scheme == "file") return fileForUri(uri)
        if (uri.authority != MediaStore.AUTHORITY) return null
        return runCatching {
            @Suppress("DEPRECATION")
            val path = contentResolver.query(uri, arrayOf(MediaStore.MediaColumns.DATA),
                null, null, null)?.use { if (it.moveToFirst()) it.getString(0) else null }
                ?: return null
            val local = fileForUri(Uri.fromFile(java.io.File(path)))
            local.takeIf { it.isFile && it.name.endsWith(".pdf", true) &&
                pdfPhysicalIdentity(uri) == pdfPhysicalIdentity(Uri.fromFile(it)) }
        }.getOrNull()
    }

    private fun indexMovedPdf(target: java.io.File, previous: java.io.File?): Uri {
        val local = Uri.fromFile(target)
        val ready = java.util.concurrent.CountDownLatch(1)
        val scanned = java.util.concurrent.atomic.AtomicReference<Uri?>()
        try {
            val paths = listOfNotNull(previous?.path, target.path).distinct().toTypedArray()
            android.media.MediaScannerConnection.scanFile(applicationContext, paths, null) { path, uri ->
                if (path == target.path) {
                    scanned.set(uri)
                    ready.countDown()
                }
            }
            // Indexing must never turn an already committed move into a retry.
            ready.await(2, TimeUnit.SECONDS)
            val media = scanned.get()
            if (media != null && pdfPhysicalIdentity(media) == pdfPhysicalIdentity(local)) return media
        } catch (_: Exception) { /* The verified local address remains usable. */ }
        return local
    }

    private fun movePhoneLocal(source: Uri, parent: Uri, name: String): Map<String, Any> {
        validateLeafName(name)
        require(name.endsWith(".pdf", true) && parent.scheme == "file")
        val directory = fileForUri(parent)
        val original = phoneLocalSource(source)
        require(original?.parentFile != directory) { "PDF is already in this folder." }
        val before = phoneStat(source) ?: error("Cannot verify source. Original retained.")
        require(before.st_size > 0 && before.st_mtime > 0) { "Source size or time unavailable. Original retained." }
        val stamp = original?.lastModified()?.takeIf { it > 0L } ?: before.st_mtime * 1000L
        val expected = digest(source)
        fun checkSource() {
            val now = phoneStat(source) ?: error("PDF is no longer accessible.")
            check(now.st_dev == before.st_dev && now.st_ino == before.st_ino &&
                now.st_size == before.st_size && now.st_mtime == before.st_mtime &&
                now.st_ctime == before.st_ctime) { "Source changed during move." }
        }
        fun verify(file: java.io.File) {
            check(file.isFile && file.length() == before.st_size &&
                file.lastModified() / 1000 == stamp / 1000 &&
                digest(Uri.fromFile(file)).contentEquals(expected)) {
                "Cannot verify moved PDF. Check both folders before retrying."
            }
        }
        val target = synchronized(phoneMoveLock) {
            checkSource()
            var dest = java.io.File(directory, name)
            var i = 0
            while (dest.exists()) {
                dest = java.io.File(directory, name.dropLast(4) + " (" + (++i) + ")" + name.takeLast(4))
            }
            // Files.move without REPLACE_EXISTING rejects a colliding target.
            // Never try the copy path after a successful native rename.
            val renamed = if (original != null && android.os.Build.VERSION.SDK_INT >= 26 &&
                Os.stat(directory.path).st_dev == before.st_dev &&
                pdfPhysicalIdentity(Uri.fromFile(original)) == pdfPhysicalIdentity(source)) {
                try {
                    java.nio.file.Files.move(original.toPath(), dest.toPath())
                    true
                } catch (e: java.io.IOException) {
                    if (!original.isFile || dest.exists()) throw e
                    false
                }
            } else false
            if (renamed) {
                if (dest.lastModified() / 1000 != stamp / 1000) dest.setLastModified(stamp)
                verify(dest)
            } else {
                val temp = java.io.File.createTempFile(".docsgrid-", ".tmp", directory)
                try {
                    val input = openPdfSource(source) ?: error("Source inaccessible.")
                    input.use { stream ->
                        temp.outputStream().use { out ->
                            stream.copyTo(out, 64 * 1024)
                            out.fd.sync()
                        }
                    }
                    check(temp.setLastModified(stamp)) { "Cannot preserve PDF time. Original retained." }
                    verify(temp)
                    checkSource()
                    if (android.os.Build.VERSION.SDK_INT >= 26) {
                        java.nio.file.Files.move(temp.toPath(), dest.toPath())
                    } else {
                        check(!dest.exists() && temp.renameTo(dest)) { "Cannot publish PDF." }
                    }
                    verify(dest)
                    checkSource()
                    check(pdfPhysicalIdentity(source) != pdfPhysicalIdentity(Uri.fromFile(dest)) &&
                        digest(source).contentEquals(expected)) { "Source changed. Both copies retained." }
                    checkSource()
                    val deleted = if (source.scheme == "file") fileForUri(source).delete()
                        else if (source.authority == MediaStore.AUTHORITY)
                            contentResolver.delete(source, null, null) == 1
                        else DocumentsContract.deleteDocument(contentResolver, source)
                    check(deleted) { "Verified copy retained. Source removal not confirmed." }
                } finally { temp.delete() }
            }
            dest
        }
        val uri = indexMovedPdf(target, original)
        return mapOf("uri" to uri.toString(), "name" to target.name, "sizeBytes" to before.st_size,
            "lastModified" to stamp, "sizeKnown" to true, "isDirectory" to false)
    }

    // Modification time is a Move-only option, not a global import policy.
    private fun pdfModifiedMillisForMove(uri: Uri): Long? {
        if (uri.scheme == "file") {
            val local = fileForUri(uri, allowAppPrivate = true)
            return local.lastModified().takeIf { it > 0L }
        }
        val local = phoneLocalSource(uri)
        local?.lastModified()?.takeIf { it > 0L }?.let { return it }
        val media = uri.authority == MediaStore.AUTHORITY
        val column = if (media) MediaStore.MediaColumns.DATE_MODIFIED
            else DocumentsContract.Document.COLUMN_LAST_MODIFIED
        val reported = runCatching {
            contentResolver.query(uri, arrayOf(column), null, null, null)?.use { cursor ->
                if (cursor.moveToFirst() && !cursor.isNull(0)) {
                    val value = cursor.getLong(0)
                    if (media) value * 1000L else value
                } else null
            }
        }.getOrNull()
        return reported?.takeIf { it > 0L }
            ?: phoneStat(uri)?.st_mtime?.takeIf { it > 0L }?.times(1000L)
    }

    private fun pdfMoveMetadata(uri: Uri): Map<String, Any> {
        val row = mutableMapOf<String, Any>()
        if (uri.scheme == "file") {
            val file = fileForUri(uri)
            check(file.isFile) { "Moved PDF is unavailable." }
            row["name"] = file.name
            row["sizeBytes"] = file.length()
        } else {
            val nameColumn = android.provider.OpenableColumns.DISPLAY_NAME
            val sizeColumn = android.provider.OpenableColumns.SIZE
            contentResolver.query(uri, arrayOf(nameColumn, sizeColumn),
                null, null, null)?.use { cursor ->
                check(cursor.moveToFirst()) { "Moved PDF is unavailable." }
                val nameIndex = cursor.getColumnIndex(nameColumn)
                check(nameIndex >= 0 && !cursor.isNull(nameIndex)) { "PDF name is unavailable." }
                row["name"] = cursor.getString(nameIndex)
                val sizeIndex = cursor.getColumnIndex(sizeColumn)
                if (sizeIndex >= 0 && !cursor.isNull(sizeIndex) && cursor.getLong(sizeIndex) >= 0L)
                    row["sizeBytes"] = cursor.getLong(sizeIndex)
            } ?: error("Could not read moved PDF metadata.")
        }
        runCatching { pdfModifiedMillisForMove(uri) }.getOrNull()?.let { row["lastModified"] = it }
        return row
    }

    // SAF exposes no standard writable LAST_MODIFIED column. Preserve time
    // for a verified writable local equivalent, without manufacturing paths
    // for other providers or withdrawing support for those providers.
    private fun preserveSafMoveTime(uri: Uri, parent: Uri, stamp: Long) {
        val directoryUri = localFileBackedRestoreDirectory(resolveParentUri(parent).toString()) ?: return
        val target = runCatching {
            val directory = fileForUri(Uri.parse(directoryUri))
            val name = pdfMoveMetadata(uri)["name"] as? String ?: return
            validateLeafName(name)
            val file = fileForUri(Uri.fromFile(java.io.File(directory, name)))
            check(file.parentFile == directory && file.isFile &&
                pdfPhysicalIdentity(uri) == pdfPhysicalIdentity(Uri.fromFile(file)))
            file
        }.getOrNull() ?: return
        check(target.setLastModified(stamp)) { "Could not preserve original PDF modification time." }
    }

    private fun copyFilePdf(source: Uri, parent: Uri, requestedName: String, preserveLastModified: Boolean = false): Uri {
        validateLeafName(requestedName)
        // A local destination can receive a MediaStore/SAF source. Keep
        // fileForUri restrictions for local files, including picker staging.
        require(source.scheme == "file" || source.scheme == "content") {
            "Unsupported PDF source URI."
        }
        val destinationFolder = fileForUri(parent)
        val stamp = if (preserveLastModified) pdfModifiedMillisForMove(source) else null
        val base = requestedName.removeSuffix(".pdf")
        var candidate = "$base.pdf"
        var suffix = 1
        while (java.io.File(destinationFolder, candidate).exists()) {
            candidate = "$base ($suffix).pdf"
            suffix++
        }
        val destination = java.io.File(destinationFolder, candidate)
        val temporary = java.io.File(destinationFolder, ".docsgrid-${java.util.UUID.randomUUID()}.tmp")
        try {
            val stream = openPdfSource(source, allowAppPrivateFile = true)
                ?: throw IllegalStateException("Could not open the source PDF.")
            stream.buffered().use { input ->
                temporary.outputStream().buffered().use { output -> input.copyTo(output, 64 * 1024); output.flush() }
            }
            if (!digest(source, allowAppPrivateFile = true)
                    .contentEquals(digest(Uri.fromFile(temporary)))) {
                throw IllegalStateException("PDF copy verification or publish failed.")
            }
            if (stamp != null && !temporary.setLastModified(stamp)) {
                throw IllegalStateException("Could not preserve original PDF modification time.")
            }
            if (!temporary.renameTo(destination)) {
                throw IllegalStateException("PDF copy verification or publish failed.")
            }
            return Uri.fromFile(destination)
        } finally {
            if (temporary.exists()) temporary.delete()
        }
    }

    private fun writeFileText(parent: Uri, name: String, contents: String): Uri {
        validateLeafName(name)
        val target = java.io.File(fileForUri(parent), name)
        val temporary = java.io.File(target.parentFile, ".$name.tmp-${java.util.UUID.randomUUID()}")
        try {
            val bytes = contents.toByteArray(Charsets.UTF_8)
            temporary.writeBytes(bytes)
            if (!bytes.contentEquals(temporary.readBytes()) || !temporary.renameTo(target)) {
                throw IllegalStateException("Could not safely publish metadata file.")
            }
            return Uri.fromFile(target)
        } finally {
            if (temporary.exists()) temporary.delete()
        }
    }

    private fun findFileChild(parent: Uri, name: String): Uri {
        validateLeafName(name)
        val child = java.io.File(fileForUri(parent), name)
        if (!child.exists()) throw MissingStorageChildException("Could not find '$name'.")
        return Uri.fromFile(child)
    }

    private fun createFileDirectory(parent: Uri, name: String): Uri {
        validateLeafName(name)
        val directory = java.io.File(fileForUri(parent), name)
        if (!directory.exists() && !directory.mkdirs()) {
            throw IllegalStateException("Could not create folder in internal storage.")
        }
        if (!directory.isDirectory) throw IllegalStateException("A file with this folder name already exists.")
        return Uri.fromFile(directory)
    }

    private fun resolveParentUri(uri: Uri): Uri {
        return try {
            val documentId = DocumentsContract.getDocumentId(uri)
            DocumentsContract.buildDocumentUriUsingTree(uri, documentId)
        } catch (_: IllegalArgumentException) {
            try {
                val treeId = DocumentsContract.getTreeDocumentId(uri)
                DocumentsContract.buildDocumentUriUsingTree(uri, treeId)
            } catch (_: IllegalArgumentException) {
                uri
            }
        }
    }

    // Operational files are not part of the portable document/backup tree.
    // Use internal app directories, never Android/media or externalFilesDir.
    private fun privateOperationalLocations(): Map<String, String> {
        val support = java.io.File(filesDir, "docsgrid")
        val cache = java.io.File(support, "Cache")
        val locations = mapOf(
            "cacheUri" to cache,
            "pagePreviewsUri" to java.io.File(cache, "PagePreviews"),
            "searchIndexUri" to java.io.File(cache, "SearchIndex"),
            "folderIndexUri" to java.io.File(cache, "FolderIndex"),
            "thumbnailsUri" to java.io.File(cache, "Thumbnails"),
            "tempUri" to java.io.File(cacheDir, "docsgrid/Temp"),
            "logsUri" to java.io.File(filesDir, "DocsGrid/Logs"),
            "exportsUri" to java.io.File(support, "Exports")
        )
        locations.values.forEach { directory ->
            if (!directory.isDirectory && !directory.mkdirs() && !directory.isDirectory) {
                throw IllegalStateException("Could not initialize private DocsGrid storage.")
            }
        }
        // Invalidate old native preference paths, including on SAF upgrades.
        val prefs = getSharedPreferences("docsgrid_storage", MODE_PRIVATE).edit()
        val keys = mapOf("cacheUri" to "cache_uri", "pagePreviewsUri" to "page_previews_uri",
            "searchIndexUri" to "search_index_uri", "folderIndexUri" to "folder_index_uri",
            "thumbnailsUri" to "thumbnails_uri", "tempUri" to "temp_uri",
            "logsUri" to "logs_uri", "exportsUri" to "exports_uri")
        locations.forEach { (key, directory) ->
            prefs.putString(keys.getValue(key), Uri.fromFile(directory).toString())
        }
        prefs.apply()
        return locations.mapValues { (_, directory) -> Uri.fromFile(directory).toString() }
    }

    // Never remove existing PDFs, exports, logs or unfinished recovery data.
    // File.delete() is non-recursive: even a concurrent new file prevents
    // removal. Unknown contents and symlinked paths are left untouched.
    private fun pruneEmptyLegacyOperationalFolders(system: java.io.File) {
        try {
            if (system.canonicalFile != system.absoluteFile) return
            val legacy = listOf("Cache/PagePreviews", "Cache/SearchIndex",
                "Cache/FolderIndex", "Cache", "Thumbnails", "Temp", "Logs", "Exports")
            legacy.forEach { relative ->
                val directory = java.io.File(system, relative)
                if (directory.canonicalFile == directory.absoluteFile &&
                    directory.isDirectory && directory.list()?.isEmpty() == true) {
                    directory.delete()
                }
            }
        } catch (_: Exception) {
            // Cleanup is optional; never fail storage initialization.
        }
    }

    private fun ensureDirectory(parentUri: Uri, name: String): Uri {
        return try {
            findChildUri(parentUri, name)
        } catch (_: MissingStorageChildException) {
            createDirectory(parentUri, name)
        }
    }

    private fun validateLeafName(name: String) {
        require(name.isNotBlank() && name != "." && name != ".." &&
            '/' !in name && '\\' !in name && '\u0000' !in name) {
            "Invalid file or folder name."
        }
    }

    private fun createDirectory(parentUri: Uri, name: String): Uri {
        validateLeafName(name)
        try {
            findChildUri(parentUri, name)
            throw IllegalStateException("A folder with this name already exists in the selected storage location.")
        } catch (_: MissingStorageChildException) {
            // Only an explicit missing-child result permits creation.
        }
        return DocumentsContract.createDocument(
            contentResolver, resolveParentUri(parentUri),
            DocumentsContract.Document.MIME_TYPE_DIR, name
        ) ?: throw IllegalStateException("Could not create folder in the selected storage location.")
    }

    private fun findChildUri(parentUri: Uri, name: String): Uri {
        val parent = resolveParentUri(parentUri)
        val parentId = DocumentsContract.getDocumentId(parent)
        val children = DocumentsContract.buildChildDocumentsUriUsingTree(parentUri, parentId)
        val cursor = contentResolver.query(
            children,
            arrayOf(DocumentsContract.Document.COLUMN_DOCUMENT_ID, DocumentsContract.Document.COLUMN_DISPLAY_NAME),
            null, null, null
        ) ?: throw IllegalStateException("The storage provider could not list this folder.")
        cursor.use {
            val idIndex = it.getColumnIndex(DocumentsContract.Document.COLUMN_DOCUMENT_ID)
            val nameIndex = it.getColumnIndex(DocumentsContract.Document.COLUMN_DISPLAY_NAME)
            if (idIndex < 0 || nameIndex < 0) {
                throw IllegalStateException("The storage provider returned incomplete folder metadata.")
            }
            while (it.moveToNext()) {
                if (it.getString(nameIndex) == name) {
                    return DocumentsContract.buildDocumentUriUsingTree(parentUri, it.getString(idIndex))
                }
            }
        }
        throw MissingStorageChildException("Could not find '$name' inside the selected folder.")
    }

    private fun listDirectory(directoryUri: Uri): List<Map<String, Any>> {
        val parent = resolveParentUri(directoryUri)
        val parentId = DocumentsContract.getDocumentId(parent)
        val children = DocumentsContract.buildChildDocumentsUriUsingTree(directoryUri, parentId)
        val output = mutableListOf<Map<String, Any>>()
        contentResolver.query(
            children,
            arrayOf(
                DocumentsContract.Document.COLUMN_DOCUMENT_ID,
                DocumentsContract.Document.COLUMN_DISPLAY_NAME,
                DocumentsContract.Document.COLUMN_MIME_TYPE,
                DocumentsContract.Document.COLUMN_SIZE,
                DocumentsContract.Document.COLUMN_LAST_MODIFIED
            ),
            null, null, null
        )?.use { cursor ->
            val idIndex = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_DOCUMENT_ID)
            val nameIndex = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_DISPLAY_NAME)
            val mimeIndex = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_MIME_TYPE)
            val sizeIndex = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_SIZE)
            val modifiedIndex = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_LAST_MODIFIED)
            while (cursor.moveToNext()) {
                if (idIndex < 0 || nameIndex < 0 || mimeIndex < 0) continue
                val id = cursor.getString(idIndex)
                val mime = cursor.getString(mimeIndex)
                output.add(mapOf(
                    "name" to cursor.getString(nameIndex),
                    "uri" to DocumentsContract.buildDocumentUriUsingTree(directoryUri, id).toString(),
                    "isDirectory" to (mime == DocumentsContract.Document.MIME_TYPE_DIR),
                    "size" to if (sizeIndex >= 0 && !cursor.isNull(sizeIndex) && cursor.getLong(sizeIndex) >= 0L) cursor.getLong(sizeIndex) else 0L,
                    "sizeKnown" to (sizeIndex >= 0 && !cursor.isNull(sizeIndex) && cursor.getLong(sizeIndex) >= 0L),
                    "lastModified" to if (modifiedIndex >= 0 && !cursor.isNull(modifiedIndex)) cursor.getLong(modifiedIndex) else 0L
                ))
            }
        } ?: throw IllegalStateException("The storage provider could not list this folder.")
        return output
    }

    private fun writeTextFile(parentUri: Uri, name: String, contents: String): Uri {
        require(!name.contains("/") && !name.contains("\\") && name.isNotBlank()) {
            "Invalid metadata filename."
        }
        val parent = resolveParentUri(parentUri)
        val existing = try { findChildUri(parentUri, name) } catch (_: Exception) { null }
        val tempName = ".$name.tmp-${java.util.UUID.randomUUID()}"
        val temp = DocumentsContract.createDocument(
            contentResolver, parent, "application/json", tempName
        ) ?: throw IllegalStateException("Could not create temporary metadata file.")
        try {
            val bytes = contents.toByteArray(Charsets.UTF_8)
            contentResolver.openOutputStream(temp, "w")?.use { it.write(bytes); it.flush() }
                ?: throw IllegalStateException("Could not write metadata file.")
            val check = contentResolver.openInputStream(temp)?.use { it.readBytes() }
                ?: throw IllegalStateException("Could not verify metadata file.")
            if (!bytes.contentEquals(check)) throw IllegalStateException("Metadata verification failed.")
            var previousBackup: Uri? = null
            var published = false
            try {
                if (existing != null) {
                    previousBackup = DocumentsContract.renameDocument(
                        contentResolver, existing,
                        ".$name.previous-${java.util.UUID.randomUUID()}"
                    ) ?: throw IllegalStateException("Could not safely stage the previous metadata snapshot.")
                }
                val result = DocumentsContract.renameDocument(contentResolver, temp, name)
                    ?: throw IllegalStateException("Could not publish metadata file.")
                published = true
                if (previousBackup != null) {
                    // The new snapshot is already published and verified. A
                    // cleanup failure must not roll it back or risk old data.
                    try { DocumentsContract.deleteDocument(contentResolver, previousBackup) }
                    catch (_: Exception) {}
                }
                return result
            } catch (error: Exception) {
                if (!published && previousBackup != null) {
                    try {
                        DocumentsContract.renameDocument(contentResolver, previousBackup, name)
                    } catch (_: Exception) {
                        throw IllegalStateException(
                            "Snapshot publication failed and the previous snapshot remains under its recovery filename.",
                            error
                        )
                    }
                }
                throw error
            }
        } catch (error: Exception) {
            try { DocumentsContract.deleteDocument(contentResolver, temp) } catch (_: Exception) {}
            throw error
        }
    }

    private fun openPdfSource(uri: Uri, allowAppPrivateFile: Boolean = false): java.io.InputStream? {
        return if (uri.scheme == "file") {
            fileForUri(uri, allowAppPrivate = allowAppPrivateFile).inputStream()
        } else {
            contentResolver.openInputStream(uri)
        }
    }

    private fun isInsideAppPrivateStorage(file: java.io.File): Boolean {
        val canonical = file.canonicalFile
        val separator = java.io.File.separator
        return appPrivateStorageRoots().any { root ->
            canonical.path == root.path || canonical.path.startsWith(root.path + separator)
        }
    }

    private fun fileSha256(file: java.io.File): ByteArray {
        val md = MessageDigest.getInstance("SHA-256")
        file.inputStream().buffered().use { input ->
            val buffer = ByteArray(64 * 1024)
            while (true) {
                val count = input.read(buffer)
                if (count < 0) break
                md.update(buffer, 0, count)
            }
        }
        return md.digest()
    }

    /// Copies an app-private staged archive to selected SAF storage and verifies it
    /// before publishing the final name.
    private fun copyPrivateFileToStorage(
        sourcePath: String,
        parentUri: Uri,
        name: String,
        mimeType: String,
        originalLastModifiedMillis: Long? = null
    ): Uri {
        validateLeafName(name)
        val source = java.io.File(sourcePath).canonicalFile
        if (!source.isFile || !isInsideAppPrivateStorage(source)) {
            throw SecurityException("DocsGrid can only publish an app-staged file to selected storage.")
        }
        if (parentUri.scheme == "file") {
            val directory = fileForUri(parentUri)
            if (!directory.isDirectory) throw IllegalStateException("The selected destination is not a folder.")
            val destination = java.io.File(directory, name)
            if (destination.exists()) throw IllegalStateException("A file with this name already exists.")
            val temporary = java.io.File(directory, ".$name.tmp-${java.util.UUID.randomUUID()}")
            try {
                source.inputStream().buffered().use { input ->
                    temporary.outputStream().buffered().use { output ->
                        input.copyTo(output, 64 * 1024)
                        output.flush()
                    }
                }
                if (!fileSha256(source).contentEquals(fileSha256(temporary))) {
                    throw IllegalStateException("Backup copy failed SHA-256 verification.")
                }
                // Preserve the original modification time on the new file
                // before atomic publication and MediaStore indexing. A failed
                // timestamp update leaves the verified Recycle Bin copy intact.
                if (originalLastModifiedMillis != null &&
                    !temporary.setLastModified(originalLastModifiedMillis)) {
                    throw IllegalStateException("Could not preserve original PDF modification time.")
                }
                if (destination.exists() || !temporary.renameTo(destination)) {
                    throw IllegalStateException("Could not safely publish the copied file.")
                }
                // A restored PDF published via the file:// volume root is
                // not automatically guaranteed to appear in MediaStore.
                // Prompt Android to index it so Phone Storage can find it
                // again on its next complete MediaStore scan.
                if (mimeType == "application/pdf") {
                    android.media.MediaScannerConnection.scanFile(
                        this, arrayOf(destination.absolutePath),
                        arrayOf("application/pdf"), null
                    )
                }
                return Uri.fromFile(destination)
            } finally {
                if (temporary.exists()) temporary.delete()
            }
        }

        val parent = resolveParentUri(parentUri)
        val temporaryName = ".$name.tmp-${java.util.UUID.randomUUID()}"
        val temporary = DocumentsContract.createDocument(
            contentResolver, parent, mimeType, temporaryName
        ) ?: throw IllegalStateException("Could not create a temporary file in the selected folder.")
        var published = false
        try {
            source.inputStream().buffered().use { input ->
                contentResolver.openOutputStream(temporary, "w")?.buffered()?.use { output ->
                    input.copyTo(output, 64 * 1024)
                    output.flush()
                } ?: throw IllegalStateException("Could not write the selected-storage file.")
            }
            if (!fileSha256(source).contentEquals(digest(temporary))) {
                throw IllegalStateException("Selected-storage copy failed SHA-256 verification.")
            }
            val finalUri = DocumentsContract.renameDocument(
                contentResolver, temporary, name
            ) ?: throw IllegalStateException("Could not publish the verified file in the selected folder.")
            published = true
            return finalUri
        } finally {
            if (!published) {
                try { DocumentsContract.deleteDocument(contentResolver, temporary) }
                catch (_: Exception) {}
            }
        }
    }

    /// Stages a selected SAF file into app-private storage for ZIP validation.
    private fun copyStorageFileToPrivatePath(sourceUri: Uri, destinationPath: String): Boolean {
        val destination = java.io.File(destinationPath).canonicalFile
        val parent = destination.parentFile
            ?: throw IllegalArgumentException("Destination path is invalid.")
        if (!isInsideAppPrivateStorage(parent)) {
            throw SecurityException("DocsGrid can only stage selected files inside its private storage.")
        }
        if (!parent.exists() && !parent.mkdirs()) {
            throw IllegalStateException("Could not create the temporary staging folder.")
        }
        if (destination.exists()) {
            throw IllegalStateException("The temporary staging file already exists.")
        }
        val temporary = java.io.File(parent, ".docsgrid-stage-${java.util.UUID.randomUUID()}.tmp")
        try {
            val sourceDigest = digest(sourceUri)
            contentResolver.openInputStream(sourceUri)?.buffered()?.use { input ->
                temporary.outputStream().buffered().use { output ->
                    input.copyTo(output, 64 * 1024)
                    output.flush()
                }
            } ?: throw IllegalStateException("Could not read the selected storage file.")
            if (!sourceDigest.contentEquals(fileSha256(temporary))) {
                throw IllegalStateException("The staged file failed SHA-256 verification.")
            }
            if (destination.exists() || !temporary.renameTo(destination)) {
                throw IllegalStateException("Could not safely publish the staged file.")
            }
            return true
        } finally {
            if (temporary.exists()) temporary.delete()
        }
    }

    private fun digest(uri: Uri, allowAppPrivateFile: Boolean = false): ByteArray {
        val md = MessageDigest.getInstance("SHA-256")
        val inputStream = openPdfSource(uri, allowAppPrivateFile)
            ?: throw IllegalStateException("Could not read PDF for verification.")
        inputStream.use { input ->
            val buffer = ByteArray(64 * 1024)
            while (true) {
                val count = input.read(buffer)
                if (count < 0) break
                md.update(buffer, 0, count)
            }
        }
        return md.digest()
    }

    // Compare actual OS file identity (device + inode), not identical content
    // hashes or different URI spellings. If a provider cannot expose a genuine
    // file descriptor, fail closed instead of risking a managed Grid PDF.
    private fun pdfPhysicalIdentity(uri: Uri): Pair<Long, Long> {
        val stat = if (uri.scheme == "file" || uri.scheme.isNullOrEmpty()) {
            val local = if (uri.scheme == "file") fileForUri(uri)
                else java.io.File(uri.path ?: throw IllegalStateException("Missing PDF path."))
            Os.stat(local.canonicalPath)
        } else {
            contentResolver.openFileDescriptor(uri, "r")?.use { descriptor ->
                Os.fstat(descriptor.fileDescriptor)
            } ?: throw IllegalStateException("Provider cannot expose PDF identity.")
        }
        if (stat.st_ino <= 0L || stat.st_dev <= 0L) {
            throw IllegalStateException("PDF physical identity was not available.")
        }
        return Pair(stat.st_dev, stat.st_ino)
    }

    // Presentation cache hint only; never hash, copy, or modify the source.
    private fun thumbnailSourceRevision(uri: Uri): String? {
        return try {
            var modifiedMillis = 0L
            val stat = if (uri.scheme == "file") {
                val file = fileForUri(uri, allowAppPrivate = true)
                if (!file.isFile || !Os.access(file.path, android.system.OsConstants.R_OK)) return null
                modifiedMillis = file.lastModified()
                Os.stat(file.path)
            } else if (uri.scheme == "content") {
                contentResolver.openFileDescriptor(uri, "r")?.use { Os.fstat(it.fileDescriptor) }
                    ?: return null
            } else return null
            if (!android.system.OsConstants.S_ISREG(stat.st_mode) ||
                stat.st_dev <= 0L || stat.st_ino <= 0L || stat.st_size <= 0L ||
                stat.st_mtime <= 0L || stat.st_ctime <= 0L) return null
            val newest = maxOf(modifiedMillis, stat.st_mtime * 1000L, stat.st_ctime * 1000L)
            // Avoid trusting stamps from a file that may still be changing.
            if (System.currentTimeMillis() - newest < 2000L) return null
            "v1:${stat.st_dev}:${stat.st_ino}:${stat.st_size}:${stat.st_mtime}:${stat.st_ctime}:$modifiedMillis"
        } catch (_: Exception) {
            null
        }
    }

    private fun duplicateStamp(uri: Uri): Map<String, Any> {
        val stat = if (uri.scheme == "file" || uri.scheme.isNullOrEmpty()) {
            val local = if (uri.scheme == "file") fileForUri(uri)
                else java.io.File(uri.path ?: throw IllegalStateException("Missing PDF path."))
            Os.stat(local.canonicalPath)
        } else {
            contentResolver.openFileDescriptor(uri, "r")?.use { Os.fstat(it.fileDescriptor) }
                ?: throw IllegalStateException("Provider cannot expose PDF identity.")
        }
        if (stat.st_ino <= 0L || stat.st_dev <= 0L || stat.st_size <= 0L ||
            !android.system.OsConstants.S_ISREG(stat.st_mode)) {
            throw IllegalStateException("Verified PDF identity or size unavailable.")
        }
        return mapOf(
            "identity" to "${stat.st_dev}:${stat.st_ino}",
            "size" to stat.st_size,
            "revision" to "${stat.st_size}:${stat.st_mtime}:${stat.st_ctime}"
        )
    }

    private fun duplicateProbe(uri: Uri, hash: Boolean): Map<String, Any> {
        val before = duplicateStamp(uri)
        if (!hash) return before
        val checksum = digest(uri, allowAppPrivateFile = true).joinToString("") { "%02x".format(it) }
        val after = duplicateStamp(uri)
        if (before != after) throw IllegalStateException("PDF changed during verification.")
        return after + ("digest" to checksum)
    }

    private fun samePhysicalPdf(a: Uri, b: Uri): Boolean =
        pdfPhysicalIdentity(a) == pdfPhysicalIdentity(b)

    // Copy and verify without deleting the source. Dart updates SQLite first,
    // then explicitly deletes the source after the metadata transaction commits.
    private fun copyPdf(source: Uri, parentUri: Uri, name: String, preserveLastModified: Boolean = false): Uri {
        validateLeafName(name)
        val stamp = if (preserveLastModified) pdfModifiedMillisForMove(source) else null
        val parent = resolveParentUri(parentUri)
        val parentId = DocumentsContract.getDocumentId(parent)
        val children = DocumentsContract.buildChildDocumentsUriUsingTree(parentUri, parentId)
        val existing = mutableSetOf<String>()
        contentResolver.query(
            children,
            arrayOf(DocumentsContract.Document.COLUMN_DISPLAY_NAME),
            null, null, null
        )?.use { cursor ->
            val index = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_DISPLAY_NAME)
            while (cursor.moveToNext()) if (index >= 0) existing.add(cursor.getString(index))
        }
        val base = name.removeSuffix(".pdf")
        var candidate = "$base.pdf"
        var suffix = 1
        while (existing.contains(candidate)) {
            candidate = "$base ($suffix).pdf"
            suffix++
        }
        val destination = DocumentsContract.createDocument(
            contentResolver, parent, "application/pdf", candidate
        ) ?: throw IllegalStateException("Could not create the destination PDF.")
        try {
            openPdfSource(source, allowAppPrivateFile = true)?.use { input ->
                contentResolver.openOutputStream(destination, "w")?.use { output ->
                    input.copyTo(output)
                    output.flush()
                } ?: throw IllegalStateException("Could not write the destination PDF.")
            } ?: throw IllegalStateException("Could not read the source PDF.")
            if (!digest(source, allowAppPrivateFile = true).contentEquals(digest(destination))) {
                throw IllegalStateException("PDF verification failed; both source and destination were retained.")
            }
            if (stamp != null) preserveSafMoveTime(destination, parentUri, stamp)
            return destination
        } catch (error: Exception) {
            try { DocumentsContract.deleteDocument(contentResolver, destination) } catch (_: Exception) {}
            throw error
        }
    }

    private fun createPdf(treeUri: Uri, requestedName: String, bytes: ByteArray): Uri {
        validateLeafName(requestedName)
        val parent = resolveParentUri(treeUri)
        val parentId = DocumentsContract.getDocumentId(parent)
        val children = DocumentsContract.buildChildDocumentsUriUsingTree(treeUri, parentId)
        val existing = mutableSetOf<String>()
        contentResolver.query(children, arrayOf(DocumentsContract.Document.COLUMN_DISPLAY_NAME), null, null, null)
            ?.use { cursor ->
                val index = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_DISPLAY_NAME)
                while (cursor.moveToNext()) if (index >= 0) existing.add(cursor.getString(index))
            }
        val base = requestedName.removeSuffix(".pdf")
        var candidate = "$base.pdf"
        var suffix = 1
        while (existing.contains(candidate)) {
            candidate = "$base ($suffix).pdf"
            suffix++
        }
        val created = DocumentsContract.createDocument(contentResolver, parent, "application/pdf", candidate)
            ?: throw IllegalStateException("Could not create the PDF in the selected folder.")
        try {
            contentResolver.openOutputStream(created, "w")!!.use { it.write(bytes) }
            val expected = MessageDigest.getInstance("SHA-256").digest(bytes)
            if (!expected.contentEquals(digest(created))) {
                throw IllegalStateException("Saved PDF verification failed.")
            }
        } catch (error: Exception) {
            DocumentsContract.deleteDocument(contentResolver, created)
            throw error
        }
        return created
    }

    @Deprecated("Deprecated in Android API; retained for broad device compatibility")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == requestAppLockCredential) {
            finishAppLock(resultCode == Activity.RESULT_OK)
            return
        }
        if (requestCode == requestMediaStoreRename) {
            val pending = pendingMediaRename
            pendingMediaRename = null
            if (pending == null) return
            if (resultCode != Activity.RESULT_OK) {
                pending.result.error("RENAME_CANCELLED", "The user did not grant permission to rename this PDF.", null)
                return
            }
            enqueueStorageCall(pending.result) {
                val callback = onMainThreadResult(pending.result)
                try {
                    val values = ContentValues().apply {
                        put(MediaStore.MediaColumns.DISPLAY_NAME, pending.name)
                    }
                    if (contentResolver.update(pending.uri, values, null, null) != 1) {
                        throw IllegalStateException("MediaStore did not rename the PDF after user consent.")
                    }
                    callback.success(pending.uri.toString())
                } catch (error: Exception) {
                    callback.error("RENAME_FAILED", error.message ?: "MediaStore rename failed.", null)
                }
            }
            return
        }
        if (requestCode != requestChooseFolder) return
        val callback = pendingFolderResult
        pendingFolderResult = null
        val recoveryOnly = pendingRecoverySelection
        val pdfFolderOnly = pendingPdfRecoverySelection
        val backupChainOnly = pendingBackupChainSelection
        val backupExportOnly = pendingBackupExportSelection
        pendingRecoverySelection = false
        pendingPdfRecoverySelection = false
        pendingBackupChainSelection = false
        pendingBackupExportSelection = false
        if (resultCode != Activity.RESULT_OK || data?.data == null) {
            callback?.success(null)
            return
        }
        val uri = data.data!!
        val requiredFlags = if (pdfFolderOnly || backupChainOnly || recoveryOnly) {
            Intent.FLAG_GRANT_READ_URI_PERMISSION
        } else {
            Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION
        }
        val flags = data.flags and requiredFlags
        if (flags != requiredFlags) {
            callback?.error("PERMISSION", "The selected folder did not grant the required storage access.", null)
            return
        }
        try {
            contentResolver.takePersistableUriPermission(uri, flags)
        } catch (_: SecurityException) {
            callback?.error("PERMISSION", "Could not retain folder access.", null)
            return
        }
        try {
            val selectedRoot = DocumentsContract.buildDocumentUriUsingTree(
                uri, DocumentsContract.getTreeDocumentId(uri)
            )
            if (backupExportOnly) {
                // Only this user-granted SAF tree is an export destination.
                // Do not change DocsGrid's managed storage preferences.
                callback?.success(mapOf(
                    "uri" to selectedRoot.toString(),
                    "name" to "Selected export folder",
                ))
                return
            }
            if (backupChainOnly) {
                // A user-selected A-series source must not change the active
                // DocsGrid storage root or create folders at the source.
                val children = listDirectory(selectedRoot)
                val bases = children.filter {
                    it["isDirectory"] != true &&
                        Regex("^A[0-9]{3,}\\.zip$").matches(it["name"] as? String ?: "")
                }
                if (bases.size != 1) {
                    throw IllegalStateException("Select a folder containing one A-series Full ZIP.")
                }
                callback?.success(mapOf(
                    "uri" to selectedRoot.toString(),
                    "name" to "Backup series",
                ))
                return
            }
            if (pdfFolderOnly) {
                // Read-only recovery does not alter DocsGrid storage preferences
                // or create folders inside the user's source location.
                val children = listDirectory(selectedRoot)
                callback?.success(mapOf(
                    "uri" to selectedRoot.toString(),
                    "name" to "Selected PDF folder",
                    "entries" to children.size,
                ))
                return
            }
            if (recoveryOnly) {
                val selectedName = contentResolver.query(
                    selectedRoot,
                    arrayOf(DocumentsContract.Document.COLUMN_DISPLAY_NAME),
                    null, null, null
                )?.use { cursor ->
                    if (cursor.moveToFirst()) {
                        val index = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_DISPLAY_NAME)
                        if (index >= 0) cursor.getString(index) else null
                    } else null
                } ?: throw IllegalStateException("Could not read the selected folder name.")
                // Recovery is read-only: accept this app's package-named root,
                // plus both previous managed names, without moving or creating data.
                val docsGrid = if (
                    selectedName.equals(packageName, ignoreCase = true) ||
                    selectedName.equals("com.docsgrid", ignoreCase = true) ||
                    selectedName.equals("DocsGrid", ignoreCase = true)
                ) {
                    selectedRoot
                } else {
                    try {
                        findChildUri(uri, packageName)
                    } catch (_: MissingStorageChildException) {
                        try {
                            findChildUri(uri, "com.docsgrid")
                        } catch (_: MissingStorageChildException) {
                            findChildUri(uri, "DocsGrid")
                        }
                    }
                }

                // Recovery selection is read/validate-only: never create folders
                // that could make an empty tree look like a recoverable backup.
                val canonicalMyFiles = try {
                    findChildUri(docsGrid, "My Files")
                } catch (_: MissingStorageChildException) {
                    null
                }
                val canonicalSystem = try {
                    findChildUri(docsGrid, "System")
                } catch (_: MissingStorageChildException) {
                    null
                }
                if ((canonicalMyFiles == null) != (canonicalSystem == null)) {
                    throw IllegalStateException("The selected DocsGrid folder has an incomplete My Files/System layout.")
                }
                val isCanonicalLayout = canonicalMyFiles != null && canonicalSystem != null
                val documents = if (isCanonicalLayout) {
                    findChildUri(canonicalMyFiles!!, "Unfiled")
                } else {
                    findChildUri(docsGrid, "Documents")
                }
                val folders = if (isCanonicalLayout) {
                    findChildUri(canonicalMyFiles!!, "Folders")
                } else {
                    findChildUri(docsGrid, "Folders")
                }
                val database = if (isCanonicalLayout) {
                    findChildUri(canonicalSystem!!, "Database")
                } else {
                    findChildUri(docsGrid, "Database")
                }
                val recovery = if (isCanonicalLayout) {
                    findChildUri(canonicalSystem!!, "Recovery")
                } else {
                    findChildUri(docsGrid, "Recovery")
                }
                val snapshots = listDirectory(database).filter {
                    it["isDirectory"] == true &&
                        (it["name"] as? String)?.startsWith("snapshot_") == true
                }
                val systemRoot = if (isCanonicalLayout) canonicalSystem!! else docsGrid
                val backups = try {
                    findChildUri(systemRoot, "Backups")
                } catch (_: MissingStorageChildException) { null }
                val fullBackups = backups?.let {
                    try { findChildUri(it, "Full") }
                    catch (_: MissingStorageChildException) { null }
                }
                val databaseBackups = backups?.let {
                    try { findChildUri(it, "Database") }
                    catch (_: MissingStorageChildException) { null }
                }
                // A portable tree can be valuable even with NO snapshots:
                // e.g. a previous A-series ZIP, or surviving new PDFs.
                // Inspect ONLY managed PDF and backup roots, never the phone.
                fun hasPdfInManagedTree(rootUri: Uri): Boolean {
                    val pending = java.util.ArrayDeque<Pair<Uri, Int>>()
                    pending.add(Pair(rootUri, 0))
                    val visited = hashSetOf<String>()
                    var entries = 0
                    while (!pending.isEmpty() && entries < 4000) {
                        val item = pending.removeLast()
                        if (!visited.add(item.first.toString())) continue
                        val children = try { listDirectory(item.first) }
                            catch (_: Exception) { continue }
                        for (child in children) {
                            if (++entries > 4000) return false
                            val name = child["name"] as? String ?: continue
                            if (child["isDirectory"] != true &&
                                name.endsWith(".pdf", ignoreCase = true)) return true
                            if (child["isDirectory"] == true && item.second < 12 &&
                                !name.startsWith(".")) {
                                val childUri = child["uri"] as? String ?: continue
                                pending.add(Pair(Uri.parse(childUri), item.second + 1))
                            }
                        }
                    }
                    return false
                }
                val containsBackups = backups?.let { backupRoot ->
                    val direct = listDirectory(backupRoot)
                    direct.any { (it["name"] as? String)?.endsWith(".zip", true) == true } ||
                        listOfNotNull(fullBackups, databaseBackups).any { child ->
                            listDirectory(child).any { member ->
                                val name = member["name"] as? String ?: ""
                                name.endsWith(".zip", true) ||
                                    (member["isDirectory"] == true &&
                                     Regex("^A[0-9]{3,}$").matches(name))
                            }
                        }
                } ?: false
                if (snapshots.isEmpty() && !containsBackups &&
                    !hasPdfInManagedTree(documents) && !hasPdfInManagedTree(folders)) {
                    throw IllegalStateException(
                        "No previous DocsGrid metadata, ZIP or PDFs found in this folder."
                    )
                }
                // A recovery source is READ-ONLY input, never the destination.
                // Do not mutate docsgrid_uri or any active backup preferences.
                val selectedSource = mutableMapOf(
                    "uri" to docsGrid.toString(),
                    "name" to "DocsGrid",
                    "rootUri" to docsGrid.toString(),
                    "databaseUri" to database.toString(),
                    "documentsUri" to documents.toString(),
                    "libraryUri" to folders.toString(),
                    "recoveryUri" to recovery.toString(),
                )
                if (backups != null) selectedSource["backupsUri"] = backups.toString()
                if (fullBackups != null) selectedSource["fullBackupsUri"] = fullBackups.toString()
                if (databaseBackups != null) selectedSource["databaseBackupsUri"] = databaseBackups.toString()
                callback?.success(selectedSource)
                return
            }
            // Reuse the selected DocsGrid directory when the user selected it
            // directly. Previously this always created DocsGrid/DocsGrid, which
            // made Recovery point at a new empty tree instead of the existing data.
            // Reuse selectedRoot declared above; both recovery and normal
            // library setup refer to the same selected SAF tree.
            val selectedName = contentResolver.query(
                selectedRoot,
                arrayOf(DocumentsContract.Document.COLUMN_DISPLAY_NAME),
                null, null, null
            )?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val index = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_DISPLAY_NAME)
                    if (index >= 0) cursor.getString(index) else null
                } else null
            }
            val docsGrid = if (selectedName.equals("DocsGrid", ignoreCase = true)) {
                selectedRoot
            } else {
                ensureDirectory(uri, "DocsGrid")
            }
            // Canonical portable layout; legacy folders remain untouched for migration.
            val documents = ensureDirectory(docsGrid, "Documents")
            val folders = ensureDirectory(docsGrid, "Folders")
            val database = ensureDirectory(docsGrid, "Database")
            val recovery = ensureDirectory(docsGrid, "Recovery")
            getSharedPreferences("docsgrid_storage", MODE_PRIVATE).edit()
                .putString("tree_uri", uri.toString())
                .putString("docsgrid_uri", docsGrid.toString())
                .putString("documents_uri", documents.toString())
                .putString("folders_uri", folders.toString())
                .putString("my_files_uri", folders.toString())
                .putString("database_uri", database.toString())
                .putString("recovery_uri", recovery.toString())
                .apply()
            callback?.success(mapOf("uri" to folders.toString(), "name" to "DocsGrid/Folders", "rootUri" to docsGrid.toString()))
        } catch (error: Exception) {
            callback?.error("LAYOUT_ERROR", "Could not prepare DocsGrid folders. Existing data was not changed: " + error.message, null)
        }
    }
}
