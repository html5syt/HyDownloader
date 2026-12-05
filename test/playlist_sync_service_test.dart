import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:hydownloader/config/app_constants.dart';
import 'package:hydownloader/models/song.dart';
import 'package:hydownloader/models/sync_item.dart';
import 'package:hydownloader/services/storage/file_name_utils.dart';
import 'package:hydownloader/services/storage/storage_service.dart';
import 'package:hydownloader/services/sync/playlist_sync_service.dart';

Song makeSong(
  String id,
  String name, {
  List<String> artists = const ['Artist'],
  String albumName = '',
  int trackNumber = 1,
}) {
  return Song(
    id: id,
    name: name,
    artists: artists,
    albumName: albumName,
    albumCoverUrl: '',
    durationMs: 180000,
    trackNumber: trackNumber,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await StorageService.instance.init();
  });

  setUp(() async {
    root = await Directory.systemTemp.createTemp('hydownloader-sync-test-');
  });

  tearDown(() async {
    if (await root.exists()) {
      await root.delete(recursive: true);
    }
  });

  test('包含文件名非法字符的歌名与歌手名按处理后的文件名准确匹配', () async {
    final folder = Directory(p.join(root.path, 'music'))..createSync();

    final songs = [
      makeSong('1', 'Re:pray', artists: const ['Aimer']),
      makeSong('2', 'What?', artists: const ['Singer']),
      makeSong('3', r'A/B: C*D? "E" <F> | G\H', artists: const ['Band']),
      makeSong('4', 'T.N.T.', artists: const ['AC/DC']),
      makeSong('5', 'A/B', artists: const ['ArtistA', 'ArtistB']),
    ];

    for (final song in songs) {
      final safeBase = FileNameUtils.buildSafeFileName(
        song,
        AppConstants.defaultFileNameTemplate,
      );
      await File(p.join(folder.path, '$safeBase.flac')).writeAsString('audio');
    }

    final items = await PlaylistSyncService.instance
        .compareSongsWithLocalFolders(
          onlineSongs: songs,
          localFolderPaths: [folder.path],
        );

    expect(items.length, songs.length);
    for (final item in items) {
      expect(
        item.type,
        SyncDifferenceType.matched,
        reason: '歌曲 ${item.song?.name} 应匹配本地已处理的同名文件',
      );
    }
  });

  test('纯非法字符歌名按处理后的下划线文件名匹配，缺失时不误匹配其他歌曲', () async {
    final folderHasIt = Directory(p.join(root.path, 'has'))..createSync();
    final folderMissing = Directory(p.join(root.path, 'missing'))..createSync();

    final song = makeSong('10', '???', artists: const ['A']);
    final safeBase = FileNameUtils.buildSafeFileName(
      song,
      AppConstants.defaultFileNameTemplate,
    );
    expect(safeBase, 'A - ___');

    await File(p.join(folderHasIt.path, '$safeBase.mp3')).writeAsString('x');
    await File(
      p.join(folderMissing.path, 'B - Unrelated Song.mp3'),
    ).writeAsString('y');

    final matchedResult = await PlaylistSyncService.instance
        .compareSongsWithLocalFolders(
          onlineSongs: [song],
          localFolderPaths: [folderHasIt.path],
        );
    expect(matchedResult.length, 1);
    expect(matchedResult.single.type, SyncDifferenceType.matched);

    final missingResult = await PlaylistSyncService.instance
        .compareSongsWithLocalFolders(
          onlineSongs: [song],
          localFolderPaths: [folderMissing.path],
        );
    expect(
      missingResult.where((i) => i.type == SyncDifferenceType.missingInLocal),
      hasLength(1),
    );
    expect(
      missingResult.where((i) => i.type == SyncDifferenceType.extraInLocal),
      hasLength(1),
    );
  });

  test('多目录同步时特殊字符歌名正确识别跨盘拷贝、全缺和多余文件', () async {
    final ssdDir = Directory(p.join(root.path, 'ssd'))..createSync();
    final usbDir = Directory(p.join(root.path, 'usb'))..createSync();

    final songCopy = makeSong('1', 'Re:Zero / Start?', artists: const ['Aimer']);
    final songMissing = makeSong('2', 'Love: Story', artists: const ['Taylor']);

    final copyFileName =
        '${FileNameUtils.buildSafeFileName(songCopy, AppConstants.defaultFileNameTemplate)}.flac';
    await File(p.join(ssdDir.path, copyFileName)).writeAsString('audio');
    await File(p.join(usbDir.path, 'Old - Removed_Song.mp3')).writeAsString('x');

    final items = await PlaylistSyncService.instance
        .compareSongsWithLocalFolders(
          onlineSongs: [songCopy, songMissing],
          localFolderPaths: [ssdDir.path, usbDir.path],
        );

    final copyItem = items.singleWhere((i) => i.song?.id == '1');
    expect(copyItem.type, SyncDifferenceType.copyFromLocal);
    expect(copyItem.targetDirectories, [usbDir.path]);

    final missingItem = items.singleWhere((i) => i.song?.id == '2');
    expect(missingItem.type, SyncDifferenceType.missingInLocal);
    expect(missingItem.targetDirectories, [ssdDir.path, usbDir.path]);

    final extraItems = items
        .where((i) => i.type == SyncDifferenceType.extraInLocal)
        .toList();
    expect(extraItems.length, 1);
    expect(extraItems.single.localFileName, 'Old - Removed_Song.mp3');
  });

  test('兼容全角替换、非中文字符歌名与近似歌名不互相误抢', () async {
    final folder = Directory(p.join(root.path, 'compat'))..createSync();

    final songs = [
      makeSong('1', 'Re:pray', artists: const ['Aimer']),
      makeSong('2', 'アイドル', artists: const ['YOASOBI']),
      makeSong('3', 'Love', artists: const ['Artist']),
      makeSong('4', 'Love (Remix)', artists: const ['Artist']),
    ];

    // 第三方客户端把 : 转成了全角 ：
    await File(p.join(folder.path, 'Aimer - Re：pray.mp3')).writeAsString('1');
    // 日文假名文件
    await File(p.join(folder.path, 'YOASOBI - アイドル.flac')).writeAsString('2');
    // 只有 Love (Remix)，缺失 Love
    await File(
      p.join(folder.path, 'Artist - Love (Remix).mp3'),
    ).writeAsString('4');

    final items = await PlaylistSyncService.instance
        .compareSongsWithLocalFolders(
          onlineSongs: songs,
          localFolderPaths: [folder.path],
        );

    expect(
      items.singleWhere((i) => i.song?.id == '1').type,
      SyncDifferenceType.matched,
    );
    expect(
      items.singleWhere((i) => i.song?.id == '2').type,
      SyncDifferenceType.matched,
    );
    expect(
      items.singleWhere((i) => i.song?.id == '4').type,
      SyncDifferenceType.matched,
    );
    expect(
      items.singleWhere((i) => i.song?.id == '3').type,
      SyncDifferenceType.missingInLocal,
    );
  });

  test('自定义文件名模板下也能以处理后的文件名准确匹配', () async {
    final folder = Directory(p.join(root.path, 'custom'))..createSync();
    const customTemplate = r'{$SONGNAME} - {$SINGER}';

    final song = makeSong('99', 'A/B:C?', artists: const ['S/G']);
    final safeBase = FileNameUtils.buildSafeFileName(song, customTemplate);
    expect(safeBase, 'A_B_C_ - S_G');

    await File(p.join(folder.path, '$safeBase.mp3')).writeAsString('audio');

    final items = await PlaylistSyncService.instance
        .compareSongsWithLocalFolders(
          onlineSongs: [song],
          localFolderPaths: [folder.path],
          fileNameTemplate: customTemplate,
        );

    expect(items.length, 1);
    expect(items.single.type, SyncDifferenceType.matched);
  });
}