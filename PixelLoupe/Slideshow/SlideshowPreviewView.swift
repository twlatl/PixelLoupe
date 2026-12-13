import AppKit
import CoreImage
import MetalKit

/// The Slideshow window's preview: one frame of the slideshow, as large as fits, drawn on the GPU.
final class SlideshowPreviewView: MTKView, MTKViewDelegate {
    /// The frame to show, made at `size` pixels (which has the video's shape). Nil draws black.
    var frameProvider: ((_ size: CGSize) -> CIImage?)?
    /// The video's width over height.
    var frameAspect: CGFloat = 16.0 / 9 {
        didSet { if frameAspect != oldValue { needsDisplay = true } }
    }

    private static let padding: CGFloat = 20
    private let commandQueue: (any MTLCommandQueue)?
    private let ciContext: CIContext?
    private let sRGB = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    init() {
        let device = MTLCreateSystemDefaultDevice()
        commandQueue = device?.makeCommandQueue()
        ciContext = commandQueue.map { CIContext(mtlCommandQueue: $0, options: [.cacheIntermediates: false]) }
        super.init(frame: .zero, device: device)
        delegate = self
        framebufferOnly = false
        colorPixelFormat = .bgra8Unorm
        colorspace = sRGB
        enableSetNeedsDisplay = true
        isPaused = true
        layer?.isOpaque = false
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel(String(localized: "Slideshow preview"))
        setAccessibilityIdentifier("slideshowPreview")
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Where the frame goes in a view `size` big: the largest rectangle of the video's shape inside its padding.
    static func frameRect(in size: CGSize, aspect: CGFloat, padding: CGFloat) -> CGRect {
        let available = CGSize(width: max(0, size.width - 2 * padding), height: max(0, size.height - 2 * padding))
        let width = floor(min(available.width, available.height * aspect))
        let height = floor(width / max(aspect, 0.01))
        return CGRect(x: floor((size.width - width) / 2), y: floor((size.height - height) / 2), width: width, height: height)
    }

    /// The frame's size in pixels as the view is now.
    var framePixelSize: CGSize {
        let pixels = convertToBacking(bounds.size)
        let scale = pixels.width / max(bounds.width, 1)
        return Self.frameRect(in: pixels, aspect: frameAspect, padding: Self.padding * scale).size
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        needsDisplay = true
    }

    func draw(in view: MTKView) {
        guard let ciContext, let commandQueue, let drawable = currentDrawable else { return }
        let size = drawableSize
        let scale = size.width / max(bounds.width, 1)
        let rect = Self.frameRect(in: size, aspect: frameAspect, padding: Self.padding * scale)
        var output = CIImage(color: CIColor.clear).cropped(to: CGRect(origin: .zero, size: size))
        if rect.width >= 1, rect.height >= 1 {
            let frame = frameProvider?(rect.size) ?? SlideshowRenderer.black(rect.size)
            output = frame.transformed(by: CGAffineTransform(translationX: rect.minX, y: rect.minY)).composited(over: output)
        }
        // As Develop draws (GH-182): Core Image makes its own command buffers on our queue, and the frame waits
        // only for an empty one after them to be scheduled.
        let destination = CIRenderDestination(mtlTexture: drawable.texture, commandBuffer: nil)
        destination.colorSpace = sRGB
        _ = try? ciContext.startTask(toRender: output, from: CGRect(origin: .zero, size: size), to: destination, at: .zero)
        if let scheduled = commandQueue.makeCommandBuffer() {
            scheduled.commit()
            scheduled.waitUntilScheduled()
        }
        drawable.present()
    }
}
