package org.imdtv.iptvtv.house

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.os.SystemClock
import android.util.Log
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import net.codylab.housechannel.sync.ClockMath
import net.codylab.housechannel.sync.ClockSample
import net.codylab.housechannel.sync.Protocol
import net.codylab.housechannel.sync.ProtocolException
import net.codylab.housechannel.sync.RelayStatus
import net.codylab.housechannel.sync.RoomRecord
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import org.json.JSONObject
import java.io.IOException

const val TAG = "HouseChannel"

/** Every relay failure, typed (spec: unreachable / noChannel / server(code, detail) / decoding). */
class RelayError(val code: String, detail: String) : Exception(detail) {
    companion object {
        const val UNREACHABLE = "unreachable"
        const val DECODING = "decoding"
    }
}

/** One entry of the relay's /api/channels; [index] is what /api/switch takes. */
data class RelayChannel(val index: Int, val name: String, val number: String?, val logoUrl: String?, val now: String?)

data class RelayTitle(val id: String, val type: String, val name: String, val year: Int?)
data class RelayStream(val sid: String, val label: String, val ready: Boolean)

/** Local monotonic clock in ms — NTP steps can't move it. */
fun monoMs(): Double = SystemClock.elapsedRealtimeNanos() / 1e6

class RelayClient(baseUrl: String, val http: OkHttpClient) {
    val base: String = baseUrl.trimEnd('/')

    fun url(path: String): String = if (path.startsWith("http")) path else base + path

    fun wsUrl(path: String): String = url(path).replaceFirst(Regex("^http"), "ws")

    /** "/hls/live.m3u8" (master) or a movie picture "/hls/v_1080.m3u8"; set before loadStream. */
    @Volatile var playlistPath = "/hls/live.m3u8"
    val playlistUrl: String get() = url(playlistPath)

    suspend fun status(): RelayStatus = Protocol.parseStatus(call(Request.Builder().url(url("/api/status")).build()))

    /** True once the relay has written a playable playlist for the current ingest. */
    suspend fun playlistReady(): Boolean = withContext(Dispatchers.IO) {
        try {
            http.newCall(Request.Builder().url(playlistUrl).header("Cache-Control", "no-store").build())
                .execute().use { it.isSuccessful && (it.body?.string()?.contains("#EXTINF") == true) }
        } catch (e: IOException) {
            false
        }
    }

    /** PATCH /api/rooms/{id}; the relay clamps offsets to ±2000 ms and returns the stored room. */
    suspend fun patchRoom(roomId: String, name: String? = null, offsetMs: Double? = null): RoomRecord {
        val json = JSONObject()
        name?.let { json.put("name", it) }
        offsetMs?.let { json.put("offset_ms", it) }
        val body = json.toString().toRequestBody("application/json".toMediaType())
        val req = Request.Builder().url(url("/api/rooms/$roomId")).patch(body).build()
        return Protocol.parseRoom(call(req))
    }

    suspend fun bitmap(path: String): Bitmap? = withContext(Dispatchers.IO) {
        try {
            http.newCall(Request.Builder().url(url(path)).build()).execute().use { r ->
                if (!r.isSuccessful) null else r.body?.byteStream()?.let(BitmapFactory::decodeStream)
            }
        } catch (e: IOException) {
            Log.w(TAG, "logo fetch failed: $path", e)
            null
        }
    }

    // ---- controller (House TV): what the relay's control page does, from the remote ----

    /** The relay's own channel list (its M3U, e.g. Dispatcharr's), in relay order: index = switch index. */
    suspend fun channels(): List<RelayChannel> {
        val text = call(Request.Builder().url(url("/api/channels")).build())
        return try {
            val a = org.json.JSONArray(text)
            (0 until a.length()).map { i ->
                val o = a.getJSONObject(i)
                RelayChannel(i, o.getString("name"), o.optString("number").ifEmpty { null },
                    if (o.isNull("logo_url")) null else o.optString("logo_url").ifEmpty { null },
                    o.optJSONObject("now")?.optString("title")?.ifEmpty { null })
            }
        } catch (e: org.json.JSONException) {
            throw ProtocolException("bad channel list: ${e.message}")
        }
    }

    /** Switch the whole house to the relay's channel [index] (never a raw URL: the relay owns the provider). */
    suspend fun switchHouse(index: Int) {
        post("/api/switch", JSONObject().put("index", index))
    }

    /** Switch the whole house to any stream (a channel from this app's own playlists); the relay ingests [url] itself. */
    suspend fun switchHouseTo(name: String, url: String) {
        post("/api/switch", JSONObject().put("url", url).put("name", name))
    }

    /** A movie/episode this app picked, played on the house the relay's movie way (paced, pause/seek, picture per room). */
    suspend fun playUrl(url: String, type: String, id: String?, title: String, positionS: Double, subtitles: String = "off") {
        post("/api/vod/play_url", JSONObject().put("url", url).put("type", type).put("title", title).put("position_s", positionS)
            .put("subtitles", subtitles)
            .apply { id?.let { put("id", it) } })
    }

    /** The relay's title search (AIOStreams): (stremio id, type, name, year). */
    suspend fun searchTitles(q: String): List<RelayTitle> {
        val text = call(Request.Builder().url(url("/api/vod/search?q=" + java.net.URLEncoder.encode(q, "UTF-8"))).build())
        return try {
            val o = JSONObject(text)
            listOf("movie", "series").flatMap { k ->
                val a = o.optJSONArray(k) ?: return@flatMap emptyList()
                (0 until a.length()).map { i -> a.getJSONObject(i).let { t ->
                    RelayTitle(t.getString("id"), t.optString("type", k), t.optString("name"), t.optString("year").take(4).toIntOrNull()) } }
            }
        } catch (e: org.json.JSONException) { throw ProtocolException("bad search reply: ${e.message}") }
    }

