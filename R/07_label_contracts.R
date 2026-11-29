# Contract-year study: label every player-season's contract status, R /
# tidyverse twin of python/07_label_contracts.py, run on the R chain's own
# parsed tables (data/r/, from R/02, R/06, and R/08).
#
# For a season t the player played: did his contract end after t, and if so,
# was the next deal already secured before t began? End signals: a signing in
# league year t+1 (sign), a team change with no trade or waiver claim (move),
# a salary-path break at t+1 (salary; counts toward confidence only, per
# Amendment 2), the last rookie-scale season (rookie), no NBA season t+1
# (exit), and a Wikipedia offseason signing (wiki). Continuation: an unbroken
# salary path, a rookie-scale season before the last, or a current-contract
# table listing t+1. Secured: an extension dated before t's opener for the
# deal ending at t. Terminated: waived or released during t. Cut in the
# offseason before t+1 with the deal still running: in neither group.
# Option years cannot be seen before 2017-18, so they are not excluded.
#
# Writes data/r/contract_labels.csv, or data/r/contract_labels_bbref.csv with
# --bbref-only (the labeler that never reads Wikipedia, scored against it).
#
# Run:  Rscript R/07_label_contracts.R [--bbref-only]

suppressPackageStartupMessages({
  library(readr)
  library(dplyr)
  library(tidyr)
  library(purrr)
  library(stringr)
})

ROOT <- normalizePath(file.path(dirname(sub("^--file=", "", grep("^--file=", commandArgs(), value = TRUE)[1])), ".."))
if (is.na(ROOT) || !dir.exists(ROOT)) ROOT <- normalizePath(".")
source(file.path(ROOT, "R", "functions.R"))
D <- file.path(ROOT, "data", "r")
USE_WIKI <- !("--bbref-only" %in% commandArgs(trailingOnly = TRUE))

LAST_SEASON <- 2026L
SIGN_KINDS <- c("signed_fa", "signed_multi", "signed_other", "resigned", "rest_of_season", "converted")
FRINGE_KINDS <- c("ten_day", "two_way", "exhibit10")
CUT_KINDS <- c("waived", "released")
# "Minimum salaries were given to all players without salary data in 1988-89,
# and 1990-91 through 2004-05" (Basketball-Reference).
IMPUTED_SEASONS <- c(1989L, 1991:2005)

# Polars' default quantile ("nearest"): the sorted value at round((n-1) q),
# rounding half away from zero.
q_nearest <- function(x, q) {
  x <- sort(x)
  x[floor((length(x) - 1) * q + 0.5) + 1]
}

# One salary per player-season (the first listed row) and whether it is
# usable: in the imputed seasons, a salary at or below that season's modal
# low value (the most common salary in the bottom decile; a count tie goes to
# the larger salary) is the imputed minimum, not a contract figure.
usable_salaries <- function(sal) {
  first <- sal |>
    arrange(bbref_id, season, row) |>
    summarise(salary = first(salary), sal_team = first(team), .by = c(bbref_id, season))
  floor_tbl <- first |>
    filter(season %in% IMPUTED_SEASONS, !is.na(salary)) |>
    filter(salary <= q_nearest(salary, 0.10), .by = season) |>
    count(season, salary) |>
    arrange(season, desc(n), desc(salary)) |>
    slice_head(n = 1, by = season) |>
    select(season, modal_min = salary)
  first |>
    left_join(floor_tbl, by = "season") |>
    mutate(sal_usable = !is.na(salary) &
             !(season %in% IMPUTED_SEASONS & coalesce(salary <= modal_min, FALSE)))
}

