"""Gate: the R and Python implementations must agree before anything is published.

Two independent implementations disagree wherever a definition was
ambiguous; that disagreement is the signal worth catching.

The R chain starts from the same raw inputs as Python (data/raw/ and the
hand-built data/manual/ files) and never reads a table Python built: it
parses the pages, labels contracts, validates the labels, and runs the
source gate on its own (R/02 to R/09), then builds the panel and estimates
(R/10, R/11).

Compared (row sets must match exactly in every table):
  parsed tables  data/ against data/r/ (local, gitignored: Basketball-
               Reference seasons, salaries, events, draft, current contracts,
               Wikipedia signings, Bender, both label sets): every cell
               equal, numbers within 1e-9; skipped with a note on a fresh
               clone that has no harvest
  source gate  source_reconcile_by_season, source_mismatches     equal
  labels       label_validation, option_share                    <= 1e-9
  panel        exp_bpm_raw, age_adj, exp_bpm, resid_bpm, vorp_pct   |diff| <= 1e-9
               tier, honors_star                                    equal
  scalars      regression minutes, fit rows                         equal
  aging curve  age_adj <= 1e-9, pairs equal
  effects      diff, mean_cy, mean_nc (<= 1e-9); n_cy, n_nc, players, n,
               n_next_250 (equal); share_played_next, resid_next (<= 1e-9);
               fe_coef, fe_se (<= 1e-6: different linear-algebra paths)
  bootstrap    the two languages use different RNGs, so interval endpoints
               (95% and the Bonferroni 99%) must agree within 15% of the
               Python interval's width
  extra runs   the fixed-1,000-minute sensitivity, the post-hoc review checks,
               and the role-minus-star contrast, same rules
  placebo      placebo_sd within 25% relative; placebo means within half a
               placebo sd of each other
  p_holm       depends on the bootstrap; reported, not gated

Exit code is non-zero on any failure. Run after both implementations:
  python python/10_build_panel.py && python python/11_contract_effect.py
  Rscript R/10_build_panel.R && Rscript R/11_contract_effect.R
  python python/12_reconcile.py
"""

from __future__ import annotations

import sys
from pathlib import Path

import polars as pl

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / "output"
TOL = 1e-9
TOL_MODEL = 1e-6
BOOT_FRAC = 0.15
PLACEBO_REL = 0.25

failures: list[str] = []


def load(name: str) -> tuple[pl.DataFrame, pl.DataFrame]:
    # The source gate and label tables keep their original Python names.
    py = OUT / f"{name}_python.csv"
    return (pl.read_csv(py if py.exists() else OUT / f"{name}.csv", infer_schema_length=None),
            pl.read_csv(OUT / f"{name}_r.csv", infer_schema_length=None))


def joined(name: str, keys: list[str]) -> pl.DataFrame:
    p, r = load(name)
    # Writers differ on numeric key spelling (Python 20.0, R 20).
    for k in keys:
        if p[k].dtype.is_numeric() or r[k].dtype.is_numeric():
            p, r = p.with_columns(pl.col(k).cast(pl.Float64)), r.with_columns(pl.col(k).cast(pl.Float64))
    j = p.join(r, on=keys, how="full", suffix="_r", coalesce=True)
    one_sided = j.filter(pl.any_horizontal([pl.col(c).is_null() for c in p.columns if c not in keys][:1])
                         != pl.any_horizontal([pl.col(f"{c}_r").is_null() for c in p.columns if c not in keys][:1]))
    rows_p, rows_r = p.height, r.height
    if rows_p != rows_r or one_sided.height:
        failures.append(f"{name}: row sets differ (python {rows_p}, r {rows_r}, one-sided {one_sided.height})")
    return j


def close(j: pl.DataFrame, name: str, cols: list[str], tol: float) -> None:
    for c in cols:
        a, b = pl.col(c).cast(pl.Float64), pl.col(f"{c}_r").cast(pl.Float64)
        null_mismatch = j.filter(a.is_null() != b.is_null()).height
        d = j.select((a - b).abs().max()).item()
        d = 0.0 if d is None else d
        status = "ok" if d <= tol and null_mismatch == 0 else "FAIL"
        print(f"  {name:22s} {c:18s} max |diff| {d:.2e}  null mismatches {null_mismatch}  {status}")
        if status == "FAIL":
            failures.append(f"{name}.{c}: max diff {d:.3g}, null mismatches {null_mismatch}")


