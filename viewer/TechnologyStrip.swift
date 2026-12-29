import AppKit
import SwiftUI

// One layer tree per strip. Visibility changes stop Core Animation even when
// SwiftUI has suspended updates to a covered or minimized window.
@MainActor
class PanelSurface: NSView {
    var allowMotion = false { didSet { if allowMotion != oldValue { refreshMotion() } } }
    private(set) var movingAllowed = false
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default
        for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification,
                     NSWindow.didDeminiaturizeNotification] {
            center.removeObserver(self, name: name, object: nil)
            if let window {
                center.addObserver(self, selector: #selector(visibilityChanged(_:)), name: name, object: window)
            }
        }
        refreshMotion()
    }
    override func viewDidHide() { super.viewDidHide(); refreshMotion() }
    override func viewDidUnhide() { super.viewDidUnhide(); refreshMotion() }
    @objc private func visibilityChanged(_ note: Notification) { refreshMotion() }
    private func refreshMotion() {
        updateMotion(windowVisible: !isHiddenOrHasHiddenAncestor && window?.isVisible == true &&
                     window?.isMiniaturized == false && window?.occlusionState.contains(.visible) == true)
    }
    final func updateMotion(windowVisible: Bool) {
        let visible = allowMotion && windowVisible
        guard visible != movingAllowed else { return }
        movingAllowed = visible
        motionChanged()
    }
    func motionChanged() {}
    func withoutActions(_ body: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        body()
        CATransaction.commit()
    }
}

enum TechnologyPhase: Equatable {
    case rendering, writing, finished, quiet

    init(stage: String, connected: Bool, confirmed: Bool) {
        if stage == "done", confirmed { self = .finished; return }
        guard connected else { self = .quiet; return }
        switch stage {
        case "warmup", "gap", "rendering": self = .rendering
        case "finishing", "publishing": self = .writing
        default: self = .quiet
        }
    }
}

// The first observation may be a resumed batch. Only a subsequent increase
// within that batch is a new step, regardless of status polling frequency.
struct BatchFlash: NSViewRepresentable {
    let session: UUID
    let batch: String
    let completed: Int
    let active: Bool
    let animated: Bool
    final class Light: PanelSurface {
        private var session: UUID?
        private var batch = ""
        private var high = 0
        private let highlight = CALayer()
        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            highlight.backgroundColor = NSColor(srgbRed:0.38,green:0.85,blue:0.65,alpha:1).cgColor
            highlight.opacity = 0
            highlight.cornerRadius = 4
            layer?.addSublayer(highlight)
        }
        required init?(coder: NSCoder) { nil }
        override func layout() {
            super.layout()
            withoutActions { highlight.frame = bounds }
        }
        override func motionChanged() { highlight.removeAllAnimations() }
        func update(_ next: BatchFlash) {
            let same = batch == next.batch && session == next.session
            let mayFlash = movingAllowed && same && next.active && !next.batch.isEmpty
            let advanced = next.completed > high
            high = same ? max(high,next.completed) : next.completed
            session = next.session
            batch = next.batch
            guard mayFlash else { highlight.removeAllAnimations(); return }
            guard advanced else { return }
            let flash = CAKeyframeAnimation(keyPath: "opacity")
            flash.values = [0,0.32,0]
            flash.duration = 0.38
            highlight.add(flash,forKey:"step")
        }
    }
    func makeNSView(context:Context) -> Light { Light(frame:.zero) }
    func updateNSView(_ view:Light,context:Context) {
        view.allowMotion = animated
        view.update(self)
    }
    static func dismantleNSView(_ view: Light, coordinator: ()) { view.allowMotion = false }
}

struct TechnologyStrip: NSViewRepresentable {
    let job: String
    let names: [String]
    let phase: TechnologyPhase
    let animated: Bool

    func makeNSView(context: Context) -> TechnologyLine { TechnologyLine(frame: .zero) }
    func updateNSView(_ view: TechnologyLine, context: Context) {
        view.allowMotion = animated
        view.display(job: job, names: names, phase: phase)
    }
    static func dismantleNSView(_ view: TechnologyLine, coordinator: ()) { view.allowMotion = false }
}

