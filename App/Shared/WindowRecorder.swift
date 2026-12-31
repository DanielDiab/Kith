#if DEBUG && os(macOS)
    import AppKit
    import AVFoundation

    /// Records one window of this app to a movie by drawing its own view, so macOS never asks for
    /// screen-recording permission and nothing outside the window can end up in the file.
    ///
    /// Every frame keeps the time it was drawn at, so the movie plays at real speed, and `mark`
    /// notes when things happened. Whoever edits the movie can shorten a wait and say so.
    @MainActor
    final class WindowRecorder {
        struct Mark: Codable {
            var name: String
            var seconds: Double
        }

        private let window: NSWindow
        private let writer: AVAssetWriter
        private let input: AVAssetWriterInput
        private let adaptor: AVAssetWriterInputPixelBufferAdaptor
        private let size: CGSize
        private let started = CACurrentMediaTime()
        private var loop: Task<Void, Never>?
        private(set) var marks: [Mark] = []
        private(set) var frames = 0
        /// Frames drawn while another window or app was in front, so this one looked grey.
        private(set) var unfocusedFrames = 0

        private var elapsed: Double { CACurrentMediaTime() - started }

        /// `pixelWidth` is the width of the movie. Drawing is what costs time: a 1000 pt window takes
        /// about 190 ms per frame at 2x and 70 ms at 1360 px, so record at the size you'll show.
        /// 1040 is `window` in `scripts/make-demo.swift`, twice the 520 pt of the scenes.
        init?(window: NSWindow, url: URL, pixelWidth: Double = 1040) {
            guard let view = window.contentView?.superview else { return nil }
            let scale = pixelWidth / view.bounds.width
            size = CGSize(width: (view.bounds.width * scale / 2).rounded() * 2,
                          height: (view.bounds.height * scale / 2).rounded() * 2)
            try? FileManager.default.removeItem(at: url)
            guard let writer = try? AVAssetWriter(outputURL: url, fileType: .mov) else { return nil }
            self.window = window
            self.writer = writer
            input = AVAssetWriterInput(mediaType: .video, outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.proRes422,
                AVVideoWidthKey: size.width,
                AVVideoHeightKey: size.height,
            ])
            input.expectsMediaDataInRealTime = true
            adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: size.width,
                kCVPixelBufferHeightKey as String: size.height,
                kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
            ])
            writer.add(input)
            guard writer.startWriting() else { return nil }
            writer.startSession(atSourceTime: .zero)
        }

        func start(framesPerSecond: Double = 12) {
            loop = Task { [weak self] in
                while !Task.isCancelled, let self {
                    let next = self.elapsed + 1 / framesPerSecond
                    self.appendFrame()
                    try? await Task.sleep(for: .seconds(max(0.005, next - self.elapsed)))
                }
            }
        }

        func mark(_ name: String) {
            marks.append(Mark(name: name, seconds: elapsed))
        }

        /// Closes the movie and returns an error description if it couldn't be written.
        func finish() async -> String? {
            loop?.cancel()
            await loop?.value
            appendFrame()
            input.markAsFinished()
            await writer.finishWriting()
            return writer.status == .completed ? nil : "\(writer.error.map(String.init(describing:)) ?? "unknown error")"
        }

        private func appendFrame() {
            let time = CMTime(seconds: elapsed, preferredTimescale: 600)
            guard input.isReadyForMoreMediaData, let pool = adaptor.pixelBufferPool,
                  let view = window.contentView?.superview,
                  let rep = NSBitmapImageRep(
                      bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height), bitsPerSample: 8,
                      samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
                      bitsPerPixel: 0)?.retagging(with: .sRGB)
            else { return }
            rep.size = view.bounds.size
            view.cacheDisplay(in: view.bounds, to: rep)
            var pixels: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixels)
            guard let image = rep.cgImage, let pixels else { return }
            CVPixelBufferLockBaseAddress(pixels, [])
            defer { CVPixelBufferUnlockBaseAddress(pixels, []) }
            guard let context = CGContext(
                data: CVPixelBufferGetBaseAddress(pixels), width: Int(size.width), height: Int(size.height),
                bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pixels),
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            else { return }
            context.clear(CGRect(origin: .zero, size: size))
            context.draw(image, in: CGRect(origin: .zero, size: size))
            if adaptor.append(pixels, withPresentationTime: time) {
                frames += 1
                if !NSApp.isActive || !window.isKeyWindow { unfocusedFrames += 1 }
            }
        }
    }
#endif
