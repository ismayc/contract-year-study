# Contract-year study: effect estimates, independent R / tidyverse implementation.
#
# Mirrors the definitions in docs/design.md and python/11_contract_effect.py:
# contract year (cy_strict) vs guaranteed non-contract year (nc_strict),
# seasons with 250+ minutes and an expectation, per era x tier:
#   diff     minutes-weighted mean residual BPM, contract year minus comparison,
#            with a player-clustered bootstrap interval
#   fe       within-player WLS (weights = minutes), SE clustered by player
#   placebo  diff after shuffling the flag within each player's seasons
# plus sensitivities (broad definition, high-confidence contract years,
# honors-based stars), Holm-corrected secondary outcomes, and the
# post-contract season.
#
# The bootstrap and placebo use R's RNG, so they are reconciled against the
# Python run by tolerance, not equality (python/12_reconcile.py).
#
# Reads only the R chain's own tables (data/r/), never a table Python built.
# Writes output/effect_{primary,sensitivity,secondary,post,posthoc,contrast}_r.csv;
# with --tag fixed1000 it reads data/r/panel_fixed1000.csv and writes
# output/effect_{primary,sensitivity}_fixed1000_r.csv.
# Run:  Rscript R/11_contract_effect.R [--tag fixed1000]   (after R/10_build_panel.R)

suppressPackageStartupMessages({
  library(readr)
  library(dplyr)
  library(tidyr)
  library(purrr)
})

ROOT <- normalizePath(file.path(dirname(sub("^--file=", "", grep("^--file=", commandArgs(), value = TRUE)[1])), ".."))
if (is.na(ROOT) || !dir.exists(ROOT)) ROOT <- normalizePath(".")
source(file.path(ROOT, "R", "functions.R"))

set.seed(20260929)
N_BOOT <- 2000
N_PLACEBO <- 500
MIN_MP <- 250
ERAS <- tibble(era = c("1974-1976", "1977-1988", "1989-1999", "2000-2026"),
               lo = c(1974, 1977, 1989, 2000), hi = c(1976, 1988, 1999, 2026))
TIERS <- c("star", "starter", "role", "fringe", "all")
SECONDARY <- c("mpg", "games", "ts_pct", "usg_pct", "ws_per_48", "per")
D <- file.path(ROOT, "data", "r")
args <- commandArgs(trailingOnly = TRUE)
TAG <- if ("--tag" %in% args) args[which(args == "--tag") + 1] else "main"
suffix <- if (TAG == "main") "_r.csv" else sprintf("_%s_r.csv", TAG)

panel <- read_csv(file.path(D, if (TAG == "main") "panel.csv" else sprintf("panel_%s.csv", TAG)), show_col_types = FALSE, guess_max = 100000) |>
  select(bbref_id, season, mp, age_bin, resid_bpm, tier, honors_star)
labels <- read_csv(file.path(D, "contract_labels.csv"), show_col_types = FALSE, guess_max = 100000) |>
  select(bbref_id, season, cy_strict, cy_broad, nc_strict, confidence, rookie_deal, cut_offseason, terminated)
stats <- read_csv(file.path(D, "bbref_player_seasons.csv"), show_col_types = FALSE, guess_max = 100000) |>
  select(bbref_id, season, games, ts_pct, usg_pct, ws_per_48, per)
panel <- panel |>
  left_join(labels, by = c("bbref_id", "season")) |>
  left_join(stats, by = c("bbref_id", "season")) |>
  mutate(across(c(cy_strict, cy_broad, nc_strict, rookie_deal, cut_offseason, terminated), \(x) coalesce(x, FALSE)),
         honors_tier = if_else(honors_star, "star", "non_star"))

# ---- estimators -------------------------------------------------------------

diff_boot <- function(df) {
  if (!any(df$cy) || all(df$cy)) return(NULL)
  y <- df$resid; w <- df$mp; f <- df$cy
  pid <- factor(df$bbref_id)
  G <- nlevels(pid)
  agg <- function(v) as.numeric(tapply(v, pid, sum))
  s_cy <- agg(y * w * f); w_cy <- agg(w * f); s_nc <- agg(y * w * !f); w_nc <- agg(w * !f)
  draws <- rmultinom(N_BOOT, G, rep(1 / G, G))  # G x N_BOOT player counts
  boot <- colSums(draws * s_cy) / colSums(draws * w_cy) - colSums(draws * s_nc) / colSums(draws * w_nc)
  boot <- boot[is.finite(boot)]
  # The 99% columns come from the same draws: 1 - 0.05/5 is the Bonferroni
  # level for the five tier groups read at once.
  tibble(diff = wmean(y[f], w[f]) - wmean(y[!f], w[!f]),
         ci_lo = unname(quantile(boot, 0.025)), ci_hi = unname(quantile(boot, 0.975)),
         ci_lo_99 = unname(quantile(boot, 0.005)), ci_hi_99 = unname(quantile(boot, 0.995)),
         n_cy = sum(f), n_nc = sum(!f), players = G,
         mean_cy = wmean(y[f], w[f]), mean_nc = wmean(y[!f], w[!f]))
}

