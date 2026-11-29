# Contract-year study: parse the cached raw player pages, R / tidyverse twin
# of python/06_parse_players.py. The salary, transaction, and contract tables
# sit inside HTML comments, so they are located in the raw text first.
#
# Writes under data/r/:
#   player_salaries.csv      bbref_id, season (end year), team, salary, row
#   player_events.csv        bbref_id, date, league_year, kind, team, text
#   player_draft.csv         bbref_id, draft_year, round, pick, team
#   player_contract_now.csv  bbref_id, season, salary, option
#
# Run:  Rscript R/06_parse_players.R

suppressPackageStartupMessages({
  library(readr)
  library(dplyr)
  library(purrr)
  library(stringr)
  library(xml2)
})

ROOT <- normalizePath(file.path(dirname(sub("^--file=", "", grep("^--file=", commandArgs(), value = TRUE)[1])), ".."))
if (is.na(ROOT) || !dir.exists(ROOT)) ROOT <- normalizePath(".")
source(file.path(ROOT, "R", "functions.R"))
invisible(Sys.setlocale("LC_TIME", "C"))  # English month names in the event dates
PAGES <- file.path(ROOT, "data", "raw", "bbref", "players")
OUT <- file.path(ROOT, "data", "r")
dir.create(OUT, showWarnings = FALSE)

# Event taxonomy, first match wins (the same phrase census as the Python twin).
KINDS <- c(
  extension = "^Signed a contract extension|extension on deal signed",
  resigned = "^Re-signed",
  two_way = "two-way contract",
  ten_day = "\\d+-day contract|10-day",
  exhibit10 = "Exhibit \\d+ contract",
  rest_of_season = "for the rest of the season",
  signed_multi = "^Signed a multi-year contract",
  signed_fa = "^Signed as (?:a|an) (?:veteran |unrestricted |restricted )?free agent",
  signed_other = "^Signed",
  converted = "^Converted from a two-way",
  drafted = "^Drafted by",
  traded = "[Tt]raded by",
  waived = "^Waived by",
  released = "^Released by",
  claimed = "^Claimed on waivers",
  retired = "[Rr]etire",
  assigned = "^(Assigned to|Recalled from|Sent to)")
DATE_RE <- "([A-Z][a-z]+ \\d{1,2}, \\d{4})\\s*:\\s*"
DRAFT_RE <- paste0("Drafted by the (.+?) in the (\\d)(?:st|nd|rd|th) round ",
                   "\\((\\d+)(?:st|nd|rd|th) pick\\) of the (\\d{4}) (?:NBA|ABA) Draft")
TEAM_RE <- "(?:with|by|to) the ([A-Z][A-Za-z0-9. ]+?)(?: \\.| in | for | to | with |\\.|$)"

classify <- function(text) {
  hit <- names(KINDS)[map_lgl(KINDS, \(p) str_detect(text, p))]
  if (length(hit)) hit[1] else "other"
}

# A cell's text the way the Python parser reads it: every text piece
# trimmed, empty pieces dropped, the rest joined with `sep`.
cell_text <- function(node, sep = "") {
  pieces <- stringi::stri_trim_both(xml_text(xml_find_all(node, ".//text()")))
  paste(pieces[pieces != ""], collapse = sep)
}

raw_tables <- function(html, id_pattern) {
  str_extract_all(html, regex(sprintf('<table[^>]*id="%s".*?</table>', id_pattern), dotall = TRUE))[[1]]
}

