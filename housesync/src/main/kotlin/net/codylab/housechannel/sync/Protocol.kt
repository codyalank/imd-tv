package net.codylab.housechannel.sync

import org.json.JSONException
import org.json.JSONObject

/** Server → client messages on /ws/events. */
sealed interface RelayEvent {
    /** [variants]: a movie's pictures ("4k", "1080"); empty for TV channels and music. */
    data class Switch(val channel: String, val generation: Int, val logoUrl: String?,
                      val music: Boolean = false, val variants: List<String> = emptyList()) : RelayEvent
    data object Stop : RelayEvent
    /** [variant]: which movie picture the relay wants this room to play. */
    data class Room(val roomId: String, val name: String, val offsetMs: Double,
                    val variant: String? = null) : RelayEvent
    /** [targetMs] null = house delay unknown (just after a switch). */
    data class Delay(val targetMs: Double?) : RelayEvent
    data class Error(val code: String, val detail: String) : RelayEvent
    /** The movie/episode state; [info] null once the house leaves the movie. */
    data class Vod(val info: VodInfo?) : RelayEvent
    data class Unknown(val type: String) : RelayEvent
}

/** What a TV shows for a movie: Paused, "Up next", the next-episode countdown. */
data class VodInfo(
    val paused: Boolean,
    val title: String,
    val positionS: Double,
    val durationS: Double?,
    val nextUp: NextUp?,
) {
    /** [countdownUntilMs]: wall-clock ms the next episode starts (null = no countdown);
     *  [needsPick]: no stream like the last one, the house waits for a pick on the controller. */
    data class NextUp(val title: String?, val season: Int?, val episode: Int?,
                      val countdownUntilMs: Double?, val needsPick: Boolean) {
        /** "S1 E2 · Cat's in the Bag…" */
        val label: String get() {
            val se = listOfNotNull(season?.let { "S$it" }, episode?.let { "E$it" }).joinToString(" ")
            return listOfNotNull(se.ifEmpty { null }, title).joinToString(" · ")
        }
    }

    /** "1:21:03 of 2:16:18" */
    val progress: String get() {
        fun hms(s: Double): String {
            val t = s.coerceAtLeast(0.0).toInt()
            val h = t / 3600; val m = t % 3600 / 60; val sec = t % 60
            return if (h > 0) "%d:%02d:%02d".format(h, m, sec) else "%d:%02d".format(m, sec)
        }
        return durationS?.let { "${hms(positionS)} of ${hms(it)}" } ?: hms(positionS)
    }
}

/** [music]: the house is on music; the picture comes over HLS, the sound from snapclient. */
data class Channel(val name: String, val logoUrl: String?, val music: Boolean = false)

data class RelayStatus(
    val current: Channel?,
    val generation: Int,
    val ingestRunning: Boolean,
    val houseDelayMs: Double?,
    /** Where this room's snapclient connects (TCP 1704); null on relays without music. */
    val snapcastHost: String? = null,
    /** The playing movie's pictures; empty when a TV channel or music is on. */
    val variants: List<String> = emptyList(),
    /** The movie's state (paused, next up); null when no movie is on. */
    val vod: VodInfo? = null,
)

data class RoomRecord(val id: String, val name: String, val kind: String, val offsetMs: Double)

class ProtocolException(message: String) : Exception(message)

object Protocol {
    const val KIND = "android"

    fun hello(roomId: String, name: String, caps: Caps? = null): String {
        val o = JSONObject().put("type", "hello").put("room_id", roomId).put("name", name).put("kind", KIND)
        if (caps != null) o.put("caps", JSONObject().put("max_height", caps.maxHeight).put("hdr", caps.hdr)
            .put("hevc", caps.hevc))
        return o.toString()
    }

    /** What the TV can show, so the relay can hand it the 4K HDR or the 1080p movie picture. */
    data class Caps(val maxHeight: Int, val hdr: Boolean, val hevc: Boolean)

    /** This room's picture when the movie has it, else the movie's last (1080p) one; the master
     *  (which every TV channel uses) when no movie is on. */
    fun playlistPath(variants: List<String>, preferred: String?): String {
        val last = variants.lastOrNull() ?: return "/hls/live.m3u8"
        return "/hls/v_${preferred?.takeIf { it in variants } ?: last}.m3u8"
    }

    private fun org.json.JSONArray?.strings(): List<String> =
        if (this == null) emptyList() else (0 until length()).map { getString(it) }

    fun report(syncErrMs: Double, latencyMs: Double, rate: Double): String =
        JSONObject().put("type", "report").put("sync_err_ms", syncErrMs)
            .put("latency_ms", latencyMs).put("rate", rate).toString()

