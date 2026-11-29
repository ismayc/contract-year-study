# Contract-year study: parse the cached raw season pages, R / tidyverse twin
# of python/02_parse_seasons.py. Reads only data/raw/ (never a table Python
# built) and writes the R chain's own copies under data/r/:
#   bbref_player_seasons.csv  one row per player-season (the combined row for
#                             a traded player), totals + advanced + awards
#   nba_player_seasons.csv    one row per player-season from stats.nba.com
#                             (LeagueDashPlayerStats, else LeagueLeaders, plus
#                             PlayerCareerStats rows for traded players that
#                             LeagueLeaders omits)
#
# Run:  Rscript R/02_parse_seasons.R

suppressPackageStartupMessages({
  library(readr)
  library(dplyr)
  library(tidyr)
  library(purrr)
  library(xml2)
})

ROOT <- normalizePath(file.path(dirname(sub("^--file=", "", grep("^--file=", commandArgs(), value = TRUE)[1])), ".."))
if (is.na(ROOT) || !dir.exists(ROOT)) ROOT <- normalizePath(".")
source(file.path(ROOT, "R", "functions.R"))
RAW <- file.path(ROOT, "data", "raw")
OUT <- file.path(ROOT, "data", "r")
dir.create(OUT, showWarnings = FALSE)

TOTALS <- c("games", "games_started", "mp", "fg", "fga", "fg3", "fg3a", "ft", "fta",
            "orb", "drb", "trb", "ast", "stl", "blk", "tov", "pf", "pts")
ADV <- c("per", "ts_pct", "usg_pct", "ows", "dws", "ws", "ws_per_48", "obpm", "dbpm", "bpm", "vorp")

# Body rows of one stats table as a long tibble (row, stat, text), keeping
# only rows whose player cell links to a player page.
table_rows <- function(path, table_id) {
  doc <- read_html(path, encoding = "UTF-8")
  tbl <- xml_find_first(doc, sprintf("//table[@id='%s']", table_id))
  if (inherits(tbl, "xml_missing")) stop(basename(path), ": no table#", table_id)
  trs <- xml_find_all(tbl, "./tbody/tr")
  href <- xml_attr(xml_find_first(trs, "./*[@data-stat='name_display']//a"), "href")
  keep <- !is.na(href)
  trs <- trs[keep]
  map2(trs, seq_along(trs), \(tr, i) {
    cells <- xml_find_all(tr, "./th|./td")
    tibble(row = i, stat = xml_attr(cells, "data-stat"), text = xml_text(cells, trim = TRUE))
  }) |>
    list_rbind() |>
    filter(!is.na(stat)) |>
    slice_tail(n = 1, by = c(row, stat)) |>
    pivot_wider(names_from = stat, values_from = text) |>
    mutate(bbref_id = sub("\\.html$", "", basename(href[keep][row])))
}

# One row per player: the multi-team combined row when present, otherwise the
# first row; 'teams' lists the per-team stints in page order.
collapse_rows <- function(rows) {
  stints <- rows |>
    filter(!is_multi_team(team_name_abbr)) |>
    group_by(bbref_id) |>
    summarise(teams = paste(team_name_abbr, collapse = "|"), n_teams = n(), .groups = "drop")
  rows |>
    mutate(multi = is_multi_team(team_name_abbr)) |>
    group_by(bbref_id) |>
    filter(if (any(multi)) row == max(row[multi]) else row == min(row)) |>
    ungroup() |>
    select(-multi) |>
    left_join(stints, by = "bbref_id") |>
    mutate(teams = coalesce(teams, ""), n_teams = coalesce(n_teams, 0L))
}

