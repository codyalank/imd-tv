package org.imdtv.iptvtv.house

import android.content.Context
import android.os.SystemClock
import android.util.Log
import androidx.annotation.OptIn
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.MimeTypes
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.Timeline
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.okhttp.OkHttpDataSource
import androidx.media3.exoplayer.DefaultRenderersFactory
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import androidx.media3.exoplayer.util.EventLogger
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import net.codylab.housechannel.sync.Backoff
import net.codylab.housechannel.sync.Channel
import net.codylab.housechannel.sync.ClockMath
import net.codylab.housechannel.sync.Correction
import net.codylab.housechannel.sync.Protocol
import net.codylab.housechannel.sync.ProtocolException
import net.codylab.housechannel.sync.RateGovernor
import net.codylab.housechannel.sync.RelayEvent
import net.codylab.housechannel.sync.RelayStatus
import net.codylab.housechannel.sync.SeekLead
import net.codylab.housechannel.sync.StallDetector
import net.codylab.housechannel.sync.SyncController
import net.codylab.housechannel.sync.VodInfo
import okhttp3.OkHttpClient
import java.util.concurrent.TimeUnit
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.roundToInt

/** What the House screen draws. Every field is a snapshot taken on the main thread. */
data class HouseUi(
    /** Big centred box when no picture is showing: (title, detail, spinner). null = video is rendering. */
    val state: Triple<String, String, Boolean>? = Triple("Connecting…", "", true),
    val channel: Channel? = null,
    /** "Now on the house" banner after a switch (or the next-episode countdown). */
    val banner: String? = null,
    val vod: VodInfo? = null,
    val syncErrMs: Double? = null,
    val offsetMs: Double = 0.0,
    val infoRows: List<Pair<String, String>> = emptyList(),
    val connected: Boolean = false,
)

/**
 * One House Channel room: joins the relay, plays the house HLS in its own ExoPlayer and holds it on the house
 * timeline. Ported from the House Channel Android TV app's MainActivity (same sync rules: PDT + WS clock + house
 * delay + room offset, PI rate control, snap-with-learned-lead after loads/rebuffers), minus its Views.
 *
 * Deliberately separate from IMD's PlayerManager: that player's audio-sync sink shifts the clock, its live speed
 * control and retry/reload logic would fight the sync loop, and it uses Media3's software time-stretch, which froze
 * the clock on weak TVs. Create on the main thread; [start]/[stop] follow the screen's lifecycle.
 */
@OptIn(UnstableApi::class)
class HouseSession(private val context: Context, val prefs: HousePrefs) {

    var ui by mutableStateOf(HouseUi())
        private set
    /** The player the screen attaches its PlayerView to (null while stopped). */
    var player by mutableStateOf<ExoPlayer?>(null)
        private set
    var client: RelayClient? = null
        private set

    private val http = OkHttpClient.Builder()
        .connectTimeout(5, TimeUnit.SECONDS)
        .readTimeout(15, TimeUnit.SECONDS)
        .pingInterval(20, TimeUnit.SECONDS)
        .build()

    private var scope: CoroutineScope? = null
    private var events: EventsConnection? = null
    private var loadJob: Job? = null
    private var bannerJob: Job? = null
    private var countdownJob: Job? = null
    private val snap = SnapClient(context.applicationContext)
    private var snapHost: String? = null

    private var channel: Channel? = null
    private var generation = -1
    private var movieVariants: List<String> = emptyList()
    private var roomVariant: String? = null
    private var vod: VodInfo? = null
    private var houseDelayMs: Double? = null
    private var offsetMs = 0.0
    private var clockOffsetMs: Double? = null
    private var clockRttMs: Double? = null
    private var clockAtMono = 0.0
    private var relayReachable = false
    private var relayDetail = ""
    private var connecting: Pair<String, String>? = "Connecting…" to ""
    private var eventsUp = false
    private var streamWanted = false
    private var lastSync: DoubleArray? = null      // err, latency, rate
    private var lastError: String? = null
    private var lastReloadAt = 0L
    private var lastSeekAt = 0L
    private var needsSnap = true
    private var seekInFlight = false
    private var checkResidual = false
    private var snapsInARow = 0
    private var targetAtSeek: Double? = null
    private val seekLead = SeekLead()
    private val governor = RateGovernor()
    private var lastTickPos = Long.MIN_VALUE
    private val stall = StallDetector()
    private val tlWindow = Timeline.Window()
    private var banner: String? = null

