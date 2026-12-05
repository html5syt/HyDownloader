import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../models/playlist.dart';
import '../../providers/auth_provider.dart';
import '../../providers/home_provider.dart';
import '../login/login_dialog.dart';
import 'app_network_image.dart';
import 'empty_state_view.dart';

/// 当前登录用户歌单快速搜索对话框
/// 支持按歌单名称关键词（空格分隔多关键词）或歌单 ID 实时筛选，点击直接进入歌单详情
class UserPlaylistSearchDialog extends StatefulWidget {
  const UserPlaylistSearchDialog({super.key});

  static const Object _loginSentinel = Object();

  /// 弹出搜索当前用户歌单对话框；若用户选择某歌单则返回该歌单，否则返回 null
  static Future<Playlist?> show(BuildContext context) async {
    final result = await showDialog<Object?>(
      context: context,
      builder: (_) => const UserPlaylistSearchDialog(),
    );

    if (identical(result, _loginSentinel)) {
      if (context.mounted) {
        await LoginDialog.show(context);
      }
      return null;
    }

    return result is Playlist ? result : null;
  }

  /// 按关键词筛选并排序当前用户的歌单列表
  static List<Playlist> filterPlaylists(
    List<Playlist> playlists,
    String query,
  ) {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return List<Playlist>.of(playlists);

    final queryLower = trimmed.toLowerCase();
    final tokens = queryLower
        .split(RegExp(r'\s+'))
        .where((t) => t.isNotEmpty)
        .toList();

    final indexed = <({Playlist playlist, int rank, int order})>[];
    for (var i = 0; i < playlists.length; i++) {
      final p = playlists[i];
      final nameLower = p.name.toLowerCase();
      final searchable = p.isLikedSongs ? '$nameLower 我喜欢的音乐' : nameLower;

      final isIdMatch = p.id == trimmed;
      final isNameMatch = tokens.every((t) => searchable.contains(t));
      if (!isIdMatch && !isNameMatch) continue;

      var rank = 2;
      if (isIdMatch ||
          nameLower == queryLower ||
          (p.isLikedSongs && queryLower == '我喜欢的音乐')) {
        rank = 0;
      } else if (nameLower.startsWith(queryLower) ||
          (p.isLikedSongs && '我喜欢的音乐'.startsWith(queryLower))) {
        rank = 1;
      }

      indexed.add((playlist: p, rank: rank, order: i));
    }

    indexed.sort((a, b) {
      final byRank = a.rank.compareTo(b.rank);
      return byRank != 0 ? byRank : a.order.compareTo(b.order);
    });
    return indexed.map((e) => e.playlist).toList();
  }

  @override
  State<UserPlaylistSearchDialog> createState() =>
      _UserPlaylistSearchDialogState();
}

class _UserPlaylistSearchDialogState extends State<UserPlaylistSearchDialog> {
  final TextEditingController _searchController = TextEditingController();

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final auth = context.watch<AuthProvider>();
    final home = context.watch<HomeProvider>();
    final isNarrow = MediaQuery.of(context).size.width < 450;

    final query = _searchController.text;
    final filtered = UserPlaylistSearchDialog.filterPlaylists(
      home.playlists,
      query,
    );

