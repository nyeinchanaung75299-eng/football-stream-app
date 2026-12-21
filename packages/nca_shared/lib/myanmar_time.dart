// Shared Admin/Viewer copy (Q3-20); per-app files re-export this.
const myanmarOffset = Duration(hours: 6, minutes: 30);
DateTime myanmarTime(DateTime instant) => instant.toUtc().add(myanmarOffset);
DateTime myanmarWallToUtc(DateTime wall) => DateTime.utc(
        wall.year, wall.month, wall.day, wall.hour, wall.minute, wall.second)
    .subtract(myanmarOffset);

/// Standard MMT label for operator-facing times (A-89), e.g.
/// `21 Dec, 7:30 PM MMT`. No intl dependency so services can use it.
String myanmarLabel(DateTime instant) {
  final t = myanmarTime(instant);
  const months = ['Jan','Feb','Mar','Apr','May','Jun','Jul','Aug','Sep','Oct','Nov','Dec'];
  final hour12 = t.hour % 12 == 0 ? 12 : t.hour % 12;
  final minute = t.minute.toString().padLeft(2, '0');
  final ampm = t.hour < 12 ? 'AM' : 'PM';
  return '${t.day} ${months[t.month - 1]}, $hour12:$minute $ampm MMT';
}
