package org.imdtv.iptvtv.house

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.focusable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalLifecycleOwner
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.media3.ui.AspectRatioFrameLayout
import androidx.media3.ui.PlayerView
import androidx.tv.material3.Text
import kotlinx.coroutines.delay
import org.imdtv.iptvtv.ui.FocusBox
import kotlin.math.abs

private val Panel = Color(0xE0101418)
private val Muted = Color(0xFF9AA4AE)
private val Green = Color(0xFF3FB950)
private val Amber = Color(0xFFE3B341)
private val Red = Color(0xFFF85149)

/**
 * House: this TV as a House Channel room, plus a small remote for the whole house.
 * OK = pick the house channel · ▼ = sync info (◀ ▶ nudge this room, ▼ again = settings) · ⏯ = pause the house movie ·
 * Back = close the panel, then leave House (the room goes offline; IMD's own media plays as usual).
 */
@androidx.annotation.OptIn(androidx.media3.common.util.UnstableApi::class)
@Composable
fun HouseScreen(session: HouseSession, onLeave: () -> Unit) {
    val context = LocalContext.current
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    var named by remember { mutableStateOf(session.prefs.roomName != null) }
    if (!named) LaunchedEffect(Unit) { askRoomName(context) { session.prefs.roomName = it; named = true } }
    // The room is online only while House is on screen and the app is in front.
    DisposableEffect(lifecycle, named) {
        if (!named) return@DisposableEffect onDispose {}
        val obs = LifecycleEventObserver { _, e ->
            if (e == Lifecycle.Event.ON_START) session.start()
            if (e == Lifecycle.Event.ON_STOP) session.stop()
        }
        lifecycle.addObserver(obs)
        if (lifecycle.currentState.isAtLeast(Lifecycle.State.STARTED)) session.start()
        onDispose { lifecycle.removeObserver(obs); session.stop() }
    }

    val ui = session.ui
    var listOpen by remember { mutableStateOf(false) }
    var infoOpen by remember { mutableStateOf(false) }
    var infoTouch by remember { mutableStateOf(0) }
    val rootFocus = remember { FocusRequester() }
    BackHandler(enabled = listOpen || infoOpen) { listOpen = false; infoOpen = false }
    LaunchedEffect(listOpen) { if (!listOpen) runCatching { rootFocus.requestFocus() } }
    LaunchedEffect(infoOpen, infoTouch) { if (infoOpen) { delay(15_000); infoOpen = false } }

    Box(
        Modifier.fillMaxSize().background(Color.Black)
            .onPreviewKeyEvent { e ->
                // Back closes an open panel here: Compose's focus system otherwise takes the first Back to clear the
                // list's focus, leaving the list open and unfocused (seen on the Fire Stick).
                if ((listOpen || infoOpen) && e.key == Key.Back) {
                    if (e.type == KeyEventType.KeyUp) { listOpen = false; infoOpen = false }
                    return@onPreviewKeyEvent true
                }
                if (listOpen) return@onPreviewKeyEvent false        // the list's own focus handles it
                val up = e.type == KeyEventType.KeyUp
                val down = e.type == KeyEventType.KeyDown
                if (infoOpen && down) infoTouch++
                when (e.key) {
                    // OK opens on key-up, so the same press can't also pick a channel in the list.
                    Key.DirectionCenter, Key.Enter, Key.NumPadEnter, Key.ChannelUp, Key.ChannelDown, Key.Guide ->
                        { if (up) { infoOpen = false; listOpen = true }; true }
                    Key.DirectionDown, Key.Info, Key.Menu -> {
                        if (down) { if (infoOpen) { infoOpen = false; showSettings(context, session) } else infoOpen = true }
                        true
                    }
                    Key.DirectionLeft -> { if (infoOpen && down) session.bumpOffset(-10.0); infoOpen }
                    Key.DirectionRight -> { if (infoOpen && down) session.bumpOffset(10.0); infoOpen }
                    Key.MediaPlayPause, Key.MediaPlay, Key.MediaPause -> { if (down) session.togglePause(); true }
                    else -> false
                }
            }
            .focusRequester(rootFocus).focusable(),
    ) {
        AndroidView(
            factory = { ctx -> PlayerView(ctx).apply {
                useController = false
                isFocusable = false
                // A House screen is always-on TV: without this Fire OS sleeps after its screen timeout (30 min).
                keepScreenOn = true
                resizeMode = AspectRatioFrameLayout.RESIZE_MODE_FIT
                setShutterBackgroundColor(android.graphics.Color.BLACK)
            } },
            update = { it.player = session.player },
            onRelease = { it.player = null },
            modifier = Modifier.fillMaxSize(),
        )
        ui.state?.let { (title, detail, busy) ->
            Column(
                Modifier.align(Alignment.Center).clip(RoundedCornerShape(14.dp)).background(Panel).padding(horizontal = 28.dp, vertical = 18.dp),
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                Text("HOUSE CHANNEL", color = Muted, fontSize = 9.sp, fontWeight = FontWeight.Bold, letterSpacing = 2.sp)
                Spacer(Modifier.size(6.dp))
                Text(title + if (busy) "" else "", color = Color.White, fontSize = 18.sp, fontWeight = FontWeight.SemiBold)
                if (detail.isNotEmpty()) Text(detail, color = Muted, fontSize = 11.sp, modifier = Modifier.padding(top = 4.dp))
            }
        }
        ui.banner?.let {
            Text(it, color = Color.White, fontSize = 15.sp, fontWeight = FontWeight.SemiBold, maxLines = 1,
                modifier = Modifier.align(Alignment.TopCenter).padding(top = 24.dp).clip(RoundedCornerShape(20.dp))
                    .background(Panel).padding(horizontal = 18.dp, vertical = 8.dp))
        }
        if (infoOpen) InfoPanel(session, ui, Modifier.align(Alignment.CenterEnd))
        if (listOpen) ChannelList(session, ui, onPicked = { listOpen = false }, onLeave = { listOpen = false; onLeave() },
            modifier = Modifier.align(Alignment.CenterStart))
    }
}

