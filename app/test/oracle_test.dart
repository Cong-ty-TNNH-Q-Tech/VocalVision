/// Replay fixture sinh từ Python oracle và so sánh từng con số/chuỗi.
///
/// Chạy: flutter test test/oracle_test.dart
///
/// Fixture trong `test/fixtures/` là bản ghi vàng của oracle Python (81 lớp,
/// 1200 ca geometry, 1200 ca risk, 10584 câu nói, 8 kịch bản engine). Oracle đã
/// gỡ khỏi cây làm việc khi app chuyển sang chạy một mình trên FE; toàn bộ mã
/// Python vẫn nằm trong lịch sử git dưới tag `oracle-last`. Cần sinh lại số liệu
/// thì chạy từ thư mục `app/`:
///     git checkout oracle-last -- ../backend
///     python ../backend/tools/gen_flutter_fixtures.py
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:vocal_vision/engine/alert_engine.dart';
import 'package:vocal_vision/engine/class_spec.dart';
import 'package:vocal_vision/engine/classes_generated.dart';
import 'package:vocal_vision/engine/detection.dart';
import 'package:vocal_vision/engine/geometry.dart';
import 'package:vocal_vision/engine/phrasing.dart';
import 'package:vocal_vision/engine/risk.dart';
import 'package:vocal_vision/engine/settings.dart';

const double eps = 1e-9;

List<Map<String, dynamic>> loadFixture(String name) {
  final file = File('test/fixtures/$name.gz'); // name = 'classes.jsonl'
  if (!file.existsSync()) {
    throw StateError(
      'thiếu fixture ${file.path} - các file này được commit cùng repo; nếu mất '
      'thì khôi phục oracle bằng "git checkout oracle-last -- ../backend" rồi '
      'chạy "python ../backend/tools/gen_flutter_fixtures.py"',
    );
  }
  final text = utf8.decode(GZipCodec().decode(file.readAsBytesSync()));
  return [
    for (final line in text.split('\n'))
      if (line.trim().isNotEmpty) jsonDecode(line) as Map<String, dynamic>,
  ];
}

double _d(Object? v) => (v as num).toDouble();
int _i(Object? v) => (v as num).toInt();

/// So map theo từng khoá bên expected, trả về danh sách mô tả lệch.
List<String> diffs(Map<String, Object?> actual, Map<String, dynamic> expected,
    [String path = '']) {
  final out = <String>[];
  for (final entry in expected.entries) {
    final key = entry.key;
    final want = entry.value;
    final base = path.isEmpty ? key : '$path.$key';
    if (!actual.containsKey(key)) {
      out.add('$base: thiếu khoá');
      continue;
    }
    final got = actual[key];
    if (want is Map<String, dynamic>) {
      out.addAll(diffs((got as Map).cast<String, Object?>(), want, base));
    } else if (want is List) {
      final g = (got as List);
      if (g.length != want.length) {
        out.add('$base: độ dài ${g.length} != ${want.length}');
        continue;
      }
      for (var i = 0; i < want.length; i++) {
        final w = want[i];
        if (w is Map<String, dynamic>) {
          out.addAll(diffs((g[i] as Map).cast<String, Object?>(), w, '$base[$i]'));
        } else if (w is num && g[i] is num) {
          if ((g[i] as num) - w > eps || (g[i] as num) - w < -eps) {
            out.add('$base[$i]: ${g[i]} != $w');
          }
        } else if (g[i] != w) {
          out.add('$base[$i]: ${g[i]} != $w');
        }
      }
    } else if (want is num && got is num) {
      if (got - want > eps || got - want < -eps) {
        out.add('$base: $got != $want');
      }
    } else if (got != want) {
      out.add('$base: $got != $want');
    }
  }
  return out;
}

void expectMatch(List<String> problems, Object? context) {
  if (problems.isNotEmpty) {
    fail('${problems.length} lệch tại $context:\n  '
        '${problems.take(12).join('\n  ')}');
  }
}

Box _box(List<dynamic> v) => Box(_d(v[0]), _d(v[1]), _d(v[2]), _d(v[3]));

CameraModel _cam(Map<String, dynamic> c) => CameraModel(
  hfovDeg: _d(c['hfov']),
  pitchDeg: _d(c['pitch']),
  heightM: _d(c['height_m']),
  fPx: c['f_px'] == null ? null : _d(c['f_px']),
  aspect: _d(c['aspect']),
);

