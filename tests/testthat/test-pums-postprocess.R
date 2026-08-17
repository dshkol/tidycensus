baseline_pums_postprocess <- function(data, metadata, id_variables,
                                      recode = TRUE) {
  variable_metadata <- metadata %>%
    dplyr::filter(!is.na(.data$val_length)) %>%
    dplyr::distinct(.data$var_code, .data$val_length, .data$val_na)

  numeric_variables <- metadata %>%
    dplyr::filter(.data$data_type == "num") %>%
    dplyr::distinct(.data$var_code) %>%
    dplyr::pull()

  padded <- suppressWarnings(
    data %>%
      dplyr::select(
        dplyr::all_of(id_variables),
        dplyr::any_of(variable_metadata$var_code)
      ) %>%
      tidyr::pivot_longer(
        cols = -dplyr::all_of(id_variables),
        names_to = "var_code",
        values_to = "value"
      ) %>%
      dplyr::left_join(variable_metadata, by = "var_code") %>%
      dplyr::mutate(
        value = ifelse(
          !is.na(.data$val_na) & .data$val_na == .data$value,
          strrep("b", .data$val_length),
          .data$value
        ),
        value = ifelse(
          .data$var_code != "NAICSP",
          stringr::str_pad(.data$value, .data$val_length, pad = "0"),
          .data$value
        ),
        value = ifelse(
          .data$var_code == "NAICSP" & .data$value == "*",
          "bbbbbbbb",
          .data$value
        )
      ) %>%
      dplyr::select(-.data$val_length, -.data$val_na) %>%
      tidyr::pivot_wider(
        names_from = .data$var_code,
        values_from = .data$value
      )
  )

  data <- data %>%
    dplyr::select(
      dplyr::all_of(id_variables),
      !dplyr::any_of(variable_metadata$var_code)
    ) %>%
    dplyr::left_join(padded, by = id_variables) %>%
    dplyr::mutate_at(
      dplyr::vars(dplyr::any_of(numeric_variables)),
      as.double
    )

  if (!recode) {
    return(data)
  }

  lookup <- metadata %>%
    dplyr::select("var_code", value = "val_min", "val_label")
  recode_variables <- metadata %>%
    dplyr::filter(.data$recode) %>%
    dplyr::distinct(.data$var_code) %>%
    dplyr::pull()

  recoded_long <- suppressWarnings(
    data %>%
      dplyr::select(
        dplyr::all_of(id_variables),
        dplyr::any_of(recode_variables)
      ) %>%
      tidyr::pivot_longer(
        cols = -dplyr::all_of(id_variables),
        names_to = "var_code",
        values_to = "value"
      ) %>%
      dplyr::left_join(lookup, by = c("var_code", "value")) %>%
      dplyr::select(-.data$value)
  )

  spec <- recoded_long %>%
    tidyr::build_wider_spec(
      names_from = "var_code",
      values_from = "val_label"
    ) %>%
    dplyr::mutate(.name = paste0(.data$var_code, "_label"))
  recoded_wide <- tidyr::pivot_wider_spec(recoded_long, spec)

  recode_variables <- unique(recoded_long$var_code)
  label_names <- paste0(recode_variables, "_label")
  recoded_wide[label_names] <- Map(
    function(label, variable) {
      readr::parse_factor(
        label,
        ordered = TRUE,
        levels = lookup$val_label[lookup$var_code == variable]
      )
    },
    recoded_wide[label_names],
    recode_variables
  )

  dplyr::left_join(data, recoded_wide, by = id_variables)
}

test_that("column-wise PUMS processing preserves person-record output", {
  metadata <- tidycensus::pums_variables %>%
    dplyr::filter(.data$year == 2022, .data$survey == "acs1")
  input <- dplyr::tibble(
    SERIALNO = c("2022A", "2022B", "2022C"),
    SPORDER = c("1", "2", "1"),
    WGTP = c(10, 20, 30),
    PWGTP = c(11, 21, 31),
    ST = c("6", "50", "36"),
    SCHL = c("0", "16", "24"),
    SEX = c("1", "2", "1"),
    NAICSP = c("*", "111", "N")
  )

  expected <- baseline_pums_postprocess(
    input,
    metadata,
    id_variables = c("SERIALNO", "SPORDER")
  )
  actual <- tidycensus:::pums_pad_variables(
    input,
    metadata,
    id_variables = c("SERIALNO", "SPORDER")
  ) %>%
    tidycensus:::pums_recode_variables(
      metadata,
      id_variables = c("SERIALNO", "SPORDER")
    )

  expect_identical(actual, expected)
})

test_that("column-wise PUMS processing preserves vacant-record output", {
  metadata <- tidycensus::pums_variables %>%
    dplyr::filter(.data$year == 2022, .data$survey == "acs1")
  input <- dplyr::tibble(
    SERIALNO = c("2022V1", "2022V2"),
    WGTP = c(10, 20),
    ST = c("6", "50"),
    VACS = c("1", "7"),
    TEN = c("0", "4")
  )

  expected <- baseline_pums_postprocess(
    input,
    metadata,
    id_variables = "SERIALNO"
  )
  actual <- tidycensus:::pums_pad_variables(
    input,
    metadata,
    id_variables = "SERIALNO"
  ) %>%
    tidycensus:::pums_recode_variables(
      metadata,
      id_variables = "SERIALNO"
    )

  expect_identical(actual, expected)
})

test_that("PUMS recoding leaves data without recodable columns unchanged", {
  metadata <- tidycensus::pums_variables %>%
    dplyr::filter(.data$year == 2022, .data$survey == "acs1")
  input <- dplyr::tibble(
    SERIALNO = c("2022A", "2022B"),
    SPORDER = c("1", "1"),
    WGTP = c(10, 20)
  )

  expect_identical(
    tidycensus:::pums_recode_variables(
      input,
      metadata,
      id_variables = c("SERIALNO", "SPORDER")
    ),
    input
  )
})
