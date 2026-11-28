import XCTest
@testable import HouseChannelKit

/// Ported from android/sync tests: the same rule must behave the same on every client.
final class SyncTests: XCTestCase {
    private func rate(_ err: Double) -> Double {
        guard case .rate(let r) = SyncController.decide(err) else { XCTFail("not a rate"); return 0 }
        return r
    }

    func testDeadBandAndBands() {
        XCTAssertEqual(rate(0), 1.0); XCTAssertEqual(rate(40), 1.0); XCTAssertEqual(rate(-40), 1.0)
        XCTAssertEqual(rate(40.1), 1.01); XCTAssertEqual(rate(500), 1.01)
        XCTAssertEqual(rate(500.1), 1.05); XCTAssertEqual(rate(1000), 1.05)
        XCTAssertEqual(rate(-40.1), 0.99); XCTAssertEqual(rate(-500), 0.99)
        XCTAssertEqual(rate(-500.1), 0.95); XCTAssertEqual(rate(-1000), 0.95)
    }

    func testFarOffSeeksByTheError() {
        XCTAssertEqual(SyncController.decide(1000.6), .seek(byMs: 1001))
        XCTAssertEqual(SyncController.decide(-2500), .seek(byMs: -2500))
    }

    func testErrMathMatchesWebPlayer() {
        let latency = SyncController.latencyMs(serverNowMs: 10_000, playedWallClockMs: 4_000)
        XCTAssertEqual(latency, 6_000)
        XCTAssertEqual(SyncController.errMs(latencyMs: latency, houseDelayMs: 5_000, offsetMs: -84), 1_084)
    }

    func testClockMath() {
        let s = ClockMath.sample(t0LocalMs: 100, serverMs: 1_060, t2LocalMs: 120)
        XCTAssertEqual(s, ClockSample(rttMs: 20, offsetMs: 950))
        let samples = [ClockSample(rttMs: 9, offsetMs: 1), ClockSample(rttMs: 0.4, offsetMs: 2), ClockSample(rttMs: 3, offsetMs: 3)]
        XCTAssertEqual(ClockMath.best(samples), ClockSample(rttMs: 0.4, offsetMs: 2))
        XCTAssertNil(ClockMath.best([]))
        XCTAssertNil(ClockMath.best([ClockSample(rttMs: -1, offsetMs: 5)]))
    }

    func testBackoff() {
        let b = Backoff()
        XCTAssertEqual((0..<7).map { _ in b.nextDelayMs() }, [1_000, 2_000, 4_000, 8_000, 16_000, 30_000, 30_000])
        b.reset()
        XCTAssertEqual(b.nextDelayMs(), 1_000)
    }

    func testStallDetector() {
        let d = StallDetector(limitMs: 10_000)
        XCTAssertFalse(d.update(nowMs: 0, positionMs: 500, shouldBePlaying: true))
        XCTAssertFalse(d.update(nowMs: 10_000, positionMs: 500, shouldBePlaying: true))
        XCTAssertTrue(d.update(nowMs: 10_001, positionMs: 500, shouldBePlaying: true))
        XCTAssertFalse(d.update(nowMs: 10_500, positionMs: 700, shouldBePlaying: true))
        XCTAssertFalse(d.update(nowMs: 30_000, positionMs: 700, shouldBePlaying: false))
        XCTAssertFalse(d.update(nowMs: 39_000, positionMs: 700, shouldBePlaying: true))
    }

    // MARK: SeekOnly