label_player <- function(pid, seasons, sal, events, draft, future, wiki_next) {
  played <- seasons$season
  teams <- setNames(seasons$teams, played)
  s_of <- \(t, col) { i <- match(t, sal$season); if (is.na(i)) NA else sal[[col]][i] }

  rookie_final <- NA_integer_; rookie_seasons <- integer(0); first_season <- NA_integer_
  if (nrow(draft)) {
    len <- rookie_scale_seasons(draft$draft_year, draft$round)
    first_season <- draft$draft_year + 1L
    if (!is.na(len)) {
      rookie_seasons <- seq(draft$draft_year + 1L, draft$draft_year + len)
      rookie_final <- draft$draft_year + len
    }
  }

  # Salary path over played seasons, extended by the current-contract table
  # for a player still active in the last season.
  fut_seasons <- if (length(played) && played[length(played)] == LAST_SEASON) sort(as.integer(names(future)[as.integer(names(future)) > LAST_SEASON])) else integer(0)
  path <- c(played, fut_seasons)
  cut_in <- unique(events$league_year[events$kind %in% CUT_KINDS & events$date >= opener_iso(events$league_year)])
  s_vals <- map_dbl(path, \(t) if (t <= LAST_SEASON) as.numeric(s_of(t, "salary")) else as.numeric(future[[as.character(t)]]))
  s_ok <- map_lgl(path, \(t) {
    u <- if (t <= LAST_SEASON) isTRUE(s_of(t, "sal_usable")) else !is.na(future[[as.character(t)]])
    u && !(t %in% rookie_seasons) && !(t %in% cut_in)
  })
  brk <- setNames(raise_breaks(s_vals, s_ok), path)
  b_of <- \(t) if (as.character(t) %in% names(brk)) brk[[as.character(t)]] else NA
  in_brk <- \(t) as.character(t) %in% names(brk)
  consecutive <- setNames(c(diff(played) == 1, FALSE), played)

  # A same-team signing in a league year the current deal still covers is an
  # extension, not a new deal (Basketball-Reference often logs extensions as
  # "Signed a multi-year contract").
  if (nrow(events)) {
    holder <- map_chr(events$league_year, \(L) str_to_lower(coalesce(as.character(s_of(L, "sal_team")), "")))
    same_team <- holder != "" & holder == str_to_lower(coalesce(events$team, ""))
    covered <- map_lgl(events$league_year, \(L)
      (L %in% rookie_seasons && !identical(L, first_season)) || identical(b_of(L), FALSE))
    ext <- events$kind %in% SIGN_KINDS & map_lgl(events$league_year, in_brk) & same_team & covered
    events$kind[ext] <- "extension"
  }

  # Each extension secures the final season f of the deal it extends: the
  # first of L, L+1, L+2 that the salary path or rookie schedule shows ending.
  secured_at <- character(0)
  for (k in which(events$kind == "extension")) {
    L <- events$league_year[k]
    f <- L
    for (s in c(L, L + 1L, L + 2L)) {
      if (in_brk(s) && ((in_brk(s + 1L) && isTRUE(b_of(s + 1L))) || identical(s, rookie_final))) { f <- s; break }
    }
    kind <- if (events$date[k] < opener_iso(f)) "before" else "midseason"
    if (!identical(unname(secured_at[as.character(f)]), "before")) secured_at[as.character(f)] <- kind
  }

  map(played, \(t) {
    nx <- t + 1L
    ev_next <- events[events$league_year == nx, ]
    ev_t <- events[events$league_year == t, ]
    sig <- character(0)
    cuts <- ev_next$date[ev_next$kind %in% CUT_KINDS]
    signs <- ev_next[ev_next$kind %in% SIGN_KINDS, ]
    if (nrow(signs) && any(signs$date < opener_iso(nx) | map_lgl(signs$date, \(d) !any(cuts < d)))) sig <- c(sig, "sign")
    if (as.character(nx) %in% names(teams)) {
      prev_last <- tail(str_split(teams[[as.character(t)]], fixed("|"))[[1]], 1)
      next_first <- str_split(teams[[as.character(nx)]], fixed("|"))[[1]][1]
      traded <- any(ev_next$kind %in% c("traded", "claimed")) ||
        any(ev_t$kind %in% c("traded", "claimed") & ev_t$date >= opener_iso(t))
      if (prev_last != next_first && !traded) sig <- c(sig, "move")
      if (consecutive[[as.character(t)]] && isTRUE(b_of(nx))) sig <- c(sig, "salary")
    } else if (nx <= LAST_SEASON) {
      sig <- c(sig, "exit")
    }
    if (identical(rookie_final, t)) sig <- c(sig, "rookie")
    if (t %in% wiki_next) sig <- c(sig, "wiki")

    secured <- if (as.character(t) %in% names(secured_at)) secured_at[[as.character(t)]] else NA_character_
    terminated <- t %in% cut_in
    first_sign <- min(c(ev_next$date[ev_next$kind %in% c(SIGN_KINDS, FRINGE_KINDS)], "9999"))
    cut_offseason <- any(ev_next$kind %in% CUT_KINDS & ev_next$date < opener_iso(nx) & ev_next$date < first_sign)
    continues_ev <-
      (consecutive[[as.character(t)]] && identical(b_of(nx), FALSE) && !any(c("sign", "move", "rookie", "wiki") %in% sig)) ||
      (t %in% rookie_seasons && !identical(t, rookie_final) && !any(c("sign", "wiki") %in% sig)) ||
      (t == LAST_SEASON && as.character(nx) %in% names(future) && !isTRUE(b_of(nx)))
    # Amendment 2: a salary break alone does not make a season final.
    final_ev <- any(c("sign", "move", "rookie", "exit", "wiki") %in% sig)
    status <- if (final_ev && !continues_ev) "final" else if (continues_ev && !final_ev) "continues" else "unknown"
    if (identical(secured, "before") && status == "unknown") status <- "final"
    if (cut_offseason && status != "continues" && !("rookie" %in% sig)) status <- "unknown"
    conf <- if (any(c("sign", "move", "rookie", "wiki") %in% sig)) "high" else if ("salary" %in% sig) "medium" else "low"
    cy_broad <- status == "final" && !terminated
    cy_strict <- cy_broad && is.na(secured)
    tibble(bbref_id = pid, season = t, status = status, signals = paste(sig, collapse = "|"),
           secured = coalesce(secured, ""), terminated = terminated, cut_offseason = cut_offseason,
           cy_broad = cy_broad, cy_strict = cy_strict,
           nc_strict = status == "continues" && !terminated, confidence = conf,
           rookie_deal = t %in% rookie_seasons, salary = as.numeric(s_of(t, "salary")),
           sal_usable = isTRUE(s_of(t, "sal_usable")))
  }) |> list_rbind()
}

