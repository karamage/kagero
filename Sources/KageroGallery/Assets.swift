import Foundation
import Kagero

/// Finds files downloaded by scripts/fetch_assets.py.
enum Assets {
    static let root: URL = {
        if let p = ProcessInfo.processInfo.environment["KAGERO_ASSETS"] { return URL(fileURLWithPath: p) }
        let local = URL(fileURLWithPath: "Assets")
        if FileManager.default.fileExists(atPath: local.path) { return local }
        return URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Assets")
    }()

    private static func file(_ path: String) throws -> URL {
        let url = root.appendingPathComponent(path)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw KageroError.file("missing \(path). Run scripts/fetch_assets.py once, or set KAGERO_ASSETS.")
        }
        return url
    }
    static func model(_ name: String) throws -> Model { try Model(contentsOf: file("models/\(name)/\(name).gltf")) }
    static func hdri(_ name: String) throws -> URL { try file("hdris/\(name).hdr") }
    /// Colour, normal and roughness maps; `size` is the edge length one repeat covers in metres on a unit-UV plane.
    static func surface(_ name: String, roughness: Float = 1, normal: Float = 1) throws -> Material {
        var m = Material()
        m.baseColor = .gray(1); m.roughness = roughness; m.normalScale = normal
        m.baseColorTexture = Texture(contentsOf: try file("textures/\(name)_diff.jpg"))
        m.normalTexture = Texture(contentsOf: try file("textures/\(name)_nor.jpg"), colorSpace: .linear)
        m.roughnessTexture = Texture(contentsOf: try file("textures/\(name)_rough.jpg"), colorSpace: .linear)
        return m
    }
}