    func testSeekOnly() {
        XCTAssertNil(SeekOnly.decide(medianErrMs: nil, sinceSeekMs: 99_999))
        XCTAssertNil(SeekOnly.decide(medianErrMs: 67, sinceSeekMs: 99_999))        // segment sawtooth: leave it
        XCTAssertNil(SeekOnly.decide(medianErrMs: -100, sinceSeekMs: 99_999))      // band is inclusive
        XCTAssertNil(SeekOnly.decide(medianErrMs: 150, sinceSeekMs: 14_999))       // small: wait 15 s
        XCTAssertEqual(SeekOnly.decide(medianErrMs: 150, sinceSeekMs: 15_000), 150)
        XCTAssertNil(SeekOnly.decide(medianErrMs: -600, sinceSeekMs: 3_999))       // big: wait for settle only
        XCTAssertEqual(SeekOnly.decide(medianErrMs: -600, sinceSeekMs: 4_000), -600)
    }

    // MARK: SeekLead

    func testSeekLeadAimsAhead() {
        XCTAssertEqual(SeekLead(initialMs: 400).jumpMs(1_000), 1_400)
        XCTAssertEqual(SeekLead(initialMs: 400).jumpMs(-1_000), -600)
    }

    func testSeekLeadConverges() {
        let lead = SeekLead(initialMs: 400)
        var residual = 0.0
        for _ in 0..<6 {
            let err = 3_000.0
            residual = err - Double(lead.jumpMs(err)) + 650
            lead.observe(residual)
        }
        XCTAssertLessThan(abs(residual), 20)
        XCTAssertLessThan(abs(lead.leadMs - 650), 20)
    }

    func testSeekLeadClamps() {
        let lead = SeekLead(initialMs: 400, maxMs: 2_000)
        for _ in 0..<10 { lead.observe(5_000) }
        XCTAssertEqual(lead.leadMs, 2_000)
        for _ in 0..<10 { lead.observe(-5_000) }
        XCTAssertEqual(lead.leadMs, 0)
    }

    // MARK: RateGovernor

    @discardableResult
    private func feed(_ g: RateGovernor, _ errs: [Double], t0: Int64 = 0, step: Int64 = 500) -> [Correction?] {
        errs.enumerated().map { i, e in g.update(errMs: e, advanced: true, nowMs: t0 + Int64(i) * step) }
    }

    func testWaitsForThreeAndUsesMedian() {
        let g = RateGovernor()
        let out = feed(g, [200, 5_000, 190])
        XCTAssertNil(out[0]); XCTAssertNil(out[1])
        guard case .rate(let r) = out[2] else { return XCTFail("expected rate") }
        XCTAssertEqual(r, 1.01, accuracy: 0.002)
    }

    func testOneGlitchCannotSeek() {
        let g = RateGovernor()
        feed(g, [0, 0, 0])
        XCTAssertNil(g.update(errMs: 2_500, advanced: true, nowMs: 2_000))
        XCTAssertEqual(g.update(errMs: 2_500, advanced: true, nowMs: 2_500), .seek(byMs: 2_500))
    }

    func testFrozenReadingsIgnored() {
        let g = RateGovernor()
        feed(g, [10, 10, 10])
        for i in 0..<5 { XCTAssertNil(g.update(errMs: 10 + 500 * Double(i + 1), advanced: false, nowMs: 2_000 + Int64(i) * 500)) }
        XCTAssertEqual(g.rate, 1.0)
    }

    func testDeadBandLeavesSpeedAlone() {
        let g = RateGovernor()
        feed(g, (0..<20).map { $0 % 2 == 0 ? 15 : -15 }).forEach { XCTAssertNil($0) }
        XCTAssertEqual(g.rate, 1.0)
    }

    func testProportionalAndClamped() {
        let g = RateGovernor()
        guard case .rate(let r) = feed(g, [-200, -200, -200]).last! else { return XCTFail() }
        XCTAssertEqual(r, 0.99, accuracy: 0.002)
        let h = RateGovernor()
        XCTAssertEqual(feed(h, [950, 950, 950]).last!, .rate(1.048))
        feed(h, Array(repeating: 990, count: 40), t0: 1_500)
        XCTAssertEqual(h.rate, 1.05)
    }