    /** Every stream the relay's add-ons have for a title ("tt…", "tmdb:…", episodes "tt…:s:e"), best first, URLs hidden. */
    suspend fun streams(type: String, id: String): List<RelayStream> {
        val text = call(Request.Builder().url(url("/api/vod/streams/$type/" + java.net.URLEncoder.encode(id, "UTF-8").replace("%3A", ":"))).build())
        return try {
            val a = org.json.JSONArray(text)
            (0 until a.length()).map { i -> a.getJSONObject(i).let { o ->
                fun str(k: String) = if (o.isNull(k)) null else o.optString(k).ifEmpty { null }
                val hdr = o.optJSONArray("hdr")?.let { h -> (0 until h.length()).map { h.getString(it) } }.orEmpty()
                val label = listOfNotNull(str("resolution") ?: "SD?", hdr.joinToString(" ").ifEmpty { null }, str("source"),
                    o.optDouble("size_gb").takeIf { !it.isNaN() }?.let { "%.1f GB".format(it) }, str("addon")).joinToString(" · ")
                RelayStream(o.getString("sid"), label, o.optBoolean("ready", false))
            } }
        } catch (e: org.json.JSONException) { throw ProtocolException("bad stream list: ${e.message}") }
    }

    /** Play a stream from [streams] on the house; [subtitles] "auto" (English, burned in) or "off". */
    suspend fun playStream(sid: String, positionS: Double, subtitles: String) {
        post("/api/vod/play", JSONObject().put("sid", sid).put("position_s", positionS).put("subtitles", subtitles))
    }

    /** Turn the house channel off for every room. */
    suspend fun stopHouse() {
        post("/api/stop", JSONObject())
    }

    /** Movie controls: pause, resume, skip (+[deltaS]). */
    suspend fun vodControl(action: String, deltaS: Double? = null) {
        post("/api/vod/control", JSONObject().put("action", action).apply { deltaS?.let { put("delta_s", it) } })
    }

    private suspend fun post(path: String, body: JSONObject): String =
        call(Request.Builder().url(url(path)).post(body.toString().toRequestBody("application/json".toMediaType())).build())

    private suspend fun call(req: Request): String = withContext(Dispatchers.IO) {
        val resp: Response = try {
            http.newCall(req).execute()
        } catch (e: IOException) {
            throw RelayError(RelayError.UNREACHABLE, "${e.javaClass.simpleName}: ${e.message}")
        }
        resp.use {
            val text = it.body?.string().orEmpty()
            if (!it.isSuccessful) {
                val (code, detail) = Protocol.parseError(text) ?: ("http_${it.code}" to text.take(200))
                throw RelayError(code, detail)
            }
            text
        }
    }

    /**
     * Clock sync over /ws/time: [n] sequential round trips, min-RTT sample wins.
     * @return the best sample, or null if the socket failed or nothing came back.
     */
    suspend fun syncClock(n: Int): ClockSample? {
        val frames = Channel<Pair<String, Double>>(Channel.UNLIMITED)
        val opened = CompletableDeferred<Boolean>()
        val ws = http.newWebSocket(Request.Builder().url(wsUrl("/ws/time")).build(), object : WebSocketListener() {
            override fun onOpen(webSocket: WebSocket, response: Response) { opened.complete(true) }
            override fun onMessage(webSocket: WebSocket, text: String) { frames.trySend(text to monoMs()) }
            override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) {
                Log.w(TAG, "clock socket failed: ${t.message}")
                opened.complete(false)
                frames.close(t)
            }
        })
        try {
            if (withTimeoutOrNull(5_000) { opened.await() } != true) return null
            val samples = ArrayList<ClockSample>(n)
            repeat(n) {
                val t0 = monoMs()
                ws.send(Protocol.timeRequest(t0))
                val (reply, t2) = withTimeoutOrNull(2_000) { frames.receiveCatching().getOrNull() } ?: return@repeat
                val (echo, server) = Protocol.parseTimeReply(reply) ?: return@repeat
                if (echo == t0) samples += ClockMath.sample(t0, server, t2)
            }
            return ClockMath.best(samples)
        } finally {
            ws.close(1000, null)
        }
    }
}

/**
 * /ws/events with hello on every (re)connect. [onText] runs on the OkHttp thread;
 * [onClosed] fires once per connection so the owner can reconnect with backoff.
 */
class EventsConnection(
    client: RelayClient,
    private val helloJson: () -> String,
    private val onOpen: () -> Unit,
    private val onText: (String) -> Unit,
    private val onClosed: (String) -> Unit,
) {
    @Volatile private var open = false
    private val ws: WebSocket = client.http.newWebSocket(
        Request.Builder().url(client.wsUrl("/ws/events")).build(),
        object : WebSocketListener() {
            override fun onOpen(webSocket: WebSocket, response: Response) {
                open = true
                webSocket.send(helloJson())
                this@EventsConnection.onOpen()
            }
            override fun onMessage(webSocket: WebSocket, text: String) {
                try {
                    onText(text)
                } catch (e: ProtocolException) {
                    Log.e(TAG, "bad event from relay", e)
                }
            }
            override fun onClosing(webSocket: WebSocket, code: Int, reason: String) {
                webSocket.close(1000, null)
            }
            override fun onClosed(webSocket: WebSocket, code: Int, reason: String) {
                if (open) { open = false; onClosed("closed $code $reason") }
            }
            override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) {
                open = false
                onClosed("${t.javaClass.simpleName}: ${t.message}")
            }
        })

    val isOpen: Boolean get() = open

    fun send(text: String): Boolean = open && ws.send(text)

    fun close() {
        open = false
        ws.cancel()
    }
}
