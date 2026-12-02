/// Bộ máy cảnh báo: theo dõi - ước lượng - debounce - ngân sách lời nói.
///
/// Đây là phần quyết định *im lặng hay lên tiếng*. Port trung thực từ
/// `alerting/engine.py` của oracle Python; hành vi được replay bằng
/// `test/fixtures/engine.jsonl.gz` (8 kịch bản quay camera giả lập).
library;

import 'dart:math' as math;

import 'class_spec.dart';
import 'detection.dart';
import 'geometry.dart';
import 'phrasing.dart';
import 'risk.dart';
import 'round.dart';
import 'settings.dart';

/// Mất track bao lâu thì coi là đã ra khỏi vùng (ms). Tăng lên >= 2000ms để tránh
/// nói "Đã qua" khi detector chỉ tạm thời mất dấu (che khuất, nhoè, áo tối).
const int missToleranceMs = 2000;

/// Bao lâu thì xoá hẳn state (ms).
const int pruneMs = 3500;

/// Hysteresis: mấy khung liên tiếp thấp hơn mới được hạ mức.
const int belowStreakToDrop = 3;

/// Cửa sổ tính tốc độ đóng khoảng cách (ms).
const int speedWindowMs = 900;

const String kindAlert = 'alert';
const String kindClear = 'clear';
const String kindSummary = 'summary';
const String kindDisclaimer = 'disclaimer';

/// Cảnh báo cảnh phố (đèn giao thông, vạch qua đường) - không đi qua engine vật cản.
const String kindStreet = 'street';

/// Cảnh báo từ bản đồ độ sâu (vật cản lạ / hố sâu / bậc tụt không nằm trong YOLO).
const String kindDepth = 'depth';

/// Đổi câu cảnh báo mức CẨN THẬN của vật đang tiến lại thành câu có hướng đi
/// ("Xe máy bên trái, đang tới."). Chỉ thay `text`; mức, hướng, khoá debounce
/// giữ nguyên nên không ảnh hưởng cooldown của engine.
List<Alert> directionalizeAlerts(
  List<Alert> alerts,
  List<TrackedObject> objects, [
  String lang = 'vi',
]) {
  if (alerts.isEmpty || objects.isEmpty) return alerts;
  final byKey = {for (final o in objects) o.key: o};
  final out = <Alert>[];
  for (final a in alerts) {
    if (a.kind != kindAlert || a.tier != Tier.warning) {
      out.add(a);
      continue;
    }
    final o = byKey[a.key];
    if (o == null) {
      out.add(a);
      continue;
    }
    final text = approachText(o.toSubject(), lang);
    if (text == null || text == a.text) {
      out.add(a);
      continue;
    }
    out.add(
      Alert(
        key: a.key,
        kind: a.kind,
        text: text,
        tier: a.tier,
        zone: a.zone,
        band: a.band,
        meters: a.meters,
        risk: a.risk,
        preempt: a.preempt,
        tMs: a.tMs,
      ),
    );
  }
  return out;
}

const int _farPast = -1000000000;

class Alert {
  const Alert({
    required this.key,
    required this.kind,
    required this.text,
    required this.tier,
    required this.zone,
    required this.band,
    required this.meters,
    required this.risk,
    required this.preempt,
    required this.tMs,
  });

  final String key;
  final String kind;
  final String text;
  final Tier tier;
  final Zone zone;
  final Band band;
  final double meters;
  final double risk;

  /// true -> client phải chen ngang hàng đợi đọc (QUEUE_FLUSH).
  final bool preempt;
  final int tMs;

  Map<String, Object?> toJson() => {
    'key': key,
    'kind': kind,
    'text': text,
    'tier': tier.name,
    'zone': zone.name,
    'band': band.name,
    'meters': round2(meters),
    'risk': round3(risk),
    'preempt': preempt,
    't_ms': tMs,
  };
}

/// Trạng thái đã làm trơn - đủ cho log, overlay và câu truy vấn.
class TrackedObject {
  const TrackedObject({
    required this.key,
    required this.cocoId,
    required this.specKey,
    required this.nameVi,
    required this.zone,
    required this.band,
    required this.tier,
    required this.meters,
    required this.risk,
    required this.conf,
    required this.closingSpeed,
    required this.overhead,
    required this.boxNorm,
    required this.ageS,
  });

