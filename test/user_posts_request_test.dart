import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tieba_frosted/core/device.dart';
import 'package:tieba_frosted/core/proto_wire.dart';
import 'package:tieba_frosted/data/api.dart';
import 'package:tieba_frosted/data/cookie_vault.dart';
import 'package:tieba_frosted/data/local_db.dart';
import 'package:tieba_frosted/data/media_saver.dart';
import 'package:tieba_frosted/data/models.dart';
import 'package:tieba_frosted/data/proto_codec.dart';
import 'package:tieba_frosted/data/repo.dart';
import 'package:tieba_frosted/data/settings.dart';
import 'package:tieba_frosted/data/store.dart';
import 'package:tieba_frosted/ui/pages/user_post_page.dart';
import 'package:tieba_frosted/ui/theme.dart';

Uint8List encode({required bool isThread, int shape = 0}) =>
    TiebaProtoCodec.encodeUserPostRequest(
      device: TiebaDevice.ephemeral(),
      uid: 854707021,
      page: 1,
      isThread: isThread,
      bduss: 'BDUSS_abcdefghij',
      stoken: 'STOKEN_abcdefghij',
      tbs: 'tbs_value',
      shape: shape,
    );

/// 构造带 [hidePost] 与 [items] 的 UserPost Protobuf 响应字节。
Uint8List _pbUserPostResponse({
  bool hidePost = false,
  List<Uint8List> rawPosts = const [],
}) {
  final data = ProtoWriter();
  for (final post in rawPosts) {
    data.writeMessage(1, post);
  }
  if (hidePost) data.writeUint32(2, 1);
  final dataBytes = data.toBytes();
  if (dataBytes.isEmpty) return Uint8List.fromList(const [0x12, 0x00]);
  final outer = ProtoWriter()..writeMessage(2, dataBytes);
  return outer.toBytes();
}

/// 构造一条最小 PostInfoList（带多条 PostInfoContent）。
Uint8List _pbPostInfo({
  int forumId = 10,
  int threadId = 1001,
  int postId = 2001,
  String forumName = '显卡',
  String title = '回复：测试原帖',
  List<({int postId, int time, int postType, String text, String src})>
  contents = const [],
}) {
  final p = ProtoWriter();
  p.writeInt64(1, forumId);
  p.writeInt64(2, threadId);
  p.writeInt64(3, postId);
  p.writeUint32(4, 0, emitZero: true); // is_thread = 0
  p.writeUint32(5, 1764000000);
  p.writeString(6, forumName);
  p.writeString(7, title);
  for (final c in contents) {
    final abs = ProtoWriter();
    if (c.text.isNotEmpty) abs.writeString(2, c.text);
    if (c.src.isNotEmpty) abs.writeString(4, c.src);
    final content = ProtoWriter()
      ..writeMessage(1, abs.toBytes())
      ..writeInt64(2, c.time)
      ..writeInt64(3, c.postType)
      ..writeInt64(4, c.postId);
    p.writeMessage(8, content.toBytes());
  }
  return p.toBytes();
}

class _RoutingAdapter implements HttpClientAdapter {
  _RoutingAdapter(this.handler);

  final Future<ResponseBody> Function(RequestOptions options, int callIndex)
  handler;
  int calls = 0;
  final List<String> paths = [];
  final List<String> userAgents = [];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) {
    calls++;
    paths.add(options.uri.toString());
    userAgents.add('${options.headers['User-Agent'] ?? ''}');
    return handler(options, calls);
  }

  @override
  void close({bool force = false}) {}
}

TiebaApi _api(HttpClientAdapter adapter, {String selfUid = '854707021'}) =>
    TiebaApi(
      device: TiebaDevice.ephemeral(),
      dio: Dio()..httpClientAdapter = adapter,
      credentialProvider: () => (
        bduss: 'BDUSS_abcdefghij',
        stoken: 'STOKEN_abcdefghij',
        tbs: 'tbs_value',
        uid: selfUid,
        zid: '',
        webCookie: '',
      ),
    );

class _FakeUserPostRepo extends TiebaRepo {
  _FakeUserPostRepo({
    required super.api,
    required super.store,
    required super.settings,
    required super.db,
    required super.mediaSaver,
    required this.pages,
  });

  final Map<int, UserPostPageResult> pages;
  final List<int> requestedPages = [];

  @override
  Future<UserPostPageResult> getUserPostsPage({
    required int uid,
    int page = 1,
    bool isThread = true,
  }) async {
    requestedPages.add(page);
    return pages[page] ?? const UserPostPageResult();
  }
}

