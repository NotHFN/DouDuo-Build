import SwiftUI
import UIKit

// MARK: - UIKit 手势宿主：Pan 起手定方向（短视频横向导航/影库横向快进，竖向漏给 ScrollView）+ 单击/双击/长按
// 纯 SwiftUI 的 .gesture/.simultaneousGesture 会吞掉整段手势序列导致竖滑分页失效；
// 下沉 UIKit 用一个 UIPanGestureRecognizer，在 shouldBegin 里按起手速度方向仲裁：
//   · 横向主导 → 本次手势归导航或 seek（由调用方选择）
//   · 纵向主导 → return false，手势漏给外层 ScrollView 分页切视频
// 起手那一帧定轴，整段锁死，中途不改（=你说的"一发力就定方向"）。
struct PlayerGestureView: UIViewRepresentable {
    var onSingleTap: () -> Void
    var onDoubleTap: (CGFloat, CGFloat) -> Void          // (触点x, 宽度)
    var onLongPress: (Bool) -> Void                       // pressing
    /// 小红书同款：长按 2 倍速后手指下滑一段 → 锁定 2 倍速（松手也不恢复）
    var onLongPressLock: () -> Void = {}
    /// 长按后手指上滑一段 → 取消锁定、恢复 1 倍
    var onLongPressUnlock: () -> Void = {}
    var onContextMenu: (() -> Void)? = nil
    var onSeekBegan: () -> Void
    var onSeekChanged: (CGFloat, CGFloat) -> Void         // (横向位移, 宽度)
    var onSeekEnded: () -> Void
    var onEdgeChanged: ((CGFloat) -> Void)? = nil        // 左缘右滑过程中：位移跟手
    var onEdgeEnded: ((CGFloat, CGFloat, CGFloat) -> Void)? = nil  // 松手：(位移, 横向速度, 屏宽)
    /// 竖向优先（抖音短视频：上下滑切视频是主操作，只有明显横向才接管导航）；影库保持横向偏置
    var verticalFirst = false
    /// When provided, a horizontal gesture navigates once on release and never seeks.
    var onHorizontalSwipe: ((Bool) -> Void)? = nil // true = left
    /// 经典频道跟手。有它时横滑按位移上报，不再在松手时发一次性的 onHorizontalSwipe。
    var onHorizontalDrag: ((CGFloat, CGFloat) -> Void)? = nil
    /// 松手：(位移, 预测落点, 宽度, 是否取消)
    var onHorizontalDragEnd: ((CGFloat, CGFloat, CGFloat, Bool) -> Void)? = nil
    /// 仅在最右侧边缘窄带（非按钮区、未放大时）左滑触发，保留中间区域单指左右滑快进；
    /// 当 `fullScreenSwipeLeftOpensAuthor` 为 true 时，画面主体任意位置左滑均可触发（快进交由底部进度条）。
    var onRightEdgeSwipeLeft: (() -> Void)? = nil
    var fullScreenSwipeLeftOpensAuthor: Bool = false

