import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tieba_frosted/app.dart';
import 'package:tieba_frosted/core/device.dart';
import 'package:tieba_frosted/data/api.dart';
import 'package:tieba_frosted/data/cookie_vault.dart';
import 'package:tieba_frosted/data/local_db.dart';
import 'package:tieba_frosted/data/media_saver.dart';
import 'package:tieba_frosted/data/models.dart';
import 'package:tieba_frosted/data/notice_center.dart';
import 'package:tieba_frosted/data/oksign_notifier.dart';
import 'package:tieba_frosted/data/repo.dart';
import 'package:tieba_frosted/data/settings.dart';
import 'package:tieba_frosted/data/store.dart';
import 'package:tieba_frosted/data/updater.dart';
import 'package:tieba_frosted/ui/localizations.dart';
import 'package:tieba_frosted/ui/pages/notice_center_page.dart';
import 'package:tieba_frosted/ui/routes.dart';
import 'package:tieba_frosted/ui/theme.dart';
import 'package:tieba_frosted/ui/widgets/notice_card.dart';

const _size = Size(412, 915);

class _EmptyAdapter implements HttpClientAdapter {
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async => ResponseBody.fromString('{"error_code":"0"}', 200);

  @override
  void close({bool force = false}) {}
}

NotificationItem _notice({
  required int postId,
  required int time,
  String? name,
}) => NotificationItem(
  threadId: 9000 + postId,
  postId: postId,
  title: '帖子 $postId',
  content: '通知内容 $postId',
  forumName: 'frosted',
  userName: name ?? '吧友$postId',
  time: time,
);

Future<NoticePage> _page(List<NotificationItem> items) async =>
    (items: items, hasMore: false);

/// 一个已登录账号 + 真实 store/repo，通知走注入的 loader，不发请求。
Future<({FrostedSettings settings, FrostedStore store, TiebaRepo repo})>
_env() async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  final settings = FrostedSettings(prefs);
  final db = LocalDb.inMemory();
  final store = FrostedStore(db: db, prefs: prefs, cookies: CookieVault());
  await db.upsertAccount(
    const AccountRecord(uid: '1001', name: 'frosted', bduss: 'BDUSS'),
  );
  await store.init();
  final dio = Dio()..httpClientAdapter = _EmptyAdapter();
  final api = TiebaApi(
    device: TiebaDevice.ephemeral(),
    dio: dio,
    credentialProvider: () => (
      bduss: '',
      stoken: '',
      tbs: '',
      uid: '',
      zid: '',
      webCookie: '',
    ),
  );
  final repo = TiebaRepo(
    api: api,
    store: store,
    settings: settings,
    db: db,
    mediaSaver: MediaSaver(api.rawDio),
  );
  return (settings: settings, store: store, repo: repo);
}

