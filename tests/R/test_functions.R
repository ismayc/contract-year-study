source(file.path(Sys.getenv("STUDY_ROOT", "."), "R", "functions.R"))

test_that("wmean weights by minutes", {
  expect_equal(wmean(c(1, 3), c(1, 3)), 2.5)
})

test_that("expected_bpm shrinks toward zero and is NA without prior minutes", {
  # 1,000 weighted minutes at +4 BPM, 500 regression minutes: 4000 / 1500.
  expect_equal(expected_bpm(4000, 1000, 500), 4000 / 1500)
  expect_true(is.na(expected_bpm(0, 0, 500)))
})

test_that("tier_of uses the pre-specified cutoffs", {
  expect_equal(tier_of(c(0.95, 0.90, 0.75, 0.70, 0.5, 0.30, 0.1)),
               c("star", "starter", "starter", "role", "role", "fringe", "fringe"))
})

test_that("wls_cluster matches a hand-worked two-cluster example", {
  # Two players, x and y already demeaned, unit weights.
  y <- c(1, -1, 2, -2); x <- c(1, -1, 1, -1); w <- rep(1, 4); g <- c("a", "a", "b", "b")
  est <- wls_cluster(y, x, w, g)
  # beta = sum(xy)/sum(x^2) = 6/4; residuals (-0.5, 0.5, 0.5, -0.5);
  # cluster scores: a = 1*-0.5 + -1*0.5 = -1, b = 0.5 + 0.5 = 1;
  # V = (1 + 1) / 4^2 * G/(G-1) = 2/16 * 2 = 0.25.
  expect_equal(est[["coef"]], 1.5)
  expect_equal(est[["se"]], 0.5)
})

test_that("holm matches p.adjust", {
  p <- c(0.01, 0.04, 0.03)
  expect_equal(holm(p), c(0.03, 0.06, 0.06))
})

# ---- parsing and labeling helpers (same fixtures as tests/python/test_ctlib.py)

ALL <- rep(TRUE, 30)

test_that("norm_name matches across sources", {
  expect_equal(norm_name("Dončić, Jr."), norm_name("Doncic"))
  expect_equal(norm_name("Ömer Aşık"), norm_name("Omer Asik"))
  expect_equal(norm_name("Gary Trent Jr."), "garytrent")
})

test_that("season_label and parse_awards", {
  expect_equal(season_label(c(1998L, 2000L)), c("1997-98", "1999-00"))
  f <- parse_awards(c("MVP-1,AS,NBA1", "MVP-3,AS", ""))
  expect_equal(f$mvp, c(TRUE, FALSE, FALSE))
  expect_equal(f$all_nba, c(TRUE, FALSE, FALSE))
  expect_equal(f$all_star, c(TRUE, TRUE, FALSE))
})

test_that("raise_breaks follows a fixed-raise path through a trade", {
  s <- c(9000000, 10130000, 11250000, 12375000, 13500000, 14625000, 13223140, 14611570)
  expect_equal(raise_breaks(s, ALL), c(NA, FALSE, FALSE, FALSE, FALSE, FALSE, TRUE, NA))
})

test_that("raise_breaks leaves the second season after a break undetermined", {
  expect_equal(raise_breaks(c(1e6, 1.1e6, 1.2e6, 5e6, 5.4e6), ALL), c(NA, FALSE, FALSE, TRUE, NA))
})

test_that("raise_breaks ignores a one-season blip", {
  s <- c(13223140, 14611570, 16000000, 18388430, 18776860, 10000000)
  expect_equal(raise_breaks(s, ALL), c(NA, FALSE, FALSE, FALSE, FALSE, TRUE))
})

test_that("raise_breaks resets on an unusable salary", {
  s <- c(1e6, 1.1e6, 3e5, 2e6, 2.1e6, 2.2e6)
  u <- c(TRUE, TRUE, FALSE, TRUE, TRUE, TRUE)
  expect_equal(raise_breaks(s, u), c(NA, NA, NA, NA, FALSE, FALSE))
})

test_that("raise_breaks tolerance is relative to the first salary", {
  expect_false(raise_breaks(c(1e7, 1.1e7, 1.21e7), ALL)[3])
  expect_true(raise_breaks(c(1e7, 1.1e7, 1.22e7), ALL)[3])
})

test_that("rookie_scale_seasons", {
  expect_equal(rookie_scale_seasons(c(1994, 1995, 1997, 1998, 2017, 2017), c(1, 1, 1, 1, 1, 2)),
               c(NA, 3L, 3L, 4L, 4L, NA))
})

test_that("league years turn over on July 1 and openers know the short seasons", {
  expect_equal(league_year_of(c("2004-06-30", "2004-07-01")), c(2004L, 2005L))
  expect_equal(opener_iso(c(2012L, 2018L)), c("2011-12-25", "2017-10-25"))
})

test_that("seq_ratio equals difflib's SequenceMatcher ratio", {
  # Values from Python: difflib.SequenceMatcher(None, a, b).ratio()
  expect_equal(seq_ratio("abcd", "bcde"), 0.75)
  expect_equal(seq_ratio("lynbertjohnson", "cheesejohnson"), 2 * 8 / 27)
  expect_equal(seq_ratio("", ""), 1)
})