bbref_seasons <- function() {
  map(1974:2026, \(y) {
    tp <- file.path(RAW, "bbref", "seasons", sprintf("NBA_%d_totals.html", y))
    ap <- file.path(RAW, "bbref", "seasons", sprintf("NBA_%d_advanced.html", y))
    if (!(file.exists(tp) && file.exists(ap))) return(NULL)
    tot <- collapse_rows(table_rows(tp, "totals_stats"))
    adv <- collapse_rows(table_rows(ap, "advanced"))
    if (!setequal(tot$bbref_id, adv$bbref_id)) stop(y, ": totals and advanced player sets differ")
    get <- function(df, cols) {
      for (c in setdiff(cols, names(df))) df[[c]] <- NA_character_
      df |> select(bbref_id, all_of(cols)) |> mutate(across(all_of(cols), to_num))
    }
    tot |>
      transmute(season = y, season_label = season_label(y), bbref_id, name = name_display,
                age = to_num(age), pos = coalesce(pos, ""), teams, n_teams,
                awards_raw = coalesce(if ("awards" %in% names(tot)) awards else NA_character_, "")) |>
      bind_cols(parse_awards(tot[["awards"]] %||% rep("", nrow(tot)))) |>
      left_join(get(tot, TOTALS), by = "bbref_id") |>
      left_join(get(adv, ADV), by = "bbref_id")
  }) |> list_rbind()
}

nba_seasons <- function() {
  d <- file.path(RAW, "nba_api")
  num <- c("games", "mp", "pts", "trb", "ast", "fga", "fta")
  league <- map(1974:2026, \(y) {
    dash <- file.path(d, sprintf("dash_%d.csv", y))
    lead <- file.path(d, sprintf("leaders_%d.csv", y))
    if (file.exists(dash)) {
      x <- read_csv(dash, show_col_types = FALSE, col_types = cols(.default = "c"))
      src <- "dash"; nm <- "PLAYER_NAME"
    } else if (file.exists(lead)) {
      x <- read_csv(lead, show_col_types = FALSE, col_types = cols(.default = "c"))
      src <- "leaders"; nm <- "PLAYER"
    } else {
      return(NULL)
    }
    x |>
      transmute(nba_id = as.integer(PLAYER_ID), name = .data[[nm]], games = GP, mp = MIN, pts = PTS,
                trb = REB, ast = AST, fga = FGA, fta = FTA, nba_source = src, season = y) |>
      mutate(across(all_of(num), as.numeric))
  }) |> list_rbind()

  # PlayerCareerStats fills LeagueLeaders' pre-1986-87 omission of traded
  # players: the TOT row of a traded season (or a season's only row), used
  # only where the league tables have no row for that player-season.
  careers <- list.files(d, pattern = "^career_.*\\.csv$", full.names = TRUE) |>
    sort() |>
    map(\(f) read_csv(f, show_col_types = FALSE, col_types = cols(.default = "c"))) |>
    keep(\(c) nrow(c) > 0) |>
    map(\(c) c |>
          group_by(SEASON_ID) |>
          filter(TEAM_ABBREVIATION == "TOT" | n() == 1) |>
          ungroup() |>
          transmute(nba_id = as.integer(PLAYER_ID), season = as.integer(substr(SEASON_ID, 1, 4)) + 1L,
                    games = GP, mp = MIN, pts = PTS, trb = REB, ast = AST, fga = FGA, fta = FTA) |>
          mutate(across(all_of(num), as.numeric))) |>
    list_rbind()
  if (nrow(careers) == 0) return(league)
  names <- league |> group_by(nba_id) |> summarise(name = last(name), .groups = "drop")
  allp <- file.path(d, "common_all_players.csv")
  if (file.exists(allp)) {
    names <- bind_rows(names, read_csv(allp, show_col_types = FALSE, col_types = cols(.default = "c")) |>
                         transmute(nba_id = as.integer(PERSON_ID), name = DISPLAY_FIRST_LAST)) |>
      distinct(nba_id, .keep_all = TRUE)
  }
  fill <- careers |>
    anti_join(league, by = c("season", "nba_id")) |>
    left_join(names, by = "nba_id") |>
    mutate(nba_source = "career")
  bind_rows(league, fill |> select(all_of(names(league))))
}

b <- bbref_seasons()
write_csv(b, file.path(OUT, "bbref_player_seasons.csv"), na = "")
cat(sprintf("R bbref: %d player-seasons, %d seasons\n", nrow(b), n_distinct(b$season)))
n <- nba_seasons()
write_csv(n, file.path(OUT, "nba_player_seasons.csv"), na = "")
cat(sprintf("R nba:   %d player-seasons, %d seasons\n", nrow(n), n_distinct(n$season)))
