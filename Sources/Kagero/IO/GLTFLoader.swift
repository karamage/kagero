import Foundation
import simd

/// glTF 2.0 (.gltf and .glb) with the PBR extensions that matter to a path tracer:
/// transmission, volume, ior, dispersion, clearcoat, sheen, iridescence, anisotropy,
/// emissive strength and texture transforms. Skins, morph targets and Draco are not supported.
enum GLTFLoader {
    static func load(_ url: URL) throws -> Model {
        var json = try Data(contentsOf: url), binary: Data?
        if json.count > 12, json.prefix(4) == Data("glTF".utf8) { (json, binary) = try splitGLB(json) }
        let doc: Document
        do { doc = try JSONDecoder().decode(Document.self, from: json) } catch { throw KageroError.file("\(url.lastPathComponent): \(error)") }
        let supported: Set<String> = ["KHR_texture_transform", "KHR_materials_transmission", "KHR_materials_volume", "KHR_materials_ior", "KHR_materials_dispersion",
                                      "KHR_materials_clearcoat", "KHR_materials_sheen", "KHR_materials_iridescence", "KHR_materials_anisotropy",
                                      "KHR_materials_emissive_strength", "KHR_materials_specular", "KHR_lights_punctual", "KHR_mesh_quantization", "EXT_texture_webp"]
        if let missing = doc.extensionsRequired?.first(where: { !supported.contains($0) }) { throw KageroError.file("\(url.lastPathComponent) requires unsupported extension \(missing)") }
        return try Builder(doc: doc, base: url.deletingLastPathComponent(), binary: binary).build()
    }

    private static func splitGLB(_ data: Data) throws -> (Data, Data?) {
        func u32(_ o: Int) -> Int { (0..<4).reduce(0) { $0 | Int(data[data.startIndex + o + $1]) << (8 * $1) } }
        var pos = 12, json: Data?, bin: Data?
        while pos + 8 <= data.count {
            let n = u32(pos), type = u32(pos + 4)
            guard pos + 8 + n <= data.count else { throw KageroError.file("truncated GLB") }
            let chunk = data.subdata(in: pos + 8..<pos + 8 + n)
            if type == 0x4E4F534A { json = chunk } else if type == 0x004E4942 { bin = chunk }
            pos += 8 + (n + 3) / 4 * 4
        }
        guard let json else { throw KageroError.file("GLB without JSON chunk") }
        return (json, bin)
    }

    // MARK: Document

    struct Document: Decodable {
        var scene: Int?
        var scenes: [SceneNode]?; var nodes: [Node]?; var meshes: [MeshDef]?; var accessors: [Accessor]?; var bufferViews: [BufferView]?; var buffers: [Buffer]?
        var materials: [MaterialDef]?; var textures: [TextureDef]?; var images: [ImageDef]?; var extensionsRequired: [String]?
    }
    struct SceneNode: Decodable { var nodes: [Int]? }
    struct Node: Decodable { var mesh: Int?; var children: [Int]?; var matrix: [Float]?; var translation: [Float]?; var rotation: [Float]?; var scale: [Float]? }
    struct MeshDef: Decodable { var primitives: [Primitive] }
    struct Primitive: Decodable { var attributes: [String: Int]; var indices: Int?; var material: Int?; var mode: Int? }
    struct Accessor: Decodable { var bufferView: Int?; var byteOffset: Int?; var componentType: Int; var normalized: Bool?; var count: Int; var type: String }
    struct BufferView: Decodable { var buffer: Int; var byteOffset: Int?; var byteLength: Int; var byteStride: Int? }
    struct Buffer: Decodable { var uri: String?; var byteLength: Int }
    struct ImageDef: Decodable { var uri: String?; var bufferView: Int? }
    struct TextureDef: Decodable {
        var source: Int?
        struct Ext: Decodable { struct W: Decodable { var source: Int }; var EXT_texture_webp: W? }
        var extensions: Ext?
    }
    struct TextureInfo: Decodable {
        var index: Int; var scale: Float?
        struct Ext: Decodable { struct T: Decodable { var offset: [Float]?; var scale: [Float]? }; var KHR_texture_transform: T? }
        var extensions: Ext?
    }
    struct MaterialDef: Decodable {
        struct PBR: Decodable { var baseColorFactor: [Float]?; var metallicFactor: Float?; var roughnessFactor: Float?; var baseColorTexture: TextureInfo?; var metallicRoughnessTexture: TextureInfo? }
        struct Ext: Decodable {
            struct Transmission: Decodable { var transmissionFactor: Float? }
            struct Volume: Decodable { var thicknessFactor: Float?; var attenuationDistance: Float?; var attenuationColor: [Float]? }
            struct IOR: Decodable { var ior: Float? }
            struct Dispersion: Decodable { var dispersion: Float? }
            struct Clearcoat: Decodable { var clearcoatFactor: Float?; var clearcoatRoughnessFactor: Float? }
            struct Sheen: Decodable { var sheenColorFactor: [Float]?; var sheenRoughnessFactor: Float? }
            struct Iridescence: Decodable { var iridescenceFactor: Float?; var iridescenceIor: Float?; var iridescenceThicknessMaximum: Float? }
            struct Anisotropy: Decodable { var anisotropyStrength: Float? }
            struct Emissive: Decodable { var emissiveStrength: Float? }
            var KHR_materials_transmission: Transmission?; var KHR_materials_volume: Volume?; var KHR_materials_ior: IOR?; var KHR_materials_dispersion: Dispersion?
            var KHR_materials_clearcoat: Clearcoat?; var KHR_materials_sheen: Sheen?; var KHR_materials_iridescence: Iridescence?
            var KHR_materials_anisotropy: Anisotropy?; var KHR_materials_emissive_strength: Emissive?
        }
        var pbrMetallicRoughness: PBR?; var normalTexture: TextureInfo?; var emissiveTexture: TextureInfo?; var emissiveFactor: [Float]?
        var alphaMode: String?; var alphaCutoff: Float?; var extensions: Ext?
    }

