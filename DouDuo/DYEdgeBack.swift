import SwiftUI
import UIKit

/// 设置「左滑进博主主页」：在概念 / 简洁等无底条模式下，启用后底部显示极细进度条负责拖动快进，
/// 画面主体任意位置左滑直接进博主主页；关闭则恢复全屏单指横滑快进 + 仅右缘 32pt 左滑进主页。
enum DYSwipeLeftProfile {
    static let key = "douyin_swipe_left_profile_v1"
    static let defaultOn = true
}

/// 左缘右滑返回上一层：通过 UIKit 手势按起手方向仲裁（仅在最左 stripWidth 内且明显向右横滑时才接管），
/// 竖滑与点击 100% 透传，不再用透明 SwiftUI 挡板吃掉左侧首列作品的滚动与点击。
struct DYEdgeBackStrip: ViewModifier {
    var enabled = true
    let action: () -> Void

    /// 感应带宽度：较系统默认略宽（32pt），单手左缘右滑返回与右缘左滑进主页更易触发。
    static let stripWidth: CGFloat = 32
    /// 松手判定：右滑超过 70pt，或预测落点超过 140pt（快速一甩），且横向明显大于纵向。
    static func shouldGoBack(translation: CGSize, predicted: CGSize) -> Bool {
        let horizontal = abs(translation.width) > abs(translation.height) * 1.2
        return horizontal && (translation.width > 70 || predicted.width > 140)
    }

    func body(content: Content) -> some View {
        content.background(
            DYRightSwipeBackInstaller(enabled: enabled, edgeWidth: Self.stripWidth, onBack: action)
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
        )
    }
}

extension EnvironmentValues {
    /// 播放页右缘左滑是否打开作者主页（从作者主页自身点开的作品列表里关闭，避免无效震动）。
    @Entry var dyRightEdgeOpensAuthor = true
}

extension View {
    /// 左缘右滑返回上一层（`enabled = false` 时不挂感应带，不占左缘）。
    func dyEdgeBack(enabled: Bool = true, _ action: @escaping () -> Void) -> some View {
        modifier(DYEdgeBackStrip(enabled: enabled, action: action))
    }

    /// 整页右滑返回（挂在所属 UIViewController.view 上，不挡竖向滚动与点击；适用于纯竖滚的博主主页）。
    func dyRightSwipeBack(enabled: Bool = true, _ action: @escaping () -> Void) -> some View {
        background(DYRightSwipeBackInstaller(enabled: enabled, onBack: action).frame(width: 0, height: 0).allowsHitTesting(false))
    }

    /// 交互式横向推入/跟手右滑退出全屏覆盖层（仿官方抖音主页转场）：
    /// - 禁用系统 fullScreenCover 竖向弹窗动画，改为从右侧 260ms 平滑推入；
    /// - 整页右滑直接由 UIKit `CGAffineTransform` 驱动 120Hz 1:1 跟手位移（零 SwiftUI 逐帧重建），
    ///   并阻断纵向 ScrollView 并发拉扯；
    /// - 超过阈值或轻甩即按手速顺滑飞出并无动画卸载覆盖层，消除系统转场尾帧吞触摸。
    func dyHorizontalSlideCover<Item: Identifiable, Content: View>(
        item: Binding<Item?>,
        onCoverChange: @escaping (Bool) -> Void = { _ in },
        @ViewBuilder content: @escaping (Item, @escaping () -> Void) -> Content
    ) -> some View {
        modifier(DYHorizontalSlidePresenter(item: item, onCoverChange: onCoverChange, content: content))
    }
}

private struct DYHorizontalSlidePresenter<Item: Identifiable, Panel: View>: ViewModifier {
    @Binding var item: Item?
    let onCoverChange: (Bool) -> Void
    @ViewBuilder var content: (Item, @escaping () -> Void) -> Panel
    @State private var presented: Item?
    @State private var dismissSignal = 0
    @State private var coverActive = false

