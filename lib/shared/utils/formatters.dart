/// Formats a duration in milliseconds as `m:ss` or `h:mm:ss`.
String formatDurationMs(int ms) {
  final safeMs = ms < 0 ? 0 : ms;
  return formatDurationSecs(safeMs ~/ 1000);
}

/// Formats a duration in seconds as `m:ss` or `h:mm:ss`.
String formatDurationSecs(int secs) {
  final safeSecs = secs < 0 ? 0 : secs;
  final hours = safeSecs ~/ 3600;
  final minutes = (safeSecs % 3600) ~/ 60;
  final seconds = safeSecs % 60;
  final ss = seconds.toString().padLeft(2, '0');
  if (hours > 0) {
    final mm = minutes.toString().padLeft(2, '0');
    return '$hours:$mm:$ss';
  }
  return '$minutes:$ss';
}
