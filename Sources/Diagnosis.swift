import Foundation
import IOKit

// Explains why the target mode isn't available, from what the display advertises
// (ColorElements / TimingElements on its DCP framebuffer) and from the physical link
// (IOPortTransportStateDisplayPort: port type, lanes, link rate).

struct LinkInfo {
    let portType: String      // "USB-C", "HDMI", …
    let lanes: Int
    let rateDescription: String   // "5.4 Gbps (HBR2)"
    let gbpsPerLane: Double

    /// Usable payload: 8b/10b coding up to HBR3, 128b/132b for UHBR.
    var usableGbps: Double { Double(lanes) * gbpsPerLane * (gbpsPerLane >= 10 ? 128.0 / 132.0 : 0.8) }
    var isHDMI: Bool { portType.uppercased().contains("HDMI") }

    static func active() -> [LinkInfo] {
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOPortTransportStateDisplayPort"), &it) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(it) }
        var out: [LinkInfo] = []
        while case let s = IOIteratorNext(it), s != 0 {
            defer { IOObjectRelease(s) }
            func prop(_ k: String) -> Any? { IORegistryEntryCreateCFProperty(s, k as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() }
            let lanes = prop("LaneCount") as? Int ?? 0
            guard lanes > 0 else { continue }
            let desc = prop("LinkRateDescription") as? String ?? "?"
            let gbps = Double(desc.split(separator: " ").first ?? "") ?? 0
            out.append(LinkInfo(portType: prop("ParentPortTypeDescription") as? String ?? "?",
                                lanes: lanes, rateDescription: desc, gbpsPerLane: gbps))
        }
        return out
    }
}

/// One timing the display offers, and whether the target color mode is allowed with it.
struct TimingInfo {
    let width: Int, height: Int, hz: Int
    let totalH: Int, totalV: Int
    let targetAllowed: Bool
    /// Bits per second for 10-bit RGB (30 bits per pixel), including blanking.
    var gbpsFor10BitRGB: Double { Double(totalH * totalV) * Double(hz) * 30 / 1e9 }
}

struct DisplayCapabilities {
    let advertisesHDR10: Bool
    let advertisesTarget: Bool
    let bestHDR10Label: String?
    let current: TimingInfo?
    let sameResolution: [TimingInfo]
    let isHDMIDownstream: Bool

    private static func isTarget(_ e: [String: Any]) -> Bool {
        (e["IsVirtual"] as? Int ?? 0) == 0 && e["Depth"] as? Int == 10 && e["PixelEncoding"] as? Int == 0
            && e["DynamicRange"] as? Int == 0 && e["EOTF"] as? Int == 2
    }

