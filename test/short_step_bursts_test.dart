// A short burst of counter ticks is an arm movement, not a walk
// (OpenStrap/analytics#112): it is left out of the day's steps, of the hourly
// spans and of the pairs the phone correction is learned from.
import 'package:flutter_test/flutter_test.dart';
import 'package:openstrap_edge/compute/substrate.dart';
import 'package:openstrap_edge/data/db.dart';
import 'package:openstrap_edge/data/step_calibration.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const _t0 = 1_700_000_000;

/// One record per second, [ticks] being each second's increase. [hole] seconds
/// go missing right before index [holeAt].
Substrate _sub(List<int> ticks, {int? holeAt, int hole = 0}) {
  final n = ticks.length;
  var c = 1000;
  return Substrate(
    deviceFamily: 'gen5',
    tsSec: [
      for (var i = 0; i < n; i++)
        _t0 + i + (holeAt != null && i >= holeAt ? hole : 0),
    ],
    hr: List<int>.filled(n, 60),
    rrTsMs: const [],
    rrMs: const [],
    ax: List<double>.filled(n, 0),
    ay: List<double>.filled(n, 0),
    az: List<double>.filled(n, 1),
    spo2Red: List<int>.filled(n, 0),
    spo2Ir: List<int>.filled(n, 0),
    skinTemp: List<int>.filled(n, 0),
    skinContact: List<int>.filled(n, 0),
    stepCount: [for (final t in ticks) c += t],
  );
}

int _total(Substrate s) =>
    hardwareStepsFromCounter(s, cumulativeCounterModulus: 65536)!;

void main() {
  const still = [0, 0, 0];
  final short = [7, 2, 2, 2, 2]; // 15
  final walk = [7, 2, 2, 2, 2, 1]; // 16

  test('15 ticks between two pauses are not steps, 16 are', () {
    expect(_total(_sub([...still, ...short, ...still])), 0);
    expect(_total(_sub([...still, ...walk, ...still])), 16);
  });

  test('one second without a new tick ends the burst', () {
    expect(_total(_sub([...still, ...short, 0, ...short, ...still])), 0);
  });

  test('a burst not seen from pause to pause is kept', () {
    // Cut by the start or the end of the records.
    expect(_total(_sub([0, ...short.skip(1), ...still])), 8);
    expect(_total(_sub([...still, ...short])), 15);
    // Next to a hole in the records.
    expect(_total(_sub([...still, 3, 3, ...still], holeAt: 4, hole: 30)), 6);
  });

  test('hourly spans and calibration windows drop the same ticks', () {
    final s = _sub([...still, ...short, ...still, ...walk, ...still]);
    final spans =
        hardwareStepSpansFromCounter(s, cumulativeCounterModulus: 65536)!;
    expect(spans.fold<int>(0, (a, x) => a + x.steps), 16);
    expect(
      counterTicksPerWindow(s, [(_t0, _t0 + s.length)],
          cumulativeCounterModulus: 65536),
      [16],
    );
  });

  test('pairs learned from unfiltered ticks are dropped on open', () async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    LocalDb.dbName = 'short_step_bursts_test.db';
    final path =
        p.join(await databaseFactory.getDatabasesPath(), LocalDb.dbName);
    await databaseFactory.deleteDatabase(path);
    Future<void> bank(String day) => LocalDb.putStepCalibrationDay(
        day: day,
        deviceFamily: 'gen5',
        wearing: Wearing.wrist,
        referenceSteps: 5000,
        counterTicks: 6000);
    await bank('2026-01-01');
    await bank('2026-01-02');
    // What a build before the filter left behind.
    await (await LocalDb.instance).update(
        'step_calibration_day', {'version': null},
        where: 'day = ?', whereArgs: ['2026-01-01']);
    await LocalDb.close();

    final rows = await LocalDb.stepCalibrationDays('gen5', Wearing.wrist);
    expect([for (final r in rows) r['day']], ['2026-01-02']);
    await LocalDb.close();
    await databaseFactory.deleteDatabase(path);
  });
}
