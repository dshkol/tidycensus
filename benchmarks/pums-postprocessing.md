# PUMS response post-processing benchmark

This benchmark compares `origin/master` at `5461f03` with the PUMS
post-processing changes on this branch. It uses real 2022 ACS 1-year PUMS
person extracts for eight categorical variables (`SEX`, `SCHL`, `MAR`,
`RAC1P`, `HISP`, `CIT`, `ESR`, and `NAICSP`) with `recode = TRUE`.

## Results

| Scale | Records | Output size | Repetitions | Baseline | Candidate | Time saved | Speedup | Baseline allocation | Candidate allocation |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| Vermont | 6,860 | 1.2 MB | 7 | 0.091 s | 0.050 s | 0.041 s | 1.82x | 58.7 MB | 10.4 MB |
| California | 391,171 | 62.0 MB | 5 | 4.997 s | 2.870 s | 2.127 s | 1.74x | 2,908.3 MB | 287.8 MB |
| United States | 3,373,378 | 542.3 MB | 3 | 42.573 s | 25.993 s | 16.580 s | 1.64x | 26,590.5 MB | 3,165.7 MB |

Elapsed values are medians from randomized baseline/candidate run order after
one warm-up of each implementation. The observed ranges were 0.090--0.094 vs.
0.049--0.051 seconds for Vermont, 4.850--5.006 vs. 2.823--3.061 seconds for
California, and 42.285--45.346 vs. 25.987--26.401 seconds nationally.
Cumulative allocations come from one `Rprofmem()` run and are not peak memory.

Every scale is checked with `identical()` before it is timed. The optimization
therefore produced byte-for-byte identical public `get_pums()` output for each
fixture, including column order, padded codes, ordered factor levels, and
national row order.

## Data and timing boundary

The script captures real Census API JSON once, then replays that exact response
through the baseline and candidate public functions. Timed work includes JSON
parsing, weight conversion, value padding, label-factor creation, and (for
`state = "all"`) the package's existing state-by-state orchestration and row
binding. Only network transfer is excluded.

Cold fixture capture took 1.265 seconds for Vermont, 39.501 seconds for
California, and 378.664 seconds across the 51 responses used by the package's
national workflow. The raw response sizes were 0.5 MB, 27.7 MB, and 238.9 MB,
respectively. These network measurements are descriptive and are not counted as
code speedup. On this particular cold run, adding the same observed download
time to both sides gives 1.356 vs. 1.315 seconds for Vermont, 44.498 vs. 42.371
seconds for California, and 421.237 vs. 404.657 seconds nationally.

## Reproduction

From the package root:

```sh
export CENSUS_API_KEY=your_key
export TIDYCENSUS_BENCH_CACHE=/path/to/a/persistent/cache
Rscript benchmarks/pums-postprocessing.R
```

Set `TIDYCENSUS_BENCH_RESULTS` to write the raw results as CSV, or
`TIDYCENSUS_BENCH_BASELINE` to compare against a git ref other than
`origin/master`.

The reported run used R 4.5.0 on an Apple M4 Pro with 48 GB RAM, with dplyr
1.1.4, tidyr 1.3.2, purrr 1.2.1, readr 2.2.0, and testthat 3.2.3.
