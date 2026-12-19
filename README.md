# Nasdaq strategy research

Three published intraday ideas for the Nasdaq 100, rebuilt as MetaTrader 5 bots and tested on about five and a half years of one-minute prices. Each idea was tested in Python first, then run again in the MT5 Strategy Tester to check that both gave the same trades.

By I Ketut Adi Dharma Wicaksana, finance student at BINUS University International.

**This is research, not a track record.** Every number below is a backtest. The bots only run on demo accounts or in the Strategy Tester.

![Backtest result over time](results/equity.png)

## The ideas

| Bot | Idea in one line | Where the idea comes from |
|---|---|---|
| [Midnight Compass](bots/Midnight_Compass.mq5) | Use where the price opens inside the overnight range to pick a direction, then trade a morning breakout | Overnight bias model by Matteo Conti, as tested by the [Algovibes](https://www.youtube.com/watch?v=YefV4cNKrrw) channel |
| [Titan Surge](bots/Titan_Surge.mq5) | Follow clean moves that are larger than normal for that time of day | Nasdaq trend strategy by Youp Duvekot, as shown on [Algovibes](https://www.youtube.com/watch?v=vP9YNnrftiA) |
| [Static Break](bots/Static_Break.mq5) | Trade when price leaves its normal range for that time of day, on the same side of VWAP | Based on [Beat the Market](https://ideas.repec.org/p/chf/rpseri/rp2497.html) by Zarattini, Aziz and Barbon |

The ideas belong to their authors. The bot names, code and tests here are ours.

## Results

July 2021 to 17 December 2026, spread included, no commission or extra slippage.

| Bot | Trades | Wins | Total | Profit factor | Worst drop | Same test in MT5 |
|---|---:|---:|---:|---:|---:|---|
| Midnight Compass | 509 | 51% | +107.4R | 1.49 | 7.7R | 513 trades, +103.9R |
| Titan Surge | 877 | 39% | +163.5R | 1.36 | 23.0R | 881 trades, +159.7R |
| Static Break | 1,160 | 41% | +55.6R | 1.28 | 7.4R | 1,162 trades, +55.7R |

1R is the planned loss on one trade. Static Break has no normal stop, so there 1R means a 1% price move, and its totals cannot be compared directly with the other two.

## What to be careful about

- **The test period overlaps the years these ideas were designed on.** Most of it is not unseen data.
- **Midnight Compass:** picking directions at random on the same days still made +70.4R (the middle result of 3,000 runs). Much of the profit may come from the breakout, not from the overnight signal.
- **Titan Surge:** it loses more often than it wins. Without its best 5% of trades it would have lost 52.5R.
- **Static Break:** one trade on 9 April 2025 made 10.7R, about a fifth of the total. Without its best 5% of trades it would have lost 48.8R.
- **Execution matters.** With random order delays on 2026 tick data, Titan Surge fell from +23.9R to +8.1R.
- **All three trade the same market**, so they can have bad periods together.

## Files

- `bots/` has the MQL5 code
- `results/` has every backtest trade and the chart
- `summary.py` recalculates the Python results from the trade lists: `python3 summary.py`

The price data is not included because it came from a broker. The trade lists let you check the totals, but not rerun the backtest itself.

## How it was made

I chose the ideas, set the questions and reviewed the results. AI tools (Claude) wrote most of the code and ran most of the tests.

Not investment advice.
