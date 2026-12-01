# meanrenkobars-mt4

A Mean Renko builder for MetaTrader 4. It writes bricks into an offline chart (`File > Open Offline`).

## Rules

- A brick opens at the middle of the previous brick and closes when price moves strictly
  beyond `open ± brick`. Touching the level does not close it.
- Every open and close sits on a fixed half-brick grid. Prices are integer points.
- Wicks keep the real extremes on the side opposite the close. The close is never exceeded.
- Inside a candle the path is O-L-H-C for a bullish or doji candle and O-H-L-C for a bearish one.
- History uses the finest timeframe available for each period, from `StartTimeframe` down to M1.
- Bricks completed on one price get one second each, so times always increase.
- The volume of an update is shared equally by the bricks it touched.

## Features

- It continues its own `.hst` after a restart instead of rebuilding, so closed bricks never repaint.
- It waits for the terminal to backfill missed M1 history before processing a gap.
- It refuses a file another tool wrote and a second builder with the same `OfflinePeriod`.
- `BrickUnit` accepts pips or points. `VolumeMode` writes ticks per brick or ticks per minute,
  which removes the duration bias from PVSRA on renko.
- `spread` holds flags: `1` = gap brick (no trade inside its body), `2` = built from H1/H4/... candles.
  `real_volume` keeps the raw tick count.

## Brick size bar

The builder runs in a thin bar below the source chart: `Brick [-] [size] [+] pips`, then the
offline chart it feeds and its state (building, live with the brick count, or the reason it stopped).

- `-` and `+` change the size by one pip (two points in `UNIT_POINTS`). The field takes any value.
  Sizes are rounded up to an even number of points.
- A new size rebuilds the offline file and refreshes the offline chart.
- The chosen size is kept in a hidden chart object, so it is saved with the profile. Changing
  `BrickSize` in the inputs replaces it.
- `Open chart` opens the offline chart, or brings it to the front when it is already open.
- Another program can set the size with `EventChartCustom(chart, 7301, points, 0, "")` and
  open the offline chart with `EventChartCustom(chart, 7302, 0, 0, "")`.

## Layout

- `mql4/` mirrors the terminal's `MQL4` folder. This repository is the source of truth.
  `tools/deploy.ps1` copies it into the terminal and compiles it.
- `mql4/Include/MeanRenko/Engine.mqh` holds the brick engine used by the indicator and the test script.
- `mql4/Indicators/MeanRenkoBuilderQuiet.mq4` is the same indicator, with messages sent to the
  journal and `MQL4\Files\MeanRenkoBuilderNotify.txt` instead of an Alert popup. Use it only
  for unattended test runs.

## Checks

```powershell
powershell -File tools\deploy.ps1 -DataFolder "<terminal data folder>" -MetaEditor "<path>\metaeditor.exe"
```

```bash
export MT4_HISTORY="<terminal data folder>/history/<server>"
node tools/reference-check.js <period>...   # JS port of the engine vs reference renko files, by OHLC
node tools/compare.js EURUSD <ref> <ours>   # our live file vs a reference file, with time and volume
node tools/no-repaint.js <snapshot>         # closed bricks unchanged across a restart
```

Run `MeanRenkoEngineTest` from the terminal's Navigator to get the engine's hand-computed
cases in `MQL4\Files\MeanRenkoEngineTest.txt`.
