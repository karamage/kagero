import Foundation
import Metal
import simd

extension MTLDevice {
    /// Shared buffer holding `array`; never empty, because Metal rejects zero-length buffers.
    func buffer<T>(_ array: [T], _ label: String) throws -> MTLBuffer {
        let length = max(array.count * MemoryLayout<T>.stride, 16)
        guard let b = filledBuffer(array, length) else { throw KageroError.gpu("out of memory allocating \(length >> 20) MB for \(label)") }
        b.label = label
        return b
    }

    // Kept apart from the throwing function above: with Swift 6.3 at -O, calling `withUnsafeBytes`
    // there made the function report an error that was never thrown.
    @inline(never)
    private func filledBuffer<T>(_ array: [T], _ length: Int) -> MTLBuffer? {
        guard let b = makeBuffer(length: length, options: .storageModeShared) else { return nil }
        array.withUnsafeBytes { if let p = $0.baseAddress { b.contents().copyMemory(from: p, byteCount: $0.count) } }
        return b
    }
}

extension MTLCommandQueue {
    /// Encodes, commits and waits. Returns the time spent on the GPU.
    ///
    /// macOS aborts compute work that makes the desktop stutter, which happens whenever something else
    /// keeps the GPU busy. Such failures are temporary, so the work is encoded again after a pause.
    /// `body` must therefore be safe to repeat. Accumulating samples is: every pixel counts its own.
    @discardableResult
    func run(attempts: Int = 6, _ body: (MTLCommandBuffer) throws -> Void) throws -> TimeInterval {
        for attempt in 1... {
            guard let cb = makeCommandBuffer() else { throw KageroError.gpu("cannot create command buffer") }
            try body(cb)
            cb.commit(); cb.waitUntilCompleted()
            guard let e = cb.error else { return cb.gpuEndTime - cb.gpuStartTime }
            let permanent: [MTLCommandBufferError.Code] = [.outOfMemory, .pageFault, .invalidResource, .notPermitted, .accessRevoked]
            if attempt >= attempts || permanent.contains((e as? MTLCommandBufferError)?.code ?? .none) { throw KageroError.gpu(e.localizedDescription) }
            Thread.sleep(forTimeInterval: 0.1 * Double(attempt))
        }
        fatalError("unreachable")
    }
}

extension MTLCommandBuffer {
    func compute(_ p: MTLComputePipelineState, _ size: MTLSize, _ body: (MTLComputeCommandEncoder) -> Void) {
        let e = makeComputeCommandEncoder()!
        e.setComputePipelineState(p)
        body(e)
        let w = p.threadExecutionWidth, h = max(p.maxTotalThreadsPerThreadgroup / w, 1)
        let group = size.height == 1 && size.depth == 1 ? MTLSize(width: w, height: 1, depth: 1) : MTLSize(width: w, height: min(h, 8), depth: 1)
        e.dispatchThreads(size, threadsPerThreadgroup: group)
        e.endEncoding()
    }
}

/// Tables that depend only on the device, computed once.
final class SharedTables {
    let albedo, coefficients, tables, toRGB: MTLBuffer

    init(device: MTLDevice, queue: MTLCommandQueue, shaders: ShaderLibrary) throws {
        guard let a = device.makeBuffer(length: 32 * 32 * 12, options: .storageModeShared),
              let c = device.makeBuffer(length: 3 * 32 * 32 * 32 * 12, options: .storageModeShared) else { throw KageroError.gpu("out of memory") }
        albedo = a; coefficients = c
        tables = try device.buffer(SpectralData.tables, "spectral tables")
        toRGB = try device.buffer(SpectralData.matrixRows, "XYZ to RGB")
        let basis = try device.buffer(SpectralData.fitBasis, "fit basis")
        var count = UInt32(SpectralData.fitBasis.count)
        let fit = try shaders.pipeline("fitSpectra"), integrate = try shaders.pipeline("integrateAlbedo")
        try queue.run { cb in
            cb.compute(fit, MTLSize(width: 32, height: 32, depth: 3)) { e in
                e.setBuffer(c, offset: 0, index: 0); e.setBuffer(basis, offset: 0, index: 1); e.setBytes(&count, length: 4, index: 2)
            }
            cb.compute(integrate, MTLSize(width: 32, height: 32, depth: 1)) { $0.setBuffer(a, offset: 0, index: 0) }
        }
    }
}

