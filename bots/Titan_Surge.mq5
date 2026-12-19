//+------------------------------------------------------------------+
//| Strategy name : Titan Surge                                      |
//| Adapted by Adi Dharma.                                           |
//| Version : 1.01                                                   |
//| Market : NASDAQ 100 (USTEC, NAS100 or US100)                     |
//+------------------------------------------------------------------+
// Description:
// Trades strong Nasdaq moves on 5-minute candles, both directions.
// Buys when a candle closes above a rising 16-candle average and above the last
// 8 highs, in a clean move that is larger than normal for that time of day.
// Sells are the mirror image. Enters from 09:40 to 15:00 New York time.
// Stop 2 x ATR, trailing stop 3.5 x ATR, closes by 15:55. Skips US holidays.
// Wins only about 4 in 10 trades and relies on a few big winners.
//
// Runs on a demo account or in the Strategy Tester only.
// A good backtest does not promise future profit.

#property version   "1.01"
#include <Trade/Trade.mqh>

enum ENUM_CLOCK
{
   CLOCK_UTC = 0,   // Server runs on UTC all year (Exness)
   CLOCK_NY7 = 1    // Server is New York + 7 hours (most other brokers)
};

input ENUM_CLOCK InpClock        = CLOCK_UTC; // Broker server clock
input int        InpMA           = 16;        // Average, candles
input int        InpBreak        = 8;         // Breakout, previous candles
input int        InpERLen        = 20;        // Efficiency ratio, candles
input double     InpMinER        = 0.40;      // Minimum efficiency ratio
input int        InpNoiseDays    = 14;        // Noise band, past sessions
input int        InpATR          = 14;        // ATR length
input double     InpStopATR      = 2.0;       // First stop, in ATR
input double     InpTrailATR     = 3.5;       // Trailing stop, in ATR (0 = off, hold to 15:55)
input double     InpRiskPercent  = 0.25;      // Risk per trade, % of equity
input double     InpMaxSlip      = 10.0;      // Largest accepted price slip on entry, % of the stop
input int        InpRetrySec     = 60;        // Keep trying a rejected order for this many seconds
input bool       InpSkipHolidays = true;      // Skip US holidays and early closes
input bool       InpExport       = false;     // Tester only: save the trades to a CSV file
input ulong      InpMagic        = 20261219;  // Bot ID number

// New York times, in minutes after midnight
const int OPEN_MIN        = 570;   // 09:30 market opens
const int FIRST_ENTRY_MIN = 580;   // 09:40 first possible entry
const int LAST_ENTRY_MIN  = 900;   // 15:00 last possible entry
const int EXIT_MIN        = 955;   // 15:55 close everything
const int CLOSE_MIN       = 960;   // 16:00 market closes
const int WARMUP          = 600;   // candles used for the ATR

CTrade   trade;
datetime lastBar = 0, noiseDay = 0;
double   noise[78], lastClose = 0;  // average move by time of day, and the previous session's close
bool     noiseOK = false;

int OnInit()
{
   // Safety: refuse to run on a real account
   if(!MQLInfoInteger(MQL_TESTER) &&
      AccountInfoInteger(ACCOUNT_TRADE_MODE) != ACCOUNT_TRADE_MODE_DEMO)
   {
      Print("This bot runs on a demo account only.");
      return INIT_FAILED;
   }
   if(InpMA < 2 || InpMA > 200 || InpBreak < 1 || InpBreak > 200 || InpERLen < 2 || InpERLen > 200 ||
      InpMinER < 0 || InpMinER >= 1 || InpNoiseDays < 2 || InpNoiseDays > 60 || InpATR < 2 || InpATR > 50 ||
      InpMaxSlip < 0 || InpMaxSlip > 50 || InpRetrySec < 0 || InpRetrySec > 240 || InpStopATR <= 0 || InpTrailATR < 0 || InpRiskPercent <= 0 || InpRiskPercent > 1.0)
   {
      Print("Check the inputs. Risk must be above 0 and no more than 1%.");
      return INIT_PARAMETERS_INCORRECT;
   }
   trade.SetExpertMagicNumber(InpMagic);
   trade.SetTypeFillingBySymbol(_Symbol);
   // After a live restart, wait for the next new candle
   if(!MQLInfoInteger(MQL_TESTER)) lastBar = iTime(_Symbol, PERIOD_M5, 0);
   return INIT_SUCCEEDED;
}

