//+------------------------------------------------------------------+
//| Strategy name : Static Break                                     |
//| Adapted by Adi Dharma.                                           |
//| Version : 1.01                                                   |
//| Market : NASDAQ 100 (USTEC, NAS100 or US100)                     |
//+------------------------------------------------------------------+
// Description:
// Checks the market every 30 minutes from 10:00 New York time.
// Buys when price is above its normal range for that time of day and above VWAP.
// Sells when it is below both. Closes when price moves back inside.
// Closes by 15:55. Skips US holidays.
// The strategy has no stop, so an emergency stop sits 3% away.
// A 1% price move against the trade costs about InpRiskPercent of the account.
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

input ENUM_CLOCK InpClock         = CLOCK_UTC; // Broker server clock
input int        InpNoiseDays     = 14;        // Noise band, past sessions
input double     InpWidth         = 1.0;       // Band width (1 = as published)
input double     InpRiskPercent   = 0.25;      // Equity lost if price moves 1% against the trade, %
input double     InpEmergencyStop = 3.0;       // Emergency stop, % of price (0 = off)
input int        InpRetrySec      = 60;        // Keep trying a rejected entry for this many seconds
input bool       InpSkipHolidays  = true;      // Skip US holidays and early closes
input bool       InpExport        = false;     // Tester only: save the trades to a CSV file
input ulong      InpMagic         = 20261220;  // Bot ID number

// New York times, in minutes after midnight
const int OPEN_MIN  = 570;   // 09:30 market opens
const int FIRST_MIN = 600;   // 10:00 first check
const int LAST_MIN  = 930;   // 15:30 last check
const int STEP_MIN  = 30;    // minutes between checks
const int EXIT_MIN  = 955;   // 15:55 close everything. Some days have no prices at 15:59
const int CLOSE_MIN = 960;   // 16:00 market closes
const int CHECKS    = 12;    // 10:00, 10:30 ... 15:30

CTrade   trade;
double   noise[12], lastClose = 0;   // average move at each check, and the previous session's close
datetime noiseDay = 0;
bool     noiseOK = false;
datetime lastCheck = 0;              // the check already decided, in New York time
int      target = 0;                 // wanted position: 1 buy, -1 sell, 0 none
bool     settled = true;             // position matches the target, or we gave up until the next check

int OnInit()
{
   // Safety: refuse to run on a real account
   if(!MQLInfoInteger(MQL_TESTER) &&
      AccountInfoInteger(ACCOUNT_TRADE_MODE) != ACCOUNT_TRADE_MODE_DEMO)
   {
      Print("This bot runs on a demo account only.");
      return INIT_FAILED;
   }
   if(InpNoiseDays < 2 || InpNoiseDays > 60 || InpWidth <= 0 || InpWidth > 5 || InpRiskPercent <= 0 || InpRiskPercent > 1.0 ||
      InpEmergencyStop < 0 || (InpEmergencyStop > 0 && InpEmergencyStop < 0.5) || InpEmergencyStop > 20 || InpRetrySec < 0 || InpRetrySec > 600)
   {
      Print("Check the inputs. Risk must be above 0 and no more than 1%.");
      return INIT_PARAMETERS_INCORRECT;
   }
   trade.SetExpertMagicNumber(InpMagic);
   trade.SetTypeFillingBySymbol(_Symbol);
   // After a live restart, keep any open trade and wait for the next check
   if(!MQLInfoInteger(MQL_TESTER)) lastCheck = CheckTime(ToNewYork(TimeCurrent()));
   return INIT_SUCCEEDED;
}

void OnTick()
{
   datetime now = TimeCurrent(), ny = ToNewYork(now);
   int minute = MinuteOfDay(ny);
   ulong ticket = MyPosition();

   // 1. Time exit: 15:55 New York, or a trade left over from an earlier day
   if(ticket > 0)
   {
      datetime opened = ToNewYork((datetime)PositionGetInteger(POSITION_TIME));
      if(minute >= EXIT_MIN || DayStart(opened) != DayStart(ny))
      {
         ClosePosition(ticket);
         return;
      }
   }
   if(minute < FIRST_MIN || minute >= EXIT_MIN) return;

   // 2. Every 30 minutes, decide what to hold
   datetime check = CheckTime(ny);
   if(check != lastCheck)
   {
      int t = 0;
      if(!Decide(now, ny, t)) return;           // data not ready, try again next tick
      lastCheck = check;
      target = t;
      settled = false;
   }
   if(settled) return;

   // 3. Move to the target: close first, then open the new side
   int side = 0;
   if(ticket > 0) side = (PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY) ? 1 : -1;
   if(side == target) { settled = true; return; }
   if(side != 0 && !ClosePosition(ticket)) return;          // closing is retried until it works
   if(target == 0) { settled = true; return; }
   if(ny - check > InpRetrySec + 60) { settled = true; return; }   // too late to enter at this check
   if(Open(target)) settled = true;
}

