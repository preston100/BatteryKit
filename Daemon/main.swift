import Foundation
import IOKit
import IOKit.pwr_mgt
import IOKit.ps

// batterykitd — root LaunchDaemon that enforces BatteryKit's charge limit.
// Starts at boot, restarts if it ever dies, re-applies its settings every 10 s.
// The decision itself lives in Shared/Policy.swift; this file reads the hardware and applies it.

func bklog(_ s: String) {
    let f = ISO8601DateFormatter()
    print("[\(f.string(from: Date()))] \(s)")
    fflush(stdout)
}

enum InhibitMethod { case chte, ch0c(alsoCH0B: Bool), chls, none }
enum CutMethod { case chie, ch0i, none }

final class Controller {
    var smc: SMC?
    var inhibit: InhibitMethod = .none
    var cut: CutMethod = .none
    var keyReport: [String: String] = [:]
    var smcOpenError: String?

    var cfg = BKConfig()
    var state = PolicyState()
    var adapterCutByUs = false
    var lastHistory: Double = 0
    var lastTrim: Double = 0
    var lastProbe: Double = 0
    var lastError: String?
    var topApps: [AppUse] = []
    var appsSampling = false
    var lastAppsSample: Double = 0
    var scheduledWake: Date?
    var wasExternal = false
    var pluggedSince: Double = 0
    var configFailures = 0

    // Firmware charge limit (CHLS): what it held before we changed it, and whether it behaves.
    var firmwareOriginal: [UInt8]?
    var firmwareManaged = false
    var firmwareRejected = false
    var firmwareFights = 0
    var firmwareTarget: Int?
    var firmwareOvershoot = 0

    var hasInhibit: Bool { if case .none = inhibit { return false }; return true }
    var hasCut: Bool { if case .none = cut { return false }; return true }

    var caps: PolicyCaps {
        let stop: StopMethod
        switch inhibit {
        case .chte, .ch0c: stop = .inhibit
        case .chls: stop = .nativeLimit
        case .none: stop = .none
        }
        return PolicyCaps(stop: stop, canCut: hasCut)
    }

    var methodName: String {
        switch inhibit {
        case .chte: return hasCut ? "Charge inhibit (CHTE) + adapter cutoff" : "Charge inhibit (CHTE)"
        case .ch0c: return hasCut ? "Charge inhibit (CH0C) + adapter cutoff" : "Charge inhibit (CH0C)"
        case .chls: return hasCut ? "Firmware charge limit (CHLS) + adapter cutoff" : "Firmware charge limit (CHLS)"
        case .none:
            switch cut {
            case .chie: return "Adapter cutoff (CHIE)"
            case .ch0i: return "Adapter cutoff (CH0I)"
            case .none: return "None available"
            }
        }
    }

    init() {
        do { smc = try SMC() } catch { smc = nil; smcOpenError = "\(error)" }
        loadFirmwareOriginal()
        probe()
    }

    // MARK: Probe which SMC controls this firmware still allows

    func probe() {
        lastProbe = Date().timeIntervalSince1970
        keyReport = [:]
        inhibit = .none
        cut = .none
        guard let smc else {
            bklog("SMC unavailable: \(smcOpenError ?? "unknown")")
            return
        }

        for k in ["CHTE", "CH0B", "CH0C", "CHLS", "CHWA", "CH0I", "CHIE", "CH0J"] {
            if let info = smc.keyInfo(k) {
                let val = (try? smc.read(k))?.hex ?? "unreadable"
                keyReport[k] = "size \(info.size), type \(info.type), value \(val)"
            } else {
                keyReport[k] = "missing"
            }
        }

        // A key counts as usable only if it has the expected size and accepts a
        // write of its own current value (a no-op that proves write access).
        func writable(_ k: String, size: Int) -> Bool {
            guard let info = smc.keyInfo(k), info.size == size, let cur = try? smc.read(k) else { return false }
            do {
                try smc.write(k, cur)
                return true
            } catch {
                keyReport[k, default: ""] += " — write blocked (\(error))"
                return false
            }
        }

        // Best first: a plain inhibit key, then the firmware's own limit (both keep the Mac on
        // charger power, silently, like Apple's Charge Limit). Cutting the charger is the last resort.
        if writable("CHTE", size: 4) {
            inhibit = .chte
        } else if writable("CH0C", size: 1) {
            inhibit = .ch0c(alsoCH0B: writable("CH0B", size: 1))
        } else if firmwareRejected {
            keyReport["CHLS", default: ""] += " — not used (it did not hold the limit)"
        } else if writable("CHLS", size: 2) {
            inhibit = .chls
        }
        if writable("CHIE", size: 1) {
            cut = .chie
        } else if writable("CH0I", size: 1) {
            cut = .ch0i
        }
        bklog("Probe: method = \(methodName)")
        for (k, v) in keyReport.sorted(by: { $0.key < $1.key }) { bklog("  \(k): \(v)") }
    }

