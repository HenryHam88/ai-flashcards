import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../app_state.dart';
import '../models.dart';
import '../theme/glass.dart';

/// 知识点卡片右上角、收藏星下面的「已学」勾选：轻触反馈 + 短促缩放，不会打开详情。
class KpLearnedToggle extends StatefulWidget {
  final KnowledgePoint kp;
  final VoidCallback? onChanged;
  final bool showLabel;
  const KpLearnedToggle({
    super.key,
    required this.kp,
    this.onChanged,
    this.showLabel = false,
  });

  @override
  State<KpLearnedToggle> createState() => _KpLearnedToggleState();
}

class _KpLearnedToggleState extends State<KpLearnedToggle> {
  bool bounce = false;

  Future<void> _toggle() async {
    tapFeedback();
    setState(() => bounce = true);
    await context.read<AppState>().setKpLearned(widget.kp, !widget.kp.learned);
    await Future<void>.delayed(const Duration(milliseconds: 140));
    if (mounted) setState(() => bounce = false);
    widget.onChanged?.call();
  }

  @override
  Widget build(BuildContext context) {
    final on = widget.kp.learned;
    final icon = AnimatedScale(
      scale: bounce ? 1.18 : 1,
      duration: const Duration(milliseconds: 140),
      curve: Curves.easeOutBack,
      child: Icon(
        on ? Icons.check_box_rounded : Icons.check_box_outline_blank_rounded,
        size: 22,
        color: on ? M.sageDark : M.sub,
      ),
    );
    return Tooltip(
      message: on ? '取消已学' : '标记已学',
      child: InkWell(
        onTap: _toggle,
        customBorder: const CircleBorder(),
        child: widget.showLabel
            ? Padding(
                padding: const EdgeInsets.all(2),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    icon,
                    const SizedBox(width: 4),
                    Text(
                      '已学',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: on ? M.sageDark : M.sub,
                      ),
                    ),
                  ],
                ),
              )
            : SizedBox(width: 40, height: 40, child: Center(child: icon)),
      ),
    );
  }
}

/// 细进度条：已学 / 总数。
class KpLearnedBar extends StatelessWidget {
  final int learned, total;
  final bool compact;
  final bool showLabel;
  const KpLearnedBar({
    super.key,
    required this.learned,
    required this.total,
    this.compact = false,
    this.showLabel = true,
  });

  @override
  Widget build(BuildContext context) {
    if (total <= 0) return const SizedBox();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (showLabel) ...[
          Text(
            '已学 $learned / $total',
            style: TextStyle(color: M.sub, fontSize: compact ? 11 : 12),
          ),
          SizedBox(height: compact ? 4 : 6),
        ],
        ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: LinearProgressIndicator(
            value: (learned / total).clamp(0.0, 1.0),
            minHeight: compact ? 4 : 5,
            color: M.sage,
            backgroundColor: M.glass.withValues(alpha: 0.6),
          ),
        ),
      ],
    );
  }
}