//--- The check that applies now, for example 10:30 for 10:47
datetime CheckTime(datetime ny)
{
   int m = MinuteOfDay(ny);
   if(m < FIRST_MIN) return DayStart(ny);
   m = MathMin(OPEN_MIN + (m - OPEN_MIN) / STEP_MIN * STEP_MIN, LAST_MIN);
   return DayStart(ny) + m * 60;
}

//--- Outside the band and on the right side of VWAP: hold that side. Otherwise hold nothing
bool Decide(datetime now, datetime ny, int &side)
{
   side = 0;
   if(InpSkipHolidays && IsShortDay(ny)) return true;
   if(noiseDay != DayStart(ny) && !LoadNoise(now, ny)) return false;
   if(!noiseOK) return true;

   // Today's completed 1-minute candles from 09:30
   MqlRates p[];
   ArraySetAsSeries(p, false);
   datetime bar = now - now % 60, openTime = bar - (MinuteOfDay(ny) - OPEN_MIN) * 60;
   int n = CopyRates(_Symbol, PERIOD_M1, openTime, bar - 1, p);
   if(n <= 0) return false;
   if(p[0].time - openTime > 600) return true;              // the open is missing: no trade
   double pv = 0, vol = 0;
   for(int i = 0; i < n; i++)
   {
      pv  += (p[i].high + p[i].low + p[i].close) / 3.0 * (double)p[i].tick_volume;
      vol += (double)p[i].tick_volume;
   }
   if(vol <= 0) return true;
   double x = p[n - 1].close, vwap = pv / vol;
   double move  = InpWidth * noise[(MinuteOfDay(CheckTime(ny)) - FIRST_MIN) / STEP_MIN];
   double high = MathMax(p[0].open, lastClose), low = MathMin(p[0].open, lastClose);
   double upper = high * (1 + move), lower = low * (1 - move);
   if(x > MathMax(upper, vwap)) side = 1;
   else if(x < MathMin(lower, vwap)) side = -1;
   return true;
}

//--- Average move away from the open at each check, over the past full sessions
bool LoadNoise(datetime now, datetime ny)
{
   noiseOK = false;
   datetime today = DayStart(ny);
   MqlRates r[];
   ArraySetAsSeries(r, false);
   int n = CopyRates(_Symbol, PERIOD_M1, now - (InpNoiseDays * 2 + 14) * 86400, now - now % 60 - 1, r);
   if(n <= 0) return false;
   double sum[12];
   int    cnt[12];
   ArrayInitialize(sum, 0);
   ArrayInitialize(cnt, 0);
   int used = 0, i = n - 1;
   while(i >= 0 && used < InpNoiseDays)                     // newest session first
   {
      datetime day = DayStart(ToNewYork(r[i].time));
      int first = -1, last = -1, bars = 0, at[12];
      ArrayInitialize(at, -1);
      for(; i >= 0; i--)
      {
         datetime t = ToNewYork(r[i].time);
         if(DayStart(t) != day) break;
         int m = MinuteOfDay(t);
         if(m < OPEN_MIN || m >= CLOSE_MIN) continue;
         if(last < 0) last = i;
         first = i;
         bars++;
         // the candle that closes exactly at a check
         if((m + 1 - FIRST_MIN) % STEP_MIN == 0 && m + 1 >= FIRST_MIN && m + 1 <= LAST_MIN) at[(m + 1 - FIRST_MIN) / STEP_MIN] = i;
      }
      if(day >= today || bars <= 380) continue;             // full sessions before today only
      if(used == 0) lastClose = r[last].close;
      for(int s = 0; s < CHECKS; s++)
         if(at[s] >= 0) { sum[s] += MathAbs(r[at[s]].close / r[first].open - 1); cnt[s]++; }
      used++;
   }
   noiseDay = today;
   if(used < InpNoiseDays) return true;                     // not enough history: no trades today
   for(int s = 0; s < CHECKS; s++)
   {
      if(cnt[s] == 0) return true;
      noise[s] = sum[s] / cnt[s];
   }
   noiseOK = true;
   return true;
}