    val running: Boolean get() = scope != null

    // ================= session =================

    fun start() {
        if (scope != null) return
        val s = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
        scope = s
        s.launch {
            val c = resolveServer()
            client = c
            buildPlayer()
            launch { clockLoop(c) }
            launch { eventsLoop(c) }
            launch { statusLoop(c) }
            launch { tickLoop() }
            launch { reportLoop() }
        }
    }

    fun stop() {
        snap.stop()
        scope?.cancel(); scope = null
        loadJob = null; bannerJob = null; countdownJob = null
        events?.close(); events = null
        player?.release(); player = null
        client = null
        channel = null
        generation = -1
        streamWanted = false
        lastSync = null
        eventsUp = false
        relayReachable = false
        connecting = "Connecting…" to ""
        publish()
    }

    fun restart() { stop(); start() }

    private suspend fun resolveServer(): RelayClient {
        val backoff = Backoff()
        while (true) {
            val override = prefs.serverOverride
            val candidates = mutableListOf<String>()
            if (override != null) candidates += override
            else {
                connecting = "Looking for House Channel…" to "mDNS _housechannel._tcp"; publish()
                Discovery.find(context)?.let { candidates += it }
            }
            for (url in candidates) {
                connecting = "Connecting…" to url; publish()
                val c = RelayClient(url, http)
                try {
                    val st = c.status()
                    relayReachable = true
                    connecting = null
                    client = c
                    applyStatus(st)
                    Log.i(TAG, "relay at $url")
                    return c
                } catch (e: RelayError) {
                    relayDetail = "$url: ${e.code} ${e.message}"
                    Log.w(TAG, "relay probe failed: $relayDetail")
                } catch (e: ProtocolException) {
                    relayDetail = "$url: ${e.message}"
                    Log.e(TAG, "relay probe returned garbage", e)
                }
            }
            if (candidates.isEmpty()) relayDetail = "No relay found on this network. Set its address in House settings (▼ ▼)."
            relayReachable = false
            val d = backoff.nextDelayMs()
            connecting = "Can't reach House Channel" to "$relayDetail\nRetrying in ${d / 1000} s"; publish()
            delay(d)
        }
    }

    // ================= player =================

    private fun buildPlayer() {
        // Platform AudioTrack speed, not Media3's software time-stretch: on the Hisense (MediaTek) Sonic underran
        // at 0.95-1.05x, froze the clock and forced seeks.
        val renderers = DefaultRenderersFactory(context).setEnableAudioTrackPlaybackParams(!prefs.softwareSpeed)
        val p = ExoPlayer.Builder(context, renderers)
            .setMediaSourceFactory(DefaultMediaSourceFactory(OkHttpDataSource.Factory(http)))
            .build()
        p.setAudioAttributes(
            AudioAttributes.Builder().setUsage(C.USAGE_MEDIA).setContentType(C.AUDIO_CONTENT_TYPE_MOVIE).build(),
            true,
        )
        if (org.imdtv.iptvtv.BuildConfig.DEBUG) p.addAnalyticsListener(EventLogger("HousePlayer"))
        p.addListener(object : Player.Listener {
            override fun onIsPlayingChanged(isPlaying: Boolean) = publish()
            override fun onPlaybackStateChanged(state: Int) {
                if (state == Player.STATE_BUFFERING && !seekInFlight) needsSnap = true
                if (state == Player.STATE_READY) seekInFlight = false
                publish()
            }
            override fun onPlayerError(error: PlaybackException) {
                lastError = "${error.errorCodeName}: ${error.message}"
                Log.e(TAG, "player error", error)
                if (error.errorCode == PlaybackException.ERROR_CODE_BEHIND_LIVE_WINDOW) {
                    p.seekToDefaultPosition()
                    p.prepare()
                } else {
                    scope?.launch { delay(2_000); if (streamWanted) reload("player error") }
                }
                publish()
            }
        })
        player = p
        if (streamWanted) loadStream()
    }

