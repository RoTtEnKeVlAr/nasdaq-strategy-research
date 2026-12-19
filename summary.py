"""Recalculate the results table and draw the equity chart from the trade lists in results/.

Run:  python3 summary.py        (needs matplotlib for the chart)
"""
import csv
from collections import defaultdict
from datetime import datetime
from pathlib import Path

RESULTS = Path(__file__).parent / "results"
BOTS = {
    "Midnight Compass": "midnight_compass_trades.csv",
    "Titan Surge": "titan_surge_trades.csv",
    "Static Break": "static_break_trades.csv",
}


def load(name):
    with open(RESULTS / name, newline="") as f:
        return [(datetime.strptime(r["exit_utc"], "%Y-%m-%d %H:%M"), float(r["result_r"]))
                for r in csv.DictReader(f)]


def summarise(trades):
    wins = sum(r for _, r in trades if r > 0)
    losses = -sum(r for _, r in trades if r < 0)
    total = peak = worst = 0.0
    years = defaultdict(float)
    for when, r in trades:
        total += r
        peak = max(peak, total)
        worst = max(worst, peak - total)
        years[when.year] += r
    return {
        "trades": len(trades),
        "win rate": sum(r > 0 for _, r in trades) / len(trades),
        "total": total,
        "profit factor": wins / losses,
        "worst drop": worst,
        "years": dict(years),
    }


def main():
    data = {bot: load(file) for bot, file in BOTS.items()}
    for bot, trades in data.items():
        s = summarise(trades)
        print(f"{bot}: {s['trades']} trades, {s['win rate']:.0%} wins, {s['total']:+.1f}R, "
              f"profit factor {s['profit factor']:.2f}, worst drop {s['worst drop']:.1f}R")
        print("   by year:", ", ".join(f"{y} {r:+.1f}R" for y, r in sorted(s["years"].items())))

    try:
        import matplotlib
        matplotlib.use("Agg")
        import matplotlib.pyplot as plt
    except ImportError:
        print("matplotlib is not installed, so the chart was skipped")
        return
    fig, ax = plt.subplots(figsize=(9, 4.5))
    for (bot, trades), colour in zip(data.items(), ("#2a6fdb", "#d28e05", "#2a7267")):
        curve, total = [], 0.0
        for _, r in trades:
            total += r
            curve.append(total)
        ax.plot([d for d, _ in trades], curve, label=bot, color=colour, linewidth=1.6)
    ax.axhline(0, color="#999999", linewidth=0.8)
    ax.set_title("Backtest result over time, in R (July 2021 to December 2026)", loc="left")
    ax.set_ylabel("Total R")
    ax.spines[["top", "right"]].set_visible(False)
    ax.legend(frameon=False)
    fig.tight_layout()
    fig.savefig(RESULTS / "equity.png", dpi=150)


if __name__ == "__main__":
    main()
