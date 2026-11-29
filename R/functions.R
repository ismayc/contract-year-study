# Pure helpers for the contract-year study's R implementation.
#
# Deterministic and free of I/O so tests/R/test_functions.R can check them
# against hand-worked fixtures. The Python twins live in python/10 and
# python/11; python/12_reconcile.py checks the two implementations agree.

# Minutes-weighted mean.
wmean <- function(x, w) sum(x * w) / sum(w)

# Weighted prior-BPM expectation: sum(w_k m_k b_k) / (sum(w_k m_k) + R),
# NA when the player has no prior minutes. Missing lags count as zero.
expected_bpm <- function(num, den, regress_min) {
  ifelse(den > 0, num / (den + regress_min), NA_real_)
}

# Tier from the within-season VORP percentile.
tier_of <- function(pct) {
  dplyr::case_when(pct > 0.90 ~ "star", pct > 0.70 ~ "starter",
                   pct > 0.30 ~ "role", TRUE ~ "fringe")
}

# Cluster-robust SE for a no-intercept WLS of y on x (both already demeaned
# within player), matching the small-sample factor G/(G-1) * (N-1)/(N-K)
# with K = 1. Returns c(coef, se).
wls_cluster <- function(y, x, w, cluster) {
  sxx <- sum(w * x * x)
  beta <- sum(w * x * y) / sxx
  e <- y - beta * x
  score <- tapply(w * x * e, cluster, sum)
  g <- length(score)
  n <- length(y)
  # (n - 1) / (n - K) is exactly 1 when K = 1, leaving G / (G - 1).
  v <- sum(score^2) / sxx^2 * (g / (g - 1)) * ((n - 1) / (n - 1L))
  c(coef = beta, se = sqrt(v))
}

# Holm step-down adjustment (same as stats::p.adjust(p, "holm")).
holm <- function(p) stats::p.adjust(p, method = "holm")

# ---- parsing and labeling helpers (R twins of python/ctlib.py) ---------------
# Written from the rules in docs/design.md and the Python docstrings; the R
# chain parses the raw pages itself and never reads a table Python built.

# Cross-source name key: strip diacritics, casefold (sharp s to ss), Turkish
# dotless i, generational suffixes, then every non-alphanumeric character.
norm_name <- function(x) {
  x <- stringi::stri_trans_nfkd(x)
  x <- stringi::stri_replace_all_regex(x, "\\p{Mn}", "")
  x <- stringi::stri_trans_casefold(x)
  x <- stringi::stri_replace_all_fixed(x, "ı", "i")
  x <- stringi::stri_trim_both(x)
  x <- stringi::stri_replace_first_regex(x, "[\\s,]+(jr|sr|ii|iii|iv)\\.?$", "")
  stringi::stri_replace_all_regex(x, "[^a-z0-9]", "")
}

# Basketball-Reference's combined row for a traded player ("TOT", "2TM", ...).
is_multi_team <- function(team) grepl("^(TOT|[0-9]TM)$", team)

# 1998 -> "1997-98".
season_label <- function(end_year) sprintf("%d-%s", end_year - 1L, substr(as.character(end_year), 3, 4))

# Award flags from a season "awards" cell such as "MVP-3,AS,NBA1".
parse_awards <- function(text) {
  parts <- strsplit(dplyr::coalesce(text, ""), ",", fixed = TRUE)
  parts <- lapply(parts, \(p) trimws(p)[trimws(p) != ""])
  tibble::tibble(all_star = vapply(parts, \(p) "AS" %in% p, logical(1)),
                 all_nba = vapply(parts, \(p) any(c("NBA1", "NBA2", "NBA3") %in% p), logical(1)),
                 mvp = vapply(parts, \(p) "MVP-1" %in% p, logical(1)),
                 dpoy = vapply(parts, \(p) "DPOY-1" %in% p, logical(1)))
}

# Text to number; blank or unparseable text is NA.
to_num <- function(s) suppressWarnings(as.numeric(trimws(s)))

