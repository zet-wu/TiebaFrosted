import 'package:flutter/material.dart' as material;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:tieba_frosted/ui/localizations.dart';
import 'package:tieba_frosted/ui/widgets/common.dart';
import 'package:tieba_frosted/ui/widgets/forum_card.dart';
import 'package:tieba_frosted/ui/widgets/remote_image.dart';

Future<material.Widget> _host(Widget child) async => material.MaterialApp(
  localizationsDelegates: FrostedUiLocalizations.delegates,
  supportedLocales: const [Locale('en', 'US')],
  locale: const Locale('en', 'US'),
  home: material.Scaffold(
    body: Center(child: SizedBox(width: 190, child: child)),
  ),
);

FrostedTag _tag(WidgetTester tester) =>
    tester.widget<FrostedTag>(find.byType(FrostedTag));

/// 卡片用的是 prism_ui 自己的主题（`context.colorScheme`），不是 Material 那套。
ColorScheme _scheme(WidgetTester tester) =>
    tester.element(find.byType(FrostedTag)).colorScheme;

void main() {
  testWidgets('网格卡片画出吧头像', (tester) async {
    await tester.pumpWidget(
      await _host(
        const ForumCard(
          name: '口袋妖怪',
          avatar: 'https://tieba.baidu.com/forum_avatar/pokemon.jpg',
          levelId: 14,
          compact: true,
        ),
      ),
    );
    await tester.pumpAndSettle();

    final avatar = tester.widget<RemoteImage>(find.byType(RemoteImage));
    expect(avatar.url, contains('forum_avatar'));
    // 双排的卡片是同一套版式、尺寸小一号：头像 28。
    expect(avatar.width, 28);
    expect(avatar.height, 28);
    expect(find.text('口袋妖怪吧'), findsOneWidget);
  });

  testWidgets('双排卡片同样把等级头衔写进徽章', (tester) async {
    await tester.pumpWidget(
      await _host(
        const ForumCard(
          name: '某科学的超电磁炮',
          levelId: 14,
          levelName: '一方通行',
          compact: true,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(_tag(tester).label, 'Lv.14 一方通行');
    // 吧名与徽章分两行：吧名在上，徽章在下。
    final name = tester.getRect(find.text('某科学的超电磁炮吧'));
    final tag = tester.getRect(find.byType(FrostedTag));
    expect(tag.top, greaterThan(name.top));
  });

  testWidgets('没签到的等级徽章用主题色、不带对勾', (tester) async {
    await tester.pumpWidget(
      await _host(const ForumCard(name: '口袋妖怪', levelId: 14, compact: true)),
    );
    await tester.pumpAndSettle();

    final tag = _tag(tester);
    expect(tag.label, 'Lv.14');
    expect(tag.icon, isNull);
    expect(tag.color, _scheme(tester).primary);
    expect(tag.color, isNot(_scheme(tester).onSurfaceVariant));
  });

  testWidgets('签到完成的等级徽章变灰并在末尾打勾', (tester) async {
    await tester.pumpWidget(
      await _host(
        const ForumCard(
          name: '口袋妖怪',
          levelId: 14,
          isSigned: true,
          compact: true,
        ),
      ),
    );
    await tester.pumpAndSettle();

    final tag = _tag(tester);
    expect(tag.label, 'Lv.14');
    expect(tag.icon, Glyphs.check);
    expect(tag.color, _scheme(tester).onSurfaceVariant);
    expect(tag.color, isNot(_scheme(tester).primary));
  });

  testWidgets('单列卡片同样用灰底对勾，不再多挂一个「已签」标签', (tester) async {
    await tester.pumpWidget(
      await _host(
        const ForumCard(
          name: '口袋妖怪',
          levelId: 14,
          isSigned: true,
          subtitle: 'Lv.14 · 经验 200/300',
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(_tag(tester).icon, Glyphs.check);
    expect(find.text('已签'), findsNothing);
    expect(find.text('Lv.14'), findsOneWidget);
  });
}
