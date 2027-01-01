package dev.t43.vipi

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.content.pm.PackageManager
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioRecord
import android.media.MediaRecorder
import android.os.Handler
import android.os.Looper
import android.os.Process
import android.os.SystemClock
import android.util.Log
import dev.t43.vipi.core.SpeechText
import dev.t43.vipi.core.ViPiSpeech
import java.io.File
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit

class Dictation(private val context: Context, private val listener: Listener) {
    enum class State { IDLE, STARTING, LISTENING, FINISHING }
    enum class Problem(val message: String) {
        MICROPHONE("The microphone is not available"),
        MODEL("Voice typing could not start"),
    }

    interface Listener {
        fun onDictationState(state: State)
        fun onDictationText(text: SpeechText)
        fun onDictationProblem(problem: Problem)
    }

    var state = State.IDLE
        private set(v) { if (field != v) { field = v; listener.onDictationState(v) } }

    var testClip: File? = null

    private val main = Handler(Looper.getMainLooper())
    private val audio = context.getSystemService(AudioManager::class.java)
    private val focus = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_EXCLUSIVE)
        .setAudioAttributes(AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_ASSISTANT)
            .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH).build())
        .setOnAudioFocusChangeListener({ change -> if (change < 0) stop() }, main)
        .build()
    private var session: Session? = null
    private var last = SpeechText("", "")
    private val quiet = Runnable { stop() }

    fun start(language: String) {
        if (state != State.IDLE) return
        last = SpeechText("", "")
        state = State.STARTING
        audio.requestAudioFocus(focus)
        session = Session(language).also { it.start() }
    }

    fun stop() {
        when (state) {
            State.STARTING -> cancel()
            State.LISTENING -> {
                state = State.FINISHING
                main.removeCallbacks(quiet)
                session?.stopAt = SystemClock.uptimeMillis() + TAIL_MS
            }
            else -> {}
        }
    }

    fun cancel() {
        if (state == State.IDLE) return
        session?.cancelled = true
        end()
    }

    private fun end() {
        session = null
        main.removeCallbacks(quiet)
        audio.abandonAudioFocusRequest(focus)
        state = State.IDLE
    }

    private fun waitForSpeech() {
        main.removeCallbacks(quiet)
        main.postDelayed(quiet, QUIET_MS)
    }

    private inner class Session(private val language: String) {
        @Volatile var cancelled = false
        @Volatile var stopAt = Long.MAX_VALUE
        @Volatile private var failed = false
        private val sound = LinkedBlockingQueue<FloatArray>()

        fun start() {
            Thread({ Process.setThreadPriority(Process.THREAD_PRIORITY_URGENT_AUDIO); record() }, "vipi-microphone").start()
            Thread({ Process.setThreadPriority(Process.THREAD_PRIORITY_DISPLAY); recognize() }, "vipi-voice").start()
        }

        private fun tell(action: () -> Unit) {
            main.post { if (session === this && !cancelled) action() }
        }

        private fun fail(problem: Problem) {
            failed = true
            tell { end(); listener.onDictationProblem(problem) }
        }

        private fun record() {
            try {
                val clip = testClip
                if (clip != null) play(clip) else microphone()
            } catch (e: Throwable) {
                Log.e(TAG, "voice: microphone", e)
                fail(Problem.MICROPHONE)
            } finally {
                sound.put(END)
            }
        }

        private fun listening() = tell {
            if (state == State.STARTING) { state = State.LISTENING; waitForSpeech() }
        }

        private fun on() = !cancelled && !failed && SystemClock.uptimeMillis() < stopAt

        @SuppressLint("MissingPermission")
        private fun microphone() {
            val size = AudioRecord.getMinBufferSize(RATE, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT)
            val recorder = AudioRecord(MediaRecorder.AudioSource.VOICE_RECOGNITION, RATE, AudioFormat.CHANNEL_IN_MONO,
                AudioFormat.ENCODING_PCM_16BIT, maxOf(size, RATE))
            try {
                check(recorder.state == AudioRecord.STATE_INITIALIZED) { "not initialized" }
                recorder.startRecording()
                check(recorder.recordingState == AudioRecord.RECORDSTATE_RECORDING) { "not recording" }
                listening()
                val block = ShortArray(BLOCK)
                while (on()) {
                    val n = recorder.read(block, 0, block.size)
                    if (n < 0) error("read $n")
                    if (n > 0) sound.put(FloatArray(n) { block[it] / 32768f })
                }
            } finally {
                runCatching { recorder.stop() }
                recorder.release()
            }
        }

        private fun play(clip: File) {
            val bytes = clip.readBytes()
            listening()
            var at = 44
            while (on()) {
                val from = at
                sound.put(FloatArray(BLOCK) { i ->
                    val k = from + 2 * i
                    if (k + 1 < bytes.size) ((bytes[k].toInt() and 0xFF) or (bytes[k + 1].toInt() shl 8)) / 32768f else 0f
                })
                at += 2 * BLOCK
                Thread.sleep(1000L * BLOCK / RATE)
            }
        }

        private fun recognize() {
            var speech: ViPiSpeech? = null
            try {
                val began = SystemClock.uptimeMillis()
                val model = SpeechData.prepare(context, SpeechData.model(language))
                val vad = SpeechData.prepare(context, SpeechData.VAD)
                speech = ViPiSpeech(model.absolutePath, vad.absolutePath, language)
                Log.i(TAG, "voice: $language ready in ${SystemClock.uptimeMillis() - began} ms")
                var heard = 0L
                var busy = 0L
                while (true) {
                    val first = sound.poll(1, TimeUnit.SECONDS) ?: if (cancelled) return else continue
                    val blocks = arrayListOf(first)
                    sound.drainTo(blocks)
                    if (cancelled || failed) return
                    val samples = blocks.filter { it !== END }.flatMap { it.asIterable() }
                    if (samples.isNotEmpty()) {
                        val t = SystemClock.uptimeMillis()
                        val text = speech.push(samples)
                        busy += SystemClock.uptimeMillis() - t
                        heard += samples.size
                        tell { show(text) }
                    }
                    if (blocks.last() === END) break
                }
                val t = SystemClock.uptimeMillis()
                val text = speech.finish()
                Log.i(TAG, "voice: ${heard * 1000 / RATE} ms of sound took $busy ms, the end ${SystemClock.uptimeMillis() - t} ms")
                tell { listener.onDictationText(SpeechText(text, "")); end() }
            } catch (e: Throwable) {
                Log.e(TAG, "voice: recognizer", e)
                fail(Problem.MODEL)
            } finally {
                speech?.destroy()
            }
        }
    }

    private fun show(text: SpeechText) {
        if (text == last) return
        last = text
        if (state == State.LISTENING) waitForSpeech()
        listener.onDictationText(text)
    }

    companion object {
        private const val TAG = "ViPi"
        private const val RATE = 16000
        private const val BLOCK = 1600
        private const val TAIL_MS = 300L
        private const val QUIET_MS = 30_000L
        private val END = FloatArray(0)

        fun allowed(context: Context) =
            context.checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED
    }
}
