// Copyright (c) 2026, the Dart project authors.  Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.
//
// Throughput benchmark for `dart:convert` JSON decoding over the simdjson
// `jsonexamples/` corpus.
//
// Source of the JSON files: https://github.com/simdjson/simdjson-data
// (cloned from `jsonexamples/` with each file gzipped individually).
//
// Adding a new sample: gzip the raw JSON into `data/<name>.json.gz`. The
// runner picks up every `*.json.gz` in that directory automatically.
//
// Each row reports three modes over the same input:
//   - utf8   : `utf8.decode(Uint8List)`            (UTF-8 to String only)
//   - fused  : `json.fuse(utf8).decoder.convert`   (bytes to object graph)
//   - string : `json.decode(String)`               (parse a pre-decoded String)
//
// Each cell shows MB/s followed by the achieved coefficient-of-variation
// percentage and `n`, the number of batch samples the mean was averaged
// over.

import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

void main(List<String> args) {
  Directory _locateDataDir() {
    final Directory rel = Directory('benchmarks/JsonCorpus/data');
    if (rel.existsSync()) return rel;
    return Directory.fromUri(Platform.script.resolve('../data/'));
  }

  List<_Sample> _loadSamples(Directory dataDir) {
    final List<File> files = <File>[
      for (final FileSystemEntity entity in dataDir.listSync())
        if (entity case final File f when f.path.endsWith('.json.gz')) f,
    ]..sort((File a, File b) => a.path.compareTo(b.path));
    return <_Sample>[
      for (final File f in files)
        () {
          final Uint8List bytes = Uint8List.fromList(
            gzip.decode(f.readAsBytesSync()),
          );
          final String basename = f.uri.pathSegments.last;
          final String name = basename.substring(
            0,
            basename.length - '.json.gz'.length,
          );
          return _Sample(name, bytes, utf8.decode(bytes));
        }(),
    ];
  }

  // With no args, run every sample. With one or more args, run only those
  // whose stripped name (e.g. `twitter`, not `twitter.json.gz`) matches an
  // arg exactly.
  final Set<String> filter = args.toSet();
  final List<_Sample> samples = [
    for (final s in _loadSamples(_locateDataDir()))
      if (filter.isEmpty || filter.contains(s.name)) s,
  ];

  final Converter<List<int>, Object?> fusedDecoder = json
      .fuse<List<int>>(utf8)
      .decoder;

  // Column widths derived from data so the table aligns against the longest
  // filename and the worst-case cell.
  final int nameW = samples.map((s) => s.name.length).fold(4, max);
  const int cellW = 22;

  String cell(double us, double cvPct, int n, int bytes) =>
      '${(bytes / us).round()} (${cvPct.toStringAsFixed(2)}%, n=$n)'
          .padLeft(cellW);

  // Color escapes only when stdout is a TTY (skip when piped or redirected).
  final bool tty = stdout.hasTerminal;
  String red(String s) => tty ? '\x1B[31m$s\x1B[0m' : s;
  String green(String s) => tty ? '\x1B[32m$s\x1B[0m' : s;

  const int deltaW = 10;
  String delta(double fusedMb, double stringMb) {
    final double pct = (fusedMb / stringMb - 1) * 100;
    final String sign = pct >= 0 ? '+' : '';
    final String body = '$sign${pct.toStringAsFixed(0)}%';
    if (pct < 0) {
      return red('$body X'.padLeft(deltaW));
    }
    return green(body.padLeft(deltaW));
  }

  print(
    '${'file'.padRight(nameW)}  '
    '${'utf8'.padLeft(cellW)}  '
    '${'fused'.padLeft(cellW)}  '
    '${'string'.padLeft(cellW)}  '
    '${'fused/str'.padLeft(deltaW)}'
    '   (MB/s; CV%, batch sample count in parens)',
  );

  for (final _Sample s in samples) {
    final uM = _measure(() {
      final String r = utf8.decode(s.bytes);
      if (r.isEmpty) throw Exception('unexpected empty result');
    });
    final fM = _measure(() {
      final Object? r = fusedDecoder.convert(s.bytes);
      if (r == null) throw Exception('unexpected null result');
    });
    final sM = _measure(() {
      final Object? r = json.decode(s.text);
      if (r == null) throw Exception('unexpected null result');
    });

    final int b = s.bytes.length;
    final double fMb = b / fM.us;
    final double sMb = b / sM.us;
    print(
      '${s.name.padRight(nameW)}  '
      '${cell(uM.us, uM.cvPct, uM.samples, b)}  '
      '${cell(fM.us, fM.cvPct, fM.samples, b)}  '
      '${cell(sM.us, sM.cvPct, sM.samples, b)}  '
      '${delta(fMb, sMb)}',
    );
  }
}