/// A `Scene` flattened into GPU buffers and acceleration structures.
final class GPUScene {
    private(set) var accelerationStructure: MTLAccelerationStructure!
    private var bottomLevels: [MTLAccelerationStructure] = []
    private var textures: [MTLTexture] = []
    let vertices, indices, instances, materials, textureTable, lights, lightAlias: MTLBuffer
    private(set) var envTexture: MTLTexture!
    private(set) var envAlias: MTLBuffer!
    private(set) var envSize = SIMD2<Int>(1, 1)
    private(set) var hasEnvironmentLight = false
    private(set) var envRotation: Float = 0
    private(set) var envIntensity: Float = 1
    private(set) var sun: (direction: Vec3, cosRadius: Float, radiance: RGB)?
    private let clouds: Clouds?, haze: Haze?, observer: Vec3
    /// Weather part of the render parameters.
    private(set) var weather = RenderParams()
    /// The environment without clouds, then the cloud map, noise and light volume (small dummies if unused).
    private(set) var weatherTextures: [MTLTexture] = []
    let lightCount: Int
    /// Glass, subsurface, patterns, pass-through surfaces, scattering interiors: see the function constants.
    let features: [Bool]
    let triangleCount: Int

    private let device: MTLDevice, queue: MTLCommandQueue, shaders: ShaderLibrary

