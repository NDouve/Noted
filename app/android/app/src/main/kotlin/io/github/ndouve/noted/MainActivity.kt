// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

package io.github.ndouve.noted

import android.app.ActivityManager
import android.content.ClipData
import android.content.ClipDescription
import android.content.ClipboardManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.PersistableBundle
import android.provider.OpenableColumns
import android.util.Log
import android.view.WindowManager
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.util.concurrent.Executors

// A FlutterFragmentActivity: local_auth's biometric prompt needs a FragmentActivity.
class MainActivity : FlutterFragmentActivity() {
    private val reader = Executors.newSingleThreadExecutor()
    private var documentRender: DocumentRender? = null

    @Suppress("DEPRECATION") // RecentTaskInfo.id is the one API 26 to 28 have
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // One engine per process. Noted publishes files without hard links on
        // Android, which is safe only while one isolate writes: a second
        // MainActivity (the launcher's icon, `singleTop` or not, can start one)
        // would start a second engine on the same files. It is finished here,
        // before the activity's onStart runs the Dart entrypoint, and the
        // first one's task is brought forward. `super.onCreate` runs first, as
        // FlutterFragmentActivity needs it.
        val first = live
        // A first activity that is already finishing (Back, then the launcher
        // icon) is going away: this one starts and owns the engine.
        if (first != null && first !== this && !first.isFinishing) {
            val manager = getSystemService(ActivityManager::class.java)
            manager?.appTasks
                ?.firstOrNull { it.taskInfo?.id == first.taskId }
                ?.moveToFront()
            finish()
            return
        }
        live = this
    }

    override fun onDestroy() {
        if (live === this) live = null
        documentRender?.detach()
        documentRender = null
        reader.shutdown()
        super.onDestroy()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        documentRender = DocumentRender(flutterEngine.dartExecutor.binaryMessenger, cacheDir)
        // While an encrypted box is unlocked: FLAG_SECURE keeps the window out of
        // screenshots, recordings and the recents snapshot. Dart turns it off
        // only while the app is in front, after a frame with no unlocked box.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "noted/window")
            .setMethodCallHandler { call, result ->
                if (call.method == "androidSdk") {
                    // Remembered encrypted-box keys need Android 9+ (biometric prompt).
                    result.success(Build.VERSION.SDK_INT)
                    return@setMethodCallHandler
                }
                if (call.method != "setCaptureExcluded") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                if (call.argument<Boolean>("excluded") == true) {
                    window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
                } else {
                    window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
                }
                result.success(null)
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "noted/secure_clipboard")
            .setMethodCallHandler { call, result -> secureClipboard(call.method, call, result) }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "noted/content")
            .setMethodCallHandler { call, result ->
                if (call.method != "read") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                val uri = call.argument<String>("uri")
                if (uri == null) {
                    result.error("bad_args", "uri is required", null)
                    return@setMethodCallHandler
                }
                // Reading can be slow (cloud-backed providers): off the main thread.
                reader.execute {
                    try {
                        val read = readContent(Uri.parse(uri))
                        runOnUiThread { result.success(read) }
                    } catch (e: Throwable) {
                        // Includes OutOfMemoryError: a file too big for the heap is skipped.
                        Log.d("Noted", "Reading a pasted file failed: $e")
                        runOnUiThread { result.success(null) }
                    }
                }
            }
    }

    /**
     * A copy from an encrypted box (0010), marked sensitive so the system's
     * clipboard preview hides it, and recognized later by its label and
     * timestamp (read only in the foreground).
     */
    private fun secureClipboard(
        method: String,
        call: io.flutter.plugin.common.MethodCall,
        result: MethodChannel.Result,
    ) {
        val clipboard = getSystemService(ClipboardManager::class.java)
        if (clipboard == null) {
            result.error("no_clipboard", "No clipboard service.", null)
            return
        }
        when (method) {
            "copy" -> {
                val text = call.argument<String>("text")
                val label = call.argument<String>("label") ?: "noted-secure"
                if (text == null) {
                    result.error("bad_args", "Expected {text}.", null)
                    return
                }
                val clip = ClipData.newPlainText(label, text)
                val extras = PersistableBundle()
                if (Build.VERSION.SDK_INT >= 33) {
                    extras.putBoolean(ClipDescription.EXTRA_IS_SENSITIVE, true)
                } else {
                    extras.putBoolean("android.content.extra.IS_SENSITIVE", true)
                }
                clip.description.extras = extras
                clipboard.setPrimaryClip(clip)
                result.success(clipboard.primaryClipDescription?.timestamp ?: 0L)
            }
            "isOurs" -> {
                val label = call.argument<String>("label")
                val stamp = call.argument<Number>("stamp")?.toLong()
                val description = clipboard.primaryClipDescription
                if (description == null) {
                    // No access (the app isn't focused) or nothing there: the
                    // caller can't tell, and keeps the copy as its own.
                    result.success(null)
                    return
                }
                result.success(
                    label != null && stamp != null &&
                        description.label?.toString() == label && description.timestamp == stamp
                )
            }
            "clear" -> {
                if (Build.VERSION.SDK_INT >= 28) {
                    clipboard.clearPrimaryClip()
                } else {
                    clipboard.setPrimaryClip(ClipData.newPlainText("", ""))
                }
                result.success(null)
            }
            // Null without access to the clipboard (the app isn't focused).
            "changeCount" -> result.success(clipboard.primaryClipDescription?.timestamp)
            else -> result.notImplemented()
        }
    }

    /** The display name and bytes of [uri], or null when over [MAX_BYTES]. */
    private fun readContent(uri: Uri): Map<String, Any?>? {
        var name: String? = null
        var size = -1L
        contentResolver.query(
            uri, arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE), null, null, null
        )?.use { c ->
            if (c.moveToFirst()) {
                val n = c.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                if (n >= 0) name = c.getString(n)
                val z = c.getColumnIndex(OpenableColumns.SIZE)
                if (z >= 0 && !c.isNull(z)) size = c.getLong(z)
            }
        }
        if (size > MAX_BYTES) return tooBig()
        val input = contentResolver.openInputStream(uri) ?: return null
        input.use { s ->
            // A reported size only refuses early: some providers report 0 or a
            // stale size, so the bytes are read up to the limit whatever it says.
            val out = ByteArrayOutputStream(if (size in 1L..MAX_BYTES.toLong()) size.toInt() else 64 * 1024)
            val buf = ByteArray(64 * 1024)
            while (true) {
                val n = s.read(buf)
                if (n < 0) break
                if (out.size() + n > MAX_BYTES) return tooBig()
                out.write(buf, 0, n)
            }
            return mapOf("name" to name, "bytes" to out.toByteArray())
        }
    }

    private fun tooBig(): Map<String, Any?>? {
        Log.d("Noted", "Pasted file is over the size limit; skipped")
        return null
    }

    companion object {
        /** The activity that owns the engine, until it is destroyed. */
        private var live: MainActivity? = null

        private const val MAX_BYTES = 50 * 1024 * 1024
    }
}
