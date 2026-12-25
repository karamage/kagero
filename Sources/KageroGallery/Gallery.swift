import Foundation
import Kagero
import simd

/// A ready-to-render scene with the settings that show it at its best.
public struct GalleryScene {
    public let name, summary: String
    public let needsAssets: Bool
    public var development = Development()
    public var maxDepth = 16
    public var indirectClamp: Float = 20
    public let make: () throws -> Scene

    init(_ name: String, _ summary: String, needsAssets: Bool = false, _ tune: (inout GalleryScene) -> Void = { _ in }, make: @escaping () throws -> Scene) {
        self.name = name; self.summary = summary; self.needsAssets = needsAssets; self.make = make
        tune(&self)
    }
}

public enum Gallery {
    public static var all: [GalleryScene] { landscapes + buildings + photographs + studies }
    public static func scene(named name: String) -> GalleryScene? { all.first { $0.name == name } }
}
