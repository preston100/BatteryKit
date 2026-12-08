import Foundation

// The charging decision, kept free of hardware access so it can be unit-tested
// (see Tests/PolicyTests.swift). The daemon feeds it readings and applies the result.

/// How this Mac lets us stop charging while it stays on charger power.
enum StopMethod: Equatable {
    case none          // not possible: the only tool left is cutting the charger
    case inhibit       // a charge-inhibit key (CHTE / CH0C)
    case nativeLimit   // the firmware's own charge-limit key (CHLS), same as Apple's Charge Limit
}

struct PolicyCaps: Equatable {
    var stop: StopMethod = .none
    var canCut = false
    var canControl: Bool { stop != .none || canCut }
}

struct PolicyInput {
    var percent: Int
    var tempC: Double = 0              // 0 = unknown
    var externalConnected = false
    var justPlugged = false            // charger connected since the last decision
    var adapterCutByUs = false
    var fullyCharged = false
}

/// Carried from one decision to the next.
struct PolicyState: Equatable {
    var holding = false                // at the limit, waiting for the recharge point
    var hot = false                    // heat protection is pausing charging
    var heatGaveUp = false             // cut-only Macs: drained far enough, charge despite the heat
}

struct PolicyOutput: Equatable {
    var allowCharge = true
    var adapterOn = true
    /// nativeLimit Macs: the limit to program into the firmware; nil = hand it back to macOS.
    var firmwareLimit: Int? = nil
    var topUpFinished = false
    var limit = 100                    // limit in force right now (100 = none)
    var gap = 5                        // recharge gap in force
    var draining = false               // "Drain to limit" is running
    var heatFloor = 0                  // cut-only Macs: heat pause stops draining here
}

enum Policy {
    /// Never run the battery down below this on our own.
    static let safetyFloor = 10
    /// Smallest end threshold the firmware limit key accepts.
    static let minFirmwareLimit = 10

    static func decide(cfg: BKConfig, caps: PolicyCaps, input: PolicyInput,
                       state: inout PolicyState) -> PolicyOutput {
        var out = PolicyOutput()
        guard caps.canControl else {
            state = PolicyState()
            return out
        }

        var topUp = cfg.enabled && cfg.topUp
        if topUp && (input.percent >= 100 || input.fullyCharged) {
            out.topUpFinished = true
            topUp = false
        }

        // A limit of 100 means "don't limit": never hold, sail or cut at 100%.
        let limit = (cfg.enabled && !topUp) ? min(100, max(50, cfg.limit)) : 100
        let limiting = limit < 100
        let gap = caps.stop == .none ? max(3, cfg.sailingGap) : cfg.sailingGap
        let pluggedIn = input.externalConnected || input.adapterCutByUs
        out.limit = limit
        out.gap = gap

        // Heat protection works on its own, whether or not the limiter is on.
        if cfg.heatProtection && input.tempC > 0 {
            if input.tempC >= cfg.maxTempC { state.hot = true }
            else if input.tempC <= cfg.maxTempC - 2 { state.hot = false }
        } else {
            state.hot = false
        }
        if !state.hot { state.heatGaveUp = false }

        if limiting {
            // Plugging the charger in always charges up to the limit; the recharge gap
            // only applies while it stays plugged in.
            if input.justPlugged && !input.adapterCutByUs { state.holding = false }
            if input.percent >= limit { state.holding = true }
            else if input.percent <= limit - gap { state.holding = false }
        } else {
            state.holding = false
        }

        switch caps.stop {
        case .inhibit:
            out.allowCharge = !state.holding && !state.hot

        case .nativeLimit:
            // The firmware holds the limit itself, on charger power, exactly like Apple's
            // Charge Limit. To pause for heat, the limit is pulled down to the current level.
            if state.hot {
                out.firmwareLimit = min(limit, max(minFirmwareLimit, input.percent))
                out.allowCharge = false
            } else if cfg.enabled {
                out.firmwareLimit = limit
                out.allowCharge = !state.holding
            } else {
                out.firmwareLimit = nil
            }

        case .none:
            // The only way to stop charging is to cut the charger, so the Mac runs on battery.
            // Pausing for heat that way must not drain the battery far: stop at a floor.
            out.heatFloor = max(20, limit - 20)
            if state.hot && input.percent <= out.heatFloor { state.heatGaveUp = true }
            let heatPause = state.hot && !state.heatGaveUp
            out.allowCharge = !state.holding && !heatPause
            if !out.allowCharge && pluggedIn { out.adapterOn = false }
        }

        if cfg.dischargeToLimit && caps.canCut && limiting && input.percent > limit && pluggedIn {
            out.adapterOn = false
            out.draining = true
        }

        if input.percent <= safetyFloor {
            out.allowCharge = true
            out.adapterOn = true
            out.draining = false
            if out.firmwareLimit != nil { out.firmwareLimit = limit }
        }
        return out
    }
}