    private func notifyCover(_ active: Bool) {
        guard coverActive != active else { return }
        coverActive = active
        onCoverChange(active)
    }

    private func setPresented(_ next: Item?, syncBinding: Bool = false) {
        var tx = Transaction()
        tx.disablesAnimations = true
        withTransaction(tx) {
            presented = next
            if syncBinding { item = next }
        }
        notifyCover(next != nil)
    }

    func body(content base: Content) -> some View {
        base
            .onChange(of: item?.id, initial: true) { _, _ in
                if let target = item {
                    if presented?.id != target.id { setPresented(target) }
                } else if presented != nil {
                    dismissSignal += 1
                }
            }
            .background {
                Color.clear
                    .allowsHitTesting(false)
                    .fullScreenCover(item: $presented, onDismiss: {
                        if item != nil { item = nil }
                        notifyCover(false)
                    }) { target in
                        DYHorizontalSlideBridge(dismissSignal: dismissSignal, onFinishedDismiss: {
                            guard presented?.id == target.id else { return }
                            setPresented(nil, syncBinding: true)
                        }) { close in
                            content(target, close)
                        }
                        .id(target.id)
                        .ignoresSafeArea()
                        .presentationBackground(.clear)
                    }
                    .transaction { $0.disablesAnimations = true }
            }
    }
}

private struct DYHorizontalSlideBridge<Panel: View>: UIViewControllerRepresentable {
    let dismissSignal: Int
    let onFinishedDismiss: () -> Void
    let content: (@escaping () -> Void) -> Panel

    final class Coordinator {
        var lastDismissSignal: Int
        init(signal: Int) { lastDismissSignal = signal }
    }

    func makeCoordinator() -> Coordinator { Coordinator(signal: dismissSignal) }

    func makeUIViewController(context: Context) -> DYInteractiveSlideHostController<Panel> {
        context.coordinator.lastDismissSignal = dismissSignal
        return DYInteractiveSlideHostController(onFinishedDismiss: onFinishedDismiss, content: content)
    }

    func updateUIViewController(_ vc: DYInteractiveSlideHostController<Panel>, context: Context) {
        vc.onFinishedDismiss = onFinishedDismiss
        vc.updateRoot(content)
        if context.coordinator.lastDismissSignal != dismissSignal {
            context.coordinator.lastDismissSignal = dismissSignal
            vc.dismissAnimated()
        }
    }
}

private final class DYInteractiveSlideHostController<Panel: View>: UIViewController, UIGestureRecognizerDelegate {
    private static let maxScrimAlpha: CGFloat = 0.28

    var onFinishedDismiss: () -> Void
    private var hosting: UIHostingController<Panel>?
    private let scrimView = UIView()
    private let pageContainer = UIView()
    private let haptic = UIImpactFeedbackGenerator(style: .light)
    private var hasEntered = false
    private var dragging = false
    private var closing = false
    private var finished = false
    private var dragBaseX: CGFloat = 0
    private var lastShadowBounds: CGRect = .zero