    // MARK: Hardware actions

    func setCharging(_ allowed: Bool) throws {
        guard let smc else { return }
        switch inhibit {
        case .chte:
            try smc.ensure("CHTE", allowed ? [0, 0, 0, 0] : [1, 0, 0, 0])
        case .ch0c(let alsoB):
            try smc.ensure("CH0C", [allowed ? 0x00 : 0x02])
            if alsoB { try smc.ensure("CH0B", [allowed ? 0x00 : 0x02]) }
        case .chls, .none:
            break
        }
    }

    func setAdapter(_ on: Bool) throws {
        guard let smc else { return }
        switch cut {
        case .chie: try smc.ensure("CHIE", [on ? 0x00 : 0x08])
        case .ch0i: try smc.ensure("CH0I", [on ? 0x00 : 0x01])
        case .none: break
        }
    }

    // MARK: Firmware charge limit (CHLS)
    //
    // CHLS is a 16-bit value: the low byte is the percentage charging stops at, bit 8 forces
    // a discharge (never set here). The value from before BatteryKit touched it is kept on disk
    // while BatteryKit is in charge, so it is put back even after a crash or an uninstall.

    func loadFirmwareOriginal() {
        guard let text = try? String(contentsOfFile: BKPaths.firmwareOriginal, encoding: .utf8) else { return }
        let hex = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard hex.count == 4, let v = UInt16(hex, radix: 16) else { return }
        firmwareOriginal = [UInt8(v >> 8), UInt8(v & 0xff)]
        firmwareManaged = true
    }

    /// nil hands the limit back to macOS (restores what was there before).
    /// Returns true when the value had to be written.
    @discardableResult
    func setFirmwareLimit(_ limit: Int?) throws -> Bool {
        guard let smc else { return false }
        if let limit {
            guard case .chls = inhibit else { return false }
            if !firmwareManaged {
                let cur = try smc.read("CHLS")
                guard cur.count == 2 else { throw SMCError.sizeMismatch("CHLS", expected: 2, got: cur.count) }
                firmwareOriginal = cur
                try? cur.hex.write(toFile: BKPaths.firmwareOriginal, atomically: true, encoding: .utf8)
                firmwareManaged = true
            }
            let flags = (firmwareOriginal?.count == 2 ? firmwareOriginal![1] : 0) & ~UInt8(0x01)
            let pct = UInt8(min(100, max(Policy.minFirmwareLimit, limit)))
            return try smc.ensure("CHLS", [pct, flags])
        }
        guard firmwareManaged else { return false }
        var wrote = false
        if let original = firmwareOriginal, smc.keyInfo("CHLS")?.size == original.count {
            wrote = try smc.ensure("CHLS", original)
        }
        firmwareManaged = false
        firmwareOriginal = nil
        try? FileManager.default.removeItem(atPath: BKPaths.firmwareOriginal)
        return wrote
    }

    /// The firmware limit turned out not to work on this Mac: go back to the other methods.
    func rejectFirmwareLimit(_ why: String) {
        bklog("Firmware charge limit (CHLS) dropped: \(why). Falling back.")
        firmwareRejected = true
        firmwareFights = 0
        firmwareOvershoot = 0
        _ = try? setFirmwareLimit(nil)
        probe()
    }

    func smcBatteryTemp() -> Double? { smc?.batteryTemp() }