void OnTick()
{
   datetime ny = ToNewYork(TimeCurrent());
   ulong ticket = MyPosition();

   // 1. Time exit: 15:55 New York, or a trade left over from an earlier day
   if(ticket > 0)
   {
      datetime opened = ToNewYork((datetime)PositionGetInteger(POSITION_TIME));
      if(MinuteOfDay(ny) >= EXIT_MIN || DayStart(opened) != DayStart(ny))
      {
         ClosePosition(ticket);
         return;
      }
   }

   // 2. Everything else happens once, when a new 5-minute candle opens
   datetime bar = iTime(_Symbol, PERIOD_M5, 0);
   if(bar == 0 || bar == lastBar) return;
   if(ticket > 0)
   {
      if(InpTrailATR <= 0 || Trail(ticket, bar)) lastBar = bar;
      return;                                   // one position at a time
   }
   datetime barNY = ToNewYork(bar);
   int minute = MinuteOfDay(barNY);
   if(minute < FIRST_ENTRY_MIN || minute > LAST_ENTRY_MIN || (InpSkipHolidays && IsShortDay(barNY)))
   {
      lastBar = bar;
      return;
   }

   // 3. Read completed candles only
   MqlRates p[];
   ArraySetAsSeries(p, false);
   if(CopyRates(_Symbol, PERIOD_M5, 1, WARMUP, p) != WARMUP) return;   // not ready, try next tick
   int z = WARMUP - 1;
   if(p[z].time >= bar) return;
   if(noiseDay != DayStart(barNY) && !LoadNoise(bar, barNY)) return;
   lastBar = bar;
   if(!noiseOK || bar - p[z].time != 300) return;

   // 4. Today's opening price
   datetime openTime = bar - (minute - OPEN_MIN) * 60;
   double openPrice = 0;
   for(int i = z; i >= 0 && p[i].time >= openTime; i--)
      if(p[i].time == openTime) openPrice = p[i].open;
   if(openPrice <= 0) return;

   // 5. The four filters
   double x = p[z].close, ma = 0, before = 0, path = 0, hi = -DBL_MAX, lo = DBL_MAX;
   for(int i = 0; i < InpMA; i++) { ma += p[z - i].close / InpMA; before += p[z - 1 - i].close / InpMA; }
   for(int i = 1; i <= InpBreak; i++) { hi = MathMax(hi, p[z - i].high); lo = MathMin(lo, p[z - i].low); }
   for(int i = 0; i < InpERLen; i++) path += MathAbs(p[z - i].close - p[z - i - 1].close);
   double er = MathAbs(x - p[z - InpERLen].close) / MathMax(path, 1e-9);
   double move  = noise[(minute - OPEN_MIN) / 5 - 1];
   double upper = MathMax(openPrice, lastClose) * (1 + move);
   double lower = MathMin(openPrice, lastClose) * (1 - move);
   int side = 0;
   if(x > ma && ma > before && x > hi && x > upper) side = 1;
   else if(x < ma && ma < before && x < lo && x < lower) side = -1;
   if(side == 0 || er <= InpMinER) return;

   // 6. Entry, stop and size
   MqlTick tick;
   if(!SymbolInfoTick(_Symbol, tick)) return;
   double atr = Atr(p, WARMUP), distance = InpStopATR * atr;
   double entry = (side == 1) ? tick.ask : tick.bid;
   double stop  = RoundToTick(entry - side * distance);
   if(distance <= SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL) * _Point + (tick.ask - tick.bid))
   {
      Print("Signal skipped: the stop is too close.");
      return;
   }
   double lots = LotsForRisk(side == 1 ? ORDER_TYPE_BUY : ORDER_TYPE_SELL, entry, stop);
   if(lots <= 0)
   {
      Print("Signal skipped: the smallest lot would risk too much.");
      return;
   }
   trade.SetDeviationInPoints((ulong)MathRound(distance * InpMaxSlip / 100.0 / _Point));
   bool sent = (side == 1) ? trade.Buy(lots, _Symbol, 0.0, stop, 0.0, "Titan Surge")
                           : trade.Sell(lots, _Symbol, 0.0, stop, 0.0, "Titan Surge");
   uint code = trade.ResultRetcode();
   if(!sent || (code != TRADE_RETCODE_DONE && code != TRADE_RETCODE_PLACED))
   {
      Print("Order rejected: ", trade.ResultRetcodeDescription());
      // The price moved while the order was travelling: try again with a fresh price
      if(PriceMoved(code) && TimeCurrent() - bar < InpRetrySec) lastBar = 0;
   }
   else
      PrintFormat("%s %.2f lots | efficiency %.2f | ATR %.2f | stop %s", side == 1 ? "Buy" : "Sell", lots, er, atr,
                  DoubleToString(stop, _Digits));
}

