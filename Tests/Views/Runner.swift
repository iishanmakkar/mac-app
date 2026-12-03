import SwiftUI
import CryptoKit
import Vision

@main struct ViewAudit {
    @MainActor static func main() async throws {
        _ = NSApplication.shared
        let suite = "Pacekiln.ViewTest." + UUID().uuidString
        let defaults = UserDefaults(suiteName:suite)!
        defer { defaults.removePersistentDomain(forName:suite) }
        let key = Curve25519.Signing.PrivateKey()
        let access = Purchases(usesAppStore:false,publicKey:key.publicKey.rawRepresentation,defaults:defaults)
        let gauge = Gauge(observe:false,purchases:access)
        gauge.samples = [Sampler().sample()]
        await gauge.measureAppEnergy()
        let window = NSWindow(contentRect:NSRect(x:0,y:0,width:1150,height:820),
                              styleMask:[.titled,.resizable],backing:.buffered,defer:false)
        let view = NSHostingView(rootView:Dashboard(gauge:gauge))
        window.contentView = view
        window.orderFront(nil)
        for tier in ["Free","Pro"] {
            if tier == "Pro" {
                let payload = try JSONEncoder().encode(DirectLicense(product:DirectLicense.product,id:UUID(),expiresAt:nil))
                await access.activate(payload.base64EncodedString() + "." + (try key.signature(for:payload)).base64EncodedString())
                precondition(access.hasPro)
            }
            let folder = URL(fileURLWithPath:"Screenshots/Tier-audit/" + tier,isDirectory:true)
            try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
            for page in Page.allCases {
                gauge.page = page
                try await Task.sleep(for:.milliseconds(400))
                view.layoutSubtreeIfNeeded()
                guard let bitmap = view.bitmapImageRepForCachingDisplay(in:view.bounds) else { fatalError("Missing bitmap") }
                view.cacheDisplay(in:view.bounds,to:bitmap)
                guard let png = bitmap.representation(using:.png,properties:[:]), let image = bitmap.cgImage else { fatalError("Missing rendered view") }
                try png.write(to:folder.appendingPathComponent(page.rawValue + ".png"))
                let read = VNRecognizeTextRequest()
                read.recognitionLevel = .fast
                try VNImageRequestHandler(cgImage:image).perform([read])
                let lines = (read.results ?? []).compactMap { $0.topCandidates(1).first?.string.lowercased() }
                let text = lines.joined(separator:" ")
                guard lines.count >= 3 else { fatalError("Empty capture: " + page.rawValue) }
                let locked = text.contains("included with pacekiln pro") || text.contains("view pacekiln pro")
                guard locked == (tier == "Free" && page.requiresPro) else { fatalError("Unexpected rendered gate: " + tier + " " + page.rawValue) }
            }
            print("PASS: rendered and checked every " + tier + " page")
        }
    }
}
