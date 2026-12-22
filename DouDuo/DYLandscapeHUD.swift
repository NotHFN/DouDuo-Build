import SwiftUI
import UIKit

extension Notification.Name {
    /// 横屏全屏中央播放/暂停按钮请求切换当前活跃视频的播放状态（userInfo: ["id": String]）
    static let dyTogglePlay = Notification.Name("douduo.togglePlay")
}

/// 直板机横屏全屏控制层状态：默认沉浸隐藏，单击屏幕唤出/收起，4 秒无操作自动隐藏，暂停或拖动进度时常驻。
@MainActor
@Observable
final class DYLandscapeHUDState {
    static let shared = DYLandscapeHUDState()

    var controlsVisible = false
    var screenLocked = false
    var lockHintVisible = false
    var seeking = false

    private var hideTask: Task<Void, Never>?
    private var lockHintTask: Task<Void, Never>?

    func handleScreenTap(paused: Bool) {
        if screenLocked {
            flashLockHint()
            return
        }
        if controlsVisible {
            hideControls()
        } else {
            showControls(paused: paused)
        }
    }

    func showControls(paused: Bool) {
        hideTask?.cancel()
        hideTask = nil
        withAnimation(.easeOut(duration: 0.18)) {
            controlsVisible = true
        }
        if !paused { scheduleAutoHide() }
    }

    func hideControls() {
        hideTask?.cancel()
        hideTask = nil
        guard controlsVisible else { return }
        withAnimation(.easeOut(duration: 0.18)) {
            controlsVisible = false
        }
    }

    func bumpAutoHide(paused: Bool) {
        guard controlsVisible, !screenLocked else { return }
        hideTask?.cancel()
        hideTask = nil
        if !paused { scheduleAutoHide() }
    }

    func pauseAutoHide() {
        hideTask?.cancel()
        hideTask = nil
    }

    func lockScreen() {
        hideTask?.cancel()
        hideTask = nil
        withAnimation(.easeOut(duration: 0.18)) {
            screenLocked = true
            controlsVisible = false
            lockHintVisible = true
        }
        scheduleLockHintHide(seconds: 2.2)
    }

    func unlockScreen(paused: Bool) {
        lockHintTask?.cancel()
        lockHintTask = nil
        withAnimation(.easeOut(duration: 0.18)) {
            screenLocked = false
            lockHintVisible = false
            controlsVisible = true
        }
        if !paused { scheduleAutoHide() }
    }

    func flashLockHint() {
        withAnimation(.easeOut(duration: 0.18)) {
            lockHintVisible.toggle()
        }
        if lockHintVisible {
            scheduleLockHintHide(seconds: 2.8)
        } else {
            lockHintTask?.cancel()
            lockHintTask = nil
        }
    }

    /// 切到下一条视频或切回竖屏时重置为纯净沉浸态
    func reset() {
        hideTask?.cancel(); hideTask = nil
        lockHintTask?.cancel(); lockHintTask = nil
        controlsVisible = false
        screenLocked = false
        lockHintVisible = false
        seeking = false
    }

    private func scheduleAutoHide() {
        hideTask?.cancel()
        hideTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(4)) } catch { return }
            guard let self, !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.22)) {
                self.controlsVisible = false
            }
        }
    }

    private func scheduleLockHintHide(seconds: Double) {
        lockHintTask?.cancel()
        lockHintTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(Int(seconds * 1000))) } catch { return }
            guard let self, !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.22)) {
                self.lockHintVisible = false
            }
        }
    }
}

/// 官方抖音风格直板机横屏全屏控制层：
/// - 播放中默认完全沉浸（0 按钮遮挡，只留视频 + 弹幕）；
/// - 单击屏幕淡入/淡出控制层（顶部返回/标题/作者/转发，右侧锁屏/静音，中央播放/暂停，底部横排赞/评/藏/发弹幕/倍速/更多）；
/// - 锁屏防误触开启后拦截全屏误滑误触，轻点仅闪显解锁按钮。
struct DYLandscapePlayerOverlay: View {
    let item: DYAweme
    let isCurrent: Bool
    let liked: Bool
    let collected: Bool
    let followed: Bool
    let isVideo: Bool
    let showsDanmakuEntry: Bool
    let safeLeading: CGFloat
    let safeTrailing: CGFloat
    let onExitLandscape: () -> Void
    let onAuthor: () -> Void
    let onLike: () -> Void
    let onComments: () -> Void
    let onCollect: () -> Void
    let onShare: () -> Void
    let onShareFrame: (CGRect) -> Void
    let onOpenDanmaku: () -> Void
    let onDislike: (() -> Void)?
    let onOpenSettings: (() -> Void)?

    @AppStorage("douyin_muted_v1") private var muted = false
    @AppStorage("douyin_playback_rate_v1") private var playbackRate = 1.0
    @AppStorage("douyin_danmaku_v1") private var danmakuOn = true
    @AppStorage("douyin_bg_play_v1") private var bgPlay = false
    @AppStorage("douyin_autoplay_v1") private var autoNext = false
    @AppStorage(DYVideoFit.landscapePreferenceKey) private var landscapeFill = DYVideoFit.defaultLandscapeFill
    @AppStorage(DYOrientationLock.key) private var orientationLock = DYOrientationLock.auto.rawValue

