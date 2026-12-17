package com.juansofly.ferrous.bubble

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Log
import androidx.annotation.RequiresApi

/**
 * Manages Android [AudioManager] focus for Ferrous's background and bubble TTS
 * playback so speech pauses cleanly on incoming calls/media and ducks on
 * transient notifications.
 *
 * All focus change events are dispatched on the main looper so callers can
 * safely forward them over Flutter's [io.flutter.plugin.common.MethodChannel].
 */
class TtsAudioFocusManager(
    context: Context,
    private val onFocusEvent: (String) -> Unit,
) {
    companion object {
        private const val TAG = "TtsAudioFocusManager"

        const val EVENT_LOSS = "loss"
        const val EVENT_LOSS_TRANSIENT = "lossTransient"
        const val EVENT_DUCK = "duck"
        const val EVENT_GAIN = "gain"
    }

    private val audioManager: AudioManager =
        context.applicationContext.getSystemService(Context.AUDIO_SERVICE) as AudioManager
    private val mainHandler = Handler(Looper.getMainLooper())

    @Volatile
    var hasFocus: Boolean = false
        private set

    private var focusRequestObj: Any? = null

    private val focusChangeListener = AudioManager.OnAudioFocusChangeListener { focusChange ->
        val event = when (focusChange) {
            AudioManager.AUDIOFOCUS_LOSS -> {
                hasFocus = false
                EVENT_LOSS
            }
            AudioManager.AUDIOFOCUS_LOSS_TRANSIENT -> {
                EVENT_LOSS_TRANSIENT
            }
            AudioManager.AUDIOFOCUS_LOSS_TRANSIENT_CAN_DUCK -> {
                EVENT_DUCK
            }
            AudioManager.AUDIOFOCUS_GAIN -> {
                hasFocus = true
                EVENT_GAIN
            }
            else -> null
        }

        if (event != null) {
            if (Looper.myLooper() == Looper.getMainLooper()) {
                onFocusEvent(event)
            } else {
                mainHandler.post { onFocusEvent(event) }
            }
        }
    }

    /**
     * Requests audio focus for speech playback. Returns `true` if focus is
     * granted or already held.
     */
    fun requestFocus(): Boolean {
        if (hasFocus) return true

        val result = try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                val request = Api26FocusHelper.buildRequest(focusChangeListener, mainHandler)
                focusRequestObj = request
                Api26FocusHelper.requestFocus(audioManager, request)
            } else {
                @Suppress("DEPRECATION")
                audioManager.requestAudioFocus(
                    focusChangeListener,
                    AudioManager.STREAM_MUSIC,
                    AudioManager.AUDIOFOCUS_GAIN,
                )
            }
        } catch (e: Exception) {
            Log.w(TAG, "Failed to request audio focus: ${e.message}")
            AudioManager.AUDIOFOCUS_REQUEST_FAILED
        }

        hasFocus = result == AudioManager.AUDIOFOCUS_REQUEST_GRANTED
        return hasFocus
    }

    /**
     * Abandons audio focus if currently held (or pending a request).
     */
    fun abandonFocus() {
        val hadFocusOrRequest = hasFocus || focusRequestObj != null
        hasFocus = false
        if (!hadFocusOrRequest) return

        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                val request = focusRequestObj
                focusRequestObj = null
                if (request != null) {
                    Api26FocusHelper.abandonFocus(audioManager, request)
                }
            } else {
                @Suppress("DEPRECATION")
                audioManager.abandonAudioFocus(focusChangeListener)
            }
        } catch (e: Exception) {
            Log.w(TAG, "Failed to abandon audio focus: ${e.message}")
        }
    }

    @RequiresApi(Build.VERSION_CODES.O)
    private object Api26FocusHelper {
        fun buildRequest(
            listener: AudioManager.OnAudioFocusChangeListener,
            handler: Handler,
        ): AudioFocusRequest {
            val attributes = AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_MEDIA)
                .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                .build()

            return AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)
                .setAudioAttributes(attributes)
                .setAcceptsDelayedFocusGain(false)
                .setWillPauseWhenDucked(false)
                .setOnAudioFocusChangeListener(listener, handler)
                .build()
        }

        fun requestFocus(audioManager: AudioManager, request: Any): Int {
            return audioManager.requestAudioFocus(request as AudioFocusRequest)
        }

        fun abandonFocus(audioManager: AudioManager, request: Any) {
            audioManager.abandonAudioFocusRequest(request as AudioFocusRequest)
        }
    }
}
