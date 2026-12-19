//+------------------------------------------------------------------+
//| Strategy name : Midnight Compass                                 |
//| Adapted by Adi Dharma.                                           |
//| Version : 1.02                                                   |
//| Market : NASDAQ 100 (USTEC, NAS100 or US100)                     |
//+------------------------------------------------------------------+
// Description:
// Marks the high and low from midnight to 09:30 New York time.
// Opens in the top third: only buys. Bottom third: only sells. Middle: no trade.
// Enters between 10:00 and 13:00 when a 15-minute candle closes beyond the
// first 15-minute range, with ADX above 20. One trade a day.
// Stop is a share of the 14-day average range, target is a multiple of the stop.
// Closes by 15:30. Skips US holidays and early closes.
// If the broker rejects an order because the price moved, it tries again.
//
// Runs on a demo account or in the Strategy Tester only.
// A good backtest does not promise future profit.

#property copyright "BNXT Trading Bots Bootcamp, December 2026"
#property version   "1.02"
#include <Trade/Trade.mqh>

enum ENUM_CLOCK
{
   CLOCK_UTC = 0,   // Server runs on UTC all year (Exness)
   CLOCK_NY7 = 1    // Server is New York + 7 hours (most other brokers)
};

input ENUM_CLOCK InpClock       = CLOCK_UTC; // Broker server clock
input double     InpZone        = 33.3333;   // Top and bottom zone, % of the overnight range
input double     InpMinADX      = 20.0;      // Minimum ADX (0 = filter off)
input double     InpStopATR     = 30.0;      // Stop, % of the 14-day average range
input double     InpTargetR     = 3.0;       // Target, in multiples of the stop
input double     InpRiskPercent = 0.25;      // Risk per trade, % of equity
input bool       InpSkipHolidays = true;     // Skip US holidays and early closes
input double     InpMaxSlip     = 10.0;      // Largest accepted price slip on entry, % of the stop
input int        InpRetrySec    = 60;        // Keep trying a rejected order for this many seconds
input bool       InpDrawLevels  = true;      // Draw the levels on the chart
input ulong      InpMagic       = 20261221;  // Bot ID number

// New York times, in minutes after midnight
const int OPEN_MIN        = 570;   // 09:30 market opens
const int FIRST_ENTRY_MIN = 600;   // 10:00 first possible entry
const int LAST_ENTRY_MIN  = 780;   // 13:00 last possible entry
const int EXIT_MIN        = 930;   // 15:30 close everything

CTrade   trade;
int      hADX = INVALID_HANDLE, hATR = INVALID_HANDLE;
datetime lastBar = 0;

//--- Runs once when the bot starts
int OnInit()
{
   // Safety: refuse to run on a real account
   if(!MQLInfoInteger(MQL_TESTER) &&
      AccountInfoInteger(ACCOUNT_TRADE_MODE) != ACCOUNT_TRADE_MODE_DEMO)
   {
      Print("This classroom bot runs on a demo account only.");
      return INIT_FAILED;
   }
   if(InpMaxSlip < 0 || InpMaxSlip > 50 || InpRetrySec < 0 || InpRetrySec > 600 || InpZone <= 0 || InpZone > 50 || InpMinADX < 0 || InpStopATR <= 0 || InpTargetR <= 0 ||
      InpRiskPercent <= 0 || InpRiskPercent > 1.0)
   {
      Print("Check the inputs. Risk must be above 0 and no more than 1%.");
      return INIT_PARAMETERS_INCORRECT;
   }
   hADX = iADX(_Symbol, PERIOD_M15, 14);
   hATR = iATR(_Symbol, PERIOD_D1, 14);
   if(hADX == INVALID_HANDLE || hATR == INVALID_HANDLE) return INIT_FAILED;

   trade.SetExpertMagicNumber(InpMagic);
   trade.SetTypeFillingBySymbol(_Symbol);
   // After a live restart, wait for the next new candle
   if(!MQLInfoInteger(MQL_TESTER)) lastBar = iTime(_Symbol, PERIOD_M15, 0);
   return INIT_SUCCEEDED;
}

