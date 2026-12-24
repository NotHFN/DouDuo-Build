import SwiftUI
import UIKit

/// 设置「左滑进博主主页」：在概念 / 简洁等无底条模式下，启用后底部显示极细进度条负责拖动快进，
/// 画面主体任意位置左滑直接进博主主页；关闭则恢复全屏单指横滑快进 + 仅右缘 32pt 左滑进主页。
enum DYSwipeLeftProfile {
    static let key = "douyin_swipe_left_profile_v1"
    static let defaultOn = true
}

/// 当前可见图集页状态：让外层 1:1 右滑返回容器准确区分「在第 1 张图（整屏右滑返回）」与
/// 「在第 2+ 张图（画面主体右滑翻上一张，左缘 32pt 内右滑直接返回）」，不受 SwiftUI
/// `TabView(.page)` 底层 `_UIQueuingScrollView` 恒定偏移的误判，且严格按容器视图归属隔离。
@MainActor
enum DYGalleryPageState {
    private struct Entry {
        weak var view: UIView?
        var page: Int
    }
    private static var entries: [UUID: Entry] = [:]

    static func update(owner: UUID, view: UIView?, active: Bool, page: Int) {
        entries = entries.filter { $0.value.view != nil }
        if active, let view {
            entries[owner] = Entry(view: view, page: page)
        } else {
            entries.removeValue(forKey: owner)
        }
    }

    static func clear(owner: UUID) {
        entries.removeValue(forKey: owner)
    }

    /// 查询某个容器视图内部当前活跃图集的页码（不在容器内则返回 nil，避免底层推荐流串扰）。
    static func activePage(inside container: UIView) -> Int? {
        for entry in entries.values {
            if let v = entry.view, v.isDescendant(of: container), !v.isHidden, v.window != nil {
                return entry.page
            }
        }
        return nil
    }
}

/// 挂在图集视图内部，向 `DYGalleryPageState` 实时上报活跃态与当前页码。
struct DYGalleryPageReporter: UIViewRepresentable {
    let owner: UUID
    let active: Bool
    let page: Int

    func makeUIView(context: Context) -> AnchorView {
        let v = AnchorView()
        v.isUserInteractionEnabled = false
        v.owner = owner
        return v
    }

    func updateUIView(_ view: AnchorView, context: Context) {
        view.owner = owner
        view.active = active
        view.page = page
        DYGalleryPageState.update(owner: owner, view: view, active: active && view.window != nil, page: page)
    }

    static func dismantleUIView(_ view: AnchorView, coordinator: ()) {
        DYGalleryPageState.clear(owner: view.owner)
    }

    final class AnchorView: UIView {
        var owner = UUID()
        var active = false
        var page = 0

        override func didMoveToWindow() {
            super.didMoveToWindow()
            DYGalleryPageState.update(owner: owner, view: self, active: active && window != nil, page: page)
        }
    }
}

/// 容器作用域内的滑退护栏（播放器长按倍速 / 拖动快进、列表播放器侧栏评论 / 横屏叠放评论 / 分屏搜索）：
/// 仅阻断直接包裹该视图的滑退容器，不影响其他页面或在其上方新弹出的博主主页/视频页滑退。
@MainActor
enum DYSlideBackOverlayGuard {
    private struct Entry {
        weak var view: UIView?
    }
    private static var entries: [UUID: Entry] = [:]

    static func update(owner: UUID, view: UIView?, blocked: Bool) {
        entries = entries.filter { $0.value.view != nil }
        if blocked, let view {
            entries[owner] = Entry(view: view)
        } else {
            entries.removeValue(forKey: owner)
        }
    }

    static func clear(owner: UUID) {
        entries.removeValue(forKey: owner)
    }

    static func isBlocked(inside container: UIView) -> Bool {
        for entry in entries.values {
            if let v = entry.view, v.isDescendant(of: container), !v.isHidden, v.window != nil {
                return true
            }
        }
        return false
    }
}

/// 挂在非弹窗浮层宿主内部，向 `DYSlideBackOverlayGuard` 上报当前容器是否应暂禁右滑返回。
struct DYSlideBackBlockReporter: UIViewRepresentable {
    let owner: UUID
    let blocked: Bool