void main() {
  group('用户帖子 / 回复列表请求编码', () {
    test('「回复」默认形状走旧版 7.2.0.0 且不带 stoken，帖子列表仍保持 V12 + stoken', () {
      final replies = latin1.decode(
        encode(isThread: false),
        allowInvalid: true,
      );
      expect(replies, contains(TiebaClientVersion.mini));
      expect(replies, isNot(contains(TiebaClientVersion.v12)));
      expect(replies, isNot(contains('STOKEN_abcdefghij')));

      final threads = latin1.decode(encode(isThread: true), allowInvalid: true);
      expect(threads, contains(TiebaClientVersion.v12));
      expect(threads, contains('STOKEN_abcdefghij'));
    });

    test('本人回复备用形状（shape=1）与 TiebaLite 新版一致：V12 + stoken', () {
      final bytes = encode(isThread: false, shape: 1);
      final text = latin1.decode(bytes, allowInvalid: true);
      expect(text, contains(TiebaClientVersion.v12));
      expect(text, contains('STOKEN_abcdefghij'));
    });

    test('两个页签都由 is_thread 字段区分', () {
      int isThreadOf(Uint8List bytes) {
        final outer = ProtoReader(bytes);
        final field = outer.nextField();
        expect(field?.tag, 1);
        final data = outer.readSubReader();
        var value = -1;
        data.forEachField((tag, wireType, reader) {
          if (tag == 4) {
            value = reader.readVarint();
            return true;
          }
          return false;
        });
        return value;
      }

      expect(isThreadOf(encode(isThread: true)), 1);
      expect(isThreadOf(encode(isThread: false)), 0);
    });
  });

  group('用户回复解码（Protobuf 与旧版 Mini JSON）', () {
    test('Protobuf 解码 hide_post 与同帖多条回复（不粘连、保留楼中楼标记与图）', () {
      final hidden = TiebaProtoCodec.decodeUserPostPageResponse(
        _pbUserPostResponse(hidePost: true),
      );
      expect(hidden.hidePost, isTrue);
      expect(hidden.items, isEmpty);

      final grouped = TiebaProtoCodec.decodeUserPostPageResponse(
        _pbUserPostResponse(
          rawPosts: [
            _pbPostInfo(
              contents: const [
                (
                  postId: 3001,
                  time: 1764000100,
                  postType: 0,
                  text: '第一条回复',
                  src: '',
                ),
                (
                  postId: 3002,
                  time: 1764000200,
                  postType: 1,
                  text: '第二条楼中楼',
                  src: 'https://tiebapic.baidu.com/a.jpg',
                ),
              ],
            ),
          ],
        ),
      );
      expect(grouped.hidePost, isFalse);
      expect(grouped.items, hasLength(1));
      final item = grouped.items.single;
      expect(item.abstractText, '第一条回复\n第二条楼中楼');
      expect(item.replies, hasLength(2));
      expect(item.replies[0].postId, 3001);
      expect(item.replies[0].isSubPost, isFalse);
      expect(item.replies[1].postId, 3002);
      expect(item.replies[1].isSubPost, isTrue);
      expect(item.images.single.url, 'https://tiebapic.baidu.com/a.jpg');
    });

    test('旧版 Mini JSON 解码 hide_post、多回复 content 与图片', () {
      final parsed = TiebaApi.decodeMiniUserPostJson({
        'error_code': '0',
        'hide_post': '0',
        'post_list': [
          {
            'forum_id': '113893',
            'thread_id': '11178694083',
            'post_id': '154120655260',
            'is_thread': '0',
            'create_time': '1794142869',
            'forum_name': '显卡',
            'title': '回复：装机推荐',
            'reply_num': '50',
            'content': [
              {
                'post_id': '154120655260',
                'create_time': '1794142869',
                'post_type': '0',
                'post_content': [
                  {'type': '0', 'text': '第一句'},
                ],
              },
              {
                'post_id': '154120655261',
                'create_time': '1794142880',
                'post_type': '1',
                'post_content': [
                  {
                    'type': '0',
                    'text': '[图片]',
                    'src': 'https://tiebapic.baidu.com/b.jpg',
                  },
                ],
              },
            ],
          },
        ],
      });
      expect(parsed.hidePost, isFalse);
      expect(parsed.items, hasLength(1));
      final item = parsed.items.single;
      expect(item.forumName, '显卡');
      expect(item.abstractText, '第一句\n[图片]');
      expect(item.replies, hasLength(2));
      expect(item.replies[1].isSubPost, isTrue);
      expect(item.images.single.url, 'https://tiebapic.baidu.com/b.jpg');
    });
  });

  group('「回复」列表探测与本人/他人隔离', () {
    test('查看他人回复：旧版 Protobuf 命中后直接返回，空结果时回退旧版 Mini JSON 并锁定', () async {
      final adapter = _RoutingAdapter((options, call) async {
        if (options.uri.path.endsWith('/c/u/feed/userpost') &&
            options.uri.queryParameters['format'] == 'protobuf') {
          // 模拟 PB 7.2 返回空列表
          return ResponseBody.fromBytes(_pbUserPostResponse(), 200);
        }
        // 模拟 Mini JSON 7.2 返回真实回复
        return ResponseBody.fromString(
          jsonEncode({
            'error_code': '0',
            'hide_post': '0',
            'post_list': [
              {
                'forum_id': '1',
                'thread_id': '999',
                'post_id': '888',
                'is_thread': '0',
                'title': '回复：他人帖子',
                'content': [
                  {
                    'post_id': '888',
                    'create_time': '1764000000',
                    'post_type': '0',
                    'post_content': [
                      {'type': '0', 'text': '来自 Mini JSON 的回复'},
                    ],
                  },
                ],
              },
            ],
          }),
          200,
        );
      });
      final api = _api(adapter);

      // uid=1 != selfUid(854707021) -> 他人主页
      final first = await api.userPostsPage(uid: 1, isThread: false);
      expect(first.items, hasLength(1));
      expect(first.items.single.abstractText, '来自 Mini JSON 的回复');
      expect(adapter.calls, 2);
      expect(adapter.userAgents.first, contains(TiebaClientVersion.mini));

      // 翻页沿用命中的 Mini JSON，只发一次请求。
      adapter.calls = 0;
      final second = await api.userPostsPage(uid: 1, page: 2, isThread: false);
      expect(second.items, hasLength(1));
      expect(adapter.calls, 1);
    });

    test('查看他人回复对方确实隐藏动态时透出 hidePost=true 且不无限重试', () async {
      final adapter = _RoutingAdapter((options, call) async {
        if (options.uri.queryParameters['format'] == 'protobuf') {
          return ResponseBody.fromBytes(
            _pbUserPostResponse(hidePost: true),
            200,
          );
        }
        return ResponseBody.fromString(
          jsonEncode({'error_code': '0', 'hide_post': '1', 'post_list': []}),
          200,
        );
      });
      final api = _api(adapter);

      final res = await api.userPostsPage(uid: 2, isThread: false);
      expect(res.items, isEmpty);
      expect(res.hidePost, isTrue);
      expect(adapter.calls, 2); // 仅试 pb7 与 mini7，不浪费新版 V12 请求
    });

    test('本人回复锁定 V12 形态后不影响查看他人回复仍从旧版 7.2.0.0 开始', () async {
      final adapter = _RoutingAdapter((options, call) async {
        final ua = '${options.headers['User-Agent'] ?? ''}';
        // 本人回复仅在 V12 返回数据，他人回复仅在 7.2.0.0 返回数据
        if (ua.contains(TiebaClientVersion.v12)) {
          return ResponseBody.fromBytes(
            _pbUserPostResponse(
              rawPosts: [_pbPostInfo(title: '回复：本人贴')],
            ),
            200,
          );
        }
        if (call == 1) {
          // 第一次查本人时 pb7 返回空，促使其回退到 v12st
          return ResponseBody.fromBytes(_pbUserPostResponse(), 200);
        }
        return ResponseBody.fromBytes(
          _pbUserPostResponse(
            rawPosts: [_pbPostInfo(title: '回复：他人贴')],
          ),
          200,
        );
      });
      final api = _api(adapter, selfUid: '854707021');

      final selfRes = await api.userPostsPage(uid: 854707021, isThread: false);
      expect(selfRes.items.single.title, '回复：本人贴');

      adapter.userAgents.clear();
      final otherRes = await api.userPostsPage(uid: 999999, isThread: false);
      expect(otherRes.items.single.title, '回复：他人贴');
      expect(adapter.userAgents.single, contains(TiebaClientVersion.mini));
    });

    test('帖子列表不参与回复形态探测', () async {
      final adapter = _RoutingAdapter(
        (_, _) async => ResponseBody.fromBytes(_pbUserPostResponse(), 200),
      );
      final api = _api(adapter);

      await api.userPosts(uid: 1, isThread: true);
      expect(adapter.calls, 1);
      expect(adapter.userAgents.single, contains(TiebaClientVersion.v12));
    });
  });

  group('UserPostPage 页面交互', () {
    Future<_FakeUserPostRepo> pumpPage(
      WidgetTester tester, {
      required Map<int, UserPostPageResult> pages,
      bool initialThreads = false,
    }) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final settings = FrostedSettings(prefs);
      final db = LocalDb.inMemory();
      final store = FrostedStore(db: db, prefs: prefs, cookies: CookieVault());
      await store.init();
      final api = TiebaApi(
        device: TiebaDevice.ephemeral(),
        credentialProvider: () => (
          bduss: '',
          stoken: '',
          tbs: '',
          uid: '',
          zid: '',
          webCookie: '',
        ),
      );
      final repo = _FakeUserPostRepo(
        api: api,
        store: store,
        settings: settings,
        db: db,
        mediaSaver: MediaSaver(Dio()),
        pages: pages,
      );

      await tester.binding.setSurfaceSize(const Size(400, 700));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<FrostedSettings>.value(value: settings),
            ChangeNotifierProvider<FrostedStore>.value(value: store),
            Provider<TiebaRepo>.value(value: repo),
          ],
          child: PrismApp(
            theme: frostedTheme(
              brightness: Brightness.light,
              accentArgb: defaultAccent.toARGB32(),
            ),
            builder: (context, child) => ViewScope(
              size: const Size(400, 700),
              isMobile: true,
              child: child ?? const SizedBox.shrink(),
            ),
            home: UserPostPage(
              uid: 12345,
              title: '吧友的帖子与回复',
              initialThreads: initialThreads,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return repo;
    }

    testWidgets('同帖多回复拆行展示，且首屏聚合条数少于 10 时仍可翻到第 2 页', (
      tester,
    ) async {
      final repo = await pumpPage(
        tester,
        pages: {
          1: UserPostPageResult(
            items: [
              const UserPostItem(
                forumId: 1,
                threadId: 100,
                postId: 1001,
                isThread: false,
                forumName: '孙笑川',
                title: '回复：聚合原帖标题',
                abstractText: '第一条回复内容\n第二条楼中楼内容',
                replies: [
                  UserPostReply(
                    postId: 1001,
                    text: '第一条回复内容',
                    createTime: 1764000100,
                  ),
                  UserPostReply(
                    postId: 1002,
                    text: '第二条楼中楼内容',
                    createTime: 1764000200,
                    isSubPost: true,
                  ),
                ],
              ),
              for (var i = 2; i <= 6; i++)
                UserPostItem(
                  forumId: 1,
                  threadId: 100 + i,
                  postId: 1000 + i,
                  isThread: false,
                  forumName: '显卡',
                  title: '回复：第 $i 条主题',
                  abstractText: '这是第 $i 条回复正文，用来撑开列表高度以触发翻页。' * 3,
                ),
            ],
          ),
          2: const UserPostPageResult(
            items: [
              UserPostItem(
                forumId: 1,
                threadId: 201,
                postId: 2001,
                isThread: false,
                forumName: '显卡',
                title: '回复：第二页的新回复',
                abstractText: '翻页成功拿到第二页回复',
              ),
            ],
          ),
        },
      );

      expect(find.text('聚合原帖标题'), findsOneWidget);
      expect(find.text('第一条回复内容'), findsOneWidget);
      expect(find.text('第二条楼中楼内容'), findsOneWidget);
      expect(find.textContaining('楼中楼 ·'), findsOneWidget);
      expect(repo.requestedPages, [1]);

      // 首屏仅 6 条聚合结果（< 10），继续下滑应正常拉取第 2 页。
      await tester.drag(find.byType(ListView), const Offset(0, -1400));
      await tester.pumpAndSettle();
      expect(repo.requestedPages, contains(2));
      expect(find.text('第二页的新回复'), findsOneWidget);
    });

    testWidgets('对方隐藏回复时展示明确的隐私提示而非「暂无回复」', (tester) async {
      await pumpPage(
        tester,
        pages: const {1: UserPostPageResult(items: [], hidePost: true)},
      );

      expect(find.text('对方已隐藏回复'), findsOneWidget);
      expect(find.text('暂无回复'), findsNothing);
    });
  });
}
