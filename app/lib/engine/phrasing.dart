/// Sinh câu cảnh báo đọc bằng TTS (tiếng Việt / tiếng Anh).
///
/// Nguyên tắc: ngắn - nhất quán - không tạo cảm giác an toàn giả.
/// Khi vượt ngân sách lời nói thì **rút thông tin theo thang ưu tiên**, không
/// bao giờ cắt chữ giữa chừng (bản cũ cắt mất "nhanh" trong "đang tới rất nhanh").
/// Port từ `alerting/phrasing.py` của oracle Python, đối chiếu từng câu bằng
/// `phrasing.jsonl.gz`.
library;

import 'class_spec.dart';
import 'geometry.dart';
import 'risk.dart';

/// Ngân sách tiếng Việt tính bằng **âm tiết** (mỗi từ viết rời là một âm tiết,
/// "pa-tin" là hai); tiếng Anh tính bằng số từ.
const int maxSyllablesVi = 12;
const int maxWordsEn = 9;

const Map<Zone, String> zoneVi = {
  Zone.left: 'bên trái',
  Zone.right: 'bên phải',
  Zone.center: 'phía trước',
};
const Map<Zone, String> zoneEn = {
  Zone.left: 'on your left',
  Zone.right: 'on your right',
  Zone.center: 'ahead',
};

/// Cách nói khoảng cách theo dải - dùng "bước" cho dễ hình dung.
String bandVi(Band b) => switch (b) {
  Band.near => 'rất gần',
  Band.mid => 'cách hai bước',
  Band.far => 'phía xa',
  Band.ignore => '',
};

String bandEn(Band b) => switch (b) {
  Band.near => 'very close',
  Band.mid => 'two steps away',
  Band.far => 'far ahead',
  Band.ignore => '',
};

/// Từ mào đầu theo mức - thống nhất để người dùng phản xạ.
String leadVi(Tier t) => switch (t) {
  Tier.critical => 'Dừng lại.',
  Tier.warning => 'Cẩn thận.',
  _ => '',
};

String leadEn(Tier t) => switch (t) {
  Tier.critical => 'Stop.',
  Tier.warning => 'Careful.',
  _ => '',
};

/// Đuôi câu diễn đạt vật đang tiến lại, ưu tiên dài -> ngắn.
const List<String> motionVi = ['đang tới rất nhanh', 'đang tới'];
const List<String> motionEn = ['approaching fast', 'approaching'];

/// Tên rút gọn cho lớp có tên dài, chỉ dùng khi câu vượt ngân sách.
const Map<String, String> shortVi = {'skateboard': 'ván trượt'};

const String clearVi = 'Đã qua.';
const String clearEn = 'Cleared.';
const String noVisionVi = 'Chưa thấy vật cản.';
const String noVisionEn = 'No obstacles detected yet.';
const String disclaimerVi =
    'Ứng dụng chỉ hỗ trợ nhận biết, không đảm bảo an toàn. '
    'Gậy vẫn là công cụ chính.';
const String disclaimerEn =
    'This app only adds awareness. It does not guarantee safety. '
    'Keep using your cane.';

/// Một ứng viên cảnh báo, đã qua RiskEngine.
class Subject {
  const Subject({
    required this.key,
    required this.nameVi,
    required this.nameEn,
    required this.zone,
    required this.band,
    required this.tier,
    required this.meters,
    this.closing = false,
    this.overhead = false,
    this.low = false,
  });

  factory Subject.fromSpec(
    ClassSpec spec,
    Zone zone,
    Band band,
    Tier tier,
    double meters, {
    bool closing = false,
    bool overhead = false,
  }) => Subject(
    key: spec.key,
    nameVi: spec.vi,
    nameEn: spec.en,
    zone: zone,
    band: band,
    tier: tier,
    meters: meters,
    closing: closing,
    overhead: overhead,
    low: spec.lowObstacle,
  );

  final String key;
  final String nameVi;
  final String nameEn;
  final Zone zone;
  final Band band;
  final Tier tier;
  final double meters;
  final bool closing;
  final bool overhead;
  final bool low;

