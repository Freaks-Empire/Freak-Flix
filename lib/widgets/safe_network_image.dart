/// lib/widgets/safe_network_image.dart
library;

import 'package:material_ui/material_ui.dart';

/// Network image that fails gracefully and shows a placeholder on 404/other errors.
class SafeNetworkImage extends StatelessWidget {
  final String? url;
  final double? width;
  final double? height;
  final BoxFit fit;
  final BorderRadius? borderRadius;

  const SafeNetworkImage({
    super.key,
    required this.url,
    this.width,
    this.height,
    this.fit = BoxFit.cover,
    this.borderRadius,
    this.errorBuilder,
  });

  final Widget Function(BuildContext, Object, StackTrace?)? errorBuilder;

  @override
  Widget build(BuildContext context) {
    final radius = borderRadius ?? BorderRadius.circular(12);

    // No URL or invalid scheme? Just show placeholder.
    if (url == null || url!.isEmpty || !url!.startsWith('http')) {
      return _buildPlaceholder(radius);
    }

    final image = Image.network(
      url!,
      width: width,
      height: height,
      fit: fit,
      loadingBuilder: (context, child, progress) {
        if (progress == null) return child;
        return Center(
          child: SizedBox(
            width: 20,
            height: 20,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              value: progress.expectedTotalBytes != null
                  ? progress.cumulativeBytesLoaded /
                      (progress.expectedTotalBytes ?? 1)
                  : null,
            ),
          ),
        );
      },
      errorBuilder: (context, error, stackTrace) {
        if (errorBuilder != null) {
          return errorBuilder!(context, error, stackTrace);
        }
        return _buildPlaceholder(radius);
      },
    );

    return ClipRRect(
      borderRadius: radius,
      child: image,
    );
  }

  Widget _buildPlaceholder(BorderRadius radius) {
    return ClipRRect(
      borderRadius: radius,
      child: Container(
        width: width,
        height: height,
        color: Colors.grey.shade900,
        child: Icon(
          Icons.broken_image_rounded,
          color: Colors.grey.shade600,
          size: 32,
        ),
      ),
    );
  }
}