  final String key;
  final int cocoId;
  final String specKey;
  final String nameVi;
  final Zone zone;
  final Band band;
  final Tier tier;
  final double meters;
  final double risk;
  final double conf;
  final double? closingSpeed;
  final bool overhead;
  final List<double> boxNorm;
  final double ageS;

  Map<String, Object?> toJson() => {
    'key': key,
    'coco_id': cocoId,
    'class_key': specKey,
    'name': nameVi,
    'zone': zone.name,
    'band': band.name,
    'tier': tier.name,
    'meters': round2(meters),
    'risk': round3(risk),
    'conf': round3(conf),
    'closing': closingSpeed,
    'overhead': overhead,
    'age_s': round2(ageS),
    'box': [for (final v in boxNorm) round4(v)],
  };

  Subject toSubject() => Subject(
    key: specKey,
    nameVi: nameVi,
    nameEn: getSpec(cocoId).en,
    zone: zone,
    band: band,
    tier: tier,
    meters: meters,
    closing: (closingSpeed ?? 0) > 0.2,
    overhead: overhead,
    low: getSpec(cocoId).lowObstacle,
  );
}

/// Một vật đang được theo dõi xuyên khung hình, kèm state debounce.
class Track {
  Track({
    required this.key,
    required this.cocoId,
    required this.spec,
    required this.firstSeenMs,
    required this.lastSeenMs,
    required this.box,
    required this.meters,
    required this.conf,
    required this.zone,
    required this.band,
    required this.overhead,
  });

  final String key;
  final int cocoId;
  final ClassSpec spec;
  final int firstSeenMs;
  int lastSeenMs;
  Box box;
  double meters;
  double conf;
  Zone zone;
  Band band;
  bool overhead;
  final List<List<double>> history = [];
  double? closingSpeed;
  Tier tier = Tier.none;
  int belowStreak = 0;
  Tier emittedTier = Tier.none;
  int lastSpokenMs = _farPast;
  bool cleared = false;

  double get ageS => math.max(0.0, (lastSeenMs - firstSeenMs) / 1000.0);
}

class FrameResult {
  const FrameResult({
    required this.alerts,
    required this.objects,
    required this.heartbeat,
    required this.dropped,
    required this.tMs,
  });

  final List<Alert> alerts;
  final List<TrackedObject> objects;
  final bool heartbeat;
  final int dropped;
  final int tMs;

  Map<String, Object?> toJson() => {
    't_ms': tMs,
    'alerts': [for (final a in alerts) a.toJson()],
    'objects': [for (final o in objects) o.toJson()],
    'heartbeat': heartbeat,
    'dropped': dropped,
  };
}

class AlertEngine {
  AlertEngine(GuardSettings settings, {Map<Tier, int>? cooldown, int Function()? clock})
    : s = settings,
      cooldown = cooldown ?? cooldownMs,
      _clock = clock ?? (() => 0),
      disclaimerPending = settings.announceDisclaimer;

  GuardSettings s;
  final Map<Tier, int> cooldown;
  final int Function() _clock;

  /// Map chèn thứ tự - cần cho thông báo "đã qua" duyệt đúng thứ tự Python.
  final Map<String, Track> tracks = {};
  int lastAnySpokenMs = _farPast;
  int lastHeartbeatMs = _farPast;
  bool disclaimerPending;
  int _dropped = 0;
  int _nextTrackId = 1;

  double? _speed(Track tr, double meters, int tMs) {
    tr.history.add([tMs.toDouble(), meters]);
    while (tr.history.isNotEmpty && tMs - tr.history.first[0] > speedWindowMs) {
      tr.history.removeAt(0);
    }
    if (tr.history.length < 2) return null;
    final t0 = tr.history.first[0];
    final d0 = tr.history.first[1];
    final dt = (tMs - t0) / 1000.0;
    if (dt < 0.15) return null;
    return round3((d0 - meters) / dt); // dương = đang lại gần
  }

