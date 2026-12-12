import AppKit
import ScreenCaptureKit

/// 창 미리보기 (화면 기록 권한이 있을 때만).
enum Thumbnails {
    private static var cache: [CGWindowID: NSImage] = [:]

    static func cached(_ id: CGWindowID) -> NSImage? { cache[id] }

    static func capture(ids: [CGWindowID], maxSize: CGSize, update: @escaping (CGWindowID, NSImage) -> Void) {
        guard Permissions.screenRecording, !ids.isEmpty else { return }
        Task.detached(priority: .userInitiated) {
            guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false) else { return }
            var byID: [CGWindowID: SCWindow] = [:]
            for w in content.windows { byID[w.windowID] = w }
            await withTaskGroup(of: Void.self) { group in
                for id in ids {
                    guard let w = byID[id], w.frame.width > 1, w.frame.height > 1 else { continue }
                    group.addTask {
                        let filter = SCContentFilter(desktopIndependentWindow: w)
                        let config = SCStreamConfiguration()
                        let scale = min(maxSize.width / w.frame.width, maxSize.height / w.frame.height, 1) * 2
                        config.width = max(2, Int(w.frame.width * scale))
                        config.height = max(2, Int(w.frame.height * scale))
                        config.showsCursor = false
                        config.ignoreShadowsSingleWindow = true
                        guard let cg = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) else { return }
                        let image = NSImage(cgImage: cg, size: NSSize(width: CGFloat(cg.width) / 2, height: CGFloat(cg.height) / 2))
                        await MainActor.run {
                            cache[id] = image
                            update(id, image)
                        }
                    }
                }
            }
        }
    }

    static func prune(keeping ids: Set<CGWindowID>) {
        cache = cache.filter { ids.contains($0.key) }
    }
}