    func makeUIView(context: Context) -> AnchorView {
        let v = AnchorView()
        v.isUserInteractionEnabled = false
        v.owner = owner
        return v
    }

    func updateUIView(_ view: AnchorView, context: Context) {
        view.owner = owner
        view.blocked = blocked
        DYSlideBackOverlayGuard.update(owner: owner, view: view, blocked: blocked && view.window != nil)
    }

    static func dismantleUIView(_ view: AnchorView, coordinator: ()) {
        DYSlideBackOverlayGuard.clear(owner: view.owner)
    }

    final class AnchorView: UIView {
        var owner = UUID()
        var blocked = false

        override func didMoveToWindow() {
            super.didMoveToWindow()
            DYSlideBackOverlayGuard.update(owner: owner, view: self, blocked: blocked && window != nil)
        }
    }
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

/// 交互式横向滑出容器注入的关闭动作：可直接调用 `close()`，也可传入卸载完成回调 `close { ... }`，
/// 避免依赖固定延时去猜测弹窗何时卸载完成。
struct DYSlideCloseAction {
    private let run: ((() -> Void)?) -> Void
    init(_ run: @escaping ((() -> Void)?) -> Void) { self.run = run }
    func callAsFunction(afterDismiss: (() -> Void)? = nil) { run(afterDismiss) }
}

private struct DYSlideCloseActionKey: EnvironmentKey {
    static let defaultValue: DYSlideCloseAction? = nil
}

extension EnvironmentValues {
    /// 由外层 `dyHorizontalSlideCover` 自动注入，供内层 `DYListPlayer` / `DYPagedVideoScreen` 统一走横向跟手关闭。
    var dySlideCloseAction: DYSlideCloseAction? {
        get { self[DYSlideCloseActionKey.self] }
        set { self[DYSlideCloseActionKey.self] = newValue }
    }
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
        edgeWidth: CGFloat? = nil,
        bottomExcludeHeight: CGFloat = 0,
        disableSwipeBackInLandscape: Bool = false,
        onCoverChange: @escaping (Bool) -> Void = { _ in },
        @ViewBuilder content: @escaping (Item, DYSlideCloseAction) -> Content
    ) -> some View {
        modifier(DYHorizontalSlidePresenter(item: item, edgeWidth: edgeWidth,
                                            bottomExcludeHeight: bottomExcludeHeight,
                                            disableSwipeBackInLandscape: disableSwipeBackInLandscape,
                                            onCoverChange: onCoverChange, content: content))
    }
}

private struct DYSlideActionWrapper<Panel: View>: View {
    let close: DYSlideCloseAction
    let content: Panel

    var body: some View {
        content.environment(\.dySlideCloseAction, close)
    }
}

private struct DYSlideForwardedEnvironment {
    let appTheme: DDTheme
    let ddScale: CGFloat
    let dyHingeClosed: Bool
    let dyStacksLandscapeComments: Bool
    let dyDuoLandscapeWindow: Bool
    let dyOpenLiveRoom: ((DYLiveRoom) -> Void)?
}

@MainActor @Observable
private final class DYSlideEnvironmentBox {
    var appTheme: DDTheme
    var ddScale: CGFloat
    var dyHingeClosed: Bool
    var dyStacksLandscapeComments: Bool
    var dyDuoLandscapeWindow: Bool
    var dyOpenLiveRoom: ((DYLiveRoom) -> Void)?

    init(_ env: DYSlideForwardedEnvironment) {
        self.appTheme = env.appTheme
        self.ddScale = env.ddScale
        self.dyHingeClosed = env.dyHingeClosed
        self.dyStacksLandscapeComments = env.dyStacksLandscapeComments
        self.dyDuoLandscapeWindow = env.dyDuoLandscapeWindow
        self.dyOpenLiveRoom = env.dyOpenLiveRoom
    }