@Composable
private fun InfoPanel(session: HouseSession, ui: HouseUi, modifier: Modifier) {
    Column(modifier.padding(20.dp).width(270.dp).clip(RoundedCornerShape(14.dp)).background(Panel).padding(16.dp)) {
        Text("${session.prefs.roomName ?: "?"} · ${ui.channel?.name ?: "off"}", color = Color.White, fontSize = 13.sp,
            fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
        Spacer(Modifier.size(8.dp))
        val err = ui.syncErrMs
        val (fg, label) = when {
            err == null -> Muted to "—"
            abs(err) <= 40 -> Green to session.signedMs(err)
            abs(err) <= 250 -> Amber to session.signedMs(err)
            else -> Red to session.signedMs(err)
        }
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text("Sync", color = Muted, fontSize = 11.sp, modifier = Modifier.weight(1f))
            Text(label, color = fg, fontSize = 13.sp, fontWeight = FontWeight.Bold)
        }
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text("Room offset  ◀ ▶", color = Muted, fontSize = 11.sp, modifier = Modifier.weight(1f))
            Text(session.signedMs(ui.offsetMs), color = Color.White, fontSize = 12.sp)
        }
        Spacer(Modifier.size(6.dp))
        ui.infoRows.forEach { (k, v) ->
            Row(Modifier.padding(vertical = 1.dp)) {
                Text(k, color = Muted, fontSize = 10.sp, modifier = Modifier.weight(0.42f))
                Text(v, color = Color.White, fontSize = 10.sp, maxLines = 2, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(0.58f))
            }
        }
        Spacer(Modifier.size(6.dp))
        Text("▼ settings · Back close", color = Muted, fontSize = 9.sp)
    }
}

