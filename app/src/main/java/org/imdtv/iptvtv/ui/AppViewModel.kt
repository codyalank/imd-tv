package org.imdtv.iptvtv.ui

import org.imdtv.iptvtv.data.source.uiText
import org.imdtv.iptvtv.R
import android.app.Application
import android.net.Uri
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.launch
import org.imdtv.iptvtv.IptvApp
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.stateIn
import org.imdtv.iptvtv.data.catalogue.displayName
import org.imdtv.iptvtv.data.catalogue.parseStripList
import org.imdtv.iptvtv.data.db.ChannelEntity
import org.imdtv.iptvtv.data.db.ProviderEntity
import org.imdtv.iptvtv.data.settings.AppSettings
import org.imdtv.iptvtv.data.db.ProviderType
import org.imdtv.iptvtv.data.model.StreamFormat
import org.imdtv.iptvtv.data.source.XtreamAuthException
import org.imdtv.iptvtv.ui.vod.VodItem
import org.imdtv.iptvtv.work.EpgRefreshWorker

sealed interface Screen {
    data object Loading : Screen
    /** Add a playlist, or edit [editId]. */
    data class Setup(val editId: Long? = null) : Screen
    data class Settings(val group: org.imdtv.iptvtv.ui.settings.SettingsGroup = org.imdtv.iptvtv.ui.settings.SettingsGroup.PLAYLISTS) : Screen
    data object Live : Screen
    data object Vod : Screen
    data object Search : Screen
    data class Detail(val item: VodItem) : Screen
    /** [recordingId]: a recording is playing; its position is saved on Back. */
    data class Player(val title: String, val live: Boolean, val recordingId: Long? = null) : Screen
    data object Recordings : Screen
    data object Sports : Screen
    data class SportsMatch(val game: org.imdtv.iptvtv.data.sports.Game) : Screen
    /** #65: up to four live channels at once (AppViewModel.multi). */
    data object MultiWatch : Screen
    /** House Channel: this TV as a synced room of the whole-house channel. */
    data object House : Screen
}

enum class RootBack { FOCUS_MENU, SHOW_HINT, EXIT }

/**
 * Back at a root screen: first press jumps to the top menu, the next shows the exit prompt, the one after exits.
 * With [confirmExit] off, Back at a root exits at once.
 */
fun rootBack(top: Screen, menuFocused: Boolean, hintShowing: Boolean, confirmExit: Boolean) = when {
    !confirmExit || (top != Screen.Live && top != Screen.Vod && top != Screen.Search && top != Screen.Recordings && top != Screen.Sports) -> RootBack.EXIT
    !menuFocused -> RootBack.FOCUS_MENU
    !hintShowing -> RootBack.SHOW_HINT
    else -> RootBack.EXIT
}

/** The screens at launch; the Player's title is filled in once the channel has loaded. */
fun startStack(hasProvider: Boolean, s: AppSettings, lastChannelExists: Boolean): List<Screen> = when {
    !hasProvider -> listOf(Screen.Setup())
    s.lastChannelOnStart && s.lastLiveChannelId != null && lastChannelExists -> listOf(Screen.Live, Screen.Player("", live = true))
    else -> listOf(Screen.Live)
}

data class FormState(val busy: Boolean = false, val error: String? = null, val result: String? = null, val progress: String? = null)

/** Navigation stack, provider setup form and the shared player. */
class AppViewModel(app: Application) : AndroidViewModel(app) {
    private val c = (app as IptvApp).container
    private fun str(@androidx.annotation.StringRes id: Int, vararg a: Any): String = getApplication<Application>().getString(id, *a)
    val player get() = c.playerManager

    val stack = MutableStateFlow<List<Screen>>(listOf(Screen.Loading))
    val tab = MutableStateFlow(Tab.LIVE)
    val form = MutableStateFlow(FormState())
    val settings: StateFlow<AppSettings> = c.settings.settings.stateIn(viewModelScope, SharingStarted.Eagerly, AppSettings())
    /** Set once at launch when the app opens full screen on the last channel; the activity hands it to LiveViewModel. */
    val startChannel = MutableStateFlow<ChannelEntity?>(null)
    private var hasProvider = false
    /** Set by the activity before the start stack is built (intent extra `house`, ADB provisioning). */
    @Volatile var houseRequested = false

