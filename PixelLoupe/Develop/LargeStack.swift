import Foundation

/// Runs Core Image renders of edited photos on a thread with room for a deep filter graph (GH-183).
///
/// Core Image compiles a render by recursing through the image's filter graph, a few hundred bytes
/// of stack per node, and an edited photo's graph grows with its edits: each spot removal adds about
/// ten nodes. A photo imported from Lightroom with hundreds of spots overflowed the 512 KB stack of
/// a dispatch or cooperative-pool thread and crashed the app (`EXC_BAD_ACCESS` in the stack guard,
/// under `CI::ProgramNode::build_program_graph`). Splitting the graph with intermediates doesn't
/// help: Core Image still walks all of it.
nonisolated enum LargeStack {
    /// Address space is reserved up front, but pages are only used as the stack grows, so a light
    /// render costs what it did before. 8 MB rendered a graph 12× deeper than the one that crashed
    /// in 512 KB; 64 MB leaves room beyond that.
    static let size = 64 << 20

    /// Threads with at least this much stack (the main thread's 8 MB, ``RenderQueue``'s) run renders
    /// where they are.
    static let enough = 8 << 20

    /// Runs `body` on a thread with a stack of ``size`` and returns what it returns, blocking the
    /// calling thread until it's done, as the render it wraps would anyway. Runs it in place when
    /// the calling thread already has ``enough``.
    static func run<T>(_ body: () -> T) -> T {
        if Thread.current.stackSize >= enough { return body() }
        return withoutActuallyEscaping(body) { body in
            // The thread holds the job, not `body`: the job lets go of `body` before signalling, so
            // nothing holds it when `withoutActuallyEscaping` checks, though the `Thread` object
            // (and the job) can outlive this call by a moment.
            let job = Job(body)
            let thread = Thread {
                autoreleasepool { job.run() }
                job.done.signal()
            }
            thread.name = "net.pixegen.PixelLoupe.render.large-stack"
            thread.stackSize = size
            thread.qualityOfService = Thread.current.qualityOfService
            thread.start()
            job.done.wait()
            return job.result!
        }
    }

    /// `body` and its result, handed between the calling thread and the render thread. The semaphore
    /// orders every access.
    private final class Job<T>: @unchecked Sendable {
        private var body: (() -> T)?
        var result: T?
        let done = DispatchSemaphore(value: 0)

        init(_ body: @escaping () -> T) { self.body = body }

        func run() {
            result = body?()
            body = nil
        }
    }
}