    func sync(_ env: DYSlideForwardedEnvironment) {
        if ddScale != env.ddScale { ddScale = env.ddScale }
        if dyHingeClosed != env.dyHingeClosed { dyHingeClosed = env.dyHingeClosed }
        if dyStacksLandscapeComments != env.dyStacksLandscapeComments {
            dyStacksLandscapeComments = env.dyStacksLandscapeComments
        }
        if dyDuoLandscapeWindow != env.dyDuoLandscapeWindow {
            dyDuoLandscapeWindow = env.dyDuoLandscapeWindow
        }
    }
}

private struct DYSlideEnvironmentWrapper<Content: View>: View {
    let box: DYSlideEnvironmentBox
    let content: Content

    var body: some View {
        content
            .environment(\.appTheme, box.appTheme)
            .environment(\.ddScale, box.ddScale)
            .environment(\.dyHingeClosed, box.dyHingeClosed)
            .environment(\.dyStacksLandscapeComments, box.dyStacksLandscapeComments)
            .environment(\.dyDuoLandscapeWindow, box.dyDuoLandscapeWindow)
            .environment(\.dyOpenLiveRoom, box.dyOpenLiveRoom)
    }
}

/// 通过轻量 UIKit 锚点直接以 `.overFullScreen` 呈现 `DYInteractiveSlideHostController`：
/// 彻底摆脱多层 SwiftUI `.fullScreenCover` + `.presentationBackground(.clear)` 嵌套桥接，
/// 避免外层页面（如推荐首页）重算时导致内层已打开的视频播放器被意外拆掉重建并二次滑入。
private struct DYHorizontalSlidePresenter<Item: Identifiable, Panel: View>: ViewModifier {
    @Binding var item: Item?
    var edgeWidth: CGFloat? = nil
    var bottomExcludeHeight: CGFloat = 0
    var disableSwipeBackInLandscape = false
    let onCoverChange: (Bool) -> Void
    @ViewBuilder var content: (Item, DYSlideCloseAction) -> Panel
    @Environment(\.appTheme) private var appTheme
    @Environment(\.ddScale) private var ddScale
    @Environment(\.dyHingeClosed) private var dyHingeClosed
    @Environment(\.dyStacksLandscapeComments) private var dyStacksLandscapeComments
    @Environment(\.dyDuoLandscapeWindow) private var dyDuoLandscapeWindow
    @Environment(\.dyOpenLiveRoom) private var dyOpenLiveRoom

    func body(content base: Content) -> some View {
        base.background {
            DYHorizontalSlideAnchor(
                item: $item,
                edgeWidth: edgeWidth,
                bottomExcludeHeight: bottomExcludeHeight,
                disableSwipeBackInLandscape: disableSwipeBackInLandscape,
                forwardedEnvironment: DYSlideForwardedEnvironment(
                    appTheme: appTheme,
                    ddScale: ddScale,
                    dyHingeClosed: dyHingeClosed,
                    dyStacksLandscapeComments: dyStacksLandscapeComments,
                    dyDuoLandscapeWindow: dyDuoLandscapeWindow,
                    dyOpenLiveRoom: dyOpenLiveRoom
                ),
                onCoverChange: onCoverChange,
                content: content
            )
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
        }
    }
}

private struct DYHorizontalSlideAnchor<Item: Identifiable, Panel: View>: UIViewRepresentable {
    @Binding var item: Item?
    var edgeWidth: CGFloat? = nil
    var bottomExcludeHeight: CGFloat = 0
    var disableSwipeBackInLandscape = false
    let forwardedEnvironment: DYSlideForwardedEnvironment
    let onCoverChange: (Bool) -> Void
    let content: (Item, DYSlideCloseAction) -> Panel

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> AnchorView {
        let v = AnchorView()
        v.isUserInteractionEnabled = false
        v.coordinator = context.coordinator
        context.coordinator.anchor = v
        return v
    }

    func updateUIView(_ view: AnchorView, context: Context) {
        view.coordinator = context.coordinator
        context.coordinator.anchor = view
        context.coordinator.update(self)
    }

    static func dismantleUIView(_ view: AnchorView, coordinator: Coordinator) {
        view.coordinator = nil
        coordinator.teardown()
    }

    final class AnchorView: UIView {
        weak var coordinator: Coordinator?