    init {
        // EPG schedule follows the interval setting (re-enqueued with UPDATE when it changes).
        viewModelScope.launch {
            c.settings.settings.map { it.epgUpdateIntervalHours }.distinctUntilChanged()
                .collect { EpgRefreshWorker.schedule(getApplication(), it) }
        }
        viewModelScope.launch {
            c.settings.settings.map { it.playlistUpdateHours }.distinctUntilChanged()
                .collect { org.imdtv.iptvtv.work.CatalogueSyncWorker.schedule(getApplication(), it) }
        }
        viewModelScope.launch {
            // Off: still collapse a backlog of queued runs left by 0.5.1 and older.
            EpgRefreshWorker.runNow(getApplication(), automatic = true, backlogOnly = !c.settings.settings.first().epgUpdateOnStart)
        }
        viewModelScope.launch {
            val active = c.providerRepository.activeProviderId.first()
            hasProvider = active != null
            val s = c.settings.settings.first()
            // Must belong to the active playlist: the id may be left over from one since switched or deleted.
            val last = s.lastLiveChannelId?.let { c.db.channelDao().get(it) }?.takeIf { it.providerId == active }
            val start = startStack(hasProvider, s, last != null)
            if (start.last() is Screen.Player && last != null) {
                startChannel.value = last
                stack.value = listOf(Screen.Live, Screen.Player(last.displayName(org.imdtv.iptvtv.data.catalogue.channelStrip(c.db.providerDao().get(last.providerId)?.nameStrip, s.removeNameSymbols)), live = true))
            } else {
                stack.value = start
            }
            // House TV: open straight into House Channel (also on boot, with start-on-boot), or when ADB asked for it.
            if (c.housePrefs.openOnStart || houseRequested) openHouse()
        }
    }

    private fun push(s: Screen) { stack.value = stack.value + s }

    fun selectTab(t: Tab) {
        if (t == Tab.SETTINGS) { push(Screen.Settings()); return }
        // House plays its own stream: IMD's player stops, and Back returns to where the menu was.
        if (t == Tab.HOUSE) { player.stop(); if (stack.value.last() != Screen.House) push(Screen.House); return }
        if (t != Tab.LIVE) player.stop() // the live preview shouldn't keep playing behind Movies/Series
        tab.value = t
        stack.value = listOf(when (t) { Tab.LIVE -> Screen.Live; Tab.SEARCH -> Screen.Search; Tab.RECORDINGS -> Screen.Recordings; Tab.SPORTS -> Screen.Sports; else -> Screen.Vod })
    }

    fun addPlaylist() { form.value = FormState(); push(Screen.Setup()) }

    fun editPlaylist(id: Long) { form.value = FormState(); push(Screen.Setup(id)) }

    suspend fun provider(id: Long): ProviderEntity? = c.db.providerDao().get(id)

    fun open(item: VodItem) = push(Screen.Detail(item))

    /** Gamestation: an XMB Settings item opens Settings on that group. */
    fun openSettings(group: org.imdtv.iptvtv.ui.settings.SettingsGroup) = push(Screen.Settings(group))

    fun playFullScreen(title: String, live: Boolean) = push(Screen.Player(title, live))

    /** House Channel from anywhere (start option, ADB provisioning): over the guide, so Back lands on Live. */
    fun openHouse() {
        player.stop()
        if (stack.value.last() == Screen.House) return
        stack.value = stack.value + Screen.House
    }

    fun openMatch(g: org.imdtv.iptvtv.data.sports.Game) = push(Screen.SportsMatch(g))

    /** A finished (or stopped) recording, from where it was left. */
    fun playRecording(r: org.imdtv.iptvtv.recording.RecordingEntity) {
        val location = r.location ?: return
        player.playRecording(location, r.positionMs)
        push(Screen.Player(r.title, live = false, recordingId = r.id))
    }

    /** #65 Multi-Watch's channels, kept until the app closes so more can be added from the player menu or SportsHub. */
    val multi = MutableStateFlow<List<org.imdtv.iptvtv.data.db.ChannelEntity>>(emptyList())

    /** Adds [ch] (a fifth replaces the last) and opens Multi-Watch; the main player lets go of its stream until it closes. */
    fun addToMulti(ch: org.imdtv.iptvtv.data.db.ChannelEntity) {
        multi.value = withMulti(multi.value, ch)
        if (stack.value.last() != Screen.MultiWatch) { player.toBackground(); push(Screen.MultiWatch) }
    }