@Composable
private fun ChannelList(session: HouseSession, ui: HouseUi, onPicked: () -> Unit, onLeave: () -> Unit, modifier: Modifier) {
    var channels by remember { mutableStateOf<List<RelayChannel>?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    LaunchedEffect(Unit) {
        val c = session.client
        if (c == null) { error = "Not connected to House Channel yet"; return@LaunchedEffect }
        try { channels = c.channels() } catch (e: RelayError) { error = "${e.code}: ${e.message}" }
        catch (e: net.codylab.housechannel.sync.ProtocolException) { error = e.message }
    }
    val first = remember { FocusRequester() }
    val list = rememberLazyListState()
    val playing = ui.channel?.name
    val start = channels?.indexOfFirst { it.name == playing }?.coerceAtLeast(0) ?: 0
    LaunchedEffect(channels) { if (channels != null) { list.scrollToItem(start); runCatching { first.requestFocus() } } }
    Column(modifier.fillMaxHeight().width(330.dp).background(Panel).padding(vertical = 18.dp)) {
        Text("WATCH ON THE WHOLE HOUSE", color = Muted, fontSize = 9.sp, fontWeight = FontWeight.Bold, letterSpacing = 2.sp,
            modifier = Modifier.padding(horizontal = 18.dp))
        Spacer(Modifier.size(8.dp))
        error?.let { Text(it, color = Red, fontSize = 12.sp, modifier = Modifier.padding(horizontal = 18.dp)) }
        val chs = channels
        if (chs == null && error == null) Text("Loading…", color = Muted, fontSize = 12.sp, modifier = Modifier.padding(horizontal = 18.dp))
        if (chs != null) LazyColumn(state = list, verticalArrangement = Arrangement.spacedBy(2.dp), modifier = Modifier.weight(1f)) {
            itemsIndexed(chs) { i, ch ->
                Row1(ch.name, ch.now, ch.number, ch.logoUrl?.let { session.client?.url(it) }, ch.name == playing,
                    if (i == start) Modifier.focusRequester(first) else Modifier) {
                    session.command("switch") { c -> c.switchHouse(ch.index) }
                    onPicked()
                }
            }
            if (ui.vod != null) item {
                Row1(if (ui.vod.paused) "Resume the movie" else "Pause the movie", ui.vod.title, null, null, false) {
                    session.togglePause(); onPicked()
                }
            }
            item {
                Row1("Turn the house off", "Every room stops", null, null, false) {
                    session.command("stop") { c -> c.stopHouse() }; onPicked()
                }
            }
            item { Row1("Leave House", "Back to your own channels and media", null, null, false, onClick = onLeave) }
        }
    }
}

@Composable
private fun Row1(title: String, sub: String?, number: String?, logo: String?, playing: Boolean, modifier: Modifier = Modifier, onClick: () -> Unit) {
    FocusBox(onClick = onClick, modifier = modifier.fillMaxWidth().padding(horizontal = 10.dp)) { f ->
        Row(
            Modifier.fillMaxWidth().clip(RoundedCornerShape(10.dp))
                .background(if (f) Color.White else Color.Transparent).padding(horizontal = 10.dp, vertical = 6.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            val fg = if (f) Color.Black else Color.White
            Box(Modifier.size(34.dp, 22.dp), contentAlignment = Alignment.Center) {
                if (logo != null) coil.compose.AsyncImage(logo, null, Modifier.fillMaxSize())
                else if (number != null) Text(number, color = if (f) Color.DarkGray else Muted, fontSize = 11.sp)
            }
            Spacer(Modifier.size(10.dp))
            Column(Modifier.weight(1f)) {
                Text((if (playing) "▶ " else "") + title, color = fg, fontSize = 13.sp, fontWeight = FontWeight.SemiBold,
                    maxLines = 1, overflow = TextOverflow.Ellipsis)
                if (sub != null) Text(sub, color = if (f) Color.DarkGray else Muted, fontSize = 10.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        }
    }
}

// ---- dialogs: framework AlertDialog + EditText, which handle the TV keyboard by themselves ----

private fun askRoomName(context: android.content.Context, done: (String) -> Unit) {
    val presets = arrayOf("Living Room", "Kitchen", "Basement", "Bedroom", "Custom…")
    android.app.AlertDialog.Builder(context)
        .setTitle("Which room is this TV in?")
        .setCancelable(false)
        .setItems(presets) { _, i ->
            if (i < presets.size - 1) done(presets[i])
            else askText(context, "Room name", "") { done(it.ifBlank { "TV" }) }
        }
        .show()
}

private fun askText(context: android.content.Context, title: String, initial: String, done: (String) -> Unit) {
    val input = android.widget.EditText(context).apply { setText(initial); setSingleLine() }
    android.app.AlertDialog.Builder(context)
        .setTitle(title)
        .setView(input)
        .setCancelable(false)
        .setPositiveButton("OK") { _, _ -> done(input.text.toString().trim()) }
        .show()
}

private fun showSettings(context: android.content.Context, session: HouseSession) {
    val prefs = session.prefs
    val pad = (16 * context.resources.displayMetrics.density).toInt()
    val box = android.widget.LinearLayout(context).apply { orientation = android.widget.LinearLayout.VERTICAL; setPadding(pad, pad / 2, pad, 0) }
    fun label(t: String) = android.widget.TextView(context).apply { text = t }
    val name = android.widget.EditText(context).apply { setText(prefs.roomName); setSingleLine() }
    val server = android.widget.EditText(context).apply {
        setText(prefs.serverOverride ?: ""); setSingleLine(); hint = "http://relay:8000 (blank = find it on the network)"
    }
    val onStart = android.widget.CheckBox(context).apply { text = "Open House when the app starts"; isChecked = prefs.openOnStart }
    box.addView(label("Room name")); box.addView(name)
    box.addView(label("House Channel server")); box.addView(server)
    box.addView(onStart)
    android.app.AlertDialog.Builder(context)
        .setTitle("House settings")
        .setView(box)
        .setNegativeButton("Cancel", null)
        .setPositiveButton("Save") { _, _ ->
            prefs.openOnStart = onStart.isChecked
            val newName = name.text.toString().trim()
            if (newName.isNotEmpty() && newName != prefs.roomName) session.rename(newName)
            val newServer = server.text.toString().trim().trimEnd('/').ifBlank { null }
            if (newServer != prefs.serverOverride) { prefs.serverOverride = newServer; session.restart() }
        }
        .show()
}
