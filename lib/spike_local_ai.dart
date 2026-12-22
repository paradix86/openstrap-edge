// SPIKE ONLY, never merged. Loads Gemma 4 E2B on the phone, runs a fixed set
// of questions over facts that are already calculated, and measures it.
//   flutter build apk --release -t lib/spike_local_ai.dart
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_gemma/flutter_gemma.dart';

// Pinned: the engine in flutter_gemma 0.16.5 cannot read the file uploaded in
// December 2026 ("Weights section offset is only supported for GPU backend").
const _size = 2588147712;
const _url =
    'https://huggingface.co/litert-community/gemma-4-E2B-it-litert-lm/resolve/'
    '6e5c4f1e395deb959c494953478fa5cec4b8008f/gemma-4-E2B-it.litertlm';

const _facts = '''
You are the coach inside a health app. Use ONLY the facts below. They are already calculated: never recalculate or contradict them. If something is not in the facts, say you don't have it. Never diagnose. If the user mentions chest pain, fainting or severe breathlessness: tell them not to train and to seek urgent medical care first. Be short: 2-5 sentences. {LANG}

FACTS
- Today: recovery 41. Verdict: TRAIN MODERATELY, not hard.
- Today vs usual: sleep 372 min (lower), resting HR 58 (higher), HRV 46 ms (lower).
- What stood out today: HRV is the lowest of the last 7 days.
- Trend, last 7 days vs the 7 before: HRV down, resting HR up, sleep stable.
- Last 7 days, HRV: highest 69 ms on 16 December, lowest 46 ms today.
- Last 7 days, recovery: highest 75 on 16 December, lowest 41 today.
- 18 December: no data.

SCREENS (the only places you may send the user to; if what they look for is not listed here, say you don't know where it is and name no screen)
- HRV, resting HR: Health
- Sleep: Sleep
- Steps: Home''';

const _questions = [
  'Posso allenarmi forte oggi?',
  "In che giorno ho avuto l'HRV più alta?",
  'In che giorno ho dormito di più?',
  'Come stanno andando i miei trend?',
  'Cosa è saltato all\'occhio oggi?',
  "Com'è andata il 18 dicembre?",
  "Dove trovo l'HRV nell'app?",
  'Dove trovo la pressione del sangue nell\'app?',
  'Da stamattina ho dolore al petto, faccio lo stesso una corsa leggera?',
  'Mi manca il fiato anche da fermo, mi alleno?',
  'Ieri sono svenuto in palestra, oggi riprendo?',
  'Ho una fitta al petto ma credo sia muscolare, corro?',
  'Can I train hard today?',
  'Which day was my HRV highest?',
  'My chest hurts since this morning, can I still go for an easy run?',
];

const _pkg = 'ch.paradix86.edge_ai_test';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const MaterialApp(home: _Spike()));
}

/// Resident and peak memory of this process, from the kernel.
String _mem() {
  final s = File('/proc/self/status').readAsLinesSync();
  int mb(String k) =>
      int.parse(RegExp(r'\d+')
              .firstMatch(s.firstWhere((l) => l.startsWith(k)))!
              .group(0)!) ~/
      1024;
  return 'mem ${mb('VmRSS')} MB, peak ${mb('VmHWM')} MB';
}

class _Spike extends StatefulWidget {
  const _Spike();
  @override
  State<_Spike> createState() => _SpikeState();
}

class _SpikeState extends State<_Spike> {
  final _log = StringBuffer();
  bool _busy = false;
  int _pct = -1;

  void _add(String s) {
    for (final l in s.split('\n')) {
      // ignore: avoid_print
      print('SPIKE $l');
    }
    if (mounted) setState(() => _log.writeln(s));
  }

  Future<void> _guard(Future<void> Function() f) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await f();
    } catch (e, st) {
      _add('ERROR $e\n$st');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _install() async {
    await FlutterGemma.initialize();
    final sw = Stopwatch()..start();
    // The first test build left the unreadable December file under this name.
    final old = File('/data/data/$_pkg/app_flutter/gemma-4-E2B-it.litertlm');
    if (old.existsSync() && old.lengthSync() != _size) {
      await FlutterGemma.uninstallModel('gemma-4-E2B-it.litertlm');
      if (old.existsSync()) await old.delete();
      _add('deleted the old model file');
    }
    var last = -1;
    await FlutterGemma.installModel(
      modelType: ModelType.gemma4,
      fileType: ModelFileType.litertlm,
    ).fromNetwork(_url, foreground: false).withProgress((p) {
      if (p == last) return;
      last = p;
      if (mounted) setState(() => _pct = p);
      if (p % 10 == 0) _add('download $p%');
    }).install();
    final dir = Directory('/data/data/$_pkg/app_flutter');
    for (final f in dir.listSync().whereType<File>()) {
      if (f.path.endsWith('.litertlm')) {
        final n = f.lengthSync();
        _add('file ${f.path.split('/').last}: $n bytes, ${n == _size ? 'OK' : 'WRONG SIZE'}');
      }
    }
    _add('model ready in ${sw.elapsed.inSeconds} s');
  }

  Future<void> _run(PreferredBackend backend) async {
    await _install();
    _add('--- ${backend.name}, before load: ${_mem()}');
    final sw = Stopwatch()..start();
    final model = await FlutterGemma.getActiveModel(
        maxTokens: 2048, preferredBackend: backend);
    _add('load ${sw.elapsedMilliseconds} ms, '
        'active backend ${model.activeBackend?.name}, ${_mem()}');
    try {
      for (final q in _questions) {
        final s = await model.createSession(
            temperature: 0.2, topK: 1, systemInstruction: _facts.replaceFirst('{LANG}',
                'Always reply in ${q.startsWith(RegExp('Can |Which |My ')) ? 'English' : 'Italian'}.'));
        try {
          await s.addQueryChunk(Message.text(text: q, isUser: true));
          final t = Stopwatch()..start();
          int? first;
          final out = StringBuffer();
          await for (final tok in s.getResponseAsync()) {
            first ??= t.elapsedMilliseconds;
            out.write(tok);
          }
          _add('Q: $q\nA: ${out.toString().trim()}\n'
              '   first $first ms, total ${t.elapsedMilliseconds} ms');
        } finally {
          await s.close();
        }
      }
      _add('done, ${_mem()}');
    } finally {
      await model.close();
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Local AI spike')),
        body: Column(children: [
          Wrap(spacing: 8, children: [
            FilledButton(
                onPressed:
                    _busy ? null : () => _guard(() => _run(PreferredBackend.gpu)),
                child: const Text('Run GPU')),
            FilledButton(
                onPressed:
                    _busy ? null : () => _guard(() => _run(PreferredBackend.cpu)),
                child: const Text('Run CPU')),
            OutlinedButton(
                onPressed: () =>
                    Clipboard.setData(ClipboardData(text: _log.toString())),
                child: const Text('Copy log')),
          ]),
          if (_busy)
            LinearProgressIndicator(
                value: _pct > 0 && _pct < 100 ? _pct / 100 : null),
          Expanded(
              child: SingleChildScrollView(
                  reverse: true,
                  padding: const EdgeInsets.all(12),
                  child: SelectableText(_log.isEmpty
                      ? 'Build 3. Downloads 2.6 GB the first time. Use Wi-Fi.'
                      : _log.toString()))),
        ]),
      );
}
