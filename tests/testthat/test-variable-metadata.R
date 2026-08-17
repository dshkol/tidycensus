test_that("load_variables preserves metadata parsing semantics", {
  content <- paste0(
    '{"variables":{',
    '"B01001_002M":{"label":"Margin of Error!!Total",',
    '"concept":"Sex by Age","validValues":{"item":{"1":"one"}}},',
    '"B01001_001E":{"label":"Estimate!!Total",',
    '"concept":"Sex by Age"},',
    '"B01001_003E":{"label":"Estimate!!Male","predicateType":"int"}',
    '}}'
  )

  baseline <- content %>%
    jsonlite::fromJSON() %>%
    purrr::modify_depth(2, function(variable) {
      variable$validValues <- NULL
      variable
    }) %>%
    purrr::flatten_df(.id = "name") %>%
    dplyr::arrange(.data$name)
  baseline <- baseline[, 1:3]
  names(baseline) <- tolower(names(baseline))
  baseline <- baseline[grepl("^B[0-9]", baseline$name), ]
  baseline$name <- stringr::str_replace(baseline$name, "E$|M$", "")
  baseline <- baseline[
    !grepl("Margin Of Error|Margin of Error", baseline$label),
  ]

  response <- structure(
    list(
      url = "https://api.census.gov/variables.json",
      status_code = 200L,
      headers = structure(
        list(`content-type` = "application/json; charset=utf-8"),
        class = "insensitive"
      ),
      content = charToRaw(content)
    ),
    class = "response"
  )

  actual <- testthat::with_mocked_bindings(
    load_variables(2023, "acs1", key = "metadata-key"),
    GET = function(...) response,
    .package = "tidycensus"
  )

  expect_identical(actual, dplyr::as_tibble(baseline))
})