    private fun mediaItem(c: RelayClient): MediaItem = MediaItem.Builder()
        .setUri(c.playlistUrl)
        .setMimeType(MimeTypes.APPLICATION_M3U8)
        // The sync loop owns playback speed; stop ExoPlayer's live speed control fighting it.
        .setLiveConfiguration(MediaItem.LiveConfiguration.Builder().setMinPlaybackSpeed(1f).setMaxPlaybackSpeed(1f).build())
        .build()

    private fun loadStream() {
        streamWanted = true
        val c = client ?: return
        val p = player ?: return
        val s = scope ?: return
        loadJob?.cancel()
        loadJob = s.launch {
            publish()
            var waited = 0
            while (!c.playlistReady() && waited < 60) { delay(500); waited++ }
            if (waited >= 60) Log.w(TAG, "playlist still not ready after 30 s; loading anyway")
            p.setPlaybackSpeed(1f)
            needsSnap = true
            governor.reset(keepDrift = false)      // new ingest: the channel's drift is unknown again
            snapsInARow = 0
            seekInFlight = false
            p.setMediaItem(mediaItem(c))
            p.prepare()
            p.playWhenReady = true
            stall.reset(SystemClock.elapsedRealtime())
            publish()
        }
    }

    private fun stopStream() {
        streamWanted = false
        loadJob?.cancel()
        player?.run { stop(); clearMediaItems() }
        lastSync = null
    }

    private fun reload(why: String) {
        val now = SystemClock.elapsedRealtime()
        if (now - lastReloadAt < 3_000) return
        lastReloadAt = now
        Log.w(TAG, "rebuilding player item: $why")
        loadStream()
    }

    /** Wall-clock (PDT) time of the frame playing now, or null if the playlist has no PDT yet. */
    private fun playedWallClockMs(p: ExoPlayer): Double? {
        val tl = p.currentTimeline
        if (tl.isEmpty) return null
        tl.getWindow(p.currentMediaItemIndex, tlWindow)
        if (tlWindow.windowStartTimeMs == C.TIME_UNSET) return null
        return (tlWindow.windowStartTimeMs + p.currentPosition).toDouble()
    }

    private fun serverNowMs(): Double? = clockOffsetMs?.let { monoMs() + it }

    // ================= loops =================

    private suspend fun clockLoop(c: RelayClient) {
        var n = ClockMath.STARTUP_SAMPLES
        while (true) {
            val s = withContext(Dispatchers.IO) { c.syncClock(n) }
            if (s != null) {
                clockOffsetMs = s.offsetMs
                clockRttMs = s.rttMs
                clockAtMono = monoMs()
                n = ClockMath.RESYNC_SAMPLES
                delay(ClockMath.RESYNC_INTERVAL_MS)
            } else {
                Log.w(TAG, "clock sync failed; ${if (clockOffsetMs == null) "playing unsynced" else "keeping last offset"}")
                delay(5_000)
            }
        }
    }

    private suspend fun eventsLoop(c: RelayClient) {
        val backoff = Backoff()
        val main = android.os.Handler(android.os.Looper.getMainLooper())
        while (true) {
            val closed = CompletableDeferred<String>()
            val conn = EventsConnection(
                c,
                helloJson = { Protocol.hello(prefs.roomId, prefs.roomName ?: "TV", displayCaps()) },
                onOpen = { main.post { eventsUp = true; backoff.reset() } },
                onText = { text -> Protocol.parseEvent(text)?.let { ev -> main.post { if (scope != null) onEvent(ev) } } },
                onClosed = { why -> closed.complete(why) },
            )
            events = conn
            try {
                Log.w(TAG, "events socket closed: ${closed.await()}")
            } finally {
                conn.close()
                if (events === conn) events = null
                eventsUp = false
            }
            delay(backoff.nextDelayMs())
        }
    }

