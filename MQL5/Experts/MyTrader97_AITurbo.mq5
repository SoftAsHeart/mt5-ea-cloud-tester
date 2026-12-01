//+------------------------------------------------------------------+
//|                                          MyTrader97_AITurbo.mq5 |
//|   Real-Time AI Institutional Trader + Multi-Engine Quantum DSP   |
//|   Engine A: SuperSmoother + Kalman + Hilbert + VWAP Pullback     |
//|   Engine B: Impulse Breakout + 3-Bar Fair Value Gap (FVG)        |
//|   Engine C: Asian Range Liquidity Sweep (London Open Stop-Hunt)  |
//|   Live JSON Bridge (ai_regime.json) + ATR-Normalized Spread Cap  |
//|   Version 9.80 - 7-Market Multi-Asset Edition (incl. XAUUSD)     |
//+------------------------------------------------------------------+
#property copyright "My Trader 9.8 AI Institutional Quantum"
#property version   "9.80"
#property strict

#include <Trade\Trade.mqh>
#include <Trade\PositionInfo.mqh>
#include <Trade\SymbolInfo.mqh>

CTrade         trade;
CPositionInfo  posInfo;
CSymbolInfo    symInfo;

//--- 1. Auto-Compounding, Account Protection & Dynamic Spread Guard
input group "=== 1. Auto-Compounding & Risk Guardrails ==="
input double   InpBaseLotPer5k         = 0.35;     // Base Lots per 5,000 Account Units (USD or USC)
input bool     InpAutoCompound         = true;     // Scale Lots Proportionally as Balance Grows
input double   InpMaxBasketLossPct     = 3.00;     // Hard Basket Stop-Loss per Symbol (% Balance)
input double   InpMaxDailyLossPct      = 10.00;    // Account-Wide Daily Equity Kill-Switch (%)
input int      InpMaxSpreadPoints      = 25;       // Max Spread Points (Forex fallback)
input double   InpMaxSpread_ATR_Ratio  = 0.16;     // Max Spread as Fraction of M5 ATR (Gold/Volatile)
input ulong    InpMagicNumber          = 20260971; // Unique Magic Number per Chart

//--- 2. Zero-Latency Kalman & SuperSmoother DSP Filters
input group "=== 2. Zero-Latency DSP Trend & Regime ==="
input int      InpH1_SuperSmoothPeriod = 40;       // H1 2-Pole SuperSmoother Macro Trend
input int      InpM5_SuperSmoothPeriod = 18;       // M5 2-Pole SuperSmoother Micro Trend
input double   InpKalmanGain           = 0.55;     // Kalman Filter Gain (0.25 - 0.65)
input int      InpKER_Period           = 8;        // Kaufman Fractal Efficiency Lookback
input double   InpKER_MinChop          = 0.24;     // Min KER (Skip Dead Chop)
input double   InpKER_MaxBreakout      = 0.90;     // Max KER Ceiling (Unlocked for Trends)

//--- 3. Engine A: Leading Hilbert + VWAP Z-Score + Trailing
input group "=== 3. Engine A: Hilbert + VWAP Pullback & Trailing ==="
input bool     InpEnableEngineA        = true;     // Enable Engine A (VWAP + Hilbert Pullback)
input double   InpHilbert_Trigger      = 0.15;     // Hilbert LeadSine Extremity
input double   InpVWAP_EntryZScore     = 0.90;     // VWAP Pullback Z-Score Trigger
input double   InpOFI_MinImpulse       = 0.08;     // Min Order-Flow Imbalance Confirmation
input double   InpScalpTP_ATR_Mult     = 3.55;     // Base Take-Profit Multiplier (x M5 ATR)
input double   InpBreakEven_ATR        = 0.45;     // Base Break-Even+ Lock Trigger (x M5 ATR)
input double   InpTrailStep_ATR        = 0.30;     // Base Kalman Trailing Distance (x M5 ATR)
input int      InpCooldownSeconds      = 60;       // Cooldown Between Cycles (60s)

//--- 4. Engine B & C: Impulse FVG Breakout & Asian Liquidity Sweep
input group "=== 4. Engine B (FVG Breakout) & Engine C (Asian Sweep) ==="
input bool     InpEnableEngineB        = true;     // Enable Engine B (Impulse Breakout + FVG)
input double   InpBreakout_MinKER      = 0.58;     // Min M5 KER to Arm Trend Breakout Engine
input int      InpBreakout_Lookback    = 12;       // Swing High/Low Lookback Bars (M5)
input bool     InpEnableEngineC        = true;     // Enable Engine C (Asian Range Liquidity Sweep)
input int      InpAsianStartHour       = 0;        // Asian Range Start Hour (Server Time)
input int      InpAsianEndHour         = 6;        // Asian Range End Hour (Server Time)
input int      InpSweepEndHour         = 11;       // London Sweep Cutoff Hour (Server Time)
input double   InpSweepMinWick_ATR     = 0.35;     // Min Sweep Penetration Beyond Range (x ATR)

//--- 5. Smart 1-Step OFI-Gated Recovery Hedge
input group "=== 5. Smart OFI-Gated 1-Step Hedge ==="
input bool     InpEnableSmartHedge     = true;     // Allow Max 1 OFI-Confirmed Counter-Hedge
input double   InpHedgeTrigger_ATR     = 3.20;     // Base Adverse Move to Arm Hedge (x M5 ATR)
input double   InpHedgeLotMultiplier   = 1.75;     // Hedge Lot Multiplier (1.75x Leg 1)
input double   InpBasketTarget_ATR     = 0.45;     // Net Basket Profit Target (x M5 ATR)

