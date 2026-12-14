import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../comment_models.dart';
import '../../core_bridge.dart';
import '../../models.dart';
import '../../playback_session.dart';
import '../v3/v3_tokens.dart';

final _seriesId = RegExp(r'^hongguo:[0-9]{1,32}$');
final _videoUrl = RegExp(r'^hongguo-cenc://([0-9]{1,32})$');

bool _hasComments(Drama drama) =>
    drama.source == hongguoSourceId &&
    SourceSite.byId(drama.source).comments &&
    _seriesId.hasMatch(drama.id);

bool supportsReviews(Drama drama, List<Episode> episodes) =>
    _hasComments(drama) && (episodes.isEmpty || !episodes.first.audio);

bool supportsEpisodeComments(PlaybackSession session) =>
    hasEpisodeComments(session.detail.drama, session.episode);

bool hasEpisodeComments(Drama drama, Episode episode) {
  if (!_hasComments(drama) ||
      episode.audio ||
      episode.raw['source'] != drama.source) {
    return false;
  }
  final url = episode.raw['videoUrl'];
  final video = url is String ? _videoUrl.firstMatch(url)?.group(1) : null;
  return video != null && episode.id == '${drama.id}:$video';
}

class EpisodeCommentsSheet extends StatelessWidget {
  const EpisodeCommentsSheet(this.session, {super.key});
  final PlaybackSession session;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: session,
    builder: (context, _) => SafeArea(
      top: false,
      child: supportsEpisodeComments(session)
          ? CommentList(
              repository: session.repository,
              drama: session.detail.drama,
              episode: session.episode,
            )
          : Center(child: Text(tr('当前片源没有提供评论数据'))),
    ),
  );
}

class CommentList extends StatefulWidget {
  const CommentList({
    super.key,
    required this.repository,
    required this.drama,
    this.episode,
    this.header,
  });
  final AppRepository repository;
  final Drama drama;
  final Episode? episode;
  final Widget? header;

  @override
  State<CommentList> createState() => _CommentListState();
}

class _Replies {
  final items = <DramaComment>[];
  final seen = <String>{};
  String cursor = '';
  bool expanded = true;
  bool busy = false;
  bool failed = false;
}

class _CommentListState extends State<CommentList> {
  final _threads = <String, _Replies>{};
  final _items = <DramaComment>[];
  final _seen = <String>{};
  final _scroll = ScrollController();
  int _generation = 0;
  String _cursor = '';
  int _emptyPages = 0;
  int _total = 0;
  bool _busy = false;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(CommentList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.drama.id == widget.drama.id &&
        oldWidget.episode?.id == widget.episode?.id &&
        oldWidget.repository == widget.repository) {
      return;
    }
    _generation++;
    _threads.clear();
    _items.clear();
    _seen.clear();
    _cursor = '';
    _emptyPages = 0;
    _total = 0;
    _busy = false;
    if (_scroll.hasClients) _scroll.jumpTo(0);
    _load();
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _toggleReplies(String id) {
    final thread = _threads[id];
    if (thread != null) {
      setState(() => thread.expanded = !thread.expanded);
      return;
    }
    _loadReplies(id);
  }

  Future<void> _loadReplies(String id) async {
    final thread = _threads.putIfAbsent(id, _Replies.new);
    if (thread.busy) return;
    setState(() {
      thread.busy = true;
      thread.failed = false;
    });
    try {
      final page = await widget.repository.comments(
        widget.drama,
        episode: widget.episode,
        commentId: id,
        cursor: thread.cursor,
      );
      if (!mounted || _threads[id] != thread) return;
      setState(() {
        thread.busy = false;
        thread.items.addAll(
          page.items.where(
            (item) =>
                item.id.isNotEmpty &&
                item.text.isNotEmpty &&
                thread.seen.add(item.id),
          ),
        );
        thread.cursor = page.cursor == thread.cursor ? '' : page.cursor;
      });
    } catch (_) {
      if (!mounted || _threads[id] != thread) return;
      setState(() {
        thread.busy = false;
        thread.failed = true;
      });
    }
  }

