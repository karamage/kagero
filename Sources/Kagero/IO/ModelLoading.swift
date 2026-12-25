import Foundation
import ImageIO
import ModelIO
import simd

public extension Model {
    /// Loads glTF/GLB natively and OBJ, USD(Z), PLY, STL and Alembic through ModelIO.
    init(contentsOf url: URL) throws {
        guard FileManager.default.fileExists(atPath: url.path) else { throw KageroError.file("no such file: \(url.path)") }
        let ext = url.pathExtension.lowercased()
        if ext == "gltf" || ext == "glb" { self = try GLTFLoader.load(url); return }
        guard MDLAsset.canImportFileExtension(ext) else { throw KageroError.file("unsupported model format .\(ext)") }
        self = try Model.loadWithModelIO(url)
    }

    private static func loadWithModelIO(_ url: URL) throws -> Model {
        let layout = MDLVertexDescriptor()
        layout.attributes[0] = MDLVertexAttribute(name: MDLVertexAttributePosition, format: .float3, offset: 0, bufferIndex: 0)
        layout.attributes[1] = MDLVertexAttribute(name: MDLVertexAttributeNormal, format: .float3, offset: 12, bufferIndex: 0)
        layout.attributes[2] = MDLVertexAttribute(name: MDLVertexAttributeTextureCoordinate, format: .float2, offset: 24, bufferIndex: 0)
        layout.layouts[0] = MDLVertexBufferLayout(stride: 32)
        var error: NSError?
        let asset = MDLAsset(url: url, vertexDescriptor: nil, bufferAllocator: nil, preserveTopology: false, error: &error)
        if let error { throw KageroError.file("\(url.lastPathComponent): \(error.localizedDescription)") }
        asset.loadTextures()
        var objects = [Object]()
        for case let m as MDLMesh in asset.childObjects(of: MDLMesh.self) {
            if m.vertexAttributeData(forAttributeNamed: MDLVertexAttributeNormal) == nil { m.addNormals(withAttributeNamed: MDLVertexAttributeNormal, creaseThreshold: 0.6) }
            m.vertexDescriptor = layout
            let raw = m.vertexBuffers[0].map().bytes
            var p = [Vec3](), n = [Vec3](), t = [Vec2]()
            for i in 0..<m.vertexCount {
                let f = (raw + i * 32).assumingMemoryBound(to: Float.self)
                p.append(Vec3(f[0], f[1], f[2])); n.append(Vec3(f[3], f[4], f[5])); t.append(Vec2(f[6], 1 - f[7]))
            }
            let transform = Transform(MDLTransform.globalTransform(with: m, atTime: 0))
            for case let s as MDLSubmesh in m.submeshes ?? [] where s.geometryType == .triangles {
                let ib = s.indexBuffer(asIndexType: .uInt32).map().bytes.assumingMemoryBound(to: UInt32.self)
                // Keep only the vertices this submesh uses.
                var remap: [UInt32: UInt32] = [:], order = [Int](), indices = [UInt32]()
                for k in 0..<s.indexCount {
                    let v = ib[k]
                    if remap[v] == nil { remap[v] = UInt32(order.count); order.append(Int(v)) }
                    indices.append(remap[v]!)
                }
                let mesh = Mesh(positions: order.map { p[$0] }, normals: order.map { n[$0] }, uvs: order.map { t[$0] }, indices: indices)
                objects.append(Object(mesh, material(s.material, folder: url.deletingLastPathComponent()), transform: transform))
            }
        }
        guard !objects.isEmpty else { throw KageroError.file("\(url.lastPathComponent) contains no triangles") }
        return Model(objects)
    }

    private static func material(_ source: MDLMaterial?, folder: URL) -> Material {
        var m = Material()
        guard let source else { return m }
        func scalar(_ s: MDLMaterialSemantic) -> Float? { source.property(with: s).flatMap { $0.type == .float ? $0.floatValue : nil } }
        func color(_ s: MDLMaterialSemantic) -> RGB? {
            guard let p = source.property(with: s) else { return nil }
            switch p.type {
            case .float3: return p.float3Value
            case .float4: return RGB(p.float4Value.x, p.float4Value.y, p.float4Value.z)
            case .color: return p.color?.components.flatMap { $0.count >= 3 ? RGB(Float($0[0]), Float($0[1]), Float($0[2])) : nil }
            default: return nil
            }
        }
        func texture(_ s: MDLMaterialSemantic, _ space: Texture.ColorSpace) -> Texture? {
            guard let p = source.property(with: s) else { return nil }
            if let t = p.textureSamplerValue?.texture, let cg = t.imageFromTexture()?.takeUnretainedValue(), let d = encodePNG(cg) { return Texture(data: d, colorSpace: space) }
            if let u = p.urlValue, u.isFileURL { return Texture(contentsOf: u, colorSpace: space) }
            if let s = p.stringValue, !s.isEmpty { return Texture(contentsOf: folder.appendingPathComponent(s), colorSpace: space) }
            return nil
        }
        m.baseColorTexture = texture(.baseColor, .sRGB)
        m.baseColor = m.baseColorTexture != nil ? .gray(1) : (color(.baseColor) ?? .gray(0.8))
        m.roughnessTexture = texture(.roughness, .linear)
        m.roughness = m.roughnessTexture != nil ? 1 : (scalar(.roughness) ?? 0.5)
        m.metallic = scalar(.metallic) ?? 0
        m.normalTexture = texture(.tangentSpaceNormal, .linear)
        if let e = color(.emission) { m.emission = e }
        if let o = scalar(.opacity), o < 1 { m.opacity = o; m.usesAlpha = true }
        return m
    }

    private static func encodePNG(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let dst = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dst, image, nil)
        return CGImageDestinationFinalize(dst) ? data as Data : nil
    }
}
