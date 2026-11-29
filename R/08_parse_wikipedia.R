# Contract-year study: parse the free-agent tables in Wikipedia's season
# transaction lists, R / tidyverse twin of python/08_parse_wikipedia.py.
#
# Each "List of YYYY-YY NBA season transactions" page has a free agency table
# (Player, Date signed, New team, Former team, Ref). A team cell spanning both
# team columns (colspan=2) is a same-team re-signing. The page for season Y
# lists signings in league year Y.
#
# Writes data/r/wiki_signings.csv (page_season, player, key, date, new_team,
# former_team, same_team, rfa).
#
# Run:  Rscript R/08_parse_wikipedia.R

suppressPackageStartupMessages({
  library(readr)
  library(dplyr)
  library(purrr)
  library(stringr)
})

ROOT <- normalizePath(file.path(dirname(sub("^--file=", "", grep("^--file=", commandArgs(), value = TRUE)[1])), ".."))
if (is.na(ROOT) || !dir.exists(ROOT)) ROOT <- normalizePath(".")
source(file.path(ROOT, "R", "functions.R"))
RAW <- file.path(ROOT, "data", "raw", "wikipedia")
OUT <- file.path(ROOT, "data", "r")
dir.create(OUT, showWarnings = FALSE)

MONTHS <- "January|February|March|April|May|June|July|August|September|October|November|December"
SECTION <- "^==+\\s*(Free [Aa]gen(?:cy|ts)|Signed from free agency|Signings|Free agency)\\s*==+\\s*$"

clean <- function(cell) {
  cell |>
    str_replace_all(sprintf("\\{\\{dts\\|+(?:\\d{4}\\|)?(%s)\\|(\\d{1,2})[^}]*\\}\\}", MONTHS), "\\1 \\2") |>
    str_replace_all(regex("<ref[^>]*/>|<ref[^>]*>.*?</ref>", dotall = TRUE), "") |>
    str_replace_all(regex("<small>.*?</small>|<br\\s*/?>", dotall = TRUE), " ") |>
    str_replace_all("\\{\\{sortname\\|([^|}]+)\\|([^|}]+)[^}]*\\}\\}", "\\1 \\2") |>
    str_replace_all("\\{\\{[^}]*\\}\\}", "") |>
    str_replace_all("\\[\\[(?:[^|\\]]*\\|)?([^\\]]+)\\]\\]", "\\1") |>
    str_replace_all("'''?|\\*+", "") |>
    str_replace_all("\\s+", " ") |>
    str_trim()
}

# 1-based positions of '|' outside {{...}} and [[...]].
top_level_pipes <- function(s) {
  ch <- strsplit(s, "")[[1]]
  n <- length(ch)
  depth <- 0L; out <- integer(0); i <- 1L
  while (i <= n) {
    two <- if (i < n) paste0(ch[i], ch[i + 1]) else ch[i]
    if (two %in% c("{{", "[[")) { depth <- depth + 1L; i <- i + 2L; next }
    if (two %in% c("}}", "]]")) { depth <- max(0L, depth - 1L); i <- i + 2L; next }
    if (ch[i] == "|" && depth == 0L) out <- c(out, i)
    i <- i + 1L
  }
  out
}

