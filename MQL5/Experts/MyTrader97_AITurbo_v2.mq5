//+------------------------------------------------------------------+
//|                                       MyTrader97_AITurbo_v2.mq5  |
//|   Real-Time AI Institutional Trader + Multi-Engine Quantum DSP   |
//|   Engine A: SuperSmoother + Kalman + Hilbert + VWAP Pullback     |
//|   Engine B: Impulse Breakout + 3-Bar Fair Value Gap (FVG)        |
//|   Engine C: Asian Range Liquidity Sweep (London Open Stop-Hunt)  |
//|   Live JSON Bridge (ai_regime_v2.json) + ATR Spread Cap + HUD    |
//|   Version 9.81-v2 - Parallel Multi-Asset Edition                 |
//+------------------------------------------------------------------+
#property copyright "MyTrader97 Quantum AI v9.81-v2"
#property version   "9.81"
#property strict

#include <Trade\Trade.mqh>
#include <Trade\PositionInfo.mqh>
#include <Trade\SymbolInfo.mqh>

//--- 1. Money Management & Institutional Risk Caps
input group "=== 1. Money Management & Institutional Risk ==="
input double   InpBaseLotPer5k        = 0.35;      // Base Lot Size per $5,000 Equity
input bool     InpAutoCompound        = true;      // Scale Lot Proportionally with Balance
input double   InpMaxBasketLossPct    = 3.00;      // Hard Circuit Breaker (% of Balance per Basket)
input double   InpMaxDailyLossPct     = 10.00;     // Max Daily Drawdown Limit (% of Day Start Balance)
input int      InpMaxSpreadPoints     = 20;        // Hard Ceiling Spread (Points)
input double   InpMaxSpread_ATR_Ratio = 0.15;      // Max Spread as Fraction of M5 ATR
input ulong    InpMagicNumber         = 20261971;  // Unique Magic Number (v2 Range: 20261971-20261977)

//--- 2. Quantum DSP & Market Efficiency Parameters
input group "=== 2. Quantum DSP & Market Efficiency ==="
input int      InpH1_SuperSmoothPeriod = 40;       // H1 Ehlers 2-Pole SuperSmoother Period
input int      InpM5_SuperSmoothPeriod = 14;       // M5 Ehlers 2-Pole SuperSmoother Period
input double   InpKalmanGain           = 0.50;     // 1D Kalman Filter Gain (0.10 - 0.90)
input int      InpKER_Period           = 8;        // Kaufman Efficiency Ratio Period
input double   InpKER_MinChop          = 0.24;     // Min KER to Avoid Dead Chop
input double   InpKER_MaxBreakout      = 0.90;     // Max KER for Engine A Pullbacks

//--- 3. Engine A: Institutional Pullback + OFI
input group "=== 3. Engine A: Institutional Pullback + OFI ==="
input bool     InpEnableEngineA        = true;     // Enable Engine A (DSP Pullback)
input double   InpHilbert_Trigger      = 0.18;     // Hilbert Sine-Lead Phase Trigger
input double   InpVWAP_EntryZScore     = 1.00;     // Session VWAP Pullback Z-Score
input double   InpOFI_MinImpulse       = 0.10;     // Min Tick Order-Flow Imbalance (0.0 - 1.0)
input double   InpScalpTP_ATR_Mult     = 3.10;     // Initial Scalp TP (ATR Multiplier)
input double   InpBreakEven_ATR        = 1.15;     // Move SL to BE+ at +ATR Profit
input double   InpTrailStep_ATR        = 0.65;     // Kalman Trailing Stop Distance (ATR)
input int      InpCooldownSeconds      = 60;       // Minimum Seconds Between New Entries

//--- 4. Engine B: Momentum Breakout + Fair Value Gap (FVG)
input group "=== 4. Engine B: Momentum Breakout + FVG ==="
input bool     InpEnableEngineB        = true;     // Enable Engine B (FVG Breakout)
input double   InpBreakout_MinKER      = 0.68;     // Min Efficiency Ratio for Breakout
input int      InpBreakout_Lookback    = 12;       // Donchian Structure Lookback (Bars)
input double   InpFVG_MinGap_ATR       = 0.28;     // Min 3-Bar Fair Value Gap Size (ATR)

//--- 5. Engine C: Asian Range Liquidity Sweep
input group "=== 5. Engine C: Asian Range Liquidity Sweep ==="
input bool     InpEnableEngineC        = true;     // Enable Engine C (Asian Sweep)
input int      InpAsianStartHour       = 0;        // Asian Range Start Hour (Server/UTC)
input int      InpAsianEndHour         = 6;        // Asian Range End Hour (Server/UTC)
input int      InpSweepEndHour         = 11;       // Stop Trading Sweeps After Hour
input double   InpSweepMinWick_ATR     = 0.35;     // Min Rejection Wick Outside Range (ATR)
input double   InpInitialSL_ATR        = 1.85;     // Hard Initial SL for Engine B/C (ATR)