    fun timeRequest(t0Ms: Double): String = JSONObject().put("t0", t0Ms).toString()

    /** @return (t0, server) or null if the frame isn't a time reply. */
    fun parseTimeReply(text: String): Pair<Double, Double>? = try {
        val o = JSONObject(text)
        if (o.isNull("t0") || o.isNull("server")) null else o.getDouble("t0") to o.getDouble("server")
    } catch (e: JSONException) {
        null
    }

    /** null for non-JSON frames (the relay never sends those, but don't crash on them). */
    fun parseEvent(text: String): RelayEvent? {
        val o = try {
            JSONObject(text)
        } catch (e: JSONException) {
            return null
        }
        return try {
            when (val type = o.optString("type")) {
                "switch" -> RelayEvent.Switch(
                    channel = o.getString("channel"),
                    generation = o.getInt("generation"),
                    logoUrl = o.optStringOrNull("logo_url"),
                    music = o.optBoolean("music", false),
                    variants = o.optJSONArray("variants").strings(),
                )
                "stop" -> RelayEvent.Stop
                "room" -> RelayEvent.Room(o.getString("room_id"), o.getString("name"), o.getDouble("offset_ms"),
                                          o.optStringOrNull("variant"))
                "delay" -> RelayEvent.Delay(if (o.isNull("target_ms")) null else o.getDouble("target_ms"))
                "error" -> RelayEvent.Error(o.optString("error"), o.optString("detail"))
                "vod" -> RelayEvent.Vod(vodInfo(o))
                else -> RelayEvent.Unknown(type)
            }
        } catch (e: JSONException) {
            throw ProtocolException("bad event ${text.take(200)}: ${e.message}")
        }
    }

    fun parseStatus(text: String): RelayStatus = try {
        val o = JSONObject(text)
        val cur = o.optJSONObject("current")
        RelayStatus(
            current = cur?.let { Channel(it.getString("name"), it.optStringOrNull("logo_url"), it.optBoolean("music", false)) },
            generation = o.optInt("generation", 0),
            ingestRunning = o.optBoolean("ingest_running", false),
            houseDelayMs = if (o.isNull("house_delay_ms")) null else o.getDouble("house_delay_ms"),
            snapcastHost = o.optJSONObject("snapcast")?.optStringOrNull("host"),
            variants = o.optJSONObject("vod")?.takeIf { it.optBoolean("active", false) }
                ?.optJSONArray("variants").strings(),
            vod = vodInfo(o.optJSONObject("vod")),
        )
    } catch (e: JSONException) {
        throw ProtocolException("bad status: ${e.message}")
    }

    fun parseRoom(text: String): RoomRecord = try {
        val o = JSONObject(text)
        RoomRecord(o.getString("id"), o.getString("name"), o.getString("kind"), o.getDouble("offset_ms"))
    } catch (e: JSONException) {
        throw ProtocolException("bad room: ${e.message}")
    }

    /** Relay error body {"error": code, "detail": text}; null if it isn't one. */
    fun parseError(text: String): Pair<String, String>? = try {
        val o = JSONObject(text)
        if (o.has("error")) o.optString("error") to o.optString("detail", o.optString("error")) else null
    } catch (e: JSONException) {
        null
    }

    /** A relay vod object ({"active", "paused", "title", "next_up", …}) → VodInfo; null when inactive. */
    fun vodInfo(o: JSONObject?): VodInfo? {
        if (o == null || !o.optBoolean("active", false)) return null
        val up = o.optJSONObject("next_up")?.let {
            VodInfo.NextUp(it.optStringOrNull("title"), it.optIntOrNull("s"), it.optIntOrNull("e"),
                           it.optDoubleOrNull("countdown_until_ms"), it.optBoolean("needs_pick", false))
        }
        var title = o.optStringOrNull("title") ?: ""
        val show = o.optStringOrNull("show_title"); val s = o.optIntOrNull("s"); val e = o.optIntOrNull("e")
        if (show != null && s != null && e != null) {
            title = "$show · S$s E$e" + (o.optStringOrNull("episode_title")?.let { " · $it" } ?: "")
        }
        return VodInfo(o.optBoolean("paused", false), title, o.optDoubleOrNull("position_s") ?: 0.0,
                       o.optDoubleOrNull("duration_s"), up)
    }

    private fun JSONObject.optDoubleOrNull(key: String): Double? =
        if (!has(key) || isNull(key)) null else optDouble(key).takeUnless { it.isNaN() }

    private fun JSONObject.optIntOrNull(key: String): Int? = optDoubleOrNull(key)?.toInt()

    private fun JSONObject.optStringOrNull(key: String): String? =
        if (isNull(key)) null else optString(key).ifEmpty { null }
}
