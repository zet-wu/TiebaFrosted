import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';

import 'common.dart';
import 'glyphs.dart';
import 'remote_image.dart';

/// 贴吧卡片（关注列表、搜索吧、他人关注的吧通用）。
///
/// 只有一种版式：头像在左，右边「吧名独占一行 + 等级徽章一行」。吧名自己占满
/// 一整行才装得下「某科学的超电磁炮吧」这种长名字，不会像单行版式那样被等级
/// 徽章挤断。等级徽章里带上该吧对这一级的称呼（[levelName]）。
///
/// [compact] 只把各项尺寸收小一号，供「进吧」的双排网格使用；两排与单排看到
/// 的是同一套排版。
class ForumCard extends StatelessWidget {
  const ForumCard({
    super.key,
    required this.name,
    this.avatar = '',
    this.subtitle = '',
    this.levelId = 0,
    this.levelName = '',
    this.isSigned = false,
    this.isPinned = false,
    this.compact = false,
    this.trailing,
    this.onTap,
    this.onLongPress,
  });

  final String name;
  final String avatar;
  final String subtitle;
  final int levelId;

  /// 该吧对这一级的称呼，例如「初级粉丝」；空着就只显示 `Lv.N`。
  final String levelName;
  final bool isSigned;
  final bool isPinned;
  final bool compact;
  final Widget? trailing;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  /// 等级徽章：今天签过的吧变灰并在末尾打勾，没签的仍用主题色。
  Widget _levelTag(BuildContext context) {
    final scheme = context.colorScheme;
    final title = levelName.trim();
    return FrostedTag(
      label: title.isEmpty ? 'Lv.$levelId' : 'Lv.$levelId $title',
      color: isSigned ? scheme.onSurfaceVariant : scheme.primary,
      icon: isSigned ? Glyphs.check : null,
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    final avatarSize = compact ? 28.0 : 44.0;
    final nameStyle = compact
        ? AppTextStyle.subheadline
        : AppTextStyle.headline;
    return FrostedCard(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 10 : 14,
        vertical: compact ? 9 : 12,
      ),
      onPressed: onTap,
      onLongPress: onLongPress,
      child: Row(
        children: [
          if (isPinned) ...[
            GlyphIcon(FrostedGlyphs.pin, size: 12, color: scheme.primary),
            SizedBox(width: compact ? 4 : 6),
          ],
          if (avatar.isNotEmpty) ...[
            RemoteImage(
              url: avatar,
              width: avatarSize,
              height: avatarSize,
              radius: compact ? AppCorner.sm : AppCorner.sm + 4,
              placeholderColor: scheme.surfaceContainerHighest,
            ),
            SizedBox(width: compact ? 8 : 12),
          ],
          Expanded(
            child: Column(
              // 头像占左边，右边这块（吧名 + 等级徽章）在剩余宽度里居中。
              crossAxisAlignment: CrossAxisAlignment.center,
              mainAxisSize: MainAxisSize.min,
              children: [
                // 吧名独占一行：长名字靠省略号收尾，不再被右侧徽章挤压。
                Text(
                  '$name吧',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: nameStyle
                      .of(context)
                      .copyWith(
                        color: scheme.onSurface,
                        fontWeight: FontWeight.w600,
                      ),
                ),
                if (levelId > 0 || subtitle.isNotEmpty) ...[
                  SizedBox(height: compact ? 4 : 5),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (levelId > 0) Flexible(child: _levelTag(context)),
                      if (levelId > 0 && subtitle.isNotEmpty)
                        const SizedBox(width: 6),
                      if (subtitle.isNotEmpty)
                        Flexible(
                          child: Text(
                            subtitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppTextStyle.caption2
                                .of(context)
                                .copyWith(color: scheme.onSurfaceVariant),
                          ),
                        ),
                    ],
                  ),
                ],
              ],
            ),
          ),
          if (trailing != null) ...[const SizedBox(width: 8), trailing!],
        ],
      ),
    );
  }
}
