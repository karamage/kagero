import AppKit
import Kagero
import KageroGallery
import SwiftUI
import UniformTypeIdentifiers
import simd

@MainActor final class ViewerModel: ObservableObject {
    @Published var sceneName = "" { didSet { if sceneName != oldValue, let g = Gallery.scene(named: sceneName) { open(g) } } }
    @Published var status = RenderLoop.Status()
    @Published var development = Development() { didSet { push() } }
    @Published var denoise = true { didSet { push() } }
    @Published var camera = Camera(position: Vec3(0, 1, 5), target: Vec3())
    @Published var loading = true
    @Published var message: String?
    let loop = RenderLoop()

    init() { loop.onStatus = { s in Task { @MainActor [weak self] in self?.status = s } } }

    var stops: Float {
        get { switch development.exposure { case .auto(let s), .manual(let s): return s } }
        set { development.exposure = .auto(newValue) }
    }
    private func push() { loop.set(development: development, denoise: denoise) }

    func open(_ g: GalleryScene) {
        loading = true; development = g.development
        let settings = RenderSettings().with { $0.maxDepth = g.maxDepth; $0.indirectClamp = g.indirectClamp }
        let make = g.make
        loop.load({ (try make(), settings) }, ready: ready)
    }
    func open(_ url: URL) {
        loading = true; sceneName = ""; development = Development()
        loop.load({
            let model = try Model(contentsOf: url).grounded(), radius = model.bounds.radius
            let s = Scene { model; Environment.sky(Sky(sunElevation: 40, sunAzimuth: 140)); Object(.disk(radius: radius * 60), .matte(.gray(0.45))) }
            let all = s.objects; s.objects = model.objects; s.frame(); s.objects = all
            return (s, RenderSettings())
        }, ready: ready)
    }
    private var ready: @Sendable (Camera) -> Void { { c in Task { @MainActor [weak self] in self?.camera = c; self?.loading = false } } }

    func move(_ change: (inout Camera) -> Void) { change(&camera); loop.set(camera: camera, moving: true) }
    func orbit(_ dx: Float, _ dy: Float) {
        move { c in
            var v = c.position - c.target; let r = simd_length(v)
            var yaw = atan2f(v.x, v.z), pitch = asinf(simd_clamp(v.y / r, -1, 1))
            yaw -= dx * 0.006; pitch = simd_clamp(pitch + dy * 0.006, -1.5, 1.5)
            v = Vec3(sinf(yaw) * cosf(pitch), sinf(pitch), cosf(yaw) * cosf(pitch)) * r
            c.position = c.target + v
        }
    }
    func pan(_ dx: Float, _ dy: Float) {
        move { c in
            let f = simd_normalize(c.target - c.position), r = simd_normalize(simd_cross(f, c.up)), u = simd_cross(r, f), s = simd_length(c.target - c.position) * 0.0012
            let d = (-r * dx + u * dy) * s
            c.position += d; c.target += d
        }
    }
    func dolly(_ amount: Float) { move { c in c.position = c.target + (c.position - c.target) * expf(amount) } }
    func focus(at p: Vec2) { loop.pick(p) { d in Task { @MainActor [weak self] in self?.move { $0.focusDistance = d; if !$0.fStop.isFinite { $0.fStop = 2.8 } } } } }

    func save() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png, .jpeg, .tiff, UTType("com.ilm.openexr-image") ?? .png]
        panel.nameFieldStringValue = (sceneName.isEmpty ? "render" : sceneName) + ".png"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        loop.save(to: url) { e in Task { @MainActor [weak self] in self?.message = e ?? "Saved \(url.lastPathComponent)" } }
    }
    func chooseModel() {
        let panel = NSOpenPanel(); panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url { open(url) }
    }
}

final class RenderNSView: NSView {
    let model: ViewerModel
    private var dragged = false
    init(model: ViewerModel) { self.model = model; super.init(frame: .zero); wantsLayer = true }
    required init?(coder: NSCoder) { fatalError("not used") }
    override func makeBackingLayer() -> CALayer { model.loop.layer }
    override var acceptsFirstResponder: Bool { true }

    private func updateSize() {
        // Path tracing at one sample per point is plenty while exploring; Retina would cost four times as much.
        let s = SIMD2(Int(bounds.width), Int(bounds.height))
        if s.x > 15, s.y > 15 { model.loop.resize(s) }
    }
    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); updateSize() }
    override func mouseDown(with e: NSEvent) { dragged = false }
    override func mouseDragged(with e: NSEvent) {
        dragged = true
        if e.modifierFlags.contains(.shift) { model.pan(Float(e.deltaX), Float(e.deltaY)) } else { model.orbit(Float(e.deltaX), Float(e.deltaY)) }
    }
    override func rightMouseDragged(with e: NSEvent) { model.pan(Float(e.deltaX), Float(e.deltaY)) }
    override func mouseUp(with e: NSEvent) {
        guard !dragged else { return }
        let p = convert(e.locationInWindow, from: nil)
        model.focus(at: Vec2(Float(p.x / bounds.width), Float(1 - p.y / bounds.height)))
    }
    override func scrollWheel(with e: NSEvent) { model.dolly(Float(-e.scrollingDeltaY) * (e.hasPreciseScrollingDeltas ? 0.004 : 0.05)) }
    override func magnify(with e: NSEvent) { model.dolly(Float(-e.magnification)) }
}

