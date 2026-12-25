import Foundation
import Metal

public enum KageroError: Error, CustomStringConvertible {
    case noDevice, unsupportedDevice(String), shader(String), file(String), scene(String), gpu(String)
    public var description: String {
        switch self {
        case .noDevice: return "No Metal device is available."
        case .unsupportedDevice(let s): return "\(s) does not support Metal ray tracing."
        case .shader(let s): return "Shader error: \(s)"
        case .file(let s): return "File error: \(s)"
        case .scene(let s): return "Scene error: \(s)"
        case .gpu(let s): return "GPU error: \(s)"
        }
    }
}

/// Compiles the bundled shader sources at run time and caches pipelines.
final class ShaderLibrary {
    let device: MTLDevice
    private let library: MTLLibrary
    private var pipelines: [String: MTLComputePipelineState] = [:]
    private let lock = NSLock()

    init(device: MTLDevice) throws {
        self.device = device
        guard let folder = Bundle.module.url(forResource: "Shaders", withExtension: nil) else { throw KageroError.shader("Shaders folder missing from bundle") }
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "metal" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        var source = ""
        for f in files { source += "#line 1 \"\(f.lastPathComponent)\"\n" + (try String(contentsOf: f, encoding: .utf8)) + "\n" }
        source += "#line 1 \"layout\"\n" + Self.layoutChecks
        let options = MTLCompileOptions()
        options.languageVersion = .version3_1
        do { library = try device.makeLibrary(source: source, options: options) }
        catch { throw KageroError.shader("\(error.localizedDescription)") }
    }

    /// `features` fills the boolean function constants, in index order.
    func pipeline(_ name: String, features: [Bool] = []) throws -> MTLComputePipelineState {
        lock.lock(); defer { lock.unlock() }
        let key = name + features.map { $0 ? "1" : "0" }.joined()
        if let p = pipelines[key] { return p }
        do {
            let f: MTLFunction
            if features.isEmpty {
                guard let plain = library.makeFunction(name: name) else { throw KageroError.shader("no kernel named \(name)") }
                f = plain
            } else {
                let values = MTLFunctionConstantValues()
                for (i, on) in features.enumerated() { var v = on; values.setConstantValue(&v, type: .bool, index: i) }
                f = try library.makeFunction(name: name, constantValues: values)
            }
            let p = try device.makeComputePipelineState(function: f)
            pipelines[key] = p
            return p
        } catch { throw KageroError.shader("\(name): \(error.localizedDescription)") }
    }

    /// Compile-time proof that the Swift and Metal struct layouts agree.
    private static var layoutChecks: String {
        let sizes: [(String, Int)] = [
            ("Vertex", MemoryLayout<GPUVertex>.stride), ("InstanceData", MemoryLayout<GPUInstance>.stride),
            ("MaterialData", MemoryLayout<GPUMaterial>.stride), ("LightTriangle", MemoryLayout<GPULight>.stride),
            ("AliasEntry", MemoryLayout<AliasEntry>.stride), ("RenderParams", MemoryLayout<RenderParams>.stride),
            ("PostParams", MemoryLayout<PostParams>.stride), ("SkyParams", MemoryLayout<SkyParams>.stride),
            ("DenoiseParams", MemoryLayout<DenoiseParams>.stride),
        ]
        return sizes.map { "static_assert(sizeof(\($0.0)) == \($0.1), \"\($0.0) differs between Swift and Metal\");" }.joined(separator: "\n")
    }
}
