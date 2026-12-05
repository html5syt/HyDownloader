import 'dart:async';
import 'package:path/path.dart' as p;
import '../../config/app_constants.dart';
import '../storage/file_access.dart';
import '../storage/file_name_utils.dart';
import '../../models/song.dart';
import '../../models/sync_item.dart';
import '../../models/download_task.dart';
import '../storage/storage_service.dart';
import '../netease/music_service.dart';
import '../netease/lyric_service.dart';
import '../download/download_service.dart';

/// 歌单与本地文件对比和同步核心服务
/// 还原 1.1.0 经典本地磁盘智能比对与跨盘免下载复制架构，
/// 支持多任务并发并行同步下载（解决 1.1.0 串行单任务慢速等待问题），
/// 并严格确保音频及其对应的 .lrc 歌词文件在各目标目录中均完整同步
class PlaylistSyncService {
  final NeteaseMusicService _musicService = NeteaseMusicService.instance;
  final NeteaseLyricService _lyricService = NeteaseLyricService.instance;
  final DownloadService _downloadService = DownloadService.instance;
  final StorageService _storage = StorageService.instance;

  /// 支持的本地音频文件扩展名
  static const Set<String> supportedAudioExtensions = {
    '.mp3',
    '.flac',
    '.m4a',
    '.wav',
    '.ogg',
    '.aac',
    '.ape',
  };

  /// 单例实例
  static final PlaylistSyncService instance = PlaylistSyncService._internal();
  PlaylistSyncService._internal();

  /// 对比在线歌单与多个本地文件夹的歌曲差异 (还原 1.1.0 经典比对分类)
  ///
  /// [playlistId] 在线歌单 ID
  /// [localFolderPaths] 选定的一个或多个本地文件夹路径（可能包含固态硬盘与慢速U盘）
  Future<List<SyncItem>> comparePlaylistWithLocalFolders({
    required String playlistId,
    required List<String> localFolderPaths,
  }) async {
    // 1. 获取在线歌单完整歌曲列表
    final onlineSongs = await _musicService.getPlaylistSongs(playlistId);
    return compareSongsWithLocalFolders(
      onlineSongs: onlineSongs,
      localFolderPaths: localFolderPaths,
    );
  }

  /// 对比给定歌曲列表与多个本地文件夹的文件差异
  ///
  /// 比较时会先将歌曲按当前命名规则与非法文件名字符过滤规则处理为安全文件名，
  /// 优先以处理后的文件名作精确/分段比对，再以标准化文本作为兼容兜底。
  Future<List<SyncItem>> compareSongsWithLocalFolders({
    required List<Song> onlineSongs,
    required List<String> localFolderPaths,
    String? fileNameTemplate,
  }) async {
    final template = fileNameTemplate ?? _storage.getFileNameTemplate();

    // 2. 为每一个选定的本地目录分别建立音频文件与处理后文件名索引
    final folderEntries = <String, List<_LocalAudioEntry>>{};
    final folderFilesList = <String, List<StoredFile>>{};
    final folderMatchMaps = <String, Map<int, StoredFile>>{};

    for (final folderPath in localFolderPaths) {
      final entries = <_LocalAudioEntry>[];
      final files = <StoredFile>[];
      for (final entity in await FileAccess.listFiles(folderPath)) {
        final name = FileAccess.fileName(entity.path);
        if (supportedAudioExtensions.contains(
          p.extension(name).toLowerCase(),
        )) {
          files.add(entity);
          entries.add(_LocalAudioEntry.fromFile(entity));
        }
      }

      folderEntries[folderPath] = entries;
      folderFilesList[folderPath] = files;
      folderMatchMaps[folderPath] = _matchFolderEntries(
        onlineSongs: onlineSongs,
        entries: entries,
        template: template,
      );
    }

    final matchedLocalFilesSet = <String>{};
    final resultItems = <SyncItem>[];

    // 3. 逐首汇总在线歌曲在各个本地文件夹中的分布情况
    for (var i = 0; i < onlineSongs.length; i++) {
      final song = onlineSongs[i];
      final existingFolders = <String, StoredFile>{};
      final missingFolders = <String>[];

      for (final folderPath in localFolderPaths) {
        final matchedFile = folderMatchMaps[folderPath]?[i];
        if (matchedFile != null) {
          existingFolders[folderPath] = matchedFile;
          matchedLocalFilesSet.add(matchedFile.path);
        } else {
          missingFolders.add(folderPath);
        }
      }

      if (missingFolders.isEmpty) {
        // 情况 A: 所有选中的磁盘文件夹均已拥有此歌曲
        resultItems.add(
          SyncItem(
            id: 'matched_${song.id}',
            type: SyncDifferenceType.matched,
            song: song,
            localFilePath: existingFolders.values.first.path,
            localFileName: FileAccess.fileName(
              existingFolders.values.first.path,
            ),
            localDirectory: existingFolders.keys.first,
            targetDirectories: [],
            isSelected: false,
          ),
        );
      } else if (existingFolders.isNotEmpty) {
        // 情况 B (需求 3): 部分磁盘已有该歌曲（例如本地电脑有，U盘缺失）
        // 策略：不从网络重复下载，直接在本地磁盘间极速复制！
        final sourceFile = existingFolders.values.first;
        resultItems.add(
          SyncItem(
            id: 'copy_${song.id}',
            type: SyncDifferenceType.copyFromLocal,
            song: song,
            sourceFilePath: sourceFile.path,
            localFileName: FileAccess.fileName(sourceFile.path),
            targetDirectories: List.from(missingFolders),
            isSelected: true,
          ),
        );
      } else {
        // 情况 C (需求 2): 本地所有磁盘均缺失该歌曲
        // 策略：优先从云端下载 1 份至首选磁盘，随后在后台本地拷贝分发至其他磁盘 (如慢速U盘)
        resultItems.add(
          SyncItem(
            id: 'missing_${song.id}',
            type: SyncDifferenceType.missingInLocal,
            song: song,
            targetDirectories: List.from(localFolderPaths),
            isSelected: true,
          ),
        );
      }
    }

    // 4. 统计并找出在各个本地文件夹中属于“多余”的文件（即在线歌单中已被删除的曲目）
    for (final folderPath in localFolderPaths) {
      final files = folderFilesList[folderPath] ?? [];
      for (final f in files) {
        if (!matchedLocalFilesSet.contains(f.path)) {
          final fileName = FileAccess.fileName(f.path);
          resultItems.add(
            SyncItem(
              id: 'extra_${f.path.hashCode}',
              type: SyncDifferenceType.extraInLocal,
              localFilePath: f.path,
              localFileName: fileName,
              localDirectory: folderPath,
              targetDirectories: [],
              isSelected: true,
            ),
          );
        }
      }
    }

    return resultItems;
  }