//--- Average move away from the open at each time of day, over the past full sessions
bool LoadNoise(datetime bar, datetime barNY)
{
   noiseOK = false;
   datetime today = DayStart(barNY);
   MqlRates r[];
   ArraySetAsSeries(r, false);
   int n = CopyRates(_Symbol, PERIOD_M5, bar - (InpNoiseDays * 2 + 14) * 86400, bar - 1, r);
   if(n <= 0) return false;
   double sum[78];
   int    cnt[78];
   ArrayInitialize(sum, 0);
   ArrayInitialize(cnt, 0);
   int used = 0, i = n - 1;
   while(i >= 0 && used < InpNoiseDays)                 // newest session first
   {
      datetime day = DayStart(ToNewYork(r[i].time));
      int first = -1, last = -1, bars = 0;
      for(; i >= 0; i--)
      {
         datetime t = ToNewYork(r[i].time);
         if(DayStart(t) != day) break;
         int m = MinuteOfDay(t);
         if(m < OPEN_MIN || m >= CLOSE_MIN) continue;
         if(last < 0) last = i;
         first = i;
         bars++;
      }
      if(day >= today || bars < 76) continue;           // full sessions before today only
      if(used == 0) lastClose = r[last].close;
      for(int k = first; k <= last; k++)
      {
         int s = (MinuteOfDay(ToNewYork(r[k].time)) - OPEN_MIN) / 5;
         sum[s] += MathAbs(r[k].close / r[first].open - 1);
         cnt[s]++;
      }
      used++;
   }
   noiseDay = today;
   if(used < InpNoiseDays) return true;                 // not enough history: no trades today
   for(int s = 0; s < 78; s++)
   {
      if(cnt[s] == 0) return true;
      noise[s] = sum[s] / cnt[s];
   }
   noiseOK = true;
   return true;
}

//--- Wilder ATR at the last candle of the array
double Atr(const MqlRates &p[], int n)
{
   double a = p[0].high - p[0].low;
   for(int i = 1; i < n; i++)
   {
      double tr = MathMax(p[i].high - p[i].low, MathMax(MathAbs(p[i].high - p[i-1].close), MathAbs(p[i].low - p[i-1].close)));
      a += (tr - a) / InpATR;
   }
   return a;
}