    init(_ scene: Scene, device: MTLDevice, queue: MTLCommandQueue, shaders: ShaderLibrary) throws {
        self.device = device; self.queue = queue; self.shaders = shaders
        clouds = scene.clouds; haze = scene.haze; observer = scene.camera.position
        // Every object is a group of one; a scatter adds a group per part of its model.
        typealias Group = (mesh: Mesh, material: Material, transforms: [Transform])
        let groups: [Group] = scene.objects.map { ($0.mesh, $0.material, [$0.transform]) }
            + scene.scatters.flatMap { s in s.model.objects.map { o in (o.mesh, o.material, s.transforms.map { $0 * o.transform }) } }
        guard groups.contains(where: { !$0.transforms.isEmpty }) else { throw KageroError.scene("the scene contains no objects") }

        // --- Geometry: shared vertex and index pools.
        var meshIndex: [ObjectIdentifier: Int] = [:], meshes = [Mesh]()
        for o in groups where meshIndex[ObjectIdentifier(o.mesh)] == nil {
            guard o.mesh.triangleCount > 0 else { throw KageroError.scene("a mesh has no triangles") }
            meshIndex[ObjectIdentifier(o.mesh)] = meshes.count; meshes.append(o.mesh)
        }
        let vertexTotal = meshes.reduce(0) { $0 + $1.positions.count }, indexTotal = meshes.reduce(0) { $0 + $1.triangleCount * 3 }
        guard let vb = device.makeBuffer(length: vertexTotal * MemoryLayout<GPUVertex>.stride, options: .storageModeShared),
              let ib = device.makeBuffer(length: indexTotal * 4, options: .storageModeShared) else { throw KageroError.gpu("scene geometry does not fit in memory") }
        vertices = vb; indices = ib
        let vp = vb.contents().assumingMemoryBound(to: GPUVertex.self), ip = ib.contents().assumingMemoryBound(to: UInt32.self)
        var vertexOffsets = [Int](), indexOffsets = [Int](), v0 = 0, i0 = 0
        for m in meshes {
            vertexOffsets.append(v0); indexOffsets.append(i0)
            let tangents = m.tangents()
            for k in 0..<m.positions.count {
                let p = m.positions[k], n = m.normals[k], t = m.uvs[k], g = tangents[k]
                vp[v0 + k] = GPUVertex(px: p.x, py: p.y, pz: p.z, nx: n.x, ny: n.y, nz: n.z, u: t.x, v: t.y, tx: g.x, ty: g.y, tz: g.z, tw: g.w)
            }
            for k in 0..<m.triangleCount * 3 { ip[i0 + k] = m.indices[k] }
            v0 += m.positions.count; i0 += m.triangleCount * 3
        }

        // --- Materials and textures.
        var textureIndex: [ObjectIdentifier: Int] = [:], sources = [Texture]()
        func slot(_ t: Texture?) -> Int32 {
            guard let t else { return -1 }
            if let i = textureIndex[ObjectIdentifier(t)] { return Int32(i) }
            textureIndex[ObjectIdentifier(t)] = sources.count; sources.append(t)
            return Int32(sources.count - 1)
        }
        let gpuMaterials = groups.map { Self.convert($0.material, slot) }
        materials = try device.buffer(gpuMaterials, "materials")
        features = [
            gpuMaterials.contains { $0.surface.w > 0 },
            gpuMaterials.contains { $0.subsurface.w > 0 },
            gpuMaterials.contains { $0.extra.z > 0 || $0.detail.y > 0 },
            gpuMaterials.contains { Self.mask($0) == 2 },
            gpuMaterials.contains { $0.surface.w > 0 && simd_reduce_max(RGB($0.scattering.x, $0.scattering.y, $0.scattering.z)) > 0 },
            scene.haze != nil || scene.clouds != nil,
            scene.clouds != nil,
            gpuMaterials.contains { $0.landscape.z > 0 },
            gpuMaterials.contains { Self.mask($0) == 4 },
        ]
        textures = try Self.upload(sources, device: device, queue: queue)
        textureTable = try device.buffer(textures.map { $0.gpuResourceID }, "texture table")

        // --- Instances and emissive triangles.
        let instanceTotal = groups.reduce(0) { $0 + $1.transforms.count }
        var descriptors = [MTLAccelerationStructureInstanceDescriptor]()
        var gpuInstances = [GPUInstance](), gpuLights = [GPULight](), powers = [Float](), triangles = 0
        gpuInstances.reserveCapacity(instanceTotal); descriptors.reserveCapacity(instanceTotal)
        for (index, o) in groups.enumerated() { for transform in o.transforms {
            let mi = meshIndex[ObjectIdentifier(o.mesh)]!, m = transform.matrix.transpose
            let linear = transform.linear
            guard abs(linear.determinant) > 0, linear.determinant.isFinite else { throw KageroError.scene("object \(index) has a degenerate transform") }
            let n = linear.inverse         // rows of the inverse transpose are the columns of the inverse
            var lightOffset = noIndex
            let e = o.material.emission
            if simd_reduce_max(e) > 0 {
                lightOffset = UInt32(gpuLights.count)
                let mirrored = linear.determinant < 0, mesh = o.mesh
                for t in 0..<mesh.triangleCount {
                    let k = (0..<3).map { Int(mesh.indices[t * 3 + $0]) }
                    let p = k.map { transform.point(mesh.positions[$0]) }
                    let g = simd_cross(mesh.positions[k[1]] - mesh.positions[k[0]], mesh.positions[k[2]] - mesh.positions[k[0]])
                    let swap = (simd_dot(g, mesh.normals[k[0]] + mesh.normals[k[1]] + mesh.normals[k[2]]) < 0) != mirrored
                    let e1 = p[swap ? 2 : 1] - p[0], e2 = p[swap ? 1 : 2] - p[0], area = simd_length(simd_cross(e1, e2)) / 2
                    gpuLights.append(GPULight(p0Material: Vec4(p[0], Float(bitPattern: UInt32(index))), e1Area: Vec4(e1, max(area, 1e-20)), e2Pdf: Vec4(e2, 0)))
                    powers.append(area * luminance(e))
                }
            }
            gpuInstances.append(GPUInstance(toWorld: (m.columns.0, m.columns.1, m.columns.2),
                                            normalToWorld: (Vec4(n.columns.0.x, n.columns.0.y, n.columns.0.z, 0), Vec4(n.columns.1.x, n.columns.1.y, n.columns.1.z, 0), Vec4(n.columns.2.x, n.columns.2.y, n.columns.2.z, 0)),
                                            vertexOffset: UInt32(vertexOffsets[mi]), indexOffset: UInt32(indexOffsets[mi] / 3), material: UInt32(index), lightOffset: lightOffset))
            descriptors.append(Self.descriptor(transform, mesh: mi, mask: Self.mask(gpuMaterials[index])))
            triangles += o.mesh.triangleCount
        } }
        let alias = makeAliasTable(powers)
        for i in gpuLights.indices { gpuLights[i].e2Pdf.w = alias[i].pdf }
        lightCount = powers.contains { $0 > 0 } ? gpuLights.count : 0
        triangleCount = triangles
        lights = try device.buffer(gpuLights, "lights"); lightAlias = try device.buffer(alias, "light alias table")
        instances = try device.buffer(gpuInstances, "instances")

        try buildAccelerationStructures(meshes, &descriptors, vertexOffsets, indexOffsets)
        try loadEnvironment(scene.environment)
    }

