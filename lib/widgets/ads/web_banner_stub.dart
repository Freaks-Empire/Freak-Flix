/// lib/widgets/ads/web_banner_stub.dart
/// Stub for non-web platforms - ads not available.
library;

import 'package:material_ui/material_ui.dart';

Widget buildBannerAd({double width = 728, double height = 90}) {
  return const SizedBox.shrink();
}

Future<void> showInterstitialAd(BuildContext context) async {
  // No ads on non-web platforms
}