    /// Which apps use the most power (estimate). Sampled every 2 minutes for the history;
    /// the menu bar app takes its own, faster samples while its panel is open.
    func sampleTopApps(systemLoadW: Double?) {
        guard !appsSampling else { return }
        appsSampling = true
        let sysW = smc?.livePower().systemW ?? systemLoadW
        DispatchQueue.global(qos: .utility).async {
            let result = AppPowerSampler.sample(systemW: sysW)
            DispatchQueue.main.async {
                self.topApps = result
                self.appsSampling = false
            }
        }
    }

    func restoreNormal() {
        try? setCharging(true)
        try? setAdapter(true)
        _ = try? setFirmwareLimit(nil)
        adapterCutByUs = false
    }

    /// Sleep handling, so the limit holds overnight:
    /// - With an inhibit key or the firmware limit, the Mac stays on charger power and there
    ///   is nothing to do.
    /// - If the charger is cut (holding at the limit), it stays cut while asleep. Nothing can
    ///   re-check the battery until the next wake, so at 30% or below it is reconnected first.
    /// - If it's still charging below the limit, schedule a wake for about when it
    ///   reaches the limit, so the service can stop charging instead of going to 100%.
    func prepareForSleep() {
        guard let b = BatterySnapshot.read() else { return }

        if adapterCutByUs && b.percent <= 30 {
            try? setAdapter(true)
            adapterCutByUs = false
            bklog("Sleep: battery at \(b.percent)%, charger reconnected")
        } else if adapterCutByUs {
            bklog("Sleep: keeping charger cut at \(b.percent)%")
        }

        if case .chls = inhibit { return }   // the firmware stops at the limit by itself
        let limiting = cfg.enabled && !cfg.topUp && cfg.limit < 100
        if limiting && b.isCharging && b.percent < cfg.limit && b.amperageA > 0.05 {
            let mAhNeeded = Double(cfg.limit - b.percent) / 100 * Double(max(b.maxCapacity, 3000))
            let minutes = min(240, max(5, mAhNeeded / (b.amperageA * 1000) * 60 * 0.9))
            let when = Date().addingTimeInterval(minutes * 60)
            cancelScheduledWake()
            let r = IOPMSchedulePowerEvent(when as CFDate, "com.batterykit.daemon" as CFString, "wake" as CFString)
            if r == kIOReturnSuccess {
                scheduledWake = when
                bklog(String(format: "Sleep: charging, wake scheduled in %.0f min to stop at %d%%", minutes, cfg.limit))
            } else {
                bklog("Sleep: could not schedule wake (\(r))")
            }
        }
    }

    func cancelScheduledWake() {
        if let w = scheduledWake {
            IOPMCancelScheduledPowerEvent(w as CFDate, "com.batterykit.daemon" as CFString, "wake" as CFString)
            scheduledWake = nil
        }
    }

    func didWake() {
        cancelScheduledWake()
        tick()
        // Still charging below the limit and the Mac goes back to sleep? prepareForSleep schedules the next check.
    }

    func shutdown() {
        bklog("Stopping — restoring normal charging")
        restoreNormal()
        var st = BKStatus()
        st.updated = Date().timeIntervalSince1970
        st.method = methodName
        st.mode = "Stopped"
        st.detail = "Background service is not running"
        writeStatus(st)
    }

    // MARK: Main loop

    /// Reads the settings file. The app rewrites it in place, so a read can land in the
    /// middle of a write: a failed read keeps the settings in memory and tries again next
    /// time. Only a file that is missing, or still unreadable after 30 s, is written fresh.
    func loadConfig() {
        if let c = BKConfig.load() {
            cfg = c
            configFailures = 0
            return
        }
        configFailures += 1
        if !FileManager.default.fileExists(atPath: BKPaths.config) || configFailures >= 3 {
            if configFailures >= 3 { bklog("Settings file unreadable, rewriting it") }
            try? cfg.save()
            ensurePermissions()
            configFailures = 0
        }
    }