void OnDeinit(const int reason)
{
   if(hADX != INVALID_HANDLE) IndicatorRelease(hADX);
   if(hATR != INVALID_HANDLE) IndicatorRelease(hATR);
   ObjectsDeleteAll(0, "BNXT_OB_");
}

//--- Runs on every price change
void OnTick()
{
   datetime ny = ToNewYork(TimeCurrent());

   // 1. Time exit: close at 15:30 New York, or if a trade is left from an earlier day
   ulong ticket = MyPosition();
   if(ticket > 0)
   {
      datetime opened = ToNewYork((datetime)PositionGetInteger(POSITION_TIME));
      if(MinuteOfDay(ny) >= EXIT_MIN || DayStart(opened) != DayStart(ny))
      {
         if(!trade.PositionClose(ticket))
            Print("Close failed: ", trade.ResultRetcodeDescription());
      }
      return;                                   // one position at a time
   }

   // 2. Look for an entry only once, when a new 15-minute candle opens
   datetime bar = iTime(_Symbol, PERIOD_M15, 0);
   if(bar == 0 || bar == lastBar) return;
   datetime barNY = ToNewYork(bar);
   int minute = MinuteOfDay(barNY);
   if(minute < FIRST_ENTRY_MIN || minute > LAST_ENTRY_MIN) { lastBar = bar; return; }
   // The market closes early on US holidays, so the 15:30 exit would not work
   if(InpSkipHolidays && IsShortDay(barNY)) { lastBar = bar; return; }

   // 3. Read today's completed candles, from midnight New York
   MqlRates p[];
   ArraySetAsSeries(p, false);
   datetime midnight = bar - minute * 60;
   int n = CopyRates(_Symbol, PERIOD_M15, midnight, bar - 1, p);
   double adx[1], atr[1];
   if(n <= 0 || CopyBuffer(hADX, 0, 1, 1, adx) != 1 || CopyBuffer(hATR, 0, 1, 1, atr) != 1)
      return;                                   // data not ready, try again next tick
   lastBar = bar;
   if(TradedToday(midnight)) return;            // one trade a day

   // 4. Overnight range (00:00 to 09:30) and the first 15 minutes (09:30 to 09:45)
   datetime openTime = midnight + OPEN_MIN * 60;
   double nightHigh = -DBL_MAX, nightLow = DBL_MAX, openPrice = 0, rangeHigh = 0, rangeLow = 0;
   int nightBars = 0;
   for(int i = 0; i < n; i++)
   {
      if(p[i].time < openTime)
      {
         nightHigh = MathMax(nightHigh, p[i].high);
         nightLow  = MathMin(nightLow, p[i].low);
         nightBars++;
      }
      else if(p[i].time == openTime)
      {
         openPrice = p[i].open;
         rangeHigh = p[i].high;
         rangeLow  = p[i].low;
      }
   }
   if(nightBars < 14 || openPrice <= 0 || nightHigh <= nightLow) return;

   // 5. Bias: where did the market open inside the overnight range?
   double place = (openPrice - nightLow) / (nightHigh - nightLow) * 100.0;
   int bias = 0;
   if(place >= 100.0 - InpZone) bias = 1;       // top zone: only buy
   else if(place <= InpZone)    bias = -1;      // bottom zone: only sell
   DrawLevels(nightHigh, nightLow, rangeHigh, rangeLow);
   if(bias == 0) return;                        // middle: no trade today

   // 6. Breakout: the last candle closed beyond the first 15 minutes, with enough trend
   double close = p[n - 1].close;
   bool broke = (bias == 1) ? close > rangeHigh : close < rangeLow;
   if(!broke || (InpMinADX > 0 && adx[0] <= InpMinADX)) return;

   // 7. Entry, stop and target
   MqlTick tick;
   if(!SymbolInfoTick(_Symbol, tick)) return;
   double distance = atr[0] * InpStopATR / 100.0;
   double entry  = (bias == 1) ? tick.ask : tick.bid;
   double stop   = RoundToTick(entry - bias * distance);
   double target = RoundToTick(entry + bias * distance * InpTargetR);
   double minGap = SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL) * _Point;
   if(distance <= minGap + (tick.ask - tick.bid))
   {
      Print("Signal skipped: the stop is too close.");
      return;
   }

   // 8. Position size from risk
   ENUM_ORDER_TYPE type = (bias == 1) ? ORDER_TYPE_BUY : ORDER_TYPE_SELL;
   double lots = LotsForRisk(type, entry, stop);
   if(lots <= 0)
   {
      Print("Signal skipped: the smallest lot would risk too much.");
      return;
   }

   // 9. Send the order and record the result
   trade.SetDeviationInPoints((ulong)MathRound(distance * InpMaxSlip / 100.0 / _Point));
   bool sent = (bias == 1) ? trade.Buy(lots, _Symbol, 0.0, stop, target, "Midnight Compass")
                           : trade.Sell(lots, _Symbol, 0.0, stop, target, "Midnight Compass");
   uint code = trade.ResultRetcode();
   if(!sent || (code != TRADE_RETCODE_DONE && code != TRADE_RETCODE_PLACED))
   {
      Print("Order rejected: ", trade.ResultRetcodeDescription());
      // The price moved while the order was travelling: try again with a fresh price
      if((code == TRADE_RETCODE_REQUOTE || code == TRADE_RETCODE_PRICE_CHANGED || code == TRADE_RETCODE_PRICE_OFF) &&
         TimeCurrent() - bar < InpRetrySec) lastBar = 0;
   }
   else
      PrintFormat("%s %.2f lots | opened at %.0f%% of the overnight range | ADX %.1f | stop %s | target %s",
                  bias == 1 ? "Buy" : "Sell", lots, place, adx[0],
                  DoubleToString(stop, _Digits), DoubleToString(target, _Digits));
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

