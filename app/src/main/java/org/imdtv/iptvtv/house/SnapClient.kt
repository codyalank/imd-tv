package org.imdtv.iptvtv.house

import android.content.Context
import android.util.Log
import java.io.File
import kotlin.concurrent.thread

/**
 * Runs the bundled snapclient (Snapcast) while the house is on music.
 *
 * libsnapclient.so is the Snapdroid build of snapclient: a PIE *executable* packaged as a jniLib so
 * Android extracts it executable into nativeLibraryDir (useLegacyPackaging). --hostID = room id, so
 * the relay maps rooms to Snapcast clients for volume/mute/latency.
 */
class SnapClient(private val ctx: Context) {
    private var proc: Process? = null
    private var wanted: Pair<String, String>? = null      // host, room id
    @Volatile private var generation = 0

    // Process.isAlive() is API 26; Fire OS 6 TVs (Android 7.1, the Bar TVs) crash on it
    val running: Boolean get() = proc?.let {
        try { it.exitValue(); false } catch (e: IllegalThreadStateException) { true }
    } == true

    @Synchronized
    fun start(host: String, roomId: String) {
        if (wanted == host to roomId && running) return
        stopLocked()
        wanted = host to roomId
        launch(++generation)
    }

    @Synchronized
    fun stop() {
        wanted = null
        stopLocked()
    }

    private fun stopLocked() {
        generation++
        proc?.let {
            Log.i(TAG, "snapclient: stopping")
            it.destroy()
        }
        proc = null
    }

    @Synchronized
    private fun launch(gen: Int) {
        val (host, roomId) = wanted ?: return
        val exe = File(ctx.applicationInfo.nativeLibraryDir, "libsnapclient.so")
        if (!exe.canExecute()) {
            Log.e(TAG, "snapclient: ${exe.path} missing or not executable; music can't play here")
            return
        }
        val p = try {
            ProcessBuilder(exe.path, "-h", host, "--hostID", roomId, "--player", "oboe",
                "--logsink", "stdout", "--logfilter", "*:notice")
                .redirectErrorStream(true).start()
        } catch (e: java.io.IOException) {
            Log.e(TAG, "snapclient: failed to start", e)
            return
        }
        proc = p
        Log.i(TAG, "snapclient: playing house music from $host as $roomId")
        thread(name = "snapclient-log", isDaemon = true) {
            try {
                p.inputStream.bufferedReader().forEachLine { line ->
                    if (!line.contains("DT_FLAGS")) Log.i(TAG, "snapclient: $line")
                }
            } catch (e: java.io.IOException) {
                Log.d(TAG, "snapclient log closed: ${e.message}")
            }
            val rc = try { p.waitFor() } catch (e: InterruptedException) { -1 }
            synchronized(this) {
                if (gen == generation && wanted != null) {           // died on its own: retry
                    Log.w(TAG, "snapclient exited rc=$rc; restarting in 2 s")
                    thread(isDaemon = true) { Thread.sleep(2_000); synchronized(this) { if (gen == generation) launch(++generation) } }
                }
            }
        }
    }
}