//--- 6. Smart Recovery Hedge (1-Step Max, OFI-Gated)
input group "=== 6. Smart Recovery Hedge (1-Step Max, OFI-Gated) ==="
input bool     InpEnableSmartHedge     = true;     // Enable 1-Step Institutional Recovery Hedge
input double   InpHedgeTrigger_ATR     = 2.35;     // Adverse Excursion to Trigger Hedge (ATR)
input double   InpHedgeLotMultiplier   = 1.75;     // Recovery Lot Multiplier (Strict 1-Step Max)
input double   InpBasketTarget_ATR     = 0.45;     // Combined Basket Net Profit Target (ATR)

//--- 7. Session & Live Python AI Bridge
input group "=== 7. Session & Live Python AI Bridge ==="
input int      InpTradeStartHour       = 1;        // Session Start Hour (Server Time)
input int      InpTradeEndHour         = 20;       // Stop New Entries After Hour
input int      InpHardCloseHour        = 20;       // Pre-Rollover Flatten Hour
input int      InpHardCloseMinute      = 30;       // Pre-Rollover Flatten Minute
input bool     InpUseNewsFilter        = true;     // Enable High-Impact News & AI Bridge Filter
input bool     InpUseAIBrain           = true;     // Read Live ai_regime_v2.json from Python Brain

//--- Global Trading Objects & State
CTrade         trade;
CPositionInfo  posInfo;
CSymbolInfo    symInfo;

int            hATR_M5 = INVALID_HANDLE;
int            hATR_H1 = INVALID_HANDLE;
datetime       g_lastEntryTime  = 0;
datetime       g_lastBarTime    = 0;
datetime       g_lastHudTime    = 0;
double         g_dayStartEquity = 0.0;
int            g_lastDayOfYear  = -1;

//--- Cached DSP Metrics for Live Left-Corner HUD
int            g_hudH1Trend = 0;
double         g_hudKER     = 0.0;
double         g_hudVwapZ   = 0.0;
double         g_hudOFI     = 0.0;

//--- AI Bridge State (populated from MQL5\Files\ai_regime_v2.json)
struct AIBrainState
{
   string   regime;
   double   lot_mult;
   int      bias_dir;        // +1 = Long only, -1 = Short only, 0 = Neutral/Both
   bool     block_trading;
   bool     disable_hedge;
   datetime last_update;
};
AIBrainState g_aiState;

//+------------------------------------------------------------------+
//| Helper: Ehlers 2-Pole SuperSmoother Filter                       |
//+------------------------------------------------------------------+
double CalcSuperSmoother(const double &price[], int total, int period)
{
   if(total < period + 5) return price[0];
   double a1 = MathExp(-1.414 * M_PI / period);
   double b1 = 2.0 * a1 * MathCos(1.414 * M_PI / period);
   double c2 = b1;
   double c3 = -a1 * a1;
   double c1 = 1.0 - c2 - c3;

   int start = MathMin(total - 3, period * 4);
   double f1 = price[start + 1];
   double f2 = price[start + 2];
   double filt = f1;

   for(int i = start; i >= 0; i--)
   {
      filt = c1 * (price[i] + price[i + 1]) * 0.5 + c2 * f1 + c3 * f2;
      f2 = f1;
      f1 = filt;
   }
   return filt;
}

//+------------------------------------------------------------------+
//| Helper: 1D Kalman Filter + Velocity                              |
//+------------------------------------------------------------------+
void CalcKalman(const double &price[], int total, double gain, double &kPrice, double &kVel)
{
   if(total < 20)
   {
      kPrice = price[0];
      kVel   = 0.0;
      return;
   }
   int start = MathMin(total - 2, 60);
   double est = price[start];
   double vel = 0.0;

   for(int i = start - 1; i >= 0; i--)
   {
      double pred = est + vel;
      double err  = price[i] - pred;
      est = pred + gain * err;
      vel = vel + (gain * gain) * err;
   }
   kPrice = est;
   kVel   = vel;
}

//+------------------------------------------------------------------+
//| Helper: Kaufman Efficiency Ratio (KER)                           |
//+------------------------------------------------------------------+
double CalcKER(const double &close[], int period)
{
   double direction = MathAbs(close[0] - close[period]);
   double volatility = 0.0;
   for(int i = 0; i < period; i++)
      volatility += MathAbs(close[i] - close[i + 1]);
   if(volatility <= 0.0) return 0.0;
   return direction / volatility;
}

