/// Exact representations of SQL Server values that have no lossless Dart
/// equivalent. Each `toString()` matches how SSMS displays the value.
library;

/// `decimal`, `numeric`, `money` and `smallmoney` values, kept exact.
class SqlDecimal implements Comparable<SqlDecimal> {
  const SqlDecimal(this.unscaled, this.scale);

  /// The value without its decimal point: `123.45` is `12345` with scale 2.
  final BigInt unscaled;
  final int scale;

  factory SqlDecimal.parse(String text) {
    final s = text.trim();
    final negative = s.startsWith('-');
    final body = (negative || s.startsWith('+')) ? s.substring(1) : s;
    final dot = body.indexOf('.');
    final digits = dot < 0 ? body : body.replaceFirst('.', '');
    final scale = dot < 0 ? 0 : body.length - dot - 1;
    final value = BigInt.parse(digits.isEmpty ? '0' : digits);
    return SqlDecimal(negative ? -value : value, scale);
  }

  double toDouble() => double.parse(toString());

  @override
  String toString() {
    final negative = unscaled.isNegative;
    var digits = unscaled.abs().toString();
    if (scale == 0) return negative ? '-$digits' : digits;
    if (digits.length <= scale) digits = digits.padLeft(scale + 1, '0');
    final point = digits.length - scale;
    final text = '${digits.substring(0, point)}.${digits.substring(point)}';
    return negative ? '-$text' : text;
  }

  BigInt _scaledTo(int s) => unscaled * BigInt.from(10).pow(s - scale);

  @override
  int compareTo(SqlDecimal other) {
    final s = scale > other.scale ? scale : other.scale;
    return _scaledTo(s).compareTo(other._scaledTo(s));
  }

  @override
  bool operator ==(Object other) =>
      other is SqlDecimal && compareTo(other) == 0;

  @override
  int get hashCode {
    // Normalise trailing zeros so equal values hash equally.
    var u = unscaled;
    var s = scale;
    final ten = BigInt.from(10);
    while (s > 0 && u % ten == BigInt.zero) {
      u ~/= ten;
      s--;
    }
    return Object.hash(u, s);
  }
}

/// A `date` value (0001-01-01 through 9999-12-31).
class SqlDate implements Comparable<SqlDate> {
  const SqlDate(this.year, this.month, this.day);

  final int year;
  final int month;
  final int day;

  /// Days since 0001-01-01, the on-the-wire representation.
  factory SqlDate.fromDayNumber(int days) {
    // Algorithm from "civil_from_days" (H. Hinnant), shifted to 0001-01-01.
    final z = days + 306; // days since 0000-03-01
    final era = (z >= 0 ? z : z - 146096) ~/ 146097;
    final doe = z - era * 146097;
    final yoe = (doe - doe ~/ 1460 + doe ~/ 36524 - doe ~/ 146096) ~/ 365;
    final doy = doe - (365 * yoe + yoe ~/ 4 - yoe ~/ 100);
    final mp = (5 * doy + 2) ~/ 153;
    final d = doy - (153 * mp + 2) ~/ 5 + 1;
    final m = mp < 10 ? mp + 3 : mp - 9;
    final y = yoe + era * 400 + (m <= 2 ? 1 : 0);
    return SqlDate(y, m, d);
  }

  int get dayNumber {
    final y = month <= 2 ? year - 1 : year;
    final era = (y >= 0 ? y : y - 399) ~/ 400;
    final yoe = y - era * 400;
    final mp = month > 2 ? month - 3 : month + 9;
    final doy = (153 * mp + 2) ~/ 5 + day - 1;
    final doe = yoe * 365 + yoe ~/ 4 - yoe ~/ 100 + doy;
    return era * 146097 + doe - 306;
  }

  DateTime toDateTime({bool utc = false}) =>
      utc ? DateTime.utc(year, month, day) : DateTime(year, month, day);

  @override
  String toString() => '${_pad(year, 4)}-${_pad(month, 2)}-${_pad(day, 2)}';

  @override
  int compareTo(SqlDate other) => dayNumber.compareTo(other.dayNumber);

  @override
  bool operator ==(Object other) =>
      other is SqlDate &&
      other.year == year &&
      other.month == month &&
      other.day == day;