//--- Move the stop behind the best price since entry. Uses the ATR from the entry, so it survives a restart
bool Trail(ulong ticket, datetime bar)
{
   int side = (PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY) ? 1 : -1;
   datetime opened = (datetime)PositionGetInteger(POSITION_TIME);
   datetime entryBar = opened - opened % 300;
   if(bar <= entryBar) return true;
   MqlRates p[], q[];
   ArraySetAsSeries(p, false);
   ArraySetAsSeries(q, false);
   int shift = iBarShift(_Symbol, PERIOD_M5, entryBar);
   if(shift < 1 || CopyRates(_Symbol, PERIOD_M5, shift + 1, WARMUP, p) != WARMUP) return false;
   int n = CopyRates(_Symbol, PERIOD_M5, 1, shift, q);
   MqlTick tick;
   if(n != shift || !SymbolInfoTick(_Symbol, tick)) return false;
   double best = -DBL_MAX;
   for(int i = 0; i < n; i++)                           // sells close at the ask, so add the spread
      best = MathMax(best, side == 1 ? q[i].high : -(q[i].low + tick.ask - tick.bid));
   double stop = RoundToTick(side * (best - InpTrailATR * Atr(p, WARMUP)));
   double now  = PositionGetDouble(POSITION_SL);
   if(now > 0 && side * (stop - now) < _Point) return true;             // only ever tighten
   double price = (side == 1) ? tick.bid : tick.ask;
   if(side * (price - stop) <= SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL) * _Point)
      return ClosePosition(ticket);                     // price is already through the new stop
   if(trade.PositionModify(ticket, stop, 0.0) && trade.ResultRetcode() == TRADE_RETCODE_DONE) return true;
   Print("Stop not moved: ", trade.ResultRetcodeDescription());
   // The old stop stays in place. Try again now if only the price moved, otherwise next candle
   return !(PriceMoved(trade.ResultRetcode()) && TimeCurrent() - bar < InpRetrySec);
}

bool PriceMoved(uint code)
{
   return code == TRADE_RETCODE_REQUOTE || code == TRADE_RETCODE_PRICE_CHANGED || code == TRADE_RETCODE_PRICE_OFF;
}

bool ClosePosition(ulong ticket)
{
   static datetime lastTry = 0;
   if(TimeCurrent() - lastTry < 2) return false;
   lastTry = TimeCurrent();
   // Getting out matters more than the exact price, so accept a wide slip
   if(trade.PositionClose(ticket, (ulong)MathRound(SymbolInfoDouble(_Symbol, SYMBOL_BID) * 0.005 / _Point)) && trade.ResultRetcode() == TRADE_RETCODE_DONE) return true;
   Print("Close failed, trying again: ", trade.ResultRetcodeDescription());
   return false;
}

//--- Strategy Tester only: save every trade, to compare with other tests
double OnTester()
{
   if(!InpExport || !HistorySelect(0, TimeCurrent() + 86400)) return 0;
   int f = FileOpen("youp_trades.csv", FILE_WRITE | FILE_CSV | FILE_ANSI | FILE_COMMON, ',');
   if(f == INVALID_HANDLE) return 0;
   FileWrite(f, "entry_time", "exit_time", "side", "entry", "first_stop", "exit", "lots", "profit");
   ulong in = 0;
   for(int i = 0; i < HistoryDealsTotal(); i++)
   {
      ulong d = HistoryDealGetTicket(i);
      if(HistoryDealGetInteger(d, DEAL_MAGIC) != (long)InpMagic && in == 0) continue;
      if(HistoryDealGetInteger(d, DEAL_ENTRY) == DEAL_ENTRY_IN) { in = d; continue; }
      if(in == 0 || HistoryDealGetInteger(d, DEAL_ENTRY) != DEAL_ENTRY_OUT) continue;
      FileWrite(f, (long)HistoryDealGetInteger(in, DEAL_TIME), (long)HistoryDealGetInteger(d, DEAL_TIME),
                HistoryDealGetInteger(in, DEAL_TYPE) == DEAL_TYPE_BUY ? 1 : -1, HistoryDealGetDouble(in, DEAL_PRICE),
                HistoryOrderGetDouble(HistoryDealGetInteger(in, DEAL_ORDER), ORDER_SL), HistoryDealGetDouble(d, DEAL_PRICE),
                HistoryDealGetDouble(in, DEAL_VOLUME), HistoryDealGetDouble(d, DEAL_PROFIT));
      in = 0;
   }
   FileClose(f);
   return 0;
}