@MainActor
final class TechnologyLine: PanelSurface {
    private static let font = NSFont.systemFont(ofSize: 11, weight: .medium)
    private var job = ""
    private var names = [String]()
    private var ordered = [String]()
    private var phase: TechnologyPhase = .quiet
    private var labels = [String: Mark]()
    private var extra: Mark?
    private var arrivals = Set<String>()
    private var seen = Set<String>()
    private var lastSize = CGSize.zero
    private var lastScale: CGFloat = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
    }
    required init?(coder: NSCoder) { nil }
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsLayout = true
    }

    func display(job: String, names: [String], phase: TechnologyPhase) {
        let restart = job != self.job
        let changed = restart || self.names != names
        guard changed || self.phase != phase else { return }
        let oldPhase = self.phase
        self.phase = phase
        self.job = job
        if restart { seen.removeAll(keepingCapacity: true); arrivals.removeAll(keepingCapacity: true) }
        if changed {
            self.names = names
            // Reserve the leading positions for reported native passes. Hidden
            // entries remain available in the tooltip and through VoiceOver.
            var unique = Set<String>()
            let list = names.filter { !$0.isEmpty && unique.insert($0).inserted }
            ordered = ["Metal","RealityKit"].filter { unique.contains($0) }
                + list.filter { $0 != "Metal" && $0 != "RealityKit" }
            if phase == .rendering && movingAllowed {
                arrivals.formUnion(unique.subtracting(seen))
            }
            seen.formUnion(unique)
            let full = ordered.map { name -> String in
                let title = TechnologyStyle(name).title
                return name == title ? title : title + " (" + name + ")"
            }.joined(separator: "\n")
            toolTip = full.isEmpty ? nil : "Reported for this render\n" + full
            setAccessibilityLabel(full.isEmpty ? "" : "Reported for this render: " + full)
            if restart {
                labels.values.forEach { $0.group.removeFromSuperlayer() }
                labels.removeAll(keepingCapacity: true)
            }
            lastSize = .zero
            needsLayout = true
        }
        if phase != .rendering { arrivals.removeAll(keepingCapacity: true) }
        if oldPhase != phase && !restart {
            withoutActions {
                for mark in labels.values {
                    mark.apply(phase, motion: movingAllowed, transition: oldPhase == .rendering || oldPhase == .writing)
                }
            }
        }
    }

    override func motionChanged() {
        arrivals.removeAll(keepingCapacity: true)
        withoutActions {
            for mark in labels.values { mark.apply(phase, motion: movingAllowed, transition: false) }
        }
    }

    override func layout() {
        super.layout()
        let scale = window?.backingScaleFactor ?? 2
        guard lastSize != bounds.size || lastScale != scale else { return }
        lastSize = bounds.size
        lastScale = scale
        let gap: CGFloat = 9
        var x: CGFloat = 0
        var kept = Set<String>()
        withoutActions {
            extra?.group.removeFromSuperlayer()
            extra = nil
            for (index, name) in ordered.enumerated() {
                let style = TechnologyStyle(name)
                let width = Mark.width(style.title) + 12
                let remaining = ordered.count - index - 1
                let tail = remaining > 0 ? gap + Mark.width("+\(remaining)") : 0
                if x + width + tail > bounds.width {
                    let title = "+\(remaining + 1)"
                    let w = Mark.width(title)
                    if x + w <= bounds.width {
                        let count = Mark(title, color: .lightGray, width: w, symbol: false)
                        layer?.addSublayer(count.group)
                        count.place(x, height: bounds.height, scale: scale)
                        extra = count
                    }
                    break
                }
                kept.insert(name)
                let mark: Mark
                if let existing = labels[name] {
                    mark = existing
                } else {
                    mark = Mark(style.title, color: style.color, width: width, symbol: true)
                    labels[name] = mark
                    layer?.addSublayer(mark.group)
                    mark.apply(phase, motion: movingAllowed, transition: false)
                }
                mark.place(x, height: bounds.height, scale: scale)
                if arrivals.contains(name), movingAllowed, phase == .rendering { mark.arrive() }
                x += width + gap
            }
            for key in labels.keys.filter({ !kept.contains($0) }) {
                labels.removeValue(forKey: key)?.group.removeFromSuperlayer()
            }
            arrivals.removeAll(keepingCapacity: true)
        }
    }

    @MainActor
    private final class Mark {
        let group = CALayer()
        let symbol = CAShapeLayer()
        let text = CATextLayer()
        private let color: NSColor
        private var sheen: CATextLayer?

        static func width(_ title: String) -> CGFloat {
            ceil((title as NSString).size(withAttributes: [.font: TechnologyLine.font]).width) + 1
        }

        init(_ title: String, color: NSColor, width: CGFloat, symbol hasSymbol: Bool) {
            self.color = color
            group.bounds = CGRect(x: 0, y: 0, width: width, height: 14)
            let offset: CGFloat = hasSymbol ? 12 : 0
            text.frame = CGRect(x: offset, y: 0, width: width - offset, height: 14)
            text.font = TechnologyLine.font
            text.fontSize = TechnologyLine.font.pointSize
            text.string = title
            text.foregroundColor = color.cgColor
            group.addSublayer(text)
            if hasSymbol {
                symbol.frame = CGRect(x: 0, y: 2, width: 10, height: 10)
                symbol.lineJoin = .round
                symbol.lineCap = .round
                group.addSublayer(symbol)
            }
        }

        func place(_ x: CGFloat, height: CGFloat, scale: CGFloat) {
            group.frame.origin = CGPoint(x: x, y: floor((height-14)*scale/2)/scale)
            text.contentsScale = scale
            symbol.contentsScale = scale
            sheen?.contentsScale = scale
        }

        func apply(_ phase: TechnologyPhase, motion: Bool, transition: Bool) {
            let oldInk = symbol.fillColor
            group.removeAllAnimations()
            symbol.removeAllAnimations()
            sheen?.removeFromSuperlayer()
            sheen = nil
            let complete = phase == .finished
            let ink = phase == .writing ? NSColor(srgbRed: 1, green: 0.73, blue: 0.38, alpha: 1) : color
            text.opacity = phase == .quiet ? 0.82 : 1
            symbol.fillColor = complete ? nil : ink.cgColor
            symbol.strokeColor = complete ? NSColor(srgbRed: 0.38, green: 0.85, blue: 0.65, alpha: 1).cgColor : nil
            symbol.opacity = phase == .quiet ? 0.48 : 1
            if complete {
                let path = CGMutablePath()
                path.move(to: CGPoint(x:1.4, y:5))
                path.addLine(to: CGPoint(x:4, y:2.4))
                path.addLine(to: CGPoint(x:8.7, y:8))
                symbol.lineWidth = 1.8
                symbol.path = path
                if motion && transition {
                    let draw = CABasicAnimation(keyPath: "strokeEnd")
                    draw.fromValue = 0
                    draw.toValue = 1
                    draw.duration = 0.22
                    symbol.add(draw, forKey: "confirm")
                }
            } else {
                symbol.path = CGPath(ellipseIn: CGRect(x:2,y:2,width:6,height:6), transform:nil)
                guard motion else { return }
                if transition, phase == .writing || phase == .rendering, let oldInk {
                    let tint = CABasicAnimation(keyPath:"fillColor")
                    tint.fromValue = oldInk
                    tint.toValue = ink.cgColor
                    tint.duration = 0.24
                    symbol.add(tint, forKey:"stage")
                }
                if phase == .rendering {
                    let pulse = CABasicAnimation(keyPath:"opacity")
                    pulse.fromValue = 1
                    pulse.toValue = 0.53
                    pulse.autoreverses = true
                    pulse.repeatCount = .infinity
                    pulse.duration = 1.25
                    pulse.timingFunction = CAMediaTimingFunction(name:.easeInEaseOut)
                    symbol.add(pulse, forKey:"breath")
                }
            }
        }

        func arrive() {
            let fade = CABasicAnimation(keyPath:"opacity")
            fade.fromValue = 0.35
            fade.toValue = 1
            fade.duration = 0.24
            group.add(fade, forKey:"appear")
            let spark = CAKeyframeAnimation(keyPath:"transform.scale")
            spark.values = [0.65,1.42,1]
            spark.duration = 0.4
            symbol.add(spark, forKey:"spark")
            // A single narrow highlight passes through the glyphs. At rest
            // the white copy is transparent, with no persistent animation.
            let white = CATextLayer()
            white.frame = text.frame
            white.contentsScale = text.contentsScale
            white.string = text.string
            white.font = text.font
            white.fontSize = text.fontSize
            white.foregroundColor = NSColor.white.cgColor
            let mask = CAGradientLayer()
            mask.startPoint = CGPoint(x:0,y:0.5)
            mask.endPoint = CGPoint(x:1,y:0.5)
            mask.colors = [NSColor.clear.cgColor,NSColor.white.cgColor,NSColor.clear.cgColor]
            mask.frame = CGRect(x:-26,y:0,width:24,height:14)
            white.mask = mask
            white.opacity = 0
            let reveal = CABasicAnimation(keyPath:"opacity")
            reveal.fromValue = 0.9
            reveal.toValue = 0.9
            reveal.duration = 0.58
            white.add(reveal,forKey:"highlight")
            group.addSublayer(white)
            sheen = white
            let slide = CABasicAnimation(keyPath:"position.x")
            slide.fromValue = -13
            slide.toValue = text.bounds.width + 13
            slide.duration = 0.58
            mask.add(slide, forKey:"sweep")
        }
    }
}