  // ---------------------------------------------------------------- main
  FrameResult process(
    List<RawDetection> dets,
    int imgW,
    int imgH, {
    int? tMs,
    bool describe = false,
    bool cameraHealthy = true,
  }) {
    final t = tMs ?? _clock();
    final cam = s.camera;
    final enabled = s.enabledSet;
    final minTier = s.minTier();
    final objects = <TrackedObject>[];

    final validDets = <RawDetection>[];
    for (final det in dets) {
      final spec = getSpec(det.cocoId);
      if (spec.group == MotionGroup.ignored || !enabled.contains(spec.key)) {
        continue;
      }
      final minRequiredConf = math.max(spec.minConf, s.confThreshold);
      if (det.conf < minRequiredConf) continue;
      if (det.box.h < minBoxHRatio * imgH) {
        _dropped += 1;
        continue;
      }
      validDets.add(det);
    }

    final detKeys = List<String?>.filled(validDets.length, null);
    final assignedKeys = <String>{};

    // 1. Detection đã có trackId từ detector
    for (int i = 0; i < validDets.length; i++) {
      final id = validDets[i].trackId;
      if (id != null) {
        final key = 't$id';
        detKeys[i] = key;
        assignedKeys.add(key);
      }
    }

    // 2. Greedy IoU matching cho detection không có trackId
    final untrackedIndices = [
      for (int i = 0; i < validDets.length; i++)
        if (detKeys[i] == null) i,
    ];

    if (untrackedIndices.isNotEmpty) {
      final candidateTracks = tracks.values
          .where((tr) => !assignedKeys.contains(tr.key))
          .toList();

      final matches = <({int detIdx, Track track, double iou})>[];
      for (final i in untrackedIndices) {
        final det = validDets[i];
        for (final tr in candidateTracks) {
          if (tr.cocoId == det.cocoId) {
            final score = tr.box.iou(det.box);
            if (score >= 0.1) {
              matches.add((detIdx: i, track: tr, iou: score));
            }
          }
        }
      }
      matches.sort((a, b) => b.iou.compareTo(a.iou));

      for (final m in matches) {
        if (detKeys[m.detIdx] == null && !assignedKeys.contains(m.track.key)) {
          detKeys[m.detIdx] = m.track.key;
          assignedKeys.add(m.track.key);
        }
      }

      for (final i in untrackedIndices) {
        if (detKeys[i] == null) {
          final key = 'u_${_nextTrackId++}';
          detKeys[i] = key;
          assignedKeys.add(key);
        }
      }
    }

    for (int i = 0; i < validDets.length; i++) {
      final det = validDets[i];
      final key = detKeys[i]!;
      final spec = getSpec(det.cocoId);
      var est = estimateDistance(det.box, spec, cam, imgW, imgH);
      if (det.depthMeters != null) {
        est = fuseWithDepth(est, det.depthMeters!);
      }
      final hasValidDist = est.method != Method.none && est.meters > 0.0;
      var tr = tracks[key];
      if (tr == null) {
        tr = Track(
          key: key,
          cocoId: det.cocoId,
          spec: spec,
          firstSeenMs: t,
          lastSeenMs: t,
          box: det.box,
          meters: est.meters,
          conf: det.conf,
          zone: Zone.center,
          band: est.band,
          overhead: false,
        );
        tracks[key] = tr;
      } else {
        // làm trơn khoảng cách để tránh nhảy dải liên tục
        // Bỏ qua cập nhật meters/history khi est là sentinel 0.0m (vượt tầm đo)
        if (hasValidDist) {
          tr.meters = 0.55 * est.meters + 0.45 * tr.meters;
        }
        tr.box = det.box;
        tr.conf = math.max(det.conf, tr.conf * 0.9);
        tr.lastSeenMs = t;
      }
      tr.zone = zoneOf(det.box, imgW, spec.danger);
      if (hasValidDist) {
        tr.band = bandOf(tr.meters);
        tr.closingSpeed = _speed(tr, tr.meters, t);
      }
      final horizon =
          cam.cy(imgH) - cam.fy(imgH) * math.tan(radians(cam.pitchDeg));
      // Vật ở rất gần (hộp bị cắt ở mép trên: top <= 0.04*imgH) nhưng chân chạm đất
      // (bottom >= horizon) là vật thể đứng dưới đất, KHÔNG được dán nhãn "trên cao".
      final isGroundClose = det.box.top <= 0.04 * imgH && det.box.bottom >= horizon;
      tr.overhead = spec.overhead ||
          (!isGroundClose && isOverhead(det.box, cam, imgH) && spec.heightM >= 1.4);

      final result = evaluate(
        RiskInput(
          spec: spec,
          band: tr.band,
          zone: tr.zone,
          meters: tr.meters,
          closingSpeed: tr.closingSpeed,
          ageS: tr.ageS,
          group: spec.group,
          confidence: est.confidence,
          overhead: tr.overhead,
        ),
        sensitivity: s.sensitivity,
      );
      _applyHysteresis(tr, result.tier);
      objects.add(
        TrackedObject(
          key: tr.key,
          cocoId: tr.cocoId,
          specKey: spec.key,
          nameVi: spec.vi,
          zone: tr.zone,
          band: tr.band,
          tier: tr.tier,
          meters: tr.meters,
          risk: result.risk,
          conf: tr.conf,
          closingSpeed: tr.closingSpeed,
          overhead: tr.overhead,
          boxNorm: det.box.normalized(imgW, imgH),
          ageS: tr.ageS,
        ),
      );
    }

    _prune(t);
    _sortObjects(objects);

    final alerts = <Alert>[];
    if (disclaimerPending && s.announceDisclaimer) {
      disclaimerPending = false;
      alerts.add(
        Alert(
          key: 'disclaimer',
          kind: kindDisclaimer,
          text: s.language.startsWith('en') ? disclaimerEn : disclaimerVi,
          tier: Tier.warning,
          zone: Zone.center,
          band: Band.ignore,
          meters: 0.0,
          risk: 0.0,
          preempt: true,
          tMs: t,
        ),
      );
      lastAnySpokenMs = t;
    }

    if (describe) {
      alerts.add(_summary(objects, t, cameraHealthy: cameraHealthy));
      return FrameResult(
        alerts: alerts,
        objects: objects,
        heartbeat: false,
        dropped: _dropped,
        tMs: t,
      );
    }

    alerts.addAll(_select(objects, t, minTier));
    final heartbeat = _heartbeat(t, alerts.isNotEmpty);
    return FrameResult(
      alerts: alerts,
      objects: objects,
      heartbeat: heartbeat,
      dropped: _dropped,
      tMs: t,
    );
  }

