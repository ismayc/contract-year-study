# Contract-year study: cross-validate the two performance sources, R /
# tidyverse twin of python/03_reconcile_sources.py, on the R chain's own
# parsed season tables (data/r/, from R/02_parse_seasons.R).
#
# Matching, per season, one-to-one:
#   1. name pass:  (season, name key), after the audited aliases in
#                  data/manual/aliases.csv; same-name players go greedily to
#                  the closest (games, points)
#   2. stats pass: leftover rows with identical (season, games, points) and a
#                  name similarity of at least 0.6, accepted only when the
#                  candidate is unique on both sides
# Grades: exact, close (games within 1, points within max(5, 1%), minutes
# within max(1, 2%)), minutes_gap, gross (a wrong match or a data error).
# Gate: no gross rows, and from 1977-78 on every season matches at least 97%
# once LeagueLeaders' documented pre-1986-87 traded-player gap is excluded.
#
# Writes output/source_reconcile_by_season_r.csv and
# output/source_mismatches_r.csv. Exits non-zero when the gate fails.
#
# Run:  Rscript R/03_reconcile_sources.R

suppressPackageStartupMessages({
  library(readr)
  library(dplyr)
  library(purrr)
})

ROOT <- normalizePath(file.path(dirname(sub("^--file=", "", grep("^--file=", commandArgs(), value = TRUE)[1])), ".."))
if (is.na(ROOT) || !dir.exists(ROOT)) ROOT <- normalizePath(".")
source(file.path(ROOT, "R", "functions.R"))
D <- file.path(ROOT, "data", "r")
GATE_MATCH <- 0.97
LEADERS_TRADED_GAP_BEFORE <- 1987

# Take candidate pairs in ascending distance, keeping a pair only when
# neither side is already used.
greedy_pairs <- function(cand) {
  cand <- arrange(cand, dist, season, bbref_id, nba_id)
  used_b <- character(0); used_n <- character(0); keep <- logical(nrow(cand))
  kb <- paste(cand$season, cand$bbref_id); kn <- paste(cand$season, cand$nba_id)
  for (i in seq_len(nrow(cand))) {
    if (kb[i] %in% used_b || kn[i] %in% used_n) next
    used_b <- c(used_b, kb[i]); used_n <- c(used_n, kn[i]); keep[i] <- TRUE
  }
  cand[keep, ]
}

grade <- function(df) {
  df |>
    mutate(dg = abs(games - games_n), dp = abs(pts - pts_n), dm = abs(mp - mp_n),
           same = dg <= 1 & dp <= pmax(5, 0.01 * pts),
           mp_ok = dm <= pmax(1, 0.02 * mp),
           grade = case_when(!same ~ "gross", !mp_ok ~ "minutes_gap",
                             dg == 0 & dp == 0 ~ "exact", TRUE ~ "close"),
           mp_rel_diff = (mp_n - mp) / mp) |>
    select(-dg, -dp, -dm, -same, -mp_ok)
}

b <- read_csv(file.path(D, "bbref_player_seasons.csv"), show_col_types = FALSE, guess_max = 100000)
n <- read_csv(file.path(D, "nba_player_seasons.csv"), show_col_types = FALSE, guess_max = 100000)
alias <- read_csv(file.path(ROOT, "data", "manual", "aliases.csv"), show_col_types = FALSE)
to_bbref <- setNames(norm_name(alias$bbref_name), norm_name(alias$nba_name))

bx <- b |> transmute(season, key = norm_name(name), bbref_id, name, n_teams, games, mp, pts)
nx <- n |>
  mutate(k = norm_name(name), key = coalesce(unname(to_bbref[k]), k)) |>
  transmute(season, key, nba_id, nba_name = name, games_n = games, mp_n = mp, pts_n = pts, nba_source)

p1 <- bx |>
  inner_join(nx, by = c("season", "key"), relationship = "many-to-many") |>
  mutate(dist = abs(games - games_n) + abs(pts - pts_n) / 10) |>
  greedy_pairs() |>
  mutate(match_pass = "name")

lb <- anti_join(bx, p1, by = c("season", "bbref_id"))
ln <- anti_join(nx, p1, by = c("season", "nba_id"))
p2 <- lb |>
  inner_join(ln |> select(-key) |> rename(games = games_n, pts = pts_n),
             by = c("season", "games", "pts"), relationship = "many-to-many") |>
  mutate(games_n = games, pts_n = pts,
         sim = map2_dbl(norm_name(name), norm_name(nba_name), seq_ratio)) |>
  filter(sim >= 0.6) |>
  filter(n() == 1, .by = c(season, bbref_id)) |>
  filter(n() == 1, .by = c(season, nba_id)) |>
  mutate(dist = 0, match_pass = "stats") |>
  select(all_of(names(p1)))

matched <- grade(bind_rows(p1, p2))
unmatched <- bx |>
  anti_join(matched, by = c("season", "bbref_id")) |>
  mutate(known_gap = season < LEADERS_TRADED_GAP_BEFORE & n_teams > 1)

by <- bx |>
  count(season, name = "bbref_rows") |>
  left_join(matched |>
              summarise(matched = n(), exact = sum(grade == "exact"), close = sum(grade == "close"),
                        minutes_gap = sum(grade == "minutes_gap"),
                        mp_rel_diff_median = median(mp_rel_diff), gross = sum(grade == "gross"),
                        .by = season), by = "season") |>
  left_join(unmatched |> summarise(known_gap = sum(known_gap), .by = season), by = "season") |>
  mutate(across(-season, \(x) coalesce(x, 0)),
         match_rate_ex_gap = matched / (bbref_rows - known_gap),
         match_rate_raw = matched / bbref_rows) |>
  arrange(season)
write_csv(by, file.path(ROOT, "output", "source_reconcile_by_season_r.csv"))
bind_rows(
  unmatched |> transmute(season, bbref_id, name, games, pts,
                         kind = if_else(known_gap, "unmatched_known_gap", "unmatched")),
  matched |> filter(grade != "exact") |> transmute(season, bbref_id, name, games, pts, kind = grade)) |>
  arrange(season, kind, name) |>
  write_csv(file.path(ROOT, "output", "source_mismatches_r.csv"))
matched |> distinct(bbref_id, nba_id) |> arrange(bbref_id) |> write_csv(file.path(D, "crosswalk.csv"))

failing <- by |> filter(season >= 1978, match_rate_ex_gap < GATE_MATCH)
gross <- sum(matched$grade == "gross")
cat(sprintf("R source reconcile: %d of %d matched; seasons below match gate: %d; gross rows: %d\n",
            nrow(matched), nrow(bx), nrow(failing), gross))
if (nrow(failing) || gross) quit(status = 1)
cat("R SOURCE RECONCILE PASSED\n")