  @override
  int get hashCode => Object.hash(year, month, day);
}

/// A `time` value with up to 100ns precision.
class SqlTime implements Comparable<SqlTime> {
  const SqlTime(this.hour, this.minute, this.second,
      {this.nanosecond = 0, this.scale = 7});

  final int hour;
  final int minute;
  final int second;

  /// 0-999,999,999. SQL Server stores at most 100ns resolution.
  final int nanosecond;

  /// Number of fractional-second digits to display (0-7).
  final int scale;

  factory SqlTime.fromNanosecondsOfDay(int nanos, {int scale = 7}) {
    final totalSeconds = nanos ~/ 1000000000;
    return SqlTime(
      totalSeconds ~/ 3600,
      (totalSeconds ~/ 60) % 60,
      totalSeconds % 60,
      nanosecond: nanos % 1000000000,
      scale: scale,
    );
  }

  int get nanosecondsOfDay =>
      ((hour * 60 + minute) * 60 + second) * 1000000000 + nanosecond;

  @override
  String toString() {
    final base = '${_pad(hour, 2)}:${_pad(minute, 2)}:${_pad(second, 2)}';
    if (scale <= 0) return base;
    final fraction = _pad(nanosecond, 9).substring(0, scale.clamp(1, 7));
    return '$base.$fraction';
  }

  @override
  int compareTo(SqlTime other) =>
      nanosecondsOfDay.compareTo(other.nanosecondsOfDay);

  @override
  bool operator ==(Object other) =>
      other is SqlTime && other.nanosecondsOfDay == nanosecondsOfDay;

  @override
  int get hashCode => nanosecondsOfDay.hashCode;
}

/// A `datetime`, `smalldatetime` or `datetime2` value (no time zone).
class SqlDateTime implements Comparable<SqlDateTime> {
  const SqlDateTime(this.date, this.time);

  final SqlDate date;
  final SqlTime time;

  factory SqlDateTime.fromDateTime(DateTime dt, {int scale = 7}) => SqlDateTime(
        SqlDate(dt.year, dt.month, dt.day),
        SqlTime(dt.hour, dt.minute, dt.second,
            nanosecond: dt.millisecond * 1000000 + dt.microsecond * 1000,
            scale: scale),
      );

  /// Converts to a Dart [DateTime]. Sub-microsecond precision is dropped.
  DateTime toDateTime({bool utc = false}) {
    final micro = time.nanosecond ~/ 1000;
    return utc
        ? DateTime.utc(date.year, date.month, date.day, time.hour, time.minute,
            time.second, micro ~/ 1000, micro % 1000)
        : DateTime(date.year, date.month, date.day, time.hour, time.minute,
            time.second, micro ~/ 1000, micro % 1000);
  }

  @override
  String toString() => '$date $time';

  @override
  int compareTo(SqlDateTime other) {
    final c = date.compareTo(other.date);
    return c != 0 ? c : time.compareTo(other.time);
  }

  @override
  bool operator ==(Object other) =>
      other is SqlDateTime && other.date == date && other.time == time;

  @override
  int get hashCode => Object.hash(date, time);
}

/// A `datetimeoffset` value: local date/time plus its UTC offset.
class SqlDateTimeOffset implements Comparable<SqlDateTimeOffset> {
  const SqlDateTimeOffset(this.local, this.offsetMinutes);

  /// Date and time in the value's own offset (what SSMS shows).
  final SqlDateTime local;
  final int offsetMinutes;

  DateTime toUtc() =>
      local.toDateTime(utc: true).subtract(Duration(minutes: offsetMinutes));

  @override
  String toString() {
    final sign = offsetMinutes < 0 ? '-' : '+';
    final abs = offsetMinutes.abs();
    return '$local $sign${_pad(abs ~/ 60, 2)}:${_pad(abs % 60, 2)}';
  }

  @override
  int compareTo(SqlDateTimeOffset other) => toUtc().compareTo(other.toUtc());

  @override
  bool operator ==(Object other) =>
      other is SqlDateTimeOffset &&
      other.local == local &&
      other.offsetMinutes == offsetMinutes;

  @override
  int get hashCode => Object.hash(local, offsetMinutes);
}

String _pad(int v, int width) => v.toString().padLeft(width, '0');