    init(onFinishedDismiss: @escaping () -> Void, content: @escaping (@escaping () -> Void) -> Panel) {
        self.onFinishedDismiss = onFinishedDismiss
        super.init(nibName: nil, bundle: nil)
        modalPresentationCapturesStatusBarAppearance = true
        let root = content { [weak self] in self?.dismissAnimated() }
        hosting = UIHostingController(rootView: root)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var childForStatusBarStyle: UIViewController? { hosting }
    override var childForStatusBarHidden: UIViewController? { hosting }

    func updateRoot(_ content: @escaping (@escaping () -> Void) -> Panel) {
        hosting?.rootView = content { [weak self] in self?.dismissAnimated() }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        scrimView.backgroundColor = .black
        scrimView.alpha = 0
        scrimView.isUserInteractionEnabled = false
        scrimView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrimView)

        pageContainer.backgroundColor = UIColor(named: "AppBackground") ?? .systemBackground
        pageContainer.isHidden = true
        pageContainer.translatesAutoresizingMaskIntoConstraints = false
        pageContainer.layer.shadowColor = UIColor.black.cgColor
        pageContainer.layer.shadowRadius = 14
        pageContainer.layer.shadowOffset = CGSize(width: -4, height: 0)
        pageContainer.layer.shadowOpacity = 0
        view.addSubview(pageContainer)

        NSLayoutConstraint.activate([
            scrimView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrimView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrimView.topAnchor.constraint(equalTo: view.topAnchor),
            scrimView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            pageContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            pageContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            pageContainer.topAnchor.constraint(equalTo: view.topAnchor),
            pageContainer.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        if let hosting {
            addChild(hosting)
            hosting.view.backgroundColor = .clear
            hosting.view.translatesAutoresizingMaskIntoConstraints = false
            pageContainer.addSubview(hosting.view)
            NSLayoutConstraint.activate([
                hosting.view.leadingAnchor.constraint(equalTo: pageContainer.leadingAnchor),
                hosting.view.trailingAnchor.constraint(equalTo: pageContainer.trailingAnchor),
                hosting.view.topAnchor.constraint(equalTo: pageContainer.topAnchor),
                hosting.view.bottomAnchor.constraint(equalTo: pageContainer.bottomAnchor),
            ])
            hosting.didMove(toParent: self)
        }

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.minimumNumberOfTouches = 1
        pan.maximumNumberOfTouches = 1
        pan.cancelsTouchesInView = true
        pan.delaysTouchesBegan = false
        pan.delaysTouchesEnded = false
        pan.delegate = self
        pan.name = "douyin.interactiveSlideBack"
        pageContainer.addGestureRecognizer(pan)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if !hasEntered && pageContainer.bounds.width > 0 {
            animateIn()
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let bounds = pageContainer.bounds
        if !bounds.isEmpty && bounds != lastShadowBounds {
            lastShadowBounds = bounds
            pageContainer.layer.shadowPath = UIBezierPath(rect: bounds).cgPath
        }
        if !hasEntered && view.window != nil && bounds.width > 0 {
            animateIn()
        }
    }

    private func setEdgeShadow(active: Bool) {
        pageContainer.layer.shadowOpacity = active ? 0.22 : 0
    }

    private func animateIn() {
        guard !hasEntered, !closing else { return }
        hasEntered = true
        pageContainer.isHidden = false
        if UIAccessibility.isReduceMotionEnabled {
            pageContainer.transform = .identity
            scrimView.alpha = Self.maxScrimAlpha
            setEdgeShadow(active: false)
            return
        }
        let width = max(view.bounds.width, 1)
        pageContainer.transform = CGAffineTransform(translationX: width, y: 0)
        scrimView.alpha = 0
        setEdgeShadow(active: true)
        UIView.animate(
            withDuration: 0.26,
            delay: 0,
            usingSpringWithDamping: 1.0,
            initialSpringVelocity: 0.35,
            options: [.allowUserInteraction, .curveEaseOut]
        ) {
            self.pageContainer.transform = .identity
            self.scrimView.alpha = Self.maxScrimAlpha
        } completion: { done in
            if done && !self.closing && !self.dragging {
                self.setEdgeShadow(active: false)
            }
        }
    }

    private func finishNow() {
        guard !finished else { return }
        finished = true
        onFinishedDismiss()
    }

    func dismissAnimated(from currentX: CGFloat? = nil, velocity: CGFloat = 0) {
        guard !closing else { return }
        closing = true
        dragging = false
        view.isUserInteractionEnabled = false
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)

        let width = max(view.bounds.width, 1)
        let liveX = pageContainer.layer.presentation()?.affineTransform().tx ?? pageContainer.transform.tx
        let startX = max(0, currentX ?? liveX)
        let remaining = max(0, width - startX)
        if !hasEntered || UIAccessibility.isReduceMotionEnabled || remaining <= 12 {
            finishNow()
            return
        }
        pageContainer.layer.removeAllAnimations()
        scrimView.layer.removeAllAnimations()
        pageContainer.transform = CGAffineTransform(translationX: startX, y: 0)
        scrimView.alpha = Self.maxScrimAlpha * (1 - min(1, startX / width))
        setEdgeShadow(active: true)

        let speed = max(velocity, width * 4.6)
        let duration = min(0.20, max(0.09, Double(remaining / speed)))
        UIView.animate(withDuration: duration, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
            self.pageContainer.transform = CGAffineTransform(translationX: width, y: 0)
            self.scrimView.alpha = 0
        } completion: { _ in
            self.finishNow()
        }
    }

    @objc private func handlePan(_ g: UIPanGestureRecognizer) {
        guard !closing else { return }
        let width = max(view.bounds.width, 1)
        switch g.state {
        case .began:
            dragging = true
            haptic.prepare()
            let liveX = pageContainer.layer.presentation()?.affineTransform().tx ?? pageContainer.transform.tx
            pageContainer.layer.removeAllAnimations()
            scrimView.layer.removeAllAnimations()
            dragBaseX = max(0, liveX)
            pageContainer.transform = CGAffineTransform(translationX: dragBaseX, y: 0)
            scrimView.alpha = Self.maxScrimAlpha * (1 - min(1, dragBaseX / width))
            setEdgeShadow(active: true)
        case .changed:
            let tx = max(0, dragBaseX + g.translation(in: view).x)
            let progress = min(1, tx / width)
            pageContainer.transform = CGAffineTransform(translationX: tx, y: 0)
            scrimView.alpha = Self.maxScrimAlpha * (1 - progress)
        case .ended, .cancelled, .failed:
            dragging = false
            let tx = max(0, dragBaseX + g.translation(in: view).x)
            let vx = g.velocity(in: view).x
            let shouldDismiss = g.state == .ended
                && (tx > width * 0.28 || (vx > 450 && tx > 24) || (tx + vx * 0.18 > width * 0.45))
            if shouldDismiss {
                haptic.impactOccurred()
                dismissAnimated(from: tx, velocity: vx)
            } else {
                UIView.animate(
                    withDuration: 0.22,
                    delay: 0,
                    usingSpringWithDamping: 0.94,
                    initialSpringVelocity: 0,
                    options: [.allowUserInteraction, .beginFromCurrentState]
                ) {
                    self.pageContainer.transform = .identity
                    self.scrimView.alpha = Self.maxScrimAlpha
                } completion: { done in
                    if done && !self.closing && !self.dragging {
                        self.setEdgeShadow(active: false)
                    }
                }
            }
        default:
            break
        }
    }

    func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        guard !closing, presentedViewController == nil, hosting?.presentedViewController == nil,
              let pg = g as? UIPanGestureRecognizer, pg.numberOfTouches == 1 else { return false }
        let refView = view ?? pg.view
        guard let refView else { return false }
        let vel = pg.velocity(in: refView)
        let tr = pg.translation(in: refView)
        let dx = abs(vel.x) > 1 ? vel.x : tr.x
        let dy = abs(vel.y) > 1 ? vel.y : tr.y
        return dx > 0 && dx > abs(dy) * 1.35
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        false
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        guard !closing, presentedViewController == nil, hosting?.presentedViewController == nil,
              let otherPan = other as? UIPanGestureRecognizer,
              otherPan.minimumNumberOfTouches <= 1 else { return false }
        if let sv = other.view as? UIScrollView,
           sv.contentSize.width > sv.bounds.width + 1,
           sv.contentOffset.x > -sv.adjustedContentInset.left + 1 {
            return false
        }
        return true
    }
}

private struct DYRightSwipeBackInstaller: UIViewRepresentable {
    var enabled: Bool
    var edgeWidth: CGFloat? = nil
    var onBack: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> AnchorView {
        let v = AnchorView()
        v.isUserInteractionEnabled = false
        v.coordinator = context.coordinator
        return v
    }

