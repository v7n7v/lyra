import Foundation
import LyraWinUI

// LyraWinUIGallery: every control in its states on the dark console material.
//   --seconds N         run N seconds with live animation, print frame time and CPU usage, exit
//   --screenshot PATH   write a PNG of the window (offscreen render of the same tree), exit
//   --capture PATH      write a PNG of what the desktop compositor shows for the window (includes native EDITs), exit

@MainActor
final class Gallery {
    let app = Application.shared
    var window: Window!
    var channelFader: Fader!
    var crossFader: Fader!
    var meterL: LevelMeter!
    var meterR: LevelMeter!
    var meterH: LevelMeter!
    var statusLabel: Label!
    var searchField: TextField!
    var clock = 0.0
    var animated = true

    func caption(_ text: String, x: Double, y: Double, w: Double, align: TextAlign = .center, in parent: View) {
        parent.addSubview(Label(text, frame: Rect(x, y, w, 18), style: Theme.text(12, align: align), color: Theme.textSecondary))
    }

    func section(_ text: String, x: Double, y: Double, in parent: View) {
        parent.addSubview(Label(text, frame: Rect(x, y, 300, 16), style: Theme.text(11.5, weight: 700, spacing: 1.6), color: Theme.textDim))
    }

    func build() {
        guard let w = Window(graphics: app.graphics, title: "Lyra UI Gallery", size: Size(1100, 800)) else {
            print("could not create window"); exit(1)
        }
        window = w
        let root = w.rootView
        let panel = Panel(frame: Rect(16, 16, 1068, 768), fill: Theme.panel, border: Theme.panelBorder, cornerRadius: 22, material: true)
        root.addSubview(panel)

        // --- Keys ---
        section("KEYS", x: 48, y: 44, in: panel)
        let k1 = Keycap(frame: Rect(48, 66, 136, 68), legend: "Drop A", mode: .momentary, ledColor: Theme.accentA)
        let k2 = Keycap(frame: Rect(204, 66, 136, 68), legend: "AI DJ", mode: .latching, ledColor: Theme.ledGreen)
        k2.isOn = true
        let k3 = Keycap(frame: Rect(360, 66, 136, 68), legend: "Mix now", mode: .momentary, showsLED: false)
        k3.isHeldDown = true
        let k4 = Keycap(frame: Rect(516, 66, 136, 68), legend: "Disabled", mode: .latching)
        k4.isEnabled = false
        [k1, k2, k3, k4].forEach { panel.addSubview($0) }
        caption("At rest", x: 48, y: 142, w: 136, in: panel)
        caption("Latched: sits lower, LED on", x: 190, y: 142, w: 164, in: panel)
        caption("Pressed: sunk into the panel", x: 346, y: 142, w: 164, in: panel)
        caption("Disabled", x: 516, y: 142, w: 136, in: panel)

        // --- Faders and knobs ---
        section("FADERS AND KNOBS", x: 48, y: 190, in: panel)
        channelFader = Fader(frame: Rect(48, 216, 84, 250), orientation: .vertical, value: 0.7, defaultValue: 0.75)
        panel.addSubview(channelFader)
        caption("Channel fader", x: 38, y: 472, w: 104, in: panel)
        let f2 = Fader(frame: Rect(160, 216, 84, 250), orientation: .vertical, value: 0.25, defaultValue: 0.75, fillMode: .fromMin(Theme.ledGreen))
        panel.addSubview(f2)
        caption("Static 25 percent", x: 150, y: 472, w: 104, in: panel)

        crossFader = Fader(frame: Rect(300, 216, 340, 84), orientation: .horizontal, value: 0.5, defaultValue: 0.5,
                           fillMode: .bipolar(low: Theme.accentA, high: Theme.accentB))
        panel.addSubview(crossFader)
        panel.addSubview(Label("A", frame: Rect(272, 244, 22, 24), style: Theme.text(17, weight: 700, align: .center), color: Theme.accentA))
        panel.addSubview(Label("B", frame: Rect(646, 244, 22, 24), style: Theme.text(17, weight: 700, align: .center), color: Theme.accentB))
        caption("Crossfader", x: 380, y: 304, w: 180, in: panel)

        let kn1 = Knob(frame: Rect(310, 350, 72, 72), value: 0.35, ringColor: Theme.accentA)
        let kn2 = Knob(frame: Rect(404, 350, 72, 72), value: 0.5, bipolar: true, ringColor: Theme.accentA)
        let kn3 = Knob(frame: Rect(498, 350, 72, 72), value: 0.82, bipolar: true, ringColor: Theme.accentB)
        let kn4 = Knob(frame: Rect(592, 350, 72, 72), value: 0.1, ringColor: Theme.ledGreen)
        kn4.isEnabled = false
        [kn1, kn2, kn3, kn4].forEach { panel.addSubview($0) }
        caption("Gain", x: 300, y: 428, w: 92, in: panel)
        caption("Bipolar, detent", x: 384, y: 428, w: 112, in: panel)
        caption("Filter", x: 488, y: 428, w: 92, in: panel)
        caption("Disabled", x: 582, y: 428, w: 92, in: panel)

        // --- Meters ---
        section("LEVEL METERS", x: 48, y: 516, in: panel)
        meterL = LevelMeter(frame: Rect(52, 542, 16, 196), orientation: .vertical, segmentCount: 26)
        meterR = LevelMeter(frame: Rect(80, 542, 16, 196), orientation: .vertical, segmentCount: 26)
        panel.addSubview(meterL); panel.addSubview(meterR)
        caption("L   R (live)", x: 40, y: 742, w: 70, in: panel)
        meterH = LevelMeter(frame: Rect(150, 556, 220, 14), orientation: .horizontal, segmentCount: 30)
        panel.addSubview(meterH)
        caption("Horizontal (live, peak hold)", x: 150, y: 578, w: 220, align: .leading, in: panel)

        section("LEDS", x: 150, y: 620, in: panel)
        let ledSpecs: [(Color, Bool)] = [(Theme.ledRed, false), (Theme.ledRed, true), (Theme.ledGreen, false), (Theme.ledGreen, true),
                                          (Theme.ledAmber, true), (Theme.accentA, true)]
        for (i, s) in ledSpecs.enumerated() {
            panel.addSubview(LED(frame: Rect(152 + Double(i) * 32, 646, 14, 14), color: s.0, isOn: s.1))
        }
        panel.addSubview(LED(frame: Rect(152, 678, 28, 5), color: Theme.ledGreen, isOn: true, shape: .bar))
        panel.addSubview(LED(frame: Rect(190, 678, 28, 5), color: Theme.ledGreen, isOn: false, shape: .bar))
        caption("Light stays inside the LED", x: 150, y: 696, w: 230, align: .leading, in: panel)

        // --- Right column: flat controls ---
        let rx = 716.0
        section("BUTTONS", x: rx, y: 44, in: panel)
        let b1 = Button("SYNC", frame: Rect(rx, 68, 96, 34)); let b2 = Button("Load", frame: Rect(rx + 108, 68, 96, 34), accent: true)
        let b3 = Button("Disabled", frame: Rect(rx + 216, 68, 96, 34)); b3.isEnabled = false
        b2.onTap = { [weak self] in self?.statusLabel.text = "Load tapped" }
        [b1, b2, b3].forEach { panel.addSubview($0) }

        section("TOGGLES AND SEGMENTS", x: rx, y: 126, in: panel)
        panel.addSubview(Toggle(frame: Rect(rx, 150, 44, 24), isOn: false))
        panel.addSubview(Toggle(frame: Rect(rx + 60, 150, 44, 24), isOn: true))
        panel.addSubview(Label("Off / On", frame: Rect(rx + 116, 152, 80, 20), style: Theme.text(12.5), color: Theme.textSecondary))
        let seg = Segmented(frame: Rect(rx, 190, 330, 32), items: ["Deck A", "Both", "Deck B"], selectedIndex: 1)
        panel.addSubview(seg)

        section("TEXT FIELDS (native EDIT)", x: rx, y: 244, in: panel)
        let tf1 = TextField(frame: Rect(rx, 268, 330, 34), placeholder: "Search the crate", text: "Deep house 124")
        let tf2 = TextField(frame: Rect(rx, 312, 330, 34), placeholder: "Search the crate")
        tf1.onCommit = { [weak self] t in self?.statusLabel.text = "Committed: \(t)" }
        panel.addSubview(tf1); panel.addSubview(tf2)
        searchField = tf2

        section("LIST (100,000 ROWS, VIRTUALISED)", x: rx, y: 368, in: panel)
        let list = ScrollList(frame: Rect(rx, 392, 330, 300), rowCount: 100_000, rowHeight: 30)
        list.selectedIndex = 3
        list.drawRow = { c, i, r, selected, _ in
            c.text("Track \(i + 1)", in: Rect(r.x + 12, r.y, r.width - 90, r.height), style: Theme.text(13, weight: selected ? 650 : 400),
                   color: selected ? Theme.text : Theme.textSecondary)
            c.text("\(120 + i % 40).0", in: Rect(r.maxX - 70, r.y, 52, r.height), style: Theme.text(12, align: .trailing), color: Theme.textDim)
        }
        panel.addSubview(list)
        statusLabel = Label("Ready", frame: Rect(rx, 704, 330, 20), style: Theme.text(12.5), color: Theme.textSecondary)
        panel.addSubview(statusLabel)

        w.onFrame = { [weak self] dt in self?.tick(dt) }
        w.continuousFrames = animated
    }