struct RenderView: NSViewRepresentable {
    let model: ViewerModel
    func makeNSView(context: Context) -> RenderNSView { RenderNSView(model: model) }
    func updateNSView(_ v: RenderNSView, context: Context) {}
}

struct Dial: View {
    let title: String, format: String
    @Binding var value: Float
    let range: ClosedRange<Float>
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack { Text(title); Spacer(); Text(String(format: format, value)).monospacedDigit().foregroundStyle(.secondary) }
            Slider(value: $value, in: range).accessibilityLabel(title)
        }
    }
}

struct ContentView: View {
    @ObservedObject var model: ViewerModel
    private func lens(_ get: @escaping (Camera) -> Float, _ set: @escaping (inout Camera, Float) -> Void) -> Binding<Float> {
        Binding(get: { get(model.camera) }, set: { v in model.move { set(&$0, v) } })
    }
    var body: some View {
        HStack(spacing: 0) {
            ZStack {
                RenderView(model: model)
                if model.loading { ProgressView().controlSize(.large) }
                if let e = model.status.error {
                    Text(e).padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8)).padding(40).textSelection(.enabled)
                }
            }
            .dropDestination(for: URL.self) { urls, _ in guard let u = urls.first else { return false }; model.open(u); return true }
            Form {
                Section("Scene") {
                    Picker("Gallery", selection: $model.sceneName) {
                        Text("—").tag("")
                        ForEach(Gallery.all, id: \.name) { Text($0.name).tag($0.name) }
                    }
                    Button("Open Model…") { model.chooseModel() }
                }
                Section("Lens") {
                    Dial(title: "Focal length", format: "%.0f mm", value: lens({ $0.focalLength }, { $0.focalLength = $1 }), range: 14...200)
                    Dial(title: "Aperture", format: "f/%.1f", value: lens({ $0.fStop.isFinite ? $0.fStop : 32 }, { $0.fStop = $1 }), range: 0.7...32)
                    Text("Click the image to focus.").font(.caption).foregroundStyle(.secondary)
                }
                Section("Development") {
                    Dial(title: "Exposure", format: "%+.1f EV", value: Binding(get: { model.stops }, set: { model.stops = $0 }), range: -4...4)
                    Picker("Tone curve", selection: $model.development.toneMap) {
                        Text("AgX").tag(ToneMap.agx); Text("AgX Punchy").tag(ToneMap.agxPunchy); Text("ACES").tag(ToneMap.aces); Text("Neutral").tag(ToneMap.neutral)
                    }
                    Dial(title: "Glare", format: "%.2f", value: $model.development.bloom, range: 0...0.3)
                    Dial(title: "Grain", format: "%.2f", value: $model.development.grain, range: 0...1)
                    Toggle("Denoise", isOn: $model.denoise)
                }
                Section {
                    LabeledContent("Samples", value: "\(model.status.samples) / \(model.status.target)")
                    LabeledContent("Size", value: "\(model.status.size.x) × \(model.status.size.y)")
                    Button("Save Image…") { model.save() }
                    if let m = model.message { Text(m).font(.caption).foregroundStyle(.secondary) }
                }
            }
            .formStyle(.grouped).frame(width: 290)
        }
        .frame(minWidth: 860, minHeight: 520)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    var window: NSWindow?
    @MainActor func applicationDidFinishLaunching(_ n: Notification) {
        let model = ViewerModel()
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 720), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        w.title = "Kagero"; w.contentView = NSHostingView(rootView: ContentView(model: model)); w.center(); w.makeKeyAndOrderFront(nil)
        w.isReleasedWhenClosed = false
        window = w
        NSApp.activate(ignoringOtherApps: true)
        let argument = CommandLine.arguments.dropFirst().first { !$0.hasPrefix("-") }
        if let a = argument, FileManager.default.fileExists(atPath: a) { model.open(URL(fileURLWithPath: a)) }
        else { model.sceneName = argument.flatMap { Gallery.scene(named: $0)?.name } ?? "whisky" }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { true }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
let menu = NSMenu(), item = NSMenuItem(), sub = NSMenu()
sub.addItem(withTitle: "Quit Kagero", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
item.submenu = sub; menu.addItem(item); app.mainMenu = menu
app.run()