    fun removeFromMulti(ch: org.imdtv.iptvtv.data.db.ChannelEntity) {
        multi.value = multi.value.filter { it.id != ch.id }
        if (multi.value.isEmpty() && stack.value.last() == Screen.MultiWatch) back()
    }

    /** #65 "Add channel" on a tile: the guide opens, and the next channel picked for full screen joins Multi-Watch instead. */
    var pickingMulti = false
        private set

    fun pickForMulti() {
        if (stack.value.last() != Screen.MultiWatch) return
        player.forgetResume()
        pickingMulti = true
        selectTab(Tab.LIVE)
    }

    /** The guide's full-screen pick while [pickingMulti]: true when it was taken for Multi-Watch. */
    fun takeMultiPick(ch: org.imdtv.iptvtv.data.db.ChannelEntity): Boolean {
        if (!pickingMulti) return false
        pickingMulti = false
        addToMulti(ch)
        return true
    }

    /** Back in the guide while picking: back to Multi-Watch without adding. */
    fun cancelMultiPick(): Boolean {
        if (!pickingMulti) return false
        pickingMulti = false
        if (multi.value.isEmpty()) return false
        player.toBackground(); push(Screen.MultiWatch)
        return true
    }

    /** Leaves Multi-Watch without playing the stream it paused (a tile's channel goes full screen next). */
    fun leaveMulti() {
        if (stack.value.last() != Screen.MultiWatch) return
        player.forgetResume()
        stack.value = leftMulti(stack.value)
    }

    /** Returns false at a root screen, so the activity can finish. */
    fun back(): Boolean {
        val top = stack.value.last()
        if (stack.value.size == 1) return false
        // Live full screen returns to the guide with the same stream still in the preview.
        if (top is Screen.Player && top.recordingId != null) {
            val p = player.player
            val at = p.currentPosition.takeIf { p.duration <= 0 || it < p.duration - 30_000 } ?: 0 // watched to the end: start over next time
            viewModelScope.launch { c.recordings.setPosition(top.recordingId, at) }
        }
        if (top is Screen.Player && !top.live) player.stop()
        stack.value = stack.value.dropLast(1)
        if (top == Screen.MultiWatch) player.toForeground() // the stream it paused
        // A channel played from search: there is no preview to return to.
        if (top is Screen.Player && stack.value.last() == Screen.Search) player.stop()
        // Catch-up opened from live full screen: back to the live stream.
        if (top is Screen.Player && !top.live && (stack.value.last() as? Screen.Player)?.live == true) resumeLive()
        // Back from Settings on the first-run form: a restore there has added playlists, so go on to the guide (#37).
        if (top is Screen.Settings && stack.value == listOf(Screen.Setup())) viewModelScope.launch {
            if (c.providerRepository.activeProviderId.first() != null && stack.value == listOf(Screen.Setup())) done()
        }
        return true
    }

    /** Set by the activity: plays the live channel again (see [back]). */
    var resumeLive: () -> Unit = {}

    /** A blank [name] keeps the automatic one: the URL's host. */
    fun save(type: ProviderType, url: String, username: String, password: String, epgUrls: String, userAgent: String, editing: ProviderEntity? = null, name: String = "") {
        val trimmed = url.trim().trimEnd('/')
        if (Uri.parse(trimmed).host.isNullOrEmpty()) {
            form.value = FormState(error = str(R.string.set_b_enter_full_url))
            return
        }
        if (type == ProviderType.STALKER && !org.imdtv.iptvtv.data.source.isValidMac(username)) {
            form.value = FormState(error = str(R.string.set_b_enter_mac_pairs))
            return
        }
        form.value = FormState(busy = true)
        viewModelScope.launch {
            val login = username.trim().ifEmpty { null }?.let { if (type == ProviderType.STALKER) it.uppercase() else it }
            val pass = password.ifEmpty { null }
            val agent = userAgent.trim().ifEmpty { null }
            if (editing != null) { saveEdit(editing, editing.copy(name = name.trim().ifEmpty { Uri.parse(trimmed).host ?: editing.name }, url = trimmed, username = login, password = pass, userAgent = agent)); return@launch }
            val entity = ProviderEntity(
                name = name.trim().ifEmpty { Uri.parse(trimmed).host!! }, type = type, url = trimmed,
                username = login, password = pass,
                userAgent = agent, streamFormat = StreamFormat.TS,
                epgOverrideUrls = epgUrls.split('\n', ',', ' ').map { it.trim() }.filter { it.isNotEmpty() },
                lastSync = null,
            )
            var id: Long? = null
            try {
                id = c.providerRepository.add(entity)
                val r = c.providerRepository.syncNow(id) { step -> form.value = form.value.copy(progress = step) }
                c.providerRepository.setActive(id)
                hasProvider = true
                EpgRefreshWorker.runNow(getApplication())
                form.value = FormState(result = r.summary() + " " + str(R.string.set_b_guide_loading).trim())
            } catch (e: Exception) {
                // Don't leave a half-added provider behind; the user will retry with corrected details.
                id?.let { c.providerRepository.remove(it) }
                android.util.Log.w("AppViewModel", "Add ${type.name} playlist failed", e) // for Send logs on the form
                form.value = FormState(error = loadError(e))
            }
        }
    }

