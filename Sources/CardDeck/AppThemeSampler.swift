import AppKit
import CoreGraphics
import ScreenCaptureKit
import SwiftUI

/// Live sampled primary surface color & polarity of a hosted desktop app's sidebar/adjacent panel.
struct SampledAppSurface: Equatable, Sendable {
    let red: Double
    let green: Double
    let blue: Double
    let isDark: Bool
    var sourceLabel: String = "左侧栏主色"
    var coveragePercent: Int = 0

    var color: Color {
        Color(nsColor: NSColor(srgbRed: red, green: green, blue: blue, alpha: 1.0))
    }

    var hexString: String {
        let r = min(255, max(0, Int(round(red * 255.0))))
        let g = min(255, max(0, Int(round(green * 255.0))))
        let b = min(255, max(0, Int(round(blue * 255.0))))
        return String(format: "#%02X%02X%02X", r, g, b)
    }

    /// Euclidean RGB distance used to avoid redundant UI refreshes for negligible 1-2 LSB jitter.
    func distance(to other: SampledAppSurface) -> Double {
        let dr = red - other.red
        let dg = green - other.green
        let db = blue - other.blue
        return sqrt(dr * dr + dg * dg + db * db)
    }
}

/// Samples the primary background color of the hosted app's entire sidebar region adjacent to CardDeck's rail
/// using ScreenCaptureKit ONLY when Screen Recording permission is already granted (`CGPreflightScreenCaptureAccess()`).
///
/// Key accuracy guarantees (v2.10.1):
/// 1. Uses shadow-free `desktopIndependentWindow` (`ignoreShadowsSingleWindow = true`) as the primary source so
///    background browsers, desktop wallpaper, popovers, hover HUDs, and window shadows can NEVER contaminate the color.
/// 2. Samples the full adjacent sidebar band (`10pt..min(240pt, 20% width)` on left dock, or corresponding right/top band)
///    rather than a narrow edge sliver, so selected-row pills, icons, text, and borders never outweigh the true sidebar backdrop.
/// 3. Extracts the largest 3D RGB surface cluster (+ ±1 neighbor average) in sRGB with alpha unpremultiplication.
/// 4. Only falls back to composited display capture when an app's sidebar is genuinely translucent macOS vibrancy (<60% opaque).
@MainActor
final class AppThemeSampler {
    private var cache: [UUID: SampledAppSurface] = [:]
    private var lastSampleTime: [UUID: TimeInterval] = [:]
    private var activeTask: Task<Void, Never>?

    func surface(for cardID: UUID?) -> SampledAppSurface? {
        guard let cardID else { return nil }
        return cache[cardID]
    }

    func invalidate(_ cardID: UUID) {
        cache.removeValue(forKey: cardID)
        lastSampleTime.removeValue(forKey: cardID)
    }

    func invalidateAll() {
        cache.removeAll()
        lastSampleTime.removeAll()
    }

    func sample(
        cardID: UUID,
        windowID: CGWindowID?,
        pid: pid_t? = nil,
        railPosition: RailPosition = .left,
        force: Bool = false,
        onUpdate: @escaping @MainActor () -> Void
    ) {
        // Strictly check preflight — never prompt the user for Screen Recording permission.
        guard CGPreflightScreenCaptureAccess() else { return }
        guard windowID != nil || pid != nil else { return }

        let now = ProcessInfo.processInfo.systemUptime
        // Passive re-checks run every 3.5s so live Light/Dark theme toggles inside an app adapt rapidly
        // while keeping WindowServer overhead negligible (<0.1% CPU).
        if !force, let last = lastSampleTime[cardID], now - last < 3.5 { return }
        lastSampleTime[cardID] = now

        let selfPID = ProcessInfo.processInfo.processIdentifier

        activeTask?.cancel()
        activeTask = Task { [weak self] in
            // Stage 1: Wait until the 120Hz droplet glide & focus handoff settle so ScreenCaptureKit never competes with switching.
            try? await Task.sleep(nanoseconds: force ? 220_000_000 : 100_000_000)
            guard !Task.isCancelled else { return }

            if let sampled = await Self.captureSidebarPrimarySurface(
                windowID: windowID,
                pid: pid,
                selfPID: selfPID,
                railPosition: railPosition
            ) {
                guard !Task.isCancelled, let self else { return }
                self.applyIfChanged(sampled, for: cardID, onUpdate: onUpdate)
            }

            // Stage 2 (on explicit switch/dock): Re-verify after ~1.0s to catch Electron/Tauri late theme hydration.
            guard force else { return }
            try? await Task.sleep(nanoseconds: 900_000_000)
            guard !Task.isCancelled else { return }
            if let settled = await Self.captureSidebarPrimarySurface(
                windowID: windowID,
                pid: pid,
                selfPID: selfPID,
                railPosition: railPosition
            ) {
                guard !Task.isCancelled, let self else { return }
                self.applyIfChanged(settled, for: cardID, onUpdate: onUpdate)
            }
        }
    }

