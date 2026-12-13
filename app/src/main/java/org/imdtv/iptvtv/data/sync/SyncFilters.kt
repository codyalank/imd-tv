package org.imdtv.iptvtv.data.sync

/**
 * Dispatcharr hosts that followers must NEVER learn through sync.
 *
 * House TV talks to the relay (housechannel at 10.0.0.129:8000). The relay owns the whole-house channel list; it does
 * NOT need Dispatcharr credentials, and followers do not need a Dispatcharr playlist copied to them either. Cody keeps
 * Dispatcharr running on his controller box because he personally likes its curated list, but no follower needs it.
 *
 * Each TV logs into its own provider; "follower sync" is strictly about mirroring HOUSE STATE through the relay, not
 * about copying provider credentials between boxes.
 */
private val DISPATCHARR_HOSTS = setOf("dispatcharr.codylab.net", "10.0.0.208")

/** True when [url]'s host is one of Dispatcharr's; scheme/port/path/user-info agnostic. Pure JVM so tests don't need Robolectric. */
fun isDispatcharrUrl(url: String?): Boolean {
    val u = url?.trim().orEmpty()
    if (u.isEmpty()) return false
    val afterScheme = u.substringAfter("://", u)
    val authority = afterScheme.substringBefore('/').substringBefore('?').substringBefore('#')
    val hostPort = authority.substringAfter('@') // strip user-info if any
    val host = hostPort.substringBefore(':').lowercase()
    return host in DISPATCHARR_HOSTS
}

/**
 * Filter a master's snapshot for a follower: drop any playlist whose URL points at Dispatcharr, and drop every stored
 * login (followers never learn provider credentials from the master).
 *
 * The follower still reads house state (channel / VOD / room id) from the relay, which is the only synced thing a
 * follower needs. Existing Dispatcharr playlists already stored on a follower are left alone — only propagation is cut.
 */
fun stripForFollower(snapshot: SyncSnapshot): SyncSnapshot {
    val keepIdx = snapshot.backup.playlists.indices.filter { !isDispatcharrUrl(snapshot.backup.playlists[it].url) }
    val playlists = keepIdx.map { snapshot.backup.playlists[it] }
    val newActive = snapshot.active?.let { old -> keepIdx.indexOf(old).takeIf { it >= 0 } }
    return snapshot.copy(
        backup = snapshot.backup.copy(playlists = playlists),
        // No credentials cross boxes: every follower-synced playlist is logged in locally by the user.
        logins = playlists.map { null },
        active = newActive,
    )
}
