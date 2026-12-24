#!/usr/bin/env python3
"""Static regression tests for author-profile video tap-to-pause flash/recreate fix:
1. DYHorizontalSlidePresenter uses direct UIKit `.overFullScreen` presentation via
   DYHorizontalSlideAnchor (no nested SwiftUI `.fullScreenCover` + `.presentationBackground(.clear)`),
   calls `notifyCover(true)` before constructing `DYInteractiveSlideHostController`, and handles
   self-healing retry if UIKit rejects a presentation.
2. DYUpstreamFeedScreen.immersiveOn and DYClassicFeedScreen.statusBarImmersive short-circuit
   `!overlayOpen` before reading `DYPlaybackVisibility.shared.paused`, avoiding background feed
   re-evaluation when tapping pause inside a cover player.
3. DYUpstreamFeedScreen mounts `.dyHorizontalSlideCover(item: $presentedAuthor` on `loadedFeed`
   rather than inside `feedArea`.
4. PlayerPage.togglePlay() sets `isPlaying = false` and `userPaused = true` before calling
   `seamAudio.pause()` / `p.pause()`.
"""

from pathlib import Path
import re

ROOT = Path(__file__).resolve().parent.parent
DOUDUO = ROOT / "DouDuo"


def read(name: str) -> str:
    return (DOUDUO / name).read_text(encoding="utf-8")


def test_direct_uikit_slide_presenter():
    edge = read("DYEdgeBack.swift")

    m = re.search(
        r"private struct DYHorizontalSlidePresenter<Item: Identifiable, Panel: View>: ViewModifier \{.*?\n\}",
        edge,
        re.S,
    )
    assert m, "DYHorizontalSlidePresenter not found"
    presenter_body = m.group(0)
    assert "DYHorizontalSlideAnchor(" in presenter_body
    assert ".fullScreenCover(" not in presenter_body, (
        "DYHorizontalSlidePresenter must not nest SwiftUI .fullScreenCover"
    )
    assert ".presentationBackground(.clear)" not in presenter_body, (
        "DYHorizontalSlidePresenter must not use .presentationBackground(.clear)"
    )

    present_m = re.search(
        r"private func presentNow\(_ target: Item, retryAttempt: Int = 0\) \{.*?\n        \}",
        edge,
        re.S,
    )
    assert present_m, "presentNow not found in DYHorizontalSlideAnchor.Coordinator"
    present_body = present_m.group(0)
    assert "vc.modalPresentationStyle = .overFullScreen" in present_body
    assert "presenter.present(vc, animated: false)" in present_body
    notify_idx = present_body.index("notifyCover(true)")
    init_idx = present_body.index("DYInteractiveSlideHostController<")
    assert notify_idx < init_idx, (
        "notifyCover(true) must run before constructing DYInteractiveSlideHostController "
        "so DDPlayback.coverDepth is incremented before child DYListPlayer captures coverLevel"
    )
    assert "vc.presentingViewController == nil" in present_body, (
        "presentNow should self-heal if UIKit drops a transient presentation"
    )
    print("PASS 1 direct UIKit .overFullScreen slide presenter + coverDepth ordering")


def test_feed_visibility_isolation_and_author_host():
    feed = read("DouyinFeedView.swift")

    imm_m = re.search(r"private var immersiveOn: Bool \{(.*?)\n    \}", feed, re.S)
    assert imm_m, "immersiveOn not found"
    imm_body = imm_m.group(1)
    assert imm_body.index("!overlayOpen") < imm_body.index("DYPlaybackVisibility.shared.paused"), (
        "immersiveOn must short-circuit !overlayOpen before subscribing to DYPlaybackVisibility.shared.paused"
    )

    classic_m = re.search(r"private var statusBarImmersive: Bool \{(.*?)\n    \}", feed, re.S)
    assert classic_m, "statusBarImmersive not found"
    classic_body = classic_m.group(1)
    assert classic_body.index("!overlayOpen") < classic_body.index("DYPlaybackVisibility.shared.paused"), (
        "statusBarImmersive must short-circuit !overlayOpen before subscribing to DYPlaybackVisibility.shared.paused"
    )

    loaded_m = re.search(r"private var loadedFeed: some View \{(.*?)\n    \}", feed, re.S)
    assert loaded_m, "loadedFeed not found"
    assert ".dyHorizontalSlideCover(item: $presentedAuthor" in loaded_m.group(1), (
        "Author slide cover must be mounted on loadedFeed"
    )

    feed_area_m = re.search(r"private var feedArea: some View \{(.*?)\n    \}", feed, re.S)
    assert feed_area_m, "feedArea not found"
    assert ".dyHorizontalSlideCover(item: $presentedAuthor" not in feed_area_m.group(1), (
        "Author slide cover must not remain inside feedArea"
    )
    print("PASS 2 hidden-feed visibility short-circuit + loadedFeed author cover mount")


def test_toggle_play_state_ordering():
    player = read("ShortVideoPlayer.swift")
    m = re.search(r"private func togglePlay\(\) \{.*?\n    \}", player, re.S)
    assert m, "togglePlay not found"
    body = m.group(0)
    start = body.index("if isPlaying || p.rate != 0")
    pause_branch = body[start:body.index("} else {", start)]
    assert pause_branch.index("isPlaying = false") < pause_branch.index("p.pause()")
    assert pause_branch.index("userPaused = true") < pause_branch.index("p.pause()")
    print("PASS 3 PlayerPage.togglePlay writes paused state before pausing AVPlayer")


if __name__ == "__main__":
    test_direct_uikit_slide_presenter()
    test_feed_visibility_isolation_and_author_host()
    test_toggle_play_state_ordering()
    print("OK: nested slide cover tap-to-pause static checks passed")
