import '../../config/app_constants.dart';
import '../../models/song.dart';

/// 音频文件名安全化与标准化工具
/// 统一供下载服务与歌单同步比对服务复用，确保双方对非法文件名字符的处理完全一致
class FileNameUtils {
  /// Windows / Linux / macOS 文件名非法字符及控制字符: \ / : * ? " < > | 与 ASCII 控制字符
  static final RegExp invalidFileNameChars = RegExp(
    r'[\\/:*?"<>|\x00-\x1f]',
  );

  /// 将字符串中的文件名非法字符统一替换为下划线并去除首尾空白
  static String sanitizeFileName(String input) {
    return input.replaceAll(invalidFileNameChars, '_').trim();
  }

  /// 依据命名模板为单曲生成合法安全的文件名（不含扩展名）
  static String buildSafeFileName(Song song, String template) {
    var result = template
        .replaceAll(
          AppConstants.placeholderSinger,
          song.artistStringForFileName,
        )
        .replaceAll(AppConstants.placeholderSongName, song.name)
        .replaceAll(
          AppConstants.placeholderAlbum,
          song.albumName.isEmpty ? '单曲' : song.albumName,
        )
        .replaceAll(
          AppConstants.placeholderIndex,
          song.trackNumber.toString().padLeft(2, '0'),
        )
        .replaceAll(AppConstants.placeholderSongId, song.id);

    result = sanitizeFileName(result);
    if (result.isEmpty) {
      result = 'song_${song.id}';
    }
    return result;
  }

  /// 字符串标准化：转小写、移除常见括号补充信息及所有非字母数字字符（含下划线与标点）
  /// 支持中文、日文假名、韩文及带重音拉丁字母等所有 Unicode 字母与数字
  static String normalizeText(String input, {bool stripBrackets = true}) {
    var s = input.toLowerCase();
    if (stripBrackets) {
      s = s.replaceAll(RegExp(r'\([^)]*\)'), '');
      s = s.replaceAll(RegExp(r'（[^）]*）'), '');
      s = s.replaceAll(RegExp(r'\[[^\]]*\]'), '');
      s = s.replaceAll(RegExp(r'【[^】]*】'), '');
      s = s.replaceAll(RegExp(r'\{[^}]*\}'), '');
    }
    s = s.replaceAll(RegExp(r'[^\p{L}\p{N}]', unicode: true), '');
    return s.trim();
  }

  /// 判断字符串是否包含至少一个有意义的字母或数字字符（过滤纯下划线或纯符号）
  static bool hasMeaningfulChars(String input) {
    return RegExp(r'[\p{L}\p{N}]', unicode: true).hasMatch(input);
  }
}