  // ---------------------------------------------------------------- hysteresis
  void _applyHysteresis(Track tr, Tier next) {
    if (next.rank >= tr.tier.rank) {
      tr.tier = next;
      tr.belowStreak = 0;
      return;
    }
    tr.belowStreak += 1;
    if (tr.belowStreak >= belowStreakToDrop) {
      tr.tier = next;
      tr.belowStreak = 0;
    }
  }

  /// Sắp xếp ổn định theo (-tier, meters) - Dart.sort không ổn định nên giữ index.
  void _sortObjects(List<TrackedObject> objects) {
    final order = [for (var i = 0; i < objects.length; i++) i];
    order.sort((a, b) {
      final x = objects[a];
      final y = objects[b];
      final byTier = -x.tier.rank.compareTo(y.tier.rank);
      if (byTier != 0) return byTier;
      final byMeters = x.meters.compareTo(y.meters);
      return byMeters != 0 ? byMeters : a.compareTo(b);
    });
    final sorted = [for (final i in order) objects[i]];
    objects
      ..clear()
      ..addAll(sorted);
  }

  // ---------------------------------------------------------------- debounce
  List<Alert> _select(List<TrackedObject> objects, int t, Tier minTier) {
    final out = <Alert>[];
    for (final o in objects) {
      if (out.length >= s.maxAlertsPerFrame) break;
      if (o.tier.rank < minTier.rank) continue;
      final tr = tracks[o.key];
      if (tr == null) continue;
      final critical = o.tier == Tier.critical;
      final escalated = o.tier.rank > tr.emittedTier.rank;
      final cooled = (t - tr.lastSpokenMs) >= (cooldown[o.tier] ?? 5000);
      final budgetOk = critical || (t - lastAnySpokenMs) >= s.minIntervalMs;
      if ((escalated || cooled) && budgetOk) {
        final subj = o.toSubject();
        out.add(
          Alert(
            key: o.key,
            kind: kindAlert,
            text: alertText(subj, s.language),
            tier: o.tier,
            zone: o.zone,
            band: o.band,
            meters: o.meters,
            risk: o.risk,
            preempt: critical,
            tMs: t,
          ),
        );
        tr.emittedTier = o.tier;
        tr.lastSpokenMs = t;
        tr.cleared = false;
        lastAnySpokenMs = t;
      }
    }
    if (out.length < s.maxAlertsPerFrame) {
      final cleared = _clearances(t);
      if (cleared.isNotEmpty) out.addAll(cleared);
    }
    return out;
  }

