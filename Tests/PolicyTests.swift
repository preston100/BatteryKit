import Foundation

// Unit tests for the charging policy. Run with: bash Tests/run.sh

var failures = 0
func check(_ cond: Bool, _ name: String, line: Int = #line) {
    if cond { print("  ok   \(name)") } else { failures += 1; print("  FAIL \(name) (line \(line))") }
}

func cfg(limit: Int = 80, enabled: Bool = true, heat: Bool = false, maxTemp: Double = 35,
         gap: Int = 5, topUp: Bool = false, drain: Bool = false) -> BKConfig {
    var c = BKConfig()
    c.limit = limit; c.enabled = enabled; c.heatProtection = heat; c.maxTempC = maxTemp
    c.sailingGap = gap; c.topUp = topUp; c.dischargeToLimit = drain
    return c
}
func input(_ pct: Int, temp: Double = 30, plugged: Bool = true, justPlugged: Bool = false,
           cut: Bool = false, full: Bool = false) -> PolicyInput {
    PolicyInput(percent: pct, tempC: temp, externalConnected: plugged, justPlugged: justPlugged,
                adapterCutByUs: cut, fullyCharged: full)
}

let cutOnly = PolicyCaps(stop: .none, canCut: true)
let inhibit = PolicyCaps(stop: .inhibit, canCut: true)
let native = PolicyCaps(stop: .nativeLimit, canCut: true)

print("Cut-only Macs")
do {
    var s = PolicyState()
    var o = Policy.decide(cfg: cfg(), caps: cutOnly, input: input(70), state: &s)
    check(o.allowCharge && o.adapterOn, "charges below the limit")
    o = Policy.decide(cfg: cfg(), caps: cutOnly, input: input(80), state: &s)
    check(!o.adapterOn && s.holding, "cuts the charger at the limit")
    o = Policy.decide(cfg: cfg(), caps: cutOnly, input: input(77, plugged: false, cut: true), state: &s)
    check(!o.adapterOn, "keeps sailing inside the gap")
    o = Policy.decide(cfg: cfg(), caps: cutOnly, input: input(75, plugged: false, cut: true), state: &s)
    check(o.adapterOn && o.allowCharge, "reconnects at limit minus gap")

    s = PolicyState()
    o = Policy.decide(cfg: cfg(limit: 100), caps: cutOnly, input: input(100), state: &s)
    check(o.adapterOn && o.allowCharge && !s.holding, "limit 100 never cuts the charger")

    s = PolicyState()
    o = Policy.decide(cfg: cfg(gap: 1), caps: cutOnly, input: input(80), state: &s)
    check(o.gap == 3, "gap is at least 3 when sailing")

    s = PolicyState(holding: true)
    o = Policy.decide(cfg: cfg(), caps: cutOnly, input: input(10, plugged: false, cut: true), state: &s)
    check(o.adapterOn && o.allowCharge, "safety floor reconnects at 10%")
}

print("Heat protection, cut-only")
do {
    var s = PolicyState()
    var o = Policy.decide(cfg: cfg(heat: true), caps: cutOnly, input: input(70, temp: 36), state: &s)
    check(!o.adapterOn && s.hot, "pauses when hot above the floor")
    check(o.heatFloor == 60, "floor is limit minus 20")
    o = Policy.decide(cfg: cfg(heat: true), caps: cutOnly, input: input(60, temp: 36, plugged: false, cut: true), state: &s)
    check(o.adapterOn && o.allowCharge && s.heatGaveUp, "stops draining at the floor and charges")
    o = Policy.decide(cfg: cfg(heat: true), caps: cutOnly, input: input(63, temp: 36), state: &s)
    check(o.adapterOn, "does not flip back to draining while still hot")
    o = Policy.decide(cfg: cfg(heat: true), caps: cutOnly, input: input(63, temp: 32), state: &s)
    check(!s.hot && !s.heatGaveUp && o.allowCharge, "resets once cooled 2 degrees below")

    s = PolicyState()
    o = Policy.decide(cfg: cfg(enabled: false, heat: true), caps: cutOnly, input: input(90, temp: 40), state: &s)
    check(!o.adapterOn && o.heatFloor == 80, "works with the limiter off (floor 80)")
    s = PolicyState()
    o = Policy.decide(cfg: cfg(heat: true), caps: cutOnly, input: input(60, temp: 0), state: &s)
    check(o.allowCharge && !s.hot, "unknown temperature never pauses")
}

print("Inhibit Macs")
do {
    var s = PolicyState()
    var o = Policy.decide(cfg: cfg(), caps: inhibit, input: input(80), state: &s)
    check(!o.allowCharge && o.adapterOn, "holds on charger power at the limit")
    o = Policy.decide(cfg: cfg(), caps: inhibit, input: input(78), state: &s)
    check(!o.allowCharge, "still holding inside the gap")
    o = Policy.decide(cfg: cfg(), caps: inhibit, input: input(78, justPlugged: true), state: &s)
    check(o.allowCharge, "plugging in charges back up to the limit")
    s = PolicyState()
    o = Policy.decide(cfg: cfg(heat: true), caps: inhibit, input: input(20, temp: 40), state: &s)
    check(!o.allowCharge && o.adapterOn, "heat pause stays on charger power")
    s = PolicyState()
    o = Policy.decide(cfg: cfg(drain: true), caps: inhibit, input: input(90), state: &s)
    check(!o.adapterOn && o.draining, "drain to limit cuts the charger above the limit")
    o = Policy.decide(cfg: cfg(drain: true), caps: inhibit, input: input(80, plugged: false, cut: true), state: &s)
    check(o.adapterOn && !o.draining && !o.allowCharge, "drain stops at the limit and holds")
}

print("Firmware limit Macs")
do {
    var s = PolicyState()
    var o = Policy.decide(cfg: cfg(), caps: native, input: input(70), state: &s)
    check(o.firmwareLimit == 80 && o.adapterOn, "programs the limit, charger stays on")
    o = Policy.decide(cfg: cfg(), caps: native, input: input(85), state: &s)
    check(o.firmwareLimit == 80 && o.adapterOn, "above the limit: still no cut")
    o = Policy.decide(cfg: cfg(enabled: false), caps: native, input: input(85), state: &s)
    check(o.firmwareLimit == nil, "limiter off hands the limit back to macOS")
    o = Policy.decide(cfg: cfg(topUp: true), caps: native, input: input(85), state: &s)
    check(o.firmwareLimit == 100 && !o.topUpFinished, "top-up raises the limit to 100")
    o = Policy.decide(cfg: cfg(topUp: true), caps: native, input: input(100), state: &s)
    check(o.topUpFinished && o.firmwareLimit == 80, "top-up finishes at 100 and the limit returns")
    s = PolicyState()
    o = Policy.decide(cfg: cfg(heat: true), caps: native, input: input(62, temp: 40), state: &s)
    check(o.firmwareLimit == 62 && o.adapterOn, "heat pause pulls the limit to the current level")
    s = PolicyState()
    o = Policy.decide(cfg: cfg(enabled: false, heat: true), caps: native, input: input(5, temp: 40), state: &s)
    check(o.firmwareLimit == 100, "safety floor lifts a heat pause")
}

print("No control")
do {
    var s = PolicyState(holding: true, hot: true)
    let o = Policy.decide(cfg: cfg(heat: true), caps: PolicyCaps(), input: input(90, temp: 45), state: &s)
    check(o.allowCharge && o.adapterOn && s == PolicyState(), "does nothing and clears state")
}

print(failures == 0 ? "\nAll policy tests passed." : "\n\(failures) test(s) FAILED.")
exit(failures == 0 ? 0 : 1)
