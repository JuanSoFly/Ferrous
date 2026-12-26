package com.juansofly.ferrous.notifications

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
import androidx.core.app.ActivityCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import com.juansofly.ferrous.FerrousApplication
import com.juansofly.ferrous.FerrousEngineHost
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

/**
 * Bidirectional platform channel (`com.juansofly.ferrous/annotation_reminders`)
 * bridging Dart's `AnnotationReminderController` with native Android snapshot
 * persistence, `AlarmManager` scheduling, notification permissions, test
 * notifications, and notification-tap deep-linking.
 */
class AnnotationReminderChannel(
    private val app: FerrousApplication,
    messenger: BinaryMessenger,
) : MethodChannel.MethodCallHandler {

    companion object {
        private const val TAG = "AnnotationReminderCh"
        const val CHANNEL_NAME = "com.juansofly.ferrous/annotation_reminders"
        const val REQUEST_CODE_ANNOTATION_NOTIFICATIONS = 2202
    }

    private val appContext: Context = app.applicationContext
    private val engineHost: FerrousEngineHost = app.engineHost
    private val store = AnnotationReminderStore(appContext)
    private val mainHandler = Handler(Looper.getMainLooper())
    private val channel = MethodChannel(messenger, CHANNEL_NAME)
    private val ioScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val ioMutex = Mutex()

    private var pendingLaunchAnnotationId: String? = null
    private var pendingLaunchBookId: String? = null
    private var dartReadyForPush: Boolean = false
    private var pendingPermissionResult: MethodChannel.Result? = null
    private var lastTestAnnotationId: String? = null

    init {
        channel.setMethodCallHandler(this)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "getNotificationStatus" -> {
                result.success(buildNotificationStatus())
            }

            "requestNotificationPermission" -> {
                handleRequestNotificationPermission(result)
            }

            "openNotificationSettings" -> {
                result.success(openNotificationSettings())
            }

            "syncState" -> {
                handleSyncState(call, result)
            }

            "recordAnnotationsViewedToday" -> {
                handleRecordAnnotationsViewedToday(call, result)
            }

            "sendTestNotification" -> {
                handleSendTestNotification(result)
            }

            "consumePendingAnnotationLaunch" -> {
                dartReadyForPush = true
                val annotationId = pendingLaunchAnnotationId
                val bookId = pendingLaunchBookId
                pendingLaunchAnnotationId = null
                pendingLaunchBookId = null
                if (annotationId != null) {
                    result.success(
                        mapOf(
                            "annotationId" to annotationId,
                            "bookId" to bookId,
                        ),
                    )
                } else {
                    result.success(null)
                }
            }

            else -> result.notImplemented()
        }
    }

    /**
     * Resolves an in-flight Android 13+ `POST_NOTIFICATIONS` permission request
     * forwarded from [com.juansofly.ferrous.SharedEngineHostActivity.onRequestPermissionsResult].
     */
    fun handleRequestPermissionsResult(
        requestCode: Int,
        @Suppress("UNUSED_PARAMETER") permissions: Array<out String>,
        grantResults: IntArray,
    ): Boolean {
        if (requestCode != REQUEST_CODE_ANNOTATION_NOTIFICATIONS) {
            return false
        }
        val granted = grantResults.isNotEmpty() &&
            grantResults[0] == PackageManager.PERMISSION_GRANTED
        val pending = pendingPermissionResult
        pendingPermissionResult = null
        pending?.success(granted)
        return true
    }

    /**
     * Delivers a notification-tap deep-link target immediately when Dart is
     * ready, or queues it for cold-start consumption via
     * `consumePendingAnnotationLaunch`.
     */
    fun dispatchOrQueueOpenAnnotation(annotationId: String, bookId: String?) {
        val dispatch = Runnable {
            if (!dartReadyForPush) {
                pendingLaunchAnnotationId = annotationId
                pendingLaunchBookId = bookId
                return@Runnable
            }

            val payload = mapOf(
                "annotationId" to annotationId,
                "bookId" to bookId,
            )
            try {
                channel.invokeMethod(
                    "onOpenAnnotation",
                    payload,
                    object : MethodChannel.Result {
                        override fun success(result: Any?) {}

                        override fun error(
                            errorCode: String,
                            errorMessage: String?,
                            errorDetails: Any?,
                        ) {
                            Log.w(TAG, "Dart handler error for onOpenAnnotation: $errorCode $errorMessage")
                            pendingLaunchAnnotationId = annotationId
                            pendingLaunchBookId = bookId
                        }

                        override fun notImplemented() {
                            pendingLaunchAnnotationId = annotationId
                            pendingLaunchBookId = bookId
                        }
                    },
                )
            } catch (e: Exception) {
                Log.w(TAG, "Failed to invoke onOpenAnnotation on Dart channel: ${e.message}")
                pendingLaunchAnnotationId = annotationId
                pendingLaunchBookId = bookId
            }
        }

        if (Looper.myLooper() == Looper.getMainLooper()) {
            dispatch.run()
        } else {
            mainHandler.post(dispatch)
        }
    }

    // --- Dart -> Kotlin handlers ---

    private fun buildNotificationStatus(): Map<String, Any> {
        AnnotationReminderNotifier.ensureChannel(appContext)
        val sdkInt = Build.VERSION.SDK_INT
        val permissionGranted = AnnotationReminderNotifier.hasPostNotificationsPermission(appContext)
        val notificationsEnabled = NotificationManagerCompat.from(appContext).areNotificationsEnabled()
        val channelEnabled = AnnotationReminderNotifier.isChannelEnabled(appContext)

        val canRequestPermission = if (sdkInt < Build.VERSION_CODES.TIRAMISU || permissionGranted) {
            false
        } else {
            val activity = engineHost.currentActivity
            if (activity == null || activity.isFinishing || activity.isDestroyed) {
                false
            } else if (!store.hasRequestedPermissionOnce()) {
                true
            } else {
                ActivityCompat.shouldShowRequestPermissionRationale(
                    activity,
                    Manifest.permission.POST_NOTIFICATIONS,
                )
            }
        }

        return mapOf(
            "permissionGranted" to permissionGranted,
            "notificationsEnabled" to notificationsEnabled,
            "channelEnabled" to channelEnabled,
            "sdkInt" to sdkInt,
            "canRequestPermission" to canRequestPermission,
        )
    }

    private fun handleRequestNotificationPermission(result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) {
            result.success(NotificationManagerCompat.from(appContext).areNotificationsEnabled())
            return
        }

        if (ContextCompat.checkSelfPermission(
                appContext,
                Manifest.permission.POST_NOTIFICATIONS,
            ) == PackageManager.PERMISSION_GRANTED
        ) {
            result.success(true)
            return
        }

        val activity = engineHost.currentActivity
        if (activity == null || activity.isFinishing || activity.isDestroyed) {
            result.success(false)
            return
        }

        pendingPermissionResult?.success(false)
        pendingPermissionResult = result
        store.markPermissionRequestedOnce()
        ActivityCompat.requestPermissions(
            activity,
            arrayOf(Manifest.permission.POST_NOTIFICATIONS),
            REQUEST_CODE_ANNOTATION_NOTIFICATIONS,
        )
    }

    private fun openNotificationSettings(): Boolean {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val notifIntent = Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).apply {
                putExtra(Settings.EXTRA_APP_PACKAGE, appContext.packageName)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            if (tryStartSettingsIntent(notifIntent)) {
                return true
            }
        }

        val detailsIntent = Intent(
            Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
            Uri.parse("package:${appContext.packageName}"),
        ).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        return tryStartSettingsIntent(detailsIntent)
    }

    private fun tryStartSettingsIntent(intent: Intent): Boolean {
        return try {
            appContext.startActivity(intent)
            true
        } catch (e: Exception) {
            Log.w(TAG, "Unable to launch settings intent ${intent.action}: ${e.message}")
            false
        }
    }

    private fun handleSyncState(call: MethodCall, result: MethodChannel.Result) {
        val enabled = call.argument<Boolean>("enabled") ?: false
        val hour = (call.argument<Number>("hour")?.toInt() ?: AnnotationReminderStore.DEFAULT_HOUR)
            .coerceIn(0, 23)
        val minute = (call.argument<Number>("minute")?.toInt() ?: AnnotationReminderStore.DEFAULT_MINUTE)
            .coerceIn(0, 59)
        val skipIfViewedToday = call.argument<Boolean>("skipIfViewedToday") ?: true
        val lastViewedDate = call.argument<String>("lastViewedDate")
        val rawAnnotations = call.argument<List<*>>("annotations") ?: emptyList<Any?>()

        val items = ArrayList<AnnotationSnapshotItem>(rawAnnotations.size)
        for (entry in rawAnnotations) {
            val map = entry as? Map<*, *> ?: continue
            val id = (map["id"] as? String)?.trim().orEmpty()
            val bookId = (map["bookId"] as? String)?.trim().orEmpty()
            val selectedText = (map["selectedText"] as? String).orEmpty()
            if (id.isEmpty() || bookId.isEmpty() || selectedText.isBlank()) continue

            val note = (map["note"] as? String)?.takeIf { it.isNotBlank() }
            val chapterIndex = (map["chapterIndex"] as? Number)?.toInt() ?: -1

            items.add(
                AnnotationSnapshotItem(
                    id = id,
                    bookId = bookId,
                    bookTitle = (map["bookTitle"] as? String).orEmpty(),
                    bookAuthor = (map["bookAuthor"] as? String).orEmpty(),
                    selectedText = selectedText,
                    note = note,
                    chapterIndex = chapterIndex,
                ),
            )
        }

        ioScope.launch {
            try {
                ioMutex.withLock {
                    store.saveSyncedState(
                        enabled = enabled,
                        hour = hour,
                        minute = minute,
                        skipIfViewedToday = skipIfViewedToday,
                        lastViewedDate = lastViewedDate,
                        items = items,
                    )
                    AnnotationReminderScheduler.syncSchedule(appContext, forceNextDay = false)
                }
                mainHandler.post { result.success(true) }
            } catch (e: Exception) {
                Log.e(TAG, "syncState failed: ${e.message}", e)
                mainHandler.post {
                    result.error("SYNC_FAILED", e.message, null)
                }
            }
        }
    }

    private fun handleRecordAnnotationsViewedToday(
        call: MethodCall,
        result: MethodChannel.Result,
    ) {
        val dateKey = call.argument<String>("dateKey")?.trim().orEmpty()
        if (dateKey.isEmpty()) {
            result.success(false)
            return
        }

        ioScope.launch {
            try {
                ioMutex.withLock {
                    store.setLastViewedDate(dateKey)
                }
                mainHandler.post { result.success(true) }
            } catch (e: Exception) {
                Log.w(TAG, "recordAnnotationsViewedToday failed: ${e.message}")
                mainHandler.post { result.success(false) }
            }
        }
    }

    private fun handleSendTestNotification(result: MethodChannel.Result) {
        ioScope.launch {
            val response: Map<String, Any?> = try {
                ioMutex.withLock {
                    if (!AnnotationReminderNotifier.canPostNotifications(appContext)) {
                        mapOf("sent" to false, "reason" to "permission_denied")
                    } else {
                        val snapshot = store.loadSnapshot()
                        if (snapshot.isEmpty()) {
                            mapOf("sent" to false, "reason" to "no_annotations")
                        } else {
                            val picked = store.selectNextAnnotation(
                                items = snapshot,
                                advanceRotation = false,
                                avoidId = lastTestAnnotationId,
                            )
                            if (picked == null) {
                                mapOf("sent" to false, "reason" to "no_annotations")
                            } else {
                                lastTestAnnotationId = picked.id
                                val posted = AnnotationReminderNotifier.showNotification(
                                    appContext,
                                    picked,
                                )
                                mapOf(
                                    "sent" to posted,
                                    "reason" to if (posted) null else "post_failed",
                                )
                            }
                        }
                    }
                }
            } catch (e: Exception) {
                Log.e(TAG, "sendTestNotification failed: ${e.message}", e)
                mapOf("sent" to false, "reason" to (e.message ?: "error"))
            }

            mainHandler.post { result.success(response) }
        }
    }
}