//--- Has this bot already opened a trade today? Survives a restart
bool TradedToday(datetime from)
{
   if(!HistorySelect(from, TimeCurrent() + 86400)) return true;
   for(int i = HistoryDealsTotal() - 1; i >= 0; i--)
   {
      ulong id = HistoryDealGetTicket(i);
      if(HistoryDealGetString(id, DEAL_SYMBOL) == _Symbol &&
         HistoryDealGetInteger(id, DEAL_MAGIC) == (long)InpMagic &&
         HistoryDealGetInteger(id, DEAL_ENTRY) == DEAL_ENTRY_IN) return true;
   }
   return false;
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

//--- Show the day's levels so you can check the bot by eye
void DrawLevels(double nightHigh, double nightLow, double rangeHigh, double rangeLow)
{
   if(!InpDrawLevels) return;
   double zone = (nightHigh - nightLow) * InpZone / 100.0;
   DrawLine("NightHigh", nightHigh, clrDodgerBlue, STYLE_SOLID);
   DrawLine("NightLow",  nightLow,  clrDodgerBlue, STYLE_SOLID);
   DrawLine("TopZone",   nightHigh - zone, clrLimeGreen, STYLE_DOT);
   DrawLine("LowZone",   nightLow + zone,  clrTomato,    STYLE_DOT);
   DrawLine("RangeHigh", rangeHigh, clrGold, STYLE_DASH);
   DrawLine("RangeLow",  rangeLow,  clrGold, STYLE_DASH);
}

void DrawLine(string name, double price, color clr, ENUM_LINE_STYLE style)
{
   name = "BNXT_OB_" + name;
   if(ObjectFind(0, name) < 0) ObjectCreate(0, name, OBJ_HLINE, 0, 0, price);
   ObjectSetDouble(0, name, OBJPROP_PRICE, price);
   ObjectSetInteger(0, name, OBJPROP_COLOR, clr);
   ObjectSetInteger(0, name, OBJPROP_STYLE, style);
}
//+------------------------------------------------------------------+
