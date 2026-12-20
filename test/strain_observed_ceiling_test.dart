// Strain, TRIMP and calories sit on the same ceiling the zones are banded on.
//
// v82 moved the zones to `max(observed, age estimate)` while strain stayed on
// Tanaka alone, so one day could be banded on a measured 196 and integrated
// against an assumed 183.5. For a user whose real maximum is above the age
// line every minute then counted as a bigger share of the reserve than it was.
// `strainCeilingBpm` is the one rule now, in both halves of the derive.

import 'package:flutter_test/flutter_test.dart';

import 'package:openstrap_edge/compute/derivation_engine.dart';
import 'package:openstrap_edge/compute/hr_max.dart';
import 'package:openstrap_edge/compute/onehz_pipeline.dart';
import 'package:openstrap_edge/compute/profile.dart';
import 'package:openstrap_edge/compute/substrate.dart';

const int _t0 = 1786700000; // a fixed epoch second, local-zone independent

/// Age 35 → Tanaka 183.5.
const double _tanaka35 = 208 - 0.7 * 35;

/// 6 h of wear, one hour of it at a workout heart rate.
Substrate _daySub() {
  final ts = <int>[], hr = <int>[];
  final ax = <double>[], ay = <double>[], az = <double>[];
  for (var i = 0; i < 6 * 3600; i++) {
    ts.add(_t0 + i);
    hr.add(i >= 3600 && i < 7200 ? 150 : 62);
    ax.add(0.01 * ((i % 7) - 3));
    ay.add(0.01 * ((i % 5) - 2));
    az.add(1.0);
  }
  final n = ts.length;
  return Substrate(
    tsSec: ts,
    hr: hr,
    rrTsMs: const [],
    rrMs: const [],
    ax: ax,
    ay: ay,
    az: az,
    spo2Red: List<int>.filled(n, 0),
    spo2Ir: List<int>.filled(n, 0),
    skinTemp: List<int>.filled(n, 0),
    skinContact: List<int>.filled(n, 0),
    deviceFamily: 'gen4',
  );
}

Map<String, dynamic> _secondHalf({double? observed}) {
  final scalars = <String, dynamic>{};
  final sub = _daySub();
  DerivationEngine.applyDayActivity(
    bundle: <String, dynamic>{},
    scalars: scalars,
    daySub: sub,
    profile: const Profile(
        ageYears: 35, sex: 'm', weightKg: 75, heightCm: 178),
    sleepOnsetSec: 0,
    sleepOffsetSec: 0,
    dayStartSec: sub.tsSec.first,
    dayCalendarEndSec: sub.tsSec.last + 1,
    dataNowSec: sub.tsSec.last + 1,
    restingHr: 55,
    quietHrrHistory: List<double>.filled(7, 0.05),
    observedCeilingBpm: observed,
  );
  return scalars;
}

Map<String, dynamic> _pureHalf({double? observed}) {
  final sub = _daySub();
  return deriveDayBundle(DayBundleInput(
    date: '2026-08-15',
    dayTsSec: sub.tsSec,
    dayHr: sub.hr,
    sleepTsSec: const [],
    sleepHr: const [],
    sleepRrTsMs: const [],
    sleepRrMs: const [],
    sleepSkinTemp: const [],
    sleepJson: const {},
    hypnoStages: const [],
    sleepOnsetSec: 0,
    sleepOffsetSec: 0,
    profile: const {
      'age': 35,
      'sex': 'm',
      'weight_kg': 75,
      'height_cm': 178,
      'resting_hr': 55,
    },
    deviceFamily: 'gen4',
    observedHrCeilingBpm: observed,
  ).toJson());
}

void main() {
  group('strainCeilingBpm — the one rule', () {
    double? ceiling(double? observed, {num? age = 35}) => strainCeilingBpm(
        age: age, deviceFamily: 'gen4', observedCeilingBpm: observed);

    test('no observed ceiling: the age estimate', () {
      expect(ceiling(null), _tanaka35);
    });

    test('an observed ceiling above the age line wins', () {
      expect(ceiling(196), 196);
    });

    test('one below the age line proves nothing about the top', () {
      // Holding 166 cannot tell "never went maximal" from "maxes at 166".
      expect(ceiling(166), _tanaka35);
    });

    test('at equality the zones call it observed, and so does strain', () {
      expect(ceiling(_tanaka35), _tanaka35);
      expect(_pureHalf(observed: _tanaka35)['max_hr_source'], 'observed');
      expect(
          trainingZones(
                  age: 35,
                  deviceFamily: 'gen4',
                  observedCeilingBpm: _tanaka35)
              ?.source,
          'observed');
    });

    test('no age: no ceiling, even with an observed one', () {
      // Without an age there are no calories and no strain; an observed
      // ceiling alone must not publish a figure that was absent.
      expect(ceiling(196, age: null), isNull);
    });

    test('a non-finite observed value is ignored, never used', () {
      expect(ceiling(double.nan), _tanaka35);
      expect(ceiling(double.infinity), _tanaka35);
    });

    test('the strain ceiling and the zone set share one top', () {
      for (final observed in [null, 150.0, _tanaka35, 196.0]) {
        final zones = trainingZones(
            age: 35, deviceFamily: 'gen4', observedCeilingBpm: observed);
        expect(ceiling(observed), zones!.maxHr, reason: 'observed $observed');
      }
    });
  });

  group('the second half prices the day on the observed ceiling', () {
    test('a higher measured maximum lowers strain and active energy', () {
      final tanaka = _secondHalf();
      final measured = _secondHalf(observed: 196);
      expect(tanaka['strain'], isNotNull);
      expect(measured['strain'], isNotNull);
      expect(measured['strain'] as num, lessThan(tanaka['strain'] as num));
      expect(measured['calories'] as num,
          lessThanOrEqualTo(tanaka['calories'] as num));
    });

    test('an observed ceiling under the age line changes nothing', () {
      final tanaka = _secondHalf();
      final low = _secondHalf(observed: 166);
      expect(low['strain'], tanaka['strain']);
      expect(low['calories'], tanaka['calories']);
      expect(low['calories_total'], tanaka['calories_total']);
    });

    test('re-running with the same ceiling is idempotent', () {
      expect(_secondHalf(observed: 196)['strain'],
          _secondHalf(observed: 196)['strain']);
    });
  });

  group('the pure half stamps which ceiling it used', () {
    test('max_hr_used is the observed ceiling, and says so', () {
      final b = _pureHalf(observed: 196);
      expect(b['max_hr_used'], 196);
      expect(b['max_hr_source'], 'observed');
      expect((b['scalars'] as Map)['max_hr_used'], 196);
    });

    test('the age estimate, and says so', () {
      for (final observed in [null, 166.0]) {
        final b = _pureHalf(observed: observed);
        expect(b['max_hr_used'] as num, closeTo(_tanaka35, 1e-9));
        expect(b['max_hr_source'], 'tanaka');
      }
    });

    test('TRIMP comes down with the higher ceiling', () {
      final tanaka = (_pureHalf()['scalars'] as Map)['trimp'];
      final measured = (_pureHalf(observed: 196)['scalars'] as Map)['trimp'];
      expect(tanaka, isNotNull);
      expect(measured, isNotNull);
      expect(measured as num, lessThan(tanaka as num));
    });
  });
}
