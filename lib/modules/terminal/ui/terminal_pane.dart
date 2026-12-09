import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pasteboard/pasteboard.dart';
import 'package:provider/provider.dart';
import 'package:xterm/xterm.dart';

import '../../../ui_kit/file_drop_target.dart';
import '../../../app/nav_controller.dart';
import '../../../app/theme/app_palette.dart';
import '../../../l10n/app_localizations.dart';
import '../../../utils/ui_utils.dart';
import '../../settings/settings_controller.dart';
import '../../workspace/workspace_controller.dart';
import '../../workspace/workspace_tab.dart';
import '../terminal_session.dart';
import 'terminal_themes.dart';
import 'upload_helper.dart';
import '../../../ui_kit/app_menu.dart';

/// 终端面板：xterm 视图 + 拖拽上传 + 右键菜单（复制 / 粘贴：文本输入、文件上传）
/// + 快捷键复制粘贴 + 连接状态遮罩
class TerminalPane extends StatefulWidget {
  const TerminalPane({super.key, required this.session, this.autofocus = true});

  final TerminalSession session;
  final bool autofocus;

  @override
  State<TerminalPane> createState() => _TerminalPaneState();
}

class _TerminalPaneState extends State<TerminalPane> {
  final _focus = FocusNode();
  bool _dragging = false;
  Timer? _copyDebounce;
  NavController? _nav;
  WorkspaceController? _workspace;
  bool _visible = false;

  TerminalSession get s => widget.session;

  bool get _isApple => defaultTargetPlatform == TargetPlatform.macOS;

  /// 完成从起点标记到 [endOffset] 的选区、复制并清除起点
  Future<void> _copyRangeTo(CellOffset endOffset) async {
    final text = s.selectFromMarkTo(endOffset);
    if (text == null || text.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: text));
    s.clearMarkStart();
    if (!mounted) return;
    UiUtils.toast(context.tr('common.copied'));
  }

  /// 将终端局部点击坐标换算为缓冲区行列坐标（包含向上回滚行偏移）
  CellOffset _pointerToCellOffset(Offset localPos, Size size) {
    final cols = s.terminal.viewWidth > 0 ? s.terminal.viewWidth : 80;
    final rows = s.terminal.viewHeight > 0 ? s.terminal.viewHeight : 24;
    final cellW = size.width / cols;
    final cellH = size.height / rows;

    final col = (localPos.dx / cellW).floor().clamp(0, cols - 1);
    final visibleRow = (localPos.dy / cellH).floor().clamp(0, rows - 1);

    final scrollBack = s.terminal.buffer.scrollOffset;
    final absRow =
        (scrollBack + visibleRow).clamp(0, s.terminal.buffer.lines.length - 1);
    return CellOffset(col, absRow);
  }

  @override
  void initState() {
    super.initState();
    s.controller.addListener(_onSelectionChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final nav = context.read<NavController>();
    final ws = context.read<WorkspaceController>();
    if (nav != _nav || ws != _workspace) {
      _nav?.removeListener(_onVisibilityChanged);
      _workspace?.removeListener(_onVisibilityChanged);
      _nav = nav..addListener(_onVisibilityChanged);
      _workspace = ws..addListener(_onVisibilityChanged);
      _visible = _isVisible();
    }
  }

  /// 本终端当前是否对用户可见且处于激活状态（工作区页 + 当前标签）
  bool _isVisible() => _nav?.page == AppPage.sessions && _workspace?.active == s;

  /// 从其他页面 / 其他标签切回本终端时，把键盘焦点还给终端；
  /// 只在“不可见 → 可见”时触发，避免抢走 AI 输入框等其他控件的焦点
  void _onVisibilityChanged() {
    final v = _isVisible();
    if (v && !_visible) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _isVisible()) _focus.requestFocus();
      });
    }
    _visible = v;
  }

  @override
  void didUpdateWidget(covariant TerminalPane old) {
    super.didUpdateWidget(old);
    if (old.session != widget.session) {
      old.session.controller.removeListener(_onSelectionChanged);
      widget.session.controller.addListener(_onSelectionChanged);
    }
  }