//--- Convert broker server time to New York time
datetime ToNewYork(datetime server)
{
   if(InpClock == CLOCK_NY7) return server - 7 * 3600;
   MqlDateTime d;
   TimeToStruct(server, d);
   // US summer time: second Sunday of March to first Sunday of November
   datetime start = NthSunday(d.year, 3, 2)  + 7 * 3600;   // 02:00 New York winter time
   datetime end   = NthSunday(d.year, 11, 1) + 6 * 3600;   // 02:00 New York summer time
   return server - ((server >= start && server < end) ? 4 : 5) * 3600;
}

datetime NthSunday(int year, int month, int nth)
{
   MqlDateTime d;
   ZeroMemory(d);
   d.year = year; d.mon = month; d.day = 1;
   datetime first = StructToTime(d);
   TimeToStruct(first, d);
   return first + (((7 - d.day_of_week) % 7) + 7 * (nth - 1)) * 86400;
}

int      MinuteOfDay(datetime t) { return (int)((t % 86400) / 60); }
datetime DayStart(datetime t)    { return t - t % 86400; }

//--- US market holidays and early closes, by New York date
bool IsShortDay(datetime ny)
{
   MqlDateTime d;
   TimeToStruct(ny, d);
   int m = d.mon, day = d.day, w = d.day_of_week;                  // 0 = Sunday, 1 = Monday
   if(m == 1  && w == 1 && day >= 15 && day <= 21) return true;    // Martin Luther King Day
   if(m == 2  && w == 1 && day >= 15 && day <= 21) return true;    // Presidents' Day
   if(m == 5  && w == 1 && day >= 25) return true;                 // Memorial Day
   if(m == 6  && (day == 19 || (day == 18 && w == 5) || (day == 20 && w == 1))) return true; // Juneteenth
   if(m == 7  && (day == 3 || day == 4 || (day == 5 && w == 1))) return true;                // Independence Day
   if(m == 9  && w == 1 && day <= 7) return true;                  // Labor Day
   if(m == 11 && w == 4 && day >= 22 && day <= 28) return true;    // Thanksgiving
   if(m == 11 && w == 5 && day >= 23 && day <= 29) return true;    // Day after Thanksgiving
   if(m == 12 && (day == 24 || day == 25)) return true;            // Christmas
   return false;
}

//--- Find this bot's open position
ulong MyPosition()
{
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong t = PositionGetTicket(i);
      if(t > 0 && PositionGetString(POSITION_SYMBOL) == _Symbol &&
         PositionGetInteger(POSITION_MAGIC) == (long)InpMagic) return t;
   }
   return 0;
}

//--- Prices must sit on the symbol's tick grid
double RoundToTick(double price)
{
   double step = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
   if(step <= 0) step = _Point;
   return NormalizeDouble(MathRound(price / step) * step, _Digits);
}

//--- Lots so that hitting the stop loses about InpRiskPercent of equity
double LotsForRisk(ENUM_ORDER_TYPE type, double entry, double stop)
{
   double money = AccountInfoDouble(ACCOUNT_EQUITY) * InpRiskPercent / 100.0;
   double lossPerLot = 0;
   if(!OrderCalcProfit(type, _Symbol, 1.0, entry, stop, lossPerLot)) return 0;
   lossPerLot = MathAbs(lossPerLot);
   double step   = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
   double minLot = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
   double maxLot = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);
   if(lossPerLot <= 0 || step <= 0) return 0;
   double lots = MathFloor(money / lossPerLot / step + 0.0000001) * step;
   if(lots < minLot) return 0;
   return NormalizeDouble(MathMin(lots, maxLot), 8);
}
//+------------------------------------------------------------------+