  /// 对单个目录中的所有本地音频文件执行多阶段匹配，优先使用处理后的安全文件名比对
  Map<int, StoredFile> _matchFolderEntries({
    required List<Song> onlineSongs,
    required List<_LocalAudioEntry> entries,
    required String template,
  }) {
    final matchedByIndex = <int, StoredFile>{};
    final matchedBySongId = <String, StoredFile>{};
    final claimedPaths = <String>{};

    // 按处理后的文件名（不含扩展名，小写）建立分组索引，避免不同后缀/近似名称覆盖丢失
    final exactMap = <String, List<_LocalAudioEntry>>{};
    for (final entry in entries) {
      exactMap.putIfAbsent(entry.baseNameLower, () => []).add(entry);
    }

    _LocalAudioEntry? pickFromCandidates(
      List<_LocalAudioEntry>? candidates, {
      bool allowClaimed = false,
    }) {
      if (candidates == null || candidates.isEmpty) return null;
      for (final c in candidates) {
        if (!claimedPaths.contains(c.file.path)) return c;
      }
      return allowClaimed ? candidates.first : null;
    }

    void recordMatch(int index, Song song, StoredFile file) {
      matchedByIndex[index] = file;
      if (song.id.isNotEmpty) {
        matchedBySongId.putIfAbsent(song.id, () => file);
      }
      claimedPaths.add(file.path);
    }

    // 阶段 1：以处理后的安全文件名（当前模板与默认模板）进行精确比对
    for (var i = 0; i < onlineSongs.length; i++) {
      final song = onlineSongs[i];
      final expectedPrimary =
          FileNameUtils.buildSafeFileName(song, template).toLowerCase();
      var match = pickFromCandidates(
        exactMap[expectedPrimary],
        allowClaimed: true,
      );

      if (match == null && template != AppConstants.defaultFileNameTemplate) {
        final expectedDefault = FileNameUtils.buildSafeFileName(
          song,
          AppConstants.defaultFileNameTemplate,
        ).toLowerCase();
        match = pickFromCandidates(
          exactMap[expectedDefault],
          allowClaimed: true,
        );
      }

      if (match != null) {
        recordMatch(i, song, match.file);
      }
    }

    // 阶段 2：以处理后的安全歌名进行精确比对（兼容仅以歌名命名的本地文件）
    for (var i = 0; i < onlineSongs.length; i++) {
      if (matchedByIndex.containsKey(i)) continue;
      final song = onlineSongs[i];
      final reused = song.id.isNotEmpty ? matchedBySongId[song.id] : null;
      if (reused != null) {
        matchedByIndex[i] = reused;
        continue;
      }

      final sanitizedSongName =
          FileNameUtils.sanitizeFileName(song.name).toLowerCase();
      if (sanitizedSongName.isEmpty) continue;

      final match = pickFromCandidates(exactMap[sanitizedSongName]);
      if (match != null) {
        recordMatch(i, song, match.file);
      }
    }

    // 阶段 3：基于处理后的安全歌名与处理后的歌手名进行包含/分段比对（兼容序号前缀、不同分隔符等）
    for (var i = 0; i < onlineSongs.length; i++) {
      if (matchedByIndex.containsKey(i)) continue;
      final song = onlineSongs[i];
      final reused = song.id.isNotEmpty ? matchedBySongId[song.id] : null;
      if (reused != null) {
        matchedByIndex[i] = reused;
        continue;
      }

      final sanitizedSongName =
          FileNameUtils.sanitizeFileName(song.name).toLowerCase();
      if (sanitizedSongName.isEmpty) continue;

      final sanitizedArtists = song.artists
          .map((a) => FileNameUtils.sanitizeFileName(a).toLowerCase())
          .where((a) => a.isNotEmpty)
          .toList();
      final hasMeaningful = FileNameUtils.hasMeaningfulChars(sanitizedSongName);
      final isSingleCharTitle = sanitizedSongName.length == 1;

      _LocalAudioEntry? bestMatch;
      var bestScore = 0;

      for (final entry in entries) {
        if (claimedPaths.contains(entry.file.path)) continue;

        final matchesTitle = isSingleCharTitle
            ? entry.segments.contains(sanitizedSongName)
            : entry.baseNameLower.contains(sanitizedSongName);
        if (!matchesTitle) continue;

        final artistMatched = sanitizedArtists.any(
          (a) => entry.baseNameLower.contains(a),
        );

        var score = 0;
        if (artistMatched) {
          score = 3;
        } else if (sanitizedArtists.isEmpty && hasMeaningful) {
          score = 2;
        } else if (sanitizedSongName.length >= 4 && hasMeaningful) {
          score = 1;
        }

        if (score > bestScore) {
          bestScore = score;
          bestMatch = entry;
          if (bestScore == 3) break;
        }
      }

      if (bestMatch != null) {
        recordMatch(i, song, bestMatch.file);
      }
    }

    // 阶段 4：标准化文本兜底比对（兼容第三方客户端将非法字符转全角/空格/连字符或直接移除的文件名）
    for (var i = 0; i < onlineSongs.length; i++) {
      if (matchedByIndex.containsKey(i)) continue;
      final song = onlineSongs[i];
      final reused = song.id.isNotEmpty ? matchedBySongId[song.id] : null;
      if (reused != null) {
        matchedByIndex[i] = reused;
        continue;
      }

      final expectedProcessed = FileNameUtils.buildSafeFileName(song, template);
      final expectedNorm = FileNameUtils.normalizeText(expectedProcessed);
      final expectedRawNorm = FileNameUtils.normalizeText(
        expectedProcessed,
        stripBrackets: false,
      );

      final sanitizedSongName = FileNameUtils.sanitizeFileName(song.name);
      var songNameNorm = FileNameUtils.normalizeText(sanitizedSongName);
      final usedRawForSongName = songNameNorm.isEmpty;
      if (usedRawForSongName) {
        songNameNorm = FileNameUtils.normalizeText(
          sanitizedSongName,
          stripBrackets: false,
        );
      }

      final artistNorms = song.artists
          .map(
            (a) => FileNameUtils.normalizeText(
              FileNameUtils.sanitizeFileName(a),
            ),
          )
          .where((a) => a.isNotEmpty)
          .toList();

      _LocalAudioEntry? bestMatch;
      var bestScore = 0;

      for (final entry in entries) {
        if (claimedPaths.contains(entry.file.path)) continue;
        final localNorm = usedRawForSongName
            ? entry.normalizedRawText
            : entry.normalizedText;
        if (localNorm.isEmpty) continue;

        // 4a. 完整处理后文件名的标准化精确一致
        if ((expectedNorm.isNotEmpty && entry.normalizedText == expectedNorm) ||
            (expectedRawNorm.isNotEmpty &&
                entry.normalizedRawText == expectedRawNorm)) {
          bestMatch = entry;
          bestScore = 4;
          break;
        }

        // 4b. 处理后歌名与歌手的标准化包含匹配（避免空串与单字符误匹配）
        if (songNameNorm.isEmpty) continue;

        final containsTitle = songNameNorm.length == 1
            ? localNorm == songNameNorm
            : (localNorm.contains(songNameNorm) ||
                (localNorm.length >= 2 && songNameNorm.contains(localNorm)));
        if (!containsTitle) continue;

        final artistMatched = artistNorms.any((a) => localNorm.contains(a));
        var score = 0;
        if (artistMatched) {
          score = 3;
        } else if (artistNorms.isEmpty) {
          score = 2;
        } else if (songNameNorm.length >= 4) {
          score = 1;
        }

        if (score > bestScore) {
          bestScore = score;
          bestMatch = entry;
        }
      }

      if (bestMatch != null) {
        recordMatch(i, song, bestMatch.file);
      }
    }

    return matchedByIndex;
  }
  /// 执行同步操作（依据设置的最大并发数进行多任务并行处理，解决 1.1.0 串行排队问题）
  Future<void> executeSync({
    required List<SyncItem> items,
    required String targetDownloadFolder,
    void Function(int completed, int total)? onProgress,
  }) async {
    final selectedItems = items.where((i) => i.isSelected).toList();
    if (selectedItems.isEmpty) return;

    // 依照用户配置的最大并发数进行任务并发调度
    final maxConcurrent = _storage.getMaxConcurrentDownloads();
    final queue = List<SyncItem>.from(selectedItems);
    int activeCount = 0;
    int localActiveCount = 0;
    int doneCount = 0;
    final completer = Completer<void>();

    void processNext() {
      if (queue.isEmpty && activeCount == 0) {
        if (!completer.isCompleted) completer.complete();
        return;
      }

      // 云端任务并发已由下载服务控制。等待暂停的 VIP 不占本地工作槽位，
      // 否则它们会堵住后面的普通歌曲和免下载拷贝。
      while (localActiveCount < maxConcurrent && queue.isNotEmpty) {
        final item = queue.removeAt(0);
        final usesLocalSlot = item.type != SyncDifferenceType.missingInLocal;
        if (usesLocalSlot) localActiveCount++;
        activeCount++;
        item.executionStatus = 'syncing';

        _executeSingleSyncItem(item, targetDownloadFolder)
            .then((_) {
              activeCount--;
              if (usesLocalSlot) localActiveCount--;
              doneCount++;
              onProgress?.call(doneCount, selectedItems.length);
              processNext();
            })
            .catchError((e) {
              activeCount--;
              if (usesLocalSlot) localActiveCount--;
              doneCount++;
              item.executionStatus = 'failed';
              item.executionMessage = '处理失败: $e';
              onProgress?.call(doneCount, selectedItems.length);
              processNext();
            });
      }
    }

    processNext();
    await completer.future;
  }