    // MARK: Builder

    private final class Builder {
        let doc: Document, base: URL, binary: Data?
        var buffers: [Int: Data] = [:], textures: [String: Texture] = [:], materials: [Int: Material] = [:], meshes: [Int: [(Mesh, Material)]] = [:]
        init(doc: Document, base: URL, binary: Data?) { self.doc = doc; self.base = base; self.binary = binary }

        func at<T>(_ list: [T]?, _ i: Int, _ what: String) throws -> T {
            guard let list, list.indices.contains(i) else { throw KageroError.file("glTF: invalid \(what) index \(i)") }
            return list[i]
        }

        func build() throws -> Model {
            var objects = [Object]()
            func visit(_ index: Int, _ parent: Transform, _ depth: Int) throws {
                guard depth < 256 else { throw KageroError.file("glTF: node hierarchy is cyclic or too deep") }
                let node = try at(doc.nodes, index, "node"), world = parent * local(node)
                if let m = node.mesh { for (mesh, material) in try mesh(m) { objects.append(Object(mesh, material, transform: world)) } }
                for c in node.children ?? [] { try visit(c, world, depth + 1) }
            }
            let roots = try doc.scenes.map { try at($0, doc.scene ?? 0, "scene").nodes ?? [] } ?? Array((doc.nodes ?? []).indices)
            for r in roots { try visit(r, .identity, 0) }
            guard !objects.isEmpty else { throw KageroError.file("glTF contains no renderable meshes") }
            return Model(objects)
        }

        func local(_ n: Node) -> Transform {
            if let m = n.matrix, m.count == 16 {
                return Transform(simd_float4x4(Vec4(m[0], m[1], m[2], m[3]), Vec4(m[4], m[5], m[6], m[7]), Vec4(m[8], m[9], m[10], m[11]), Vec4(m[12], m[13], m[14], m[15])))
            }
            var t = Transform.identity
            if let s = n.scale, s.count == 3 { t = .scale(Vec3(s[0], s[1], s[2])) }
            if let r = n.rotation, r.count == 4 { t = Transform(simd_float4x4(simd_quatf(ix: r[0], iy: r[1], iz: r[2], r: r[3]))) * t }
            if let p = n.translation, p.count == 3 { t = .translation(Vec3(p[0], p[1], p[2])) * t }
            return t
        }