//--- 6. Session Window, Native News Shield & AI JSON Bridge
input group "=== 6. Session, News Shield & AI Brain Bridge ==="
input int      InpTradeStartHour       = 1;        // Active Session Start Hour (Includes Tokyo)
input int      InpTradeEndHour         = 20;       // Active Session Cutoff Hour
input int      InpHardCloseHour        = 20;       // Pre-Rollover / HMR Flat Hour
input int      InpHardCloseMinute      = 30;       // Pre-Rollover / HMR Flat Minute
input bool     InpUseNewsFilter        = true;     // Pause New Entries Near Red-Folder News
input int      InpNewsBufferMins       = 30;       // Minutes Before/After High-Impact News
input bool     InpUseAIBrain           = true;     // Enable Live Python + Gemini AI Bridge
input string   InpAIFileName           = "ai_regime.json"; // Shared JSON File in MQL5\Files
input int      InpAIStaleSeconds       = 300;      // Fallback to Safe Mode if AI File > 300s Old
input bool     InpEnableTelegram       = false;    // Optional Telegram Alerts
input string   InpTelegramToken        = "";       // Telegram Bot Token
input string   InpTelegramChatID       = "";       // Telegram Chat ID

//--- AI State Structure (Updated Live from ai_regime.json)
struct AIRegimeState
{
   bool     valid;
   datetime updated_ts;
   bool     global_halt;
   string   bias;          // "BOTH", "BUY_ONLY", "SELL_ONLY", "BLOCK"
   string   regime;        // "TREND_RUNNER", "MEAN_REVERT", "WHIPSAW_CHOP", "NORMAL"
   double   risk_mult;     // 0.0 to 1.5 dynamic lot multiplier
   double   tp_mult;       // Override TP ATR mult (0 = use preset)
   double   hedge_mult;    // Override Hedge ATR mult (0 = use preset)
   bool     disable_hedge; // True in choppy markets to prevent martingale-style whipsaws
   string   exit_action;   // "HOLD", "TIGHTEN_TRAIL", "SCRATCH_EXIT", "EMERGENCY_FLAT"
   string   reason;
};

//--- Handles & Global State
int           hATR_M5            = INVALID_HANDLE;
datetime      g_CurrentDay       = 0;
double        g_DayStartBal      = 0.0;
datetime      g_LastCycleClose   = 0;
datetime      g_LastBarTime      = 0;
datetime      g_LastAIRead       = 0;
bool          g_BELockedNotified = false;
AIRegimeState g_AI;

//+------------------------------------------------------------------+
//| Lightweight JSON Parser for MQL5\Files\ai_regime.json            |
//+------------------------------------------------------------------+
string ExtractJsonBlock(const string &json, const string &key)
{
   string search = "\"" + key + "\"";
   int pos = StringFind(json, search);
   if(pos < 0) return("");

   int braceStart = StringFind(json, "{", pos);
   if(braceStart < 0) return("");

   int depth = 0;
   int len = StringLen(json);
   for(int i = braceStart; i < len; i++)
   {
      ushort ch = StringGetCharacter(json, i);
      if(ch == '{') depth++;
      else if(ch == '}')
      {
         depth--;
         if(depth == 0)
            return(StringSubstr(json, braceStart, i - braceStart + 1));
      }
   }
   return("");
}

string ExtractJsonString(const string &block, const string &key, string defVal)
{
   string search = "\"" + key + "\"";
   int pos = StringFind(block, search);
   if(pos < 0) return(defVal);

   int colon = StringFind(block, ":", pos + StringLen(search));
   if(colon < 0) return(defVal);

   int q1 = StringFind(block, "\"", colon + 1);
   if(q1 < 0) return(defVal);

   int q2 = StringFind(block, "\"", q1 + 1);
   if(q2 < 0) return(defVal);

   return(StringSubstr(block, q1 + 1, q2 - q1 - 1));
}

double ExtractJsonDouble(const string &block, const string &key, double defVal)
{
   string search = "\"" + key + "\"";
   int pos = StringFind(block, search);
   if(pos < 0) return(defVal);

   int colon = StringFind(block, ":", pos + StringLen(search));
   if(colon < 0) return(defVal);

   int start = colon + 1;
   int len = StringLen(block);
   while(start < len)
   {
      ushort c = StringGetCharacter(block, start);
      if(c != ' ' && c != '\t' && c != '\r' && c != '\n') break;
      start++;
   }

   int end = start;
   while(end < len)
   {
      ushort c = StringGetCharacter(block, end);
      if((c >= '0' && c <= '9') || c == '.' || c == '-' || c == '+')
         end++;
      else
         break;
   }
   if(end <= start) return(defVal);
   return(StringToDouble(StringSubstr(block, start, end - start)));
}

bool ExtractJsonBool(const string &block, const string &key, bool defVal)
{
   string search = "\"" + key + "\"";
   int pos = StringFind(block, search);
   if(pos < 0) return(defVal);

   int colon = StringFind(block, ":", pos + StringLen(search));
   if(colon < 0) return(defVal);

   string tail = StringSubstr(block, colon + 1, 12);
   if(StringFind(tail, "true") >= 0) return(true);
   if(StringFind(tail, "false") >= 0) return(false);
   return(defVal);
}

void ResetAIDefaults()
{
   g_AI.valid         = false;
   g_AI.updated_ts    = 0;
   g_AI.global_halt   = false;
   g_AI.bias          = "BOTH";
   g_AI.regime        = "NORMAL";
   g_AI.risk_mult     = 1.0;
   g_AI.tp_mult       = 0.0;
   g_AI.hedge_mult    = 0.0;
   g_AI.disable_hedge = false;
   g_AI.exit_action   = "HOLD";
   g_AI.reason        = "Standalone Multi-Engine DSP";
}