        /// 找到当前层级最顶部的非子控制器（如根 UIHostingController 或外层 DYInteractiveSlideHostController），
        /// 使内层覆盖层直接挂在该层级上呈现，外层滑退手势自动通过 `presentedViewController == nil` 让位。
        var presentationHostViewController: UIViewController? {
            var r: UIResponder? = next
            var owning: UIViewController?
            while let cur = r {
                if let vc = cur as? UIViewController {
                    owning = vc
                    break
                }
                r = cur.next
            }
            guard var host = owning else { return nil }
            while let parent = host.parent {
                host = parent
            }
            return host
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil {
                coordinator?.scheduleReconcile()
            }
        }
    }

    @MainActor
    final class Coordinator {
        var parent: DYHorizontalSlideAnchor
        weak var anchor: AnchorView?
        private weak var presentedVC: DYInteractiveSlideHostController<DYSlideActionWrapper<Panel>>?
        private var presentedSessionID: UUID?
        private var presentedItemID: Item.ID?
        private var dismissingSessionID: UUID?
        private var queuedItem: Item?
        private var coverActive = false
        private var pendingAfterDismiss: (() -> Void)?
        private var dismissFallbackTask: Task<Void, Never>?
        private var presentRetryTask: Task<Void, Never>?
        private var reconcileScheduled = false
        private var isPresenting = false
        private var tornDown = false

        init(_ parent: DYHorizontalSlideAnchor) {
            self.parent = parent
        }

        func update(_ next: DYHorizontalSlideAnchor) {
            parent = next
            if let vc = presentedVC {
                vc.edgeWidth = next.edgeWidth
                vc.bottomExcludeHeight = next.bottomExcludeHeight
                vc.disableSwipeBackInLandscape = next.disableSwipeBackInLandscape
                vc.syncEnvironment(next.forwardedEnvironment)
            }
            if isPresenting { return }
            let desiredID = next.item?.id
            if desiredID == presentedItemID && dismissingSessionID == nil && (desiredID == nil || presentedVC != nil) {
                presentRetryTask?.cancel()
                presentRetryTask = nil
                return
            }
            scheduleReconcile()
        }