    /// Reads the single active external framebuffer (nil if there isn't exactly one).
    static func read() -> DisplayCapabilities? {
        var result: [DisplayCapabilities] = []
        Framebuffer.forEachActive { s, ref in
            func prop(_ k: String) -> Any? { IORegistryEntryCreateCFProperty(s, k as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() }
            let colors = prop("ColorElements") as? [[String: Any]] ?? []
            let real = colors.filter { ($0["IsVirtual"] as? Int ?? 0) == 0 }
            let hdr10 = real.filter { $0["EOTF"] as? Int == 2 }
            let best = hdr10.max { ($0["Score"] as? Int ?? 0) < ($1["Score"] as? Int ?? 0) }.map {
                HardwareMode(depth: $0["Depth"] as? Int ?? 0, encoding: $0["PixelEncoding"] as? Int ?? -1,
                             range: $0["DynamicRange"] as? Int ?? -1, eotf: 2).label
            }

            var currentTiming: UInt32 = 0
            if let ref, let get = Framebuffer.getDigitalOutMode {
                var c: UInt32 = 0
                _ = get(ref, &c, &currentTiming)
            }
            func info(_ t: [String: Any]) -> TimingInfo? {
                guard let h = t["HorizontalAttributes"] as? [String: Any], let v = t["VerticalAttributes"] as? [String: Any] else { return nil }
                let modes = t["ColorModes"] as? [[String: Any]] ?? []
                let unsafe = Set(t["UnsafeColorElementIDs"] as? [Int] ?? [])
                let allowed = modes.contains { isTarget($0) && !unsafe.contains($0["ID"] as? Int ?? -1) }
                let rate = (v["SyncRate"] as? Int ?? 0)   // 16.16 fixed point, Hz
                return TimingInfo(width: h["Active"] as? Int ?? 0, height: v["Active"] as? Int ?? 0,
                                  hz: Int((Double(rate) / 65536).rounded()),
                                  totalH: h["Total"] as? Int ?? 0, totalV: v["Total"] as? Int ?? 0,
                                  targetAllowed: allowed)
            }
            let timings = prop("TimingElements") as? [[String: Any]] ?? []
            let cur = timings.first { ($0["ID"] as? Int).map(UInt32.init) == currentTiming }.flatMap(info)
            let same = cur.map { c in
                timings.compactMap(info).filter { $0.width == c.width && $0.height == c.height }
            } ?? []
            let transport = prop("Transport") as? [String: Any]
            result.append(DisplayCapabilities(
                advertisesHDR10: !hdr10.isEmpty,
                advertisesTarget: real.contains(where: isTarget),
                bestHDR10Label: best,
                current: cur,
                sameResolution: same,
                isHDMIDownstream: (transport?["Downstream"] as? String)?.uppercased() == "HDMI"))
        }
        return result.count == 1 ? result[0] : nil
    }

    /// Distinct refresh rates (highest first) at the current resolution where the target works.
    var workingRates: [Int] {
        Array(Set(sameResolution.filter(\.targetAllowed).map(\.hz))).sorted(by: >)
    }
}

enum Diagnosis {
    /// Human, localized reasons why the target mode isn't available. Empty if it is.
    static func reasons(for display: Display, spec: TargetSpec) -> [String] {
        if let o = display.outputModes(), o.modes.contains(spec.link) { return [] }
        guard let caps = DisplayCapabilities.read(), Display.externals().count == 1 else {
            return [L("why.unknown")]
        }
        if !caps.advertisesHDR10 { return [L("why.noHDR")] }
        if !caps.advertisesTarget {
            return [L("why.noRGB10", caps.bestHDR10Label ?? "—")]
        }
        guard let cur = caps.current else { return [L("why.unknown")] }
        if cur.targetAllowed { return [L("why.macOS")] }

        // The display can do it, just not at this resolution/refresh rate: almost always bandwidth.
        var out = [L("why.bandwidth", "\(cur.width)×\(cur.height)", cur.hz, cur.gbpsFor10BitRGB)]
        let links = LinkInfo.active()
        let link = links.count == 1 ? links[0] : nil
        if caps.isHDMIDownstream || link?.isHDMI == true {
            out.append(L("why.hdmi"))
        } else if let link {
            out.append(L("why.dpLink", link.lanes, link.rateDescription, link.usableGbps))
            if link.lanes < 4 { out.append(L("why.dpLanes", link.lanes)) }
            // What 4 lanes at HBR3 (DisplayPort 1.4) would carry: 4 × 8.1 Gbps × 8/10.
            let hbr3 = 4 * 8.1 * 0.8
            if link.gbpsPerLane < 8.1 {
                // The Mac can do HBR3, so a slower link means the display or the cable stops
                // there. macOS doesn't say which (the sink's max rate isn't exposed).
                if cur.gbpsFor10BitRGB <= hbr3 { out.append(L("why.dpUpgrade", hbr3)) }
                if let best = caps.workingRates.first { out.append(L("why.dp12Limit", best)) }
            }
        }
        let rates = caps.workingRates
        if !rates.isEmpty { out.append(L("why.otherRates", rates.map(String.init).joined(separator: ", "))) }
        return out
    }

    /// Full report for `--diagnose`: link, bandwidth per refresh rate, and any reasons.
    static func report(for display: Display, spec: TargetSpec) -> [String] {
        var out: [String] = []
        let links = LinkInfo.active()
        for l in links {
            out.append(l.isHDMI ? L("diag.hdmiPort") : L("why.dpLink", l.lanes, l.rateDescription, l.usableGbps))
        }
        if let caps = DisplayCapabilities.read() {
            out.append(L("diag.advertises", caps.advertisesTarget ? L("diag.yes") : L("diag.no")))
            let usable = links.count == 1 ? links[0].usableGbps : nil
            let byHz = Dictionary(grouping: caps.sameResolution, by: \.hz).compactMap { $0.value.first }.sorted { $0.hz > $1.hz }
            for t in byHz {
                let fits = usable.map { t.gbpsFor10BitRGB <= $0 }
                out.append(String(format: "  %@ @ %3d Hz  %5.1f Gbit/s  %@%@", locale: Locale.current,
                                  "\(t.width)×\(t.height)", t.hz, t.gbpsFor10BitRGB,
                                  t.targetAllowed ? "✓" : "✗",
                                  t.hz == caps.current?.hz ? "  ← \(L("diag.current"))" : (fits == false ? "  (\(L("diag.tooMuch")))" : "")))
            }
        }
        let r = reasons(for: display, spec: spec)
        out.append(contentsOf: r.isEmpty ? [L("why.ok")] : [L("why.title")] + r.map { "  • " + $0 })
        return out
    }
}
