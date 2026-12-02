package dev.unafk

import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInstaller
import android.os.Build
import android.util.Log
import android.widget.Toast
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.InputStream
import java.net.Socket
import java.security.MessageDigest

/**
 * Updates the app from a host instead of over a USB cable. The host offers
 * the latest build (see scripts/publish-app.sh); the app compares its SHA-256
 * with the copy that is installed, and on request downloads and installs it.
 * Android accepts the update only if it is signed with the same key.
 */
object Updater {
    private const val TAG = "unafk"

    /** [app] names which app is meant: "" the headset app, "android" the phone app. True if the host at [port] offers a build different from the installed one. */
    fun available(context: Context, port: Int, app: String = ""): Boolean = runCatching {
        Socket("127.0.0.1", port).use { s ->
            s.soTimeout = 8000
            s.getOutputStream().write("{\"cmd\":\"app\",\"app\":\"$app\"}\n".toByteArray())
            val info = JSONObject(readLine(s.getInputStream()))
            // An older host ignores [app] and offers the headset app to everyone; it does not echo the name.
            info.optLong("size") > 0 && info.optString("app") == app && info.optString("sha256") != installedSha(context)
        }
    }.getOrDefault(false)

    /** Downloads the host's build and hands it to the system installer. Blocks; call off the main thread. */
    fun install(context: Context, port: Int, app: String = "", progress: (String) -> Unit) {
        Socket("127.0.0.1", port).use { s ->
            s.soTimeout = 20000
            s.getOutputStream().write("{\"cmd\":\"apk\",\"app\":\"$app\"}\n".toByteArray())
            val input = s.getInputStream()
            val info = JSONObject(readLine(input))
            val size = info.getLong("size")
            if (size <= 0) error("the host has no app to offer")
            if (info.optString("app") != app) error("the host offers a different app")

            val installer = context.packageManager.packageInstaller
            val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL).apply {
                setAppPackageName(context.packageName)
                setSize(size)
                // An app may update itself without a confirmation prompt on Android 12+.
                if (Build.VERSION.SDK_INT >= 31) setRequireUserAction(PackageInstaller.SessionParams.USER_ACTION_NOT_REQUIRED)
            }
            val id = installer.createSession(params)
            installer.openSession(id).use { session ->
                val digest = MessageDigest.getInstance("SHA-256")
                session.openWrite("app", 0, size).use { out ->
                    val buf = ByteArray(1 shl 16)
                    var done = 0L
                    var shown = -1L
                    while (done < size) {
                        val n = input.read(buf, 0, minOf(buf.size.toLong(), size - done).toInt())
                        if (n < 0) error("download ended early")
                        out.write(buf, 0, n)
                        digest.update(buf, 0, n)
                        done += n
                        val pct = done * 100 / size
                        if (pct / 10 != shown / 10) { shown = pct; progress("Downloading update… $pct%") }
                    }
                    session.fsync(out)
                }
                if (hex(digest.digest()) != info.getString("sha256")) {
                    session.abandon()
                    error("the download was damaged")
                }
                progress("Installing… the app will close; open it again afterwards.")
                val done = PendingIntent.getBroadcast(
                    context, id, Intent(context, UpdateReceiver::class.java),
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_MUTABLE
                )
                session.commit(done.intentSender)
            }
        }
    }

    private fun installedSha(context: Context): String {
        val digest = MessageDigest.getInstance("SHA-256")
        File(context.applicationInfo.sourceDir).inputStream().use { f ->
            val buf = ByteArray(1 shl 16)
            while (true) {
                val n = f.read(buf)
                if (n < 0) break
                digest.update(buf, 0, n)
            }
        }
        return hex(digest.digest())
    }

    private fun hex(b: ByteArray) = b.joinToString("") { "%02x".format(it) }

    private fun readLine(input: InputStream): String {
        val line = ByteArrayOutputStream()
        while (true) {
            val c = input.read()
            if (c < 0 || c == '\n'.code) break
            line.write(c)
        }
        return line.toString("UTF-8")
    }

    /** Receives the installer's verdict, and shows its confirmation screen if it wants one. */
    class UpdateReceiver : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            val status = intent.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE)
            val message = intent.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE)
            Log.i(TAG, "update: status=$status message=$message")
            when (status) {
                PackageInstaller.STATUS_PENDING_USER_ACTION -> {
                    @Suppress("DEPRECATION")
                    val confirm = intent.getParcelableExtra<Intent>(Intent.EXTRA_INTENT) ?: return
                    context.startActivity(confirm.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                }
                PackageInstaller.STATUS_SUCCESS -> Unit // the app is replaced and this process is about to end
                else -> Toast.makeText(context, "Update failed: $message", Toast.LENGTH_LONG).show()
            }
        }
    }
}
