# Contract-year study: parse Patricia Bender's 2017-18 contracts snapshot,
# R / tidyverse twin of python/04_parse_bender.py. One row per listed
# contract: fa_year (the summer the player becomes a free agent; 2018 means
# 2017-18 was the deal's last season), rookie-scale flag, option type,
# restricted flag, extension flag, and the G League (nbadl) flag.
#
# Writes data/r/bender_2017_18.csv.
# Run:  Rscript R/04_parse_bender.R

suppressPackageStartupMessages({
  library(readr)
  library(dplyr)
  library(purrr)
  library(stringr)
})

ROOT <- normalizePath(file.path(dirname(sub("^--file=", "", grep("^--file=", commandArgs(), value = TRUE)[1])), ".."))
if (is.na(ROOT) || !dir.exists(ROOT)) ROOT <- normalizePath(".")
SRC <- file.path(ROOT, "data", "raw", "bender", "contracts_2017-18.txt")
OUT <- file.path(ROOT, "data", "r")
dir.create(OUT, showWarnings = FALSE)

TEAM_RE <- "^([A-Z][A-Za-z0-9. ]+?)\\s{2,}Date\\s"
ROW_RE <- "^(.+?)\\s\\.{2,}\\s+(.*)$"
FA_RE <- "'(\\d{2})(?:[-+](\\d{2}))?\\s*$"
OPTS <- c("xp-opt", "xt-opt", "p&t-opt", "p-opt", "t-opt", "x-opt")

parse_line <- function(team, line) {
  m <- str_match(str_trim(line, "right"), ROW_RE)
  if (is.na(m[1, 1])) return(NULL)
  rest <- m[1, 3]
  fa <- str_match(rest, FA_RE)
  opt <- OPTS[map_lgl(OPTS, \(o) str_detect(rest, fixed(o)))]
  tibble(team = team, name = str_trim(m[1, 2]),
         signed_dates = paste(str_extract_all(rest, "\\d{1,2}/\\d{1,2}/\\d{2}")[[1]], collapse = "|"),
         fa_year = if (is.na(fa[1, 1])) NA_integer_ else 2000L + as.integer(fa[1, 2]),
         fa_year_alt = if (is.na(fa[1, 3])) NA_integer_ else 2000L + as.integer(fa[1, 3]),
         rookie_scale = str_detect(rest, "\\brc\\b"),
         option = if (length(opt)) opt[1] else "",
         restricted_flag = str_detect(rest, "\\s[r]\\s+'"),
         extension = str_detect(rest, fixed("(ext)")),
         nbadl = str_detect(rest, fixed("nbadl")),
         raw = rest)
}

team <- NULL; last_line <- NULL; rows <- list()
for (line in read_lines(SRC)) {
  t <- str_match(line, TEAM_RE)
  if (!is.na(t[1, 1])) {
    team <- str_trim(t[1, 2]); last_line <- NULL
    next
  }
  if (!is.null(team) && !is.null(last_line) && startsWith(line, " ") && str_trim(line) != "") {
    # A long contract history wraps onto an indented line.
    last_line <- paste(str_trim(last_line, "right"), str_trim(line))
    rows[[length(rows)]] <- parse_line(team, last_line)
    next
  }
  if (!is.null(team) && str_detect(str_replace_all(line, fixed(".."), ". ."), fixed(". .")) &&
      !str_detect(line, fixed("Player"))) {
    r <- parse_line(team, line)
    if (!is.null(r)) {
      rows[[length(rows) + 1]] <- r
      last_line <- line
    }
    next
  }
  last_line <- NULL
}
df <- list_rbind(rows)
write_csv(df, file.path(OUT, "bender_2017_18.csv"), na = "")
cat(sprintf("R bender: %d contracts, %d teams; fa_year missing on %d\n",
            nrow(df), n_distinct(df$team), sum(is.na(df$fa_year))))
