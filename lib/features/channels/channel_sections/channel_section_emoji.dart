import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../../shared/custom_emoji/custom_emoji.dart';
import '../../../shared/custom_emoji/custom_emoji_provider.dart';
import '../../../shared/emoji/native_emoji_glyph.dart';
import '../../../shared/custom_emoji/custom_emoji_render.dart';

/// A section icon in the shared Unicode or `:shortcode:` wire format.
class ChannelSectionEmoji extends ConsumerWidget {
  const ChannelSectionEmoji({
    super.key,
    required this.value,
    this.size = 16,
    this.fallback = const SizedBox.shrink(),
  });

  final String? value;
  final double size;
  final Widget fallback;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final emoji = value?.trim();
    if (emoji == null || emoji.isEmpty) return fallback;
    if (emoji.length >= 3 && emoji.startsWith(':') && emoji.endsWith(':')) {
      final url = ref.watch(
        customEmojiListProvider.select(
          (palette) => reactionEmojiUrl(emoji, palette),
        ),
      );
      if (url == null) return fallback;
      return ExcludeSemantics(
        child: CustomEmojiImage(
          shortcode: emoji.substring(1, emoji.length - 1),
          url: url,
          size: size,
          compact: true,
        ),
      );
    }

    return ExcludeSemantics(
      child: NativeEmojiGlyph(
        emoji: emoji,
        size: size,
        opticalBoxSize: size,
        centerInOpticalBox: true,
      ),
    );
  }
}