def equal(j: pl.DataFrame, name: str, cols: list[str]) -> None:
    for c in cols:
        bad = j.filter(pl.col(c).cast(pl.String).fill_null("") != pl.col(f"{c}_r").cast(pl.String).fill_null("")).height
        # Booleans print as true/TRUE across the two writers.
        if bad and j[c].dtype == pl.Boolean or bad and str(j[c].dtype).startswith(("Int", "Float")):
            bad = j.filter(pl.col(c).cast(pl.Float64) != pl.col(f"{c}_r").cast(pl.Float64)).height
        print(f"  {name:22s} {c:18s} mismatched rows {bad}  {'ok' if not bad else 'FAIL'}")
        if bad:
            failures.append(f"{name}.{c}: {bad} mismatched rows")


def bootstrap(j: pl.DataFrame, name: str, gate_99: bool = True) -> None:
    # Secondary outcomes are read through Holm-corrected p-values, never
    # their 99% columns, and their 0.5% tails in the small early-era cells
    # rest on about ten draws, so there the 99% gap is reported, not gated.
    for lo, hi in (("ci_lo", "ci_hi"), ("ci_lo_99", "ci_hi_99")):
        if lo not in j.columns:
            continue
        width = pl.col(hi) - pl.col(lo)
        worst = j.select(pl.max_horizontal((pl.col(lo) - pl.col(f"{lo}_r")).abs() / width,
                                           (pl.col(hi) - pl.col(f"{hi}_r")).abs() / width).max()).item()
        ok = worst is not None and worst <= BOOT_FRAC
        label = "bootstrap CI" if lo == "ci_lo" else "bootstrap 99% CI"
        info = lo != "ci_lo" and not gate_99
        print(f"  {name:22s} {label:18s} worst endpoint gap {worst:.3f} of width  "
              f"{'(info, not gated)' if info else 'ok' if ok else 'FAIL'}")
        if not ok and not info:
            failures.append(f"{name}: {label} endpoints differ by {worst:.3f} of width")


DATA = ROOT / "data"
PARSED = [("bbref_player_seasons", ["season", "bbref_id"]), ("nba_player_seasons", ["season", "nba_id", "nba_source"]),
          ("player_salaries", ["bbref_id", "season", "row"]), ("player_draft", ["bbref_id"]),
          ("contract_labels", ["bbref_id", "season"]), ("contract_labels_bbref", ["bbref_id", "season"])]
ROWWISE = ["player_events", "player_contract_now", "wiki_signings", "bender_2017_18"]


def same_cells(a: pl.DataFrame, b: pl.DataFrame, name: str) -> None:
    """Row-aligned frames: every cell equal (numbers within TOL; blank and
    null strings, and true/TRUE, count as equal)."""
    bad = 0
    if a.columns != b.columns or a.height != b.height:
        failures.append(f"{name}: shapes differ (python {a.shape}, r {b.shape})")
        print(f"  {name:22s} shapes differ  FAIL")
        return
    for c in a.columns:
        x, y = a[c], b[c]
        if x.dtype.is_numeric() and y.dtype.is_numeric():
            d = (x.cast(pl.Float64) - y.cast(pl.Float64)).abs().fill_null(0)
            bad += int(((d > TOL) | (x.is_null() != y.is_null())).sum())
        else:
            bad += int((x.cast(pl.String).fill_null("").str.to_lowercase()
                        != y.cast(pl.String).fill_null("").str.to_lowercase()).sum())
    print(f"  {name:22s} {a.height:>6} rows, mismatched cells {bad}  {'ok' if not bad else 'FAIL'}")
    if bad:
        failures.append(f"{name}: {bad} mismatched cells")


def parsed_tables() -> None:
    if not (DATA / "r" / "contract_labels.csv").exists() or not (DATA / "contract_labels.csv").exists():
        print("  parsed tables: no local harvest (data/ or data/r/ missing); skipped")
        return
    for name, keys in PARSED:
        a = pl.read_csv(DATA / f"{name}.csv", infer_schema_length=None).sort(keys)
        b = pl.read_csv(DATA / "r" / f"{name}.csv", infer_schema_length=None).sort(keys)
        same_cells(a, b.select(a.columns) if set(a.columns) == set(b.columns) else b, name)
    for name in ROWWISE:
        a = pl.read_csv(DATA / f"{name}.csv", infer_schema_length=None)
        b = pl.read_csv(DATA / "r" / f"{name}.csv", infer_schema_length=None)
        same_cells(a, b, name)


