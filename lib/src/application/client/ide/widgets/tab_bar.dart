import 'package:omnytui/omnytui.dart'
    show Palette, Rect, ScreenBuffer, TabStrip;

import '../model/editor_tab.dart';

/// Paints the row of open-file tabs above the editor. The active tab is
/// highlighted; a modified buffer shows a `●` dot. Tabs scroll horizontally so
/// the active one stays visible when there are more tabs than fit.
///
/// The layout and scrolling are omnytui's [TabStrip]; this adapter turns
/// [EditorTab]s into labels and draws the empty-state hint.
class TabBar {
  /// Renders [tabs] into the single-row [rect], marking [active] and scrolling
  /// so the active tab is visible.
  static void render(
    ScreenBuffer buf,
    Rect rect, {
    required List<EditorTab> tabs,
    required int active,
  }) {
    if (tabs.isEmpty) {
      buf.fillRect(rect.left, rect.top, rect.width, 1, ' ', Palette.tabBarBg);
      buf.drawText(
        rect.left + 1,
        rect.top,
        'no files open — Tab to focus the tree, Enter to open',
        Palette.tabBarBg,
        maxWidth: rect.width - 2,
      );
      return;
    }
    TabStrip.render(
      buf,
      rect,
      labels: [for (final t in tabs) _label(t)],
      active: active,
      activeStyle: Palette.tabActive,
      inactiveStyle: Palette.tabInactive,
      background: Palette.tabBarBg,
    );
  }

  /// The index of the tab drawn at screen column [x] of the bar in [rect]
  /// (laid out exactly as [render] does), or `null` past the last label.
  static int? tabAt(
    Rect rect, {
    required List<EditorTab> tabs,
    required int active,
    required int x,
  }) => TabStrip.tabAt(
    rect,
    labels: [for (final t in tabs) _label(t)],
    active: active,
    x: x,
  );

  static String _label(EditorTab t) {
    final name = _basename(t.path);
    final dirty = t.document.dirty ? '●' : ' ';
    return ' $name $dirty ';
  }

  static String _basename(String path) {
    if (path.isEmpty) return 'untitled';
    final slash = path.lastIndexOf(RegExp(r'[/\\]'));
    return slash < 0 ? path : path.substring(slash + 1);
  }
}