# bbref_id -> seasons t after which Wikipedia lists an offseason (or
# undated) signing from an NBA team; names matched only where unique among
# the players of season t.
wiki_endings <- function(players, sal_teams) {
  w <- read_csv(file.path(D, "wiki_signings.csv"), show_col_types = FALSE,
                col_types = cols(.default = "c", page_season = "i"))
  w <- w |> filter(former_team %in% sal_teams, is.na(date) | as.integer(substr(date, 6, 7)) >= 7)
  p <- players |>
    transmute(season, bbref_id, key = norm_name(name)) |>
    filter(n() == 1, .by = c(season, key))
  w |>
    mutate(season = page_season - 1L) |>
    inner_join(p, by = c("season", "key"), relationship = "many-to-many") |>
    distinct(bbref_id, season)
}

players <- read_csv(file.path(D, "bbref_player_seasons.csv"), show_col_types = FALSE,
                    col_types = cols(.default = "c", season = "i"))
sal_raw <- read_csv(file.path(D, "player_salaries.csv"), show_col_types = FALSE,
                    col_types = cols(bbref_id = "c", season = "i", team = "c", salary = "d", row = "i"))
events <- read_csv(file.path(D, "player_events.csv"), show_col_types = FALSE,
                   col_types = cols(.default = "c", league_year = "i"))
draft <- read_csv(file.path(D, "player_draft.csv"), show_col_types = FALSE,
                  col_types = cols(.default = "c", draft_year = "i", round = "i", pick = "i"))
now <- read_csv(file.path(D, "player_contract_now.csv"), show_col_types = FALSE,
                col_types = cols(.default = "c", season = "i", salary = "d"))
sal <- usable_salaries(sal_raw)
wiki <- if (USE_WIKI) wiki_endings(players, unique(sal_raw$team)) else tibble(bbref_id = character(), season = integer())
have <- union(events$bbref_id, sal$bbref_id)

sal_by <- split(sal, sal$bbref_id)
ev_by <- split(events, events$bbref_id)
dr_by <- split(draft, draft$bbref_id)
# Two contract tables can list the same season; the later row wins, as in
# the Python twin's dict.
fut_by <- split(now, now$bbref_id) |>
  map(\(x) { x <- slice_tail(x, n = 1, by = season); setNames(as.list(x$salary), x$season) })
wiki_by <- split(wiki$season, wiki$bbref_id)
empty_ev <- events[0, ]; empty_dr <- draft[0, ]; empty_sal <- sal[0, ]

ss <- players |>
  select(bbref_id, season, teams) |>
  filter(bbref_id %in% have) |>
  arrange(season)
ids <- unique(ss$bbref_id)
by_player <- split(ss, factor(ss$bbref_id, levels = ids))
lab <- map(ids, \(pid) {
  s <- by_player[[pid]]
  ps <- sal_by[[pid]] %||% empty_sal
  # A blank teams field (no per-team stint) falls back to the salary team.
  s$teams <- ifelse(is.na(s$teams) | s$teams == "",
                    coalesce(ps$sal_team[match(s$season, ps$season)], ""), s$teams)
  label_player(pid, s, ps, ev_by[[pid]] %||% empty_ev, dr_by[[pid]] %||% empty_dr,
               fut_by[[pid]] %||% list(), wiki_by[[pid]] %||% integer(0))
}) |> list_rbind()

write_csv(lab, file.path(D, if (USE_WIKI) "contract_labels.csv" else "contract_labels_bbref.csv"), na = "")
cat(sprintf("R labels: %d player-seasons for %d players; cy_strict %d, cy_broad %d, nc_strict %d\n",
            nrow(lab), n_distinct(lab$bbref_id), sum(lab$cy_strict), sum(lab$cy_broad), sum(lab$nc_strict)))
