import 'package:flutter/material.dart';

import '../../app_language.dart';

enum PlaybackExit { back, details }

/// 只有剧集详情压入的播放页能直接返回详情。下载、直链和悬浮窗保留各自的返回行为。
class DetailPlaybackRoute extends MaterialPageRoute<PlaybackExit> {
  DetailPlaybackRoute({required super.builder});

  static bool available(BuildContext context) =>
      ModalRoute.of(context) is DetailPlaybackRoute;
}

class BackToDetailsButton extends StatelessWidget {
  const BackToDetailsButton({super.key, this.size = 44, this.overlay = true});

  final double size;
  final bool overlay;

  @override
  Widget build(BuildContext context) {
    final route = ModalRoute.of(context);
    if (route is! DetailPlaybackRoute) return const SizedBox.shrink();
    return IconButton(
      tooltip: tr('返回详情页'),
      icon: const Icon(Icons.arrow_back_rounded),
      style: IconButton.styleFrom(
        fixedSize: Size.square(size),
        backgroundColor: overlay ? Colors.black38 : null,
        foregroundColor: overlay ? Colors.white : null,
        shape: const CircleBorder(),
      ),
      onPressed: () {
        // 选集弹层还在或已开始退场时，不能误退栈中的其他页面。
        if (!route.isCurrent) return;
        Navigator.of(context).pop(PlaybackExit.details);
      },
    );
  }
}