def main() -> None:
    print("parsed tables (R chain from data/raw/)")
    parsed_tables()
    print("source gate and labels")
    j = joined("source_reconcile_by_season", ["season"])
    close(j, "source_reconcile", ["bbref_rows", "matched", "exact", "close", "minutes_gap", "gross", "known_gap",
                                  "mp_rel_diff_median", "match_rate_ex_gap", "match_rate_raw"], TOL)
    j = joined("source_mismatches", ["season", "bbref_id", "kind"])
    equal(j, "source_mismatches", ["games", "pts"])
    j = joined("label_validation", ["labeler", "reference", "era", "truth"])
    equal(j, "label_validation", ["n"])
    close(j, "label_validation", ["labeled_final", "labeled_continues", "labeled_unknown"], TOL)
    j = joined("option_share", ["group"])
    equal(j, "option_share", ["n_seasons", "n_matched", "n_option"])
    close(j, "option_share", ["share_option"], TOL)

    print("panel")
    j = joined("panel", ["bbref_id", "season"])
    close(j, "panel", ["exp_bpm_raw", "age_adj", "exp_bpm", "resid_bpm", "vorp_pct"], TOL)
    equal(j, "panel", ["tier", "honors_star"])
    j = joined("panel_scalars", ["quantity"])
    close(j, "panel_scalars", ["value"], 0.0)
    j = joined("aging_curve", ["age_bin"])
    close(j, "aging_curve", ["age_adj"], TOL)
    equal(j, "aging_curve", ["pairs"])

    print("effects")
    for name, keys in (("effect_primary", ["spec", "era", "tier"]),
                       ("effect_sensitivity", ["spec", "era", "tier"]),
                       ("effect_secondary", ["outcome", "era", "tier"])):
        j = joined(name, keys)
        close(j, name, ["diff", "mean_cy", "mean_nc"], TOL)
        equal(j, name, ["n_cy", "n_nc", "players"])
        if "fe_coef" in j.columns:
            close(j, name, ["fe_coef", "fe_se"], TOL_MODEL)
        bootstrap(j, name, gate_99=name != "effect_secondary")
        if name == "effect_primary":
            rel = j.select(((pl.col("placebo_sd") - pl.col("placebo_sd_r")).abs()
                            / pl.max_horizontal(pl.col("placebo_sd"), pl.lit(1e-12))).max()).item()
            gap = j.select(((pl.col("placebo_mean") - pl.col("placebo_mean_r")).abs()
                            - 0.5 * pl.max_horizontal(pl.col("placebo_sd"), pl.col("placebo_sd_r"))).max()).item()
            # Cells with a single contract-year arrangement per player have a
            # placebo sd of zero in both languages; they compare exactly.
            ok = (rel <= PLACEBO_REL) and (gap <= 1e-12)
            print(f"  {name:22s} {'placebo':18s} worst sd gap {rel:.3f}, mean gap beyond 0.5 sd {max(gap, 0):.3f}  {'ok' if ok else 'FAIL'}")
            if not ok:
                failures.append(f"{name}: placebo disagreement (sd rel {rel:.3f}, mean excess {gap:.3f})")
        if name == "effect_secondary":
            d = j.select((pl.col("p_holm") - pl.col("p_holm_r")).abs().max()).item()
            print(f"  {name:22s} {'p_holm (info)':18s} max |diff| {d:.3f} (bootstrap-dependent, not gated)")
    for name in ("effect_primary_fixed1000", "effect_sensitivity_fixed1000", "effect_posthoc"):
        j = joined(name, ["spec", "era", "tier"])
        close(j, name, ["diff", "mean_cy", "mean_nc", "fe_coef", "fe_se"], TOL_MODEL)
        equal(j, name, ["n_cy", "n_nc", "players"])
        bootstrap(j, name)
    j = joined("effect_contrast", ["era", "contrast"])
    close(j, "effect_contrast", ["diff"], TOL)
    equal(j, "effect_contrast", ["players"])
    bootstrap(j, "effect_contrast")
    j = joined("effect_post", ["era", "tier", "group"])
    close(j, "effect_post", ["share_played_next", "resid_next"], TOL)
    equal(j, "effect_post", ["n", "n_next_250"])

    if failures:
        print("\nRECONCILE FAILED")
        for f in failures:
            print(" -", f)
        sys.exit(1)
    print("\nRECONCILE PASSED")


if __name__ == "__main__":
    main()
