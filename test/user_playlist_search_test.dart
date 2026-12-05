import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:hydownloader/models/auth_state.dart';
import 'package:hydownloader/models/playlist.dart';
import 'package:hydownloader/models/user_profile.dart';
import 'package:hydownloader/providers/auth_provider.dart';
import 'package:hydownloader/providers/download_provider.dart';
import 'package:hydownloader/providers/home_provider.dart';
import 'package:hydownloader/providers/player_provider.dart';
import 'package:hydownloader/providers/sync_provider.dart';
import 'package:hydownloader/services/storage/storage_service.dart';
import 'package:hydownloader/ui/home/home_screen.dart';
import 'package:hydownloader/ui/widgets/user_playlist_search_dialog.dart';

class _StubAuthProvider extends AuthProvider {
  final bool loggedIn;
  final UserProfile? _user;

  _StubAuthProvider({this.loggedIn = true, UserProfile? user})
    : _user =
          user ??
          const UserProfile(
            userId: '10001',
            nickname: 'Html5syt',
            avatarUrl: '',
          );

  @override
  bool get isLoggedIn => loggedIn;

  @override
  UserProfile? get currentUser => loggedIn ? _user : null;

  @override
  AuthState get state => loggedIn
      ? AuthState(
          isLoggedIn: true,
          loginMethod: LoginMethod.cookie,
          userProfile: _user,
        )
      : AuthState.unauthenticated();
}

class _StubHomeProvider extends HomeProvider {
  final List<Playlist> _stubPlaylists;

  _StubHomeProvider(this._stubPlaylists);

  @override
  List<Playlist> get playlists => _stubPlaylists;

  @override
  bool get isLoading => false;

  @override
  String? get errorMessage => null;
}

const _samplePlaylists = [
  Playlist(
    id: '100',
    name: 'Html5syt喜欢的音乐',
    coverImgUrl: '',
    trackCount: 88,
    playCount: 1000,
    creatorName: 'Html5syt',
    isLikedSongs: true,
  ),
  Playlist(
    id: '101',
    name: 'SD',
    coverImgUrl: '',
    trackCount: 1,
    playCount: 10,
    creatorName: 'Html5syt',
  ),
  Playlist(
    id: '102',
    name: '睡觉',
    coverImgUrl: '',
    trackCount: 10,
    playCount: 50,
    creatorName: 'Html5syt',
  ),
  Playlist(
    id: '103',
    name: '欧美精选',
    coverImgUrl: '',
    trackCount: 39,
    playCount: 200,
    creatorName: 'Html5syt',
  ),
  Playlist(
    id: '104',
    name: '最后的自由',
    coverImgUrl: '',
    trackCount: 10,
    playCount: 80,
    creatorName: 'Html5syt',
  ),
];

Widget _buildTestApp({
  required AuthProvider auth,
  required HomeProvider home,
}) {
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AuthProvider>.value(value: auth),
      ChangeNotifierProvider<HomeProvider>.value(value: home),
      ChangeNotifierProvider<DownloadProvider>(
        create: (_) => DownloadProvider(),
      ),
      ChangeNotifierProvider<PlayerProvider>(create: (_) => PlayerProvider()),
      ChangeNotifierProvider<SyncProvider>(create: (_) => SyncProvider()),
    ],
    child: const MaterialApp(home: HomeScreen()),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await StorageService.instance.init();
  });

  test('filterPlaylists 支持大小写无关、多关键词、歌单ID与“我喜欢的音乐”别名检索', () {
    expect(
      UserPlaylistSearchDialog.filterPlaylists(_samplePlaylists, '').length,
      _samplePlaylists.length,
    );

    final sd = UserPlaylistSearchDialog.filterPlaylists(_samplePlaylists, 'sd');
    expect(sd.map((p) => p.id), ['101']);

    final multi = UserPlaylistSearchDialog.filterPlaylists(
      _samplePlaylists,
      '最后 自由',
    );
    expect(multi.map((p) => p.id), ['104']);

    final liked = UserPlaylistSearchDialog.filterPlaylists(
      _samplePlaylists,
      '我喜欢',
    );
    expect(liked.map((p) => p.id), ['100']);

    final byId = UserPlaylistSearchDialog.filterPlaylists(
      _samplePlaylists,
      '103',
    );
    expect(byId.map((p) => p.id), ['103']);
  });

  testWidgets('主界面右上角下载按钮左侧存在搜索歌单按钮并可实时筛选当前用户歌单', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final auth = _StubAuthProvider();
    final home = _StubHomeProvider(_samplePlaylists);

    await tester.pumpWidget(_buildTestApp(auth: auth, home: home));
    await tester.pumpAndSettle();

    final searchBtn = find.byTooltip('搜索歌单');
    final downloadBtn = find.byTooltip('下载管理');
    expect(searchBtn, findsOneWidget);
    expect(downloadBtn, findsOneWidget);

    // 搜索歌单按钮位于下载管理按钮左侧且垂直对齐
    final searchCenter = tester.getCenter(searchBtn);
    final downloadCenter = tester.getCenter(downloadBtn);
    expect(searchCenter.dx, lessThan(downloadCenter.dx));
    expect((searchCenter.dy - downloadCenter.dy).abs(), lessThan(8));

    // 点击按钮弹出搜索当前用户歌单对话框
    await tester.tap(searchBtn);
    await tester.pumpAndSettle();
    expect(find.text('搜索我的歌单'), findsOneWidget);
    expect(find.text('共 5 个歌单'), findsOneWidget);

    // 输入关键词实时筛选
    await tester.enterText(find.byType(TextField), '欧美');
    await tester.pumpAndSettle();
    expect(find.text('找到 1 / 5 个歌单'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(UserPlaylistSearchDialog),
        matching: find.text('欧美精选'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byType(UserPlaylistSearchDialog),
        matching: find.text('睡觉'),
      ),
      findsNothing,
    );

    // 输入无匹配关键词显示空状态
    await tester.enterText(find.byType(TextField), '不存在的歌单名称');
    await tester.pumpAndSettle();
    expect(find.text('未找到匹配的歌单'), findsOneWidget);
  });

  testWidgets('未登录点击搜索歌单提示登录，窄屏及弹出键盘不溢出', (tester) async {
    tester.view.physicalSize = const Size(320, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final auth = _StubAuthProvider(loggedIn: false);
    final home = _StubHomeProvider(const []);

    await tester.pumpWidget(_buildTestApp(auth: auth, home: home));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    await tester.tap(find.byTooltip('搜索歌单'));
    await tester.pumpAndSettle();
    expect(find.text('搜索我的歌单'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(UserPlaylistSearchDialog),
        matching: find.text('尚未登录账号'),
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);

    tester.view.viewInsets = const FakeViewPadding(bottom: 320);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}