    func setClock(_ t: Double) {
        clock = t
        channelFader.value = 0.5 + 0.45 * sin(t * 1.3)
        crossFader.value = 0.5 + 0.5 * sin(t * 0.7)
    }

    func tick(_ dt: Double) {
        guard animated else { return }
        setClock(clock + dt)
        let t = clock
        let l = clamp(0.55 + 0.35 * sin(t * 2.3) + 0.12 * sin(t * 9.1), 0, 1)
        let r = clamp(0.5 + 0.38 * sin(t * 1.9 + 1) + 0.12 * sin(t * 8.3), 0, 1)
        meterL.setLevel(l, dt: dt)
        meterR.setLevel(r, dt: dt)
        meterH.setLevel(clamp(0.5 + 0.45 * sin(t * 3.1), 0, 1), dt: dt)
    }

    func run(seconds: Double?) {
        window.show()
        if let seconds {
            var started = false
            var startWall = 0.0, startCPU = 0.0
            window.onFrame = { [weak self] dt in
                guard let self else { return }
                if !started {
                    started = true
                    startWall = Date().timeIntervalSinceReferenceDate
                    startCPU = lw_cpu()
                    self.window.resetStats()
                }
                self.tick(dt)
                if Date().timeIntervalSinceReferenceDate - startWall >= seconds {
                    let wall = Date().timeIntervalSinceReferenceDate - startWall
                    let cpu = lw_cpu() - startCPU
                    let s = self.window.stats
                    print(String(format: "gallery: %.1fs, %d frames, %.1f fps (avg interval %.2f ms)", wall, s.frames, s.framesPerSecond, s.averageIntervalMilliseconds))
                    print(String(format: "gallery: avg CPU frame time %.3f ms (max %.3f ms), process CPU %.1f%% of one core, device: %@",
                                 s.averageDrawMilliseconds, s.maxDrawSeconds * 1000, cpu / wall * 100, self.app.graphics.isWARP ? "WARP" : "hardware"))
                    self.app.quit()
                }
            }
        }
        app.run()
    }
}