string CleanSymbolKey(string sym)
{
   string s = sym;
   StringToUpper(s);
   int len = StringLen(s);
   if(len > 6)
   {
      string tail = StringSubstr(s, len - 1, 1);
if(tail == "M" || tail == "C" || tail == "." || tail == "#")
s = StringSubstr(s, 0, len - 1);
}
return(s);
}
void RefreshAIBrainState()
{
if(!InpUseAIBrain || MQLInfoInteger(MQL_TESTER))
{
ResetAIDefaults();
return;
}
if(TimeCurrent() - g_LastAIRead < 2) return;
g_LastAIRead = TimeCurrent();
if(!FileIsExist(InpAIFileName))
{
ResetAIDefaults();
return;
}
int handle = FileOpen(InpAIFileName, FILE_READ | FILE_TXT | FILE_ANSI | FILE_SHARE_READ | FILE_SHARE_WRITE);
if(handle == INVALID_HANDLE) return;
string content = "";
while(!FileIsEnding(handle))
content += FileReadString(handle) + "\n";
FileClose(handle);
if(StringLen(content) < 20) return;
long unixTs = (long)ExtractJsonDouble(content, "unix_timestamp", 0.0);
if(unixTs > 0 && (TimeGMT() - (datetime)unixTs) > InpAIStaleSeconds)
{
ResetAIDefaults();
g_AI.reason = "AI Bridge Stale (>300s) - Fallback Safe Mode";
return;
}
g_AI.valid       = true;
g_AI.updated_ts  = (datetime)unixTs;
g_AI.global_halt = ExtractJsonBool(content, "global_halt", false);
string symKey   = CleanSymbolKey(_Symbol);
string symBlock = ExtractJsonBlock(content, symKey);
if(StringLen(symBlock) < 10)
symBlock = ExtractJsonBlock(content, _Symbol);
if(StringLen(symBlock) >= 10)
{
g_AI.bias          = ExtractJsonString(symBlock, "bias", "BOTH");
g_AI.regime        = ExtractJsonString(symBlock, "regime", "NORMAL");
g_AI.risk_mult     = MathMax(0.0, MathMin(1.5, ExtractJsonDouble(symBlock, "risk_mult", 1.0)));
g_AI.tp_mult       = ExtractJsonDouble(symBlock, "tp_mult", 0.0);
g_AI.hedge_mult    = ExtractJsonDouble(symBlock, "hedge_mult", 0.0);
g_AI.disable_hedge = ExtractJsonBool(symBlock, "disable_hedge", false);
g_AI.exit_action   = ExtractJsonString(symBlock, "exit_action", "HOLD");
g_AI.reason        = ExtractJsonString(symBlock, "reason", "AI Active");
}
}
//+------------------------------------------------------------------+
//| Native MQL5 Economic Calendar Red-Folder News Filter             |
//+------------------------------------------------------------------+
bool IsHighImpactNewsActive()
{
if(!InpUseNewsFilter || MQLInfoInteger(MQL_TESTER)) return(false);
string baseCcy  = SymbolInfoString(_Symbol, SYMBOL_CURRENCY_BASE);
string quoteCcy = SymbolInfoString(_Symbol, SYMBOL_CURRENCY_PROFIT);
if(StringFind(CleanSymbolKey(_Symbol), "XAU") >= 0)
{
baseCcy  = "USD";
quoteCcy = "USD";
}
datetime now      = TimeCurrent();
datetime fromTime = now - InpNewsBufferMins * 60;
datetime toTime   = now + InpNewsBufferMins * 60;
MqlCalendarValue values[];
if(CalendarValueHistory(values, fromTime, toTime) <= 0) return(false);
for(int i = 0; i < ArraySize(values); i++)
{
MqlCalendarEvent ev;
MqlCalendarCountry country;
if(CalendarEventById(values[i].event_id, ev) && CalendarCountryById(ev.country_id, country))
{
if(ev.importance == CALENDAR_IMPORTANCE_HIGH)
{
if(country.currency == baseCcy || country.currency == quoteCcy)
return(true);
}
}
}
return(false);
}
//+------------------------------------------------------------------+
//| Optional Telegram Notification                                   |
//+------------------------------------------------------------------+
void SendTelegramAlert(string msg)
{
if(!InpEnableTelegram || MQLInfoInteger(MQL_TESTER)) return;
if(StringLen(InpTelegramToken) < 10 || StringLen(InpTelegramChatID) < 2) return;
string url = "telegram.org" + InpTelegramToken + "/sendMessage";
string payload = "chat_id=" + InpTelegramChatID + "&parse_mode=HTML&text=" + UrlEncode(msg);
char post[], result[];
string headers = "Content-Type: application/x-www-form-urlencoded\r\n";
string resHeaders;
StringToCharArray(payload, post, 0, StringLen(payload));
WebRequest("POST", url, headers, 3000, post, result, resHeaders);
}
string UrlEncode(string text)
{
string out = "";
for(int i = 0; i < StringLen(text); i++)
{
ushort ch = StringGetCharacter(text, i);
if((ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9') ||
ch == '-' || ch == '_' || ch == '.' || ch == '~')
out += ShortToString(ch);
else if(ch == ' ')
out += "%20";
else if(ch == '\n')
out += "%0A";
else
out += StringFormat("%%%02X", ch);
}
return(out);
}
//+------------------------------------------------------------------+
//| DSP 1: Ehlers 2-Pole Butterworth SuperSmoother (Zero-Alias)      |
//+------------------------------------------------------------------+
double CalcSuperSmoother(ENUM_TIMEFRAMES tf, int period, int shift)
{
int bars = period * 4 + shift + 5;
double close[];
ArraySetAsSeries(close, true);
if(CopyClose(_Symbol, tf, 0, bars, close) < bars) return(EMPTY_VALUE);
double a1 = MathExp(-1.414 * M_PI / period);
double b1 = 2.0 * a1 * MathCos(1.414 * M_PI / period);
double c2 = b1;
double c3 = -a1 * a1;
double c1 = 1.0 - c2 - c3;
double filt[];
ArrayResize(filt, bars);
filt[bars - 1] = close[bars - 1];
filt[bars - 2] = close[bars - 2];
for(int i = bars - 3; i >= shift; i--)
filt[i] = c1 * 0.5 * (close[i] + close[i + 1]) + c2 * filt[i + 1] + c3 * filt[i + 2];
return(filt[shift]);
}
//+------------------------------------------------------------------+
//| DSP 2: 1D Kalman Filter (Position + Velocity State Estimator)    |
//+------------------------------------------------------------------+
bool CalcKalmanState(ENUM_TIMEFRAMES tf, double gain, double &estPrice, double &velocity)
{
int bars = 60;
double close[];
ArraySetAsSeries(close, true);
if(CopyClose(_Symbol, tf, 0, bars, close) < bars) return(false);
double x = close[bars - 1];
double v = 0.0;
double beta = gain * gain * 0.5;
for(int i = bars - 2; i >= 1; i--)
{
double xPred = x + v;
double err   = close[i] - xPred;
x = xPred + gain * err;
v = v + beta * err;
}
estPrice = x;
velocity = v;
return(true);
}
//+------------------------------------------------------------------+
//| DSP 3: Ehlers Hilbert Transform Leading SineWave                 |
//+------------------------------------------------------------------+
bool CalcHilbertLeadSine(ENUM_TIMEFRAMES tf, double &sine1, double &lead1, double &sine2, double &lead2)
{
int bars = 50;
double high[], low[];
ArraySetAsSeries(high, true);
ArraySetAsSeries(low, true);
if(CopyHigh(_Symbol, tf, 0, bars, high) < bars) return(false);
if(CopyLow(_Symbol, tf, 0, bars, low) < bars) return(false);
double smooth[], detrender[], i1[], q1[];
ArrayResize(smooth, bars);
ArrayResize(detrender, bars);
ArrayResize(i1, bars);
ArrayResize(q1, bars);
ArrayInitialize(smooth, 0.0);
ArrayInitialize(detrender, 0.0);
ArrayInitialize(i1, 0.0);
ArrayInitialize(q1, 0.0);
for(int i = bars - 7; i >= 1; i--)
{
double p0 = 0.5 * (high[i] + low[i]);
double p1 = 0.5 * (high[i + 1] + low[i + 1]);
double p2 = 0.5 * (high[i + 2] + low[i + 2]);
double p3 = 0.5 * (high[i + 3] + low[i + 3]);
smooth[i]    = (4.0 * p0 + 3.0 * p1 + 2.0 * p2 + p3) / 10.0;
detrender[i] = 0.0962 * smooth[i] + 0.5769 * smooth[i + 2] - 0.5769 * smooth[i + 4] - 0.0962 * smooth[i + 6];
q1[i]        = 0.0962 * detrender[i] + 0.5769 * detrender[i + 2] - 0.5769 * detrender[i + 4] - 0.0962 * detrender[i + 6];
i1[i]        = detrender[i + 3];
}
double phase1 = (MathAbs(i1[1]) > 1e-10) ? MathArctan(q1[1] / i1[1]) : 0.0;
double phase2 = (MathAbs(i1[2]) > 1e-10) ? MathArctan(q1[2] / i1[2]) : 0.0;
sine1 = MathSin(phase1);
lead1 = MathSin(phase1 + M_PI / 4.0);
sine2 = MathSin(phase2);
lead2 = MathSin(phase2 + M_PI / 4.0);
return(true);
}
//+------------------------------------------------------------------+
//| DSP 4: Kaufman Fractal Efficiency Ratio (KER)                    |
//+------------------------------------------------------------------+
double CalcKER(ENUM_TIMEFRAMES tf, int period)
{
double close[];
ArraySetAsSeries(close, true);
if(CopyClose(_Symbol, tf, 1, period + 1, close) < period + 1) return(0.0);
double netMove = MathAbs(close[0] - close[period]);
double sumVol  = 0.0;
for(int i = 0; i < period; i++)
sumVol += MathAbs(close[i] - close[i + 1]);
return((sumVol > 1e-10) ? (netMove / sumVol) : 0.0);
}
//+------------------------------------------------------------------+
//| DSP 5: Session VWAP + Z-Score Band + Order-Flow Imbalance (OFI)  |
//+------------------------------------------------------------------+
bool CalcVWAPandOFI(datetime dayStart, double &vwap, double &zScore, double &ofiNorm)
{
int bars = iBarShift(_Symbol, PERIOD_M5, dayStart, false);
if(bars < 2) return(false);
int count = bars + 1;
double high[], low[], close[];
long vol[];
ArraySetAsSeries(high, true);
ArraySetAsSeries(low, true);
ArraySetAsSeries(close, true);
ArraySetAsSeries(vol, true);
if(CopyHigh(_Symbol, PERIOD_M5, 1, count, high) < count) return(false);
if(CopyLow(_Symbol, PERIOD_M5, 1, count, low) < count) return(false);
if(CopyClose(_Symbol, PERIOD_M5, 1, count, close) < count) return(false);
if(CopyTickVolume(_Symbol, PERIOD_M5, 1, count, vol) < count) return(false);
double sumPV = 0.0, sumPV2 = 0.0, sumV = 0.0;
for(int i = 0; i < count; i++)
{
double tp = (high[i] + low[i] + close[i]) / 3.0;
double v  = (double)MathMax(vol[i], 1);
sumPV  += tp * v;
sumPV2 += tp * tp * v;
sumV   += v;
}
if(sumV <= 0.0) return(false);
vwap = sumPV / sumV;
double variance = MathMax((sumPV2 / sumV) - (vwap * vwap), 1e-12);
double stdDev   = MathSqrt(variance);
zScore = (close[0] - vwap) / stdDev;
double ofiSum = 0.0, volSum = 0.0;
int ofiBars = MathMin(3, count);
for(int i = 0; i < ofiBars; i++)
{
double rng = MathMax(high[i] - low[i], symInfo.Point());
double pressure = ((close[i] - low[i]) - (high[i] - close[i])) / rng;
double v = (double)MathMax(vol[i], 1);
ofiSum += pressure * v;
volSum += v;
}
ofiNorm = (volSum > 0.0) ? (ofiSum / volSum) : 0.0;
return(true);
}
//+------------------------------------------------------------------+
//| ENGINE B HELPER: Impulse Swing Breakout + 3-Bar Fair Value Gap   |
//+------------------------------------------------------------------+
int CheckImpulseFVGBreakout(int lookback, double atr1)
{
int needed = lookback + 5;
double high[], low[], close[];
ArraySetAsSeries(high, true);
ArraySetAsSeries(low, true);
ArraySetAsSeries(close, true);
if(CopyHigh(_Symbol, PERIOD_M5, 1, needed, high) < needed) return(0);
if(CopyLow(_Symbol, PERIOD_M5, 1, needed, low) < needed) return(0);
if(CopyClose(_Symbol, PERIOD_M5, 1, needed, close) < needed) return(0);
// Prior swing high/low excluding the last 2 breakout candles
double prevSwingHigh = high[2];
double prevSwingLow  = low[2];
for(int i = 3; i < lookback + 2; i++)
{
if(high[i] > prevSwingHigh) prevSwingHigh = high[i];
if(low[i]  < prevSwingLow)  prevSwingLow  = low[i];
}
// Bullish FVG: Low of bar[0] (shift 1) > High of bar[2] (shift 3) + breakout above swing high
bool bullFVG = (low[0] - high[2]) >= (atr1 * 0.12);
if(bullFVG && close[0] > prevSwingHigh && close[1] > close[2])
return(1);
// Bearish FVG: High of bar[0] (shift 1) < Low of bar[2] (shift 3) + breakdown below swing low
bool bearFVG = (low[2] - high[0]) >= (atr1 * 0.12);
if(bearFVG && close[0] < prevSwingLow && close[1] < close[2])
return(-1);
return(0);
}
//+------------------------------------------------------------------+
//| ENGINE C HELPER: Asian Range Liquidity Sweep (Stop-Hunt Reversal)|
//+------------------------------------------------------------------+
int CheckAsianLiquiditySweep(datetime dayStart, int currentHour, double atr1)
{
if(currentHour < InpAsianEndHour || currentHour >= InpSweepEndHour)
return(0);
datetime asianStart = dayStart + InpAsianStartHour * 3600;
datetime asianEnd   = dayStart + InpAsianEndHour * 3600;
int barStart = iBarShift(_Symbol, PERIOD_M5, asianStart, false);
int barEnd   = iBarShift(_Symbol, PERIOD_M5, asianEnd, false);
if(barStart <= barEnd || barEnd < 2) return(0);
int count = barStart - barEnd + 1;
double high[], low[];
ArraySetAsSeries(high, true);
ArraySetAsSeries(low, true);
if(CopyHigh(_Symbol, PERIOD_M5, barEnd, count, high) < count) return(0);
if(CopyLow(_Symbol, PERIOD_M5, barEnd, count, low) < count) return(0);
double asianHigh = high[ArrayMaximum(high)];
double asianLow  = low[ArrayMinimum(low)];
if((asianHigh - asianLow) < atr1 * 1.2) return(0); // Avoid dead micro-ranges
double h1 = iHigh(_Symbol, PERIOD_M5, 1);
double l1 = iLow(_Symbol, PERIOD_M5, 1);
double c1 = iClose(_Symbol, PERIOD_M5, 1);
double minPen = atr1 * InpSweepMinWick_ATR;
// Bearish Sweep: Wick swept above Asian High by >= minPen, but closed back below Asian High
if((h1 - asianHigh) >= minPen && c1 < asianHigh)
return(-1);
// Bullish Sweep: Wick swept below Asian Low by >= minPen, but closed back above Asian Low
if((asianLow - l1) >= minPen && c1 > asianLow)
return(1);
return(0);
}
double GetATR(int shift)
{
double buf[];
ArraySetAsSeries(buf, true);
if(CopyBuffer(hATR_M5, 0, shift, 1, buf) <= 0) return(EMPTY_VALUE);
return(buf[0]);
}
bool IsSpreadAcceptable(double atr1)
{
double spreadPrice = symInfo.Ask() - symInfo.Bid();
long   spreadPts   = SymbolInfoInteger(_Symbol, SYMBOL_SPREAD);
if(spreadPts <= InpMaxSpreadPoints) return(true);
if(atr1 > 0.0 && InpMaxSpread_ATR_Ratio > 0.0)
{
if(spreadPrice <= atr1 * InpMaxSpread_ATR_Ratio)
return(true);
}
return(false);
}
double GetDynamicLot()
{
double bal = AccountInfoDouble(ACCOUNT_BALANCE);
double rawLot = InpAutoCompound ? (InpBaseLotPer5k * (bal / 5000.0)) : InpBaseLotPer5k;
double aiMult = g_AI.valid ? g_AI.risk_mult : 1.0;
return(NormalizeLot(rawLot * aiMult));
}
void UpdateChartHUD()
{
string hud = StringFormat(
"=== MyTrader97 v9.80 Multi-Engine Quantum ===\n"
"Symbol: %s | Next Lot: %.2f (AI Mult: %.2fx)\n"
"AI Bridge: %s | Regime: %s | Bias: %s | Hedge: %s\n"
"Exit Directive: %s | Note: %s",
_Symbol, GetDynamicLot(), (g_AI.valid ? g_AI.risk_mult : 1.0),
(g_AI.valid ? "CONNECTED" : "STANDALONE"),
g_AI.regime, g_AI.bias,
(g_AI.disable_hedge ? "DISABLED" : "ARMED"),
g_AI.exit_action, g_AI.reason
);
Comment(hud);
}
//+------------------------------------------------------------------+
//| Expert Initialization & Main Loop                                |
//+------------------------------------------------------------------+
int OnInit()
{
if(!symInfo.Name(_Symbol)) return(INIT_FAILED);
trade.SetExpertMagicNumber(InpMagicNumber);
trade.SetDeviationInPoints(60);
trade.SetTypeFilling(ORDER_FILLING_IOC);
hATR_M5 = iATR(_Symbol, PERIOD_M5, 14);
if(hATR_M5 == INVALID_HANDLE) return(INIT_FAILED);
ResetAIDefaults();
RefreshAIBrainState();
g_DayStartBal = AccountInfoDouble(ACCOUNT_BALANCE);
UpdateChartHUD();
return(INIT_SUCCEEDED);
}
void OnDeinit(const int reason)
{
Comment("");
IndicatorRelease(hATR_M5);
}
void OnTick()
{
if(!symInfo.RefreshRates()) return;
RefreshAIBrainState();
MqlDateTime dt;
TimeCurrent(dt);
datetime dayStart = StructToTime(dt) - (dt.hour * 3600 + dt.min * 60 + dt.sec);
if(dayStart != g_CurrentDay)
{
g_CurrentDay  = dayStart;
g_DayStartBal = AccountInfoDouble(ACCOUNT_BALANCE);
}
// Pre-rollover / HMR flat protection
if(dt.hour > InpHardCloseHour || (dt.hour == InpHardCloseHour && dt.min >= InpHardCloseMinute))
{
if(CountBasketPositions() > 0)
CloseAllBasketPositions("Pre-Rollover Session Flat");
UpdateChartHUD();
return;
}
int openCount = CountBasketPositions();
if(openCount > 0)
{
ManageActiveBasket(openCount, dayStart);
UpdateChartHUD();
return;
}
g_BELockedNotified = false;
datetime barTime = iTime(_Symbol, PERIOD_M5, 0);
if(barTime == g_LastBarTime) return;
g_LastBarTime = barTime;
UpdateChartHUD();
// AI Global Halt or Symbol Block check
if(g_AI.valid && (g_AI.global_halt || g_AI.bias == "BLOCK" || g_AI.risk_mult <= 0.01))
return;
if(dt.hour < InpTradeStartHour || dt.hour >= InpTradeEndHour) return;
if(g_LastCycleClose > 0 && (TimeCurrent() - g_LastCycleClose) < InpCooldownSeconds) return;
double balance = AccountInfoDouble(ACCOUNT_BALANCE);
if(((g_DayStartBal - balance) / MathMax(g_DayStartBal, 1.0)) * 100.0 >= InpMaxDailyLossPct) return;
double atr1 = GetATR(1);
if(atr1 == EMPTY_VALUE || atr1 <= 0.0) return;
if(!IsSpreadAcceptable(atr1)) return;
if(IsHighImpactNewsActive()) return;
CheckMultiEngineEntry(dayStart, dt.hour, atr1);
}
//+------------------------------------------------------------------+
//| Multi-Engine Regime Router (Engines A, B, and C)                 |
//+------------------------------------------------------------------+
void CheckMultiEngineEntry(datetime dayStart, int currentHour, double atr1)
{
double ker = CalcKER(PERIOD_M5, InpKER_Period);
if(ker > InpKER_MaxBreakout) return;
double h1SS1 = CalcSuperSmoother(PERIOD_H1, InpH1_SuperSmoothPeriod, 1);
double h1SS2 = CalcSuperSmoother(PERIOD_H1, InpH1_SuperSmoothPeriod, 2);
double m5SS1 = CalcSuperSmoother(PERIOD_M5, InpM5_SuperSmoothPeriod, 1);
if(h1SS1 == EMPTY_VALUE || m5SS1 == EMPTY_VALUE) return;
double kPrice = 0.0, kVel = 0.0;
if(!CalcKalmanState(PERIOD_M5, InpKalmanGain, kPrice, kVel)) return;
double sine1 = 0.0, lead1 = 0.0, sine2 = 0.0, lead2 = 0.0;
if(!CalcHilbertLeadSine(PERIOD_M5, sine1, lead1, sine2, lead2)) return;
double vwap = 0.0, zScore = 0.0, ofi = 0.0;
if(!CalcVWAPandOFI(dayStart, vwap, zScore, ofi)) return;
double c1      = iClose(_Symbol, PERIOD_M5, 1);
double h1Close = iClose(_Symbol, PERIOD_H1, 1);
bool macroBull   = (h1Close > h1SS1 && h1SS1 >= h1SS2 && kVel > 0.0);
bool macroBear   = (h1Close < h1SS1 && h1SS1 <= h1SS2 && kVel < 0.0);
bool aiAllowBuy  = (!g_AI.valid || g_AI.bias == "BOTH" || g_AI.bias == "BUY_ONLY");
bool aiAllowSell = (!g_AI.valid || g_AI.bias == "BOTH" || g_AI.bias == "SELL_ONLY");
int    signalDir   = 0;
string engineTag   = "";
double tpScaleAdj  = 1.0;
//--- ENGINE B: Impulse Breakout + 3-Bar Fair Value Gap (High KER Trend Runs)
if(InpEnableEngineB && ker >= InpBreakout_MinKER && (!g_AI.valid || g_AI.regime != "WHIPSAW_CHOP"))
{
int fvgDir = CheckImpulseFVGBreakout(InpBreakout_Lookback, atr1);
if(fvgDir == 1 && macroBull && aiAllowBuy && ofi >= InpOFI_MinImpulse)
{
signalDir  = 1;
engineTag  = "MT97_FVG_Buy";
tpScaleAdj = 1.15; // Extend TP on confirmed trend breakouts
}
else if(fvgDir == -1 && macroBear && aiAllowSell && ofi <= -InpOFI_MinImpulse)
{
signalDir  = -1;
engineTag  = "MT97_FVG_Sell";
tpScaleAdj = 1.15;
}
}
//--- ENGINE A: Quantum Hilbert + VWAP Pullback (Core Engine)
if(signalDir == 0 && InpEnableEngineA && ker >= InpKER_MinChop)
{
bool buyPullback  = (lead2 <= sine2 && lead1 > sine1 && sine1 <= -InpHilbert_Trigger) ||
(c1 > m5SS1 && zScore <= -InpVWAP_EntryZScore && ofi >= InpOFI_MinImpulse);
bool sellPullback = (lead2 >= sine2 && lead1 < sine1 && sine1 >= InpHilbert_Trigger) ||
(c1 < m5SS1 && zScore >= InpVWAP_EntryZScore && ofi <= -InpOFI_MinImpulse);
if(macroBull && aiAllowBuy && buyPullback && ofi > 0.0)
{
signalDir = 1;
engineTag = "MT97_DSP_Buy";
}
else if(macroBear && aiAllowSell && sellPullback && ofi < 0.0)
{
signalDir = -1;
engineTag = "MT97_DSP_Sell";
}
}
//--- ENGINE C: Asian Range Liquidity Sweep (London Open Stop-Hunt Reversal)
if(signalDir == 0 && InpEnableEngineC && ker < InpBreakout_MinKER)
{
int sweepDir = CheckAsianLiquiditySweep(dayStart, currentHour, atr1);
if(sweepDir == 1 && aiAllowBuy && ofi >= (InpOFI_MinImpulse * 0.75))
{
signalDir  = 1;
engineTag  = "MT97_Sweep_Buy";
tpScaleAdj = 0.85; // Mean-reversion target back toward Asian midpoint
}
else if(sweepDir == -1 && aiAllowSell && ofi <= -(InpOFI_MinImpulse * 0.75))
{
signalDir  = -1;
engineTag  = "MT97_Sweep_Sell";
tpScaleAdj = 0.85;
}
}
if(signalDir == 0) return;
double lots   = GetDynamicLot();
double tpMult = ((g_AI.valid && g_AI.tp_mult > 0.5) ? g_AI.tp_mult : InpScalpTP_ATR_Mult) * tpScaleAdj;
double tpDist = atr1 * tpMult;
int    digits = symInfo.Digits();
if(signalDir == 1)
{
double entry = symInfo.Ask();
double tp    = NormalizeDouble(entry + tpDist, digits);
if(trade.Buy(lots, _Symbol, entry, 0.0, tp, engineTag))
SendTelegramAlert(StringFormat("[%s %s] Lots: %.2f @ %.*f | Regime: %s",
engineTag, _Symbol, lots, digits, entry, g_AI.regime));
}
else if(signalDir == -1)
{
double entry = symInfo.Bid();
double tp    = NormalizeDouble(entry - tpDist, digits);
if(trade.Sell(lots, _Symbol, entry, 0.0, tp, engineTag))
SendTelegramAlert(StringFormat("[%s %s] Lots: %.2f @ %.*f | Regime: %s",
engineTag, _Symbol, lots, digits, entry, g_AI.regime));
}
}
//+------------------------------------------------------------------+
//| Active Basket Manager: AI Exits, BE Lock, Trailing & Smart Hedge |
//+------------------------------------------------------------------+
void ManageActiveBasket(int openCount, datetime dayStart)
{
double balance    = AccountInfoDouble(ACCOUNT_BALANCE);
double maxLossVal = balance * (InpMaxBasketLossPct / 100.0);
double atr1       = GetATR(1);
if(atr1 == EMPTY_VALUE || atr1 <= 0.0) return;
double netProfit  = 0.0;
double leg1Open   = 0.0;
double leg1SL     = 0.0;
double leg1TP     = 0.0;
double leg1Lots   = 0.0;
long   leg1Type   = -1;
ulong  leg1Ticket = 0;
for(int i = PositionsTotal() - 1; i >= 0; i--)
{
if(!posInfo.SelectByIndex(i)) continue;
if(posInfo.Symbol() != _Symbol || posInfo.Magic() != InpMagicNumber) continue;
netProfit += posInfo.Profit() + posInfo.Swap() + posInfo.Commission();
if(openCount == 1)
{
leg1Open   = posInfo.PriceOpen();
leg1SL     = posInfo.StopLoss();
leg1TP     = posInfo.TakeProfit();
leg1Lots   = posInfo.Volume();
leg1Type   = posInfo.PositionType();
leg1Ticket = posInfo.Ticket();
}
}
// 1. Hard Basket Circuit Breaker
if(netProfit <= -maxLossVal)
{
CloseAllBasketPositions(StringFormat("Hard Basket Stop (%.2f)", netProfit));
return;
}
// 2. AI Institutional Mid-Trade Exit Directives
if(g_AI.valid)
{
if(g_AI.global_halt || g_AI.exit_action == "EMERGENCY_FLAT")
{
CloseAllBasketPositions("AI Emergency Flat: " + g_AI.reason);
return;
}
if(g_AI.exit_action == "SCRATCH_EXIT" && netProfit >= -(balance * 0.006))
{
CloseAllBasketPositions("AI Asymmetric Scratch Exit: " + g_AI.reason);
return;
}
}
// 3. Dynamic Break-Even+ Lock & Kalman Trailing
if(openCount == 1)
{
int    digits    = symInfo.Digits();
double tighten   = (g_AI.valid && g_AI.exit_action == "TIGHTEN_TRAIL") ? 0.55 : 1.0;
double beTrig    = atr1 * InpBreakEven_ATR * tighten;
double trailDist = atr1 * InpTrailStep_ATR * tighten;
if(leg1Type == POSITION_TYPE_BUY)
{
double gain = symInfo.Bid() - leg1Open;
if(InpBreakEven_ATR > 0.0 && gain >= beTrig)
{
double newSL = NormalizeDouble(leg1Open + symInfo.Point() * 30, digits);
if(InpTrailStep_ATR > 0.0 && gain > (beTrig + trailDist))
newSL = NormalizeDouble(symInfo.Bid() - trailDist, digits);
if(newSL > leg1SL && newSL < symInfo.Bid())
{
if(trade.PositionModify(leg1Ticket, newSL, leg1TP) && !g_BELockedNotified)
g_BELockedNotified = true;
}
}
}
else if(leg1Type == POSITION_TYPE_SELL)
{
double gain = leg1Open - symInfo.Ask();
if(InpBreakEven_ATR > 0.0 && gain >= beTrig)
{
double newSL = NormalizeDouble(leg1Open - symInfo.Point() * 30, digits);
if(InpTrailStep_ATR > 0.0 && gain > (beTrig + trailDist))
newSL = NormalizeDouble(symInfo.Ask() + trailDist, digits);
if((leg1SL == 0.0 || newSL < leg1SL) && newSL > symInfo.Ask())
{
if(trade.PositionModify(leg1Ticket, newSL, leg1TP) && !g_BELockedNotified)
g_BELockedNotified = true;
}
}
}
}
// 4. Smart OFI-Gated 1-Step Recovery Hedge (Skipped if AI flags disable_hedge)
bool allowHedge = InpEnableSmartHedge && !(g_AI.valid && g_AI.disable_hedge);
if(openCount == 1 && allowHedge)
{
double hMult       = (g_AI.valid && g_AI.hedge_mult > 1.0) ? g_AI.hedge_mult : InpHedgeTrigger_ATR;
double triggerDist = atr1 * hMult;
double hedgeLots   = NormalizeLot(leg1Lots * InpHedgeLotMultiplier);
double vwap = 0.0, zScore = 0.0, ofi = 0.0;
CalcVWAPandOFI(dayStart, vwap, zScore, ofi);
if(leg1Type == POSITION_TYPE_BUY && (leg1Open - symInfo.Bid()) >= triggerDist && ofi <= -InpOFI_MinImpulse)
{
trade.PositionModify(leg1Ticket, 0.0, 0.0);
trade.Sell(hedgeLots, _Symbol, symInfo.Bid(), 0.0, 0.0, "MT97_HedgeSell");
return;
}
else if(leg1Type == POSITION_TYPE_SELL && (symInfo.Ask() - leg1Open) >= triggerDist && ofi >= InpOFI_MinImpulse)
{
trade.PositionModify(leg1Ticket, 0.0, 0.0);
trade.Buy(hedgeLots, _Symbol, symInfo.Ask(), 0.0, 0.0, "MT97_HedgeBuy");
return;
}
}
// 5. Net Basket Target Exit
if(openCount >= 2)
{
double tickVal    = symInfo.TickValue();
double tickSize   = symInfo.TickSize();
double baseLot    = GetDynamicLot();
double targetCash = ((atr1 * InpBasketTarget_ATR) / tickSize) * tickVal * baseLot;
if(netProfit >= MathMax(targetCash, 0.50))
CloseAllBasketPositions(StringFormat("Hedge Basket Recovered (%+.2f)", netProfit));
}
}
//+------------------------------------------------------------------+
//| Utility & Monthly-Return-Weighted Genetic Fitness Function       |
//+------------------------------------------------------------------+
int CountBasketPositions()
{
int count = 0;
for(int i = PositionsTotal() - 1; i >= 0; i--)
{
if(posInfo.SelectByIndex(i))
if(posInfo.Symbol() == _Symbol && posInfo.Magic() == InpMagicNumber)
count++;
}
return(count);
}
void CloseAllBasketPositions(string reason)
{
double closedPnL = 0.0;
for(int i = PositionsTotal() - 1; i >= 0; i--)
{
if(posInfo.SelectByIndex(i))
if(posInfo.Symbol() == _Symbol && posInfo.Magic() == InpMagicNumber)
{
closedPnL += posInfo.Profit() + posInfo.Swap() + posInfo.Commission();
trade.PositionClose(posInfo.Ticket());
}
}
g_LastCycleClose = TimeCurrent();
SendTelegramAlert(StringFormat("[BASKET CLOSED - %s]\nReason: %s\nNet PnL: %+.2f %s",
_Symbol, reason, closedPnL, AccountInfoString(ACCOUNT_CURRENCY)));
}
double NormalizeLot(double lots)
{
double minLot  = symInfo.LotsMin();
double maxLot  = symInfo.LotsMax();
double stepLot = symInfo.LotsStep();
lots = MathRound(lots / stepLot) * stepLot;
if(lots < minLot) lots = minLot;
if(lots > maxLot) lots = maxLot;
return(NormalizeDouble(lots, 2));
}
double OnTester()
{
double profit = TesterStatistics(STAT_PROFIT);
double pf     = TesterStatistics(STAT_PROFIT_FACTOR);
double ddPct  = TesterStatistics(STAT_EQUITY_DDREL_PERCENT);
double trades = TesterStatistics(STAT_TRADES);
if(profit <= 0.0 || trades < 75.0 || pf <= 1.12 || ddPct > 25.0)
return(0.0);
double tradeFactor = MathMin(trades / 150.0, 3.5);
double ddPenalty   = MathMax(ddPct, 2.0);
return((profit * pf * tradeFactor) / ddPenalty);
}
//+------------------------------------------------------------------+