    private suspend fun statusLoop(c: RelayClient) {
        while (true) {
            delay(if (channel == null || !relayReachable) 5_000 else 10_000)
            try {
                val st = c.status()
                relayReachable = true
                applyStatus(st)
            } catch (e: RelayError) {
                relayReachable = false
                relayDetail = "${e.code}: ${e.message}"
                Log.w(TAG, "status poll failed: $relayDetail")
                publish()
            } catch (e: ProtocolException) {
                Log.e(TAG, "status poll returned garbage", e)
            }
        }
    }

    private suspend fun tickLoop() {
        while (true) {
            delay(SyncController.TICK_MS)
            tick()
        }
    }

    private suspend fun reportLoop() {
        while (true) {
            delay(2_000)
            val e = events ?: continue
            val s = lastSync
            if (s != null) e.send(Protocol.report(s[0], s[1], s[2])) else e.send("ping")
        }
    }

    // ================= sync =================

    private fun tick() {
        val p = player ?: return
        val now = SystemClock.elapsedRealtime()
        if (streamWanted && loadJob?.isActive != true &&
            stall.update(now, p.currentPosition, p.playWhenReady)) {
            lastError = "stalled > 10 s"
            reload("stalled")
            stall.reset(now)
        }
        val serverNow = serverNowMs()
        val played = playedWallClockMs(p)
        val hd = houseDelayMs
        if (p.isPlaying && serverNow != null && played != null && hd != null) {
            val latency = SyncController.latencyMs(serverNow, played)
            val err = SyncController.errMs(latency, hd, offsetMs)
            val pos = p.currentPosition
            val advanced = pos != lastTickPos            // some TVs freeze the reading after a speed change
            lastTickPos = pos
            val correction = governor.update(err, advanced, now)
            val m = governor.medianErrMs
            if (checkResidual && m != null) {
                checkResidual = false
                // only learn from seeks whose target held; a moving target isn't rebuffer time
                if (targetAtSeek == hd + offsetMs && abs(m) < 1_500) seekLead.observe(m)
                if (abs(m) > SyncController.SNAP_MS && snapsInARow < 3) needsSnap = true else snapsInARow = 0
            }
            if (needsSnap && m != null && now - lastSeekAt > 1_500) {
                // Rejoin the house in one exact jump instead of drifting back at 1.0x-1.05x.
                needsSnap = false
                if (abs(m) > SyncController.SNAP_MS) {
                    snapsInARow++
                    Log.i(TAG, "snap to house target: err ${m.roundToInt()} ms, lead ${seekLead.leadMs.roundToInt()} ms")
                    seekBy(p, m, now)
                    lastSync = doubleArrayOf(m, latency, 1.0)
                    publish()
                    return
                }
                snapsInARow = 0
            }
            when (correction) {
                is Correction.Rate -> if (p.playbackParameters.speed != correction.rate) p.setPlaybackSpeed(correction.rate)
                is Correction.Seek -> if (now - lastSeekAt > 3_000) {
                    Log.i(TAG, "seek: sustained err ${correction.byMs} ms")
                    seekBy(p, correction.byMs.toDouble(), now)
                }
                null -> {}
            }
            lastSync = doubleArrayOf(m ?: err, latency, p.playbackParameters.speed.toDouble())
        } else {
            if (lastSync != null) Log.d(TAG, "sync paused: ${syncBlocker()}")
            lastSync = null
            if (hd == null && p.playbackParameters.speed != 1f) {
                p.setPlaybackSpeed(1f)
                governor.reset(keepDrift = false)
            }
        }
        publish()
    }

