# Contract-year study: score the R chain's contract labels against three
# references, R / tidyverse twin of python/09_validate_labels.py.
#
#   wikipedia  Wikipedia free-agent tables (scores only the labeler that never
#              read them, --bbref-only)
#   bender     Patricia Bender's 2017-18 snapshot: FA year 2018 means 2017-18
#              was the deal's last season; option rows are left out
#   gold       the hand-verified gold set; each contract's last season is
#              'final' unless the deal was cut short, the others 'continues'
#
# Per reference, era, and true status: n and the shares labeled final,
# continues, and unknown (terminated seasons left out).
# Writes output/label_validation_r.csv.
#
# Run:  Rscript R/09_validate_labels.R   (after R/07 with and without --bbref-only)

suppressPackageStartupMessages({
  library(readr)
  library(dplyr)
  library(purrr)
})

ROOT <- normalizePath(file.path(dirname(sub("^--file=", "", grep("^--file=", commandArgs(), value = TRUE)[1])), ".."))
if (is.na(ROOT) || !dir.exists(ROOT)) ROOT <- normalizePath(".")
source(file.path(ROOT, "R", "functions.R"))
D <- file.path(ROOT, "data", "r")

era_of <- function(season) {
  case_when(season <= 1988 ~ "1977-1988", season <= 1999 ~ "1989-1999",
            season <= 2012 ~ "2000-2012", TRUE ~ "2013-2026")
}

read_labels <- function(f) {
  read_csv(file.path(D, f), show_col_types = FALSE,
           col_types = cols(.default = "c", season = "i", terminated = "l")) |>
    select(bbref_id, season, status, terminated)
}

players <- read_csv(file.path(D, "bbref_player_seasons.csv"), show_col_types = FALSE,
                    col_types = cols(.default = "c", season = "i"))
# (season, name key) -> bbref_id, for names unique within a season.
idx <- players |>
  transmute(season, bbref_id, key = norm_name(name)) |>
  filter(n() == 1, .by = c(season, key))

score <- function(ref, lab, name) {
  ref |>
    inner_join(lab, by = c("bbref_id", "season")) |>
    filter(!terminated) |>
    mutate(era = era_of(season)) |>
    summarise(n = n(), labeled_final = mean(status == "final"),
              labeled_continues = mean(status == "continues"),
              labeled_unknown = mean(status == "unknown"), .by = c(era, truth)) |>
    transmute(reference = name, era, truth, n, labeled_final, labeled_continues, labeled_unknown) |>
    arrange(era, truth)
}

wiki_ref <- function() {
  teams <- unique(read_csv(file.path(D, "player_salaries.csv"), show_col_types = FALSE,
                           col_types = cols(.default = "c"))$team)
  read_csv(file.path(D, "wiki_signings.csv"), show_col_types = FALSE,
           col_types = cols(.default = "c", page_season = "i")) |>
    filter(former_team %in% teams, is.na(date) | as.integer(substr(date, 6, 7)) >= 7) |>
    mutate(season = page_season - 1L) |>
    inner_join(idx, by = c("season", "key"), relationship = "many-to-many") |>
    distinct(bbref_id, season) |>
    mutate(truth = "final")
}

bender_ref <- function() {
  read_csv(file.path(D, "bender_2017_18.csv"), show_col_types = FALSE,
           col_types = cols(.default = "c", fa_year = "i", nbadl = "l")) |>
    filter(!is.na(fa_year), !nbadl, is.na(option) | option == "") |>
    transmute(key = norm_name(name), season = 2018L,
              truth = if_else(fa_year == 2018L, "final", "continues")) |>
    inner_join(idx, by = c("season", "key"), relationship = "many-to-many") |>
    select(bbref_id, season, truth)
}

gold_ref <- function(levels) {
  list.files(file.path(ROOT, "data", "manual", "gold"), pattern = "^gold_.*\\.csv$", full.names = TRUE) |>
    sort() |>
    map(\(f) read_csv(f, show_col_types = FALSE, col_types = cols(.default = "c"), na = character())) |>
    list_rbind() |>
    transmute(bbref_id, first = suppressWarnings(as.integer(first_season)),
              last = suppressWarnings(as.integer(last_season)), verification, how_ended) |>
    filter(verification %in% levels, !is.na(first), !is.na(last)) |>
    pmap(\(bbref_id, first, last, verification, how_ended) {
      if (first > last) return(NULL)
      s <- first:last
      truth <- if_else(s == last, "final", "continues")
      # A deal cut short (or still running) has no expiry season.
      cut_short <- how_ended %in% c("released", "bought_out", "waived_stretched", "running", "unknown", "")
      keep <- s != last | !cut_short
      tibble(bbref_id = bbref_id, season = s[keep], truth = truth[keep])
    }) |>
    list_rbind() |>
    distinct()
}

out <- map(c(bbref_only = "contract_labels_bbref.csv", bbref_wiki = "contract_labels.csv"), \(f) {
  lab <- read_labels(f)
  got <- list(score(bender_ref(), lab, "bender_2017_18"),
              score(gold_ref("verified"), lab, "gold_verified"),
              score(gold_ref(c("verified", "single_source")), lab, "gold_verified_or_single"))
  if (f == "contract_labels_bbref.csv") got <- c(list(score(wiki_ref(), lab, "wikipedia")), got)
  list_rbind(got)
}) |>
  list_rbind(names_to = "labeler")
write_csv(out, file.path(ROOT, "output", "label_validation_r.csv"))

# How many 2017-18 analysis seasons (250+ minutes) sit on a contract that
# carries an option, by group: the one season where Bender's snapshot can
# measure what the strict definition could not exclude.
opt <- read_csv(file.path(D, "bender_2017_18.csv"), show_col_types = FALSE,
                col_types = cols(.default = "c", fa_year = "i", nbadl = "l")) |>
  filter(!is.na(fa_year), !nbadl) |>
  transmute(key = norm_name(name), season = 2018L, has_option = coalesce(option, "") != "") |>
  inner_join(idx, by = c("season", "key"), relationship = "many-to-many") |>
  summarise(has_option = any(has_option), .by = c(bbref_id, season))
read_csv(file.path(D, "contract_labels.csv"), show_col_types = FALSE,
         col_types = cols(.default = "c", season = "i", cy_strict = "l", nc_strict = "l")) |>
  inner_join(players |> transmute(bbref_id, season, mp = as.numeric(mp)), by = c("bbref_id", "season")) |>
  filter(season == 2018L, mp >= 250, cy_strict | nc_strict) |>
  mutate(group = if_else(cy_strict, "contract_year", "comparison")) |>
  left_join(opt, by = c("bbref_id", "season")) |>
  summarise(n_seasons = n(), n_matched = sum(!is.na(has_option)), n_option = sum(coalesce(has_option, FALSE)),
            .by = group) |>
  mutate(share_option = n_option / n_matched) |>
  arrange(group) |>
  write_csv(file.path(ROOT, "output", "option_share_r.csv"))
cat(sprintf("R label validation: %d rows\n", nrow(out)))
