import AppKit
import SwiftUI
import QuartzCore

final class FlowWindow: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    var dismissPanel: (() -> Void)?
    override func cancelOperation(_ sender: Any?) { dismissPanel?() }
    override func performClose(_ sender: Any?) { dismissPanel?() }
}

func placePanel(button:NSRect, screen:NSRect, size:NSSize) -> NSPoint {
    let x = min(max(button.midX-size.width/2,screen.minX+8),screen.maxX-size.width-8)
    let y = min(button.minY,screen.maxY)-6-size.height
    return NSPoint(x:x.rounded(),y:max(screen.minY+4,y.rounded()))
}

// Relative widths measured from the 60 fps recording. Interpolate by time,
// so the same trajectory runs at the refresh rate of the active display.
enum LensMotion: CaseIterable {
    case opening, closing
    private static let expand:[CGFloat] = [
        0.13, 0.18, 0.265, 0.363, 0.465, 0.554, 0.634, 0.702, 0.761,
        0.808, 0.846, 0.877, 0.902, 0.922, 0.938, 0.951, 0.961,
        0.970, 0.976, 0.981, 0.985, 0.989, 0.992, 0.994, 0.996,
        0.9975, 0.9986, 0.9994, 1
    ]
    private static let collapse:[CGFloat] = [
        1, 0.91, 0.805, 0.688, 0.576, 0.478, 0.400, 0.337,
        0.283, 0.237, 0.198, 0.167, 0.146, 0.13
    ]
    static let minimum = expand[0]
    private var widths:[CGFloat] { self == .opening ? Self.expand : Self.collapse }
    var duration:TimeInterval { Double(widths.count-1)/60 }
    func progress(at seconds:TimeInterval) -> CGFloat {
        if seconds <= 0 { return self == .opening ? 0:1 }
        if seconds >= duration { return self == .opening ? 1:0 }
        let a = widths
        let position = seconds*60
        let i = min(a.count-2,Int(position))
        let t = position-Double(i)
        let u = 1-t
        func slope(_ k:Int) -> CGFloat {
            guard k > 0 && k < a.count-1 else { return 0 }
            let l = a[k]-a[k-1], r = a[k+1]-a[k]
            return 2*l*r/(l+r)
        }
        let extent = a[i] + (a[i+1]-a[i])*t*t*(3-2*t)
            + u*t*(u*slope(i)-t*slope(i+1))
        return (extent-Self.minimum)/(1-Self.minimum)
    }
    // When the user changes direction, join the other curve at the same size.
    func time(for phase:CGFloat) -> TimeInterval {
        if phase <= 0 { return self == .opening ? 0:duration }
        if phase >= 1 { return self == .opening ? duration:0 }
        var lo = 0.0, hi = duration
        for _ in 0..<22 {
            let mid = (lo+hi)/2
            if (progress(at:mid) < phase) == (self == .opening) { lo = mid }
            else { hi = mid }
        }
        return (lo+hi)/2
    }
}