    /// 当前画面已处于放大状态时跳过 18pt 捏合闸门，允许双指直接平稳平移
    var isZoomed: Bool = false
    /// 捏合 / 双指平移真正生效时回调：(两指中心, 视图尺寸)
    var onPinchBegan: (CGPoint, CGSize) -> Void = { _, _ in }
    /// (相对生效时刻的缩放比, 两指中心, 视图尺寸)
    var onPinchChanged: (CGFloat, CGPoint, CGSize) -> Void = { _, _, _ in }
    /// 正常松手：参数是识别器的最终 scale，不读可能还没刷新的 SwiftUI state。
    var onPinchEnded: (CGFloat) -> Void = { _ in }
    /// 取消或失败只收回本次临时缩放，不改铺满偏好。
    var onPinchCancelled: () -> Void = {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UIView {
        let v = UIView()
        v.backgroundColor = .clear
        v.accessibilityIdentifier = "douyin.video.gestures"
        v.isUserInteractionEnabled = true
        let c = context.coordinator
        c.view = v

        // 自定义 175ms 短双击窗口，替代 UIKit 默认 ~350ms 的 single.require(toFail: double)，
        // 单击暂停/续播响应提速近一倍，同时保留双击点赞与连击红心无误停。
        let single = UITapGestureRecognizer(target: c, action: #selector(Coordinator.handleSingle(_:)))
        single.numberOfTapsRequired = 1
        single.cancelsTouchesInView = false
        single.delegate = c

        let long = UILongPressGestureRecognizer(target: c, action: #selector(Coordinator.handleLong(_:)))
        long.minimumPressDuration = DYBoostTiming.holdSeconds
        // Before recognition this is a stationary press. A drag must fail it,
        // even if the finger stops moving and stays down on the next video.
        long.allowableMovement = 12
        long.delegate = c
        c.long = long

        let pan = UIPanGestureRecognizer(target: c, action: #selector(Coordinator.handlePan(_:)))
        pan.delegate = c
        pan.maximumNumberOfTouches = 1
        c.pan = pan

        // 屏幕左缘右滑退出（系统级边缘手势，只在最左 ~20pt 触发，不抢中间区域）
        let edge = UIScreenEdgePanGestureRecognizer(target: c, action: #selector(Coordinator.handleEdge(_:)))
        edge.edges = .left
        edge.delegate = c
        c.edge = edge
        pan.require(toFail: edge)

        let pinch = UIPinchGestureRecognizer(target: c, action: #selector(Coordinator.handlePinch(_:)))
        pinch.delegate = c
        c.pinch = pinch
        v.addGestureRecognizer(pinch)
        v.addGestureRecognizer(single)
        v.addGestureRecognizer(long)
        v.addGestureRecognizer(pan)
        v.addGestureRecognizer(edge)
        return v
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.parent = self   // 刷新闭包，回调读到最新 @State
    }

    static func dismantleUIView(_ uiView: UIView, coordinator: Coordinator) {
        coordinator.cancelPendingTap()
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: PlayerGestureView
        weak var view: UIView?
        weak var pan: UIPanGestureRecognizer?
        weak var edge: UIScreenEdgePanGestureRecognizer?
        weak var long: UILongPressGestureRecognizer?
        weak var pinch: UIPinchGestureRecognizer?
        private var pressStartY: CGFloat = 0
        private var pressLocked = false
        private var pressOpensMenu = false
        private var lastLongEnd = Date.distantPast
        private var longActive = false
        private var panRightEdge = false
        private let lightHaptic = UIImpactFeedbackGenerator(style: .light)
        private var pendingSingleTap: Task<Void, Never>?
        private var lastTapTime: CFTimeInterval = 0
        private var lastTapPoint: CGPoint = .zero
        private var inDoubleTapBurst = false
        private weak var frozenScroll: UIScrollView?
        /// 捏合画面跟手的闸门：两指先得「真在捏」（间距变化够大、整体没怎么平移）才缩放画面。
        /// 双指上下左右滑时两指间距也会抖一点，不设闸画面会跟着缩一下再弹回（闪一下）。
        private var pinchStart: CGPoint = .zero
        private var pinchStartScale: CGFloat = 1
        private var pinchLive = false
        private var pinchSwipeLike = false
        init(_ p: PlayerGestureView) { parent = p }

        func cancelPendingTap() {
            pendingSingleTap?.cancel()
            pendingSingleTap = nil
        }

        @objc func handleSingle(_ g: UITapGestureRecognizer) {
            // UIKit may deliver a tap right as a recognized hold ends (< 0.12s);
            // keep a short 0.22s guard so an intentional tap-to-pause after 2× boost works immediately.
            if longActive || Date().timeIntervalSince(lastLongEnd) < 0.22 { return }
            guard let v = view else { return }
            let now = CACurrentMediaTime()
            let pt = g.location(in: v)
            let dt = now - lastTapTime
            let dist = hypot(pt.x - lastTapPoint.x, pt.y - lastTapPoint.y)

            let doubleWindow: CFTimeInterval = inDoubleTapBurst ? 0.26 : 0.185
            let maxDistance: CGFloat = inDoubleTapBurst ? 64 : 56
            if lastTapTime > 0, dt <= doubleWindow, dist <= maxDistance {
                cancelPendingTap()
                lastTapTime = now
                lastTapPoint = pt
                inDoubleTapBurst = true
                parent.onDoubleTap(pt.x, v.bounds.width)
                return
            }

            inDoubleTapBurst = false
            lastTapTime = now
            lastTapPoint = pt
            cancelPendingTap()
            pendingSingleTap = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .milliseconds(175)) } catch { return }
                guard let self, !Task.isCancelled else { return }
                self.pendingSingleTap = nil
                self.parent.onSingleTap()
            }
        }

        @objc func handleLong(_ g: UILongPressGestureRecognizer) {
            switch g.state {
            case .began:
                cancelPendingTap()
                // Only a recognized hold may turn into the lock/unlock drag.
                longActive = true
                g.allowableMovement = .greatestFiniteMagnitude
                pressStartY = g.location(in: view).y; pressLocked = false
                // 长按期间下滑不能触发外层切视频：先把外层 ScrollView 的滑动关掉，松手再恢复
                var p = view?.superview
                while let x = p, !(x is UIScrollView) { p = x.superview }
                if let sv = p as? UIScrollView { sv.panGestureRecognizer.isEnabled = false; frozenScroll = sv }
                // The system status column is part of the screen. Its width must
                // not shift the 30% / 70% boundaries of the video gestures.
                let coordinateView: UIView? = view?.window ?? view
                let fraction = g.location(in: coordinateView).x / max(coordinateView?.bounds.width ?? 1, 1)
                pressOpensMenu = parent.onContextMenu != nil && (0.3...0.7).contains(fraction)
                if pressOpensMenu {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    parent.onContextMenu?()
                } else {
                    #if DEBUG
                    DYGestureDiagnostics.shared.boostStarts += 1
                    #endif
                    parent.onLongPress(true)
                }
            case .changed:
                guard !pressOpensMenu else { return }
                let dy = g.location(in: view).y - pressStartY
                if !pressLocked, abs(dy) > 50 {
                    pressLocked = true
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    if dy > 0 { parent.onLongPressLock() } else { parent.onLongPressUnlock() }
                }
            case .ended, .cancelled, .failed:
                g.allowableMovement = 12
                frozenScroll?.panGestureRecognizer.isEnabled = true; frozenScroll = nil
                pressLocked = false
                if longActive { lastLongEnd = Date() }
                longActive = false
                if !pressOpensMenu { parent.onLongPress(false) }
                pressOpensMenu = false
            default: break
            }
        }

        @objc func handlePinch(_ gesture: UIPinchGestureRecognizer) {
            switch gesture.state {
            case .began:
                cancelPendingTap()
                // A second finger cancels any single-finger boost/navigation.
                long?.isEnabled = false
                pan?.isEnabled = false
                panRightEdge = false
                var ancestor = view?.superview
                while let current = ancestor, !(current is UIScrollView) { ancestor = current.superview }
                if let scroll = ancestor as? UIScrollView {
                    scroll.panGestureRecognizer.isEnabled = false
                    frozenScroll = scroll
                }
                let c = gesture.location(in: view)
                pinchStart = c
                pinchStartScale = 1
                pinchLive = false; pinchSwipeLike = false
                if parent.isZoomed, gesture.numberOfTouches >= 2, let v = view {
                    pinchLive = true
                    pinchStartScale = max(gesture.scale, 0.01)
                    parent.onPinchBegan(c, v.bounds.size)
                }
            case .changed:
                guard !pinchSwipeLike, let v = view else { return }
                // 松手瞬间只剩一根手指时 location 会跳变，忽略该帧避免画面瞬移
                guard gesture.numberOfTouches >= 2 else { return }
                let c = gesture.location(in: v)
                if !pinchLive {
                    if !parent.isZoomed {
                        let moved = hypot(c.x - pinchStart.x, c.y - pinchStart.y)
                        let squeeze = abs(gesture.scale - 1)
                        // 整体平移比间距变化明显 → 是双指滑，不是捏合：这次手势画面一直不动
                        if moved >= 18, squeeze < 0.12 { pinchSwipeLike = true; return }
                        guard squeeze >= 0.06 else { return }
                    }
                    pinchLive = true
                    pinchStart = c
                    pinchStartScale = max(gesture.scale, 0.01)
                    parent.onPinchBegan(c, v.bounds.size)
                }
                parent.onPinchChanged(gesture.scale / max(pinchStartScale, 0.01), c, v.bounds.size)
            case .ended:
                let wasLive = pinchLive
                pinchLive = false; pinchSwipeLike = false
                if wasLive { parent.onPinchEnded(gesture.scale) }
                restoreAfterPinch()
            case .cancelled, .failed:
                let wasLive = pinchLive
                pinchLive = false; pinchSwipeLike = false
                if wasLive { parent.onPinchCancelled() }
                restoreAfterPinch()
            default: break
            }
        }

        private func restoreAfterPinch() {
            long?.isEnabled = true
            pan?.isEnabled = true
            frozenScroll?.panGestureRecognizer.isEnabled = true
            frozenScroll = nil
        }

        @objc func handleEdge(_ g: UIScreenEdgePanGestureRecognizer) {
            guard let v = view else { return }
            let dx = g.translation(in: v).x
            switch g.state {
            case .began:
                cancelPendingTap()
                parent.onEdgeChanged?(0)
            case .changed:
                parent.onEdgeChanged?(max(0, dx))      // 跟手位移上报给容器，画面 1:1 右移
            case .ended, .cancelled, .failed:
                parent.onEdgeEnded?(max(0, dx), g.velocity(in: v).x, v.bounds.width)
            default: break
            }
        }

        @objc func handlePan(_ g: UIPanGestureRecognizer) {
            guard let v = view else { return }
            if g.state == .began { cancelPendingTap() }
            if parent.onHorizontalDrag != nil || parent.onHorizontalDragEnd != nil {
                let dx = g.translation(in: v).x
                let width = max(v.bounds.width, 1)
                switch g.state {
                case .began, .changed:
                    parent.onHorizontalDrag?(dx, width)
                case .ended:
                    let predicted = dx + g.velocity(in: v).x * 0.2
                    parent.onHorizontalDragEnd?(dx, predicted, width, false)
                case .cancelled, .failed:
                    parent.onHorizontalDragEnd?(0, 0, width, true)
                default: break
                }
                return
            }
            if let navigate = parent.onHorizontalSwipe {
                guard g.state == .ended else { return }
                let dx = g.translation(in: v).x
                let velocity = g.velocity(in: v).x
                // 距离门槛按屏宽 12%，但最多 56pt（≈ 合屏外屏的 12%）：展开内屏宽一倍，手指不该多滑一倍
                guard abs(dx) >= min(max(40, v.bounds.width * 0.12), 56)
                    || (abs(dx) > 20 && abs(velocity) > 650) else { return }
                navigate(dx < 0)
                return
            }
            if g.state == .began {
                // 用落指初始 X（扣除进入 .began 前的位移），快速左甩也不会错失右缘判定
                let startX = g.location(in: v).x - g.translation(in: v).x
                let edgeHit = startX >= v.bounds.width - DYEdgeBackStrip.stripWidth
                panRightEdge = parent.onRightEdgeSwipeLeft != nil
                    && !parent.isZoomed
                    && (parent.fullScreenSwipeLeftOpensAuthor || edgeHit)
                if panRightEdge { lightHaptic.prepare() }
            }
            if panRightEdge {
                if g.state == .ended {
                    let t = g.translation(in: v)
                    let vel = g.velocity(in: v)
                    let predicted = CGSize(width: t.x + vel.x * 0.2, height: t.y + vel.y * 0.2)
                    let triggered: Bool
                    if parent.fullScreenSwipeLeftOpensAuthor {
                        let horizontal = abs(t.x) > abs(t.y) * 1.2
                        triggered = horizontal && (t.x < -60 || (t.x < -20 && predicted.width < -130))
                    } else {
                        triggered = DYEdgeBackStrip.shouldGoBack(translation: CGSize(width: -t.x, height: t.y),
                                                                 predicted: CGSize(width: -predicted.width, height: predicted.height))
                    }
                    if triggered {
                        lightHaptic.impactOccurred()
                        parent.onRightEdgeSwipeLeft?()
                    }
                }
                if g.state == .ended || g.state == .cancelled || g.state == .failed { panRightEdge = false }
                return
            }
            switch g.state {
            case .began: parent.onSeekBegan()
            case .changed: parent.onSeekChanged(g.translation(in: v).x, v.bounds.width)
            case .ended, .cancelled, .failed: parent.onSeekEnded()
            default: break
            }
        }

        // 方向仲裁：Pan 起手定轴。横向偏置——除非竖向明显主导才让给 ScrollView 切视频，
        // 否则都判为快进，避免快进时带点下滑分量被误识别成切视频。

        func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            if g is UIPinchGestureRecognizer { return true }
            if let pinch, pinch.state == .began || pinch.state == .changed { return false }
            if g === long {
                if let pan, pan.state == .began || pan.state == .changed { return false }
                var ancestor = view?.superview
                while let current = ancestor {
                    if let scroll = current as? UIScrollView,
                       scroll.isDragging || scroll.panGestureRecognizer.state == .began || scroll.panGestureRecognizer.state == .changed {
                        return false
                    }
                    ancestor = current.superview
                }
            }
            if g is UIScreenEdgePanGestureRecognizer {
                return (parent.onEdgeChanged != nil || parent.onEdgeEnded != nil)
                    && parent.onHorizontalSwipe == nil && parent.onHorizontalDrag == nil
            }
            guard let pg = g as? UIPanGestureRecognizer, let v = view else { return true }
            // 长按（2 倍速）期间不触发快进
            if let l = long, l.state == .began || l.state == .changed { return false }
            let vel = pg.velocity(in: v)
            // 底部 ~64pt 留给底部进度条手势，避免与全屏横滑重复触发
            let start = pg.location(in: v)
            if start.y > v.bounds.height - 64 { return false }
            // 起手那一帧速度可能是 0（0 >= 0 会被误判成快进，竖滑切不了视频）→ 退回用位移判方向；都为 0 让给分页
            var d = vel
            if abs(d.x) < 1, abs(d.y) < 1 { d = pg.translation(in: v) }
            if abs(d.x) < 0.5, abs(d.y) < 0.5 { return false }
            if parent.verticalFirst {
                // 横向要比竖向大 20% 才接管，其余一律交给分页切视频
                return abs(d.x) > abs(d.y) * 1.2
            }
            // 竖向速度要比横向大 50% 以上才算"切视频"，否则一律快进（横向偏置，抗误判）
            return abs(d.x) * 1.5 >= abs(d.y)
        }

        // 手势互斥：Pan 已激活（横向快进）→ 独占，不允许 ScrollView 同时响应
        // Pan 被拒绝（竖向）→ 返回 true 让 ScrollView 接管分页
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            if g is UIPinchGestureRecognizer || other is UIPinchGestureRecognizer { return false }
            if let pg = pan, pg.state == .began || pg.state == .changed {
                return false   // 横向导航/拖进度，独占
            }
            return true        // Pan 还没开始或已结束，让 ScrollView 自由分页
        }
    }
}

#if DEBUG
/// UI regression evidence for a hold that might start and end within one drag.
/// Excluded from the installable Release app.
@Observable final class DYGestureDiagnostics {
    static let shared = DYGestureDiagnostics()
    var boostStarts = 0
}
#endif