    var allTextures: [MTLTexture] { textures }
    var allBottomLevels: [MTLAccelerationStructure] { bottomLevels }

    // MARK: Conversion

    private static func convert(_ m: Material, _ slot: (Texture?) -> Int32) -> GPUMaterial {
        var g = GPUMaterial()
        g.baseColor = Vec4(m.baseColor, m.opacity)
        g.emission = Vec4(m.emission, m.alphaCutoff ?? -1)
        g.surface = Vec4(m.roughness, m.metallic, m.ior, m.transmission)
        g.coat = Vec4(m.coat, m.coatRoughness, m.coatIOR, m.anisotropy)
        g.sheen = Vec4(m.sheenColor, m.sheenRoughness)
        g.subsurface = Vec4(m.subsurfaceRadius, m.subsurface)
        g.absorption = Vec4(m.absorptionColor, m.absorptionDepth)
        g.scattering = Vec4(m.scattering, m.scatteringAnisotropy)
        // Cauchy B from the Abbe number (d, F and C lines, micrometres).
        let b: Float = m.abbeNumber > 0 ? (m.ior - 1) / (m.abbeNumber * (1 / (0.4861 * 0.4861) - 1 / (0.6563 * 0.6563))) : 0
        g.film = Vec4(m.filmThickness, m.filmIOR, b, m.diffuseRoughness)
        g.detail = Vec4(m.normalScale, m.imperfections, m.bump, m.imperfectionScale)
        g.uvTransform = Vec4(m.uvScale.x, m.uvScale.y, m.uvOffset.x, m.uvOffset.y)
        var kind: Int32 = 0
        switch m.pattern {
        case nil: break
        case .checker(let c, let s): kind = 1; g.patternColor = Vec4(c, 0); g.detail.w = s
        case .marble(let c, let a, let s): kind = 2; g.patternColor = Vec4(c, a); g.detail.w = s
        case .wood(let c, let s): kind = 3; g.patternColor = Vec4(c, 0); g.detail.w = s
        case .concrete(let c, let a, let s): kind = 4; g.patternColor = Vec4(c, a); g.detail.w = s
        case .ripples(let s): kind = 5; g.detail.w = s
        case .tiles(let c, let w, let s): kind = 6; g.patternColor = Vec4(c, w); g.detail.w = s
        case .water(let t, let s): kind = 7; g.patternColor.w = t; g.detail.w = s
        }
        g.textures = SIMD4(slot(m.baseColorTexture), slot(m.metallicRoughnessTexture), slot(m.normalTexture), slot(m.emissionTexture))
        g.extra = SIMD4(slot(m.roughnessTexture), Int32(m.measuredMetal?.rawValue ?? 0), kind, Int32(m.mediumPriority))
        g.flags.y = m.filmVariation.bitPattern
        g.flags.z = m.translucency.bitPattern
        if m.clearShadows, m.transmission > 0 { g.flags.x |= MaterialFlag.clearShadows }
        if let l = m.landscape {
            g.landscape = Vec4(min(l.snowLine, 1e9), min(l.meadowLine, 1e9), 1 / max(l.textureSize, 1e-3), l.relief)
            g.patternColor = Vec4(l.meadowTint, max(l.shoreLine, -1e9))
            g.textures = SIMD4(slot(m.baseColorTexture), slot(l.meadowTexture), -1, -1); g.extra.x = -1
            return g
        }
        if m.thinWalled { g.flags.x |= MaterialFlag.thinWalled }
        if m.emitsBothSides { g.flags.x |= MaterialFlag.twoSidedEmission }
        if m.usesAlpha || m.opacity < 1 { g.flags.x |= MaterialFlag.hasAlpha }
        if m.flatShading { g.flags.x |= MaterialFlag.flatShading }
        return g
    }