    private fun seekBy(p: ExoPlayer, errMs: Double, now: Long) {
        lastSeekAt = now
        seekInFlight = true
        checkResidual = true
        targetAtSeek = houseDelayMs?.let { it + offsetMs }
        governor.reset()
        p.setPlaybackSpeed(1f)
        p.seekTo(max(0L, p.currentPosition + seekLead.jumpMs(errMs)))
        stall.reset(now)
    }

    // ================= relay state =================

    /** What this TV can show: its biggest display mode, HDR10, and a 4K HEVC Main10 decoder. */
    private fun displayCaps(): Protocol.Caps {
        val d = (context.getSystemService(Context.DISPLAY_SERVICE) as android.hardware.display.DisplayManager)
            .getDisplay(android.view.Display.DEFAULT_DISPLAY)
        val h = d?.supportedModes?.maxOfOrNull { minOf(it.physicalWidth, it.physicalHeight) } ?: 1080
        @Suppress("DEPRECATION")
        val hdr = d?.hdrCapabilities?.supportedHdrTypes?.contains(android.view.Display.HdrCapabilities.HDR_TYPE_HDR10) == true
        val hevc = try {
            android.media.MediaCodecList(android.media.MediaCodecList.REGULAR_CODECS).codecInfos.any { ci ->
                !ci.isEncoder && ci.supportedTypes.any { it.equals("video/hevc", true) } &&
                    ci.getCapabilitiesForType("video/hevc").let { cap ->
                        cap.profileLevels.any { it.profile == android.media.MediaCodecInfo.CodecProfileLevel.HEVCProfileMain10 } &&
                            cap.videoCapabilities?.isSizeSupported(3840, 2160) == true
                    }
            }
        } catch (e: Exception) { Log.w(TAG, "codec query failed: $e"); false }
        return Protocol.Caps(h, hdr, hevc).also { Log.i(TAG, "display caps: $it") }
    }

    /** Paused: drop the stream (the relay stopped ffmpeg; reloading would only spin). Next episode: a countdown. */
    private fun applyVod(info: VodInfo?) {
        vod = info
        if (info?.paused == true && streamWanted) {
            Log.i(TAG, "movie paused at ${info.progress}")
            stopStream()
        }
        val up = info?.nextUp
        val until = up?.countdownUntilMs
        if (up != null && until != null && !up.needsPick) {
            if (countdownJob?.isActive == true) return
            countdownJob = scope?.launch {
                while (true) {
                    val left = kotlin.math.ceil((until - System.currentTimeMillis()) / 1000.0).toInt()
                    if (left <= 0) break
                    bannerJob?.cancel()
                    banner = "Next: ${up.label} in $left s"
                    publish()
                    delay(500)
                }
                banner = null; publish()
            }
        } else if (countdownJob != null) {
            countdownJob?.cancel()
            countdownJob = null
            banner = null
        }
    }

    private fun applyStatus(st: RelayStatus) {
        houseDelayMs = st.houseDelayMs
        movieVariants = st.variants
        val path = Protocol.playlistPath(st.variants, roomVariant)
        val pathChanged = client?.let { c -> (c.playlistPath != path).also { if (it) c.playlistPath = path } } ?: false
        snapHost = st.snapcastHost
        applyVod(st.vod)
        val cur = st.current
        if (cur != null && vod?.paused == true) {
            channel = cur
            generation = st.generation
        } else if (cur == null) {
            if (channel != null || streamWanted) Log.i(TAG, "house channel is off")
            channel = null
            if (streamWanted) stopStream()
        } else {
            val changed = st.generation != generation || channel?.name != cur.name || pathChanged
            channel = cur
            if (changed || !streamWanted) {
                generation = st.generation
                loadStream()
            }
        }
        updateMusic()
        publish()
    }

    /** Music: sound from snapclient (synced to the ms by Snapcast), picture from the muted HLS. */
    private fun updateMusic() {
        val host = snapHost
        if (channel?.music == true && host != null) {
            snap.start(host, prefs.roomId)
            player?.volume = 0f
        } else {
            snap.stop()
            player?.volume = 1f
        }
    }