  String get displayName => nameVi;
}

List<String> _words(String text) {
  final t = text.trim();
  if (t.isEmpty) return const [];
  return t.split(RegExp(r'\s+'));
}

/// Độ dài câu theo đúng đơn vị mà TTS tốn thời gian đọc.
int budgetOf(String text, [String lang = 'vi']) {
  final words = _words(text);
  if (lang.toLowerCase().startsWith('en')) return words.length;
  var syllables = 0;
  for (final w in words) {
    syllables += w.split('-').length;
  }
  return syllables;
}

int limitFor(String lang) =>
    lang.toLowerCase().startsWith('en') ? maxWordsEn : maxSyllablesVi;

bool withinBudget(String text, [String lang = 'vi']) =>
    budgetOf(text, lang) <= limitFor(lang);

String _cap(String word) =>
    word.isEmpty ? word : word[0].toUpperCase() + word.substring(1);

String _ensurePeriod(String text) {
  final t = text.trim();
  if (t.isEmpty) return t;
  final last = t[t.length - 1];
  return (last == '.' || last == '!' || last == '?') ? t : '$t.';
}

String _join(String lead, String body) =>
    [lead, body].where((p) => p.trim().isNotEmpty).join(' ').trim();

/// Một vật cản -> một câu trọn vẹn. Thang rút thông tin:
/// [mào đầu] [dạng vật] [tên] [hướng] [khoảng cách/chuyển động].
String alertText(Subject s, [String lang = 'vi']) {
  final en = lang.toLowerCase().startsWith('en');
  final lead = en ? leadEn(s.tier) : leadVi(s.tier);
  final limit = limitFor(lang);
  final bodies = en ? _candidatesEn(s) : _candidatesVi(s);
  for (final body in bodies) {
    final text = _ensurePeriod(_join(lead, _cap(body)));
    if (budgetOf(text, lang) <= limit) return text;
  }
  // phao cuối: mọi phương án của thang rút đều vẫn dài
  return _trim(_ensurePeriod(_join(lead, _cap(bodies.last))), limit);
}

/// Cụm chỉ dạng vật theo thứ tự ưu tiên; rỗng = không có modifier.
List<String> _modifiersVi(Subject s) {
  if (s.overhead) return const ['vật cản trên cao', 'trên cao'];
  if (s.low && s.band == Band.near) return const ['vật thấp', ''];
  return const [''];
}

List<String> _tailsVi(Subject s) {
  if (s.tier == Tier.critical && s.closing) {
    return [...motionVi, bandVi(s.band), ''];
  }
  if (s.tier != Tier.info && bandVi(s.band).isNotEmpty) {
    return [bandVi(s.band), ''];
  }
  return const [''];
}

List<String> _tailsEn(Subject s) {
  if (s.tier == Tier.critical && s.closing) {
    return [...motionEn, bandEn(s.band), ''];
  }
  if (s.tier != Tier.info && bandEn(s.band).isNotEmpty) {
    return [bandEn(s.band), ''];
  }
  return const [''];
}

List<String> _names(Subject s, bool en) {
  final name = en ? s.nameEn : s.nameVi;
  if (en) return [name];
  final short = shortVi[s.key];
  if (short != null && short != name) return [name, short];
  return [name];
}

List<String> _candidatesVi(Subject s) {
  final zone = zoneVi[s.zone]!;
  final out = <String>[];
  for (final mod in _modifiersVi(s)) {
    for (final name in _names(s, false)) {
      for (final tail in _tailsVi(s)) {
        final head = mod.isEmpty ? name : '$mod, $name';
        final body = '$head $zone';
        out.add(tail.isEmpty ? body : '$body, $tail');
      }
    }
  }
  return out.toSet().toList();
}

