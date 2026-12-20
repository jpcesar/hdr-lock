import Foundation
import IOKit
import CoreGraphics

// MARK: - How this works (Apple Silicon)
//
// WindowServer (SkyLight) offers, for every display mode, a list of "output
// modes" — LinkDescriptions of 16 bytes:
//     { BitDepth, Range, EOTF, PixelEncoding }   (4 × UInt32)
//     Range:         1 = Full, 0 = Limited
//     EOTF:          0 = SDR, 2 = PQ (HDR10)
//     PixelEncoding: 0 = RGB, 1 = YCbCr 4:4:4, 2 = YCbCr 4:2:2
// SLSSetDisplayOutputMode asks WindowServer to switch to one of them. It turns
// macOS HDR on/off to match and saves the choice in
// com.apple.windowserver.displays.plist (LinkDescription).
//
// The DCP framebuffer (IOMobileFramebuffer) is only *read* here, to show
// what is really on the wire: writing to it directly needs privileges.

// MARK: - Private APIs

struct LinkDescription: Equatable, CustomStringConvertible {
    var bitDepth: UInt32 = 0
    var range: UInt32 = 0
    var eotf: UInt32 = 0
    var encoding: UInt32 = 0

    var description: String {
        let e = eotf == 2 ? "HDR10" : eotf == 1 ? "HLG" : "SDR"
        let enc: String
        switch encoding { case 0: enc = "RGB"; case 1: enc = "YCbCr 4:4:4"; case 2: enc = "YCbCr 4:2:2"; default: enc = "enc\(encoding)" }
        return "\(bitDepth)-bit \(e) \(enc) \(range == 1 ? "Full" : "Limited") Range"
    }
}

// Loaded at run time (dlopen/dlsym): nothing private is linked, so it builds with any
// SDK and works under the hardened runtime needed for notarization.
private enum Private {
    static let skyLight = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
    static let iomfb = dlopen("/System/Library/PrivateFrameworks/IOMobileFramebuffer.framework/IOMobileFramebuffer", RTLD_LAZY)

    static func fn<T>(_ lib: UnsafeMutableRawPointer?, _ name: String, as: T.Type) -> T? {
        guard let lib, let sym = dlsym(lib, name) else { return nil }
        return unsafeBitCast(sym, to: T.self)
    }

    static let getCurrentDisplayMode = fn(skyLight, "CGSGetCurrentDisplayMode",
        as: (@convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Int32>) -> Int32).self)
    static let getOutputModeCount = fn(skyLight, "SLSGetDisplayOutputModeCount",
        as: (@convention(c) (CGDirectDisplayID, Int32, UnsafeMutablePointer<Int32>) -> Int32).self)
    static let getOutputModeLinks = fn(skyLight, "SLSGetDisplayOutputModeLinkDescriptions",
        as: (@convention(c) (CGDirectDisplayID, Int32, UnsafeMutableRawPointer, UnsafeMutablePointer<Int32>, UnsafeMutablePointer<Int32>) -> Int32).self)
    // Takes the 16-byte LinkDescription by value: on arm64 that is two 64-bit registers.
    static let setOutputMode = fn(skyLight, "SLSSetDisplayOutputMode",
        as: (@convention(c) (CGDirectDisplayID, UInt64, UInt64) -> Int32).self)
    static let isHDREnabled = fn(skyLight, "SLSDisplayIsHDRModeEnabled",
        as: (@convention(c) (CGDirectDisplayID) -> Bool).self)
    static let fbOpen = fn(iomfb, "IOMobileFramebufferOpen",
        as: (@convention(c) (io_service_t, mach_port_t, UInt32, UnsafeMutablePointer<OpaquePointer?>) -> Int32).self)
    static let fbGetDigitalOutMode = fn(iomfb, "IOMobileFramebufferGetDigitalOutMode",
        as: (@convention(c) (OpaquePointer, UnsafeMutablePointer<UInt32>, UnsafeMutablePointer<UInt32>) -> Int32).self)

    static var available: Bool {
        getCurrentDisplayMode != nil && getOutputModeCount != nil && getOutputModeLinks != nil && setOutputMode != nil
    }
}

