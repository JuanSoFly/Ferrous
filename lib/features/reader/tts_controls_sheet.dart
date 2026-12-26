import 'package:flutter/material.dart';
import 'package:ferrous/core/constants/e_ink_tokens.dart';
import 'package:ferrous/core/theme/app_ambiance_theme.dart';
import 'package:ferrous/core/widgets/ambiance/ambiance_controls.dart';
import 'package:ferrous/core/widgets/ambiance/ambiance_surfaces.dart';
import 'package:ferrous/data/services/tts_service.dart';
import 'package:ferrous/data/models/tts_highlight_mode.dart';
import 'package:ferrous/data/models/tts_highlight_style.dart';

class TtsControlsSheet extends StatelessWidget {
  final TtsService ttsService;
  final String textToSpeak;
  final String Function()? resolveTextToSpeak;
  final bool isTextLoading;
  final String emptyTextMessage;
  final bool isContinuous;
  final ValueChanged<bool>? onContinuousChanged;
  final bool isFollowMode;
  final ValueChanged<bool>? onFollowModeChanged;
  final bool isTapToStart;
  final ValueChanged<bool>? onTapToStartChanged;
  final VoidCallback? onStart;
  final VoidCallback? onStop;
  final VoidCallback? onPause;
  final VoidCallback onClose;
  final ValueChanged<double>? onRateChanged;
  final TtsHighlightMode highlightMode;
  final ValueChanged<TtsHighlightMode>? onHighlightModeChanged;
  final TtsHighlightStyle highlightStyle;
  final ValueChanged<TtsHighlightStyle>? onHighlightStyleChanged;