        func mesh(_ index: Int) throws -> [(Mesh, Material)] {
            if let m = meshes[index] { return m }
            var out = [(Mesh, Material)]()
            for p in try at(doc.meshes, index, "mesh").primitives where (p.mode ?? 4) == 4 {
                guard let pos = p.attributes["POSITION"] else { continue }
                let positions = try floats(pos, 3).map { Vec3($0[0], $0[1], $0[2]) }
                let normals = try p.attributes["NORMAL"].map { try floats($0, 3).map { Vec3($0[0], $0[1], $0[2]) } } ?? []
                let uvs = try p.attributes["TEXCOORD_0"].map { try floats($0, 2).map { Vec2($0[0], $0[1]) } } ?? []
                let indices = try p.indices.map(integers) ?? (0..<UInt32(positions.count)).map { $0 }
                guard indices.allSatisfy({ Int($0) < positions.count }) else { throw KageroError.file("glTF: vertex index out of range") }
                out.append((Mesh(positions: positions, normals: normals, uvs: uvs, indices: indices), try p.material.map(material) ?? Material()))
            }
            meshes[index] = out
            return out
        }

        func buffer(_ i: Int) throws -> Data {
            if let b = buffers[i] { return b }
            let data: Data
            if let uri = try at(doc.buffers, i, "buffer").uri { data = try resource(uri) }
            else if let binary { data = binary } else { throw KageroError.file("glTF: buffer without data") }
            buffers[i] = data
            return data
        }

        func resource(_ uri: String) throws -> Data {
            if uri.hasPrefix("data:") {
                guard let comma = uri.firstIndex(of: ","), let d = Data(base64Encoded: String(uri[uri.index(after: comma)...])) else { throw KageroError.file("glTF: bad data URI") }
                return d
            }
            return try Data(contentsOf: file(uri))
        }
        /// Relative references only; absolute paths and remote URLs are refused.
        func file(_ uri: String) throws -> URL {
            let path = uri.removingPercentEncoding ?? uri
            guard !path.hasPrefix("/"), !path.contains("://") else { throw KageroError.file("glTF: refusing non-relative reference \(uri)") }
            return base.appendingPathComponent(path)
        }

        func view(_ i: Int) throws -> (Data, Int, BufferView) {
            let v = try at(doc.bufferViews, i, "bufferView"), b = try buffer(v.buffer), o = v.byteOffset ?? 0
            guard o >= 0, v.byteLength >= 0, o + v.byteLength <= b.count else { throw KageroError.file("glTF: bufferView outside buffer") }
            return (b, o, v)
        }

        func read<T>(_ index: Int, _ components: Int, _ convert: (UnsafeRawPointer, Int, Bool) -> T) throws -> [T] {
            let a = try at(doc.accessors, index, "accessor")
            let widths = ["SCALAR": 1, "VEC2": 2, "VEC3": 3, "VEC4": 4]
            guard let n = widths[a.type], n >= components else { throw KageroError.file("glTF: accessor type \(a.type) unsupported here") }
            guard let bytes = [5120: 1, 5121: 1, 5122: 2, 5123: 2, 5125: 4, 5126: 4][a.componentType] else { throw KageroError.file("glTF: bad component type") }
            guard let bv = a.bufferView else { throw KageroError.file("glTF: sparse or empty accessors are not supported") }
            let (data, offset, v) = try view(bv)
            let stride = v.byteStride ?? n * bytes, start = offset + (a.byteOffset ?? 0)
            guard a.count >= 0, stride > 0, start >= 0, a.count == 0 || start + (a.count - 1) * stride + n * bytes <= data.count else { throw KageroError.file("glTF: accessor outside buffer") }
            return data.withUnsafeBytes { raw in (0..<a.count).map { convert(raw.baseAddress! + start + $0 * stride, a.componentType, a.normalized ?? false) } }
        }

        func floats(_ index: Int, _ components: Int) throws -> [[Float]] {
            try read(index, components) { p, type, norm in
                (0..<components).map { c in
                    switch type {
                    case 5126: return p.loadUnaligned(fromByteOffset: c * 4, as: Float.self)
                    case 5120: let v = Float(p.load(fromByteOffset: c, as: Int8.self)); return norm ? max(v / 127, -1) : v
                    case 5121: let v = Float(p.load(fromByteOffset: c, as: UInt8.self)); return norm ? v / 255 : v
                    case 5122: let v = Float(p.loadUnaligned(fromByteOffset: c * 2, as: Int16.self)); return norm ? max(v / 32767, -1) : v
                    case 5123: let v = Float(p.loadUnaligned(fromByteOffset: c * 2, as: UInt16.self)); return norm ? v / 65535 : v
                    default: return Float(p.loadUnaligned(fromByteOffset: c * 4, as: UInt32.self))
                    }
                }
            }
        }
        func integers(_ index: Int) throws -> [UInt32] {
            try read(index, 1) { p, type, _ in
                switch type {
                case 5121: return UInt32(p.load(as: UInt8.self))
                case 5123: return UInt32(p.loadUnaligned(as: UInt16.self))
                default: return p.loadUnaligned(as: UInt32.self)
                }
            }
        }

