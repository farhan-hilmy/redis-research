"""Helpers that topic pages use to show results.

Pages only read CSV files from the topic's results/ folder. They never
connect to Redis, so the site can be rendered anywhere (e.g. GitHub Actions).

Use in a page cell with `#| output: asis`, e.g.:
    import report
    report.benchmarks()
"""
from __future__ import annotations

from pathlib import Path

import pandas as pd

NOT_MEASURED = "**Not measured yet.** There are no result files in `results/` for this topic."


def _read(results_dir: str, prefix: str) -> pd.DataFrame | None:
    files = sorted(Path(results_dir).glob(f"{prefix}-*.csv"))
    if not files:
        return None
    frames = [pd.read_csv(f).assign(source_file=f.name) for f in files]
    return pd.concat(frames, ignore_index=True)


def _md(df: pd.DataFrame) -> str:
    return df.to_markdown(index=False, floatfmt=",.3f") + "\n"


def show_file(path: str, lang: str = "yaml") -> None:
    """Print a file from the topic folder as a code block (for Setup)."""
    print(f"```{lang}\n{Path(path).read_text(encoding='utf-8').rstrip()}\n```\n")


def benchmarks(results_dir: str = "results") -> None:
    """Latest benchmark run as a table, plus a list of all raw files."""
    df = _read(results_dir, "bench")
    if df is None:
        print(NOT_MEASURED)
        return
    latest = df["run_id"].max()
    cur = df[df["run_id"] == latest]
    cols = ["scenario", "test", "rps", "avg_latency_ms", "p50_latency_ms",
            "p95_latency_ms", "p99_latency_ms", "max_latency_ms"]
    first = cur.iloc[0]
    engine = f", engine `{first['engine']}`" if "engine" in cur.columns else ""
    print(f"Latest run `{latest}` ({first['timestamp_utc']}), image `{first['redis_image']}`{engine}, "
          f"{first['requests']:,} requests, {first['clients']} clients, "
          f"{first['data_size']}-byte values. Latencies in milliseconds.\n")
    print(_md(cur[[c for c in cols if c in cur.columns]]))
    runs = df.groupby("run_id")["source_file"].unique()
    print(f"\nRaw data ({len(runs)} run(s)):\n")
    for run_id, files in runs.items():
        links = ", ".join(f"[{f}]({results_dir}/{f})" for f in files)
        print(f"- `{run_id}`: {links}")
    print()


def plot_benchmarks(results_dir: str = "results") -> None:
    """Bar chart of requests/second for the latest run (nothing if no data)."""
    df = _read(results_dir, "bench")
    if df is None:
        return
    import matplotlib.pyplot as plt

    cur = df[df["run_id"] == df["run_id"].max()]
    labels = cur["scenario"] + " / " + cur["test"]
    fig, ax = plt.subplots(figsize=(7, 0.5 * len(cur) + 1))
    ax.barh(labels, cur["rps"], color="#3a6ea5")
    ax.set_xlabel("requests per second (higher is better)")
    ax.invert_yaxis()
    fig.tight_layout()
    plt.show()


def health(results_dir: str = "results", keys: list[str] | None = None) -> None:
    """Latest health snapshot(s): one table per label, nodes as rows."""
    df = _read(results_dir, "health")
    if df is None:
        print(NOT_MEASURED)
        return
    cur = df[df["run_id"] == df["run_id"].max()]
    if keys:
        cur = cur[cur["key"].isin(keys)]
    for label, part in cur.groupby("label", sort=False):
        table = part.pivot_table(index="node", columns="key", values="value",
                                 aggfunc="first").reset_index().fillna("")
        table = table[["node"] + [k for k in (keys or table.columns[1:]) if k in table.columns]]
        print(f"Snapshot `{label}` from run `{part['run_id'].iloc[0]}` "
              f"({part['timestamp_utc'].iloc[0]}):\n")
        print(table.to_markdown(index=False) + "\n")
