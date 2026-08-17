# Variable metadata parsing benchmark

This benchmark compares `origin/master` at `5461f03` with the
`load_variables()` parsing changes on this branch. It uses real 2023 Census API
`variables.json` responses at three metadata scales.

## Results

| Dataset | Returned variables | Response size | Repetitions | Baseline | Candidate | Time saved | Speedup | Baseline allocation | Candidate allocation |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| ACS 1-year profile | 1,364 | 0.4 MB | 9 | 0.042 s | 0.009 s | 0.033 s | 4.67x | 1.47 MB | 0.69 MB |
| ACS 5-year subject | 19,082 | 7.6 MB | 9 | 0.634 s | 0.130 s | 0.504 s | 4.88x | 21.78 MB | 10.48 MB |
| ACS 5-year detailed tables | 28,261 | 10.0 MB | 9 | 0.904 s | 0.200 s | 0.704 s | 4.52x | 55.51 MB | 36.58 MB |

Elapsed values are medians from randomized baseline/candidate run order after
one warm-up of each implementation. The observed ranges were 0.041--0.043 vs.
0.009--0.010 seconds for the profile, 0.586--0.929 vs. 0.124--0.142 seconds
for subject tables, and 0.880--0.927 vs. 0.197--0.205 seconds for detailed
tables. Cumulative allocations come from one `Rprofmem()` run and are not peak
memory.

Every response is replayed through the complete public `load_variables()`
function and checked with `identical()` before timing. This includes variable
filtering, estimate/MOE normalization, and the ACS 5-year geography join.

## Data and timing boundary

The script captures each real metadata response once and replays the same bytes
through both implementations. Timed work starts with JSON parsing and excludes
only the network request. This change uses jsonlite's non-simplifying mode for
the nested variables object and extracts the three public fields directly,
instead of simplifying and flattening fields that are immediately discarded.

Cold response transfer took 0.425 seconds for the profile, 1.148 seconds for
subject tables, and 1.071 seconds for detailed tables. Those values are
descriptive and are not counted as code speedup. On this particular cold run,
adding the same observed transfer to both sides gives 0.467 vs. 0.434 seconds,
1.782 vs. 1.278 seconds, and 1.975 vs. 1.271 seconds, respectively.

## Reproduction

From the package root:

```sh
export CENSUS_API_KEY=your_key
export TIDYCENSUS_BENCH_CACHE=/path/to/a/persistent/cache
Rscript benchmarks/load-variables.R
```

Set `TIDYCENSUS_BENCH_RESULTS` to write the raw results as CSV, or
`TIDYCENSUS_BENCH_BASELINE` to compare against a git ref other than
`origin/master`.

The reported run used R 4.5.0 on an Apple M4 Pro with 48 GB RAM, with dplyr
1.1.4, purrr 1.2.1, jsonlite 2.0.0, and testthat 3.2.3.