  Future<void> _load() async {
    if (_busy) return;
    final generation = _generation;
    setState(() {
      _busy = true;
      if (_failed) _emptyPages = 0;
      _failed = false;
    });
    try {
      final page = await widget.repository.comments(
        widget.drama,
        episode: widget.episode,
        cursor: _cursor,
      );
      if (!mounted || generation != _generation) return;
      setState(() {
        _busy = false;
        final before = _items.length;
        _items.addAll(
          page.items.where(
            (item) =>
                item.id.isNotEmpty &&
                item.text.isNotEmpty &&
                _seen.add(item.id),
          ),
        );
        if (page.total > 0) _total = page.total;
        _cursor = page.cursor == _cursor ? '' : page.cursor;
        // Stop a broken feed advancing its cursor without adding any rows.
        _emptyPages = _items.length == before ? _emptyPages + 1 : 0;
        _failed = _cursor.isNotEmpty && _emptyPages >= 3;
      });
    } catch (_) {
      if (mounted && generation == _generation) {
        setState(() {
          _busy = false;
          _failed = true;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final episode = widget.episode;
    final title = episode == null
        ? tr('剧评')
        : '${episode.label} · ${tr('本集评论')}';
    // Keep replies in the same lazy list, including on narrow player sheets.
    final rows = <({DramaComment parent, DramaComment? reply, bool footer})>[];
    for (final item in _items) {
      rows.add((parent: item, reply: null, footer: false));
      final thread = _threads[item.id];
      if (thread == null || !thread.expanded) continue;
      for (final reply in thread.items) {
        rows.add((parent: item, reply: reply, footer: false));
      }
      if (thread.busy ||
          thread.failed ||
          thread.cursor.isNotEmpty ||
          thread.items.isEmpty) {
        rows.add((parent: item, reply: null, footer: true));
      }
    }
    return Focus(
      autofocus: true,
      onKeyEvent: _scrollWithRemote,
      child: ListView.builder(
        controller: _scroll,
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
        itemCount: rows.length + 2,
        itemBuilder: (context, i) {
          if (i == 0) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (widget.header != null) widget.header!,
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        _total > 0 ? '$title  ($_total)' : title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: V3.textPrimary,
                          fontSize: 18,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    const CloseButton(color: V3.textPrimary),
                  ],
                ),
              ],
            );
          }
          if (i <= rows.length) {
            final row = rows[i - 1];
            final parent = row.parent;
            if (row.footer || row.reply != null) {
              return Padding(
                padding: const EdgeInsets.only(left: 20),
                child: row.footer
                    ? _replyFooter(parent.id)
                    : _CommentRow(row.reply!, showScore: false),
              );
            }
            return _CommentRow(
              parent,
              showScore: episode == null,
              expanded: _threads[parent.id]?.expanded ?? false,
              toggle: parent.replies > 0
                  ? () => _toggleReplies(parent.id)
                  : null,
            );
          }
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 16),
            child: Center(child: _footer()),
          );
        },
      ),
    );
  }

  KeyEventResult _scrollWithRemote(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent || !_scroll.hasClients) {
      return KeyEventResult.ignored;
    }
    final direction = switch (event.logicalKey) {
      LogicalKeyboardKey.arrowDown => 1,
      LogicalKeyboardKey.arrowUp => -1,
      _ => 0,
    };
    if (direction == 0) return KeyEventResult.ignored;
    final position = _scroll.position;
    final target =
        (position.pixels + direction * position.viewportDimension * .65)
            .clamp(position.minScrollExtent, position.maxScrollExtent)
            .toDouble();
    if (target == position.pixels) return KeyEventResult.ignored;
    _scroll.jumpTo(target);
    return KeyEventResult.handled;
  }

  Widget _replyFooter(String id) {
    final thread = _threads[id]!;
    if (thread.busy) return const LinearProgressIndicator(minHeight: 2);
    if (thread.failed || thread.cursor.isNotEmpty) {
      return Align(
        alignment: Alignment.centerLeft,
        child: TextButton.icon(
          onPressed: () => _loadReplies(id),
          icon: Icon(
            thread.failed ? Icons.refresh : Icons.expand_more,
            size: 18,
          ),
          style: TextButton.styleFrom(foregroundColor: V3.textSecondary),
          label: Text(
            thread.failed ? '${tr('回复加载失败')} · ${tr('重试')}' : tr('查看更多回复'),
          ),
        ),
      );
    }
    return Text(tr('暂无回复'), style: const TextStyle(color: V3.textSecondary));
  }

  Widget _footer() {
    if (_busy) return const CircularProgressIndicator(strokeWidth: 2);
    if (_failed) {
      return TextButton.icon(
        onPressed: _load,
        icon: const Icon(Icons.refresh),
        label: Text('${tr('评论加载失败')} · ${tr('重试')}'),
      );
    }
    if (_cursor.isNotEmpty) {
      // ListView builds the footer just before it comes on screen. This also
      // covers a short first page, resizing the window and remote scrolling.
      final generation = _generation;
      final cursor = _cursor;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted &&
            generation == _generation &&
            cursor == _cursor &&
            !_busy &&
            !_failed) {
          _load();
        }
      });
      return const CircularProgressIndicator(strokeWidth: 2);
    }
    if (_items.isEmpty) {
      return Text(
        widget.episode == null ? tr('暂无剧评') : tr('暂无本集评论'),
        style: const TextStyle(color: V3.textSecondary),
      );
    }
    return const SizedBox.shrink();
  }
}

