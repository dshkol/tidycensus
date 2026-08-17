# Benchmark PUMS response post-processing on real ACS microdata extracts.
#
# Environment variables:
#   CENSUS_API_KEY                Census API key (needed only for a cold cache)
#   TIDYCENSUS_BENCH_CACHE        fixture directory (defaults under tempdir())
#   TIDYCENSUS_BENCH_BASELINE     git ref to compare (defaults to origin/master)
#   TIDYCENSUS_BENCH_RESULTS      optional path for the results CSV

options(stringsAsFactors = FALSE)
set.seed(20260816)

pkgload::load_all(".", quiet = TRUE)

variables <- c("SEX", "SCHL", "MAR", "RAC1P", "HISP", "CIT", "ESR", "NAICSP")
required_variables <- c("SERIALNO", "SPORDER", "WGTP", "PWGTP", variables)
state_codes <- unique(tidycensus::fips_codes$state_code)[seq_len(51L)]

cache_dir <- Sys.getenv(
  "TIDYCENSUS_BENCH_CACHE",
  file.path(tempdir(), "tidycensus-pums-postprocessing")
)
dir.create(cache_dir, recursive = TRUE, showWarnings = FALSE)

fetch_fixture <- function(state_code) {
  path <- file.path(cache_dir, paste0("state-", state_code, ".rds"))
  if (file.exists(path)) {
    return(readRDS(path))
  }

  key <- Sys.getenv("CENSUS_API_KEY")
  if (!nzchar(key)) {
    stop("CENSUS_API_KEY is required when a fixture is not cached.", call. = FALSE)
  }

  message("Fetching state ", state_code, " from the Census PUMS API")
  timing <- system.time({
    response <- httr::GET(
      "https://api.census.gov/data/2022/acs/acs1/pums",
      query = list(
        get = paste(required_variables, collapse = ","),
        ucgid = paste0("0400000US", state_code),
        key = key
      )
    )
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

fixtures <- setNames(vector("list", length(state_codes)), state_codes)
for (state_code in state_codes) {
  fixtures[[state_code]] <- fetch_fixture(state_code)
}

baseline_ref <- Sys.getenv("TIDYCENSUS_BENCH_BASELINE", "origin/master")
baseline_file <- tempfile(fileext = ".R")
on.exit(unlink(baseline_file), add = TRUE)
status <- system2(
  "git",
  c("show", paste0(baseline_ref, ":R/load_data.R")),
  stdout = baseline_file
)
if (!identical(status, 0L)) {
  stop("Could not load R/load_data.R from ", baseline_ref, call. = FALSE)
}

baseline_env <- new.env(parent = asNamespace("tidycensus"))
sys.source(baseline_file, envir = baseline_env)
baseline_load_data_pums <- baseline_env$load_data_pums

mock_get <- function(url, query = list(), ...) {
  state_code <- sub("^.*US", "", query$ucgid)
  list(
    status_code = 200L,
    url = paste0(url, "?ucgid=", query$ucgid),
    state_code = state_code
  )
}

mock_content <- function(response, as = NULL, ...) {
  fixtures[[response$state_code]]$content
}

run_pums <- function(state, implementation) {
  if (identical(implementation, "baseline")) {
    testthat::with_mocked_bindings(
      suppressMessages(tidycensus::get_pums(
        variables = variables,
        state = state,
        year = 2022,
        survey = "acs1",
        recode = TRUE,
        key = "replayed-real-response"
      )),
      GET = mock_get,
      content = mock_content,
      load_data_pums = baseline_load_data_pums,
      .package = "tidycensus"
    )
  } else {
    testthat::with_mocked_bindings(
      suppressMessages(tidycensus::get_pums(
        variables = variables,
        state = state,
        year = 2022,
        survey = "acs1",
        recode = TRUE,
        key = "replayed-real-response"
      )),
      GET = mock_get,
      content = mock_content,
      .package = "tidycensus"
    )
  }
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
    scale = "Vermont",
    state = "50",
    states = "50",
    api_requests = 1L,
    repetitions = 7L
  ),
  list(
    scale = "California",
    state = "06",
    states = "06",
    api_requests = 1L,
    repetitions = 5L
  ),
  list(
    scale = "United States",
    state = "all",
    states = state_codes,
    api_requests = length(state_codes),
    repetitions = 3L
  )
)

results <- vector("list", length(scales))
for (i in seq_along(scales)) {
  scale <- scales[[i]]
  baseline <- function() run_pums(scale$state, "baseline")
  candidate <- function() run_pums(scale$state, "candidate")

  message("Benchmarking ", scale$scale)
  baseline_output <- baseline()
  candidate_output <- candidate()
  stopifnot(identical(baseline_output, candidate_output))

  timings <- measure_pair(baseline, candidate, scale$repetitions)
  allocations <- c(
    baseline_alloc_bytes = allocated_bytes(baseline),
    candidate_alloc_bytes = allocated_bytes(candidate)
  )
  api_elapsed <- sum(vapply(
    fixtures[scale$states],
    `[[`,
    numeric(1),
    "api_elapsed_s"
  ))
  response_mb <- sum(vapply(
    fixtures[scale$states],
    `[[`,
    numeric(1),
    "response_mb"
  ))

  results[[i]] <- data.frame(
    scale = scale$scale,
    records = nrow(baseline_output),
    requested_variables = length(variables),
    output_columns = ncol(baseline_output),
    output_mb = as.numeric(object.size(baseline_output)) / 1024^2,
    api_requests = scale$api_requests,
    api_elapsed_s = api_elapsed,
    response_mb = response_mb,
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
  c("tidycensus", "dplyr", "tidyr", "purrr", "readr", "testthat"),
  function(package) as.character(utils::packageVersion(package)),
  character(1)
)
print(versions)

results_path <- Sys.getenv("TIDYCENSUS_BENCH_RESULTS")
if (nzchar(results_path)) {
  utils::write.csv(results, results_path, row.names = FALSE)
}
