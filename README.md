# Do NBA players perform better in contract years?

A study of whether role players and stars raise their play in the final
season of a contract, across the decades of NBA free agency. Every number
below is generated from the committed outputs by `python/13_findings.py`;
none is typed by hand.

<!-- terms -->
> **Terms used in this analysis.** Dotted-underlined terms anywhere below repeat these definitions on hover ([full glossary](https://github.com/ismayc/basketball-data-science/blob/main/docs/glossary.md)).
>
> - **shrinkage weight**: The fraction of an observed number that survives empirical-Bayes regression: 1 means fully trusted, 0 means replaced by the league mean.
<!-- /terms -->

## Headline

<!-- gen:headline -->
**Role players do a little better in contract years in the primary comparison, but not among veteran contracts; stars show no boost.** Over 1999-00 to 2025-26, role players beat their expected Box Plus/Minus by +0.21 points per 100 possessions more in a contract year than in a guaranteed non-contract year (95% interval +0.06 to +0.36; within-player estimate +0.37 (SE 0.10)). Most of that gap comes from comparing veterans with young players on rookie-scale deals: with rookie-scale seasons left out of both groups (a check added after review), the role-player difference is +0.07 (−0.13 to +0.25), not distinguishable from zero in this data. Stars: −0.25 (−0.54 to +0.05), not distinguishable from zero in this data, within-player −0.34 (SE 0.19); among veteran contracts −0.30 (−0.58 to −0.02), below zero at 95% but not at 99% (−0.64 to +0.07), so borderline. Role players minus stars, from one bootstrap that resamples players: +0.46 (+0.11 to +0.79). Defining stars by All-NBA or All-Star honors instead gives −0.39 (−0.71 to −0.08).
<!-- /gen:headline -->

## How it works

- **Performance** comes from two independent sources, Basketball-Reference
  and stats.nba.com, reconciled player-season by player-season before any
  modeling.
- **Contract status** is not published anywhere as a clean field, so each
  season is labeled from independent signals: signing and extension events,
  team moves, the rookie-scale schedule, departures from the league, and
  Wikipedia's free-agent tables. A season counts as a contract year only when
  it was the last of a deal and the next deal had not already been secured.
  The comparison group is seasons whose deal ran past the season, with no
  end signal.
- **Two definition limits.** The comparison group uses what happened after
  the season: a season that ended in an offseason cut, with the deal still
  running, is left out of both groups, and those seasons had low residuals.
  A check that adds them to the comparison group is in the table of review
  checks below. Option years are not excluded, although the plan said they
  would be: options cannot be seen before the 2017-18 snapshot, and in that
  season the comparison group carries more of them than the contract-year
  group (see "Options" below).
- **The outcome** is Box Plus/Minus against an expectation built only from
  the player's prior seasons, shrunk toward the league mean and adjusted for
  age. The <abbr title="The fraction of an observed number that survives empirical-Bayes regression: 1 means fully trusted, 0 means replaced by the league mean.">shrinkage</abbr> adds a fixed number of "regression minutes" of a
  league-average season to the player's prior minutes. The age adjustment is
  one league-wide aging curve; it does not fully remove the low residuals of
  very young players, which matters for role players (see the review checks).
- **Tiers** (star, starter, role, fringe) come from value in the two seasons
  before, never from the contract year itself. Value is VORP (value over
  replacement player, a Basketball-Reference box-score measure of total
  contribution), summed over the two prior seasons and ranked within the
  season.
- The analysis plan, its two dated amendments, and the reasons for them are in
  [`docs/design.md`](docs/design.md). By the author's record, both
  amendments were made before any contract-year comparison was run;
  Amendment 1 did look at residuals by tier, which are the outcome. The
  first commit holds the plan, the code, and the results together, so git
  cannot show the order.

## Results by tier

<!-- gen:results -->
| Tier | Contract-year seasons | Comparison seasons | Difference (95% interval) | 99% interval (five tiers) | Within-player estimate | Placebo mean | Placebo spread |
|---|---|---|---|---|---|---|---|
| Stars | 246 | 638 | −0.25 (−0.54 to +0.05) | −0.63 to +0.16 | −0.34 (SE 0.19) | −0.01 | 0.12 |
| Starters | 726 | 950 | −0.19 (−0.33 to −0.05) | −0.37 to +0.01 | −0.04 (SE 0.10) | −0.14 | 0.06 |
| Role players | 1,123 | 838 | +0.21 (+0.06 to +0.36) | +0.02 to +0.40 | +0.37 (SE 0.10) | +0.04 | 0.05 |
| Fringe players | 826 | 759 | +0.20 (+0.02 to +0.39) | −0.04 to +0.46 | +0.76 (SE 0.14) | −0.15 | 0.06 |
| All tiers | 2,921 | 3,185 | −0.06 (−0.15 to +0.03) | −0.18 to +0.06 | +0.16 (SE 0.06) | −0.17 | 0.04 |
<!-- /gen:results -->

The difference compares minutes-weighted residuals; its interval comes from a
bootstrap that resamples players. The 99% interval is the Bonferroni reading
for looking at five tier groups at once. The within-player estimate compares
each player's contract years with their own other seasons. The placebo mean
and spread describe the difference when contract years are shuffled within
each player's career: a placebo mean far from zero shows how much the
cross-player difference moves from who is in each group alone.

The two estimators use the same seasons, so they are not independent. The
cross-player difference carries the published claim because it is the
pre-specified headline estimator.

<!-- gen:estimators -->
The within-player estimate is higher than the cross-player difference for starters, role players, and fringe players. For all tiers together it is +0.16 (SE 0.06), positive, while the cross-player difference is not distinguishable from zero in this data. Among tiers whose cross-player interval excludes zero, the result for starters sits within half its distance from zero of its placebo mean, so it mostly reflects who is in each group, not the contract year.
<!-- /gen:estimators -->

## Does it hold up?

<!-- gen:sensitivity -->
| Specification | Role players | Stars |
|---|---|---|
| Primary (strict definition, fitted expectation) | +0.21 (+0.06 to +0.36) | −0.25 (−0.54 to +0.05) |
| Broad definition (any final contract season) | +0.19 (+0.05 to +0.34) | −0.11 (−0.34 to +0.14) |
| High-confidence contract-year labels only | +0.29 (+0.13 to +0.44) | −0.19 (−0.50 to +0.09) |
| Expectation with the pre-specified 1,000 regression minutes | +0.20 (+0.05 to +0.35) | −0.25 (−0.54 to +0.04) |
| Stars defined by honors (All-NBA or All-Star in the prior two seasons) | n/a | −0.39 (−0.71 to −0.08) |
<!-- /gen:sensitivity -->

### Checks added after the outside review

These two checks were not in the plan. They test the two weakest points the
review found: young rookie-deal seasons in the comparison group, and the
comparison group's dependence on what happened after the season.

<!-- gen:posthoc -->
| Check (added after review) | Role players | Stars | All tiers | Role players, within-player |
|---|---|---|---|---|
| Veteran contracts only (rookie-scale seasons left out of both groups) | +0.07 (−0.13 to +0.25) | −0.30 (−0.58 to −0.02) | −0.21 (−0.32 to −0.10) | +0.13 (SE 0.14) |
| Comparison group adds seasons whose deal still ran but ended in an offseason cut | +0.29 (+0.14 to +0.44) | −0.21 (−0.50 to +0.07) | +0.00 (−0.09 to +0.10) | +0.47 (SE 0.10) |

Among veteran contracts the role-player difference is not distinguishable from zero in either estimator, so the bump depends on the comparison with rookie-scale seasons. Adding the offseason cuts to the comparison group raises the difference in every tier, so leaving them out works against a contract-year boost, not for one.
<!-- /gen:posthoc -->

A model with an age term inside each tier is not built yet.

### Secondary outcomes

<!-- gen:secondary -->
Across 6 secondary outcomes and 5 tier groups (the four tiers plus all tiers together), 2 contract-year differences stay below 0.05 after a Holm correction within each group: all tiers, games played (+1.73 games against the age-adjusted change, corrected p below 0.01; below 0.01 in the R run); all tiers, true shooting (+0.32 percentage points against the age-adjusted change, corrected p 0.04; 0.05 in the R run).
<!-- /gen:secondary -->

The secondary outcomes use the change from the season before, adjusted for
age only, without the <abbr title="The fraction of an observed number that survives empirical-Bayes regression: 1 means fully trusted, 0 means replaced by the league mean.">shrinkage</abbr> toward the player's prior level that the
primary outcome uses. A corrected p at the edge of the cutoff that moves
between the Python and R runs (different bootstrap draws) is borderline.

### The season after

<!-- gen:post -->
20% of contract-year role players never played another NBA season (stars: 10%). Role players who did return landed at −0.02 against expectation the next season, against +0.11 for role players who had been in a guaranteed non-contract year.
<!-- /gen:post -->

For a team pricing a free agent, this says a role player's contract-year
residual mostly does not carry into the next season, and a star's contract
year is no guide to a slump or a spike. A conversion of the effect into wins
is not part of this version.

## How accurate are the contract labels?

<!-- gen:labels -->
| Reference | Seasons labeled contract year that truly were | True contract years caught | Reference contract years | Reference continuing seasons |
|---|---|---|---|---|
| Patricia Bender's 2017-18 contracts snapshot | 81% | 74% | 120 | 185 |
| Gold set, 2012-13 to 2025-26 | 98% | 94% | 53 | 83 |
| Gold set, 1999-00 to 2011-12 | 83% | 83% | 23 | 65 |
<!-- /gen:labels -->

Label errors that have nothing to do with performance would pull the
estimates toward zero. Several labeling rules do depend on what happened
next (a departure from the league, an offseason cut, an option), so the
direction of the net error is not known. The counts of reference seasons
show how small some of these checks are.

### Options

<!-- gen:options -->
In 2017-18, the one season Patricia Bender's snapshot covers, 9 of 100 contract-year seasons (9%) and 44 of 125 comparison seasons (35%) that match a listed contract sit on a contract carrying an option of some kind.
<!-- /gen:options -->

So the comparison group is not purely "deal certain to continue", and an
option exercised or declined on performance can move seasons between the
groups. Only one season can measure this, so no correction is applied.

## Data

<!-- gen:data -->
22,103 of 22,105 Basketball-Reference player-seasons have an independent stats.nba.com counterpart, with 0 wrong matches. The expectation shrinks prior performance by 500 regression minutes, fit on non-contract seasons.
<!-- /gen:data -->

Basketball-Reference pages were harvested politely and stay local; only
derived estimates are published. Spotrac, HoopsHype, ProSportsTransactions,
and RealGM were not used: their robots rules or blocks forbid it.

## Earlier eras (exploratory)

<!-- gen:eras -->
For 1988-89 to 1998-99 the all-tier difference is −0.35 (−0.57 to −0.14). For 1976-77 to 1987-88 only 26 seasons qualify as guaranteed non-contract years, too few for any conclusion. Neither era's labels could be validated against independent records.
<!-- /gen:eras -->

Before free agency existed there was no contract-year incentive to test, and
the early free-agency eras could not be checked against independent contract
records, so they are reported for context only.

## Reproducing

Run `./run_checks.sh` for the full chain: unit tests in Python and R, the
parse and label steps in both languages, the cross-source gate in both
languages, both implementations of the analysis, the R versus Python
reconciliation gate, and the findings drift check.

The R and Python chains share only the raw inputs: the cached pages in
`data/raw/` and the hand-built files in `data/manual/`. R parses the pages,
labels the contracts, validates the labels, runs the source gate, and builds
the panel and estimates on its own (`R/02` to `R/11`, writing `data/r/`).
`python/12_reconcile.py` compares every parsed table and every label cell
exactly, and every published estimate:

<!-- gen:reconcile -->
Point estimates, counts, and within-player estimates must match within 1e-6 (most within 1e-9). The bootstrap and placebo use each language's own random numbers, so they are reconciled by tolerance, not draw for draw: interval endpoints within 15% of the interval's width, placebo spreads within 25% of each other.
<!-- /gen:reconcile -->

This repository publishes the code, the tests, and the derived outputs in
`output/`, but not the tables parsed from Basketball-Reference, Wikipedia,
or Patricia Bender's contracts file (see `.gitignore`). A fresh clone can
therefore rerun the findings drift check against the committed outputs, but
rebuilding the panel needs a local harvest first (`python/01..09`).