// The native backdrop changes size with the opening lens. The hosting view
// always lays out at its final size, even when reversing halfway through.
final class SlideStage: NSView {
    let surface = NSView()
    let content = NSView()
    let host:NSView
    let diffusion = NSVisualEffectView()
    // The tint follows the live glass even before the controls fade in.
    private let shade = NSView()
    private(set) var backdrop:NSView?
    var anchor:CGFloat
    init(frame:NSRect,host:NSView) {
        self.host = host
        anchor = frame.width/2
        super.init(frame:frame)
        wantsLayer = true
        clipsToBounds = true
        surface.wantsLayer = true
        surface.autoresizesSubviews = false
        surface.layer?.cornerCurve = .continuous
        surface.layer?.masksToBounds = true
        addSubview(surface)
        shade.wantsLayer = true
        shade.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.56).cgColor
        surface.addSubview(shade)
        content.frame = bounds
        content.autoresizesSubviews = false
        content.wantsLayer = true
        surface.addSubview(content)
        content.addSubview(host)
        host.autoresizingMask = []
        host.wantsLayer = true
        renewGlass()
        drawPhase(1,scale:2)
    }
    required init?(coder:NSCoder) { fatalError() }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateMaterial()
    }
    private func updateMaterial() {
        let dark = effectiveAppearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua
        shade.isHidden = !dark
        if #available(macOS 26.0, *) {
            diffusion.alphaValue = dark ? 0.64 : 0.61
        } else {
            diffusion.alphaValue = 1
        }
    }
    func renewGlass() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        backdrop?.removeFromSuperview()
        diffusion.removeFromSuperview()
        diffusion.material = .popover
        diffusion.blendingMode = .behindWindow
        diffusion.state = .active
        diffusion.frame = surface.bounds
        surface.addSubview(diffusion,positioned:.below,relativeTo:shade)
        updateMaterial()
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView(frame:surface.bounds)
            glass.style = .clear
            glass.cornerRadius = surface.layer?.cornerRadius ?? 28
            surface.addSubview(glass,positioned:.below,relativeTo:shade)
            backdrop = glass
        } else {
            backdrop = nil
        }
        surface.needsDisplay = true
    }
    func drawPhase(_ phase:CGFloat, scale:CGFloat) {
        func pixel(_ v:CGFloat) -> CGFloat { (v*scale).rounded()/scale }
        let s = LensMotion.minimum + (1-LensMotion.minimum)*phase
        let w = pixel(bounds.width*s), h = pixel(bounds.height*s)
        let x = pixel(min(bounds.width-w,max(0,anchor*(1-s))))
        let radius = 28*s
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        surface.frame = NSRect(x:x,y:bounds.height-h,width:w,height:h)
        surface.layer?.cornerRadius = radius
        diffusion.frame = surface.bounds
        shade.frame = surface.bounds
        backdrop?.frame = surface.bounds
        if #available(macOS 26.0, *) { (backdrop as? NSGlassEffectView)?.cornerRadius = radius }

        // Scale the live contents, without resizing any SwiftUI controls or
        // applying a transform to the native glass and its backdrop sampler.
        if let layer = content.layer {
            let sx = w/bounds.width, sy = h/bounds.height
            var transform = CATransform3DMakeScale(sx,sy,1)
            transform.m41 = (sx-1)*layer.anchorPoint.x*bounds.width
            transform.m42 = (sy-1)*layer.anchorPoint.y*bounds.height
            layer.sublayerTransform = transform
        }
        let remaining = 1-phase
        surface.alphaValue = 1-remaining*remaining
        CATransaction.commit()
    }
}