void main() {
  group('NoticeCenter', () {
    late FrostedSettings settings;
    late FrostedStore store;
    late TiebaRepo repo;
    NoticeCenter? center;

    setUp(() async {
      final env = await _env();
      settings = env.settings;
      store = env.store;
      repo = env.repo;
    });

    tearDown(() {
      center?.dispose();
      center = null;
    });

    test('回复与 @提到 排成一条时间线，未读按账号落盘', () async {
      center = NoticeCenter(
        repo: repo,
        settings: settings,
        store: store,
        replyLoader: () async => _page([_notice(postId: 11, time: 100)]),
        atLoader: () async => _page([_notice(postId: 22, time: 200)]),
      );
      await center!.refresh(announce: false);

      // 新的在前：@提到(200) 比 回复(100) 新。
      expect(center!.items.map((item) => item.id), ['at:22', 'reply:11']);
      expect(center!.unreadCount, 2);
      expect(center!.unreadOf(NoticeKind.reply), 1);
      expect(center!.unreadOf(NoticeKind.at), 1);
      expect(center!.lastCheckedAt, isNotNull);

      // 新开一个中心：从本地恢复同样的条目与未读。
      final restored = NoticeCenter(
        repo: repo,
        settings: settings,
        store: store,
        replyLoader: () async => _page([_notice(postId: 11, time: 100)]),
        atLoader: () async => _page([_notice(postId: 22, time: 200)]),
      );
      addTearDown(restored.dispose);
      expect(restored.items.length, 2);
      expect(restored.unreadCount, 2);

      expect(center!.markSeen('at:22'), isTrue);
      expect(center!.markSeen('at:22'), isFalse);
      expect(center!.unreadCount, 1);

      final again = NoticeCenter(
        repo: repo,
        settings: settings,
        store: store,
        replyLoader: () async => _page(const []),
        atLoader: () async => _page(const []),
      );
      addTearDown(again.dispose);
      expect(again.isUnread('at:22'), isFalse);
      expect(again.isUnread('reply:11'), isTrue);
    });

    test('全部已读一次清空未读', () async {
      center = NoticeCenter(
        repo: repo,
        settings: settings,
        store: store,
        replyLoader: () async => _page([
          _notice(postId: 11, time: 100),
          _notice(postId: 12, time: 300),
        ]),
        atLoader: () async => _page([_notice(postId: 22, time: 200)]),
      );
      await center!.refresh(announce: false);
      expect(center!.unreadCount, 3);

      center!.markAllSeen();
      expect(center!.unreadCount, 0);
      expect(center!.items.length, 3);
    });

    test('关掉的类型不再拉取', () async {
      await settings.setNotifyReplies(false);
      var replyCalls = 0;
      var atCalls = 0;
      center = NoticeCenter(
        repo: repo,
        settings: settings,
        store: store,
        replyLoader: () async {
          replyCalls++;
          return _page([_notice(postId: 11, time: 100)]);
        },
        atLoader: () async {
          atCalls++;
          return _page([_notice(postId: 22, time: 200)]);
        },
      );
      await center!.refresh(announce: false);
      expect(replyCalls, 0);
      expect(atCalls, 1);
      expect(center!.items.map((item) => item.kind), [NoticeKind.at]);

      await settings.setNotifyAt(false);
      await center!.refresh(announce: false);
      expect(replyCalls, 0);
      expect(atCalls, 1);
    });

    test('新到的通知只提醒一次，关掉横幅就不提醒', () async {
      final fresh = <List<NoticeItem>>[];
      center = NoticeCenter(
        repo: repo,
        settings: settings,
        store: store,
        replyLoader: () async => _page([_notice(postId: 11, time: 100)]),
        atLoader: () async => _page(const []),
      )..onHeadsUp = fresh.add;

      await center!.refresh();
      expect(fresh.length, 1);
      expect(fresh.first.single.id, 'reply:11');

      // 同一批数据再拉一次：已经见过，不再弹。
      await center!.refresh();
      expect(fresh.length, 1);

      await settings.setNotifyBanner(false);
      center!.dispose();
      center = NoticeCenter(
        repo: repo,
        settings: settings,
        store: store,
        replyLoader: () async => _page([
          _notice(postId: 11, time: 100),
          _notice(postId: 12, time: 400),
        ]),
        atLoader: () async => _page(const []),
      )..onHeadsUp = fresh.add;
      await center!.refresh();
      expect(fresh.length, 1);
      expect(center!.unreadCount, 2);
    });

    test('未登录时清空本地通知，不落盘残留', () async {
      center = NoticeCenter(
        repo: repo,
        settings: settings,
        store: store,
        replyLoader: () async => _page([_notice(postId: 11, time: 100)]),
        atLoader: () async => _page(const []),
      );
      await center!.refresh(announce: false);
      expect(center!.items, isNotEmpty);

      await store.logout();
      await center!.refresh(announce: false);
      expect(center!.items, isEmpty);
      expect(center!.unreadCount, 0);
    });

    test('新通知触发系统通知回调，全部已读自动清理，并按配置同步后台检查周期', () async {
      final sysFresh = <List<NoticeItem>>[];
      final scheduledIntervals = <int>[];
      var cleared = 0;

      center = NoticeCenter(
        repo: repo,
        settings: settings,
        store: store,
        replyLoader: () async => _page([_notice(postId: 31, time: 500)]),
        atLoader: () async => _page(const []),
      )
        ..onSystemNotify = sysFresh.add
        ..onClearSystemNotices = (() {
          cleared++;
        })
        ..syncBackgroundSchedule = (minutes) async {
          scheduledIntervals.add(minutes);
          return true;
        };

      center!.bootstrap();
      expect(scheduledIntervals.last, 15);

      await center!.refresh();
      expect(sysFresh, hasLength(1));
      expect(sysFresh.single.single.id, 'reply:31');

      // 读完最后一条未读后自动清理系统通知栏。
      expect(center!.markSeen('reply:31'), isTrue);
      expect(cleared, 1);

      // 关掉系统通知开关后，后台周期同步为 0（取消任务）。
      await settings.setNotifySystem(false);
      expect(scheduledIntervals.last, 0);
    });

    test('系统通知跳转载荷编解码：单条直达帖子，多条直达通知中心', () {
      final notice = NoticeItem.fromNotification(
        _notice(postId: 77, time: 1000, name: '吧友A'),
        NoticeKind.reply,
      )!;
      final single = NoticeNotificationPayload.tryParse(
        NoticeNotificationPayload.encodeThread(notice),
      );
      expect(single, isNotNull);
      expect(single!.isThread, isTrue);
      expect(single.noticeId, 'reply:77');
      expect(single.threadId, 9077);
      expect(single.postId, 77);
      expect(single.forumName, 'frosted');

      final summary = NoticeNotificationPayload.tryParse(
        NoticeNotificationPayload.encodeNoticeCenter(),
      );
      expect(summary, isNotNull);
      expect(summary!.isThread, isFalse);
      expect(summary.action, 'notice_center');
    });
  });

  group('NoticeCenterPage', () {
    late FrostedSettings settings;
    late FrostedStore store;
    late NoticeCenter center;

    Future<void> boot(WidgetTester tester, {List<NotificationItem>? items}) async {
      final env = await _env();
      settings = env.settings;
      store = env.store;
      final list = items ?? [
        _notice(postId: 11, time: 100, name: '小明'),
        _notice(postId: 22, time: 200, name: '小红'),
      ];
      center = NoticeCenter(
        repo: env.repo,
        settings: settings,
        store: store,
        replyLoader: () async => _page([
          for (final item in list)
            if (item.postId == 11) item,
        ]),
        atLoader: () async => _page([
          for (final item in list)
            if (item.postId != 11) item,
        ]),
      );
      addTearDown(center.dispose);
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<FrostedSettings>.value(value: settings),
            ChangeNotifierProvider<FrostedStore>.value(value: store),
            ChangeNotifierProvider<NoticeCenter>.value(value: center),
          ],
          child: MediaQuery(
            data: const MediaQueryData(
              size: _size,
              padding: EdgeInsets.only(top: 44, bottom: 24),
              viewPadding: EdgeInsets.only(top: 44, bottom: 24),
            ),
            child: PrismApp(
              theme: frostedTheme(
                brightness: Brightness.dark,
                accentArgb: defaultAccent.toARGB32(),
                style: settings.colorStyle,
              ),
              liquidGlass: null,
              localizationsDelegates: FrostedUiLocalizations.delegates,
              supportedLocales: const [Locale('zh', 'CN')],
              locale: const Locale('zh', 'CN'),
              builder: (context, inner) => ViewScope(
                size: _size,
                isMobile: true,
                child: BottomInsetScope(
                  inset: NavigationDock.insetOf(context),
                  child: inner ?? const SizedBox.shrink(),
                ),
              ),
              home: const NoticeCenterPage(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('把回复与 @提到 排成一条时间线，全部已读清掉未读', (tester) async {
      await boot(tester);

      expect(find.byType(NoticeCard), findsNWidgets(2));
      final cards = tester
          .widgetList<NoticeCard>(find.byType(NoticeCard))
          .toList();
      expect(cards.first.action, NoticeKind.at.action);
      expect(cards.last.action, NoticeKind.reply.action);
      expect(cards.every((card) => card.unread), isTrue);
      expect(center.unreadCount, 2);

      await tester.tap(find.text('全部已读'));
      await tester.pumpAndSettle();
      expect(center.unreadCount, 0);
      expect(
        tester
            .widgetList<NoticeCard>(find.byType(NoticeCard))
            .every((card) => !card.unread),
        isTrue,
      );
      expect(find.text('全部已读'), findsNothing);
    });

    testWidgets('胶囊按类型筛选', (tester) async {
      await boot(tester);

      await tester.tap(find.text('回复'));
      await tester.pumpAndSettle();
      expect(find.byType(NoticeCard), findsOneWidget);
      expect(
        tester.widget<NoticeCard>(find.byType(NoticeCard)).action,
        NoticeKind.reply.action,
      );

      await tester.tap(find.text('@提到'));
      await tester.pumpAndSettle();
      expect(find.byType(NoticeCard), findsOneWidget);
      expect(
        tester.widget<NoticeCard>(find.byType(NoticeCard)).action,
        NoticeKind.at.action,
      );
    });

    testWidgets('一条都没有时给空态', (tester) async {
      await boot(tester, items: const []);
      expect(find.text('还没有通知'), findsOneWidget);
      expect(find.byType(NoticeCard), findsNothing);
    });
  });

  group('设置里的通知管理', () {
    Future<FrostedSettings> bootApp(WidgetTester tester) async {
      // 设置页比默认测试画布高，拉高画布让「通知」分组整块落到视野里，免去滚动遮挡。
      await tester.binding.setSurfaceSize(const Size(500, 2400));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final settings = FrostedSettings(prefs);
      final db = LocalDb.inMemory();
      final store = FrostedStore(db: db, prefs: prefs, cookies: CookieVault());
      await store.init();
      final dio = Dio()..httpClientAdapter = _EmptyAdapter();
      final api = TiebaApi(
        device: TiebaDevice.ephemeral(),
        dio: dio,
        credentialProvider: () => (
          bduss: '',
          stoken: '',
          tbs: '',
          uid: '',
          zid: '',
          webCookie: '',
        ),
      );
      final repo = TiebaRepo(
        api: api,
        store: store,
        settings: settings,
        db: db,
        mediaSaver: MediaSaver(api.rawDio),
      );
      await tester.pumpWidget(
        TiebaFrostedApp(
          settings: settings,
          store: store,
          db: db,
          mediaSaver: MediaSaver(api.rawDio),
          repo: repo,
          updater: FrostedUpdater(prefs),
        ),
      );
      await tester.pumpAndSettle();
      return settings;
    }

    testWidgets('开关落盘、频率可选、入口进通知中心', (tester) async {
      final settings = await bootApp(tester);
      expect(settings.notifyReplies, isTrue);
      expect(settings.notifyInterval, NotifyInterval.fifteen);

      openSettings(tester.element(find.text('首页')));
      await tester.pumpAndSettle();

      final replyRow = find.text('回复通知');
      await tester.tap(replyRow);
      await tester.pumpAndSettle();
      expect(settings.notifyReplies, isFalse);
      expect(
        (await SharedPreferences.getInstance()).getBool('notify_replies'),
        isFalse,
      );

      final systemRow = find.text('系统通知栏提醒');
      await tester.tap(systemRow);
      await tester.pumpAndSettle();
      expect(settings.notifySystem, isFalse);
      expect(
        (await SharedPreferences.getInstance()).getBool('notify_system'),
        isFalse,
      );

      final intervalRow = find.text('自动检查');
      await tester.tap(intervalRow);
      await tester.pumpAndSettle();
      expect(find.text('自动检查通知'), findsOneWidget);
      await tester.tap(find.text('每 30 分钟'));
      await tester.pumpAndSettle();
      expect(settings.notifyInterval, NotifyInterval.thirty);
      expect(
        (await SharedPreferences.getInstance()).getInt('notify_interval'),
        30,
      );

      // 未登录时通知中心给「登录后才有通知」，且不弹「全部已读」。
      final centerRow = find.text('通知中心');
      await tester.tap(centerRow);
      await tester.pumpAndSettle();
      expect(find.byType(NoticeCenterPage), findsOneWidget);
      expect(find.text('登录后才有通知'), findsOneWidget);
      expect(find.text('全部已读'), findsNothing);
    });
  });
}