    return Dialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      insetPadding: EdgeInsets.symmetric(
        horizontal: isNarrow ? 16 : 40,
        vertical: 24,
      ),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: 520,
          maxHeight: isNarrow ? 540 : 620,
        ),
        child: Padding(
          padding: EdgeInsets.all(isNarrow ? 16.0 : 20.0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // 顶部标题栏
              Row(
                children: [
                  Icon(
                    Icons.search_rounded,
                    color: colorScheme.primary,
                    size: 22,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '搜索我的歌单',
                      style: theme.textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.bold,
                        fontSize: isNarrow ? 18 : 20,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  IconButton(
                    tooltip: '关闭',
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.pop(context),
                  ),
                ],
              ),
              const Divider(height: 14),

              // 主体内容区
              Expanded(
                child: _buildBody(
                  context: context,
                  auth: auth,
                  home: home,
                  filtered: filtered,
                  query: query,
                  colorScheme: colorScheme,
                  theme: theme,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildBody({
    required BuildContext context,
    required AuthProvider auth,
    required HomeProvider home,
    required List<Playlist> filtered,
    required String query,
    required ColorScheme colorScheme,
    required ThemeData theme,
  }) {
    if (!auth.isLoggedIn) {
      return Center(
        child: SingleChildScrollView(
          child: EmptyStateView(
            icon: Icons.account_circle_outlined,
            title: '尚未登录账号',
            subtitle: '登录后即可搜索当前账号下的全部歌单',
            actionText: '立即登录',
            onAction: () =>
                Navigator.pop(context, UserPlaylistSearchDialog._loginSentinel),
          ),
        ),
      );
    }

    if (home.isLoading) {
      return const Center(child: CircularProgressIndicator());
    }

    if (home.errorMessage != null && home.playlists.isEmpty) {
      return Center(
        child: SingleChildScrollView(
          child: EmptyStateView(
            icon: Icons.error_outline,
            title: '加载歌单失败',
            subtitle: home.errorMessage,
            actionText: '重试',
            onAction: () => home.loadUserLibrary(auth.currentUser?.userId),
          ),
        ),
      );
    }

    if (home.playlists.isEmpty) {
      return const Center(
        child: SingleChildScrollView(
          child: EmptyStateView(
            icon: Icons.queue_music,
            title: '当前账号暂无歌单',
            subtitle: '未获取到可搜索的个人歌单',
          ),
        ),
      );
    }

    final trimmedQuery = query.trim();
    final countText = trimmedQuery.isEmpty
        ? '共 ${home.playlists.length} 个歌单'
        : '找到 ${filtered.length} / ${home.playlists.length} 个歌单';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          controller: _searchController,
          autofocus: true,
          textInputAction: TextInputAction.search,
          onChanged: (_) => setState(() {}),
          onSubmitted: (_) {
            if (filtered.length == 1) {
              Navigator.pop(context, filtered.first);
            }
          },
          decoration: InputDecoration(
            hintText: '输入歌单名称关键词...',
            prefixIcon: const Icon(Icons.search),
            suffixIcon: query.isNotEmpty
                ? IconButton(
                    tooltip: '清空',
                    icon: const Icon(Icons.clear),
                    onPressed: () {
                      _searchController.clear();
                      setState(() {});
                    },
                  )
                : null,
          ),
        ),
        const SizedBox(height: 10),
        Text(
          countText,
          style: theme.textTheme.bodySmall?.copyWith(
            color: colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 6),
        Expanded(
          child: filtered.isEmpty
              ? const Center(
                  child: SingleChildScrollView(
                    child: EmptyStateView(
                      icon: Icons.search_off_rounded,
                      title: '未找到匹配的歌单',
                      subtitle: '请尝试更换其他关键词',
                    ),
                  ),
                )
              : ListView.separated(
                  itemCount: filtered.length,
                  separatorBuilder: (_, _) => Divider(
                    height: 1,
                    color: colorScheme.outlineVariant.withAlpha(80),
                  ),
                  itemBuilder: (context, index) {
                    final playlist = filtered[index];
                    return _buildPlaylistTile(
                      context,
                      playlist,
                      colorScheme,
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget _buildPlaylistTile(
    BuildContext context,
    Playlist playlist,
    ColorScheme colorScheme,
  ) {
    final subtitleParts = <String>[
      '${playlist.trackCount} 首歌曲',
      if (playlist.creatorName.isNotEmpty) playlist.creatorName,
    ];

    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      leading: playlist.coverImgUrl.isNotEmpty
          ? AppNetworkImage(
              url: playlist.coverImgUrl,
              width: 44,
              height: 44,
              borderRadius: BorderRadius.circular(8),
              fallback: _buildFallbackCover(playlist, colorScheme),
            )
          : _buildFallbackCover(playlist, colorScheme),
      title: Text(
        playlist.name,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontWeight: FontWeight.w600),
      ),
      subtitle: Text(
        subtitleParts.join(' · '),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(fontSize: 12, color: colorScheme.onSurfaceVariant),
      ),
      trailing: const Icon(Icons.chevron_right, size: 20),
      onTap: () => Navigator.pop(context, playlist),
    );
  }

  Widget _buildFallbackCover(Playlist playlist, ColorScheme colorScheme) {
    if (playlist.isLikedSongs) {
      return Container(
        width: 44,
        height: 44,
        decoration: BoxDecoration(
          gradient: const LinearGradient(
            colors: [Color(0xFFE53935), Color(0xFFFF7043)],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
          borderRadius: BorderRadius.circular(8),
        ),
        child: const Icon(Icons.favorite, color: Colors.white, size: 22),
      );
    }

    return Container(
      width: 44,
      height: 44,
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Icon(
        Icons.queue_music,
        color: colorScheme.onSurfaceVariant,
        size: 22,
      ),
    );
  }
}