    private fun onEvent(ev: RelayEvent) {
        when (ev) {
            is RelayEvent.Switch -> if (ev.generation != generation) {
                movieVariants = ev.variants
                client?.playlistPath = Protocol.playlistPath(ev.variants, roomVariant)
                generation = ev.generation
                channel = Channel(ev.channel, ev.logoUrl, ev.music)
                showBanner(ev.channel)
                loadStream()
                updateMusic()
            }
            RelayEvent.Stop -> {
                applyVod(null)
                channel = null
                stopStream()
                updateMusic()
            }
            is RelayEvent.Room -> if (ev.roomId == prefs.roomId) {
                offsetMs = ev.offsetMs
                if (ev.variant != roomVariant) {
                    roomVariant = ev.variant
                    val path = Protocol.playlistPath(movieVariants, ev.variant)
                    val c = client
                    if (c != null && path != c.playlistPath && streamWanted) {
                        Log.i(TAG, "room picture now ${ev.variant}: $path")
                        c.playlistPath = path
                        loadStream()
                    }
                }
                if (ev.name != prefs.roomName) prefs.roomName = ev.name
            }
            is RelayEvent.Delay -> {
                val old = houseDelayMs
                val new = ev.targetMs
                // big moves (first target after a switch) jump once; small bumps ride the rate loop
                if (new != null && (old == null || abs(new - old) > SyncController.SEEK_MS)) needsSnap = true
                houseDelayMs = ev.targetMs
            }
            is RelayEvent.Error -> {
                lastError = "relay: ${ev.code}: ${ev.detail}"
                Log.e(TAG, lastError!!)
            }
            is RelayEvent.Vod -> applyVod(ev.info)
            is RelayEvent.Unknown -> Log.d(TAG, "ignoring event type ${ev.type}")
        }
        publish()
    }

    private fun showBanner(text: String) {
        banner = text
        bannerJob?.cancel()
        bannerJob = scope?.launch { delay(4_000); banner = null; publish() }
    }

    // ================= controller =================

    /** Runs a relay call for the remote; a failure shows as the last error instead of being swallowed. */
    fun command(what: String, block: suspend (RelayClient) -> Unit) {
        val c = client ?: return
        scope?.launch {
            try {
                block(c)
            } catch (e: RelayError) {
                lastError = "$what: ${e.code}: ${e.message}"
                Log.e(TAG, lastError!!)
                showBanner("$what failed: ${e.message}")
            } catch (e: ProtocolException) {
                lastError = "$what: ${e.message}"
                Log.e(TAG, "$what reply unreadable", e)
            }
            publish()
        }
    }

    fun bumpOffset(deltaMs: Double) = command("offset") { c ->
        offsetMs = c.patchRoom(prefs.roomId, offsetMs = offsetMs + deltaMs).offsetMs
    }

    /**
     * Put [url] on the whole house, from anywhere in the app (House needn't be open). Uses the running session's relay,
     * else the saved server, else mDNS. @return null on success, else why it failed.
     */
    suspend fun sendToHouse(name: String, url: String): String? {
        val c = client ?: (prefs.serverOverride ?: Discovery.find(context))?.let { RelayClient(it, http) }
            ?: return "no relay set (House settings › server)"
        return try {
            c.switchHouseTo(name, url); null
        } catch (e: RelayError) {
            Log.e(TAG, "send to house failed: ${e.code}: ${e.message}")
            "${e.code}: ${e.message}"
        } catch (e: ProtocolException) {
            Log.e(TAG, "send to house: bad reply", e)
            e.message
        }
    }

    /** A relay to call from outside House (the running session's, else the saved server, else mDNS). */
    suspend fun relayClient(): RelayClient? = client ?: (prefs.serverOverride ?: Discovery.find(context))?.let { RelayClient(it, http) }

