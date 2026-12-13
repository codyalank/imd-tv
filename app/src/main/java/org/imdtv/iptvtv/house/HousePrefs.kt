package org.imdtv.iptvtv.house

import android.content.Context
import java.util.UUID

/**
 * This TV's House Channel identity and settings (same keys as the House Channel app's Prefs).
 * The room id is generated once and never changes; the relay keys the room's offset and picture on it.
 */
class HousePrefs(context: Context) {
    private val p = context.applicationContext.getSharedPreferences("housechannel", Context.MODE_PRIVATE)

    val roomId: String
        get() = p.getString(KEY_ROOM_ID, null) ?: UUID.randomUUID().toString().also {
            p.edit().putString(KEY_ROOM_ID, it).apply()
        }

    /** null until the first visit to House (or ADB provisioning) has named the room. */
    var roomName: String?
        get() = p.getString(KEY_ROOM_NAME, null)
        set(v) = p.edit().putString(KEY_ROOM_NAME, v).apply()

    /**
     * ADB provisioning, e.g. to take over a room from the House Channel app (keeps its offset and picture):
     * `am start -S -n net.codylab.housetv/org.imdtv.iptvtv.MainActivity --es room_id <uuid> --es room_name Bar --es server http://…`.
     * Room id and name only apply to an unnamed TV, so it can't hijack a configured room; the server always applies.
     */
    fun provision(roomId: String?, roomName: String?, server: String?): Boolean {
        var changed = false
        if (!server.isNullOrBlank()) { serverOverride = server; changed = true }
        if (this.roomName == null && !roomName.isNullOrBlank()) {
            p.edit().apply {
                if (!roomId.isNullOrBlank() && roomId.length <= 64) putString(KEY_ROOM_ID, roomId)
                putString(KEY_ROOM_NAME, roomName.trim().take(40))
            }.apply()
            changed = true
        }
        return changed
    }

    /**
     * Follower-only TV: no provider UI at all, House is the only tab. Forced on by provisioning
     * (`am start … --ez follower_only true`) for kids' TVs / Dad's house where no local provider is wanted. Even
     * without the override a box with zero playlists runs follower-only by itself — this pref only PINS it on.
     */
    var followerOnly: Boolean
        get() = p.getBoolean(KEY_FOLLOWER_ONLY, false)
        set(v) = p.edit().putBoolean(KEY_FOLLOWER_ONLY, v).apply()

    /** The relay's address; null = find it over mDNS (_housechannel._tcp). */
    var serverOverride: String?
        get() = p.getString(KEY_SERVER, null)?.ifBlank { null }
        set(v) = p.edit().putString(KEY_SERVER, v?.trim()?.trimEnd('/')?.ifBlank { null }).apply()

    /** Open straight into House when the app starts (and so on boot, with IMD's start-on-boot). */
    var openOnStart: Boolean
        get() = p.getBoolean(KEY_OPEN_ON_START, false)
        set(v) = p.edit().putBoolean(KEY_OPEN_ON_START, v).apply()

    /** Show House in the main menu. */
    var enabled: Boolean
        get() = p.getBoolean(KEY_ENABLED, true)
        set(v) = p.edit().putBoolean(KEY_ENABLED, v).apply()

    /** Debug/A-B: Media3 software time-stretch (Sonic) instead of the TV's AudioTrack speed. */
    val softwareSpeed: Boolean
        get() = p.getBoolean(KEY_SOFTWARE_SPEED, false)

    companion object {
        private const val KEY_ROOM_ID = "room_id"
        private const val KEY_ROOM_NAME = "room_name"
        private const val KEY_SERVER = "server"
        private const val KEY_OPEN_ON_START = "open_on_start"
        private const val KEY_ENABLED = "enabled"
        private const val KEY_FOLLOWER_ONLY = "follower_only"
        private const val KEY_SOFTWARE_SPEED = "software_speed"
    }
}
