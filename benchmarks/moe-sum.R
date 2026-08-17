# Benchmark moe_sum() in its documented grouped ACS workflow.
#
# Environment variables:
#   CENSUS_API_KEY                Census API key (needed only for a cold cache)
#   TIDYCENSUS_BENCH_CACHE        fixture directory (defaults under tempdir())
#   TIDYCENSUS_BENCH_BASELINE     git ref to compare (defaults to origin/master)
#   TIDYCENSUS_BENCH_RESULTS      optional path for the results CSV

options(stringsAsFactors = FALSE)
set.seed(20260816)

pkgload::load_all(".", quiet = TRUE)

variables <- c(
  "B01001_020", "B01001_021", "B01001_022",
  "B01001_044", "B01001_045", "B01001_046"
)
formatted_variables <- tidycensus:::format_variables_acs(variables)
state_codes <- unique(tidycensus::fips_codes$state_code)
state_codes <- state_codes[
  !is.na(state_codes) & (as.integer(state_codes) <= 56L | state_codes == "72")
]

cache_dir <- Sys.getenv(
  "TIDYCENSUS_BENCH_CACHE",
  file.path(tempdir(), "tidycensus-moe-sum")
)
dir.create(cache_dir, recursive = TRUE, showWarnings = FALSE)

fetch_fixture <- function(path, state, county = NULL) {
  if (file.exists(path)) {
    return(readRDS(path))
  }

  key <- Sys.getenv("CENSUS_API_KEY")
  if (!nzchar(key)) {
    stop("CENSUS_API_KEY is required when a fixture is not cached.", call. = FALSE)
  }

  message(
    "Fetching ", state,
    if (!is.null(county)) paste0(" / ", county) else "",
    " from the Census API"
  )
  timing <- system.time({
    data <- suppressMessages(tidycensus:::load_data_acs(
      geography = "tract",
      formatted_variables = formatted_variables,
      key = key,
      year = 2023,
      state = state,
      county = county,
      zcta = NULL,
      survey = "acs5",
      show_call = FALSE,
      group = "B01001"
    ))
  })

  fixture <- list(
    data = data,
    api_elapsed_s = unname(timing[["elapsed"]]),
    captured_at = format(Sys.time(), tz = "UTC", usetz = TRUE)
  )
  saveRDS(fixture, path)
  fixture
}

king <- fetch_fixture(
  file.path(cache_dir, "king-county-wa.rds"),
  state = "WA",
  county = "King"
)
states <- setNames(vector("list", length(state_codes)), state_codes)
for (state_code in state_codes) {
  states[[state_code]] <- fetch_fixture(
    file.path(cache_dir, paste0("state-", state_code, ".rds")),
    state = state_code
  )
}

to_tidy <- function(fixture) {
  estimates <- as.matrix(fixture$data[paste0(variables, "E")])
  margins <- as.matrix(fixture$data[paste0(variables, "M")])
  dplyr::tibble(
    GEOID = rep(fixture$data$GEOID, each = length(variables)),
    variable = rep(variables, times = nrow(fixture$data)),
    estimate = as.vector(t(estimates)),
    moe = as.vector(t(margins))
  )
}

king_data <- to_tidy(king)
california_data <- to_tidy(states[["06"]])
national_data <- dplyr::bind_rows(lapply(states, to_tidy))

baseline_ref <- Sys.getenv("TIDYCENSUS_BENCH_BASELINE", "origin/master")
baseline_file <- tempfile(fileext = ".R")
on.exit(unlink(baseline_file), add = TRUE)
status <- system2(
  "git",
  c("show", paste0(baseline_ref, ":R/moe.R")),
  stdout = baseline_file
)
if (!identical(status, 0L)) {
  stop("Could not load R/moe.R from ", baseline_ref, call. = FALSE)
}

baseline_env <- new.env(parent = asNamespace("tidycensus"))
sys.source(baseline_file, envir = baseline_env)
baseline_moe_sum <- baseline_env$moe_sum
candidate_moe_sum <- tidycensus::moe_sum

aggregate_moe <- function(data, implementation) {
  operation <- if (identical(implementation, "baseline")) {
    baseline_moe_sum
  } else {
    candidate_moe_sum
  }

  data %>%
    dplyr::group_by(.data$GEOID) %>%
    dplyr::summarise(
      sumest = sum(.data$estimate),
      summoe = operation(.data$moe, .data$estimate),
      .groups = "drop"
    )
}