    func tick() {
        let now = Date().timeIntervalSince1970
        if !hasInhibit && !hasCut && now - lastProbe > 600 { probe() }
        loadConfig()

        var st = BKStatus()
        st.updated = now
        st.method = methodName
        st.canInhibit = hasInhibit
        st.canCutAdapter = hasCut
        st.keys = keyReport
        st.topApps = topApps

        guard let b = BatterySnapshot.read() else {
            st.mode = "No battery data"
            writeStatus(st)
            return
        }

        let justPlugged = b.externalConnected && !wasExternal
        if justPlugged { pluggedSince = now }
        let tempC = smcBatteryTemp() ?? (b.temperatureValid ? b.temperatureC : 0)
        st.batteryTempC = tempC > 0 ? tempC : nil

        let caps = self.caps
        let out = Policy.decide(cfg: cfg, caps: caps,
                                input: PolicyInput(percent: b.percent, tempC: tempC,
                                                   externalConnected: b.externalConnected,
                                                   justPlugged: justPlugged,
                                                   adapterCutByUs: adapterCutByUs,
                                                   fullyCharged: b.fullyCharged),
                                state: &state)
        if out.topUpFinished {
            cfg.topUp = false
            cfg.lastFullCharge = now
            try? cfg.save()
            bklog("Charge to 100% finished")
        }
        let pluggedIn = b.externalConnected || adapterCutByUs

        do {
            try setCharging(out.allowCharge)
            try setAdapter(out.adapterOn)
            adapterCutByUs = hasCut && !out.adapterOn
            if caps.stop != .nativeLimit && firmwareManaged {
                _ = try? setFirmwareLimit(nil)      // left over from a run where CHLS was in use
            }
            if caps.stop == .nativeLimit {
                // Two ways the firmware limit can fail on a given macOS: something keeps
                // resetting it, or it is accepted but charging runs past it anyway.
                let rewrote = try setFirmwareLimit(out.firmwareLimit)
                let sameTarget = out.firmwareLimit != nil && out.firmwareLimit == firmwareTarget
                firmwareTarget = out.firmwareLimit
                firmwareFights = (rewrote && sameTarget) ? firmwareFights + 1 : max(0, firmwareFights - 1)
                if let fl = out.firmwareLimit, fl < 100, b.isCharging, b.percent >= fl + 3 {
                    firmwareOvershoot += 1
                } else {
                    firmwareOvershoot = 0
                }
                if firmwareFights >= 12 {
                    rejectFirmwareLimit("macOS keeps resetting it")
                } else if firmwareOvershoot >= 6 {
                    rejectFirmwareLimit("charging went past the limit")
                }
            }
            if lastError != nil { bklog("Recovered") }
            lastError = nil
        } catch {
            if lastError != "\(error)" { bklog("Apply failed: \(error)") }
            lastError = "\(error)"
        }

        var mode = ""
        var detail = ""
        let limit = out.limit
        if !caps.canControl {
            mode = "Monitoring only"
            detail = "This macOS version blocks charge control. Analytics still work."
        } else if out.draining {
            mode = "Draining to \(limit)%"
            detail = "Charger disconnected in software, running on battery"
        } else if !pluggedIn {
            mode = "On battery"
            detail = cfg.enabled ? "Limit \(cfg.limit)%" : "Limiter off"
        } else if state.hot && !state.heatGaveUp {
            mode = "Paused — battery hot"
            if caps.stop == .none {
                detail = String(format: "%.1f°C · on battery while it cools, down to %d%% at most", tempC, out.heatFloor)
            } else {
                detail = String(format: "%.1f°C · resumes below %.0f°C", tempC, cfg.maxTempC - 2)
            }
        } else if cfg.enabled && cfg.topUp {
            mode = "Topping up to 100%"
            detail = "Goes back to the \(cfg.limit)% limit afterwards"
        } else if state.holding {
            if caps.stop == .none {
                mode = "Sailing"
                detail = "On battery until \(limit - out.gap)%, then charges back to \(limit)%"
            } else if caps.stop == .nativeLimit {
                mode = "Holding at \(limit)%"
                detail = "Mac runs on charger power, like Apple's own charge limit"
            } else {
                mode = "Holding at \(limit)%"
                detail = "Mac runs on charger power. Recharges below \(limit - out.gap)%"
            }
        } else if b.isCharging {
            mode = limit < 100 ? "Charging to \(limit)%" : "Charging"
            if state.heatGaveUp {
                detail = "Still warm, but charging so the battery doesn't run down further"
            } else if !cfg.enabled {
                detail = "Limiter off"
            }
        } else if !cfg.enabled {
            mode = "Limiter off"
            detail = "Charging normally to 100%"
        } else if out.allowCharge && out.adapterOn && b.externalConnected && b.percent < limit && b.percent < 99 {
            if now - pluggedSince < 180 {
                mode = "Starting to charge…"
                detail = "macOS can take a minute or two to start charging after you plug in"
            } else {
                mode = "Not charging"
                detail = "Check the charger (it needs enough watts) and that Optimized Battery Charging is off"
            }
        } else {
            mode = "Plugged in"
            detail = limit < 100 ? "Limit \(limit)%" : "Fully charged"
        }

        st.method = methodName          // may have changed if the firmware limit was dropped
        st.canInhibit = hasInhibit
        st.chargingAllowed = out.allowCharge
        st.adapterEnabled = out.adapterOn
        wasExternal = b.externalConnected
        st.mode = mode
        st.detail = detail
        st.lastError = lastError
        writeStatus(st)

        if now - lastHistory >= 120 {
            lastHistory = now
            var h = HistorySample(t: now, pct: b.percent, temp: tempC,
                                  watts: b.batteryWatts, charging: b.isCharging)
            h.health = b.healthValid ? b.healthPercent : nil
            h.cycles = Double(b.cycleCount)
            h.voltage = b.voltageV > 0 ? b.voltageV : nil
            h.capacity = b.maxCapacity > 0 ? Double(b.maxCapacity) : nil
            let live = smc?.livePower()
            h.inW = live?.inW ?? b.systemInW
            h.loadW = live?.systemW ?? b.systemLoadW
            h.apps = topApps
            appendHistory(h)
        }
        // Sampled shortly before each history row, so the row carries fresh numbers.
        if now - lastAppsSample >= 120 {
            lastAppsSample = now
            sampleTopApps(systemLoadW: b.systemLoadW)
        }
        if now - lastTrim >= 3600 {
            lastTrim = now
            trimHistory()
            trimLog()
        }
    }