    /** "Play everywhere": [url] (a direct link, login filled in) as the house movie from [positionS]. null = ok, else why not. */
    suspend fun sendMovieToHouse(url: String, type: String, id: String?, title: String, positionS: Double): String? {
        val c = client ?: (prefs.serverOverride ?: Discovery.find(context))?.let { RelayClient(it, http) }
            ?: return "no relay set (House settings › server)"
        return try {
            c.playUrl(url, type, id, title, positionS); null
        } catch (e: RelayError) {
            Log.e(TAG, "play everywhere failed: ${e.code}: ${e.message}")
            e.message ?: e.code
        } catch (e: ProtocolException) {
            Log.e(TAG, "play everywhere: bad reply", e)
            e.message
        }
    }

    fun rename(name: String) {
        prefs.roomName = name
        command("rename") { c -> c.patchRoom(prefs.roomId, name = name) }
    }

    /** Play/pause the house movie (no-op on a TV channel). */
    fun togglePause() {
        val v = vod ?: return
        command(if (v.paused) "resume" else "pause") { c -> c.vodControl(if (v.paused) "resume" else "pause") }
    }

    // ================= UI state =================

    private fun syncBlocker(): String = when {
        clockOffsetMs == null -> "Unsynced: no clock"
        houseDelayMs == null -> "waiting for house delay"
        player?.isPlaying != true -> "not playing"
        else -> "no PDT yet"
    }

    private fun signed(v: Double) = (if (v >= 0) "+" else "") + v.roundToInt()

    private fun stateName(s: Int?) = when (s) {
        Player.STATE_IDLE -> "idle"; Player.STATE_BUFFERING -> "buffering"
        Player.STATE_READY -> "ready"; Player.STATE_ENDED -> "ended"; else -> "—"
    }

    /** Never black-screen: whenever video isn't rendering, say why. */
    private fun stateBox(): Triple<String, String, Boolean>? {
        connecting?.let { (t, d) -> return Triple(t, d, true) }
        val p = player
        val rendering = p != null && p.playbackState == Player.STATE_READY && streamWanted
        return when {
            rendering -> null
            !relayReachable -> Triple("Can't reach House Channel", relayDetail, true)
            vod?.paused == true -> vod!!.let { v ->
                val up = v.nextUp
                if (up != null && up.needsPick) Triple("Up next: ${up.label}", "Pick a stream on the controller", false)
                else Triple("Paused", "${v.title} · ${v.progress}", false)
            }
            channel == null -> Triple("House Channel is off", "Press OK to pick a channel for the house", false)
            else -> Triple("Starting ${channel?.name}…", lastError ?: "", true)
        }
    }

    private fun publish() {
        val p = player
        val s = lastSync
        val rows = mutableListOf<Pair<String, String>>()
        if (s == null) rows += "Sync" to syncBlocker() else rows += "Rate" to "%.3f×".format(s[2])
        rows += "House delay" to (houseDelayMs?.let { "%.2f s".format(it / 1000) } ?: "—")
        s?.let { rows += "Latency" to "%.2f s".format(it[1] / 1000) }
        rows += "Clock" to (clockOffsetMs?.let {
            "RTT %.1f ms · %d s ago".format(clockRttMs ?: 0.0, ((monoMs() - clockAtMono) / 1000).roundToInt())
        } ?: "unsynced")
        rows += "Relay" to "${if (relayReachable) "ok" else "unreachable"} · events ${if (eventsUp) "up" else "down"}"
        rows += "Server" to (client?.base?.removePrefix("https://")?.removePrefix("http://") ?: "—")
        rows += "Player" to "${stateName(p?.playbackState)}${if (p?.isPlaying == true) " · playing" else ""}"
        rows += "Picture" to (roomVariant ?: "auto")
        rows += "Room" to "${prefs.roomName ?: "?"} · ${prefs.roomId.take(8)}"
        lastError?.let { rows += "Last error" to it }
        ui = HouseUi(
            state = stateBox(),
            channel = channel,
            banner = banner,
            vod = vod,
            syncErrMs = s?.get(0),
            offsetMs = offsetMs,
            infoRows = rows,
            connected = client != null && relayReachable,
        )
    }

    fun signedMs(v: Double) = "${signed(v)} ms"
}