//--- Returns true when done, or when there is no point in trying again
bool Open(int side)
{
   static datetime lastTry = 0;
   if(TimeCurrent() == lastTry) return false;               // at most one try a second
   lastTry = TimeCurrent();
   MqlTick tick;
   if(!SymbolInfoTick(_Symbol, tick)) return false;
   ENUM_ORDER_TYPE type = (side == 1) ? ORDER_TYPE_BUY : ORDER_TYPE_SELL;
   double entry = (side == 1) ? tick.ask : tick.bid;
   double lots  = LotsForRisk(type, entry, entry * (1 - side * 0.01));   // a 1% move costs InpRiskPercent
   if(lots <= 0)
   {
      Print("Signal skipped: the smallest lot would risk too much.");
      return true;
   }
   double stop = (InpEmergencyStop > 0) ? RoundToTick(entry * (1 - side * InpEmergencyStop / 100.0)) : 0.0;
   trade.SetDeviationInPoints((ulong)MathRound(entry * 0.0005 / _Point));
   bool sent = (side == 1) ? trade.Buy(lots, _Symbol, 0.0, stop, 0.0, "Static Break")
                           : trade.Sell(lots, _Symbol, 0.0, stop, 0.0, "Static Break");
   uint code = trade.ResultRetcode();
   if(sent && (code == TRADE_RETCODE_DONE || code == TRADE_RETCODE_PLACED)) return true;
   Print("Order rejected: ", trade.ResultRetcodeDescription());
   return !(code == TRADE_RETCODE_REQUOTE || code == TRADE_RETCODE_PRICE_CHANGED || code == TRADE_RETCODE_PRICE_OFF);
}

bool ClosePosition(ulong ticket)
{
   static datetime lastTry = 0;
   if(TimeCurrent() == lastTry) return false;
   lastTry = TimeCurrent();
   // Getting out matters more than the exact price, so accept a wide slip
   if(trade.PositionClose(ticket, (ulong)MathRound(SymbolInfoDouble(_Symbol, SYMBOL_BID) * 0.005 / _Point)) &&
      trade.ResultRetcode() == TRADE_RETCODE_DONE) return true;
   Print("Close failed, trying again: ", trade.ResultRetcodeDescription());
   return false;
}

//--- Strategy Tester only: save every trade, to compare with the Python backtest
double OnTester()
{
   if(!InpExport || !HistorySelect(0, TimeCurrent() + 86400)) return 0;
   int f = FileOpen("noise_trades.csv", FILE_WRITE | FILE_CSV | FILE_ANSI | FILE_COMMON, ',');
   if(f == INVALID_HANDLE) return 0;
   FileWrite(f, "entry_time", "exit_time", "side", "entry", "exit", "lots", "profit", "by_stop");
   ulong in = 0;
   for(int i = 0; i < HistoryDealsTotal(); i++)
   {
      ulong d = HistoryDealGetTicket(i);
      if(HistoryDealGetInteger(d, DEAL_ENTRY) == DEAL_ENTRY_IN) { in = d; continue; }
      if(in == 0 || HistoryDealGetInteger(d, DEAL_ENTRY) != DEAL_ENTRY_OUT) continue;
      FileWrite(f, (long)HistoryDealGetInteger(in, DEAL_TIME), (long)HistoryDealGetInteger(d, DEAL_TIME),
                HistoryDealGetInteger(in, DEAL_TYPE) == DEAL_TYPE_BUY ? 1 : -1, HistoryDealGetDouble(in, DEAL_PRICE),
                HistoryDealGetDouble(d, DEAL_PRICE), HistoryDealGetDouble(in, DEAL_VOLUME), HistoryDealGetDouble(d, DEAL_PROFIT),
                HistoryDealGetInteger(d, DEAL_REASON) == DEAL_REASON_SL ? 1 : 0);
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