        func texture(_ info: TextureInfo?, _ space: Texture.ColorSpace) throws -> Texture? {
            guard let info else { return nil }
            let t = try at(doc.textures, info.index, "texture")
            guard let source = t.extensions?.EXT_texture_webp?.source ?? t.source else { return nil }
            let key = "\(source)-\(space)"
            if let t = textures[key] { return t }
            let image = try at(doc.images, source, "image"), made: Texture
            if let bv = image.bufferView { let (d, o, v) = try view(bv); made = Texture(data: d.subdata(in: d.startIndex + o..<d.startIndex + o + v.byteLength), colorSpace: space) }
            else if let uri = image.uri { made = uri.hasPrefix("data:") ? Texture(data: try resource(uri), colorSpace: space) : Texture(contentsOf: try file(uri), colorSpace: space) }
            else { return nil }
            textures[key] = made
            return made
        }

        func material(_ index: Int) throws -> Material {
            if let m = materials[index] { return m }
            let d = try at(doc.materials, index, "material")
            func rgb(_ v: [Float]?, _ fallback: RGB) -> RGB { v.flatMap { $0.count >= 3 ? RGB($0[0], $0[1], $0[2]) : nil } ?? fallback }
            var m = Material()
            let pbr = d.pbrMetallicRoughness
            m.baseColor = rgb(pbr?.baseColorFactor, .gray(1))
            m.opacity = pbr?.baseColorFactor.flatMap { $0.count > 3 ? $0[3] : nil } ?? 1
            m.metallic = pbr?.metallicFactor ?? 1
            m.roughness = pbr?.roughnessFactor ?? 1
            m.baseColorTexture = try texture(pbr?.baseColorTexture, .sRGB)
            m.metallicRoughnessTexture = try texture(pbr?.metallicRoughnessTexture, .linear)
            m.normalTexture = try texture(d.normalTexture, .linear)
            m.normalScale = d.normalTexture?.scale ?? 1
            m.emissionTexture = try texture(d.emissiveTexture, .sRGB)
            m.emission = rgb(d.emissiveFactor, .gray(0)) * (d.extensions?.KHR_materials_emissive_strength?.emissiveStrength ?? 1)
            if let t = (pbr?.baseColorTexture ?? d.normalTexture)?.extensions?.KHR_texture_transform {
                if let s = t.scale, s.count == 2 { m.uvScale = Vec2(s[0], s[1]) }
                if let o = t.offset, o.count == 2 { m.uvOffset = Vec2(o[0], o[1]) }
            }
            switch d.alphaMode {
            case "MASK": m.usesAlpha = true; m.alphaCutoff = d.alphaCutoff ?? 0.5
            case "BLEND": m.usesAlpha = true
            default: m.opacity = 1
            }
            if let e = d.extensions {
                m.ior = e.KHR_materials_ior?.ior ?? 1.5
                if let t = e.KHR_materials_transmission?.transmissionFactor, t > 0 {
                    m.transmission = t
                    m.thinWalled = (e.KHR_materials_volume?.thicknessFactor ?? 0) == 0
                    if let v = e.KHR_materials_volume, let dist = v.attenuationDistance { m.absorptionColor = rgb(v.attenuationColor, .gray(1)); m.absorptionDepth = dist }
                    if let disp = e.KHR_materials_dispersion?.dispersion, disp > 0 { m.abbeNumber = 20 / disp }
                }
                if let c = e.KHR_materials_clearcoat { m.coat = c.clearcoatFactor ?? 0; m.coatRoughness = c.clearcoatRoughnessFactor ?? 0 }
                if let s = e.KHR_materials_sheen { m.sheenColor = rgb(s.sheenColorFactor, .gray(0)); m.sheenRoughness = s.sheenRoughnessFactor ?? 0 }
                if let i = e.KHR_materials_iridescence, (i.iridescenceFactor ?? 0) > 0 { m.filmThickness = i.iridescenceThicknessMaximum ?? 400; m.filmIOR = i.iridescenceIor ?? 1.3 }
                m.anisotropy = e.KHR_materials_anisotropy?.anisotropyStrength ?? 0
            }
            materials[index] = m
            return m
        }
    }
}