fe <- function(df) {
  x <- df |>
    group_by(bbref_id) |>
    mutate(f = as.numeric(cy),
           y_d = resid - sum(resid * mp) / sum(mp),
           f_d = f - sum(f * mp) / sum(mp)) |>
    filter(max(abs(f_d)) > 1e-12) |>
    ungroup()
  if (nrow(x) < 20 || n_distinct(x$bbref_id) < 10) return(tibble(fe_coef = NA_real_, fe_se = NA_real_, fe_players = NA_integer_))
  est <- wls_cluster(x$y_d, x$f_d, x$mp, x$bbref_id)
  tibble(fe_coef = est[["coef"]], fe_se = est[["se"]], fe_players = n_distinct(x$bbref_id))
}

placebo <- function(df) {
  o <- order(df$bbref_id)
  pid <- df$bbref_id[o]; y <- df$resid[o]; w <- df$mp[o]; f <- df$cy[o]
  vals <- map_dbl(seq_len(N_PLACEBO), \(i) {
    g <- f[order(pid, runif(length(f)))]  # within-player permutation
    if (!any(g) || all(g)) return(NA_real_)
    wmean(y[g], w[g]) - wmean(y[!g], w[!g])
  })
  vals <- vals[!is.na(vals)]
  tibble(placebo_mean = mean(vals), placebo_sd = sqrt(mean((vals - mean(vals))^2)))
}

analysis_sample <- function(p, cy_col, extra = NULL) {
  s <- p |> filter(mp >= MIN_MP, !is.na(resid_bpm), .data[[cy_col]] | nc_strict)
  if (!is.null(extra)) s <- filter(s, !!extra)
  mutate(s, resid = resid_bpm, cy = .data[[cy_col]])
}

cells <- function(s, tier_col, tiers) {
  pmap(ERAS, \(era, lo, hi) {
    e <- filter(s, season >= lo, season <= hi)
    map(tiers, \(t) list(era = era, tier = t,
                         df = if (t == "all") e else filter(e, .data[[tier_col]] == t)))
  }) |> list_flatten()
}

# ---- primary ------------------------------------------------------------------

prim <- map(cells(analysis_sample(panel, "cy_strict"), "tier", TIERS), \(c) {
  r <- diff_boot(c$df)
  if (is.null(r)) return(NULL)
  bind_cols(tibble(spec = "strict", era = c$era, tier = c$tier), r, fe(c$df), placebo(c$df))
}) |> list_rbind()
write_csv(prim, file.path(ROOT, "output", paste0("effect_primary", suffix)), na = "")

# ---- sensitivity --------------------------------------------------------------

specs <- list(
  list(name = "broad", cy = "cy_broad", extra = NULL, tier_col = "tier", tiers = TIERS),
  # High confidence restricts the contract-year group only.
  list(name = "strict_high_conf", cy = "cy_strict", extra = quote(!cy_strict | confidence == "high"),
       tier_col = "tier", tiers = TIERS),
  list(name = "strict_honors_tier", cy = "cy_strict", extra = NULL, tier_col = "honors_tier",
       tiers = c("star", "non_star")))
sens <- map(specs, \(sp) {
  s <- analysis_sample(panel, sp$cy, sp$extra)
  map(cells(s, sp$tier_col, sp$tiers), \(c) {
    r <- diff_boot(c$df)
    if (is.null(r)) return(NULL)
    bind_cols(tibble(spec = sp$name, era = c$era, tier = c$tier), r, fe(c$df))
  }) |> list_rbind()
}) |> list_rbind()
write_csv(sens, file.path(ROOT, "output", paste0("effect_sensitivity", suffix)), na = "")
if (TAG != "main") {
  cat(sprintf("R effects (%s): %d primary cells, %d sensitivity cells\n", TAG, nrow(prim), nrow(sens)))
  quit(status = 0)
}

# ---- secondary outcomes -------------------------------------------------------

p2 <- panel |> mutate(mpg = mp / games)
lag1 <- p2 |> transmute(bbref_id, season = season + 1, across(all_of(SECONDARY), .names = "{.col}_l1"))
p2 <- left_join(p2, lag1, by = c("bbref_id", "season"))
sec <- map(SECONDARY, \(v) {
  q <- p2 |> mutate(chg = .data[[v]] - .data[[paste0(v, "_l1")]])
  ag <- q |> filter(!cy_broad, !cy_strict, !is.na(chg)) |>
    group_by(age_bin) |> summarise(age_chg = sum(chg * mp) / sum(mp), .groups = "drop")
  q <- q |> left_join(ag, by = "age_bin") |> mutate(resid_bpm = chg - age_chg)
  s <- analysis_sample(q, "cy_strict") |> filter(is.finite(resid))
  map(cells(s, "tier", TIERS), \(c) {
    r <- diff_boot(c$df)
    if (is.null(r)) return(NULL)
    se <- (r$ci_hi - r$ci_lo) / (2 * 1.96)
    bind_cols(tibble(outcome = v, era = c$era, tier = c$tier), r,
              tibble(p_boot_normal = if (se > 0) 2 * (1 - pnorm(abs(r$diff) / se)) else NA_real_))
  }) |> list_rbind()
}) |> list_rbind() |>
  group_by(era, tier) |> mutate(p_holm = holm(p_boot_normal)) |> ungroup()