    func testHoldAndMinStep() {
        let g = RateGovernor()
        feed(g, [200, 200, 200])
        XCTAssertNil(g.update(errMs: 400, advanced: true, nowMs: 1_500))
        XCTAssertNil(g.update(errMs: 201, advanced: true, nowMs: 2_600))
    }

    func testResetKeepsDriftUnlessTimelineChanged() {
        let g = RateGovernor()
        feed(g, Array(repeating: -300, count: 60))
        let learned = g.baseRate
        XCTAssertLessThan(learned, 1.0)
        g.reset()
        XCTAssertEqual(g.baseRate, learned)
        XCTAssertEqual(g.rate, 1.0)
        g.reset(keepDrift: false)
        XCTAssertEqual(g.baseRate, 1.0)
    }

    /// Plant simulation from the live CBS measurement 2026-11-01 (PDT 1.9% slow, target creeps
    /// in 50 ms steps): must hold within ±100 ms after settling and learn the drift.
    func testHoldsAgainstHouseDelayCreep() {
        for slope in [0.0, 0.01, 0.019, 0.03] {
            var seed: UInt64 = 7
            func noise() -> Double {     // deterministic LCG in [-10, 10)
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                return Double(seed >> 11) / Double(1 << 53) * 20 - 10
            }
            let g = RateGovernor()
            var target = 0.0, need = 0.0, latency = 300.0, rate = 1.0, worst = 0.0
            var t: Int64 = 0
            while t < 600_000 {
                need += slope * 500
                if need - target >= 50 { target += 50 }
                latency += (1 - rate) * 500
                let err = latency - target + noise()
                switch g.update(errMs: err, advanced: true, nowMs: t) {
                case .rate(let r)?: rate = r
                case .seek(let by)?: latency -= Double(by); g.reset()
                case nil: break
                }
                if t > 120_000 { worst = max(worst, abs(latency - target)) }
                t += 500
            }
            XCTAssertLessThan(worst, 100, "slope \(slope): worst \(worst)")
            XCTAssertLessThan(abs(g.baseRate - (1 - slope)), 0.004, "slope \(slope): learned \(g.baseRate)")
        }
    }
}

final class RelayProtocolTests: XCTestCase {
    private func obj(_ s: String) -> [String: Any] { RelayProtocol.object(s)! }

    func testHelloAndReportShape() {
        let h = obj(RelayProtocol.hello(roomId: "abc", name: "Living Room"))
        XCTAssertEqual(h["type"] as? String, "hello")
        XCTAssertEqual(h["kind"] as? String, "tvos")
        XCTAssertEqual(h["room_id"] as? String, "abc")
        let r = obj(RelayProtocol.report(syncErrMs: 12.5, latencyMs: 5012.5, rate: 1.01))
        XCTAssertEqual(r["type"] as? String, "report")
        XCTAssertEqual(RelayProtocol.num(r["sync_err_ms"]), 12.5)
        XCTAssertEqual(RelayProtocol.num(r["rate"]), 1.01)
    }

