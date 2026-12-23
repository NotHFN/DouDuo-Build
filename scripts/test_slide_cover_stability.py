#!/usr/bin/env python3
"""滑退容器环境透传、嵌套遮罩暂停、容器作用域手势护栏与 DYGrid 可见性零重绘回归校验。"""
from pathlib import Path
import re

ROOT = Path(__file__).resolve().parents[1]
EDGE = (ROOT / "DouDuo/DYEdgeBack.swift").read_text(encoding="utf-8")
PLAYER = (ROOT / "DouDuo/ShortVideoPlayer.swift").read_text(encoding="utf-8")
EXTRAS = (ROOT / "DouDuo/DouyinExtras.swift").read_text(encoding="utf-8")

# 1. Nested owned cover pauses newly covered players while inactive without extra-stopping level 0.
assert "func pauseNewlyCoveredPlayers(previousDepth: Int, newDepth: Int)" in PLAYER
assert "level > 0 && level >= previousDepth && level < newDepth" in PLAYER
assert "pauseNewlyCoveredPlayers(previousDepth: previousDepth, newDepth: coverDepth)" in PLAYER
print("PASS 1 nested owned cover pauses newly covered coverLevel players cleanly")

# 2. Slide host forwards theme + Duo hinge environment via @Observable box (never copying dismiss).
assert "private final class DYSlideEnvironmentBox" in EDGE
for env_key in (
    "\\.appTheme",
    "\\.ddScale",
    "\\.dyHingeClosed",
    "\\.dyStacksLandscapeComments",
    "\\.dyDuoLandscapeWindow",
    "\\.dyOpenLiveRoom",
):
    assert re.search(env_key, EDGE), f"missing forwarded environment {env_key}"
assert "DYSlideEnvironmentWrapper" in EDGE
assert "syncEnvironment(" in EDGE
print("PASS 2 slide cover forwards live theme and Duo hinge environment into UIHostingController")

# 3. Player interaction guard is container-scoped (no global DYPlayerInteractionGuard) + resets on interrupt.
assert "DYPlayerInteractionGuard" not in EDGE
assert "DYPlayerInteractionGuard" not in PLAYER
assert "DYSlideBackBlockReporter(owner: playbackID, blocked: isActive && (rateBoost || seeking))" in PLAYER
assert "private func cancelSeeking()" in PLAYER
resign_idx = PLAYER.index("UIApplication.willResignActiveNotification")
resign_block = PLAYER[resign_idx:resign_idx + 240]
assert "cancelSeeking()" in resign_block and "handleLongPress(false)" in resign_block
print("PASS 3 container-scoped player interaction guard with system-interrupt cleanup")

# 4. DYGrid avoids @State visibleIDs invalidation while scrolling.
grid = EXTRAS[EXTRAS.index("struct DYGrid: View {"):EXTRAS.index("private final class DYGridVisibilityTracker")]
assert "@State private var visibleIDs" not in grid, "visibleIDs must not live in @State (re-renders on every scroll row)"
assert "@State private var focusVisible = false" in grid
assert "@State private var visibility = DYGridVisibilityTracker()" in grid
assert ".onChange(of: focusID, initial: true)" in grid
print("PASS 4 DYGrid uses non-reactive visibility tracker + single focusVisible state")

# 5. DYListPlayer accessibility escape + settings sheet cover ownership.
lp = EXTRAS[EXTRAS.index("struct DYListPlayer: View {"):EXTRAS.index("struct DYSearchScreen: View {")]
assert ".accessibilityAction(.escape) { closePlayer() }" in lp
assert "beginOwnedCover(settingsCoverID)" in lp and "endOwnedCover(settingsCoverID)" in lp
print("PASS 5 DYListPlayer accessibility escape and owned settings cover")
