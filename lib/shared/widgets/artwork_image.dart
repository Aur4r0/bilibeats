import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../core/design_system/tokens.dart';

/// Displays track or avatar artwork with Bilibili anti-hotlink headers and a
/// styled rounded placeholder on missing URL or load failure.
class ArtworkImage extends StatelessWidget {
  const ArtworkImage({
    super.key,
    required this.url,
    required this.size,
    this.borderRadius = 8,
    this.fit = BoxFit.cover,
    this.placeholderIcon = Icons.music_note_rounded,
    this.imageProviderOverride,
  });

  /// Key attached to the placeholder/fallback box for widget tests.
  static const placeholderKey = ValueKey<String>('artwork_image_placeholder');

  /// Referer header required by Bilibili `hdslb.com` image CDNs.
  static const String bilibiliReferer = 'https://www.bilibili.com/';

  /// Desktop browser User-Agent paired with [bilibiliReferer].
  static const String bilibiliUserAgent =
      'Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36';

  /// Default HTTP headers attached to every [NetworkImage] request.
  static const Map<String, String> defaultHeaders = <String, String>{
    'Referer': bilibiliReferer,
    'User-Agent': bilibiliUserAgent,
  };

  final String? url;
  final double size;
  final double borderRadius;
  final BoxFit fit;
  final IconData placeholderIcon;
  final ImageProvider<Object>? imageProviderOverride;

  String? _normalizeUrl(String? raw) {
    final trimmed = raw?.trim();
    if (trimmed == null || trimmed.isEmpty) {
      return null;
    }
    if (trimmed.startsWith('//')) {
      return 'https:$trimmed';
    }
    return trimmed;
  }

  Widget _buildPlaceholder(BuildContext context) {
    final tokens = BiliBeatsTokens.of(context);
    final iconSize = math.max(12.0, math.min(size * 0.44, 48.0));
    return DecoratedBox(
      key: placeholderKey,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: <Color>[
            tokens.bgSurface,
            Color.alphaBlend(
              tokens.accentSoft.withValues(alpha: 0.45),
              tokens.bgSurface,
            ),
          ],
        ),
      ),
      child: Center(
        child: Icon(
          placeholderIcon,
          size: iconSize,
          color: tokens.textTertiary,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = BiliBeatsTokens.of(context);
    final radius = BorderRadius.circular(borderRadius);
    final override = imageProviderOverride;
    final normalizedUrl = _normalizeUrl(url);

    final dpr = MediaQuery.devicePixelRatioOf(context);
    final rawCacheWidth = size * dpr * 1.5;
    final cacheWidth = rawCacheWidth.isFinite
        ? rawCacheWidth.round().clamp(64, 1024)
        : 256;

    Widget content;
    if (override != null) {
      content = Image(
        image: ResizeImage.resizeIfNeeded(cacheWidth, null, override),
        width: size,
        height: size,
        fit: fit,
        gaplessPlayback: true,
        errorBuilder: (context, error, stackTrace) => _buildPlaceholder(context),
      );
    } else if (normalizedUrl == null) {
      content = _buildPlaceholder(context);
    } else {
      content = Image.network(
        normalizedUrl,
        width: size,
        height: size,
        cacheWidth: cacheWidth,
        fit: fit,
        gaplessPlayback: true,
        headers: defaultHeaders,
        loadingBuilder: (context, child, loadingProgress) {
          if (loadingProgress == null) {
            return child;
          }
          return _buildPlaceholder(context);
        },
        errorBuilder: (context, error, stackTrace) => _buildPlaceholder(context),
      );
    }

    return SizedBox(
      width: size,
      height: size,
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: radius,
          border: Border.all(color: tokens.hairline, width: 0.75),
        ),
        child: ClipRRect(
          borderRadius: radius,
          child: content,
        ),
      ),
    );
  }
}