    func testParsesEveryEvent() throws {
        XCTAssertEqual(try RelayProtocol.parseEvent(#"{"type":"switch","channel":"ABC","generation":3,"at":1.0,"logo_url":"/api/logo/2"}"#),
                       .switchChannel(channel: "ABC", generation: 3, logoUrl: "/api/logo/2", music: false, variants: []))
        XCTAssertEqual(try RelayProtocol.parseEvent(#"{"type":"switch","channel":"Music","generation":4,"music":true}"#),
                       .switchChannel(channel: "Music", generation: 4, logoUrl: nil, music: true, variants: []))
        XCTAssertEqual(try RelayProtocol.parseEvent(#"{"type":"stop"}"#), .stop)
        XCTAssertEqual(try RelayProtocol.parseEvent(#"{"type":"vod","active":false}"#), .vod(nil))
        let paused = try RelayProtocol.parseEvent(#"{"type":"vod","active":true,"paused":true,"title":"The Matrix (1999)","position_s":4863.2,"duration_s":8178.7,"next_up":null}"#)
        XCTAssertEqual(paused, .vod(VodInfo(paused: true, title: "The Matrix (1999)", positionS: 4863.2, durationS: 8178.7, nextUp: nil)))
        if case let .vod(v?) = paused { XCTAssertEqual(v.progress, "1:21:03 of 2:16:18") }
        let ep = try RelayProtocol.parseEvent(#"{"type":"vod","active":true,"paused":false,"title":"Breaking Bad","show_title":"Breaking Bad","s":1,"e":1,"episode_title":"Pilot","position_s":3400,"duration_s":3480,"next_up":{"id":"tt1","s":1,"e":2,"title":"Cat's in the Bag...","needs_pick":false,"countdown_until_ms":1700000015000}}"#)
        if case let .vod(v?) = ep {
            XCTAssertEqual(v.title, "Breaking Bad · S1 E1 · Pilot")
            XCTAssertEqual(v.nextUp?.label, "S1 E2 · Cat's in the Bag...")
            XCTAssertEqual(v.nextUp?.countdownUntilMs, 1_700_000_015_000)
        } else { XCTFail("no vod") }
        XCTAssertEqual(try RelayProtocol.parseEvent(#"{"type":"room","room_id":"r1","name":"Den","offset_ms":-84.0}"#),
                       .room(roomId: "r1", name: "Den", offsetMs: -84, variant: nil))
        XCTAssertEqual(try RelayProtocol.parseEvent(#"{"type":"delay","target_ms":11500.0}"#), .delay(targetMs: 11500))
        XCTAssertEqual(try RelayProtocol.parseEvent(#"{"type":"delay","target_ms":null}"#), .delay(targetMs: nil))
        XCTAssertEqual(try RelayProtocol.parseEvent(#"{"type":"error","error":"bad_hello","detail":"kind must be"}"#),
                       .error(code: "bad_hello", detail: "kind must be"))
        XCTAssertEqual(try RelayProtocol.parseEvent(#"{"type":"future"}"#), .unknown(type: "future"))
        XCTAssertNil(try RelayProtocol.parseEvent("ping"))
    }

    func testMalformedKnownEventThrows() {
        XCTAssertThrowsError(try RelayProtocol.parseEvent(#"{"type":"room","room_id":"r1"}"#))
    }

    func testParsesLiveStatusShape() throws {
        // captured from the live relay 2026-11-26
        let live = #"{"current":{"name":"WI | MILWAUKEE | ABC - WISN","logo":"http://10.0.0.208:9191/x","number":"1","url":"http://u","logo_url":"/api/logo/0"},"ingest_running":true,"generation":2140,"ts_clients":0,"event_clients":3,"rate_mbps":3.32,"bytes_total":228341871148,"since_switch_s":306.4,"buffer_seconds":20,"channels_loaded":12,"server_time_ms":1795705453294.0278,"snapcast":{"host":"10.0.0.129","port":1704},"house_delay_ms":-43700.0,"house_delay_goal_ms":-43700.0}"#
        let s = try RelayProtocol.parseStatus(Data(live.utf8))
        XCTAssertEqual(s.current, Channel(name: "WI | MILWAUKEE | ABC - WISN", logoUrl: "/api/logo/0"))
        XCTAssertEqual(s.generation, 2140)
        XCTAssertEqual(s.houseDelayMs, -43700)
        XCTAssertEqual(s.snapcastHost, "10.0.0.129")
        XCTAssertEqual(s.snapcastPort, 1704)
        XCTAssertTrue(s.ingestRunning)
        let off = try RelayProtocol.parseStatus(Data(#"{"current":null,"ingest_running":false,"generation":4,"house_delay_ms":null}"#.utf8))
        XCTAssertNil(off.current); XCTAssertNil(off.houseDelayMs); XCTAssertNil(off.snapcastHost)
        XCTAssertThrowsError(try RelayProtocol.parseStatus(Data("<html>".utf8)))
    }

    func testTimeReplyRoomAndErrors() throws {
        let t = RelayProtocol.parseTimeReply(#"{"t0":10.0,"server":99.5}"#)
        XCTAssertEqual(t?.t0, 10); XCTAssertEqual(t?.server, 99.5)
        XCTAssertNil(RelayProtocol.parseTimeReply(#"{"t0":null,"server":1}"#))
        let e = RelayProtocol.parseError(Data(#"{"error":"unknown_room","detail":"no such room"}"#.utf8))
        XCTAssertEqual(e?.code, "unknown_room"); XCTAssertEqual(e?.detail, "no such room")
        XCTAssertNil(RelayProtocol.parseError(Data(#"{"ok":true}"#.utf8)))
        XCTAssertEqual(try RelayProtocol.parseRoom(Data(#"{"id":"r","name":"Den","kind":"tvos","offset_ms":10.0,"online":true}"#.utf8)),
                       RoomRecord(id: "r", name: "Den", kind: "tvos", offsetMs: 10))
    }

    func testBoolIsNotANumber() {
        XCTAssertNil(RelayProtocol.num(true))
        XCTAssertEqual(RelayProtocol.num(3), 3)
    }
}

final class RateTrimTests: XCTestCase {
    func testRateFollowsErrorWithinLimits() {
        XCTAssertEqual(RateTrim.rate(forErrMs: 0), 1.0)
        XCTAssertEqual(RateTrim.rate(forErrMs: 50), 1.005, accuracy: 1e-9)       // behind → faster
        XCTAssertEqual(RateTrim.rate(forErrMs: -20), 0.998, accuracy: 1e-9)      // ahead → slower
        XCTAssertEqual(RateTrim.rate(forErrMs: 5_000), 1.01, accuracy: 1e-9)     // +1% cap
        XCTAssertEqual(RateTrim.rate(forErrMs: -5_000), 0.96, accuracy: 1e-9)    // -4% cap
    }

    /// The real loop: player plays `rate`, the source needs `needed` (may change mid-run); SeekOnly
    /// seeks past ±100 ms (15 s gap, 4 s settle) and the app resumes at the learned rate; the
    /// measurement steps ±33 ms at segment edges. Returns late seeks and final rate per phase.
    private func run(_ phases: [(seconds: Double, needed: Double)]) -> [(lateSeeks: Int, rate: Double)] {
        let t = RateTrim()
        var err = 0.0, rate = 1.0, lastSeek = -100.0, tick = 0
        var out: [(Int, Double)] = []
        var start = 0.0
        for ph in phases {
            var late = 0
            while Double(tick) * 0.5 < start + ph.seconds {
                tick += 1
                let now = Double(tick) * 0.5, nowMs = Int64(now * 1000)
                err += -(rate - ph.needed) * 500
                let meas = err + ((tick / 4) % 2 == 0 ? 32.5 : -32.5)
                t.playing(rate: rate, nowMs: nowMs)
                let since = now - lastSeek
                if let by = SeekOnly.decide(medianErrMs: meas, sinceSeekMs: Int64(since * 1000)) {
                    t.seeked(errMs: Double(by), nowMs: nowMs)
                    err = 0; rate = t.restRate; lastSeek = now
                    if now > start + ph.seconds / 3 { late += 1 }
                    continue
                }
                guard since * 1000 > Double(SeekOnly.settleMs) else { continue }
                rate = t.update(errMs: meas, nowMs: nowMs)
            }
            out.append((late, rate))
            start += ph.seconds
        }
        return out
    }

    func testFindsEachSourceSpeedAndStopsSeeking() {
        // FOX 3% fast, then steady, creep, FOX again, a slow source: each phase 5 min
        let needs = [0.97, 1.0, 0.998, 0.97, 1.008]
        let r = run(needs.map { (300, $0) })
        for (n, res) in zip(needs, r) {
            XCTAssertEqual(res.lateSeeks, 0, "needed \(n)")
            XCTAssertEqual(res.rate, n, accuracy: 0.001, "needed \(n)")
        }
    }

    func testForgetOnNewChannel() {
        let t = RateTrim()
        t.playing(rate: 1, nowMs: 0); t.playing(rate: 1, nowMs: 10_000)
        t.seeked(errMs: -300, nowMs: 10_000)                    // ran 3% ahead
        XCTAssertLessThan(t.restRate, 0.985)
        t.forget()
        XCTAssertEqual(t.restRate, 1.0)
    }

    func testSnapsDoNotTeachTheRate() {
        let t = RateTrim()
        t.playing(rate: 1, nowMs: 0); t.playing(rate: 1, nowMs: 30_000)
        t.seeked(errMs: -58_000, nowMs: 30_000)                 // a channel-switch snap
        XCTAssertEqual(t.restRate, 1.0)
    }

    func testLearnedRateSurvivesASeek() {
        let t = RateTrim()
        var err = 0.0, rate = 1.0
        for i in 0..<2400 {
            err += -(rate - 0.998) * 500
            rate = t.update(errMs: err, nowMs: Int64(i * 500))
        }
        t.reset()
        XCTAssertEqual(t.update(errMs: 0, nowMs: 2_000_000), 0.998, accuracy: 0.0006)
    }
}

final class SnapProtocolTests: XCTestCase {
    func testTimevalRoundTrip() {
        let tv = Snap.msToTv(1234.567)
        XCTAssertEqual(tv.0, 1); XCTAssertEqual(tv.1, 234567)
        XCTAssertEqual(Snap.tvToMs(tv.0, tv.1), 1234.567, accuracy: 1e-9)
    }

    func testEncodeHeaderLayout() {
        let d = Snap.encode(type: .hello, id: 7, sentMs: 1500.25, payload: Snap.hello(id: "room", name: "Den", hostName: "atv"))
        let h = Snap.parseHeader(d)!
        XCTAssertEqual(h.type, 5); XCTAssertEqual(h.id, 7); XCTAssertEqual(h.refersTo, 0)
        XCTAssertEqual(h.sentMs, 1500.25, accuracy: 0.001)
        XCTAssertEqual(Int(h.size), d.count - Snap.headerSize)
        let body = d.subdata(in: Snap.headerSize..<d.count)
        let n = Int(body.le(0) as UInt32)
        XCTAssertEqual(n, body.count - 4)
        let o = try! JSONSerialization.jsonObject(with: body.subdata(in: 4..<body.count)) as! [String: Any]
        XCTAssertEqual(o["ID"] as? String, "room")
        XCTAssertEqual(o["SnapStreamProtocolVersion"] as? Int, 2)
    }

    /// Builds a server→client message the way snapserver frames it.
    private func message(_ type: UInt16, sentMs: Double = 0, _ body: Data) -> (Snap.Header, Data) {
        var d = Data()
        let tv = Snap.msToTv(sentMs)
        d.appendLE(type); d.appendLE(UInt16(1)); d.appendLE(UInt16(0))
        d.appendLE(tv.0); d.appendLE(tv.1); d.appendLE(Int32(0)); d.appendLE(Int32(0))
        d.appendLE(UInt32(body.count)); d.append(body)
        let h = Snap.parseHeader(d)!
        return (h, d.subdata(in: Snap.headerSize..<d.count))
    }

    func testServerSettings() throws {
        let (h, b) = message(3, Snap.jsonPayload(["bufferMs": 1200, "latency": 40, "muted": false, "volume": 80]))
        XCTAssertEqual(try Snap.parseBody(h, b), .serverSettings(Snap.Settings(bufferMs: 1200, latencyMs: 40, volume: 80, muted: false)))
    }

    func testPCMCodecHeader() throws {
        // 44-byte RIFF/WAVE header, 44.1 kHz s16 stereo
        var wav = Data(count: 44)
        wav.replaceSubrange(22..<24, with: withUnsafeBytes(of: UInt16(2).littleEndian, Array.init))
        wav.replaceSubrange(24..<28, with: withUnsafeBytes(of: UInt32(44100).littleEndian, Array.init))
        wav.replaceSubrange(34..<36, with: withUnsafeBytes(of: UInt16(16).littleEndian, Array.init))
        var body = Data(); body.appendLE(UInt32(3)); body.append(Data("pcm".utf8)); body.appendLE(UInt32(wav.count)); body.append(wav)
        let (h, b) = message(1, body)
        XCTAssertEqual(try Snap.parseBody(h, b), .codecHeader(codec: "pcm", format: Snap.PCMFormat(rate: 44100, bits: 16, channels: 2)))
        var flac = Data(); flac.appendLE(UInt32(4)); flac.append(Data("flac".utf8)); flac.appendLE(UInt32(0))
        let (h2, b2) = message(1, flac)
        XCTAssertEqual(try Snap.parseBody(h2, b2), .codecHeader(codec: "flac", format: nil))
    }

    func testWireChunkAndTime() throws {
        var body = Data(); body.appendLE(Int32(100)); body.appendLE(Int32(500_000)); body.appendLE(UInt32(4)); body.append(Data([1, 2, 3, 4]))
        let (h, b) = message(2, body)
        XCTAssertEqual(try Snap.parseBody(h, b), .wireChunk(timestampMs: 100_500, data: Data([1, 2, 3, 4])))
        var t = Data(); t.appendLE(Int32(0)); t.appendLE(Int32(2_500))
        let (h2, b2) = message(4, sentMs: 5000, t)
        XCTAssertEqual(try Snap.parseBody(h2, b2), .time(latencyMs: 2.5))
        XCTAssertThrowsError(try Snap.parseBody(h, Data([1, 2])))
    }

    func testTimeSampleAndFilter() {
        // server = client + 1000; one-way 5 ms each way
        let s = Snap.timeSample(replySentMs: 1000 + 105, replyLatencyMs: (1000 + 105) - 100, nowMs: 110)
        XCTAssertEqual(s.diff, 1000, accuracy: 1e-9); XCTAssertEqual(s.rtt, 10, accuracy: 1e-9)
        var f = Snap.TimeFilter(size: 6)
        XCTAssertNil(f.diff)
        for (d, r) in [(1000.0, 1.0), (1200.0, 50.0), (1001.0, 2.0), (900.0, 40.0), (999.0, 1.5), (1500.0, 90.0)] {
            f.add(diff: d, rtt: r)
        }
        XCTAssertEqual(f.diff, 1000)   // median of the 2 lowest-RTT diffs (999, 1000) → index 1
    }

    func testPlacement() {
        let r = 44_100.0
        XCTAssertEqual(Snap.place(idealFrame: 1000, nextFrame: nil, sampleRate: r), .resync)
        XCTAssertEqual(Snap.place(idealFrame: 1050, nextFrame: 1000, sampleRate: r), .contiguous(adjustFrames: 0))      // 1.1 ms
        XCTAssertEqual(Snap.place(idealFrame: 1441, nextFrame: 1000, sampleRate: r), .contiguous(adjustFrames: 2))      // 10 ms early → pad
        XCTAssertEqual(Snap.place(idealFrame: 559, nextFrame: 1000, sampleRate: r), .contiguous(adjustFrames: -2))      // 10 ms late → drop
        XCTAssertEqual(Snap.place(idealFrame: 1000 + 0.06 * r, nextFrame: 1000, sampleRate: r), .resync)
    }
}