    private var hud: DYLandscapeHUDState { DYLandscapeHUDState.shared }
    private var paused: Bool { DYPlaybackVisibility.shared.paused }
    private var showingFullHUD: Bool { !hud.screenLocked && !DYVideoZoomState.hidesChrome && (hud.controlsVisible || (isVideo && paused)) }

    private static let speedChoices: [Double] = [0.75, 1.0, 1.25, 1.5, 2.0]

    private var speedLabel: String {
        abs(playbackRate - 1.0) < 0.01 ? "倍速" : String(format: "%g×", playbackRate)
    }

    var body: some View {
        ZStack {
            if hud.screenLocked {
                // 锁屏防误触：吞掉屏幕主体一切误滑与误触，轻点仅闪显右侧解锁按钮
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { hud.flashLockHint() }
                    .gesture(DragGesture(minimumDistance: 0).onChanged { _ in }.onEnded { _ in })

                if hud.lockHintVisible {
                    HStack {
                        Spacer()
                        Button {
                            hud.unlockScreen(paused: paused)
                        } label: {
                            Image(systemName: "lock.fill")
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 40, height: 40)
                                .background(.black.opacity(0.5), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("解除锁屏")
                        .accessibilityIdentifier("douyin.landscape.unlockScreen")
                        .padding(.trailing, safeTrailing)
                    }
                    .transition(.opacity)
                }
            } else if showingFullHUD {
                scrims
                VStack(spacing: 0) {
                    topBar
                    Spacer(minLength: 0)
                    bottomBar
                }
                .padding(.leading, safeLeading)
                .padding(.trailing, safeTrailing)
                .padding(.top, 10)
                .padding(.bottom, 10)

                if isVideo && !hud.seeking {
                    centerPlayButton
                }
                rightRail
                    .padding(.trailing, safeTrailing)
            }
        }
        .animation(.easeOut(duration: 0.18), value: showingFullHUD)
        .animation(.easeOut(duration: 0.18), value: hud.screenLocked)
        .animation(.easeOut(duration: 0.18), value: hud.lockHintVisible)
        .onChange(of: paused) { _, isPaused in
            guard isCurrent, !hud.screenLocked else { return }
            if isPaused {
                hud.pauseAutoHide()
            } else if hud.controlsVisible {
                hud.bumpAutoHide(paused: false)
            }
        }
    }

    private var scrims: some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [.black.opacity(0.58), .clear], startPoint: .top, endPoint: .bottom)
                .frame(height: 92)
            Spacer(minLength: 0)
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0),
                    .init(color: .black.opacity(0.16), location: 0.48),
                    .init(color: .black.opacity(0.58), location: 1.0),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 112)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }

    private var topBar: some View {
        HStack(alignment: .top, spacing: 10) {
            Button {
                hud.reset()
                onExitLandscape()
            } label: {
                Image(systemName: "chevron.backward")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("退出横屏")
            .accessibilityIdentifier("douyin.landscape.back")

            VStack(alignment: .leading, spacing: 5) {
                if !item.desc.isEmpty {
                    Text(item.desc)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Button {
                    hud.hideControls()
                    onAuthor()
                } label: {
                    HStack(spacing: 6) {
                        CachedAsyncImage(url: item.author.avatar.flatMap(URL.init(string:))) { img in
                            img.resizable().scaledToFill()
                        } placeholder: { Color.white.opacity(0.2) }
                        .frame(width: 24, height: 24)
                        .clipShape(Circle())
                        .overlay(Circle().stroke(.white.opacity(0.85), lineWidth: 0.8))

                        Text(item.author.name)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.white.opacity(0.92))
                            .lineLimit(1)

                        DYAuthorFollowMark(followed: followed)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("douyin.landscape.author")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 2)

            Button {
                hud.bumpAutoHide(paused: paused)
                onShare()
            } label: {
                Image(systemName: "arrowshape.turn.up.right")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 34)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { onShareFrame($0) }
            .accessibilityLabel("转发")
            .accessibilityIdentifier("douyin.landscape.share")
        }
        .themeShadow(.mediaLabel)
    }

    private var centerPlayButton: some View {
        Button {
            let willPause = !paused
            NotificationCenter.default.post(name: .dyTogglePlay, object: nil, userInfo: ["id": item.id])
            if willPause {
                hud.pauseAutoHide()
            } else {
                hud.bumpAutoHide(paused: false)
            }
        } label: {
            Image(systemName: paused ? "play.fill" : "pause.fill")
                .font(.system(size: 28, weight: .semibold))
                .foregroundStyle(.white.opacity(0.95))
                .offset(x: paused ? 2 : 0)
                .frame(width: 58, height: 58)
                .background(.black.opacity(0.42), in: Circle())
        }
        .buttonStyle(.plain)
        .themeShadow(.mediaLabel)
        .accessibilityLabel(paused ? "播放" : "暂停")
        .accessibilityIdentifier("douyin.landscape.playPause")
    }

    private var rightRail: some View {
        HStack {
            Spacer()
            VStack(spacing: 14) {
                Button {
                    hud.lockScreen()
                } label: {
                    Image(systemName: "lock.open")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 38, height: 38)
                        .background(.black.opacity(0.42), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("锁定屏幕")
                .accessibilityIdentifier("douyin.landscape.lockScreen")

                Button {
                    muted.toggle()
                    hud.bumpAutoHide(paused: paused)
                } label: {
                    Image(systemName: muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(muted ? .white.opacity(0.65) : .white)
                        .frame(width: 38, height: 38)
                        .background(.black.opacity(0.42), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(muted ? "取消静音" : "静音")
                .accessibilityIdentifier("douyin.landscape.mute")
            }
        }
    }

    private var bottomBar: some View {
        HStack(spacing: 16) {
            Button {
                onLike()
                hud.bumpAutoHide(paused: paused)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "heart.fill")
                        .font(.system(size: 17))
                        .foregroundStyle(liked ? Color.red : .white)
                    Text(DYFormat.count(item.stats.digg + (liked ? 1 : 0)))
                        .font(.system(size: 12, weight: .semibold)).monospacedDigit()
                        .foregroundStyle(.white.opacity(0.92))
                }
                .frame(height: 34)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("douyin.landscape.like")

            Button {
                hud.hideControls()
                onComments()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "ellipsis.bubble.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(.white)
                    Text(DYFormat.count(item.stats.comment))
                        .font(.system(size: 12, weight: .semibold)).monospacedDigit()
                        .foregroundStyle(.white.opacity(0.92))
                }
                .frame(height: 34)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("douyin.landscape.comments")

            Button {
                onCollect()
                hud.bumpAutoHide(paused: paused)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "star.fill")
                        .font(.system(size: 17))
                        .foregroundStyle(collected ? Color.yellow : .white)
                    Text(DYFormat.count(item.stats.collect + (collected ? 1 : 0)))
                        .font(.system(size: 12, weight: .semibold)).monospacedDigit()
                        .foregroundStyle(.white.opacity(0.92))
                }
                .frame(height: 34)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("douyin.landscape.collect")

            if showsDanmakuEntry {
                Button {
                    hud.hideControls()
                    onOpenDanmaku()
                } label: {
                    HStack(spacing: 8) {
                        Text("弹")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.white.opacity(0.22), in: Capsule())
                        Text("发一条友好的弹幕吧")
                            .font(.system(size: 12))
                            .foregroundStyle(.white.opacity(0.72))
                            .lineLimit(1)
                    }
                    .padding(.leading, 6)
                    .padding(.trailing, 14)
                    .frame(height: 30)
                    .background(.white.opacity(0.16), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("douyin.landscape.danmaku")
            }

            Spacer(minLength: 8)

            if isVideo {
                Menu {
                    Picker("倍速", selection: Binding(
                        get: { playbackRate },
                        set: { r in
                            playbackRate = r
                            hud.bumpAutoHide(paused: paused)
                        }
                    )) {
                        ForEach(Self.speedChoices, id: \.self) { r in
                            Text(DYConceptMetrics.rateTitle(r)).tag(r)
                        }
                    }
                } label: {
                    Text(speedLabel)
                        .font(.system(size: 13, weight: .semibold)).monospacedDigit()
                        .foregroundStyle(abs(playbackRate - 1.0) >= 0.01 ? Color.yellow : .white)
                        .frame(height: 34)
                        .padding(.horizontal, 4)
                        .contentShape(Rectangle())
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .accessibilityIdentifier("douyin.landscape.speed")
            }

            Menu {
                Toggle(isOn: $landscapeFill) {
                    Label("铺满屏幕", systemImage: "arrow.up.left.and.arrow.down.right")
                }
                Toggle(isOn: $danmakuOn) {
                    Label("弹幕", systemImage: "captions.bubble")
                }
                Toggle(isOn: $bgPlay) {
                    Label("听书模式", systemImage: "headphones")
                }
                Toggle(isOn: $autoNext) {
                    Label("自动连播", systemImage: "play.square.stack")
                }
                let locked = orientationLock == DYOrientationLock.landscape.rawValue
                Button {
                    DYOrientationLock.set(locked ? .auto : .landscape)
                } label: {
                    Label(locked ? "解除横屏锁定" : "锁定横屏", systemImage: locked ? "lock.open" : "lock.rotation")
                }
                if let onDislike {
                    Divider()
                    Button(role: .destructive) {
                        hud.hideControls()
                        onDislike()
                    } label: {
                        Label("不感兴趣", systemImage: "hand.thumbsdown")
                    }
                }
                if let onOpenSettings {
                    Divider()
                    Button {
                        hud.hideControls()
                        onOpenSettings()
                    } label: {
                        Label("设置", systemImage: "gearshape")
                    }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 32, height: 34)
                    .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .accessibilityLabel("更多")
            .accessibilityIdentifier("douyin.landscape.more")
        }
        .themeShadow(.mediaLabel)
    }
}