extension Delegate {
    func makeWindow() {
        let bounds = NSRect(origin:.zero,size:panelSize)
        let panel = FlowWindow(contentRect:bounds,styleMask:[.borderless,.fullSizeContentView],backing:.buffered,defer:false)
        panel.title = "Flow"
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isMovable = false
        panel.level = .floating
        panel.animationBehavior = .none
        panel.collectionBehavior = [.moveToActiveSpace,.fullScreenAuxiliary,.transient,.ignoresCycle]
        let host = NSHostingView(rootView:Panel(model:model))
        host.frame = bounds
        host.sizingOptions = []
        panel.contentView = SlideStage(frame:bounds,host:host)
        panel.contentView?.wantsLayer = true
        panel.dismissPanel = { [weak self] in
            guard let self else { return }
            if self.model.helpService != nil { self.model.helpService = nil }
            else if self.model.chatting { self.model.chatting = false }
            else if self.model.showingShield {
                if self.model.shield.focusedSite != nil { self.model.shield.focusedSite = nil }
                else if self.model.shield.section >= 4 { self.model.shield.leaveDetail() }
                else { self.model.showingShield = false }
            }
            else if self.model.preferences { self.model.preferences = false }
            else { self.hide() }
        }
        window = panel
        panel.center()
        NotificationCenter.default.addObserver(self,selector:#selector(screenChanged),name:NSApplication.didChangeScreenParametersNotification,object:nil)
    }
    func firstShow(attempt:Int = 0) {
        guard lastPress == -Double.infinity, !window.isVisible, !closing else { return }
        if let bar = item?.button?.window, let screen = bar.screen,
           bar.frame.width > 0, screen.frame.intersects(bar.frame), bar.frame.midY > screen.frame.midY {
            show()
        } else if attempt < 25 {
            DispatchQueue.main.asyncAfter(deadline:.now()+0.04) { self.firstShow(attempt:attempt+1) }
        } else { show() }
    }
    @objc func screenChanged() {
        reposition()
        stage.renewGlass()
    }
    @objc func reposition() {
        let bar = item?.button?.window
        guard let screen = bar?.screen ?? NSScreen.main else { return }
        let fallback = NSRect(x:screen.visibleFrame.midX,y:screen.visibleFrame.maxY,width:0,height:0)
        let rect = bar?.frame ?? fallback
        let anchor = rect.midY > screen.frame.midY && screen.frame.intersects(rect) ? rect : fallback
        let origin = placePanel(button:anchor,screen:screen.visibleFrame,size:window.frame.size)
        stage.anchor = min(window.frame.width-20,max(20,anchor.midX-origin.x))
        if window.frame.origin != origin { window.setFrameOrigin(origin) }
    }
    var pointerOnItem:Bool {
        guard let frame = item?.button?.window?.frame else { return false }
        return frame.insetBy(dx:-2,dy:-2).contains(NSEvent.mouseLocation)
    }
    func applicationDidResignActive(_ notification: Notification) {
        guard !preview, wantsPanel, !pointerOnItem else { return }
        let id = motionID
        DispatchQueue.main.asyncAfter(deadline:.now()+0.075) { [weak self] in
            guard let self, self.motionID == id, !NSApp.isActive, !self.pointerOnItem,
                  !self.model.busy, self.model.note == nil else { return }
            self.hide()
        }
    }
    @objc func toggle() {
        lastPress = CACurrentMediaTime()
        wakeWork.cancelPanel()
        if wantsPanel { hide() } else { show() }
    }
    func hide() {
        guard wantsPanel, !closing, window.attachedSheet == nil else { return }
        wantsPanel = false
        closing = true
        item?.button?.highlight(false)
        beginMotion()
    }
    func show() {
        wantsPanel = true
        let wasHidden = !window.isVisible
        let animate = wasHidden || closing
        closing = false
        if model.helpService != nil { model.helpService = nil }
        reposition()
        if wasHidden {
            phase = 0
            stage.drawPhase(0,scale:window.backingScaleFactor)
            window.hasShadow = false
            window.contentView?.layoutSubtreeIfNeeded()
        }
        NSApp.activate(ignoringOtherApps:true)
        window.makeKeyAndOrderFront(nil)
        item?.button?.highlight(true)
        if animate { beginMotion() }
        model.shield.refreshRelay()
        model.refresh()
        for delay in [0.085,0.29,0.52] {
            DispatchQueue.main.asyncAfter(deadline:.now()+delay) { [weak self] in
                guard let self, self.window.isVisible, !self.closing else { return }
                self.reposition()
            }
        }
    }
    var stage: SlideStage { window.contentView as! SlideStage }
    func beginMotion() {
        motionID += 1
        let id = motionID
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              let screen = window.screen ?? NSScreen.main else { finishMotion(); return }
        // Reversal keeps the last displayed phase, even on a double click.
        if frameLink == nil {
            if #available(macOS 14, *) {
                let link = screen.displayLink(target:self,selector:#selector(advance(_:)))
                frameLink = link
                stopLink = { link.invalidate() }
                link.add(to:.main,forMode:.common)
            } else {
                let step = 1.0 / Double(max(60,screen.maximumFramesPerSecond))
                let clock = Timer(timeInterval:step,repeats:true) { [weak self] timer in
                    guard let self, timer === self.frameLink else { return }
                    self.tick(now:CACurrentMediaTime(),first:step)
                }
                frameLink = clock
                stopLink = { clock.invalidate() }
                RunLoop.main.add(clock,forMode:.common)
            }
        }
        motionTime = (closing ? LensMotion.closing : .opening).time(for:phase)
        lastFrame = 0
        window.ignoresMouseEvents = true
        window.hasShadow = false
        DispatchQueue.main.asyncAfter(deadline:.now()+0.62) { [weak self] in
            guard let self, self.motionID == id, self.frameLink != nil else { return }
            self.finishMotion()
        }
    }
    @available(macOS 14, *)
    @objc func advance(_ link:CADisplayLink) {
        guard link === frameLink else { return }
        tick(now:link.targetTimestamp,first:link.targetTimestamp-link.timestamp)
    }
    func tick(now:TimeInterval,first:TimeInterval) {
        let dt = lastFrame == 0 ? first : now-lastFrame
        lastFrame = now
        let delta = min(0.05,max(0,dt))
        motionTime += delta
        phase = (closing ? LensMotion.closing : .opening).progress(at:motionTime)
        stage.drawPhase(phase,scale:window.backingScaleFactor)
        if closing ? phase <= 0 : phase >= 1 { finishMotion() }
    }
    func finishMotion() {
        stopLink?()
        stopLink = nil
        frameLink = nil
        window.ignoresMouseEvents = false
        phase = closing ? 0 : 1
        stage.drawPhase(phase,scale:window.backingScaleFactor)
        if closing {
            window.orderOut(nil)
            closing = false
            model.helpService = nil
        } else {
            window.hasShadow = true
            window.invalidateShadow()
        }
    }
}