        func scheduleReconcile() {
            guard !tornDown, !reconcileScheduled else { return }
            reconcileScheduled = true
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, !self.tornDown else { return }
                    self.reconcileScheduled = false
                    self.reconcile()
                }
            }
        }

        private func notifyCover(_ active: Bool) {
            guard coverActive != active else { return }
            coverActive = active
            parent.onCoverChange(active)
        }

        private func reconcile(retryAttempt: Int = 0) {
            guard !tornDown else { return }
            if let target = parent.item {
                if dismissingSessionID != nil {
                    // 旧弹窗正在 UIKit 异步卸载中：先排队，等真实 dismiss 回调到达后立刻弹出，不丢立刻重进手势
                    queuedItem = target
                    pendingAfterDismiss = nil
                    return
                }
                if presentedItemID == target.id, let vc = presentedVC, vc.presentingViewController != nil, !vc.isBeingDismissed {
                    return
                }
                if let activeSession = presentedSessionID, presentedVC != nil {
                    // 外部直接把 item 从 A 换成 B：先无动画卸载旧会话，完成后立刻弹出 B
                    queuedItem = target
                    pendingAfterDismiss = nil
                    beginUnmount(sessionID: activeSession, syncBinding: false)
                    return
                }
                presentNow(target, retryAttempt: retryAttempt)
            } else {
                queuedItem = nil
                presentRetryTask?.cancel()
                presentRetryTask = nil
                if let vc = presentedVC, dismissingSessionID == nil {
                    // 外部绑定已置 nil：清掉 presentedItemID，若在滑出动画期间立刻再次打开同一条目也能无缝接管重开
                    presentedItemID = nil
                    vc.dismissAnimated()
                }
            }
        }

        private func presentNow(_ target: Item, retryAttempt: Int = 0) {
            guard !tornDown else { return }
            guard let anchor, anchor.window != nil, let host = anchor.presentationHostViewController else {
                schedulePresentRetry(expectedID: target.id, attempt: retryAttempt + 1, limit: 24)
                return
            }
            let presenter: UIViewController
            if let existing = host.presentedViewController ?? host.children.compactMap(\.presentedViewController).first {
                // 等待正在退场的同层旧弹窗（如刚收起的评论/消息页）卸载完毕；若旧弹窗持续存在（非退场），短暂等待后叠在其顶层呈现
                let maxWaitAttempts = existing.isBeingDismissed ? 24 : 6
                if retryAttempt < maxWaitAttempts {
                    schedulePresentRetry(expectedID: target.id, attempt: retryAttempt + 1, limit: 24)
                    return
                }
                var top = existing
                while let next = top.presentedViewController, !next.isBeingDismissed {
                    top = next
                }
                guard !top.isBeingDismissed else {
                    schedulePresentRetry(expectedID: target.id, attempt: retryAttempt + 1, limit: 24)
                    return
                }
                presenter = top
            } else {
                presenter = host
            }

            presentRetryTask?.cancel()
            presentRetryTask = nil
            dismissFallbackTask?.cancel()
            dismissFallbackTask = nil
            dismissingSessionID = nil
            queuedItem = nil
            pendingAfterDismiss = nil

            let sessionID = UUID()
            let contentBuilder = parent.content
            isPresenting = true
            defer { isPresenting = false }

            // 先触发 onCoverChange(true) 递增 DDPlayback.coverDepth，再构造子页面（确保内层 DYListPlayer 捕获最新 coverLevel）
            presentedSessionID = sessionID
            presentedItemID = target.id
            notifyCover(true)
            guard !tornDown, presentedSessionID == sessionID else { return }

            let vc = DYInteractiveSlideHostController<DYSlideActionWrapper<Panel>>(
                environment: parent.forwardedEnvironment,
                onFinishedDismiss: { [weak self] after in
                    self?.beginUnmount(sessionID: sessionID, syncBinding: true, after: after)
                },
                content: { close in
                    DYSlideActionWrapper(close: close, content: contentBuilder(target, close))
                }
            )
            vc.modalPresentationStyle = .overFullScreen
            vc.edgeWidth = parent.edgeWidth
            vc.bottomExcludeHeight = parent.bottomExcludeHeight
            vc.disableSwipeBackInLandscape = parent.disableSwipeBackInLandscape
            vc.onUnexpectedDismiss = { [weak self] in
                self?.handleUnexpectedDismiss(sessionID: sessionID)
            }

            presentedVC = vc
            presenter.present(vc, animated: false)
            if vc.presentingViewController == nil && presenter.presentedViewController !== vc {
                presentedVC = nil
                presentedSessionID = nil
                presentedItemID = nil
                notifyCover(false)
                schedulePresentRetry(expectedID: target.id, attempt: retryAttempt + 1, limit: 24)
            }
        }

        private func schedulePresentRetry(expectedID: Item.ID, attempt: Int, limit: Int) {
            guard !tornDown, attempt <= limit else { return }
            presentRetryTask?.cancel()
            presentRetryTask = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .milliseconds(25)) } catch { return }
                guard let self, !Task.isCancelled, !self.tornDown else { return }
                if self.parent.item?.id == expectedID {
                    self.reconcile(retryAttempt: attempt)
                } else {
                    self.reconcile()
                }
            }
        }

        private func beginUnmount(sessionID: UUID, syncBinding: Bool, after: (() -> Void)? = nil) {
            guard presentedSessionID == sessionID else { return }
            if let after { pendingAfterDismiss = after }
            let vc = presentedVC
            dismissingSessionID = sessionID
            presentedVC = nil
            presentedSessionID = nil
            presentedItemID = nil
            if syncBinding, parent.item != nil {
                parent.item = nil
            }
            notifyCover(false)

            let finish: () -> Void = { [weak self] in
                MainActor.assumeIsolated {
                    self?.completeDismissCycle(sessionID: sessionID)
                }
            }
            if let vc, vc.presentingViewController != nil {
                vc.dismiss(animated: false, completion: finish)
                // 正常情况下 UIKit 会立刻回调 dismiss completion；若极罕见场景漏回调，180ms 后自动解锁排队项
                dismissFallbackTask?.cancel()
                dismissFallbackTask = Task { @MainActor [weak self] in
                    do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
                    guard let self, !Task.isCancelled, self.dismissingSessionID == sessionID else { return }
                    self.completeDismissCycle(sessionID: sessionID)
                }
            } else {
                finish()
            }
        }

        private func completeDismissCycle(sessionID: UUID) {
            guard dismissingSessionID == sessionID else { return }
            dismissFallbackTask?.cancel()
            dismissFallbackTask = nil
            dismissingSessionID = nil
            guard !tornDown, presentedVC == nil else { return }
            if let queued = queuedItem {
                queuedItem = nil
                presentNow(queued)
                return
            }
            if let after = pendingAfterDismiss {
                pendingAfterDismiss = nil
                after()
            }
        }

        private func handleUnexpectedDismiss(sessionID: UUID) {
            guard presentedSessionID == sessionID, dismissingSessionID == nil else { return }
            let dismissedItemID = presentedItemID
            presentedVC = nil
            presentedSessionID = nil
            presentedItemID = nil
            if !tornDown, let dismissedItemID, parent.item?.id == dismissedItemID {
                parent.item = nil
            }
            notifyCover(false)
        }

        func teardown() {
            tornDown = true
            presentRetryTask?.cancel()
            presentRetryTask = nil
            dismissFallbackTask?.cancel()
            dismissFallbackTask = nil
            queuedItem = nil
            pendingAfterDismiss = nil
            dismissingSessionID = nil
            let vc = presentedVC
            presentedVC = nil
            presentedSessionID = nil
            presentedItemID = nil
            let wasActive = coverActive
            coverActive = false
            if let vc, vc.presentingViewController != nil, !vc.isBeingDismissed {
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        if vc.presentingViewController != nil, !vc.isBeingDismissed {
                            vc.dismiss(animated: false)
                        }
                    }
                }
            }
            if wasActive {
                let onCoverChange = parent.onCoverChange
                DispatchQueue.main.async { onCoverChange(false) }
            }
        }
    }
}

