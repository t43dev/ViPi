package dev.t43.vipi

import android.content.Context
import android.os.Build
import android.os.Process
import java.io.File

object SpeechData {
    const val VAD = "silero_vad.onnx"

    val supported: Boolean get() = Process.is64Bit()

    fun model(language: String) = if (language == "vi") "vi.tzf" else "zh.tzf"

    fun prepare(context: Context, name: String): File {
        val info = context.packageManager.getPackageInfo(context.packageName, 0)
        val version = if (Build.VERSION.SDK_INT >= 28) info.longVersionCode else @Suppress("DEPRECATION") info.versionCode.toLong()
        val dir = File(context.filesDir, "speech-$version")
        val file = File(dir, name)
        if (file.exists()) return file
        context.filesDir.listFiles { f -> f.name.startsWith("speech-") && f != dir }?.forEach { it.deleteRecursively() }
        dir.mkdirs()
        val part = File(dir, "$name.tmp")
        try {
            context.assets.open("speech/$name").use { input -> part.outputStream().use { input.copyTo(it, 1 shl 16) } }
            if (!part.renameTo(file)) error("rename $name")
        } finally {
            part.delete()
        }
        return file
    }
}