//+------------------------------------------------------------------+
//| Helper: Hilbert Sine-Lead Phase Oscillator                       |
//+------------------------------------------------------------------+
double CalcHilbertPhase(const double &close[], int total)
{
   if(total < 15) return 0.0;
   double detrend[10];
   for(int i = 0; i < 8; i++)
      detrend[i] = close[i] - 0.5 * (close[i + 2] + close[i + 4]);

   double i1 = detrend[3];
   double q1 = (0.0962 * detrend[0] + 0.5769 * detrend[2] - 0.5769 * detrend[4] - 0.0962 * detrend[6]);
   double mag = MathSqrt(i1 * i1 + q1 * q1);
   if(mag <= 0.0) return 0.0;

   double phase = MathArctan2(q1, i1);
   return MathSin(phase + M_PI / 4.0) - MathSin(phase);
}

//+------------------------------------------------------------------+
//| Helper: Intraday Session VWAP & Z-Score                          |
//+------------------------------------------------------------------+
double CalcSessionVWAPZScore(int maxBars)
{
   MqlRates rates[];
   ArraySetAsSeries(rates, true);
   int copied = CopyRates(_Symbol, PERIOD_M5, 0, maxBars, rates);
   if(copied < 10) return 0.0;

   MqlDateTime dt0;
   TimeToStruct(rates[0].time, dt0);

   double sumPV = 0.0, sumV = 0.0;
   double typPrices[];
   ArrayResize(typPrices, copied);
   int count = 0;

   for(int i = 0; i < copied; i++)
   {
      MqlDateTime dti;
      TimeToStruct(rates[i].time, dti);
      if(dti.day_of_year != dt0.day_of_year && count >= 12) break;

      double tp  = (rates[i].high + rates[i].low + rates[i].close) / 3.0;
      double vol = (double)MathMax(rates[i].tick_volume, 1);
      sumPV += tp * vol;
      sumV  += vol;
      typPrices[count++] = tp;
   }
   if(sumV <= 0.0 || count < 5) return 0.0;

double vwap = sumPV / sumV;
double sqDiff = 0.0;
for(int j = 0; j < count; j++)
sqDiff += MathPow(typPrices[j] - vwap, 2);
double stdDev = MathSqrt(sqDiff / count);
if(stdDev <= 0.0) return 0.0;
return (rates[0].close - vwap) / stdDev;
}
//+------------------------------------------------------------------+
//| Helper: Tick-Volume Order Flow Imbalance (OFI)                   |
//+------------------------------------------------------------------+
double CalcOFI(int bars)
{
MqlRates rates[];
ArraySetAsSeries(rates, true);
int copied = CopyRates(_Symbol, PERIOD_M5, 0, bars + 1, rates);
if(copied < bars + 1) return 0.0;
double buyVol = 0.0, sellVol = 0.0;
for(int i = 0; i < bars; i++)
{
double range = rates[i].high - rates[i].low;
double vol   = (double)MathMax(rates[i].tick_volume, 1);
if(range > 0.0)
{
double buyRatio = (rates[i].close - rates[i].low) / range;
buyVol  += vol * buyRatio;
sellVol += vol * (1.0 - buyRatio);
}
else if(rates[i].close >= rates[i + 1].close)
buyVol += vol;
else
sellVol += vol;
}
double totalVol = buyVol + sellVol;
if(totalVol <= 0.0) return 0.0;
return (buyVol - sellVol) / totalVol;
}
//+------------------------------------------------------------------+
//| Helper: Normalize Symbol Name for JSON Lookup (strip suffix)     |
//+------------------------------------------------------------------+
string GetBaseSymbolName()
{
   string s = _Symbol;
   StringToUpper(s);
   string bases[] = {
      "XAUUSD", "XAGUSD", "USOIL",
      "USDJPY", "EURJPY", "GBPJPY", "AUDJPY",
      "EURUSD", "GBPUSD", "USDCAD", "USDCHF", "AUDUSD", "NZDUSD"
   };
   for(int i = 0; i < ArraySize(bases); i++)
   {
      if(StringFind(s, bases[i]) == 0)
         return bases[i];
   }
   return s;
}