private final class DYInteractiveSlideHostController<Panel: View>: UIViewController, UIGestureRecognizerDelegate {
    private static var maxScrimAlpha: CGFloat { 0.28 }

    private static func shouldCommitDismiss(tx: CGFloat, vx: CGFloat, width: CGFloat) -> Bool {
        // 明显反向左甩（反悔）：优先取消退出并回弹恢复主页
        if vx < -280 { return false }
        // 明显向右轻甩：短距离即可提交退出
        if vx > 450 && tx > 24 { return true }
        // 慢速拖动按距离与预测落点综合判定
        return tx > width * 0.30 || (tx + vx * 0.18 > width * 0.45)
    }

    var onFinishedDismiss: @MainActor ((() -> Void)?) -> Void
    var onUnexpectedDismiss: (@MainActor () -> Void)?
    var edgeWidth: CGFloat? = nil
    var bottomExcludeHeight: CGFloat = 0
    var disableSwipeBackInLandscape = false

    /// 直板机横屏全屏播放视频时，左右滑动完全让给进度条快进/快退，不误触滑退关闭视频
    private var swipeBackBlockedForLandscape: Bool {
        disableSwipeBackInLandscape && traitCollection.verticalSizeClass == .compact && !DYDuoMetrics.isDuoHardware
    }
    private let environmentBox: DYSlideEnvironmentBox
    private var hosting: UIHostingController<DYSlideEnvironmentWrapper<Panel>>?
    private let scrimView = UIView()
    private let pageContainer = UIView()
    private let haptic = UIImpactFeedbackGenerator(style: .light)
    private var hasEntered = false
    private var dragging = false
    private var closing = false
    private var finished = false
    private var dragBaseX: CGFloat = 0
    private var lastShadowBounds: CGRect = .zero
    private var pendingAfterDismiss: (() -> Void)?