private func CGSGetCurrentDisplayMode(_ d: CGDirectDisplayID, _ m: UnsafeMutablePointer<Int32>) -> Int32 {
    Private.getCurrentDisplayMode?(d, m) ?? -1
}
private func SLSGetDisplayOutputModeCount(_ d: CGDirectDisplayID, _ mode: Int32, _ n: UnsafeMutablePointer<Int32>) -> Int32 {
    Private.getOutputModeCount?(d, mode, n) ?? -1
}
private func SLSGetDisplayOutputModeLinkDescriptions(_ d: CGDirectDisplayID, _ mode: Int32, _ buf: UnsafeMutablePointer<LinkDescription>, _ n: UnsafeMutablePointer<Int32>, _ cur: UnsafeMutablePointer<Int32>) -> Int32 {
    Private.getOutputModeLinks?(d, mode, UnsafeMutableRawPointer(buf), n, cur) ?? -1
}
private func SLSSetDisplayOutputMode(_ d: CGDirectDisplayID, _ lo: UInt64, _ hi: UInt64) -> Int32 {
    Private.setOutputMode?(d, lo, hi) ?? -1
}
private func SLSDisplayIsHDRModeEnabled(_ d: CGDirectDisplayID) -> Bool {
    Private.isHDREnabled?(d) ?? false
}
private func IOMobileFramebufferOpen(_ s: io_service_t, _ t: mach_port_t, _ type: UInt32, _ out: UnsafeMutablePointer<OpaquePointer?>) -> Int32 {
    Private.fbOpen?(s, t, type, out) ?? -1
}
private func IOMobileFramebufferGetDigitalOutMode(_ fb: OpaquePointer, _ c: UnsafeMutablePointer<UInt32>, _ t: UnsafeMutablePointer<UInt32>) -> Int32 {
    Private.fbGetDigitalOutMode?(fb, c, t) ?? -1
}

/// False if this macOS no longer has the private calls the app relies on.
var privateAPIsAvailable: Bool { Private.available }

// MARK: - Target

struct TargetSpec {
    let link = LinkDescription(bitDepth: 10, range: 1, eotf: 2, encoding: 0)
    var label: String { link.description }
}

enum ApplyResult: CustomStringConvertible {
    case alreadySet, changed, unavailable, failed(Int32)
    var description: String {
        switch self {
        case .alreadySet: return L("result.alreadySet")
        case .changed: return L("result.changed")
        case .unavailable: return L("result.unavailable")
        case .failed(let e): return L("result.failed", Int(e))
        }
    }
}

// MARK: - Displays (WindowServer side)

struct Display {
    let id: CGDirectDisplayID

    static func externals() -> [Display] {
        var n: UInt32 = 0
        CGGetOnlineDisplayList(0, nil, &n)
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(n))
        CGGetOnlineDisplayList(n, &ids, &n)
        return ids.prefix(Int(n))
            .filter { CGDisplayIsBuiltin($0) == 0 && CGDisplayIsActive($0) != 0 }
            .map(Display.init)
    }

    /// Output modes offered for the current display mode, and the index of the active one.
    func outputModes() -> (modes: [LinkDescription], current: Int)? {
        var mode: Int32 = 0
        guard CGSGetCurrentDisplayMode(id, &mode) == 0 else { return nil }
        var n: Int32 = 0
        guard SLSGetDisplayOutputModeCount(id, mode, &n) == 0, n > 0 else { return nil }
        var buf = [LinkDescription](repeating: LinkDescription(), count: Int(n))
        var count = n
        var current: Int32 = -1
        guard SLSGetDisplayOutputModeLinkDescriptions(id, mode, &buf, &count, &current) == 0 else { return nil }
        return (Array(buf.prefix(Int(count))), Int(current))
    }

    var currentLink: LinkDescription? {
        guard let o = outputModes(), o.current >= 0, o.current < o.modes.count else { return nil }
        return o.modes[o.current]
    }

    var hdrEnabled: Bool { SLSDisplayIsHDRModeEnabled(id) }

    var name: String {
        // Match by vendor/model against the framebuffers' product names when there is only one.
        Framebuffer.activeNames().count == 1 ? Framebuffer.activeNames()[0] : L("display.numbered", Int(id))
    }

    func apply(_ spec: TargetSpec) -> ApplyResult {
        guard let o = outputModes() else { return .unavailable }
        guard o.modes.contains(spec.link) else { return .unavailable }
        if o.current >= 0, o.current < o.modes.count, o.modes[o.current] == spec.link, hardwareMatches(spec) != false {
            return .alreadySet
        }
        let l = spec.link
        let r = SLSSetDisplayOutputMode(id, UInt64(l.bitDepth) | UInt64(l.range) << 32,
                                            UInt64(l.eotf) | UInt64(l.encoding) << 32)
        return r == 0 ? .changed : .failed(r)
    }

    /// What the cable is really carrying, read from the DCP. nil if it can't be told
    /// (no framebuffer, or several external displays and no way to pair them).
    func hardwareMatches(_ spec: TargetSpec) -> Bool? {
        guard Display.externals().count == 1, let hw = Framebuffer.activeHardwareModes().first, Framebuffer.activeHardwareModes().count == 1
        else { return nil }
        return hw.depth == Int(spec.link.bitDepth) && hw.encoding == 0 && hw.range == 0 && hw.eotf == Int(spec.link.eotf)
    }

    func isOK(_ spec: TargetSpec) -> Bool {
        currentLink == spec.link && hardwareMatches(spec) != false
    }

    /// Human label of the mode in use (hardware if readable, else WindowServer's view).
    var currentLabel: String {
        if Display.externals().count == 1, let hw = Framebuffer.activeHardwareModes().first { return hw.label }
        return currentLink?.description ?? "?"
    }
}