write_csv(sec, file.path(ROOT, "output", "effect_secondary_r.csv"), na = "")

# ---- post-contract season -----------------------------------------------------

nxt <- panel |> transmute(bbref_id, season = season - 1, resid_next = resid_bpm, mp_next = mp)
pp <- panel |>
  filter(mp >= MIN_MP, !is.na(resid_bpm), cy_strict | nc_strict, season < 2026) |>
  left_join(nxt, by = c("bbref_id", "season"))
post <- pmap(ERAS, \(era, lo, hi) {
  map(TIERS, \(t) {
    d <- filter(pp, season >= lo, season <= hi)
    if (t != "all") d <- filter(d, tier == t)
    map(list(contract_year = TRUE, comparison = FALSE), \(g) filter(d, cy_strict == g)) |>
      imap(\(g, name) {
        if (nrow(g) == 0) return(NULL)
        nx <- filter(g, !is.na(resid_next), mp_next >= MIN_MP)
        tibble(era = era, tier = t, group = name, n = nrow(g),
               share_played_next = mean(!is.na(g$mp_next)), n_next_250 = nrow(nx),
               resid_next = if (nrow(nx)) wmean(nx$resid_next, nx$mp_next) else NA_real_)
      }) |> list_rbind()
  }) |> list_rbind()
}) |> list_rbind()
write_csv(post, file.path(ROOT, "output", "effect_post_r.csv"), na = "")

# ---- checks added after the November 28, 2026 review ----------------------
# Not pre-specified. Their own random stream, so the results above keep
# their draws: veteran contracts only (rookie-scale seasons dropped from both
# groups), the comparison group widened to seasons whose deal still covered
# t+1 but ended in an offseason cut, and the role-minus-star contrast from
# one joint player bootstrap.
set.seed(20260930)
vet <- analysis_sample(panel, "cy_strict", quote(!rookie_deal))
cuts <- analysis_sample(panel |> mutate(nc_strict = nc_strict | (cut_offseason & !terminated & !cy_strict)),
                        "cy_strict")
posthoc <- imap(list(veteran_only = vet, comparison_adds_cuts = cuts), \(s, name) {
  map(cells(s, "tier", TIERS), \(c) {
    r <- diff_boot(c$df)
    if (is.null(r)) return(NULL)
    bind_cols(tibble(spec = name, era = c$era, tier = c$tier), r, fe(c$df))
  }) |> list_rbind()
}) |> list_rbind()
write_csv(posthoc, file.path(ROOT, "output", "effect_posthoc_r.csv"), na = "")

contrast_boot <- function(df, a, b) {
  pid <- factor(df$bbref_id)
  G <- nlevels(pid)
  if (!all(c(a, b) %in% df$tier[df$cy]) || !all(c(a, b) %in% df$tier[!df$cy])) return(NULL)
  agg <- function(v) as.numeric(tapply(v, pid, sum))
  part <- function(t, g) {
    k <- df$tier == t & df$cy == g
    list(s = agg(df$resid * df$mp * k), w = agg(df$mp * k),
         point = wmean(df$resid[k], df$mp[k]))
  }
  pa <- list(cy = part(a, TRUE), nc = part(a, FALSE)); pb <- list(cy = part(b, TRUE), nc = part(b, FALSE))
  draws <- rmultinom(N_BOOT, G, rep(1 / G, G))
  d <- function(p) colSums(draws * p$cy$s) / colSums(draws * p$cy$w) - colSums(draws * p$nc$s) / colSums(draws * p$nc$w)
  boot <- d(pa) - d(pb)
  boot <- boot[is.finite(boot)]
  tibble(diff = (pa$cy$point - pa$nc$point) - (pb$cy$point - pb$nc$point),
         ci_lo = unname(quantile(boot, 0.025)), ci_hi = unname(quantile(boot, 0.975)), players = G)
}
s <- analysis_sample(panel, "cy_strict")
contrast <- pmap(ERAS, \(era, lo, hi) {
  r <- contrast_boot(filter(s, season >= lo, season <= hi, tier %in% c("role", "star")), "role", "star")
  if (is.null(r)) NULL else bind_cols(tibble(era = era, contrast = "role_minus_star"), r)
}) |> list_rbind()
write_csv(contrast, file.path(ROOT, "output", "effect_contrast_r.csv"), na = "")

cat(sprintf("R effects: %d primary cells, %d sensitivity cells, %d secondary rows, %d post rows\n",
            nrow(prim), nrow(sens), nrow(sec), nrow(post)))