  /// 执行单个同步项的处理：严格同步音频及其对应的 .lrc 歌词文件
  Future<void> _executeSingleSyncItem(
    SyncItem item,
    String targetDownloadFolder,
  ) async {
    if (item.type == SyncDifferenceType.copyFromLocal &&
        item.sourceFilePath != null &&
        item.targetDirectories.isNotEmpty) {
      // 策略 1 (需求 3): 本地直接拷贝，免网络下载；同时包括 .lrc 歌词文件
      final sourceFile = StoredFile(item.sourceFilePath!);
      if (await sourceFile.exists()) {
        final fileName = FileAccess.fileName(sourceFile.path);
        final sourceLrc = StoredFile(
          FileAccess.withExtension(sourceFile.path, '.lrc'),
        );

        // 如果源文件夹缺少 .lrc 歌词文件，自动从云端获取并补齐
        if (!await sourceLrc.exists() && item.song != null) {
          try {
            final lrcContent = await _lyricService.getFormattedLrc(
              songId: item.song!.id,
              includeTranslation: _storage.getDownloadTranslation(),
            );
            if (lrcContent != null && lrcContent.trim().isNotEmpty) {
              await sourceLrc.writeAsString(lrcContent, flush: true);
            }
          } catch (_) {}
        }

        final hasLrc = await sourceLrc.exists();

        for (final destDir in item.targetDirectories) {
          await FileAccess.ensureDirectory(destDir);

          final destFilePath = FileAccess.join(destDir, fileName);
          // 拷贝音频文件
          if (!await StoredFile(destFilePath).exists()) {
            await sourceFile.copy(destFilePath);
          }

          // 同步拷贝 .lrc 歌词文件
          if (hasLrc) {
            final destLrcPath = FileAccess.withExtension(destFilePath, '.lrc');
            final destLrcFile = StoredFile(destLrcPath);
            if (!await destLrcFile.exists() ||
                await destLrcFile.length() == 0) {
              await sourceLrc.copy(destLrcPath);
            }
          }
        }

        item.executionStatus = 'completed';
        item.executionMessage =
            '已从已有磁盘直接拷贝至 ${item.targetDirectories.length} 个文件夹 (含歌词)';
      } else {
        item.executionStatus = 'failed';
        item.executionMessage = '源文件不存在，无法进行本地拷贝';
      }
    } else if (item.type == SyncDifferenceType.missingInLocal &&
        item.song != null &&
        item.targetDirectories.isNotEmpty) {
      // 策略 2 (需求 2): 优先确保第 1 份文件在主盘/高速盘下载完成（含音频与歌词），随后在后台本地拷贝
      final primaryDir = item.targetDirectories.first;

      final task = await _downloadService.downloadSongAndWait(
        item.song!,
        targetDirectory: primaryDir,
      );

      if (task.status == DownloadStatus.completed && !task.isPreview) {
        final primaryFile = StoredFile(task.fullFilePath);
        final primaryLrc = StoredFile(
          FileAccess.withExtension(primaryFile.path, '.lrc'),
        );

        // 确保主目录拥有 .lrc 歌词文件
        if (!await primaryLrc.exists() && item.song != null) {
          try {
            final lrcContent = await _lyricService.getFormattedLrc(
              songId: item.song!.id,
              includeTranslation: _storage.getDownloadTranslation(),
            );
            if (lrcContent != null && lrcContent.trim().isNotEmpty) {
              await primaryLrc.writeAsString(lrcContent, flush: true);
            }
          } catch (_) {}
        }

        final hasLrc = await primaryLrc.exists();

        // 若配置了多个目标磁盘文件夹（如 U 盘），在首份落盘后通过本地拷贝快速分发
        if (item.targetDirectories.length > 1 && await primaryFile.exists()) {
          final fileName = FileAccess.fileName(primaryFile.path);

          for (final secondaryDir in item.targetDirectories.skip(1)) {
            await FileAccess.ensureDirectory(secondaryDir);

            final secFilePath = FileAccess.join(secondaryDir, fileName);
            await primaryFile.copy(secFilePath);

            // 同步拷贝 .lrc 歌词文件
            if (hasLrc) {
              final secLrcPath = FileAccess.withExtension(secFilePath, '.lrc');
              await primaryLrc.copy(secLrcPath);
            }
          }
        }

        item.executionStatus = 'completed';
        item.executionMessage = item.targetDirectories.length > 1
            ? '已完成云端下载并分发至 ${item.targetDirectories.length} 个磁盘目录 (含歌词)'
            : '已下载完成 (含歌词)';
      } else {
        item.executionStatus = 'failed';
        item.executionMessage = task.isPreview
            ? '仅下载了试听片段，请检查会员或免费听权限'
            : task.errorMessage ?? '下载失败';
      }
    } else if (item.type == SyncDifferenceType.extraInLocal &&
        item.localFilePath != null) {
      // 策略 3: 清理本地多余音频及同名歌词
      final file = StoredFile(item.localFilePath!);
      if (await file.exists()) {
        await file.delete();
      }

      final lrcPath = FileAccess.withExtension(item.localFilePath!, '.lrc');
      final lrcFile = StoredFile(lrcPath);
      if (await lrcFile.exists()) {
        await lrcFile.delete();
      }

      item.executionStatus = 'completed';
      item.executionMessage = '已从本地删除音频及歌词';
    }
  }
}

/// 本地音频文件比对索引条目
class _LocalAudioEntry {
  final StoredFile file;
  final String baseNameLower;
  final String normalizedText;
  final String normalizedRawText;
  final List<String> segments;

  _LocalAudioEntry({
    required this.file,
    required this.baseNameLower,
    required this.normalizedText,
    required this.normalizedRawText,
    required this.segments,
  });

  factory _LocalAudioEntry.fromFile(StoredFile file) {
    final name = FileAccess.fileName(file.path);
    final baseName = p.basenameWithoutExtension(name);
    final sanitizedBase =
        FileNameUtils.sanitizeFileName(baseName).toLowerCase();
    final segments = sanitizedBase
        .split(RegExp(r'\s+-\s+'))
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
    return _LocalAudioEntry(
      file: file,
      baseNameLower: sanitizedBase,
      normalizedText: FileNameUtils.normalizeText(baseName),
      normalizedRawText: FileNameUtils.normalizeText(
        baseName,
        stripBrackets: false,
      ),
      segments: segments,
    );
  }
}