    private static func upload(_ sources: [Texture], device: MTLDevice, queue: MTLCommandQueue) throws -> [MTLTexture] {
        var results = [Result<MTLTexture, Error>?](repeating: nil, count: sources.count)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: sources.count) { i in
            let r = Result<MTLTexture, Error> {
                let image = try sources[i].decode()
                let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: sources[i].colorSpace == .sRGB ? .rgba8Unorm_srgb : .rgba8Unorm, width: image.width, height: image.height, mipmapped: true)
                d.usage = .shaderRead; d.storageMode = .shared
                guard let t = device.makeTexture(descriptor: d) else { throw KageroError.gpu("cannot allocate texture") }
                image.pixels.withUnsafeBytes { t.replace(region: MTLRegionMake2D(0, 0, image.width, image.height), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: image.width * 4) }
                return t
            }
            lock.lock(); results[i] = r; lock.unlock()
        }
        let textures = try results.map { try $0!.get() }
        for t in textures where t.mipmapLevelCount > 1 {
            try queue.run { cb in let e = cb.makeBlitCommandEncoder()!; e.generateMipmaps(for: t); e.endEncoding() }
        }
        return textures
    }

    // MARK: Acceleration structures

    private func buildAccelerationStructures(_ meshes: [Mesh], _ descriptors: inout [MTLAccelerationStructureInstanceDescriptor], _ vertexOffsets: [Int], _ indexOffsets: [Int]) throws {
        for (i, m) in meshes.enumerated() {
            let g = MTLAccelerationStructureTriangleGeometryDescriptor()
            g.vertexBuffer = vertices; g.vertexBufferOffset = vertexOffsets[i] * MemoryLayout<GPUVertex>.stride
            g.vertexStride = MemoryLayout<GPUVertex>.stride; g.vertexFormat = .float3
            g.indexBuffer = indices; g.indexBufferOffset = indexOffsets[i] * 4; g.indexType = .uint32
            g.triangleCount = m.triangleCount; g.opaque = true
            let d = MTLPrimitiveAccelerationStructureDescriptor()
            d.geometryDescriptors = [g]
            bottomLevels.append(try build(d, compact: true))
        }
        let d = MTLInstanceAccelerationStructureDescriptor()
        d.instancedAccelerationStructures = bottomLevels
        d.instanceCount = descriptors.count
        d.instanceDescriptorBuffer = device.makeBuffer(bytes: &descriptors, length: descriptors.count * MemoryLayout<MTLAccelerationStructureInstanceDescriptor>.stride)
        accelerationStructure = try build(d, compact: false)
    }

    /// Ray mask of a material: 1 solid, 2 panes and clear water, 4 cut-outs.
    private static func mask(_ m: GPUMaterial) -> UInt32 {
        if m.flags.x & MaterialFlag.hasAlpha != 0 { return 4 }
        return m.flags.x & MaterialFlag.clearShadows != 0 || (m.flags.x & MaterialFlag.thinWalled != 0 && m.surface.w > 0) ? 2 : 1
    }

    private static func descriptor(_ t: Transform, mesh: Int, mask: UInt32) -> MTLAccelerationStructureInstanceDescriptor {
        var d = MTLAccelerationStructureInstanceDescriptor()
        let c = t.matrix.columns
        func pack(_ v: Vec4) -> MTLPackedFloat3 { MTLPackedFloat3Make(v.x, v.y, v.z) }
        d.transformationMatrix = MTLPackedFloat4x3(columns: (pack(c.0), pack(c.1), pack(c.2), pack(c.3)))
        d.options = .opaque; d.mask = mask; d.accelerationStructureIndex = UInt32(mesh)
        return d
    }

    private func build(_ d: MTLAccelerationStructureDescriptor, compact: Bool) throws -> MTLAccelerationStructure {
        let sizes = device.accelerationStructureSizes(descriptor: d)
        guard let full = device.makeAccelerationStructure(size: sizes.accelerationStructureSize),
              let scratch = device.makeBuffer(length: max(sizes.buildScratchBufferSize, 16), options: .storageModePrivate),
              let sizeBuffer = device.makeBuffer(length: 8, options: .storageModeShared) else { throw KageroError.gpu("cannot allocate acceleration structure") }
        try queue.run { cb in
            let e = cb.makeAccelerationStructureCommandEncoder()!
            e.build(accelerationStructure: full, descriptor: d, scratchBuffer: scratch, scratchBufferOffset: 0)
            if compact { e.writeCompactedSize(accelerationStructure: full, buffer: sizeBuffer, offset: 0) }
            e.endEncoding()
        }
        let size = Int(sizeBuffer.contents().load(as: UInt32.self))
        guard compact, size > 0, size < sizes.accelerationStructureSize, let small = device.makeAccelerationStructure(size: size) else { return full }
        try queue.run { cb in
            let e = cb.makeAccelerationStructureCommandEncoder()!
            e.copyAndCompact(sourceAccelerationStructure: full, destinationAccelerationStructure: small)
            e.endEncoding()
        }
        return small
    }

    // MARK: Environment

    func loadEnvironment(_ environment: Environment) throws {
        envRotation = environment.rotation / 360; envIntensity = environment.intensity; sun = nil
        var image: FloatImage, groundAlbedo = RGB.gray(0.18)
        switch environment.kind {
        case .constant(let c): image = FloatImage(width: 1, height: 1, pixels: [Vec4(c, 1)])
        case .pixels(let p, let w, let h):
            guard p.count == w * h, w > 0, h > 0 else { throw KageroError.scene("environment pixel count does not match its size") }
            image = FloatImage(width: w, height: h, pixels: p.map { Vec4($0, 1) })
        case .image(let url): image = try ImageFile.readLinear(url)
        case .sky(let sky): image = try renderSky(sky); groundAlbedo = sky.groundAlbedo
        }
        if clouds != nil, sun == nil { throw KageroError.scene("Clouds need Environment.sky with the sun above the horizon") }
        try loadWeather(&image, groundAlbedo)
        envTexture = try upload(image)

        // Importance map: luminance times solid angle, at most 2048x1024 cells.
        let w = min(image.width, 2048), h = min(image.height, 1024), fx = image.width / w, fy = image.height / h
        var weights = [Float](repeating: 0, count: w * h)
        weights.withUnsafeMutableBufferPointer { out in
            image.pixels.withUnsafeBufferPointer { px in
                for y in 0..<h {
                    let s = h == 1 ? 1 : sinf((Float(y) + 0.5) / Float(h) * .pi)
                    for x in 0..<w {
                        var sum: Float = 0
                        for j in 0..<fy { for i in 0..<fx { let p = px[(y * fy + j) * image.width + x * fx + i]; sum += luminance(RGB(p.x, p.y, p.z)) } }
                        out[y * w + x] = max(sum, 0) * s
                    }
                }
            }
        }
        hasEnvironmentLight = weights.contains { $0 > 0 } && envIntensity > 0
        envSize = SIMD2(w, h)
        envAlias = try device.buffer(makeAliasTable(weights), "environment alias table")
    }

    private func upload(_ image: FloatImage) throws -> MTLTexture {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: device.supports32BitFloatFiltering ? .rgba32Float : .rgba16Float, width: image.width, height: image.height, mipmapped: false)
        d.usage = .shaderRead; d.storageMode = .shared
        guard let t = device.makeTexture(descriptor: d) else { throw KageroError.gpu("cannot allocate environment texture") }
        let region = MTLRegionMake2D(0, 0, image.width, image.height)
        if device.supports32BitFloatFiltering {
            image.pixels.withUnsafeBytes { t.replace(region: region, mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: image.width * 16) }
        } else {
            let half = image.pixels.map { SIMD4<Float16>(simd_min($0, Vec4(repeating: 65504))) }
            half.withUnsafeBytes { t.replace(region: region, mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: image.width * 8) }
        }
        return t
    }

    private func texture(_ format: MTLPixelFormat, _ w: Int, _ h: Int, _ depth: Int = 0) throws -> MTLTexture {
        let d = MTLTextureDescriptor()
        d.textureType = depth > 0 ? .type3D : .type2D
        d.pixelFormat = format; d.width = w; d.height = h; d.depth = max(depth, 1); d.usage = [.shaderRead, .shaderWrite]; d.storageMode = .shared
        guard let t = device.makeTexture(descriptor: d) else { throw KageroError.gpu("cannot allocate weather texture") }
        return t
    }

    /// Fills `weather` and, if there are clouds, builds their tables and paints them into `image`.
    private func loadWeather(_ image: inout FloatImage, _ groundAlbedo: RGB) throws {
        weather = RenderParams()
        guard haze != nil || clouds != nil else {
            if weatherTextures.isEmpty { weatherTextures = [try texture(.rgba16Float, 1, 1), try texture(.rg16Float, 1, 1), try texture(.rgba8Unorm, 1, 1, 1), try texture(.rg16Float, 1, 1, 1)] }
            return
        }
        let clearSky = try upload(image), h = haze ?? Haze(visibility: 120)
        weather.haze = Vec4(h.molecules, max(3.912 / (max(h.visibility, 0.05) * 1000) - 1.3558e-5 * h.molecules, 0), h.layerHeight, h.groundLevel)
        weather.env = Vec4(envRotation, envIntensity, 1, 0)
        if let s = sun { weather.sunDir = Vec4(s.direction, s.cosRadius) }
        guard let c = clouds, let s = sun else {
            weatherTextures = [clearSky, try texture(.rg16Float, 1, 1), try texture(.rgba8Unorm, 1, 1, 1), try texture(.rg16Float, 1, 1, 1)]
            return
        }
        // Average light from above and from the ground, for the shaded side of the clouds.
        var sky = RGB(), weight: Float = 0
        for y in 0..<image.height / 2 {
            let theta = (Float(y) + 0.5) / Float(image.height) * .pi, w = sinf(theta) * cosf(theta)
            for x in stride(from: 0, to: image.width, by: 4) { let p = image.pixels[y * image.width + x]; sky += RGB(p.x, p.y, p.z) * w; weight += w }
        }
        sky *= envIntensity / max(weight, 1e-6)
        let irradiance = s.radiance * (2 * .pi * (1 - s.cosRadius))
        weather.cloudLayer = Vec4(c.base, c.base + max(c.thickness, 10), simd_clamp(c.coverage, 0, 1), max(c.density, 1e-5))
        weather.cloudDomain = Vec4(36000, c.offset.x, c.offset.y, simd_clamp(c.erosion, 0, 0.95))
        weather.cirrus = Vec4(c.cirrus, 9000, 0, 0)
        weather.cloudSun = Vec4(irradiance, 0); weather.cloudSky = Vec4(sky, 0)
        let sunlit: Float = max(s.direction.y, 0) * (1 - 0.6 * c.coverage) / .pi
        let ground: RGB = irradiance * sunlit + sky
        weather.cloudGround = Vec4(groundAlbedo * ground, 0)
        weather.camPos = Vec4(observer, 0)

        let map = try texture(.rg16Float, 1024, 1024), noise = try texture(.rgba8Unorm, 128, 128, 128), light = try texture(.rg16Float, 288, 48, 288)
        let baked = try texture(.rgba32Float, 2048, 1024)
        var p = weather, seed = Float(c.seed % 1000) * 16
        let length = MemoryLayout<RenderParams>.stride
        let makeNoise = try shaders.pipeline("cloudNoise"), makeMap = try shaders.pipeline("cloudWeather")
        let makeLight = try shaders.pipeline("cloudLight"), bake = try shaders.pipeline("cloudEnvironment")
        try queue.run { $0.compute(makeNoise, MTLSize(width: 128, height: 128, depth: 128)) { $0.setTexture(noise, index: 0) } }
        try queue.run { cb in
            cb.compute(makeMap, MTLSize(width: 1024, height: 1024, depth: 1)) { e in e.setTexture(map, index: 0); e.setBytes(&p, length: length, index: 0); e.setBytes(&seed, length: 4, index: 1) }
        }
        try queue.run { cb in
            cb.compute(makeLight, MTLSize(width: 288, height: 48, depth: 288)) { e in e.setTexture(light, index: 0); e.setTexture(map, index: 1); e.setTexture(noise, index: 2); e.setBytes(&p, length: length, index: 0) }
        }
        try queue.run { cb in
            cb.compute(bake, MTLSize(width: 2048, height: 1024, depth: 1)) { e in
                e.setBytes(&p, length: length, index: 0)
                for (i, t) in [baked, clearSky, map, noise, light].enumerated() { e.setTexture(t, index: i) }
            }
        }
        weatherTextures = [clearSky, map, noise, light]
        image = FloatImage(width: 2048, height: 1024, pixels: [Vec4](repeating: Vec4(), count: 2048 * 1024))
        image.pixels.withUnsafeMutableBytes { baked.getBytes($0.baseAddress!, bytesPerRow: 2048 * 16, from: MTLRegionMake2D(0, 0, 2048, 1024), mipmapLevel: 0) }
    }

    private func renderSky(_ sky: Sky) throws -> FloatImage {
        let w = 1024, h = 512, direction = simd_normalize(sky.sunDirection)
        let radius = sky.sunSize * 0.5 * .pi / 180
        var p = SkyParams(sunDir: Vec4(direction, sky.turbidity), ground: Vec4(sky.groundAlbedo, 20), observer: Vec4(max(sky.altitude, 0.001), sky.ozone, radius, 0))
        let m = SpectralData.matrixRows
        p.toRGB = (m[0], m[1], m[2])
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float, width: w, height: h, mipmapped: false)
        d.usage = [.shaderRead, .shaderWrite]; d.storageMode = .shared
        guard let t = device.makeTexture(descriptor: d), let ms = device.makeBuffer(length: 32 * 32 * 4 * 16, options: .storageModePrivate),
              let sunBuffer = device.makeBuffer(length: 16, options: .storageModeShared) else { throw KageroError.gpu("cannot allocate sky") }
        let multi = try shaders.pipeline("skyMultiScatter"), render = try shaders.pipeline("skyRender"), disc = try shaders.pipeline("skySun")
        try queue.run { cb in
            cb.compute(multi, MTLSize(width: 32, height: 32, depth: 1)) { e in e.setBytes(&p, length: MemoryLayout<SkyParams>.stride, index: 0); e.setBuffer(ms, offset: 0, index: 1) }
            cb.compute(render, MTLSize(width: w, height: h, depth: 1)) { e in e.setBytes(&p, length: MemoryLayout<SkyParams>.stride, index: 0); e.setBuffer(ms, offset: 0, index: 1); e.setTexture(t, index: 0) }
            cb.compute(disc, MTLSize(width: 1, height: 1, depth: 1)) { e in e.setBytes(&p, length: MemoryLayout<SkyParams>.stride, index: 0); e.setBuffer(sunBuffer, offset: 0, index: 1) }
        }
        var image = FloatImage(width: w, height: h, pixels: [Vec4](repeating: Vec4(), count: w * h))
        image.pixels.withUnsafeMutableBytes { t.getBytes($0.baseAddress!, bytesPerRow: w * 16, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0) }
        let s = sunBuffer.contents().load(as: Vec4.self), radiance = RGB(s.x, s.y, s.z) * envIntensity
        if sky.showsSun, simd_reduce_max(radiance) > 0 {
            // The sky itself ignores the rotation of the environment, so the sun direction can be used as is.
            envRotation = 0
            sun = (direction, cosf(radius), radiance)
        }
        return image
    }
}
