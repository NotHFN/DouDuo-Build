#!/usr/bin/env python3
"""Static regression tests for:
1. Author profile '作品 / 喜欢' sticky tabs, privacy handling, and likes playback author routing.
2. Tap-to-pause reliability in standalone / author-profile videos (compact non-fullscreen overlays,
   slide-back pan simultaneous tap allowance, non-cancelling tap gesture, DYListPlayer scroll-idle
   activation + audio floor commit, and PlayerPage.togglePlay hardening).
"""

from pathlib import Path
import re

ROOT = Path(__file__).resolve().parent.parent
DOUDUO = ROOT / "DouDuo"


def read(name: str) -> str:
    return (DOUDUO / name).read_text(encoding="utf-8")


def test_author_profile_likes_tab():
    extras = read("DouyinExtras.swift")
    bridge = read("DouyinBridge+More.swift")

    # 1. DYUser & umap expose showFavoriteList and favoritingCount
    user_match = re.search(r"struct DYUser: Decodable, Equatable \{.*?\n\}", extras, re.S)
    assert user_match, "DYUser struct not found"
    user_body = user_match.group(0)
    assert "var showFavoriteList: Bool? = nil" in user_body, "DYUser missing showFavoriteList"
    assert "var favoritingCount: Int? = nil" in user_body, "DYUser missing favoritingCount"

    umap_match = re.search(r"const umap = u =>.*?;", extras, re.S)
    assert umap_match, "umap JS mapper not found"
    umap_body = umap_match.group(0)
    assert "showFavoriteList: typeof u.show_favorite_list === 'boolean'" in umap_body
    assert "favoritingCount: typeof u.favoriting_count === 'number'" in umap_body

    # 2. DouyinBridge.userLikes + authorLikeJS
    assert "struct DYAuthorLikesPage" in bridge, "DYAuthorLikesPage missing"
    assert "func userLikes(_ sec: String, cursor: String) async throws -> DYAuthorLikesPage" in bridge
    assert "private static let authorLikeJS" in bridge
    assert "/aweme/v1/web/aweme/favorite/?" in bridge
    assert "isPrivate: true" in bridge, "userLikes must detect hidden/private favorite lists"

    # 3. DYGrid supports custom emptyText & emptyIcon
    assert 'var emptyText: String = "这里还没有内容"' in extras
    assert "var emptyIcon: String? = nil" in extras

    # 4. DYAuthorScreen sticky tabs, privacy state, lazy loading, and likes playback opens original author
    author_match = re.search(
        r"private enum DYAuthorTab:.*?private struct DYAuthorPlay: Identifiable \{.*?\}",
        extras,
        re.S,
    )
    assert author_match, "DYAuthorScreen block not found"
    author_body = author_match.group(0)
    assert 'case works, likes' in author_body
    assert 'pinnedHeader: AnyView(authorTabHeader)' in author_body
    assert '"douyin.author.tab.\\(t.rawValue)"' in author_body
    assert '"对方已隐藏喜欢列表"' in author_body
    assert '"lock.fill"' in author_body
    assert 'presentsAuthor: p.tab == .likes' in author_body
    assert '.environment(\\.dyRightEdgeOpensAuthor, p.tab == .likes)' in author_body
    assert 'p.tab == .works ? await loadPosts() : await loadLikes()' in author_body
    assert 'let tab: DYAuthorTab' in author_body


def test_standalone_tap_to_pause_fixes():
    feed = read("DouyinFeedView.swift")
    edge = read("DYEdgeBack.swift")
    gesture = read("PlayerGestureView.swift")
    player = read("ShortVideoPlayer.swift")
    extras = read("DouyinExtras.swift")

    # 1. conceptStandalone overlays must not mount a full-screen GeometryReader + ZStack over PlayerGestureView
    assert "private func conceptStandaloneRail(" not in feed, (
        "Legacy full-screen conceptStandaloneRail GeometryReader overlay must stay removed"
    )
    assert "conceptStandaloneSideColumn(fg)" in feed
    assert "conceptStandaloneCornerDock(fg)" in feed
    assert "conceptStandaloneLandscapeBackButton(fg, onBack: onBack)" in feed

    dock_match = re.search(
        r"private func conceptStandalonePortraitDock\(.*?\n    \}",
        feed,
        re.S,
    )
    assert dock_match, "conceptStandalonePortraitDock not found"
    assert "maxWidth: .infinity, maxHeight: .infinity" not in dock_match.group(0), (
        "conceptStandalonePortraitDock must remain tightly sized to the corner dock"
    )

    # 2. Slide-back UIPanGestureRecognizers allow simultaneous UITapGestureRecognizer
    sim_matches = re.findall(
        r"func gestureRecognizer\(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer\) -> Bool \{.*?\}",
        edge,
        re.S,
    )
    assert len(sim_matches) >= 2, "Expected simultaneous delegate methods in DYEdgeBack.swift"
    for body in sim_matches:
        assert "other is UITapGestureRecognizer" in body, (
            "Slide-back pan gesture must allow simultaneous UITapGestureRecognizer"
        )

    # 3. PlayerGestureView single tap does not cancel touches in view
    assert "single.cancelsTouchesInView = false" in gesture

    # 4. DYListPlayer keeps scrollPos, audio floor, and activation in sync
    list_match = re.search(r"struct DYListPlayer: View \{.*?\n    private func requireConnection", extras, re.S)
    assert list_match, "DYListPlayer body not found"
    list_body = list_match.group(0)
    assert "_scrollPos = State(initialValue: playback.currentID)" in list_body
    assert 'DDAudioFloor.commit(playback.items[i].id, via: "list-appear")' in list_body
    assert 'DDAudioFloor.commit(playback.items[i].id, via: "list-current")' in list_body
    assert "NotificationCenter.default.publisher(for: .dyRequestActivateVideo)" in list_body
    assert ".onScrollPhaseChange" in list_body

    # 5. PlayerPage.togglePlay hardens state sync and explicitly pauses AVPlayer
    toggle_match = re.search(r"private func togglePlay\(\) \{.*?\n    \}", player, re.S)
    assert toggle_match, "PlayerPage.togglePlay not found"
    toggle_body = toggle_match.group(0)
    assert "if !playbackIsActive && isActive { playbackIsActive = true }" in toggle_body
    assert ".dyRequestActivateVideo" in toggle_body
    assert "if isPlaying || p.rate != 0" in toggle_body
    assert "p.pause()" in toggle_body


if __name__ == "__main__":
    test_author_profile_likes_tab()
    test_standalone_tap_to_pause_fixes()
    print("OK: author likes tab & standalone tap-to-pause static checks passed")