    init(environment: DYSlideForwardedEnvironment,
         onFinishedDismiss: @escaping @MainActor ((() -> Void)?) -> Void,
         content: @escaping (DYSlideCloseAction) -> Panel) {
        self.environmentBox = DYSlideEnvironmentBox(environment)
        self.onFinishedDismiss = onFinishedDismiss
        super.init(nibName: nil, bundle: nil)
        modalPresentationCapturesStatusBarAppearance = true
        let root = DYSlideEnvironmentWrapper(box: environmentBox, content: content(makeCloseAction()))
        hosting = UIHostingController(rootView: root)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var childForStatusBarStyle: UIViewController? { hosting }
    override var childForStatusBarHidden: UIViewController? { hosting }

    private func makeCloseAction() -> DYSlideCloseAction {
        DYSlideCloseAction { [weak self] after in
            self?.dismissAnimated(afterDismiss: after)
        }
    }

    func syncEnvironment(_ environment: DYSlideForwardedEnvironment) {
        environmentBox.sync(environment)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        view.accessibilityViewIsModal = true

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

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        guard !closing, !finished else { return }
        if isBeingDismissed || (presentingViewController == nil && parent == nil) {
            finished = true
            onUnexpectedDismiss?()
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
        let after = pendingAfterDismiss
        pendingAfterDismiss = nil
        onFinishedDismiss(after)
    }

    func dismissAnimated(from currentX: CGFloat? = nil, velocity: CGFloat = 0, afterDismiss: (() -> Void)? = nil) {
        if let afterDismiss { pendingAfterDismiss = afterDismiss }
        guard !closing else { return }
        closing = true
        dragging = false
        view.isUserInteractionEnabled = false
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)

        let width = max(view.bounds.width, 1)
        let liveX = pageContainer.layer.presentation()?.affineTransform().tx ?? pageContainer.transform.tx
        let startX = min(width, max(0, currentX ?? liveX))
        let remaining = max(0, width - startX)
        if !hasEntered || UIAccessibility.isReduceMotionEnabled || remaining <= 24 {
            finishNow()
            return
        }
        pageContainer.layer.removeAllAnimations()
        scrimView.layer.removeAllAnimations()
        pageContainer.transform = CGAffineTransform(translationX: startX, y: 0)
        scrimView.alpha = Self.maxScrimAlpha * (1 - min(1, startX / width))
        setEdgeShadow(active: true)

        let speed = max(velocity, width * 5.8)
        let duration = min(0.15, max(0.06, Double(remaining / speed)))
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
            dragBaseX = min(width, max(0, liveX))
            pageContainer.transform = CGAffineTransform(translationX: dragBaseX, y: 0)
            scrimView.alpha = Self.maxScrimAlpha * (1 - min(1, dragBaseX / width))
            setEdgeShadow(active: true)
        case .changed:
            let tx = min(width, max(0, dragBaseX + g.translation(in: view).x))
            let progress = min(1, tx / width)
            pageContainer.transform = CGAffineTransform(translationX: tx, y: 0)
            scrimView.alpha = Self.maxScrimAlpha * (1 - progress)
        case .ended, .cancelled, .failed:
            dragging = false
            let tx = min(width, max(0, dragBaseX + g.translation(in: view).x))
            let vx = g.velocity(in: view).x
            let shouldDismiss = g.state == .ended && Self.shouldCommitDismiss(tx: tx, vx: vx, width: width)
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
        guard !closing, !swipeBackBlockedForLandscape, presentedViewController == nil, hosting?.presentedViewController == nil,
              !DYVideoZoomState.isZoomed,
              !DYSlideBackOverlayGuard.isBlocked(inside: pageContainer),
              let pg = g as? UIPanGestureRecognizer, pg.numberOfTouches == 1 else { return false }
        let refView = view ?? pg.view
        guard let refView else { return false }
        let loc = pg.location(in: refView)
        let tr = pg.translation(in: refView)
        let startX = loc.x - tr.x
        let startY = loc.y - tr.y
        let effectiveEdgeWidth: CGFloat? = if let galleryPage = DYGalleryPageState.activePage(inside: pageContainer), galleryPage > 0 {
            min(edgeWidth ?? DYEdgeBackStrip.stripWidth, DYEdgeBackStrip.stripWidth)
        } else {
            edgeWidth
        }
        if let effectiveEdgeWidth, startX > effectiveEdgeWidth { return false }
        if bottomExcludeHeight > 0, startY > refView.bounds.height - bottomExcludeHeight { return false }
        let vel = pg.velocity(in: refView)
        let dx = abs(vel.x) > 1 ? vel.x : tr.x
        let dy = abs(vel.y) > 1 ? vel.y : tr.y
        return dx > 0 && dx > abs(dy) * 1.35
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        // 允许单击识别器（如视频点击暂停）并行判定：真实右滑拖动时 Tap 会因位移自动失败，
        // 避免滑退手势阻断轻触暂停。
        other is UITapGestureRecognizer
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        guard !closing, !swipeBackBlockedForLandscape, presentedViewController == nil, hosting?.presentedViewController == nil,
              !DYVideoZoomState.isZoomed,
              !DYSlideBackOverlayGuard.isBlocked(inside: pageContainer),
              let otherPan = other as? UIPanGestureRecognizer,
              otherPan.minimumNumberOfTouches <= 1 else { return false }
        let galleryPage = DYGalleryPageState.activePage(inside: pageContainer)
        let effectiveEdgeWidth: CGFloat? = if let galleryPage, galleryPage > 0 {
            min(edgeWidth ?? DYEdgeBackStrip.stripWidth, DYEdgeBackStrip.stripWidth)
        } else {
            edgeWidth
        }
        var touchX: CGFloat? = nil
        if let refView = view {
            let touchPt: CGPoint? = if g.numberOfTouches == 1 { g.location(in: refView) }
            else if otherPan.numberOfTouches == 1 { otherPan.location(in: refView) }
            else { nil }
            if let touchPt {
                touchX = touchPt.x
                if let effectiveEdgeWidth, touchPt.x > effectiveEdgeWidth { return false }
                if bottomExcludeHeight > 0, touchPt.y > refView.bounds.height - bottomExcludeHeight { return false }
            }
        }
        let inLeftEdge = touchX.map { $0 <= DYEdgeBackStrip.stripWidth } ?? (effectiveEdgeWidth != nil)
        if let galleryPage {
            // 图集第 1 张整屏右滑直接返回；第 2 张及以后仅左缘 32pt 内右滑返回，画面主体右滑留给翻上一张图。
            return galleryPage == 0 || inLeftEdge
        }
        if !inLeftEdge,
           let sv = other.view as? UIScrollView,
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
            guard enabled, !DYVideoZoomState.isZoomed,
                  let pg = g as? UIPanGestureRecognizer, pg.numberOfTouches == 1,
                  let v = pg.view else { return false }
            if let host, DYSlideBackOverlayGuard.isBlocked(inside: host) { return false }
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
            other is UITapGestureRecognizer
        }

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            guard enabled, let host,
                  !DYVideoZoomState.isZoomed,
                  !DYSlideBackOverlayGuard.isBlocked(inside: host),
                  let otherPan = other as? UIPanGestureRecognizer,
                  otherPan.minimumNumberOfTouches <= 1 else { return false }
            var touchX: CGFloat? = nil
            if let edgeWidth {
                touchX = if g.numberOfTouches == 1 { g.location(in: host).x }
                else if otherPan.numberOfTouches == 1 { otherPan.location(in: host).x }
                else { nil }
                // 预查询时 numberOfTouches 可能尚未落位（touchX == nil），此时放行依赖，
                // 真正移动 1 帧后 gestureRecognizerShouldBegin 会立刻对 edgeWidth 外返回 false。
                if let touchX, touchX > edgeWidth { return false }
            }
            // 左缘返回手势优先于横向翻图（TabView / _UIQueuingScrollView），避免图集锁死左缘返回
            let inLeftEdge = edgeWidth != nil || (touchX.map { $0 <= DYEdgeBackStrip.stripWidth } ?? false)
            if inLeftEdge { return true }
            if let galleryPage = DYGalleryPageState.activePage(inside: host) {
                return galleryPage == 0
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