    private func applyIfChanged(_ sampled: SampledAppSurface, for cardID: UUID, onUpdate: @escaping @MainActor () -> Void) {
        let previous = cache[cardID]
        if previous == nil || previous!.isDark != sampled.isDark || previous!.distance(to: sampled) > 0.008 {
            cache[cardID] = sampled
            onUpdate()
        }
    }

    func stop() {
        activeTask?.cancel()
        activeTask = nil
    }

    nonisolated private static func captureSidebarPrimarySurface(
        windowID: CGWindowID?,
        pid: pid_t?,
        selfPID: pid_t,
        railPosition: RailPosition
    ) async -> SampledAppSurface? {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            let window: SCWindow? = {
                if let windowID, let exact = content.windows.first(where: { $0.windowID == windowID }),
                   exact.frame.width >= 160, exact.frame.height >= 160 {
                    return exact
                }
                if let pid {
                    return content.windows
                        .filter {
                            $0.owningApplication?.processID == pid &&
                            $0.windowLayer == 0 &&
                            $0.frame.width >= 160 &&
                            $0.frame.height >= 160
                        }
                        .max(by: { ($0.frame.width * $0.frame.height) < ($1.frame.width * $1.frame.height) })
                }
                return nil
            }()
            guard let window else { return nil }

            // Primary path: shadow-free independent window capture of the full adjacent sidebar band.
            // Completely immune to background apps, wallpaper bleed, hover HUDs, and window drop shadows.
            let independent = await captureShadowFreeSidebar(window: window, railPosition: railPosition)
            if let surface = independent.surface, independent.opaqueRatio >= 0.60 {
                return surface
            }

            // Fallback path: only if the app's sidebar is genuinely translucent macOS vibrancy (<60% opaque),
            // sample the full sidebar band from the composited display (excluding CardDeck itself).
            if let composited = await captureCompositedDisplaySidebar(
                window: window,
                content: content,
                selfPID: selfPID,
                railPosition: railPosition
            ) {
                return composited
            }
            return independent.surface
        } catch {
            return nil
        }
    }

    nonisolated private static func captureShadowFreeSidebar(
        window: SCWindow,
        railPosition: RailPosition
    ) async -> (surface: SampledAppSurface?, opaqueRatio: Double) {
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let cfg = SCStreamConfiguration()
        cfg.ignoreShadowsSingleWindow = true
        cfg.showsCursor = false
        cfg.capturesAudio = false
        cfg.colorSpaceName = CGColorSpace.sRGB
        let scale = min(1.0, 720.0 / max(1.0, max(window.frame.width, window.frame.height)))
        cfg.width = max(160, Int((window.frame.width * scale).rounded()))
        cfg.height = max(160, Int((window.frame.height * scale).rounded()))

        guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg) else {
            return (nil, 0)
        }

        let w = Double(image.width)
        let h = Double(image.height)
        let crop: CGRect
        let label: String
        switch railPosition {
        case .left:
            // Full left sidebar region: 10pt .. min(240pt, 20% window width), avoiding traffic lights & bottom edge.
            let x0 = max(3.0, (10.0 * scale).rounded())
            let targetWidth = min(240.0, window.frame.width * 0.20)
            let x1 = min(w - 2.0, max(x0 + 20.0, (targetWidth * scale).rounded()))
            crop = CGRect(x: x0, y: h * 0.08, width: x1 - x0, height: h * 0.84)
            label = "应用左侧栏主色"
        case .right:
            let padRight = max(3.0, (10.0 * scale).rounded())
            let targetWidth = min(220.0, window.frame.width * 0.18)
            let x1 = max(24.0, w - padRight)
            let x0 = max(2.0, min(x1 - 20.0, w - (targetWidth * scale).rounded()))
            crop = CGRect(x: x0, y: h * 0.08, width: x1 - x0, height: h * 0.84)
            label = "应用右侧栏主色"
        case .top:
            let y0 = max(2.0, (6.0 * scale).rounded())
            let y1 = min(h - 2.0, max(y0 + 10.0, (44.0 * scale).rounded()))
            crop = CGRect(x: w * 0.12, y: y0, width: w * 0.78, height: y1 - y0)
            label = "应用顶栏主色"
        }

        return dominantSurfaceWithStats(from: image, cropRect: crop, sourceLabel: label)
    }

    /// Pure z-order occlusion check: returns true if any third-party normal-layer window sits above `targetWindowID`
    /// and overlaps more than 15% of `stripGlobal`, preventing composited fallback from sampling a foreign window.
    nonisolated static func isSamplingStripOccluded(
        targetWindowID: CGWindowID,
        targetPID: pid_t?,
        selfPID: pid_t,
        stripGlobal: CGRect,
        frontToBackWindows: [(windowID: CGWindowID, ownerPID: pid_t, layer: Int, bounds: CGRect)]
    ) -> Bool {
        let stripArea = max(1, stripGlobal.width * stripGlobal.height)
        for entry in frontToBackWindows {
            if entry.windowID == targetWindowID {
                return false
            }
            guard entry.layer == 0,
                  entry.ownerPID != selfPID,
                  entry.ownerPID != targetPID else { continue }
            let overlap = entry.bounds.intersection(stripGlobal)
            if !overlap.isNull && (overlap.width * overlap.height) / stripArea > 0.15 {
                return true
            }
        }
        return false
    }

    nonisolated private static func currentOnScreenWindowsFrontToBack() -> [(windowID: CGWindowID, ownerPID: pid_t, layer: Int, bounds: CGRect)] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        return list.compactMap { entry in
            guard let wid = entry[kCGWindowNumber as String] as? CGWindowID,
                  let pid = entry[kCGWindowOwnerPID as String] as? pid_t,
                  let layer = entry[kCGWindowLayer as String] as? Int,
                  let dict = entry[kCGWindowBounds as String] as? NSDictionary else { return nil }
            var rect = CGRect.zero
            guard CGRectMakeWithDictionaryRepresentation(dict, &rect) else { return nil }
            return (wid, pid, layer, rect)
        }
    }

    nonisolated private static func captureCompositedDisplaySidebar(
        window: SCWindow,
        content: SCShareableContent,
        selfPID: pid_t,
        railPosition: RailPosition
    ) async -> SampledAppSurface? {
        let winFrame = window.frame
        guard let display = content.displays.max(by: {
            let a = $0.frame.intersection(winFrame)
            let b = $1.frame.intersection(winFrame)
            let areaA = a.isNull ? 0 : a.width * a.height
            let areaB = b.isNull ? 0 : b.width * b.height
            return areaA < areaB
        }) else { return nil }

        let visibleWin = winFrame.intersection(display.frame)
        guard !visibleWin.isNull, visibleWin.width >= 160, visibleWin.height >= 160 else { return nil }

        let stripGlobal: CGRect
        switch railPosition {
        case .left:
            let x = visibleWin.minX + 12
            let w = min(210, max(60, visibleWin.width * 0.18))
            stripGlobal = CGRect(x: x, y: visibleWin.minY + visibleWin.height * 0.10, width: w, height: visibleWin.height * 0.80)
        case .right:
            let w = min(210, max(60, visibleWin.width * 0.18))
            let x = visibleWin.maxX - 12 - w
            stripGlobal = CGRect(x: x, y: visibleWin.minY + visibleWin.height * 0.10, width: w, height: visibleWin.height * 0.80)
        case .top:
            stripGlobal = CGRect(x: visibleWin.minX + visibleWin.width * 0.12, y: visibleWin.minY + 6, width: visibleWin.width * 0.78, height: 34)
        }

        let clamped = stripGlobal.intersection(display.frame)
        guard !clamped.isNull, clamped.width >= 16, clamped.height >= 16 else { return nil }

        // Refuse composited sampling if another app's window occludes the target sidebar strip.
        let zWindows = currentOnScreenWindowsFrontToBack()
        if isSamplingStripOccluded(
            targetWindowID: window.windowID,
            targetPID: window.owningApplication?.processID,
            selfPID: selfPID,
            stripGlobal: clamped,
            frontToBackWindows: zWindows
        ) {
            return nil
        }

        let localRect = CGRect(
            x: clamped.minX - display.frame.minX,
            y: clamped.minY - display.frame.minY,
            width: clamped.width,
            height: clamped.height
        )

        let selfApps = content.applications.filter { $0.processID == selfPID }
        let filter = SCContentFilter(display: display, excludingApplications: selfApps, exceptingWindows: [])
        let cfg = SCStreamConfiguration()
        cfg.sourceRect = localRect
        cfg.width = max(24, min(140, Int((localRect.width * 0.6).rounded())))
        cfg.height = max(24, min(320, Int((localRect.height * 0.6).rounded())))
        cfg.scalesToFit = true
        cfg.showsCursor = false
        cfg.capturesAudio = false
        cfg.colorSpaceName = CGColorSpace.sRGB

        guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg) else {
            return nil
        }
        return dominantSurface(from: image, cropRect: nil, sourceLabel: "毛玻璃实时主色")
    }

    /// Computes the dominant sidebar background color via a 3D quantized mode cluster + ±1 neighbor precision average
    /// (with alpha unpremultiplication), cleanly rejecting selected-row pills, text, icons, and vibrant accent badges.
    nonisolated static func dominantSurface(
        from image: CGImage,
        cropRect: CGRect? = nil,
        sourceLabel: String = "应用左侧栏主色"
    ) -> SampledAppSurface? {
        dominantSurfaceWithStats(from: image, cropRect: cropRect, sourceLabel: sourceLabel).surface
    }

    nonisolated private static func dominantSurfaceWithStats(
        from image: CGImage,
        cropRect: CGRect?,
        sourceLabel: String
    ) -> (surface: SampledAppSurface?, opaqueRatio: Double) {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return (nil, 0) }

        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return (nil, 0) }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

        let x0: Int
        let x1: Int
        let y0: Int
        let y1: Int
        if let cropRect {
            x0 = max(0, min(width - 1, Int(floor(cropRect.minX))))
            x1 = max(x0 + 1, min(width, Int(ceil(cropRect.maxX))))
            y0 = max(0, min(height - 1, Int(floor(cropRect.minY))))
            y1 = max(y0 + 1, min(height, Int(ceil(cropRect.maxY))))
        } else {
            x0 = 0; x1 = width; y0 = 0; y1 = height
        }

        struct Bucket {
            var count: Int = 0
            var weight: Int = 0
            var rSum: Int = 0
            var gSum: Int = 0
            var bSum: Int = 0
        }

        var buckets: [Int: Bucket] = [:]
        buckets.reserveCapacity(192)
        var opaqueCount = 0
        let totalPixels = max(1, (x1 - x0) * (y1 - y0))

        for y in y0..<y1 {
            let rowStart = y * width * 4
            for x in x0..<x1 {
                let i = rowStart + x * 4
                let a = pixels[i + 3]
                guard a >= 235 else { continue }
                let r: Int
                let g: Int
                let b: Int
                if a == 255 {
                    r = Int(pixels[i])
                    g = Int(pixels[i + 1])
                    b = Int(pixels[i + 2])
                } else {
                    let af = Double(a) / 255.0
                    r = min(255, Int(round(Double(pixels[i]) / af)))
                    g = min(255, Int(round(Double(pixels[i + 1]) / af)))
                    b = min(255, Int(round(Double(pixels[i + 2]) / af)))
                }
                opaqueCount += 1
                // Slightly downweight highly saturated UI accent badges/icons so neutral/tinted sidebar surfaces win cleanly,
                // while still allowing genuinely colored sidebars to dominate when they cover most of the area.
                let chroma = max(r, max(g, b)) - min(r, min(g, b))
                let wgt = chroma <= 42 ? 2 : 1
                let qr = r >> 2
                let qg = g >> 2
                let qb = b >> 2
                let key = (qr << 12) | (qg << 6) | qb
                var entry = buckets[key] ?? Bucket()
                entry.count += 1
                entry.weight += wgt
                entry.rSum += r
                entry.gSum += g
                entry.bSum += b
                buckets[key] = entry
            }
        }

        let opaqueRatio = Double(opaqueCount) / Double(totalPixels)
        guard opaqueCount >= 32, let peak = buckets.max(by: { $0.value.weight < $1.value.weight }) else {
            return (nil, opaqueRatio)
        }

        // Merge ±1 neighboring quantization buckets around the winning mode for sub-LSB RGB accuracy.
        let pr = (peak.key >> 12) & 0x3F
        let pg = (peak.key >> 6) & 0x3F
        let pb = peak.key & 0x3F
        var totalN = 0
        var totalR = 0
        var totalG = 0
        var totalB = 0
        for dr in -1...1 {
            let nr = pr + dr
            guard (0...63).contains(nr) else { continue }
            for dg in -1...1 {
                let ng = pg + dg
                guard (0...63).contains(ng) else { continue }
                for db in -1...1 {
                    let nb = pb + db
                    guard (0...63).contains(nb) else { continue }
                    let k = (nr << 12) | (ng << 6) | nb
                    if let b = buckets[k] {
                        totalN += b.count
                        totalR += b.rSum
                        totalG += b.gSum
                        totalB += b.bSum
                    }
                }
            }
        }

        guard totalN > 0 else { return (nil, opaqueRatio) }
        let r = Double(totalR) / Double(totalN) / 255.0
        let g = Double(totalG) / Double(totalN) / 255.0
        let b = Double(totalB) / Double(totalN) / 255.0
        let luminance = 0.2126 * r + 0.7152 * g + 0.0722 * b
        let coverage = Int(round(Double(totalN) / Double(opaqueCount) * 100.0))
        let surface = SampledAppSurface(
            red: r,
            green: g,
            blue: b,
            isDark: luminance < 0.48,
            sourceLabel: sourceLabel,
            coveragePercent: coverage
        )
        return (surface, opaqueRatio)
    }

    /// Backwards-compatible helper preserved for existing callers & unit tests.
    nonisolated static func robustMedianSurface(from image: CGImage) -> SampledAppSurface? {
        dominantSurface(from: image, cropRect: nil)
    }
}