class _Sample {
  const _Sample(this.name, this.bytes, this.text);
  final String name;
  final Uint8List bytes;
  final String text;
}

/// Warmup phase: grow batch size until one batch crosses ~100 ms; discard.
void _warmup(void Function() f) {
  int n = 2;
  final Stopwatch w = Stopwatch();
  while (true) {
    w.reset();
    w.start();
    for (int i = 0; i < n; i++) {
      f();
    }
    w.stop();
    if (w.elapsedMicroseconds >= 90000) return;
    n = (n * 100000 / (w.elapsedMicroseconds > 0 ? w.elapsedMicroseconds : 1))
        .ceil();
  }
}

/// Estimate the per-call cost in µs with one short batch (target ~50 ms).
/// Used to size each sample batch so that one batch ≈ `batchMicros`.
({double us, int iter}) _pilot(void Function() f, int batchMicros) {
  int n = 2;
  final Stopwatch w = Stopwatch();
  while (true) {
    w.reset();
    w.start();
    for (int i = 0; i < n; i++) {
      f();
    }
    w.stop();
    if (w.elapsedMicroseconds >= batchMicros * 9 ~/ 10) {
      return (us: w.elapsedMicroseconds / n, iter: n);
    }
    n = (n * batchMicros / (w.elapsedMicroseconds > 0 ? w.elapsedMicroseconds : 1))
        .ceil();
  }
}

/// CV-based measurement. Collects sample means (each a batch of `batchIter`
/// calls, ~50 ms each) until the coefficient of variation across at least
/// `minSamples` samples is below `targetCvPct`, or `maxMicros` of wall time
/// has elapsed. Returns the mean of sample means, total iter count, and the
/// achieved CV%.
({double us, int totalIter, double cvPct, int samples}) _measure(
  void Function() f, {
  double targetCvPct = 1.0,
  int minSamples = 10,
  int maxSamples = 200,
  int maxMicros = 6000000,
  int batchMicros = 50000,
}) {
  _warmup(f);
  final pilot = _pilot(f, batchMicros);
  final int batchIter = pilot.iter;

  // Collect sample means as (us per call) from independent batches.
  final List<double> samples = <double>[];
  final Stopwatch total = Stopwatch()..start();
  final Stopwatch w = Stopwatch();
  int totalIter = 0;
  while (true) {
    w.reset();
    w.start();
    for (int i = 0; i < batchIter; i++) {
      f();
    }
    w.stop();
    samples.add(w.elapsedMicroseconds / batchIter);
    totalIter += batchIter;

    if (samples.length < minSamples) continue;

    double sum = 0;
    for (final s in samples) sum += s;
    final double mean = sum / samples.length;
    double sqSum = 0;
    for (final s in samples) {
      final d = s - mean;
      sqSum += d * d;
    }
    final double stdev = (samples.length > 1)
        ? (sqSum / (samples.length - 1))
        : 0;
    final double cvPct = mean > 0 ? (100.0 * sqrt(stdev) / mean) : 0;
    if (cvPct <= targetCvPct) {
      return (us: mean, totalIter: totalIter, cvPct: cvPct, samples: samples.length);
    }
    if (samples.length >= maxSamples ||
        total.elapsedMicroseconds >= maxMicros) {
      return (us: mean, totalIter: totalIter, cvPct: cvPct, samples: samples.length);
    }
  }
}

