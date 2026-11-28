package net.codylab.housechannel.sync

import org.json.JSONObject
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertNull

class ProtocolTest {
    @Test fun helloAndReportShape() {
        val h = JSONObject(Protocol.hello("abc", "Living Room"))
        assertEquals("hello", h.getString("type"))
        assertEquals("android", h.getString("kind"))
        assertEquals("abc", h.getString("room_id"))
        val r = JSONObject(Protocol.report(12.5, 5012.5, 1.01))
        assertEquals("report", r.getString("type"))
        assertEquals(12.5, r.getDouble("sync_err_ms"))
        assertEquals(1.01, r.getDouble("rate"))
    }

    @Test fun parsesEveryEvent() {
        assertEquals(RelayEvent.Switch("ABC", 3, "/api/logo/2"),
            Protocol.parseEvent("""{"type":"switch","channel":"ABC","generation":3,"at":1.0,"logo_url":"/api/logo/2"}"""))
        assertEquals(RelayEvent.Switch("ABC", 3, null),
            Protocol.parseEvent("""{"type":"switch","channel":"ABC","generation":3,"at":1.0}"""))
        assertEquals(RelayEvent.Stop, Protocol.parseEvent("""{"type":"stop"}"""))
        assertEquals(RelayEvent.Room("r1", "Den", -84.0),
            Protocol.parseEvent("""{"type":"room","room_id":"r1","name":"Den","offset_ms":-84.0}"""))
        assertEquals(RelayEvent.Delay(11500.0), Protocol.parseEvent("""{"type":"delay","target_ms":11500.0}"""))
        assertEquals(RelayEvent.Delay(null), Protocol.parseEvent("""{"type":"delay","target_ms":null}"""))
        assertEquals(RelayEvent.Error("bad_hello", "kind must be"),
            Protocol.parseEvent("""{"type":"error","error":"bad_hello","detail":"kind must be"}"""))
        assertEquals(RelayEvent.Unknown("future"), Protocol.parseEvent("""{"type":"future"}"""))
        assertNull(Protocol.parseEvent("ping"))
    }

    @Test fun malformedKnownEventThrows() {
        assertFailsWith<ProtocolException> { Protocol.parseEvent("""{"type":"room","room_id":"r1"}""") }
    }

    @Test fun parsesLiveStatusShape() {
        // captured from the live relay 2026-11-01
        val s = Protocol.parseStatus("""{"current":{"name":"WI | MILWAUKEE | ABC - WISN","logo":"http://10.0.0.208:9191/x","number":"1","url":"http://u"},"ingest_running":true,"generation":1,"ts_clients":0,"event_clients":0,"rate_mbps":12.57,"bytes_total":14515668,"since_switch_s":10.9,"buffer_seconds":5.0,"channels_loaded":12,"server_time_ms":1793578201940.4333,"house_delay_ms":-8000.0}""")
        assertEquals("WI | MILWAUKEE | ABC - WISN", s.current?.name)
        assertNull(s.current?.logoUrl)
        assertEquals(-8000.0, s.houseDelayMs)
        assertEquals(true, s.ingestRunning)
        val off = Protocol.parseStatus("""{"current":null,"ingest_running":false,"generation":4,"house_delay_ms":null}""")
        assertNull(off.current)
        assertNull(off.houseDelayMs)
    }

    @Test fun timeReplyAndErrors() {
        assertEquals(10.0 to 99.5, Protocol.parseTimeReply("""{"t0":10.0,"server":99.5}"""))
        assertNull(Protocol.parseTimeReply("""{"t0":null,"server":1}"""))
        assertEquals("unknown_room" to "no such room", Protocol.parseError("""{"error":"unknown_room","detail":"no such room"}"""))
        assertNull(Protocol.parseError("""{"ok":true}"""))
        assertEquals(RoomRecord("r", "Den", "android", 10.0),
            Protocol.parseRoom("""{"id":"r","name":"Den","kind":"android","offset_ms":10.0,"online":true}"""))
    }

    @Test fun parsesVodState() {
        assertEquals(RelayEvent.Vod(null), Protocol.parseEvent("""{"type":"vod","active":false}"""))
        val p = (Protocol.parseEvent("""{"type":"vod","active":true,"paused":true,"title":"The Matrix (1999)","position_s":4863.2,"duration_s":8178.7,"next_up":null}""") as RelayEvent.Vod).info!!
        assertEquals(true, p.paused); assertNull(p.nextUp)
        assertEquals("1:21:03 of 2:16:18", p.progress)
        val e = (Protocol.parseEvent("""{"type":"vod","active":true,"paused":false,"title":"Breaking Bad","show_title":"Breaking Bad","s":1,"e":1,"episode_title":"Pilot","position_s":3400,"duration_s":3480,"next_up":{"id":"tt1","s":1,"e":2,"title":"Cat's in the Bag...","needs_pick":false,"countdown_until_ms":1700000015000}}""") as RelayEvent.Vod).info!!
        assertEquals("Breaking Bad · S1 E1 · Pilot", e.title)
        assertEquals("S1 E2 · Cat's in the Bag...", e.nextUp!!.label)
        assertEquals(1_700_000_015_000.0, e.nextUp!!.countdownUntilMs)
    }
}