class _CommentRow extends StatelessWidget {
  const _CommentRow(
    this.item, {
    required this.showScore,
    this.toggle,
    this.expanded = false,
  });
  final VoidCallback? toggle;
  final bool expanded;
  final DramaComment item;
  final bool showScore;

  @override
  Widget build(BuildContext context) {
    final author = item.author.isEmpty ? tr('红果用户') : item.author;
    final timestamp = item.timestamp < 100000000000
        ? item.timestamp * 1000
        : item.timestamp;
    final date = timestamp > 0 && timestamp < 8640000000000000
        ? DateTime.fromMillisecondsSinceEpoch(timestamp)
        : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Divider(height: 22, color: Colors.white12),
        Row(
          children: [
            Expanded(
              child: Text(
                item.replyTo.isEmpty
                    ? author
                    : tr('{0} 回复 {1}', [author, item.replyTo]),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: V3.textSecondary,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            if (showScore && (double.tryParse(item.score) ?? 0) > 0) ...[
              const Icon(Icons.star_rounded, size: 17, color: V3.rating),
              Text(item.score, style: const TextStyle(color: V3.rating)),
            ],
          ],
        ),
        const SizedBox(height: 6),
        Text(
          item.text,
          style: const TextStyle(
            fontSize: 15,
            height: 1.5,
            color: V3.textPrimary,
          ),
        ),
        const SizedBox(height: 8),
        DefaultTextStyle(
          style: const TextStyle(color: V3.textTertiary, fontSize: 12),
          child: Wrap(
            spacing: 6,
            children: [
              if (date != null)
                Text(MaterialLocalizations.of(context).formatCompactDate(date)),
              const Icon(
                Icons.thumb_up_outlined,
                size: 14,
                color: V3.textTertiary,
              ),
              Text('${item.likes}'),
            ],
          ),
        ),
        if (toggle != null)
          TextButton.icon(
            onPressed: toggle,
            style: TextButton.styleFrom(foregroundColor: V3.textSecondary),
            icon: Icon(
              expanded ? Icons.expand_less : Icons.expand_more,
              size: 18,
            ),
            label: Text(
              expanded
                  ? tr('收起回复')
                  : item.replies == 1
                  ? tr('展开 1 条回复')
                  : tr('展开 {0} 条回复', [item.replies]),
            ),
          ),
      ],
    );
  }
}