measure_pair <- function(baseline, candidate, repetitions) {
  baseline()
  candidate()

  baseline_times <- candidate_times <- numeric(repetitions)
  schedule <- sample(rep(c("baseline", "candidate"), repetitions))
  baseline_index <- candidate_index <- 0L

  for (implementation in schedule) {
    gc(FALSE)
    if (implementation == "baseline") {
      baseline_index <- baseline_index + 1L
      baseline_times[baseline_index] <- system.time(baseline())[["elapsed"]]
    } else {
      candidate_index <- candidate_index + 1L
      candidate_times[candidate_index] <- system.time(candidate())[["elapsed"]]
    }
  }

  c(
    baseline_median_s = median(baseline_times),
    candidate_median_s = median(candidate_times),
    saving_s = median(baseline_times) - median(candidate_times),
    speedup = median(baseline_times) / median(candidate_times),
    baseline_min_s = min(baseline_times),
    baseline_max_s = max(baseline_times),
    candidate_min_s = min(candidate_times),
    candidate_max_s = max(candidate_times)
  )
}

allocated_bytes <- function(operation) {
  path <- tempfile()
  on.exit(unlink(path), add = TRUE)
  gc(FALSE)
  Rprofmem(path)
  on.exit(Rprofmem(NULL), add = TRUE)
  operation()
  Rprofmem(NULL)
  allocations <- suppressWarnings(as.numeric(
    sub(" .*", "", readLines(path, warn = FALSE))
  ))
  sum(allocations, na.rm = TRUE)
}

scales <- list(
  list(
    scale = "King County, WA tracts",
    data = king_data,
    tracts = nrow(king$data),
    api_requests = 1L,
    api_elapsed_s = king$api_elapsed_s,
    repetitions = 11L
  ),
  list(
    scale = "California tracts",
    data = california_data,
    tracts = nrow(states[["06"]]$data),
    api_requests = 1L,
    api_elapsed_s = states[["06"]]$api_elapsed_s,
    repetitions = 9L
  ),
  list(
    scale = "United States and Puerto Rico tracts",
    data = national_data,
    tracts = sum(vapply(states, function(x) nrow(x$data), integer(1))),
    api_requests = length(states),
    api_elapsed_s = sum(vapply(states, `[[`, numeric(1), "api_elapsed_s")),
    repetitions = 5L
  )
)

results <- vector("list", length(scales))
for (i in seq_along(scales)) {
  scale <- scales[[i]]
  baseline <- function() aggregate_moe(scale$data, "baseline")
  candidate <- function() aggregate_moe(scale$data, "candidate")

  message("Benchmarking ", scale$scale)
  baseline_output <- baseline()
  candidate_output <- candidate()
  stopifnot(identical(baseline_output, candidate_output))

  timings <- measure_pair(baseline, candidate, scale$repetitions)
  allocations <- c(
    baseline_alloc_bytes = allocated_bytes(baseline),
    candidate_alloc_bytes = allocated_bytes(candidate)
  )

  results[[i]] <- data.frame(
    scale = scale$scale,
    tracts = scale$tracts,
    input_rows = nrow(scale$data),
    variables_per_sum = length(variables),
    api_requests = scale$api_requests,
    api_elapsed_s = scale$api_elapsed_s,
    repetitions = scale$repetitions,
    as.list(c(timings, allocations)),
    check.names = FALSE
  )
}

results <- do.call(rbind, results)
results$baseline_alloc_mb <- results$baseline_alloc_bytes / 1024^2
results$candidate_alloc_mb <- results$candidate_alloc_bytes / 1024^2

print(results, row.names = FALSE)
cat("\n", R.version.string, "\n", sep = "")
versions <- vapply(
  c("tidycensus", "dplyr", "purrr", "testthat"),
  function(package) as.character(utils::packageVersion(package)),
  character(1)
)
print(versions)

results_path <- Sys.getenv("TIDYCENSUS_BENCH_RESULTS")
if (nzchar(results_path)) {
  utils::write.csv(results, results_path, row.names = FALSE)
}