    // MARK: Files

    func ensurePermissions() {
        let fm = FileManager.default
        try? fm.createDirectory(atPath: BKPaths.dir, withIntermediateDirectories: true,
                                attributes: [.posixPermissions: 0o755])
        if !fm.fileExists(atPath: BKPaths.config) { try? BKConfig().save() }
        // Only admin accounts may change charging settings (the menu bar app runs as the user).
        try? fm.setAttributes([.posixPermissions: 0o664, .ownerAccountName: "root",
                               .groupOwnerAccountName: "admin"], ofItemAtPath: BKPaths.config)
    }

    func writeStatus(_ st: BKStatus) {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? enc.encode(st) else { return }
        try? data.write(to: URL(fileURLWithPath: BKPaths.status), options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: BKPaths.status)
    }

    func appendHistory(_ s: HistorySample) {
        let line = s.csvLine + "\n"
        guard let data = line.data(using: .utf8) else { return }
        if let h = FileHandle(forWritingAtPath: BKPaths.history) {
            h.seekToEndOfFile()
            h.write(data)
            h.closeFile()
        } else {
            FileManager.default.createFile(atPath: BKPaths.history, contents: data,
                                           attributes: [.posixPermissions: 0o644])
        }
    }

    func trimHistory() {
        let cutoff = Date().timeIntervalSince1970 - 7 * 24 * 3600
        let kept = HistorySample.loadAll(since: cutoff)
        let text = kept.map { $0.csvLine }.joined(separator: "\n") + (kept.isEmpty ? "" : "\n")
        try? text.data(using: .utf8)?.write(to: URL(fileURLWithPath: BKPaths.history), options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: BKPaths.history)
    }

