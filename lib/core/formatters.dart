import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;

final DateFormat _dateTime = DateFormat('MMM d, yyyy · HH:mm');
final DateFormat _shortDate = DateFormat('MMM d, HH:mm');
final NumberFormat _compact = NumberFormat.compact();

String formatDateTime(DateTime? value) => value == null ? '—' : _dateTime.format(value.toLocal());
String formatShortDate(DateTime? value) => value == null ? '—' : _shortDate.format(value.toLocal());
String formatBytes(num? bytes) {
  if (bytes == null) return '—';
  if (bytes < 1024) return '${bytes.toInt()} B';
  final units = ['KB', 'MB', 'GB', 'TB'];
  double value = bytes / 1024;
  var unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit++;
  }
  return '${value.toStringAsFixed(value >= 100 ? 0 : value >= 10 ? 1 : 2)} ${units[unit]}';
}

String formatCount(num? value) => value == null ? '—' : _compact.format(value);
String formatPercent(double? value) => value == null ? '' : '${(value.clamp(0, 1) * 100).toStringAsFixed(0)}%';
String posixBasename(String path) => p.posix.basename(path);
String posixDirname(String path) => p.posix.dirname(path);
String posixJoin(String a, String b) => p.posix.join(a, b);
String formatMode(int mode) => (mode & 0x1ff).toRadixString(8).padLeft(3, '0');
String formatDuration(Duration? d) {
  if (d == null) return '—';
  if (d.inSeconds < 1) return '${d.inMilliseconds} ms';
  if (d.inMinutes < 1) return '${d.inSeconds}s';
  return '${d.inMinutes}m ${d.inSeconds % 60}s';
}
