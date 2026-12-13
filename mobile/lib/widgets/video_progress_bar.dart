import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:video_player/video_player.dart';

/// Played and buffered progress of a video, drawn in white for the overlay
/// at the bottom of the video players. Dragging or tapping it seeks.
///
/// It replaces video_player's VideoProgressIndicator, which builds its bars
/// from the deprecated package:flutter/material.dart.
class VideoProgressBar extends StatelessWidget {
  const VideoProgressBar(this.controller, {super.key});

  final VideoPlayerController controller;

  static const _playedColor = Colors.white;
  static const _bufferedColor = Colors.white38;
  static const _backgroundColor = Colors.white24;

  @override
  Widget build(BuildContext context) {
    return VideoScrubber(
      controller: controller,
      child: Padding(
        padding: const EdgeInsets.only(top: 5),
        child: ValueListenableBuilder<VideoPlayerValue>(
          valueListenable: controller,
          builder: (context, value, _) {
            if (!value.isInitialized) {
              return const LinearProgressIndicator(
                valueColor: AlwaysStoppedAnimation(_playedColor),
                backgroundColor: _backgroundColor,
              );
            }
            final duration = value.duration.inMilliseconds;
            final buffered = value.buffered
                .map((range) => range.end.inMilliseconds)
                .fold(0, math.max);
            return Stack(
              fit: StackFit.passthrough,
              children: [
                LinearProgressIndicator(
                  value: duration == 0 ? 0 : buffered / duration,
                  valueColor: const AlwaysStoppedAnimation(_bufferedColor),
                  backgroundColor: _backgroundColor,
                ),
                LinearProgressIndicator(
                  value: duration == 0
                      ? 0
                      : value.position.inMilliseconds / duration,
                  valueColor: const AlwaysStoppedAnimation(_playedColor),
                  backgroundColor: Colors.transparent,
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
