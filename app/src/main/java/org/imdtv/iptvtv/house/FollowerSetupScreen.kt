package org.imdtv.iptvtv.house

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.runtime.Composable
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
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.tv.material3.Text
import org.imdtv.iptvtv.ui.FocusBox

private val Panel = Color(0xE0101418)
private val Muted = Color(0xFF9AA4AE)
private val Field = Color(0xFF1C2228)
private val Border = Color(0xFF2A333B)
private val Accent = Color(0xFF3FB950)

/**
 * First run on a follower-only TV: two fields (Relay URL + Room name) and a Save button. No "Add playlist" — the TV
 * is a pure House Channel controller. Pressing Save writes the HousePrefs and opens House.
 */
@Composable
fun FollowerSetupScreen(initialServer: String?, initialRoom: String?, onSave: (server: String, room: String) -> Unit) {
    var server by remember { mutableStateOf(initialServer ?: "http://10.0.0.129:8000") }
    var room by remember { mutableStateOf(initialRoom ?: "") }
    val serverFocus = remember { FocusRequester() }
    LaunchedEffect(Unit) { runCatching { serverFocus.requestFocus() } }
    Box(Modifier.fillMaxSize().background(Color.Black), contentAlignment = Alignment.Center) {
        Column(
            Modifier.width(520.dp).clip(RoundedCornerShape(16.dp)).background(Panel).padding(28.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp),
        ) {
            Text("HOUSE CHANNEL", color = Muted, fontSize = 10.sp, fontWeight = FontWeight.Bold, letterSpacing = 2.sp)
            Text("Set up this TV as a House room", color = Color.White, fontSize = 20.sp, fontWeight = FontWeight.SemiBold)
            Text(
                "This TV follows the whole-house channel. No playlist needed — if you want one later, open Settings.",
                color = Muted, fontSize = 12.sp,
            )
            Spacer(Modifier.size(2.dp))
            Field("Relay URL", server, { server = it }, serverFocus, placeholder = "http://10.0.0.129:8000")
            Field("Room name", room, { room = it }, placeholder = "Living Room")
            Spacer(Modifier.size(6.dp))
            Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                FocusBox(onClick = { onSave(server, room) }, modifier = Modifier.width(140.dp)) { f ->
                    Box(
                        Modifier.fillMaxWidth().clip(RoundedCornerShape(10.dp))
                            .background(if (f) Accent else Color(0xFF263038)).padding(vertical = 12.dp),
                        contentAlignment = Alignment.Center,
                    ) { Text("Save", color = if (f) Color.Black else Color.White, fontSize = 14.sp, fontWeight = FontWeight.SemiBold) }
                }
            }
            Text("Blank Relay URL = find it on the network (mDNS).", color = Muted, fontSize = 10.sp)
        }
    }
}

@Composable
private fun Field(label: String, value: String, onChange: (String) -> Unit, focus: FocusRequester? = null, placeholder: String = "") {
    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Text(label, color = Muted, fontSize = 11.sp, fontWeight = FontWeight.SemiBold, letterSpacing = 1.sp)
        Box(
            Modifier.fillMaxWidth().height(44.dp).clip(RoundedCornerShape(8.dp)).background(Field)
                .border(1.dp, Border, RoundedCornerShape(8.dp)).padding(horizontal = 12.dp),
            contentAlignment = Alignment.CenterStart,
        ) {
            val mod = if (focus != null) Modifier.focusRequester(focus).fillMaxWidth() else Modifier.fillMaxWidth()
            BasicTextField(
                value = value, onValueChange = onChange, singleLine = true,
                textStyle = TextStyle(color = Color.White, fontSize = 14.sp),
                cursorBrush = SolidColor(Color.White),
                modifier = mod,
            )
            if (value.isEmpty()) Text(placeholder, color = Color(0xFF596470), fontSize = 14.sp)
        }
    }
}