func lw_cpu() -> Double { LyraWinUI.processCPUSeconds() }

func argValue(_ name: String) -> String? {
    let args = Array(CommandLine.arguments.dropFirst())
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    return args[i + 1]
}

let gallery = Gallery()
if let path = argValue("--screenshot") {
    gallery.animated = false
    gallery.build()
    gallery.setClock(1.1)
    gallery.meterL.setLevel(0.72, dt: 0.016); gallery.meterR.setLevel(0.55, dt: 0.016); gallery.meterH.setLevel(0.8, dt: 0.016)
    gallery.window.show()
    for _ in 0..<5 { gallery.app.pump(timeoutMilliseconds: 20) }
    gallery.window.renderFrame()
    if let bmp = gallery.window.renderToBitmap(), bmp.savePNG(path) { print("screenshot written to \(path)") } else { print("screenshot failed"); exit(2) }
    exit(0)
} else if let path = argValue("--capture") {
    gallery.animated = false
    gallery.build()
    gallery.setClock(1.1)
    gallery.window.show()
    for _ in 0..<15 { gallery.app.pump(timeoutMilliseconds: 20) }
    let o = gallery.searchField.convertToWindow(Point(40, 16))
    gallery.window.postClick(at: o)
    for _ in 0..<10 { gallery.app.pump(timeoutMilliseconds: 20) }
    gallery.searchField.text = "native EDIT over DirectComposition"
    for _ in 0..<15 { gallery.app.pump(timeoutMilliseconds: 20) }
    print(gallery.window.captureScreenPNG(path) ? "capture written to \(path)" : "capture failed")
    exit(0)
} else {
    gallery.build()
    let secs = argValue("--seconds").flatMap(Double.init)
    gallery.run(seconds: secs)
}
