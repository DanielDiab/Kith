// Turns the scenes recorded by the debug app (see App/Shared/DemoCapture.swift) into the README
// video and GIF. Needs ffmpeg.
//
//     open -W Kith.app --args -KITH_CAPTURE_SCENES "$PWD/scripts/demo-scenes.json" -KITH_CAPTURE_DIR /tmp/kith -ApplePersistenceIgnoreState YES
//     swift scripts/make-demo.swift /tmp/kith docs/demo
//
// The only edit is speed: a long wait for the model plays faster, with the factor on screen for
// as long as it lasts. Everything else plays as it was recorded.

import AppKit

let captions: [(scene: String, text: String)] = [
    ("held", "Kith proposes the lunch and flags\nthe overlap. You decide."),
    ("today", "Every answer shows where it ran,\nits cost and the facts checked"),
    ("poisoned", "A poisoned invite’s title is withheld\nbefore any model reads it"),
]
let footnote = "Synthetic demo week · real models running on this Mac"
let longestWait = 3.0  // seconds a wait may take on screen before it is sped up
let longestVideo = 30.0

struct Recording: Decodable {
    struct Mark: Decodable { var name: String; var seconds: Double }
    struct Answer: Decodable { var latencyMs: Double; var tier: String? }
    var marks: [Mark]
    var answers: [Answer]
    var unfocusedFrames: Int
    func at(_ name: String) -> Double { marks.first { $0.name == name }!.seconds }
}

// Narrow, so the text is still readable at the width of a phone.
let canvas = CGSize(width: 1120, height: 1620)
let window = CGRect(x: 40, y: 220, width: 1040, height: 1360)  // from the bottom left

func color(_ hex: Int) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
}

func font(_ size: CGFloat, _ weight: NSFont.Weight) -> NSFont {
    let base = NSFont.systemFont(ofSize: size, weight: weight)
    return base.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: size) } ?? base
}

/// The canvas around the window, with a hole where the recording shows through.
func drawFrame(caption: String, badge: String?, to url: URL) throws {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: Int(canvas.width), pixelsHigh: Int(canvas.height), bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!.retagging(with: .sRGB)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let hole = NSBezierPath(roundedRect: window, xRadius: 34, yRadius: 34)
    let ground = NSBezierPath(rect: CGRect(origin: .zero, size: canvas))
    ground.append(hole)
    ground.windingRule = .evenOdd
    color(0xE4DCCB).setFill()
    ground.fill()
    color(0xCFC5B1).setStroke()
    hole.lineWidth = 2
    hole.stroke()

    for (index, line) in caption.split(separator: "\n").reversed().enumerated() {
        let title = NSAttributedString(string: String(line), attributes: [.font: font(48, .bold), .foregroundColor: color(0x18241E)])
        guard title.size().width <= window.width else { fatalError("caption too long: \(line)") }
        title.draw(at: CGPoint(x: (canvas.width - title.size().width) / 2, y: 80 + 58 * CGFloat(index)))
    }
    let note = NSAttributedString(string: footnote, attributes: [.font: font(28, .medium), .foregroundColor: color(0x5E6A62)])
    note.draw(at: CGPoint(x: (canvas.width - note.size().width) / 2, y: 30))

    if let badge {
        let text = NSAttributedString(string: badge, attributes: [.font: font(40, .bold), .foregroundColor: NSColor.white])
        // low enough not to cover an answer that appears in the last frame of the wait
        let box = CGRect(x: (canvas.width - text.size().width) / 2 - 26, y: window.minY + 240, width: text.size().width + 52, height: 80)
        color(0xA86A0C).setFill()
        NSBezierPath(roundedRect: box, xRadius: 40, yRadius: 40).fill()
        text.draw(at: CGPoint(x: box.minX + 26, y: box.midY - text.size().height / 2))
    }
    try rep.representation(using: .png, properties: [:])!.write(to: url)
}

func ffmpeg(_ arguments: [String]) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = ["ffmpeg", "-v", "error", "-y"] + arguments
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { fatalError("ffmpeg failed") }
}

guard CommandLine.arguments.count == 3 else { fatalError("usage: make-demo.swift <capture dir> <output dir>") }
let input = URL(fileURLWithPath: CommandLine.arguments[1])
let output = URL(fileURLWithPath: CommandLine.arguments[2])
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

var inputs: [String] = []
var graph: [String] = []
var labels = ""
var total = 0.0
let top = Int(canvas.height - window.maxY)

for (scene, caption) in captions {
    let recording = try JSONDecoder().decode(Recording.self, from: Data(contentsOf: input.appendingPathComponent("\(scene).json")))
    let asked = recording.at("asked"), answered = recording.at("answered"), end = recording.at("end")
    let speed = max(1, ((answered - asked) / longestWait).rounded(.up))
    let segments: [(from: Double, to: Double, speed: Double)] = [(0, asked, 1), (asked, answered, speed), (answered, end, 1)]
    guard recording.unfocusedFrames == 0 else { fatalError("\(scene): \(recording.unfocusedFrames) frames out of focus; record it again") }
    let answer = recording.answers[0]
    print("\(scene): \(answer.tier ?? "no model") answered in \(String(format: "%.1f", answer.latencyMs / 1000)) s, "
        + "\(String(format: "%.1f", answered - asked)) s on the recording, shown at \(Int(speed))x")

    for (index, segment) in segments.enumerated() {
        let frame = input.appendingPathComponent("frame-\(scene)-\(index).png")
        try drawFrame(caption: caption, badge: segment.speed > 1 ? "Wait sped up \(Int(segment.speed))×" : nil, to: frame)
        let movie = inputs.filter { $0 == "-i" }.count
        inputs += ["-i", input.appendingPathComponent("\(scene).mov").path, "-i", frame.path]
        graph.append(
            "[\(movie):v]fps=60,trim=\(segment.from):\(segment.to),setpts=(PTS-STARTPTS)/\(segment.speed),fps=30,"
                + "scale=\(Int(window.width)):\(Int(window.height)):out_color_matrix=bt709,pad=\(Int(canvas.width)):\(Int(canvas.height)):\(Int(window.minX)):\(top)[w\(movie)];"
                + "[w\(movie)][\(movie + 1):v]overlay=format=auto,format=yuv420p,setsar=1,setparams=color_primaries=bt709:color_trc=bt709[s\(movie)]")
        labels += "[s\(movie)]"
        total += (segment.to - segment.from) / segment.speed
    }
}
graph.append("\(labels)concat=n=\(captions.count * 3):v=1:a=0[out]")
guard total <= longestVideo else { fatalError("\(total) s is over \(longestVideo) s") }

let mp4 = output.appendingPathComponent("kith-demo.mp4").path
try ffmpeg(inputs + ["-filter_complex", graph.joined(separator: ";"), "-map", "[out]", "-an", "-c:v", "libx264", "-preset", "slow",
                     "-crf", "18", "-pix_fmt", "yuv420p", "-colorspace", "bt709", "-color_primaries", "bt709",
                     "-color_trc", "bt709", "-movflags", "+faststart", mp4])
try ffmpeg(["-i", mp4, "-filter_complex",
            "fps=10,scale=760:-1:flags=lanczos,split[a][b];[a]palettegen=stats_mode=full:max_colors=128[p];[b][p]paletteuse=dither=none:diff_mode=rectangle",
            output.appendingPathComponent("kith-demo.gif").path])
print("\(String(format: "%.1f", total)) s")
