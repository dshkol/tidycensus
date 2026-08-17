# Benchmark load_variables() parsing on real Census metadata responses.
#
# Environment variables:
#   CENSUS_API_KEY                Census API key (needed only for a cold cache)
#   TIDYCENSUS_BENCH_CACHE        fixture directory (defaults under tempdir())
#   TIDYCENSUS_BENCH_BASELINE     git ref to compare (defaults to origin/master)
#   TIDYCENSUS_BENCH_RESULTS      optional path for the results CSV

options(stringsAsFactors = FALSE)
set.seed(20260816)

pkgload::load_all(".", quiet = TRUE)

cache_dir <- Sys.getenv(
  "TIDYCENSUS_BENCH_CACHE",
  file.path(tempdir(), "tidycensus-load-variables")
)
dir.create(cache_dir, recursive = TRUE, showWarnings = FALSE)

fetch_fixture <- function(label, dataset, path) {
  if (file.exists(path)) {
    return(readRDS(path))
  }

  key <- Sys.getenv("CENSUS_API_KEY")
  if (!nzchar(key)) {
    stop("CENSUS_API_KEY is required when a fixture is not cached.", call. = FALSE)
  }

  url <- paste0(
    "https://api.census.gov/data/2023/",
    dataset,
    "/variables.json"
  )
  message("Fetching ", label, " metadata")
  timing <- system.time({
    response <- httr::GET(url, query = list(key = key))
    httr::stop_for_status(response)
    content <- httr::content(response, as = "text", encoding = "UTF-8")
  })

  fixture <- list(
    content = content,
    api_elapsed_s = unname(timing[["elapsed"]]),
    response_mb = nchar(content, type = "bytes") / 1024^2,
    captured_at = format(Sys.time(), tz = "UTC", usetz = TRUE)
  )
  saveRDS(fixture, path)
  fixture
}

scales <- list(
  list(
    scale = "ACS 1-year profile",
    dataset = "acs1/profile",
    api_dataset = "acs/acs1/profile",
    file = "acs1-profile.rds"
  ),
  list(
    scale = "ACS 5-year subject",
    dataset = "acs5/subject",
    api_dataset = "acs/acs5/subject",
    file = "acs5-subject.rds"
  ),
  list(
    scale = "ACS 5-year detailed tables",
    dataset = "acs5",
    api_dataset = "acs/acs5",
    file = "acs5.rds"
  )
)

for (i in seq_along(scales)) {
  scales[[i]]$fixture <- fetch_fixture(
    scales[[i]]$scale,
    scales[[i]]$api_dataset,
    file.path(cache_dir, scales[[i]]$file)
  )
}

baseline_ref <- Sys.getenv("TIDYCENSUS_BENCH_BASELINE", "origin/master")
baseline_file <- tempfile(fileext = ".R")
on.exit(unlink(baseline_file), add = TRUE)
status <- system2(
  "git",
  c("show", paste0(baseline_ref, ":R/search_variables.R")),
  stdout = baseline_file
)
if (!identical(status, 0L)) {
  stop("Could not load R/search_variables.R from ", baseline_ref, call. = FALSE)
}

baseline_env <- new.env(parent = asNamespace("tidycensus"))
sys.source(baseline_file, envir = baseline_env)
baseline_load_variables <- baseline_env$load_variables

active_fixture <- NULL
mock_get <- function(...) {
  structure(
    list(
      url = "https://api.census.gov/replayed-variables.json",
      status_code = 200L,
      headers = structure(
        list(`content-type` = "application/json; charset=utf-8"),
        class = "insensitive"
      ),
      content = charToRaw(active_fixture$content)
    ),
    class = "response"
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

results <- vector("list", length(scales))
for (i in seq_along(scales)) {
  scale <- scales[[i]]
  active_fixture <- scale$fixture
  baseline <- function() testthat::with_mocked_bindings(
    suppressMessages(baseline_load_variables(
      2023,
      scale$dataset,
      key = "replayed-real-response"
    )),
    GET = mock_get,
    .package = "tidycensus"
  )
  candidate <- function() testthat::with_mocked_bindings(
    suppressMessages(tidycensus::load_variables(
      2023,
      scale$dataset,
      key = "replayed-real-response"
    )),
    GET = mock_get,
    .package = "tidycensus"
  )

  message("Benchmarking ", scale$scale)
  baseline_output <- baseline()
  candidate_output <- candidate()
  stopifnot(identical(baseline_output, candidate_output))

  timings <- measure_pair(baseline, candidate, repetitions = 9L)
  allocations <- c(
    baseline_alloc_bytes = allocated_bytes(baseline),
    candidate_alloc_bytes = allocated_bytes(candidate)
  )

  results[[i]] <- data.frame(
    scale = scale$scale,
    returned_variables = nrow(baseline_output),
    output_columns = ncol(baseline_output),
    api_elapsed_s = scale$fixture$api_elapsed_s,
    response_mb = scale$fixture$response_mb,
    repetitions = 9L,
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
  c("tidycensus", "dplyr", "purrr", "jsonlite", "testthat"),
  function(package) as.character(utils::packageVersion(package)),
  character(1)
)
print(versions)

results_path <- Sys.getenv("TIDYCENSUS_BENCH_RESULTS")
if (nzchar(results_path)) {
  utils::write.csv(results, results_path, row.names = FALSE)
}