// MARK: - Framebuffer (read-only, hardware truth)

struct HardwareMode {
    let depth: Int, encoding: Int, range: Int, eotf: Int
    var label: String {
        let e = eotf == 2 ? "HDR10" : eotf == 1 ? "HLG" : "SDR"
        let enc: String
        switch encoding { case 0: enc = "RGB"; case 2: enc = "YCbCr 4:2:2"; case 3: enc = "YCbCr 4:4:4"; case 6: enc = "YCbCr 4:2:0"; default: enc = "enc\(encoding)" }
        return "\(depth)-bit \(e) \(enc) \(range == 0 ? "Full" : "Limited") Range"
    }
}

enum Framebuffer {
    private static var opened: [UInt64: OpaquePointer] = [:]

    static var getDigitalOutMode: ((OpaquePointer, UnsafeMutablePointer<UInt32>, UnsafeMutablePointer<UInt32>) -> Int32)? {
        Private.fbGetDigitalOutMode.map { f in { f($0, $1, $2) } }
    }

    static func forEachActive(_ body: (io_service_t, OpaquePointer?) -> Void) {
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOMobileFramebuffer"), &it) == KERN_SUCCESS else { return }
        defer { IOObjectRelease(it) }
        while case let s = IOIteratorNext(it), s != 0 {
            defer { IOObjectRelease(s) }
            let active = (IORegistryEntryCreateCFProperty(s, "NormalModeActive" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Bool) ?? false
            guard active, IORegistryEntryCreateCFProperty(s, "ColorElements" as CFString, kCFAllocatorDefault, 0) != nil else { continue }
            var eid: UInt64 = 0
            IORegistryEntryGetRegistryEntryID(s, &eid)
            if opened[eid] == nil {
                var ref: OpaquePointer? = nil
                if IOMobileFramebufferOpen(s, mach_task_self_, 0, &ref) == 0 { opened[eid] = ref }
            }
            body(s, opened[eid])
        }
    }

    static func activeNames() -> [String] {
        var out: [String] = []
        forEachActive { s, _ in
            let attrs = IORegistryEntryCreateCFProperty(s, "DisplayAttributes" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any]
            let prod = attrs?["ProductAttributes"] as? [String: Any]
            out.append(prod?["ProductName"] as? String ?? L("display.external"))
        }
        return out
    }

    static func activeHardwareModes() -> [HardwareMode] {
        var out: [HardwareMode] = []
        forEachActive { s, ref in
            guard let ref else { return }
            var c: UInt32 = 0, t: UInt32 = 0
            guard IOMobileFramebufferGetDigitalOutMode(ref, &c, &t) == 0,
                  let els = IORegistryEntryCreateCFProperty(s, "ColorElements" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [[String: Any]],
                  let e = els.first(where: { ($0["ID"] as? Int) == Int(c) }) else { return }
            out.append(HardwareMode(depth: e["Depth"] as? Int ?? 0, encoding: e["PixelEncoding"] as? Int ?? -1,
                                    range: e["DynamicRange"] as? Int ?? -1, eotf: e["EOTF"] as? Int ?? -1))
        }
        return out
    }
}
