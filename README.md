# dart-json-corpus-bench

Throughput benchmark for `dart:convert` JSON decoding over a fixed corpus.

For each `.json.gz` file under `data/`, the runner measures three modes on the same input:

- `utf8`, calls `utf8.decode(Uint8List)` (UTF-8 to String only).
- `fused`, calls `json.fuse(utf8).decoder.convert` (bytes to object graph).
- `string`, calls `json.decode(String)` on a pre-decoded String.

Each cell reports MB/s, the achieved coefficient of variation, and `n`, the number of batch samples the mean was averaged over. A low `n` means the run converged fast and the number is trustworthy; an `n` at the max (200) with a high CV means the measurement timed out without converging.

## Running

JIT:

```sh
dart dart/JsonCorpus.dart
```

AOT:

```sh
dart compile exe dart/JsonCorpus.dart -o /tmp/JsonCorpus && /tmp/JsonCorpus
```

Filter to a subset of corpora by passing their stripped names (without `.json.gz`):

```sh
dart dart/JsonCorpus.dart twitter citm_catalog canada
```

## Adding a sample

Gzip the raw JSON into `data/<name>.json.gz`. The runner picks up every `*.json.gz` in that directory automatically.

## Corpus sources

Most files are taken from the simdjson reference corpus at https://github.com/simdjson/simdjson-data, gzipped individually. Use of each file is governed by its upstream license.