/// Tiếng Anh không dùng dấu phẩy giữa cụm để câu đọc tự nhiên hơn.
List<String> _candidatesEn(Subject s) {
  final zone = zoneEn[s.zone]!;
  final mods = s.overhead
      ? const ['Overhead']
      : (s.low && s.band == Band.near ? const ['Low', ''] : const ['']);
  final out = <String>[];
  for (final mod in mods) {
    for (final name in _names(s, true)) {
      for (final tail in _tailsEn(s)) {
        final head = mod.isEmpty ? name : '$mod $name';
        final body = '$head $zone';
        out.add(tail.isEmpty ? body : '$body $tail');
      }
    }
  }
  return out.toSet().toList();
}

/// Phao cuối: không câu nào được vượt ngân sách lời nói.
String _trim(String text, int limit) {
  final words = _words(text);
  if (words.length <= limit) return text;
  return _ensurePeriod(words.sublist(0, limit).join(' '));
}

/// Câu cảnh báo **theo hướng đi** cho vật ở mức CẨN THẬN đang tiến lại gần:
/// "Cẩn thận. Xe máy bên trái, đang tới."
///
/// `alertText` chỉ nói chuyển động khi mức khẩn cấp (đã đối chiếu oracle nên không
/// sửa). Hàm này bổ sung đúng khoảng trống đó: vật ở mức cẩn thận mà đang đóng
/// khoảng cách thì người nghe cần biết nó đang tới và từ hướng nào, không chỉ
/// "cách hai bước". Các mệnh đề dùng ở đây đều có sẵn trong gói giọng VieNeu.
///
/// Trả `null` khi không áp dụng (không phải mức cẩn thận, vật không tiến lại,
/// vật trên cao) hoặc câu vượt ngân sách lời nói.
String? approachText(Subject s, [String lang = 'vi']) {
  if (s.tier != Tier.warning || !s.closing || s.overhead) return null;
  final en = lang.toLowerCase().startsWith('en');
  final lead = en ? leadEn(s.tier) : leadVi(s.tier);
  final body = en
      ? '${s.nameEn} ${zoneEn[s.zone]!} ${motionEn.last}'
      : '${s.nameVi} ${zoneVi[s.zone]!}, ${motionVi.last}';
  final text = _ensurePeriod(_join(lead, _cap(body)));
  return budgetOf(text, lang) <= limitFor(lang) ? text : null;
}

String clearText([String lang = 'vi']) =>
    lang.toLowerCase().startsWith('en') ? clearEn : clearVi;

/// Trả lời truy vấn "quanh tôi có gì": tối đa 3 vật, gộp một câu.
String summarize(List<Subject> subjects, [String lang = 'vi']) {
  final en = lang.toLowerCase().startsWith('en');
  if (subjects.isEmpty) return en ? noVisionEn : noVisionVi;
  // sắp xếp ổn định theo (-tier, meters) giống Python sorted()
  final indexed = [
    for (var i = 0; i < subjects.length; i++) (subjects[i], i),
  ];
  indexed.sort((a, b) {
    final byTier = -a.$1.tier.rank.compareTo(b.$1.tier.rank);
    if (byTier != 0) return byTier;
    final byMeters = a.$1.meters.compareTo(b.$1.meters);
    return byMeters != 0 ? byMeters : a.$2.compareTo(b.$2);
  });
  final top = indexed.take(3).map((e) => e.$1);
  final zoneMap = en ? zoneEn : zoneVi;
  final frags = [
    for (final s in top)
      _joinWords([
        en ? s.nameEn : s.nameVi,
        zoneMap[s.zone]!,
        en ? bandEn(s.band) : bandVi(s.band),
      ]),
  ];
  final n = frags.length;
  final text = en
      ? '$n object${n > 1 ? 's' : ''}: ${frags.join('; ')}'
      : '${_viCount(n)} vật cản: ${frags.join('; ')}';
  return _ensurePeriod(text);
}

String _joinWords(List<String> parts) =>
    parts.where((p) => p.trim().isNotEmpty).join(' ').replaceAll(RegExp(r'\s+'), ' ').trim();

String _viCount(int n) => switch (n) { 1 => 'Một', 2 => 'Hai', 3 => 'Ba', _ => '$n' };