void main() {
  test('registry Dart khớp classes.jsonl của Python', () {
    final rows = loadFixture('classes.jsonl');
    expect(kClassRegistry.length, rows.length);
    for (var i = 0; i < rows.length; i++) {
      final r = rows[i];
      final s = kClassRegistry[i];
      expectMatch(
        diffs({
          'coco_id': s.cocoId,
          'key': s.key,
          'vi': s.vi,
          'en': s.en,
          'height_m': s.heightM,
          'danger': s.danger,
          'group': s.group.wire,
          'min_conf': s.minConf,
          'enabled': s.enabled,
          'low_obstacle': s.lowObstacle,
          'overhead': s.overhead,
        }, r),
        'lớp #${r['coco_id']} ${r['key']}',
      );
    }
    // danh sách bật mặc định phải trùng thứ tự Python
    expect(defaultEnabledKeys(),
        (loadFixture('engine.jsonl').first['settings']['enabled_keys'] as List)
            .cast<String>());
  });

  test('ánh xạ chỉ số lớp COCO 80 chuẩn xác với metadata mô hình YOLOv8', () {
    // Ngăn chặn lỗi tráo nhầm chỉ số YOLO (ví dụ 67 bị đọc thành tủ lạnh, 64 thành chậu cây)
    expect(getSpec(64).key, 'mouse');
    expect(getSpec(64).vi, 'con chuột');

    expect(getSpec(67).key, 'cell_phone');
    expect(getSpec(67).vi, 'điện thoại');

    expect(getSpec(58).key, 'potted_plant');
    expect(getSpec(58).vi, 'chậu cây');

    expect(getSpec(59).key, 'bed');
    expect(getSpec(59).vi, 'cái giường');

    expect(getSpec(60).key, 'dining_table');
    expect(getSpec(60).vi, 'cái bàn');

    expect(getSpec(61).key, 'toilet');
    expect(getSpec(61).vi, 'bồn cầu');

    expect(getSpec(62).key, 'tv');
    expect(getSpec(62).vi, 'tivi');

    expect(getSpec(71).key, 'sink');
    expect(getSpec(71).vi, 'bồn rửa');

    expect(getSpec(72).key, 'refrigerator');
    expect(getSpec(72).vi, 'tủ lạnh');

    expect(getSpec(73).key, 'book');
    expect(getSpec(73).vi, 'cuốn sách');

    expect(getSpec(77).key, 'teddy_bear');
    expect(getSpec(77).vi, 'gấu bông');
  });

  test('geometry Dart khớp oracle Python (1200 hộp random)', () {
    for (final r in loadFixture('geometry.jsonl')) {
      final spec = getSpec(_i(r['spec']['coco_id']));
      final img = r['img'] as List;
      final box = _box(r['box'] as List);
      final cam = _cam(r['cam'] as Map<String, dynamic>);
      final est = estimateDistance(box, spec, cam, _i(img[0]), _i(img[1]), legacyGroundOnly: true);
      final e = r['expect'] as Map<String, dynamic>;
      expectMatch(
        diffs({
          'meters': est.meters,
          'band': est.band.name,
          'method': est.method.name,
          'confidence': est.confidence,
          'zone': zoneOf(box, _i(img[0]), spec.danger).name,
          'overhead': isOverhead(box, cam, _i(img[1])),
        }, e),
        '${spec.key} box=${r['box']}',
      );
    }
  });

  test('risk Dart khớp oracle Python (1200 tổ hợp)', () {
    for (final r in loadFixture('risk.jsonl')) {
      final input = RiskInput(
        spec: getSpec(_i(r['spec']['coco_id'])),
        band: Band.parse(r['band'] as String),
        zone: Zone.parse(r['zone'] as String),
        meters: _d(r['meters']),
        closingSpeed: r['closing_speed'] == null ? null : _d(r['closing_speed']),
        ageS: _d(r['age_s']),
        group: MotionGroup.parse(r['group'] as String),
        confidence: _d(r['confidence']),
        overhead: r['overhead'] as bool,
      );
      final res = evaluate(input, sensitivity: r['sensitivity'] as String);
      final e = r['expect'] as Map<String, dynamic>;
      expectMatch(
        diffs({
          'tier': res.tier.name,
          'risk': res.risk,
          // fixture lưu ttc tròn 6 chữ số để tránh nhiễu bit cuối của phép chia
          'ttc': res.ttc == null ? null : (res.ttc! * 1e6).roundToDouble() / 1e6,
        }, e),
        '${r['spec']['key']} ${r['band']}/${r['zone']} m=${r['meters']}',
      );
    }
  });

  test('phrasing Dart khớp từng câu với Python (10584 câu)', () {
    var checked = 0;
    final wrong = <String>[];
    for (final r in loadFixture('phrasing.jsonl')) {
      final s = Subject(
        key: r['spec_key'] as String,
        nameVi: r['name_vi'] as String,
        nameEn: r['name_en'] as String,
        zone: Zone.parse(r['zone'] as String),
        band: Band.parse(r['band'] as String),
        tier: Tier.parse(r['tier'] as String),
        meters: _d(r['meters']),
        closing: r['closing'] as bool,
        overhead: r['overhead'] as bool,
        low: r['low'] as bool,
      );
      final got = alertText(s, r['lang'] as String);
      checked++;
      if (got != r['expect']) {
        wrong.add('${r['lang']} ${s.nameVi}/${s.zone.name}/${s.band.name}/'
            '${s.tier.name} clos=${s.closing} ohead=${s.overhead} low=${s.low}\n'
            '   Dart   : $got\n   Python : ${r['expect']}');
      }
    }
    expect(checked, greaterThan(5000));
    if (wrong.isNotEmpty) {
      fail('${wrong.length}/$checked câu lệch. Ví dụ:\n${wrong.take(10).join('\n')}');
    }
  });

  test('AlertEngine Dart replay 8 kịch bản quay camera', () {
    for (final sc in loadFixture('engine.jsonl')) {
      final name = sc['name'] as String;
      final settingsJson = sc['settings'] as Map<String, dynamic>;
      final camJson = settingsJson['camera'] as Map<String, dynamic>;
      final settings = GuardSettings(
        language: settingsJson['language'] as String,
        verbosity: settingsJson['verbosity'] as String,
        sensitivity: settingsJson['sensitivity'] as String,
        enabledKeys: (settingsJson['enabled_keys'] as List).cast<String>(),
        announceDisclaimer: settingsJson['announce_disclaimer'] as bool,
        camera: CameraModel(
          hfovDeg: _d(camJson['hfov']),
          pitchDeg: _d(camJson['pitch']),
          heightM: _d(camJson['height_m']),
        ),
      );
      final img = sc['img'] as List;
      final engine = AlertEngine(settings);
      final frames = sc['frames'] as List;
      final expected = sc['expect'] as List;
      expect(frames.length, expected.length, reason: '$name: số khung');
      for (var i = 0; i < frames.length; i++) {
        final f = frames[i] as Map<String, dynamic>;
        final dets = <RawDetection>[
          for (final d in (f['dets'] as List))
            RawDetection(
              trackId: d['track_id'] == null ? null : _i(d['track_id']),
              cocoId: _i(d['coco_id']),
              conf: _d(d['conf']),
              box: _box(d['box'] as List),
            ),
        ];
        final res = engine.process(
          dets,
          _i(img[0]),
          _i(img[1]),
          tMs: _i(f['t_ms']),
          describe: name == 'query_scene',
        );
        final exp = expected[i] as Map<String, dynamic>;
        final actual = <String, Object?>{
          't_ms': res.tMs,
          'alerts': [for (final a in res.alerts) a.toJson()],
          'objects': [for (final o in res.objects) o.toJson()],
          'heartbeat': res.heartbeat,
          'dropped': res.dropped,
        };
        expectMatch(diffs(actual, exp), '$name khung #${_i(f['t_ms'])}');
      }
    }
  });

  test('câu cảnh báo không bao giờ cắt chữ giữa chừng', () {
    // bất biến an toàn: mọi câu kết thúc bằng một cụm trọn nghĩa
    const endings = [
      'rất nhanh', 'đang tới', 'rất gần', 'hai bước', 'phía xa',
      'phía trước', 'bên trái', 'bên phải',
    ];
    var n = 0;
    for (final spec in enabledSpecs()) {
      for (final tier in [Tier.info, Tier.warning, Tier.critical]) {
        for (final zone in Zone.values) {
          for (final band in [Band.near, Band.mid, Band.far]) {
            for (final closing in [false, true]) {
              for (final overhead in [false, true]) {
                final s = Subject(
                  key: spec.key,
                  nameVi: spec.vi,
                  nameEn: spec.en,
                  zone: zone,
                  band: band,
                  tier: tier,
                  meters: 2.0,
                  closing: closing,
                  overhead: overhead,
                  low: spec.lowObstacle,
                );
                final t = alertText(s, 'vi');
                n++;
                expect(withinBudget(t, 'vi'), isTrue, reason: t);
                expect(t.endsWith('.'), isTrue, reason: t);
                final stem = t.substring(0, t.length - 1);
                expect(
                  endings.any(stem.endsWith),
                  isTrue,
                  reason: 'câu cụt hơi: $t',
                );
                expect(stem.contains(zoneVi[zone]!), isTrue, reason: 'mất hướng: $t');
                if (overhead) expect(stem.contains('trên cao'), isTrue, reason: t);
              }
            }
          }
        }
      }
    }
    expect(n, greaterThan(800));
  });

  test('AlertEngine không có trackId: 2 vật cùng lớp cùng cột không bị gộp thành một track', () {
    final eng = AlertEngine(GuardSettings(), clock: () => 0);
    // 2 ô tô (cocoId 2) cùng ở giữa khung hình (cx ~320, w=640, h=480), nhưng 1 xe gần 1 xe xa
    final carNear = RawDetection(
      trackId: null,
      cocoId: 2,
      conf: 0.9,
      box: const Box(220, 260, 420, 460),
    );
    final carFar = RawDetection(
      trackId: null,
      cocoId: 2,
      conf: 0.85,
      box: const Box(280, 180, 360, 240),
    );

    final res = eng.process([carNear, carFar], 640, 480, tMs: 100);
    expect(res.objects.length, 2);
    expect(res.objects[0].key, isNot(equals(res.objects[1].key)));
    // Khoảng cách của 2 xe không bị trộn thành một giá trị trung bình
    expect(res.objects[0].meters, isNot(equals(res.objects[1].meters)));
    final keys = {res.objects[0].key, res.objects[1].key};
    expect(keys.length, 2);

    // Khung thứ hai: xe dịch chuyển nhẹ, tracker duy trì đúng 2 track qua IoU
    final carNear2 = RawDetection(
      trackId: null,
      cocoId: 2,
      conf: 0.9,
      box: const Box(222, 262, 422, 462),
    );
    final carFar2 = RawDetection(
      trackId: null,
      cocoId: 2,
      conf: 0.85,
      box: const Box(281, 181, 361, 241),
    );
    final res2 = eng.process([carNear2, carFar2], 640, 480, tMs: 200);
    expect(res2.objects.length, 2);
    final keys2 = {res2.objects[0].key, res2.objects[1].key};
    expect(keys2, equals(keys));
  });

  test('AlertEngine: sentinel 0.0m (vượt tầm đo) không bị trộn làm hỏng meters của track đang theo dõi', () {
    final eng = AlertEngine(GuardSettings(), clock: () => 0);
    // Khung 1: người ở khoảng 2 mét
    final p1 = RawDetection(
      trackId: 10,
      cocoId: 0,
      conf: 0.9,
      box: const Box(250, 150, 390, 430),
    );
    final res1 = eng.process([p1], 640, 480, tMs: 100);
    expect(res1.objects.length, 1);
    final initialMeters = res1.objects.first.meters;
    expect(initialMeters, greaterThan(1.0));

    // Khung 2: người đi xa quá hoặc nằm trên đường chân trời (hộp rất nhỏ hoặc vượt tầm đo)
    // khiến estimateDistance trả 0.0m / Method.none
    final pOutOfRange = RawDetection(
      trackId: 10,
      cocoId: 0,
      conf: 0.8,
      box: const Box(315, 120, 325, 130), // rất nhỏ, vượt tầm
    );
    final res2 = eng.process([pOutOfRange], 640, 480, tMs: 300);
    expect(res2.objects.length, 1);
    // meters không bị kéo sập về 0.0m hay bị tính closingSpeed giả tạo
    expect(res2.objects.first.meters, equals(initialMeters));
    expect(res2.objects.first.closingSpeed, isNull);
  });

  test('Fail-safe khoảng cách: xe buýt cao 2.8m bị cắt đỉnh vẫn được bảo vệ nhờ ground estimate', () {
    final spec = getSpec(5); // bus, heightM = 2.8m
    const cam = CameraModel(pitchDeg: 15.0, heightM: 1.3);
    // Xe buýt sát trước mặt (~1.5m), nhưng do gần nên đỉnh xe tràn khỏi khung hình,
    // box.h bị nhỏ làm dH ước lượng xa (4.7m). Đáy xe chạm sát đất (y2 = 460 trên imgH = 480).
    const box = Box(100, 100, 540, 460);
    final est = estimateDistance(box, spec, cam, 640, 480);
    expect(est.method, Method.fused);
    expect(est.band, isIn([Band.near, Band.mid]));
    expect(est.meters, lessThan(3.0));
  });

  test('Vật cản rất gần (người đứng sát trước mặt, hộp cắt đỉnh) không bị dán nhãn trên cao', () {
    final eng = AlertEngine(GuardSettings(), clock: () => 0);
    // Người (cocoId 0) ở khoảng 1.4m: đỉnh hộp bị cắt (y1 = 0), đáy hộp chạm sát đất (y2 = 460 / 480)
    final pClose = RawDetection(
      trackId: 10,
      cocoId: 0,
      conf: 0.95,
      box: const Box(180, 0, 460, 460),
    );
    final res = eng.process([pClose], 640, 480, tMs: 100);
    expect(res.objects.length, 1);
    expect(res.objects.first.overhead, isFalse, reason: 'Người đứng trên mặt đất không được dán nhãn trên cao');
    for (final alert in res.alerts) {
      expect(alert.text, isNot(contains('trên cao')));
    }
  });
}