# Cells of one table row as a tibble (text, colspan, rowspan). "||" separates
# inline cells; "attrs | content" only when the text before the first
# top-level pipe is attribute syntax.
split_cells <- function(row) {
  out <- list()
  for (line in strsplit(row, "\n", fixed = TRUE)[[1]]) {
    line <- str_trim(line)
    if (!startsWith(line, "|") || startsWith(line, "|-") || startsWith(line, "|}")) next
    body <- substring(line, 2)
    pipes <- top_level_pipes(body)
    parts <- character(0); prev <- 1L; k <- 1L
    while (k <= length(pipes)) {
      p <- pipes[k]
      if (k < length(pipes) && pipes[k + 1] == p + 1L) {
        parts <- c(parts, substr(body, prev, p - 1L))
        prev <- p + 2L; k <- k + 2L
        next
      }
      k <- k + 1L
    }
    parts <- c(parts, substring(body, prev))
    for (part in parts) {
      pp <- top_level_pipes(part)
      if (length(pp) && str_detect(substr(part, 1, pp[1] - 1L), "^\\s*(align|colspan|rowspan|style|class)\\s*=")) {
        attrs <- substr(part, 1, pp[1] - 1L); text <- substring(part, pp[1] + 1L)
      } else {
        attrs <- ""; text <- part
      }
      cs <- str_match(attrs, "colspan\\s*=\\s*\"?(\\d+)")[, 2]
      rs <- str_match(attrs, "rowspan\\s*=\\s*\"?(\\d+)")[, 2]
      out[[length(out) + 1]] <- list(text = text, cs = if (is.na(cs)) 1L else as.integer(cs),
                                     rs = if (is.na(rs)) 1L else as.integer(rs))
    }
  }
  out
}

parse_table <- function(tbl, page_season) {
  rows <- str_split(tbl, "\n\\|-[^\n]*")[[1]]
  carry <- NULL  # list(text, remaining rows)
  out <- list()
  for (r in rows) {
    cells <- split_cells(r)
    if (length(cells) < 2 || (!str_detect(r, fixed("sortname")) && !str_detect(cells[[1]]$text, "\\[\\[[^\\]]+\\]\\]"))) next
    name <- clean(cells[[1]]$text)
    rest <- cells[-1]
    if (length(rest) && str_detect(clean(rest[[1]]$text), sprintf("\\b(%s)\\b", MONTHS))) {
      carry <- list(text = clean(rest[[1]]$text), left = rest[[1]]$rs - 1L)
      rest <- rest[-1]
    } else if (!is.null(carry) && carry$left > 0) {
      carry$left <- carry$left - 1L
    } else {
      carry <- NULL
    }
    if (!length(rest)) next
    same <- rest[[1]]$cs >= 2
    new_team <- clean(rest[[1]]$text)
    former <- if (same) new_team else if (length(rest) > 1) clean(rest[[2]]$text) else ""
    d <- NA_character_
    if (!is.null(carry)) {
      m <- str_match(carry$text, sprintf("(%s) (\\d{1,2})", MONTHS))
      if (!is.na(m[1, 1])) {
        month <- match(m[1, 2], month.name)
        year <- if (month >= 7) page_season - 1L else page_season
        d <- sprintf("%04d-%02d-%02d", year, month, as.integer(m[1, 3]))
      }
    }
    out[[length(out) + 1]] <- tibble(page_season = page_season, player = name, key = norm_name(name),
                                     date = d, new_team = new_team, former_team = former,
                                     same_team = same, rfa = str_detect(r, fixed("RFA")))
  }
  list_rbind(out)
}

files <- sort(list.files(RAW, pattern = "^transactions_.*\\.wikitext$", full.names = TRUE))
rows <- map(files, \(f) {
  y <- as.integer(str_split_i(tools::file_path_sans_ext(basename(f)), "_", 2))
  w <- read_file(f)
  m <- str_locate(w, regex(SECTION, multiline = TRUE))
  if (is.na(m[1, 1])) return(NULL)
  after <- substring(w, m[1, 2] + 1)
  end <- str_locate(after, regex("^==[^=]", multiline = TRUE))
  sec <- if (is.na(end[1, 1])) after else substr(after, 1, end[1, 1] - 1)
  tbls <- str_extract_all(sec, regex("\\{\\|.*?\n\\|\\}", dotall = TRUE))[[1]]
  tbls <- tbls[str_detect(tbls, fixed("Former team")) | str_detect(str_to_lower(tbls), fixed("former team"))]
  map(tbls, \(t) parse_table(t, y)) |> list_rbind()
}) |> list_rbind()
write_csv(rows, file.path(OUT, "wiki_signings.csv"), na = "")
cat(sprintf("R wikipedia: %d signings from %d pages\n", nrow(rows), length(files)))