    /** Saves the edit and re-syncs with it; if the playlist no longer loads, the old details are put back. */
    private suspend fun saveEdit(old: ProviderEntity, new: ProviderEntity) {
        c.providerRepository.update(new)
        try {
            val r = c.providerRepository.syncNow(new.id) { step -> form.value = form.value.copy(progress = step) }
            c.epgMatcher.rematch(new.id)
            if (settings.value.epgUpdateOnPlaylistChange) EpgRefreshWorker.runNow(getApplication())
            form.value = FormState(result = r.summary())
        } catch (e: Exception) {
            c.providerRepository.update(old)
            android.util.Log.w("AppViewModel", "Edit ${new.type.name} playlist failed", e)
            form.value = FormState(error = loadError(e) + str(R.string.set_b_not_saved))
        }
    }

    private fun loadError(e: Exception) = when (e) {
        is XtreamAuthException -> str(R.string.set_b_login_failed, e.uiText(getApplication()) ?: "")
        is org.imdtv.iptvtv.data.source.StalkerException -> str(R.string.set_b_portal_login_failed, e.uiText(getApplication()) ?: "")
        else -> str(R.string.set_b_load_failed, e.uiText(getApplication()) ?: e::class.simpleName ?: "")
    }


    /** Deleting the active playlist restarts at Live on the next one, or at first-run setup if none is left. */
    fun deletePlaylist(id: Long) {
        viewModelScope.launch {
            val wasActive = c.providerRepository.activeProviderId.first() == id
            if (wasActive) player.stop()
            c.providerRepository.remove(id)
            c.logoPack.remove(id) // its unpacked pack folder
            c.logos.pruneCustom() // hand-picked logos of its channels
            hasProvider = c.providerRepository.activeProviderId.first() != null
            if (wasActive) {
                form.value = FormState() // first-run setup must not show the last add/edit result
                tab.value = Tab.LIVE
                stack.value = startStack(hasProvider, settings.value, lastChannelExists = false)
            }
        }
    }

    /** Switches the active playlist and restarts at its Live guide (the Live/VOD/search screens follow the active id). */
    fun usePlaylist(id: Long) {
        viewModelScope.launch {
            player.stop()
            c.providerRepository.setActive(id) // stays in Settings: the playlist page's switch shows it took
        }
    }

    fun done() { form.value = FormState(); tab.value = Tab.LIVE; stack.value = listOf(Screen.Live) }

}

/** Four tiles: more is beyond most TV boxes' video decoders. */
const val MULTI_MAX = 4

/** [ch] added to Multi-Watch's [list] once; a fifth replaces the last. */
internal fun withMulti(list: List<org.imdtv.iptvtv.data.db.ChannelEntity>, ch: org.imdtv.iptvtv.data.db.ChannelEntity) =
    if (list.any { it.id == ch.id }) list else (if (list.size >= MULTI_MAX) list.dropLast(1) else list) + ch

/** Multi-Watch closed for a tile's channel full screen: opened from live full screen, that goes too (Back = the guide, not a stale player). */
internal fun leftMulti(stack: List<Screen>): List<Screen> = stack.dropLast(1).let { s -> if ((s.last() as? Screen.Player)?.live == true && s.size > 1) s.dropLast(1) else s }