parse_page <- function(pid, html) {
  sal <- NULL; ev <- NULL; dr <- NULL; now <- NULL
  t <- raw_tables(html, "all_salaries")
  if (length(t)) {
    trs <- xml_find_all(read_html(t[1]), "//tr")
    sal <- map2(trs, seq_along(trs) - 1L, \(tr, i) {
      cells <- map_chr(xml_find_all(tr, ".//th|.//td"), cell_text)
      if (length(cells) >= 4 && str_detect(cells[1], "^\\d{4}-\\d{2}$") && cells[3] == "NBA") {
        amount <- str_remove_all(cells[4], "[^0-9]")
        tibble(bbref_id = pid, season = as.integer(substr(cells[1], 1, 4)) + 1L, team = cells[2],
               salary = if (amount == "") NA_integer_ else as.integer(amount), row = i)
      }
    }) |> list_rbind()
  }
  i <- regexpr('id="div_transactions"', html, fixed = TRUE)[1]
  if (i > 0) {
    end <- regexpr("</div>", substring(html, i), fixed = TRUE)[1]
    snippet <- substr(html, i - 10, i + end - 2)
    text <- cell_text(read_html(snippet), sep = " ") |> stringi::stri_replace_all_regex("\\s+", " ")
    loc <- str_locate_all(text, DATE_RE)[[1]]
    if (nrow(loc)) {
      dates <- str_match(substring(text, loc[, 1], loc[, 2]), DATE_RE)[, 2]
      bodies <- str_trim(substring(text, loc[, 2] + 1, c(loc[-1, 1] - 1, nchar(text))))
      d <- as.Date(dates, format = "%B %d, %Y")
      team <- str_match(bodies, TEAM_RE)[, 2]
      ev <- tibble(bbref_id = pid, date = format(d, "%Y-%m-%d"), league_year = league_year_of(d),
                   kind = map_chr(bodies, classify), team = coalesce(str_trim(team), ""),
                   text = substr(bodies, 1, 300))
      m <- str_match(bodies, DRAFT_RE)
      ok <- !is.na(m[, 1]) & str_ends(m[, 1], "NBA Draft")
      if (any(ok)) {
        dr <- tibble(bbref_id = pid, draft_year = as.integer(m[ok, 5]), round = as.integer(m[ok, 3]),
                     pick = as.integer(m[ok, 4]), team = m[ok, 2])
      }
    }
  }
  now <- map(raw_tables(html, "contracts_[a-z0-9]+"), \(tb) {
    rows <- xml_find_all(read_html(tb), "//tr")
    heads <- map_chr(xml_find_all(rows[[1]], ".//th|.//td"), cell_text)
    map(rows[-1], \(tr) {
      cells <- xml_find_all(tr, ".//th|.//td")
      k <- min(length(heads), length(cells))
      if (k < 2) return(NULL)
      map(2:k, \(j) {
        c <- cells[[j]]
        cls <- xml_attr(xml_find_first(c, ".//span"), "class")
        cls <- coalesce(cls, "")
        amount <- str_remove_all(xml_text(c), "[^0-9]")
        tibble(bbref_id = pid, season = as.integer(substr(heads[j], 1, 4)) + 1L,
               salary = if (amount == "") NA_integer_ else as.integer(amount),
               option = case_when(str_detect(cls, "salary-pl") ~ "player",
                                  str_detect(cls, "salary-tm") ~ "team", TRUE ~ ""))
      }) |> list_rbind()
    }) |> list_rbind()
  }) |> list_rbind()
  list(sal = sal, ev = ev, dr = dr, now = now)
}

files <- sort(list.files(PAGES, pattern = "\\.html$", full.names = TRUE))
parsed <- map(files, \(f) parse_page(sub("\\.html$", "", basename(f)), read_file(f)))
pick <- \(k) list_rbind(map(parsed, k))
S <- pick("sal"); E <- pick("ev"); D <- pick("dr"); N <- pick("now")

write_csv(S, file.path(OUT, "player_salaries.csv"), na = "")
write_csv(E, file.path(OUT, "player_events.csv"), na = "")
write_csv(distinct(D, bbref_id, .keep_all = TRUE), file.path(OUT, "player_draft.csv"), na = "")
write_csv(N, file.path(OUT, "player_contract_now.csv"), na = "")
cat(sprintf("R: %d pages: %d salary rows, %d events, %d draft rows, %d future-contract cells\n",
            length(files), nrow(S), nrow(E), nrow(D), nrow(N)))