    func updateUIView(_ view: AnchorView, context: Context) {
        context.coordinator.enabled = enabled
        context.coordinator.edgeWidth = edgeWidth
        context.coordinator.onBack = onBack
        if let host = view.owningViewControllerView { context.coordinator.attach(to: host) }
    }

    static func dismantleUIView(_ view: AnchorView, coordinator: Coordinator) {
        coordinator.detach()
    }

    final class AnchorView: UIView {
        weak var coordinator: Coordinator?

        var owningViewControllerView: UIView? {
            var r: UIResponder? = next
            while let cur = r {
                if let vc = cur as? UIViewController { return vc.view }
                r = cur.next
            }
            return nil
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil, let host = owningViewControllerView {
                coordinator?.attach(to: host)
            } else {
                coordinator?.detach()
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var enabled = true
        var edgeWidth: CGFloat? = nil
        var onBack: () -> Void = {}
        private weak var host: UIView?
        private var pan: UIPanGestureRecognizer?
        private let haptic = UIImpactFeedbackGenerator(style: .light)

        func attach(to target: UIView) {
            guard host !== target else { return }
            detach()
            let p = UIPanGestureRecognizer(target: self, action: #selector(handle(_:)))
            p.minimumNumberOfTouches = 1
            p.maximumNumberOfTouches = 1
            p.cancelsTouchesInView = true
            p.delaysTouchesBegan = false
            p.delaysTouchesEnded = false
            p.delegate = self
            p.name = edgeWidth == nil ? "douyin.rightSwipeBack" : "douyin.edgeSwipeBack"
            target.addGestureRecognizer(p)
            host = target
            pan = p
        }

        func detach() {
            if let pan { pan.view?.removeGestureRecognizer(pan) }
            pan = nil
            host = nil
        }

        @objc func handle(_ g: UIPanGestureRecognizer) {
            if g.state == .began {
                haptic.prepare()
                return
            }
            guard g.state == .ended, enabled, let v = g.view else { return }
            let t = g.translation(in: v)
            let vel = g.velocity(in: v)
            let predicted = CGSize(width: t.x + vel.x * 0.2, height: t.y + vel.y * 0.2)
            if DYEdgeBackStrip.shouldGoBack(translation: CGSize(width: t.x, height: t.y), predicted: predicted) {
                haptic.impactOccurred()
                onBack()
            }
        }

        func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            guard enabled, let pg = g as? UIPanGestureRecognizer, pg.numberOfTouches == 1,
                  let v = pg.view else { return false }
            if let edgeWidth {
                let startX = pg.location(in: v).x - pg.translation(in: v).x
                guard startX <= edgeWidth else { return false }
            }
            let vel = pg.velocity(in: v)
            let tr = pg.translation(in: v)
            let dx = abs(vel.x) > 1 ? vel.x : tr.x
            let dy = abs(vel.y) > 1 ? vel.y : tr.y
            return dx > 0 && dx > abs(dy) * 1.35
        }

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            false
        }

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            guard enabled, let host,
                  let otherPan = other as? UIPanGestureRecognizer,
                  otherPan.minimumNumberOfTouches <= 1 else { return false }
            if let edgeWidth {
                let touchX: CGFloat? = if g.numberOfTouches == 1 { g.location(in: host).x }
                else if otherPan.numberOfTouches == 1 { otherPan.location(in: host).x }
                else { nil }
                guard let touchX, touchX <= edgeWidth else { return false }
            }
            if let sv = other.view as? UIScrollView,
               sv.contentSize.width > sv.bounds.width + 1,
               sv.contentOffset.x > -sv.adjustedContentInset.left + 1 {
                return false
            }
            return true
        }
    }
}