    /// Keeps the log from growing forever: past 512 KB, only the newest 128 KB stay.
    /// The file is rewritten in place because launchd holds it open for appending.
    func trimLog() {
        let fm = FileManager.default
        guard let size = (try? fm.attributesOfItem(atPath: BKPaths.log))?[.size] as? Int, size > 512 * 1024,
              let data = fm.contents(atPath: BKPaths.log),
              let h = FileHandle(forWritingAtPath: BKPaths.log) else { return }
        var tail = data.suffix(128 * 1024)
        if let nl = tail.firstIndex(of: 0x0A) { tail = tail.suffix(from: tail.index(after: nl)) }
        h.truncateFile(atOffset: 0)
        h.write(Data(tail))
        h.closeFile()
    }
}

// MARK: - Command line

let args = CommandLine.arguments
if args.count > 1 {
    switch args[1] {
    case "probe":
        guard getuid() == 0 else { print("Run with sudo: sudo batterykitd probe"); exit(1) }
        let c = Controller()
        print("BatteryKit \(bkVersion) — SMC probe")
        if let e = c.smcOpenError { print("SMC error: \(e)") }
        for (k, v) in c.keyReport.sorted(by: { $0.key < $1.key }) { print("  \(k): \(v)") }
        print("Control method: \(c.methodName)")
    case "status":
        print((try? String(contentsOfFile: BKPaths.status, encoding: .utf8)) ?? "No status file yet")
    case "release":
        guard getuid() == 0 else { print("Run with sudo"); exit(1) }
        Controller().restoreNormal()
        print("Normal charging restored (the service will re-apply your limit on its next cycle if still running).")
    case "version":
        print(bkVersion)
    default:
        print("Usage: batterykitd [probe|status|release|version]")
    }
    exit(0)
}

// MARK: - Daemon

guard getuid() == 0 else {
    print("batterykitd must run as root (it is started by launchd).")
    exit(1)
}

bklog("batterykitd \(bkVersion) starting")
var gController = Controller()
gController.ensurePermissions()

// Sleep / wake handling
var gRootPort: io_connect_t = 0
var gNotifyPort: IONotificationPortRef?
var gNotifier: io_object_t = 0
let msgCanSleep: UInt32 = 0xE0000270
let msgWillSleep: UInt32 = 0xE0000280
let msgPoweredOn: UInt32 = 0xE0000300

let powerCallback: IOServiceInterestCallback = { _, _, messageType, messageArgument in
    switch messageType {
    case msgCanSleep:
        IOAllowPowerChange(gRootPort, Int(bitPattern: messageArgument))
    case msgWillSleep:
        gController.prepareForSleep()
        IOAllowPowerChange(gRootPort, Int(bitPattern: messageArgument))
    case msgPoweredOn:
        bklog("Wake")
        gController.tick()
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { gController.didWake() }
    default:
        break
    }
}

gRootPort = IORegisterForSystemPower(nil, &gNotifyPort, powerCallback, &gNotifier)
if gRootPort != 0, let port = gNotifyPort {
    CFRunLoopAddSource(CFRunLoopGetMain(),
                       IONotificationPortGetRunLoopSource(port).takeUnretainedValue(),
                       .defaultMode)
} else {
    bklog("Warning: could not register for sleep notifications")
}

// React within a second when the charger is plugged in or pulled out.
let psCallback: IOPowerSourceCallbackType = { _ in
    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { gController.tick() }
}
if let src = IOPSNotificationCreateRunLoopSource(psCallback, nil)?.takeRetainedValue() {
    CFRunLoopAddSource(CFRunLoopGetMain(), src, .defaultMode)
}

// Clean exit: always hand charging back to macOS.
signal(SIGTERM, SIG_IGN)
signal(SIGINT, SIG_IGN)
var gSignalSources: [DispatchSourceSignal] = []
for sig in [SIGTERM, SIGINT] {
    let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
    src.setEventHandler {
        gController.shutdown()
        exit(0)
    }
    src.resume()
    gSignalSources.append(src)
}

gController.tick()
let gTimer = Timer(timeInterval: 10, repeats: true) { _ in gController.tick() }
RunLoop.main.add(gTimer, forMode: .common)
RunLoop.main.run()