//+------------------------------------------------------------------+
//| Helper: Parse JSON Value for Specific Key                        |
//+------------------------------------------------------------------+
string ExtractJsonField(const string &json, const string key)
{
string quoteStr = CharToString(34);
string searchKey = quoteStr + key + quoteStr;
int pos = StringFind(json, searchKey);
if(pos < 0) return "";
int colon = StringFind(json, ":", pos + StringLen(searchKey));
if(colon < 0) return "";
int start = colon + 1;
while(start < StringLen(json) && (StringGetCharacter(json, start) == ' ' || StringGetCharacter(json, start) == '\t' || StringGetCharacter(json, start) == '\n' || StringGetCharacter(json, start) == '\r'))
start++;
if(start >= StringLen(json)) return "";
ushort firstChar = StringGetCharacter(json, start);
if(firstChar == 34)
{
int endQuote = StringFind(json, quoteStr, start + 1);
if(endQuote < 0) return "";
return StringSubstr(json, start + 1, endQuote - start - 1);
}
else
{
int endPos = start;
while(endPos < StringLen(json))
{
ushort c = StringGetCharacter(json, endPos);
if(c == ',' || c == '}' || c == ']' || c == '\n' || c == '\r' || c == ' ')
break;
endPos++;
}
return StringSubstr(json, start, endPos - start);
}
}
//+------------------------------------------------------------------+
//| Live Python AI Bridge: Read MQL5\Files\ai_regime_v2.json         |
//+------------------------------------------------------------------+
void RefreshAIBrainState()
{
g_aiState.regime        = "NEUTRAL";
g_aiState.lot_mult      = 1.0;
g_aiState.bias_dir      = 0;
g_aiState.block_trading = false;
g_aiState.disable_hedge = false;
if(!InpUseAIBrain || MQLInfoInteger(MQL_TESTER))
return;
string fileName = "ai_regime_v2.json";
if(!FileIsExist(fileName))
return;
int handle = FileOpen(fileName, FILE_READ | FILE_TXT | FILE_ANSI | FILE_SHARE_READ | FILE_SHARE_WRITE);
if(handle == INVALID_HANDLE)
return;
string content = "";
while(!FileIsEnding(handle))
content += FileReadString(handle) + "\n";
FileClose(handle);
if(StringLen(content) < 10)
return;
// Check global kill-switch / risk-off
string globalPause = ExtractJsonField(content, "global_pause");
if(globalPause == "true" || globalPause == "1")
g_aiState.block_trading = true;
// Locate symbol-specific section
string quoteStr = CharToString(34);
string baseSym = GetBaseSymbolName();
int symPos = StringFind(content, quoteStr + baseSym + quoteStr);
string section = (symPos >= 0) ? StringSubstr(content, symPos, 450) : content;
string reg = ExtractJsonField(section, "regime");
if(reg != "") g_aiState.regime = reg;
string lm = ExtractJsonField(section, "lot_multiplier");
if(lm != "") g_aiState.lot_mult = MathMax(0.0, MathMin(1.5, StringToDouble(lm)));
string bias = ExtractJsonField(section, "bias");
StringToUpper(bias);
if(bias == "LONG" || bias == "BUY" || bias == "BULLISH")
g_aiState.bias_dir = 1;
else if(bias == "SHORT" || bias == "SELL" || bias == "BEARISH")
g_aiState.bias_dir = -1;
string blk = ExtractJsonField(section, "block");
if(blk == "true" || blk == "1" || g_aiState.lot_mult <= 0.01)
g_aiState.block_trading = true;
string noHedge = ExtractJsonField(section, "disable_hedge");
if(noHedge == "true" || noHedge == "1")
g_aiState.disable_hedge = true;
}
//+------------------------------------------------------------------+
//| Helper: Check High-Impact Economic Calendar News                 |
//+------------------------------------------------------------------+
bool IsHighImpactNewsActive()
{
if(!InpUseNewsFilter || MQLInfoInteger(MQL_TESTER))
return false;
string base = StringSubstr(_Symbol, 0, 3);
string quote = StringSubstr(_Symbol, 3, 3);
datetime now = TimeTradeServer();
MqlCalendarValue values[];
if(CalendarValueHistory(values, now - 1800, now + 1800) > 0)
{
for(int i = 0; i < ArraySize(values); i++)
{
MqlCalendarEvent ev;
MqlCalendarCountry country;
if(CalendarEventById(values[i].event_id, ev) && CalendarCountryById(ev.country_id, country))
{
if(ev.importance == CALENDAR_IMPORTANCE_HIGH && (country.currency == base || country.currency == quote))
return true;
}
}
}
return false;
}
//+------------------------------------------------------------------+
//| Helper: Normalize & Clamp Lot Size                               |
//+------------------------------------------------------------------+
double CalcOrderLots(double mult)
{
double bal = AccountInfoDouble(ACCOUNT_BALANCE);
double scale = InpAutoCompound ? MathMax(0.20, bal / 5000.0) : 1.0;
double rawLot = InpBaseLotPer5k * scale * mult;
double minLot  = symInfo.LotsMin();
double maxLot  = symInfo.LotsMax();
double stepLot = symInfo.LotsStep();
double lots = MathFloor(rawLot / stepLot) * stepLot;
lots = MathMax(minLot, MathMin(maxLot, lots));
return NormalizeDouble(lots, 2);
}
//+------------------------------------------------------------------+
//| Helper: Count Open Positions for This Symbol & Magic             |
//+------------------------------------------------------------------+
int CountBasketPositions(double &netProfit, double &totalLots, int &direction, double &firstOpenPrice, double &firstSL)
{
int count = 0;
netProfit      = 0.0;
totalLots      = 0.0;
direction      = 0;
firstOpenPrice = 0.0;
firstSL        = 0.0;
datetime oldestTime = D'2099.01.01';
for(int i = PositionsTotal() - 1; i >= 0; i--)
{
if(posInfo.SelectByIndex(i))
{
if(posInfo.Symbol() == _Symbol && posInfo.Magic() == InpMagicNumber)
{
count++;
netProfit += posInfo.Profit() + posInfo.Swap() + posInfo.Commission();
totalLots += posInfo.Volume();
direction  = (posInfo.PositionType() == POSITION_TYPE_BUY) ? 1 : -1;
if(posInfo.Time() < oldestTime)
{
oldestTime     = posInfo.Time();
firstOpenPrice = posInfo.PriceOpen();
firstSL        = posInfo.StopLoss();
}
}
}
}
return count;
}
//+------------------------------------------------------------------+
//| Helper: Close All Positions for This Symbol & Magic              |
//+------------------------------------------------------------------+
void CloseBasket(string reason)
{
for(int i = PositionsTotal() - 1; i >= 0; i--)
{
if(posInfo.SelectByIndex(i))
{
if(posInfo.Symbol() == _Symbol && posInfo.Magic() == InpMagicNumber)
{
trade.PositionClose(posInfo.Ticket());
}
}
}
PrintFormat("[%s | v2] Basket Closed (%s)", _Symbol, reason);
}
//+------------------------------------------------------------------+
//| Helper: Render Left-Corner Institutional Quantum HUD             |
//+------------------------------------------------------------------+
void UpdateChartHUD(double spreadPts, double atrM5, int posCount, double basketProfit)
{
if(MQLInfoInteger(MQL_TESTER)) return;
string trendStr = (g_hudH1Trend == 1) ? "BULLISH (+1)" :
(g_hudH1Trend == -1) ? "BEARISH (-1)" : "CALIBRATING";
string biasStr  = (g_aiState.bias_dir == 1) ? "LONG ONLY" :
(g_aiState.bias_dir == -1) ? "SHORT ONLY" : "NEUTRAL (BOTH)";
string gateStr  = g_aiState.block_trading ? "BLOCKED / PAUSED" : "ACTIVE";
string hedgeStr = g_aiState.disable_hedge ? "DISABLED (CHOP)" : "ARMED";
string enginesStr = StringFormat("A:%s | B:%s | C:%s",
InpEnableEngineA ? "ON" : "OFF",
InpEnableEngineB ? "ON" : "OFF",
InpEnableEngineC ? "ON" : "OFF");
string hud = StringFormat(
"=== INSTITUTIONAL QUANTUM AI v9.81-v2 ===\n"
"Pair: %s (M5) | Magic: %I64u\n"
"Bridge: ai_regime_v2.json [%s]\n"
"Engines: %s\n"
"-----------------------------------------\n"
"AI Regime : %s (Lot x%.2f)\n"
"AI Bias   : %s | Hedge: %s\n"
"H1 Trend  : %s | KER: %.2f\n"
"VWAP Z    : %+.2f | OFI: %+.2f\n"
"Spread    : %.1f / %d pts | ATR(M5): %.5f\n"
"-----------------------------------------\n"
"Open Basket: %d pos | Net PnL: $%.2f",
_Symbol, InpMagicNumber, gateStr,
enginesStr,
g_aiState.regime, g_aiState.lot_mult,
biasStr, hedgeStr,
trendStr, g_hudKER,
g_hudVwapZ, g_hudOFI,
spreadPts, InpMaxSpreadPoints, atrM5,
posCount, basketProfit
);
Comment(hud);
}
//+------------------------------------------------------------------+
//| Expert Initialization                                            |
//+------------------------------------------------------------------+
int OnInit()
{
if(!symInfo.Name(_Symbol))
return INIT_FAILED;
trade.SetExpertMagicNumber(InpMagicNumber);
trade.SetDeviationInPoints(25);
trade.SetTypeFilling(ORDER_FILLING_IOC);
hATR_M5 = iATR(_Symbol, PERIOD_M5, 14);
hATR_H1 = iATR(_Symbol, PERIOD_H1, 14);
if(hATR_M5 == INVALID_HANDLE || hATR_H1 == INVALID_HANDLE)
return INIT_FAILED;
g_dayStartEquity = AccountInfoDouble(ACCOUNT_BALANCE);
RefreshAIBrainState();
UpdateChartHUD(0.0, 0.0, 0, 0.0);
PrintFormat("[%s] MyTrader97_AITurbo v9.81-v2 Initialized | Magic=%I64u | Bridge=ai_regime_v2.json", _Symbol, InpMagicNumber);
return INIT_SUCCEEDED;
}
//+------------------------------------------------------------------+
//| Expert Deinitialization                                          |
//+------------------------------------------------------------------+
void OnDeinit(const int reason)
{
if(hATR_M5 != INVALID_HANDLE) IndicatorRelease(hATR_M5);
if(hATR_H1 != INVALID_HANDLE) IndicatorRelease(hATR_H1);
Comment("");
}
//+------------------------------------------------------------------+
//| Expert Tick Function                                             |
//+------------------------------------------------------------------+
void OnTick()
{
if(!symInfo.RefreshRates()) return;
datetime now = TimeTradeServer();
MqlDateTime dt;
TimeToStruct(now, dt);
// Reset daily equity anchor
if(dt.day_of_year != g_lastDayOfYear)
{
g_lastDayOfYear  = dt.day_of_year;
g_dayStartEquity = AccountInfoDouble(ACCOUNT_BALANCE);
}
double atrM5Buf[];
ArraySetAsSeries(atrM5Buf, true);
if(CopyBuffer(hATR_M5, 0, 0, 3, atrM5Buf) < 3) return;
double atrM5 = atrM5Buf[1];
if(atrM5 <= 0.0) return;
double point        = symInfo.Point();
double tickVal      = symInfo.TickValue();
double tickSize     = symInfo.TickSize();
double bid          = symInfo.Bid();
double ask          = symInfo.Ask();
double spreadPoints = (ask - bid) / point;
//--- 1. Manage Existing Basket (Circuit Breaker, Smart Hedge, BE & Kalman Trail)
double basketProfit = 0.0, totalLots = 0.0, leg1Price = 0.0, leg1SL = 0.0;
int basketDir = 0;
int posCount = CountBasketPositions(basketProfit, totalLots, basketDir, leg1Price, leg1SL);
// Refresh Left-Corner Institutional Quantum HUD every 1 second
if(now != g_lastHudTime)
{
g_lastHudTime = now;
UpdateChartHUD(spreadPoints, atrM5, posCount, basketProfit);
}
double balance = AccountInfoDouble(ACCOUNT_BALANCE);
// Pre-Rollover Flatten
if(posCount > 0 && (dt.hour > InpHardCloseHour || (dt.hour == InpHardCloseHour && dt.min >= InpHardCloseMinute)))
{
CloseBasket("Pre-Rollover Session Flat");
return;
}
// Hard Basket Circuit Breaker
if(posCount > 0 && basketProfit <= -(balance * (InpMaxBasketLossPct / 100.0)))
{
CloseBasket("Hard Basket Circuit Breaker");
return;
}
// Daily Drawdown Guard
if((balance - g_dayStartEquity) <= -(g_dayStartEquity * (InpMaxDailyLossPct / 100.0)))
{
if(posCount > 0) CloseBasket("Max Daily Drawdown Limit");
return;
}
if(posCount > 0)
{
// Two-Leg Recovery Basket Target Exit
if(posCount >= 2)
{
double targetPoints = (InpBasketTarget_ATR * atrM5) / tickSize;
double minFloor = (AccountInfoString(ACCOUNT_CURRENCY) == "USC") ? 0.05 : 0.50;
double targetCash   = MathMax(targetPoints * tickVal * totalLots, minFloor);
if(basketProfit >= targetCash)
{
CloseBasket("Smart Hedge Basket Target Reached");
return;
}
}
// Single-Leg Trailing Stop & Break-Even+ Management
else if(posCount == 1)
{
double ofi = CalcOFI(4);
g_hudOFI = ofi;
// Check if 1-Step Smart Recovery Hedge should trigger (only for unhedged Engine A trades with SL==0)
if(InpEnableSmartHedge && !g_aiState.disable_hedge && leg1SL == 0.0)
{
double adverseMove = (basketDir == 1) ? (leg1Price - bid) : (ask - leg1Price);
if(adverseMove >= InpHedgeTrigger_ATR * atrM5)
{
bool ofiConfirm = (basketDir == 1 && ofi >= InpOFI_MinImpulse) || (basketDir == -1 && ofi <= -InpOFI_MinImpulse);
if(ofiConfirm && !IsHighImpactNewsActive() && !g_aiState.block_trading)
{
double hedgeLots = CalcOrderLots(g_aiState.lot_mult * InpHedgeLotMultiplier);
// Remove Leg 1 TP so basket exits cleanly together
for(int p = PositionsTotal() - 1; p >= 0; p--)
{
if(posInfo.SelectByIndex(p) && posInfo.Symbol() == _Symbol && posInfo.Magic() == InpMagicNumber)
trade.PositionModify(posInfo.Ticket(), posInfo.StopLoss(), 0.0);
}
if(basketDir == 1)
trade.Buy(hedgeLots, _Symbol, ask, 0.0, 0.0, "MT97v2_Hedge_Buy");
else
trade.Sell(hedgeLots, _Symbol, bid, 0.0, 0.0, "MT97v2_Hedge_Sell");
g_lastEntryTime = now;
return;
}
}
}
// Break-Even+ & ATR Trailing Stop
for(int i = PositionsTotal() - 1; i >= 0; i--)
{
if(posInfo.SelectByIndex(i) && posInfo.Symbol() == _Symbol && posInfo.Magic() == InpMagicNumber)
{
double openP = posInfo.PriceOpen();
double curSL = posInfo.StopLoss();
double curTP = posInfo.TakeProfit();
int digits   = (int)symInfo.Digits();
if(posInfo.PositionType() == POSITION_TYPE_BUY)
{
double profitDist = bid - openP;
double newSL = curSL;
if(profitDist >= InpBreakEven_ATR * atrM5)
{
double beLevel = NormalizeDouble(openP + 30 * point, digits);
if(curSL < beLevel) newSL = beLevel;
}
if(profitDist >= (InpBreakEven_ATR + 0.35) * atrM5)
{
double trailLevel = NormalizeDouble(bid - InpTrailStep_ATR * atrM5, digits);
if(trailLevel > newSL) newSL = trailLevel;
}
if(newSL > curSL + point)
trade.PositionModify(posInfo.Ticket(), newSL, curTP);
}
else
{
double profitDist = openP - ask;
double newSL = curSL;
if(profitDist >= InpBreakEven_ATR * atrM5)
{
double beLevel = NormalizeDouble(openP - 30 * point, digits);
if(curSL == 0.0 || curSL > beLevel) newSL = beLevel;
}
if(profitDist >= (InpBreakEven_ATR + 0.35) * atrM5)
{
double trailLevel = NormalizeDouble(ask + InpTrailStep_ATR * atrM5, digits);
if(newSL == 0.0 || trailLevel < newSL) newSL = trailLevel;
}
if(newSL > 0.0 && (curSL == 0.0 || newSL < curSL - point))
trade.PositionModify(posInfo.Ticket(), newSL, curTP);
}
}
}
}
return; // Do not stack new independent entries while a basket is active
}
//--- 2. Evaluate New Entry Only on New M5 Bar
datetime curBarTime = iTime(_Symbol, PERIOD_M5, 0);
if(curBarTime == g_lastBarTime) return;
g_lastBarTime = curBarTime;
RefreshAIBrainState();
//--- 3. Compute Quantum DSP & Market Structure Signals (also updates HUD metrics)
double closeH1[];
ArraySetAsSeries(closeH1, true);
int h1Copied = CopyClose(_Symbol, PERIOD_H1, 0, MathMax(120, InpH1_SuperSmoothPeriod * 3), closeH1);
if(h1Copied < 60) return;
double ssH1_now  = CalcSuperSmoother(closeH1, h1Copied, InpH1_SuperSmoothPeriod);
double closeH1_prev[];
ArrayResize(closeH1_prev, h1Copied - 1);
ArrayCopy(closeH1_prev, closeH1, 0, 1, h1Copied - 1);
double ssH1_prev = CalcSuperSmoother(closeH1_prev, h1Copied - 1, InpH1_SuperSmoothPeriod);
int h1Trend = (ssH1_now > ssH1_prev) ? 1 : -1;
MqlRates m5[];
ArraySetAsSeries(m5, true);
int m5Copied = CopyRates(_Symbol, PERIOD_M5, 0, 100, m5);
if(m5Copied < 60) return;
double closeM5[];
ArrayResize(closeM5, m5Copied);
for(int i = 0; i < m5Copied; i++) closeM5[i] = m5[i].close;
double ssM5_now = CalcSuperSmoother(closeM5, m5Copied, InpM5_SuperSmoothPeriod);
double kPrice = 0.0, kVel = 0.0;
CalcKalman(closeM5, m5Copied, InpKalmanGain, kPrice, kVel);
double ker     = CalcKER(closeM5, InpKER_Period);
double hilbert = CalcHilbertPhase(closeM5, m5Copied);
double vwapZ   = CalcSessionVWAPZScore(96);
double ofi     = CalcOFI(4);
// Update cached HUD metrics & refresh HUD immediately on bar close
g_hudH1Trend = h1Trend;
g_hudKER     = ker;
g_hudVwapZ   = vwapZ;
g_hudOFI     = ofi;
UpdateChartHUD(spreadPoints, atrM5, posCount, basketProfit);
// Session, Cooldown, News & AI Kill-Switch Gates
if(dt.hour < InpTradeStartHour || dt.hour >= InpTradeEndHour) return;
if((now - g_lastEntryTime) < InpCooldownSeconds) return;
if(g_aiState.block_trading || g_aiState.lot_mult <= 0.01) return;
if(IsHighImpactNewsActive()) return;
// Dual Spread Gate (Hard Points + ATR Ratio)
double spreadPrice = ask - bid;
if(spreadPoints > InpMaxSpreadPoints || spreadPrice > (atrM5 * InpMaxSpread_ATR_Ratio))
return;
int signalDir   = 0;
string entryTag = "";
bool useHardSL  = false;
//--- ENGINE A: Quantum DSP Pullback + VWAP Z-Score + OFI
if(InpEnableEngineA && ker >= InpKER_MinChop && ker <= InpKER_MaxBreakout)
{
if(h1Trend == 1 && kVel > 0.0 && closeM5[1] >= ssM5_now && vwapZ <= -InpVWAP_EntryZScore && hilbert >= InpHilbert_Trigger && ofi >= InpOFI_MinImpulse)
{
signalDir = 1;
entryTag  = "MT97v2_DSP_Buy";
useHardSL = false;
}
else if(h1Trend == -1 && kVel < 0.0 && closeM5[1] <= ssM5_now && vwapZ >= InpVWAP_EntryZScore && hilbert <= -InpHilbert_Trigger && ofi <= -InpOFI_MinImpulse)
{
signalDir = -1;
entryTag  = "MT97v2_DSP_Sell";
useHardSL = false;
}
}
//--- ENGINE B: Momentum Impulse Breakout + 3-Bar Fair Value Gap (FVG)
if(signalDir == 0 && InpEnableEngineB && ker >= InpBreakout_MinKER)
{
double highMax = m5[2].high, lowMin = m5[2].low;
for(int b = 2; b < 2 + InpBreakout_Lookback && b < m5Copied; b++)
{
if(m5[b].high > highMax) highMax = m5[b].high;
if(m5[b].low  < lowMin)  lowMin  = m5[b].low;
}
double bullFVG = m5[1].low - m5[3].high;
double bearFVG = m5[3].low - m5[1].high;
if(h1Trend == 1 && m5[1].close > highMax && bullFVG >= (atrM5 * InpFVG_MinGap_ATR) && ofi >= InpOFI_MinImpulse)
{
signalDir = 1;
entryTag  = "MT97v2_FVG_Buy";
useHardSL = true;
}
else if(h1Trend == -1 && m5[1].close < lowMin && bearFVG >= (atrM5 * InpFVG_MinGap_ATR) && ofi <= -InpOFI_MinImpulse)
{
signalDir = -1;
entryTag  = "MT97v2_FVG_Sell";
useHardSL = true;
}
}
//--- ENGINE C: Asian Range Liquidity Sweep (London Open Stop-Hunt)
if(signalDir == 0 && InpEnableEngineC && dt.hour >= InpAsianEndHour && dt.hour < InpSweepEndHour)
{
double asianHigh = -1.0, asianLow = 9999999.0;
int asianBars = 0;
for(int k = 2; k < m5Copied; k++)
{
MqlDateTime dtk;
TimeToStruct(m5[k].time, dtk);
if(dtk.day_of_year == dt.day_of_year && dtk.hour >= InpAsianStartHour && dtk.hour < InpAsianEndHour)
{
if(m5[k].high > asianHigh) asianHigh = m5[k].high;
if(m5[k].low  < asianLow)  asianLow  = m5[k].low;
asianBars++;
}
}
if(asianBars >= 12 && asianHigh > asianLow)
{
double lowerWick = MathMin(m5[1].open, m5[1].close) - m5[1].low;
double upperWick = m5[1].high - MathMax(m5[1].open, m5[1].close);
// Bullish Sweep: swept below Asian Low and closed back inside with strong rejection wick
if(m5[1].low < asianLow && m5[1].close > asianLow && lowerWick >= (atrM5 * InpSweepMinWick_ATR) && ofi >= InpOFI_MinImpulse)
{
signalDir = 1;
entryTag  = "MT97v2_Sweep_Buy";
useHardSL = true;
}
// Bearish Sweep: swept above Asian High and closed back inside with strong rejection wick
else if(m5[1].high > asianHigh && m5[1].close < asianHigh && upperWick >= (atrM5 * InpSweepMinWick_ATR) && ofi <= -InpOFI_MinImpulse)
{
signalDir = -1;
entryTag  = "MT97v2_Sweep_Sell";
useHardSL = true;
}
}
}
//--- 4. Enforce AI Brain Directional Bias Gate
if(signalDir == 0) return;
if(g_aiState.bias_dir != 0 && signalDir != g_aiState.bias_dir)
return;
//--- 5. Execute Order
double lots   = CalcOrderLots(g_aiState.lot_mult);
int    digits = (int)symInfo.Digits();
double tpDist = InpScalpTP_ATR_Mult * atrM5;
double slDist = InpInitialSL_ATR * atrM5;
if(signalDir == 1)
{
double tp = NormalizeDouble(ask + tpDist, digits);
double sl = useHardSL ? NormalizeDouble(ask - slDist, digits) : 0.0;
if(trade.Buy(lots, _Symbol, ask, sl, tp, entryTag))
g_lastEntryTime = now;
}
else if(signalDir == -1)
{
double tp = NormalizeDouble(bid - tpDist, digits);
double sl = useHardSL ? NormalizeDouble(bid + slDist, digits) : 0.0;
if(trade.Sell(lots, _Symbol, bid, sl, tp, entryTag))
g_lastEntryTime = now;
}
}
//+------------------------------------------------------------------+