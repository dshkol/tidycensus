# Grouped `moe_sum()` benchmark

This benchmark compares `origin/master` at `5461f03` with the vectorized
`moe_sum()` implementation on this branch. It uses actual 2023 ACS 5-year tract
estimates and margins of error for six B01001 age/sex variables and follows the
grouped aggregation shown in the package's margins-of-error vignette.

## Results

| Scale | Tracts/groups | Input rows | Repetitions | Baseline | Candidate | Time saved | Speedup |
|---|---:|---:|---:|---:|---:|---:|---:|
| King County, WA | 495 | 2,970 | 11 | 0.014 s | 0.008 s | 0.006 s | 1.75x |
| California | 9,129 | 54,774 | 9 | 0.261 s | 0.154 s | 0.107 s | 1.69x |
| United States and Puerto Rico | 85,381 | 512,286 | 5 | 2.480 s | 1.443 s | 1.037 s | 1.72x |

Elapsed values are medians from randomized baseline/candidate run order after
one warm-up of each implementation. The observed ranges were 0.013--0.015 vs.
0.008--0.009 seconds for King County, 0.260--0.266 vs. 0.152--0.159 seconds
for California, and 2.466--2.498 vs. 1.423--1.516 seconds nationally.

The grouped workflow allocated the same cumulative memory in both
implementations: 0.09 MB, 2.60 MB, and 22.70 MB at the three scales. The change
is a CPU improvement, not a material memory improvement at this level.

Every aggregation result is checked with `identical()` before timing.

## Data and timing boundary

The script downloads actual Census API responses once and converts the six
requested columns to the package's tidy ACS shape before timing. The timed
operation is the documented `group_by(GEOID)` and `summarise()` workflow that
calls `moe_sum(moe, estimate)` once per tract. Network transfer and fixture
reshaping are excluded from the speedup.

Cold fixture capture took 2.289 seconds for King County, 14.212 seconds for
California, and 147.426 seconds for the 52 state/DC/Puerto Rico responses used
for the national fixture. These network values are descriptive only; the
derived-margin calculation is normally one of several analyses performed after
the data has already been downloaded.

## Reproduction

From the package root:

```sh
export CENSUS_API_KEY=your_key
export TIDYCENSUS_BENCH_CACHE=/path/to/a/persistent/cache
Rscript benchmarks/moe-sum.R
```

Set `TIDYCENSUS_BENCH_RESULTS` to write the raw results as CSV, or
`TIDYCENSUS_BENCH_BASELINE` to compare against a git ref other than
`origin/master`.

The reported run used R 4.5.0 on an Apple M4 Pro with 48 GB RAM, with dplyr
1.1.4, purrr 1.2.1, and testthat 3.2.3.