  const TtsControlsSheet({
    super.key,
    required this.ttsService,
    required this.textToSpeak,
    this.resolveTextToSpeak,
    this.isTextLoading = false,
    this.emptyTextMessage = 'No readable text to speak.',
    this.isContinuous = true,
    this.onContinuousChanged,
    this.isFollowMode = true,
    this.onFollowModeChanged,
    this.isTapToStart = true,
    this.onTapToStartChanged,
    this.onStart,
    this.onStop,
    this.onPause,
    required this.onClose,
    this.onRateChanged,
    this.highlightMode = TtsHighlightMode.word,
    this.onHighlightModeChanged,
    this.highlightStyle = TtsHighlightStyle.softPill,
    this.onHighlightStyleChanged,
  });

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: ttsService,
      builder: (context, _) {
        final isPlaying = ttsService.state == TtsState.playing;
        final isPaused = ttsService.state == TtsState.paused;
        final theme = Theme.of(context);
        final colorScheme = theme.colorScheme;

        return AmbianceSheetFrame(
          showDragHandle: false,
          child: SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // Top Status & Close Row
                  Row(
                    children: [
                      Icon(
                        isPlaying ? Icons.volume_up : (isPaused ? Icons.volume_mute : Icons.volume_off),
                        size: 16,
                        color: isPlaying ? colorScheme.primary : colorScheme.onSurfaceVariant,
                      ),
                      const SizedBox(width: 8),
                      Text(
                        isPlaying ? 'Reading Aloud' : (isPaused ? 'Reading Paused' : 'Text to Speech'),
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.bold,
                          color: isPlaying ? colorScheme.primary : colorScheme.onSurfaceVariant,
                        ),
                      ),
                      if (isTextLoading) ...[
                        const SizedBox(width: 8),
                        const SizedBox(
                          width: 12,
                          height: 12,
                          child: CircularProgressIndicator(strokeWidth: 1.5),
                        ),
                      ],
                      const Spacer(),
                      IconButton(
                        icon: const Icon(Icons.close, size: 18),
                        visualDensity: VisualDensity.compact,
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(),
                        onPressed: () async {
                          onRateChanged?.call(ttsService.rate);
                          onStop?.call();
                          await ttsService.stop();
                          onClose();
                        },
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),

                  // Playback and Speed Row
                  Row(
                    children: [
                      // Play/Pause
                      IconButton.filled(
                        icon: Icon(isPlaying ? Icons.pause : Icons.play_arrow, size: 22),
                        onPressed: () async {
                          if (isTextLoading) return;
                          if (isPlaying) {
                            onPause?.call();
                            await ttsService.pause();
                            return;
                          }
                          if (isPaused && ttsService.canResume) {
                            await ttsService.resume();
                            return;
                          }
                          final speakText = (resolveTextToSpeak?.call() ?? textToSpeak).trim();
                          if (speakText.isEmpty) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(content: Text(emptyTextMessage)),
                            );
                            return;
                          }
                          if (onStart != null) {
                            onStart!();
                          } else {
                            await ttsService.speak(speakText);
                          }
                        },
                        style: IconButton.styleFrom(
                          minimumSize: const Size(44, 44),
                          padding: EdgeInsets.zero,
                        ),
                      ),
                      const SizedBox(width: 8),
                      // Stop
                      IconButton.filledTonal(
                        icon: const Icon(Icons.stop, size: 20),
                        onPressed: () async {
                          onStop?.call();
                          await ttsService.stop();
                        },
                        style: IconButton.styleFrom(
                          minimumSize: const Size(44, 44),
                          padding: EdgeInsets.zero,
                          backgroundColor: colorScheme.surfaceContainerHigh,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Container(
                        width: 1,
                        height: 24,
                        color: colorScheme.outlineVariant.withValues(alpha: 0.5),
                      ),
                      const SizedBox(width: 12),
                      // Speed Label
                      Text(
                        '${ttsService.rate.toStringAsFixed(1)}x',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.bold,
                          color: colorScheme.primary,
                        ),
                      ),
                      // Speed Slider
                      Expanded(
                        child: AmbianceSlider(
                          value: ttsService.rate.clamp(0.5, 2.0),
                          min: 0.5,
                          max: 2.0,
                          divisions: 15,
                          onChanged: (value) {
                            ttsService.setRate(value, immediateRestart: false);
                          },
                          onChangeEnd: (value) {
                            ttsService.setRate(value, immediateRestart: true);
                            onRateChanged?.call(value);
                          },
                        ),
                      ),
                    ],
                  ),

                  // Highlight Mode Selector Row (Word vs Sentence)
                  if (onHighlightModeChanged != null) ...[
                    const SizedBox(height: 6),
                    Row(
                      children: [
                        Icon(
                          Icons.short_text,
                          size: 13,
                          color: colorScheme.onSurfaceVariant,
                        ),
                        const SizedBox(width: 6),
                        SizedBox(
                          width: 62,
                          child: Text(
                            'Highlight:',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.bold,
                              color: colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Wrap(
                            spacing: 6,
                            runSpacing: 4,
                            children: [
                              _buildOptionChip(
                                context,
                                label: 'Word',
                                isSelected: highlightMode == TtsHighlightMode.word,
                                onTap: () => onHighlightModeChanged!(TtsHighlightMode.word),
                              ),
                              _buildOptionChip(
                                context,
                                label: 'Sentence',
                                isSelected: highlightMode == TtsHighlightMode.sentence,
                                onTap: () => onHighlightModeChanged!(TtsHighlightMode.sentence),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ],

                  // Highlight Style Selector Row
                  if (onHighlightStyleChanged != null) ...[
                    const SizedBox(height: 6),
                    Row(
                      children: [
                        Icon(
                          Icons.brush,
                          size: 13,
                          color: colorScheme.onSurfaceVariant,
                        ),
                        const SizedBox(width: 6),
                        SizedBox(
                          width: 62,
                          child: Text(
                            'Style:',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.bold,
                              color: colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Wrap(
                            spacing: 6,
                            runSpacing: 4,
                            children: [
                              _buildOptionChip(
                                context,
                                label: 'Pill',
                                isSelected: highlightStyle == TtsHighlightStyle.softPill,
                                onTap: () => onHighlightStyleChanged!(TtsHighlightStyle.softPill),
                              ),
                              _buildOptionChip(
                                context,
                                label: 'Line',
                                isSelected: highlightStyle == TtsHighlightStyle.underline,
                                onTap: () => onHighlightStyleChanged!(TtsHighlightStyle.underline),
                              ),
                              _buildOptionChip(
                                context,
                                label: 'Classic',
                                isSelected: highlightStyle == TtsHighlightStyle.classicClean,
                                onTap: () => onHighlightStyleChanged!(TtsHighlightStyle.classicClean),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ],

                  // Toggle Options Row
                  if (onContinuousChanged != null ||
                      onTapToStartChanged != null ||
                      onFollowModeChanged != null) ...[
                    const SizedBox(height: 6),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        if (onContinuousChanged != null)
                          Expanded(
                            child: Padding(
                              padding: const EdgeInsets.only(right: 4.0),
                              child: _buildCompactToggle(
                                context,
                                icon: Icons.repeat,
                                label: 'Auto-Advance',
                                value: isContinuous,
                                onChanged: onContinuousChanged!,
                              ),
                            ),
                          ),
                        if (onFollowModeChanged != null)
                          Expanded(
                            child: Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 2.0),
                              child: _buildCompactToggle(
                                context,
                                icon: Icons.center_focus_strong,
                                label: 'Auto-Scroll',
                                value: isFollowMode,
                                onChanged: onFollowModeChanged!,
                              ),
                            ),
                          ),
                        if (onTapToStartChanged != null)
                          Expanded(
                            child: Padding(
                              padding: const EdgeInsets.only(left: 4.0),
                              child: _buildCompactToggle(
                                context,
                                icon: Icons.touch_app,
                                label: 'Double Tap',
                                value: isTapToStart,
                                onChanged: onTapToStartChanged!,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildCompactToggle(
    BuildContext context, {
    required IconData icon,
    required String label,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final ambiance = context.ambiance;
    final isEInk = ambiance.isEInk;
    final radius = BorderRadius.circular(ambiance.radius.control);

    return InkWell(
      onTap: () => onChanged(!value),
      borderRadius: radius,
      child: AnimatedContainer(
        duration: ambiance.motion.effectiveDuration(
          context,
          ambiance.motion.microDuration,
        ),
        curve: ambiance.motion.enterCurve,
        padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
        decoration: BoxDecoration(
          color: isEInk
              ? (value ? EInkTokens.carbonInk : EInkTokens.paperSurface)
              : (value
                  ? colorScheme.primary.withValues(alpha: 0.16)
                  : ambiance.surface.secondarySurface),
          borderRadius: radius,
          border: Border.all(
            color: isEInk
                ? EInkTokens.carbonInk
                : (value
                    ? ambiance.surface.activeBorderColor
                    : ambiance.surface.borderColor),
            width: value
                ? ambiance.surface.structuralBorderWidth
                : ambiance.surface.hairlineBorderWidth,
          ),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              icon,
              size: 14,
              color: isEInk
                  ? (value ? EInkTokens.paperSurface : EInkTokens.carbonInk)
                  : (value ? colorScheme.primary : colorScheme.onSurfaceVariant),
            ),
            const SizedBox(width: 4),
            Flexible(
              child: Text(
                label,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 10,
                  fontWeight: value ? FontWeight.bold : FontWeight.w600,
                  color: isEInk
                      ? (value ? EInkTokens.paperSurface : EInkTokens.carbonInk)
                      : (value ? colorScheme.primary : colorScheme.onSurfaceVariant),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildOptionChip(
    BuildContext context, {
    required String label,
    required bool isSelected,
    required VoidCallback onTap,
  }) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final ambiance = context.ambiance;
    final isEInk = ambiance.isEInk;
    final radius = BorderRadius.circular(ambiance.radius.control);

    return InkWell(
      onTap: onTap,
      borderRadius: radius,
      child: AnimatedContainer(
        duration: ambiance.motion.effectiveDuration(
          context,
          ambiance.motion.microDuration,
        ),
        curve: ambiance.motion.enterCurve,
        padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 10),
        decoration: BoxDecoration(
          color: isEInk
              ? (isSelected ? EInkTokens.carbonInk : EInkTokens.paperSurface)
              : (isSelected
                  ? colorScheme.primary.withValues(alpha: 0.16)
                  : ambiance.surface.secondarySurface),
          borderRadius: radius,
          border: Border.all(
            color: isEInk
                ? EInkTokens.carbonInk
                : (isSelected
                    ? ambiance.surface.activeBorderColor
                    : ambiance.surface.borderColor),
            width: isSelected
                ? ambiance.surface.structuralBorderWidth
                : ambiance.surface.hairlineBorderWidth,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 10,
            fontWeight: isSelected ? FontWeight.bold : FontWeight.w600,
            color: isEInk
                ? (isSelected ? EInkTokens.paperSurface : EInkTokens.carbonInk)
                : (isSelected ? colorScheme.primary : colorScheme.onSurfaceVariant),
          ),
        ),
      ),
    );
  }
}