  /// Thông báo "đã qua" cho vật vừa rời khỏi vùng - tối đa 1 lần/track.
  List<Alert> _clearances(int t) {
    final out = <Alert>[];
    if (s.verbosity != 'detailed') return out;
    if ((t - lastAnySpokenMs) < s.minIntervalMs) return out;
    for (final tr in tracks.values) {
      if (tr.cleared || tr.emittedTier.rank < Tier.warning.rank) continue;
      // Chỉ phát khi track đã được theo dõi ổn định (tối thiểu 0.5 giây)
      if (tr.ageS < 0.5) continue;
      if ((t - tr.lastSeenMs) > missToleranceMs) {
        tr.cleared = true;
        out.add(
          Alert(
            key: tr.key,
            kind: kindClear,
            text: clearText(s.language),
            tier: Tier.info,
            zone: tr.zone,
            band: Band.ignore,
            meters: tr.meters,
            risk: 0.0,
            preempt: false,
            tMs: t,
          ),
        );
        lastAnySpokenMs = t;
        break;
      }
    }
    return out;
  }

  Alert _summary(List<TrackedObject> objects, int t, {bool cameraHealthy = true}) {
    if (!cameraHealthy) {
      final isEn = s.language.toLowerCase().startsWith('en');
      return Alert(
        key: 'summary',
        kind: kindSummary,
        text: isEn ? 'Camera view is unclear.' : 'Camera không nhìn rõ.',
        tier: Tier.warning,
        zone: Zone.center,
        band: Band.ignore,
        meters: 0.0,
        risk: 0.0,
        preempt: true,
        tMs: t,
      );
    }
    final top = [
      for (final o in objects)
        if (o.band != Band.ignore) o.toSubject(),
    ].take(3).toList();
    final text = summarize(top, s.language);
    final worst = objects.isEmpty ? null : objects.first;
    return Alert(
      key: 'summary',
      kind: kindSummary,
      text: text,
      tier: worst?.tier ?? Tier.info,
      zone: worst?.zone ?? Zone.center,
      band: worst?.band ?? Band.ignore,
      meters: worst?.meters ?? 0.0,
      risk: worst?.risk ?? 0.0,
      preempt: true,
      tMs: t,
    );
  }

  /// Báo app vẫn đang quét: im lặng quá lâu thì phát nhịp nhỏ.
  bool _heartbeat(int t, bool emitted) {
    if (emitted) return false;
    final quiet = (t - lastAnySpokenMs) > 12000;
    final fresh = (t - lastHeartbeatMs) > 8000;
    if (quiet && fresh) {
      lastHeartbeatMs = t;
      return true;
    }
    return false;
  }

  void _prune(int t) {
    final stale = [
      for (final e in tracks.entries)
        if (t - e.value.lastSeenMs > pruneMs) e.key,
    ];
    for (final k in stale) {
      tracks.remove(k);
    }
  }

  /// Hoàn tác mốc đã nói khi hàng đợi từ chối câu (queue đầy, lỗi TTS...).
  /// Tránh tình trạng câu chưa được nói mà đã dính cooldown 2-5 giây.
  void onAlertRejected(Alert a, {bool wasAnySpoken = false}) {
    final tr = tracks[a.key];
    if (tr != null) {
      tr.lastSpokenMs = _farPast;
      tr.emittedTier = Tier.none;
    }
    if (!wasAnySpoken) {
      lastAnySpokenMs = _farPast;
    }
  }

  void reset() {
    tracks.clear();
    lastAnySpokenMs = _farPast;
    lastHeartbeatMs = _farPast;
    _dropped = 0;
    _nextTrackId = 1;
    disclaimerPending = s.announceDisclaimer;
  }
}
