import 'package:flutter/material.dart';
import 'app_colors.dart';

class GlassToolCard extends StatelessWidget {
  final Widget child;
  final VoidCallback onTap;
  final EdgeInsetsGeometry padding;
  final BorderRadius borderRadius;
  final Color? borderColor;

  const GlassToolCard({
    super.key,
    required this.child,
    required this.onTap,
    this.padding = const EdgeInsets.all(14),
    this.borderRadius = const BorderRadius.all(Radius.circular(16)),
    this.borderColor,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      borderRadius: borderRadius,
      child: InkWell(
        borderRadius: borderRadius,
        onTap: onTap,
        splashColor: Colors.white.withOpacity(0.9),
        highlightColor: Colors.white.withOpacity(0.65),
        child: Container(
          padding: padding,
          decoration: BoxDecoration(
            color: Colors.transparent,
            borderRadius: borderRadius,
            border: Border.all(
                color: borderColor ?? AppColors.cardBorder, width: 1.2),
          ),
          child: child,
        ),
      ),
    );
  }
}

class CompletionBar extends StatelessWidget {
  final int completedCount;
  final String doneLabel;
  const CompletionBar({
    super.key,
    required this.completedCount,
    this.doneLabel = 'completed',
  });

  bool get _isDone => completedCount > 0;

  @override
  Widget build(BuildContext context) {
    final color = _isDone ? AppColors.riskLow : AppColors.textLight;
    return Container(
      width: double.infinity,
      height: 28,
      alignment: Alignment.center,
      margin: const EdgeInsets.only(top: 10),
      decoration: BoxDecoration(
        color: color.withOpacity(_isDone ? 0.14 : 0.10),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        _isDone ? '$completedCount $doneLabel' : 'Not done yet',
        style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: color),
      ),
    );
  }
}

class StatusPip extends StatelessWidget {
  final bool done;
  const StatusPip({super.key, required this.done});

  @override
  Widget build(BuildContext context) {
    if (done) {
      return const Icon(Icons.check_circle, size: 18, color: AppColors.riskLow);
    }
    return Container(
      width: 10,
      height: 10,
      decoration: const BoxDecoration(color: Colors.orange, shape: BoxShape.circle),
    );
  }
}

class DashboardToolCard extends StatelessWidget {
  final IconData icon;
  final Color iconColor;
  final String title, subtitle;
  final bool done;
  final int completedCount;
  final String doneLabel;
  final VoidCallback onTap;

  const DashboardToolCard({
    super.key,
    required this.icon,
    required this.iconColor,
    required this.title,
    required this.subtitle,
    required this.done,
    required this.completedCount,
    required this.onTap,
    this.doneLabel = 'completed',
  });

  @override
  Widget build(BuildContext context) {
    return GlassToolCard(
      onTap: onTap,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(icon, color: iconColor, size: 22),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700,
                  color: AppColors.textDark)),
              const SizedBox(height: 2),
              Text(subtitle, style: TextStyle(fontSize: 12, color: AppColors.textMedium)),
            ]),
          ),
          StatusPip(done: done),
          const SizedBox(width: 6),
          Icon(Icons.chevron_right, size: 18, color: AppColors.textMedium),
        ]),
        CompletionBar(completedCount: completedCount, doneLabel: doneLabel),
      ]),
    );
  }
}

// ── Compact group header for dashboard task-list ──────────────────────────────
class ToolGroupHeader extends StatelessWidget {
  final String label;
  const ToolGroupHeader({super.key, required this.label});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 18, bottom: 6),
      child: Text(
        label.toUpperCase(),
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w700,
          letterSpacing: 1.0,
          color: AppColors.textMedium,
        ),
      ),
    );
  }
}

// ── Compact single-line tool row for dashboard task-list ──────────────────────
class ToolStatusRow extends StatelessWidget {
  final IconData icon;
  final Color iconColor;
  final String label;
  final String? subtitle;
  final bool done;
  final VoidCallback onTap;
  final String? status;

  const ToolStatusRow({
    super.key,
    required this.icon,
    required this.iconColor,
    required this.label,
    required this.done,
    required this.onTap,
    this.subtitle,
    this.status,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
          decoration: BoxDecoration(
            border: Border(
              bottom: BorderSide(color: AppColors.cardBorder.withOpacity(0.5), width: 0.5),
            ),
          ),
          child: Row(children: [
            Container(
              width: 30, height: 30,
              decoration: BoxDecoration(
                color: iconColor.withOpacity(0.12),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Icon(icon, color: iconColor, size: 16),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: AppColors.textDark,
                    ),
                  ),
                  if (subtitle != null && subtitle!.isNotEmpty) ...[
                    const SizedBox(height: 1),
                    Text(
                      subtitle!,
                      style: TextStyle(
                        fontSize: 12,
                        color: AppColors.textMedium,
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                  if (status != null) ...[
                    const SizedBox(height: 5),
                    Row(children: [
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                        decoration: BoxDecoration(
                          color: (done ? AppColors.riskLow : Colors.orange).withOpacity(0.14),
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: Text(
                          done ? 'Done' : 'Due',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w800,
                            color: done ? AppColors.riskLow : Colors.deepOrange,
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Icon(Icons.timer_outlined, size: 13, color: AppColors.textMedium),
                      const SizedBox(width: 3),
                      Flexible(
                        child: Text(
                          status!.replaceFirst(RegExp(r'^(Done|Due)( · )?'), ''),
                          style: TextStyle(fontSize: 11.5, color: AppColors.textMedium, fontWeight: FontWeight.w600),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ]),
                  ],
                ],
              ),
            ),
            if (done)
              const Icon(Icons.check_circle, size: 18, color: AppColors.riskLow)
            else
              Container(
                width: 8, height: 8,
                decoration: const BoxDecoration(
                  color: Colors.orange,
                  shape: BoxShape.circle,
                ),
              ),
            const SizedBox(width: 8),
            Icon(Icons.chevron_right, size: 16, color: AppColors.textMedium),
          ]),
        ),
      ),
    );
  }
}
