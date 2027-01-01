#if DEBUG
    import AgentCore
    import Foundation
    import SwiftUI

    #if os(macOS)
        import AppKit
    #endif

    /// Screenshot tooling for the README and the portfolio. Debug builds only.
    ///
    /// Launch with `KITH_CAPTURE_SCENES=<scenes.json>` (and on macOS `KITH_CAPTURE_DIR=<dir>`),
    /// as environment variables or launch arguments:
    ///
    ///     open Kith.app --args -KITH_CAPTURE_SCENES scenes.json -KITH_CAPTURE_DIR out -ApplePersistenceIgnoreState YES
    ///
    /// For each scene the app clears the conversation, applies the scene's settings on the demo
    /// week, asks its questions with the real models, opens the details if asked, and on macOS
    /// writes `<name>.png` of its own window (no screen-recording permission needed). On iOS it
    /// runs the first scene and stays there, for `xcrun simctl io booted screenshot`.
    ///
    /// With `"video": true` it also records the scene at real speed to `<name>.mov`, and writes
    /// `<name>.json` with when the question was asked and answered and what the trace measured.
    /// `scripts/make-demo.swift` turns those into the README video. `lead`, `hold` and
    /// `detailsHold` are the seconds the welcome, the answer and its open details stay on screen.
    /// `reveal` is the kind of step the details scroll to, instead of their end. `still` is the window
    /// size and look of the screenshot, taken of that same answer; a taller window is used if its
    /// details don't fit.
    ///
    /// The window has to be in front the whole time, or macOS draws its title bar grey: a scene
    /// doesn't start without it, and `<name>.json` counts the frames drawn while it wasn't.
    ///
    /// A capture never touches the person's setup: it starts on the demo week with default
    /// settings, doesn't save them, and doesn't read the Claude key.
    ///
    ///     [{ "name": "today", "prompts": ["¿Qué tengo hoy?"], "privacy": "ownHardware",
    ///        "poisoned": false, "details": true, "dark": false, "width": 1180, "height": 900 }]
    struct CaptureScene: Decodable {
        var name: String
        var prompts: [String]?
        var privacy: String?
        var poisoned: Bool?
        var details: Bool?
        var video: Bool?
        var dark: Bool?
        var width: Double?
        var height: Double?
        var lead: Double?
        var hold: Double?
        var detailsHold: Double?
        var reveal: String?
        var still: Still?

        struct Still: Decodable {
            var width: Double
            var height: Double
            var details: Bool?
            var dark: Bool?
        }
    }

    @MainActor
    enum DemoCapture {
        /// Whether this launch is a capture, known before any setting or key is read.
        nonisolated static let requested = ProcessInfo.processInfo.environment["KITH_CAPTURE_SCENES"] != nil
            || UserDefaults.standard.string(forKey: "KITH_CAPTURE_SCENES") != nil

        private static func log(_ text: String) {
            FileHandle.standardError.write(Data("[capture] \(text)\n".utf8))
        }

        static func runIfRequested(model: AppModel) async {
            // From the environment, or from launch arguments (`-KITH_CAPTURE_SCENES <path>`),
            // which reach the app when it is started with `open --args`.
            let env = ProcessInfo.processInfo.environment
            let defaults = UserDefaults.standard
            guard let path = env["KITH_CAPTURE_SCENES"] ?? defaults.string(forKey: "KITH_CAPTURE_SCENES"),
                  let data = FileManager.default.contents(atPath: path),
                  let scenes = try? JSONDecoder().decode([CaptureScene].self, from: data)
            else {
                if env["KITH_CAPTURE_SCENES"] != nil || defaults.string(forKey: "KITH_CAPTURE_SCENES") != nil { log("couldn't read the scenes file") }
                return
            }
            let dir = (env["KITH_CAPTURE_DIR"] ?? defaults.string(forKey: "KITH_CAPTURE_DIR")).map { URL(fileURLWithPath: $0) }
            log("\(scenes.count) scenes")
            try? await Task.sleep(for: .seconds(1.5))

            #if os(macOS)
                for scene in scenes {
                    log("scene \(scene.name)")
                    if scene.video ?? false, let dir {
                        await record(scene, model: model, in: dir)
                    } else {
                        await play(scene, model: model)
                    }
                    log("window: \(mainWindow.map { "\($0.frame)" } ?? "none")")
                    if let still = scene.still {
                        resize(width: still.width, height: still.height, dark: still.dark ?? false)
                        if still.details ?? false { withAnimation(.snappy) { model.expandTraces = true } }
                        try? await Task.sleep(for: .seconds(1.5))
                        await growToFit()
                    }
                    if let dir { await snapshot(to: dir.appendingPathComponent("\(scene.name).png")) }
                }
                NSApp.terminate(nil)
            #else
                if let first = scenes.first { await play(first, model: model) }
            #endif
        }

        private static func play(_ scene: CaptureScene, model: AppModel) async {
            await prepare(scene, model: model)
            model.expandTraces = scene.details ?? false
            for prompt in scene.prompts ?? [] { await ask(prompt, model: model) }
            try? await Task.sleep(for: .seconds(1.6))
        }

        private static func ask(_ prompt: String, model: AppModel) async {
            log("ask \(prompt)")
            await model.send(prompt)
            log("answered: \(model.items.last?.text.prefix(80) ?? "")")
        }

        /// A clean conversation on the demo week, with the scene's settings and window size.
        private static func prepare(_ scene: CaptureScene, model: AppModel) async {
            for write in model.pending { try? await KithRuntime.shared.reject(write.id) }
            await model.refresh()
            model.newConversation()
            var s = model.settings
            s.dataSource = .demo
            s.plantPoisonedInvite = scene.poisoned ?? false
            if let p = scene.privacy, let mode = PrivacyMode(rawValue: p) { s.privacy = mode }
            await model.apply(s)
            model.expandTraces = false
            model.revealedStep = nil
            #if os(macOS)
                resize(width: scene.width, height: scene.height, dark: scene.dark ?? false)
            #endif
        }

        #if os(macOS)
            private static var mainWindow: NSWindow? {
                NSApp.windows.first { $0.isVisible && $0.styleMask.contains(.titled) && !($0 is NSPanel) }
            }

            private static func resize(width: Double?, height: Double?, dark: Bool) {
                NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                guard let window = mainWindow, let width, let height else { return }
                window.setFrameAutosaveName("")  // keep the person's own window size
                var frame = window.frame
                frame.origin.y += frame.height - height
                frame.size = CGSize(width: width, height: height)
                window.setFrame(frame, display: true)
            }

            /// Brings the window to the front and waits until macOS says it is.
            private static func focus() async -> Bool {
                for _ in 0..<50 {
                    NSApp.activate()
                    mainWindow?.makeKeyAndOrderFront(nil)
                    mainWindow?.makeFirstResponder(nil)  // no blinking cursor or focus ring
                    try? await Task.sleep(for: .milliseconds(100))
                    if NSApp.isActive, mainWindow?.isKeyWindow ?? false { return true }
                }
                return false
            }

            /// What a recorded scene did, for the edit and for checking the captions against it.
            private struct Recording: Encodable {
                var name: String
                var prompts: [String]
                var marks: [WindowRecorder.Mark]
                var frames: Int
                var unfocusedFrames: Int
                var answers: [Answer]
                var pending: [String]

                struct Answer: Encodable {
                    var text: String
                    var outcome: String
                    var tier: String?
                    var latencyMs: Double
                    var tokens: Int
                    var costUSD: Double
                    var withheldData: Bool
                }
            }

            /// Plays a scene while recording it: the welcome, the question, the whole wait, the
            /// answer, and then its details opening.
            private static func record(_ scene: CaptureScene, model: AppModel, in dir: URL) async {
                await prepare(scene, model: model)
                guard await focus() else { return log("not recorded: another app is in front of \(scene.name)") }
                try? await Task.sleep(for: .seconds(1))
                guard let window = mainWindow,
                      let recorder = WindowRecorder(window: window, url: dir.appendingPathComponent("\(scene.name).mov"))
                else { return log("couldn't start recording \(scene.name)") }
                recorder.start()
                try? await Task.sleep(for: .seconds(scene.lead ?? 1.5))
                for prompt in scene.prompts ?? [] {
                    recorder.mark("asked")
                    await ask(prompt, model: model)
                    recorder.mark("answered")
                    try? await Task.sleep(for: .seconds(scene.hold ?? (scene.details ?? false ? 4 : 7)))
                }
                if scene.details ?? false {
                    recorder.mark("details")
                    withAnimation(.snappy) { model.expandTraces = true }
                    let reading = scene.detailsHold ?? 8
                    if let kind = scene.reveal, let trace = model.items.last?.turn?.trace, let span = trace.spans.last(where: { $0.kind.rawValue == kind }) {
                        try? await Task.sleep(for: .seconds(0.4))
                        model.revealedStep = trace.anchor(span)
                        try? await Task.sleep(for: .seconds(1 + reading))
                    } else {
                        try? await Task.sleep(for: .seconds(reading / 2))
                        await scrollToEnd(of: window)
                        try? await Task.sleep(for: .seconds(reading / 2))
                    }
                }
                recorder.mark("end")
                if let error = await recorder.finish() { log("recording failed: \(error)") }

                let recording = Recording(
                    name: scene.name, prompts: scene.prompts ?? [], marks: recorder.marks, frames: recorder.frames,
                    unfocusedFrames: recorder.unfocusedFrames,
                    answers: model.items.compactMap { item in
                        item.turn.map {
                            .init(text: item.text, outcome: "\($0.outcome)", tier: $0.tier?.rawValue, latencyMs: $0.trace.latencyMs,
                                  tokens: $0.trace.usage.total, costUSD: $0.trace.costUSD, withheldData: $0.flaggedData)
                        }
                    },
                    pending: model.pending.map { ([$0.summary] + $0.notices.map(\.text)).joined(separator: " | ") })
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                try? encoder.encode(recording).write(to: dir.appendingPathComponent("\(scene.name).json"))
                log("recorded \(recorder.frames) frames, \(recorder.unfocusedFrames) out of focus")
            }

            private static func conversation(in window: NSWindow) -> NSScrollView? {
                func find(_ view: NSView) -> NSScrollView? {
                    if let scroll = view as? NSScrollView, (scroll.documentView?.frame.height ?? 0) > 200 { return scroll }
                    return view.subviews.lazy.compactMap(find).first
                }
                return window.contentView.flatMap(find)
            }

            /// macOS keeps a window inside the screen, and a long trace is taller than a laptop's.
            private static func allowTallerThanTheScreen(_ window: NSWindow) {
                let selector = #selector(NSWindow.constrainFrameRect(_:to:))
                guard let method = class_getInstanceMethod(type(of: window), selector) else { return }
                let same: @convention(block) (NSWindow, NSRect, NSScreen?) -> NSRect = { _, frame, _ in frame }
                class_replaceMethod(type(of: window), selector, imp_implementationWithBlock(same), method_getTypeEncoding(method))
            }

            /// Makes the window as tall as the conversation, so a screenshot cuts nothing off.
            private static func growToFit() async {
                if let window = mainWindow { allowTallerThanTheScreen(window) }
                for _ in 0..<3 {
                    guard let window = mainWindow, let scroll = conversation(in: window), let document = scroll.documentView else { return }
                    let insets = scroll.contentInsets
                    let hidden = document.frame.height - (scroll.contentView.bounds.height - insets.top - insets.bottom)
                    log("conversation \(document.frame.height), hidden \(hidden), window \(window.frame.height)")
                    guard hidden > 0.5 else { return }
                    resize(width: window.frame.width, height: (window.frame.height + hidden).rounded(.up), dark: NSApp.appearance?.name == .darkAqua)
                    try? await Task.sleep(for: .seconds(0.6))
                }
            }

            /// Scrolls the conversation to its end over a second, if it doesn't fit.
            private static func scrollToEnd(of window: NSWindow) async {
                guard let scroll = conversation(in: window), let document = scroll.documentView else {
                    return log("no scroll view to move")
                }
                let clip = scroll.contentView
                let from = clip.bounds.origin.y
                let to = max(from, document.frame.height - clip.bounds.height + scroll.contentInsets.bottom)
                guard to - from > 1 else { return }
                let started = Date()
                var t = 0.0
                while t < 1 {
                    t = min(1, Date().timeIntervalSince(started))
                    clip.scroll(to: CGPoint(x: 0, y: from + (to - from) * t * t * (3 - 2 * t)))
                    scroll.reflectScrolledClipView(clip)
                    try? await Task.sleep(for: .milliseconds(16))
                }
            }

            /// Draws the window's frame view (title bar included) into a bitmap at screen scale.
            private static func snapshot(to url: URL) async {
                // focused, so the title bar shows its colours
                guard await focus() else { return log("no screenshot: another app is in front") }
                try? await Task.sleep(for: .seconds(0.4))
                guard let window = mainWindow, let view = window.contentView?.superview,
                      let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)
                else { return }
                view.cacheDisplay(in: view.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: url)
            }
        #endif
    }
#endif