# NBA league year of an event date: the year turns over on July 1.
league_year_of <- function(d) {
  d <- as.Date(d)
  as.integer(format(d, "%Y")) + as.integer(as.integer(format(d, "%m")) >= 7)
}

# Regular-season opening day of a season (end year), as an ISO date string.
opener_iso <- function(season) {
  special <- c("1999" = "1999-02-05", "2012" = "2011-12-25", "2021" = "2020-12-22")
  out <- sprintf("%d-10-25", season - 1L)
  hit <- as.character(season) %in% names(special)
  out[hit] <- special[as.character(season[hit])]
  unname(out)
}

# Scheduled length of a first-round rookie-scale deal (team options counted
# as exercised): 3 seasons for 1995-97 drafts, 4 from 1998; NA otherwise.
rookie_scale_seasons <- function(draft_year, draft_round) {
  dplyr::case_when(draft_round != 1 | draft_year < 1995 ~ NA_integer_,
                   draft_year <= 1997 ~ 3L, TRUE ~ 4L)
}

# Where does a new contract start, judged by the salary path alone? Within
# one post-1999 contract the raises are a fixed dollar amount, so the path is
# arithmetic. Returns TRUE (break before this season), FALSE (continues the
# spell), or NA (cannot tell) per season; the first season is always NA. The
# second season of a spell stays NA until a third confirms the raise; a
# one-season blip that the next season rejoins is not a break.
raise_breaks <- function(salaries, usable, tol = 0.015) {
  n <- length(salaries)
  out <- rep(NA, n)
  start <- NA_integer_
  if (n < 2) return(out)
  for (j in 2:n) {
    a <- salaries[j - 1]; b <- salaries[j]
    if (!(usable[j - 1] && usable[j]) || is.na(a) || is.na(b)) {
      start <- NA_integer_
      next
    }
    if (is.na(start)) start <- j - 1L
    if (j == start + 1L) next
    d <- salaries[start + 1L] - salaries[start]
    fits <- abs(b - (salaries[start] + d * (j - start))) <= tol * salaries[start]
    if (!fits && j < n && usable[j + 1] && !is.na(salaries[j + 1])) {
      fits <- abs(salaries[j + 1] - (salaries[start] + d * (j + 1 - start))) <= tol * salaries[start]
    }
    if (fits) {
      out[j] <- FALSE
      if (is.na(out[start + 1L])) out[start + 1L] <- FALSE
    } else {
      out[j] <- TRUE
      start <- j
    }
  }
  out
}

# Ratcliff-Obershelp similarity, the same value as Python's
# difflib.SequenceMatcher(None, a, b).ratio() for strings under 200
# characters (no junk heuristic applies there).
seq_ratio <- function(a, b) {
  x <- strsplit(a, "")[[1]]; y <- strsplit(b, "")[[1]]
  matched <- function(alo, ahi, blo, bhi) {
    if (alo > ahi || blo > bhi) return(0L)
    best_i <- alo; best_j <- blo; best_k <- 0L
    prev <- integer(0)
    for (i in alo:ahi) {
      cur <- integer(0)
      for (j in blo:bhi) {
        if (x[i] == y[j]) {
          k <- (if (j > blo && !is.na(prev[as.character(j - 1)])) prev[as.character(j - 1)] else 0L) + 1L
          cur[as.character(j)] <- k
          if (k > best_k) {
            best_i <- i - k + 1L; best_j <- j - k + 1L; best_k <- k
          }
        }
      }
      prev <- cur
    }
    if (best_k == 0L) return(0L)
    best_k + matched(alo, best_i - 1L, blo, best_j - 1L) +
      matched(best_i + best_k, ahi, best_j + best_k, bhi)
  }
  tot <- length(x) + length(y)
  if (tot == 0) return(1)
  unname(2 * matched(1L, length(x), 1L, length(y)) / tot)
}
