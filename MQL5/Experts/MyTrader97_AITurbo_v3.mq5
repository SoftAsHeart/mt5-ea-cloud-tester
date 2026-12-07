//+------------------------------------------------------------------+
//|                                       MyTrader97_AITurbo_v3.mq5  |
//|   Institutional Multi-Engine Quantum DSP + Tick-Value Risk Core  |
//|   MTF Alignment: H1 Macro + M15 Structure + M5 Precision Entry   |
//|   Engine A: SuperSmoother + Kalman + Hilbert + VWAP Pullback     |
//|   Engine B: Impulse Breakout + 3-Bar Fair Value Gap (FVG)        |
//|   Engine C: Asian Range Liquidity Sweep (London Stop-Hunt)       |
//|   Live JSON Bridge (ai_regime_v3.json) + Partial Runner Trail    |
//|   Version 3.04 - Swap-Free Friday Close & Anti-Hedging Guard     |
//+------------------------------------------------------------------+
#property copyright "MyTrader97 Quantum AI v3.04"
#property version   "3.04"
#property strict

#include <Trade\Trade.mqh>
#include <Trade\PositionInfo.mqh>
#include <Trade\SymbolInfo.mqh>

//--- 1. Institutional Risk Management & Exness Guardrails
input group "=== 1. Institutional Risk & Exness Guardrails ==="
input double   InpRiskPerTradePct      = 0.75;      // Risk Per Trade (% Balance: 0.5% - 1.0% Rec.)
input double   InpMaxLotHardCap        = 1.50;      // Hard Ceiling Lot Size Safety Cap
input double   InpMaxDailyLossPct      = 3.00;      // Daily Equity Kill-Switch (% Day Start Balance)
input int      InpMaxConsecLosses      = 3;         // Pause Symbol for Day After N Consecutive Losses
input int      InpMaxSpreadPoints      = 25;        // Max Spread Points (Forex Standard)
input double   InpMaxSpread_ATR_Ratio  = 0.14;      // Max Spread as Fraction of M5 ATR (Gold/Crosses)
input bool     InpAutoMagicBySymbol    = true;      // Auto-Assign Unique Magic Number per Symbol
input ulong    InpBaseMagicNumber      = 20263000;  // Base Magic Number (20263001..20263013)
input bool     InpAntiHedgingLock      = true;      // Toggleable Anti-Hedging Lock (Block Opposite/Dup Symbol Pos)

//--- 2. Multi-Timeframe Quantum DSP & Regime Filters (H1 + M15 + M5)
input group "=== 2. MTF Quantum DSP & Market Efficiency ==="
input int      InpH1_SuperSmoothPeriod = 40;        // H1 Ehlers 2-Pole SuperSmoother Macro Period
input int      InpM15_SuperSmoothPeriod= 20;        // M15 Ehlers 2-Pole SuperSmoother Structure Period
input int      InpM5_SuperSmoothPeriod = 14;        // M5 Ehlers 2-Pole SuperSmoother Micro Period
input double   InpKalmanGain           = 0.50;      // 1D Kalman Filter Gain (0.20 - 0.75)
input int      InpKER_Period           = 10;        // Kaufman Fractal Efficiency Period (M5)
input double   InpKER_MinChop          = 0.22;      // Min KER to Filter Dead Chop
input double   InpKER_MaxPullback      = 0.85;      // Max KER Ceiling for Pullback Entries

//--- 3. Engine A: Institutional DSP Pullback + VWAP Z-Score + OFI
input group "=== 3. Engine A: Quantum DSP Pullback ==="
input bool     InpEnableEngineA        = true;      // Enable Engine A (Pullback Mean-Reversion)
input double   InpHilbert_Trigger      = 0.18;      // Hilbert Sine-Lead Phase Extremity
input double   InpVWAP_EntryZScore     = 1.05;      // Intraday Session VWAP Z-Score Threshold
input double   InpOFI_MinImpulse       = 0.10;      // Min Tick-Volume Order-Flow Imbalance (0.0-1.0)

//--- 4. Engine B: Momentum Breakout + Fair Value Gap (FVG)
input group "=== 4. Engine B: Impulse FVG Breakout ==="
input bool     InpEnableEngineB        = true;      // Enable Engine B (Trend FVG Breakout)
input double   InpBreakout_MinKER      = 0.62;      // Min M5 KER Required for Breakout
input int      InpBreakout_Lookback    = 12;        // Prior Swing High/Low Lookback Bars
input double   InpFVG_MinGap_ATR       = 0.25;      // Min 3-Bar Fair Value Gap Size (x M5 ATR)

//--- 5. Engine C: Asian Range Liquidity Sweep (London Open)
input group "=== 5. Engine C: Asian Liquidity Sweep ==="
input bool     InpEnableEngineC        = true;      // Enable Engine C (Asian Stop-Hunt Reversal)
input int      InpAsianStartHour       = 0;         // Asian Range Start Hour (Server Time)
input int      InpAsianEndHour         = 6;         // Asian Range End Hour (Server Time)
input int      InpSweepEndHour         = 11;        // London Sweep Cutoff Hour (Server Time)
input double   InpSweepMinWick_ATR     = 0.35;      // Min Rejection Wick Outside Asian Range (x ATR)

//--- 6. Hard Stop-Loss, Partial Take-Profit & Asymmetric Trailing
input group "=== 6. Hard SL, Partial TP & Asymmetric Trail ==="
input double   InpInitialSL_ATR        = 1.65;      // Hard Initial Stop-Loss (x M5 ATR) - All Engines
input double   InpScalpTP_ATR_Mult     = 3.00;      // Final Take-Profit Target (x M5 ATR)
input bool     InpUsePartialClose      = true;      // Bank 50% Partial Profit & Trail Runner
input double   InpPartialTP_ATR        = 1.35;      // Partial Profit Trigger (x M5 ATR)
input double   InpBreakEven_ATR        = 1.05;      // Move SL to Break-Even+ at +ATR Gain
input double   InpBreakEvenLock_ATR    = 0.15;      // Profit Buffer Locked Above Entry at BE (x ATR)
input double   InpTrailStep_ATR        = 0.55;      // Dynamic Trailing Stop Distance (x M5 ATR)
input int      InpCooldownSeconds      = 120;       // Cooldown After Trade Close (Seconds)

//--- 7. Session Window, Friday Weekend Close, News Shield & AI Bridge
input group "=== 7. Session, Friday Close, News & Python AI Bridge ==="
input int      InpTradeStartHour       = 6;         // Active Session Start Hour (Server Time)
input int      InpTradeEndHour         = 19;        // Stop New Entries After Hour (Mon-Thu Server Time)
input bool     InpUseDailyHardClose    = false;     // Daily Night Close (False = Let Swap-Free Trades Run)
input bool     InpUseFridayClose       = true;      // Toggleable Friday-Only Weekend Close
input int      InpFridayCutoffHour     = 17;        // Friday New Entries Cutoff Hour (Server Time)
input int      InpHardCloseHour        = 20;        // Friday (or Daily if enabled) Close Hour
input int      InpHardCloseMinute      = 30;        // Friday (or Daily if enabled) Close Minute
input bool     InpUseNewsFilter        = true;      // Pause Entries Around High-Impact Calendar News
input int      InpNewsBufferMins       = 30;        // Minutes Before/After High-Impact News
input bool     InpUseAIBrain           = true;      // Read Live Python AI Regime JSON
input string   InpAIFileName           = "ai_regime_v3.json"; // JSON File in MQL5\Files
input int      InpAIStaleSeconds       = 300;       // Fallback to Safe Mode if JSON > 300s Old
input bool     InpReplayAIHistory      = true;                // Replay Historical AI CSV in Strategy Tester
input string   InpAIHistoryFile        = "ai_history_v3.csv"; // Historical AI CSV (Common\Files)

struct AIHistoryRow
{
   datetime ts;
   string   regime;
   int      bias;      // 0=BOTH, 1=BUY_ONLY, -1=SELL_ONLY
   double   lotMult;
   bool     block;
   double   tpMult;
};

AIHistoryRow g_AIHist[];
int          g_AIHistCount = 0;



//--- Global Objects & State
CTrade         trade;
CPositionInfo  posInfo;
CSymbolInfo    symInfo;

ulong          g_MagicNumber       = 20263000;
int            hATR_M5             = INVALID_HANDLE;
datetime       g_LastBarTime       = 0;
datetime       g_LastCloseTime     = 0;
datetime       g_LastHudTime       = 0;
datetime       g_LastAIReadTime    = 0;
int            g_LastDayKey        = -1;
double         g_DayStartBalance   = 0.0;
bool           g_DailyHaltActive   = false;
ulong          g_PartialDonePosId  = 0;

//--- Cached Telemetry for HUD
int            g_HudH1Trend        = 0;
int            g_HudM15Trend       = 0;
double         g_HudKER            = 0.0;
double         g_HudVwapZ          = 0.0;
double         g_HudOFI            = 0.0;
string         g_LastRejectReason  = "READY";

//--- Unified Python AI Brain State
struct AIBrainState
{
   bool     connected;
   bool     stale;
   datetime updated_ts;
   bool     global_pause;
   string   regime;
   double   lot_mult;
   int      bias_dir;
   bool     block_symbol;
   double   tp_mult;
   string   exit_action;
   string   reason;
};
AIBrainState g_AI;

//+------------------------------------------------------------------+
//| Helper: Normalize Symbol Name (Strip Broker Suffix e.g. 'm')     |
//+------------------------------------------------------------------+
string GetCleanSymbol()
{
   string s = _Symbol;
   StringToUpper(s);
   string known[] = {
      "XAUUSD", "XAGUSD", "USOIL",
      "USDJPY", "EURJPY", "GBPJPY", "AUDJPY", "CADJPY", "CHFJPY", "NZDJPY",
      "EURUSD", "GBPUSD", "USDCAD", "USDCHF", "AUDUSD", "NZDUSD"
   };
   for(int i = 0; i < ArraySize(known); i++)
   {
      if(StringFind(s, known[i]) == 0)
         return known[i];
   }
   int len = StringLen(s);
   if(len > 6)
   {
      string tail = StringSubstr(s, len - 1, 1);
      if(tail == "M" || tail == "C" || tail == "." || tail == "#")
         s = StringSubstr(s, 0, len - 1);
   }
   return s;
}

//+------------------------------------------------------------------+
//| Helper: Deterministic Unique Magic Number per Symbol             |
//+------------------------------------------------------------------+
ulong ResolveSymbolMagic()
{
   if(!InpAutoMagicBySymbol)
      return InpBaseMagicNumber;

   string clean = GetCleanSymbol();
   if(clean == "USDJPY") return InpBaseMagicNumber + 1;
   if(clean == "EURUSD") return InpBaseMagicNumber + 2;
   if(clean == "USDCAD") return InpBaseMagicNumber + 3;
   if(clean == "AUDJPY") return InpBaseMagicNumber + 4;
   if(clean == "EURJPY") return InpBaseMagicNumber + 5;
   if(clean == "GBPUSD") return InpBaseMagicNumber + 6;
   if(clean == "XAUUSD") return InpBaseMagicNumber + 7;
   if(clean == "XAGUSD") return InpBaseMagicNumber + 8;
   if(clean == "USOIL")  return InpBaseMagicNumber + 9;
   if(clean == "GBPJPY") return InpBaseMagicNumber + 10;
   if(clean == "AUDUSD") return InpBaseMagicNumber + 11;
   if(clean == "NZDUSD") return InpBaseMagicNumber + 12;
   if(clean == "USDCHF") return InpBaseMagicNumber + 13;

   ulong hash = 20;
   for(int i = 0; i < StringLen(clean); i++)
      hash = (hash * 31 + StringGetCharacter(clean, i)) % 899;
   return InpBaseMagicNumber + 100 + hash;
}
//+------------------------------------------------------------------+
//| Lightweight JSON Parsers                                         |
//+------------------------------------------------------------------+
string ExtractJsonObject(const string &json, const string &key)
{
   string search = "\"" + key + "\"";
   int pos = StringFind(json, search);
   if(pos < 0) return "";

   int braceStart = StringFind(json, "{", pos + StringLen(search));
   if(braceStart < 0) return "";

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
            return StringSubstr(json, braceStart, i - braceStart + 1);
      }
   }
   return "";
}

string ExtractJsonString(const string &block, const string &key, string defVal)
{
   string search = "\"" + key + "\"";
   int pos = StringFind(block, search);
   if(pos < 0) return defVal;

   int colon = StringFind(block, ":", pos + StringLen(search));
   if(colon < 0) return defVal;

   int q1 = StringFind(block, "\"", colon + 1);
   if(q1 < 0) return defVal;

   int q2 = StringFind(block, "\"", q1 + 1);
   if(q2 < 0) return defVal;

   return StringSubstr(block, q1 + 1, q2 - q1 - 1);
}

double ExtractJsonDouble(const string &block, const string &key, double defVal)
{
   string search = "\"" + key + "\"";
   int pos = StringFind(block, search);
   if(pos < 0) return defVal;

   int colon = StringFind(block, ":", pos + StringLen(search));
   if(colon < 0) return defVal;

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
   if(end <= start) return defVal;
   return StringToDouble(StringSubstr(block, start, end - start));
}

bool ExtractJsonBool(const string &block, const string &key, bool defVal)
{
   string search = "\"" + key + "\"";
   int pos = StringFind(block, search);
   if(pos < 0) return defVal;

   int colon = StringFind(block, ":", pos + StringLen(search));
   if(colon < 0) return defVal;

   string tail = StringSubstr(block, colon + 1, 14);
   StringToLower(tail);
   if(StringFind(tail, "true") >= 0)  return true;
   if(StringFind(tail, "false") >= 0) return false;
   return defVal;
}

//+------------------------------------------------------------------+
//| PHASE 3: LOAD HISTORICAL AI REGIMES FOR MT5 STRATEGY TESTER       |
//+------------------------------------------------------------------+
bool LoadHistoricalAICSV(string cleanSym)
{
   ArrayResize(g_AIHist, 0);
   g_AIHistCount = 0;

   // Check Common\Files first (shared across MT5 & Strategy Tester agents), then MQL5\Files
   int handle = FileOpen(InpAIHistoryFile, FILE_READ | FILE_CSV | FILE_ANSI | FILE_COMMON, ',');
   if(handle == INVALID_HANDLE)
      handle = FileOpen(InpAIHistoryFile, FILE_READ | FILE_CSV | FILE_ANSI, ',');

   if(handle == INVALID_HANDLE)
   {
      PrintFormat("[MT97-AI] Historical CSV '%s' not found (Err %d). Tester running standalone.",
                  InpAIHistoryFile, GetLastError());
      return false;
   }

   // Skip header row: unix_ts,symbol,regime,bias,lot_mult,block,tp_mult
   if(!FileIsEnding(handle))
   {
      for(int c = 0; c < 7 && !FileIsEnding(handle); c++)
         FileReadString(handle);
   }

   int cap = 8192;
   ArrayResize(g_AIHist, cap);

   while(!FileIsEnding(handle))
   {
      string tsStr = FileReadString(handle);
      if(tsStr == "" || FileIsEnding(handle))
         break;

      string rowSym  = FileReadString(handle);
      string regime  = FileReadString(handle);
      string biasStr = FileReadString(handle);
      string lotStr  = FileReadString(handle);
      string blkStr  = FileReadString(handle);
      string tpStr   = FileReadString(handle);

      if(rowSym != cleanSym)
         continue;

      if(g_AIHistCount >= cap)
      {
         cap *= 2;
         ArrayResize(g_AIHist, cap);
      }

      g_AIHist[g_AIHistCount].ts      = (datetime)StringToInteger(tsStr);
      g_AIHist[g_AIHistCount].regime  = regime;
      g_AIHist[g_AIHistCount].bias    = (int)StringToInteger(biasStr);
      g_AIHist[g_AIHistCount].lotMult = StringToDouble(lotStr);
      g_AIHist[g_AIHistCount].block   = (StringToInteger(blkStr) != 0);
      g_AIHist[g_AIHistCount].tpMult  = StringToDouble(tpStr);
      g_AIHistCount++;
   }

   FileClose(handle);
   ArrayResize(g_AIHist, g_AIHistCount);

   PrintFormat("[MT97-AI] Loaded %d historical AI regime rows for %s from %s",
               g_AIHistCount, cleanSym, InpAIHistoryFile);
   return (g_AIHistCount > 0);
}

//+------------------------------------------------------------------+
//| PHASE 3: LOOK UP ACTIVE AI REGIME AT CURRENT TESTER TIMESTAMP    |
//+------------------------------------------------------------------+
bool ApplyHistoricalAIDecision(datetime barTime)
{
   if(g_AIHistCount <= 0)
      return false;

   int lo = 0, hi = g_AIHistCount - 1, best = -1;
   while(lo <= hi)
   {
      int mid = (lo + hi) >> 1;
      if(g_AIHist[mid].ts <= barTime)
      {
         best = mid;
         lo = mid + 1;
      }
      else
      {
         hi = mid - 1;
      }
   }

   // Stale guard: ignore if gap > 6 hours (outside exported CSV range)
   if(best < 0 || (barTime - g_AIHist[best].ts) > 21600)
      return false;

   g_AI.connected    = true;
   g_AI.stale        = false;
   g_AI.updated_ts   = g_AIHist[best].ts;
   g_AI.global_pause = false;
   g_AI.regime       = g_AIHist[best].regime;
   g_AI.bias_dir     = g_AIHist[best].bias;
   g_AI.lot_mult     = MathMax(0.0, MathMin(1.35, g_AIHist[best].lotMult));
   g_AI.block_symbol = g_AIHist[best].block;
   g_AI.tp_mult      = g_AIHist[best].tpMult;
   g_AI.exit_action  = "HOLD";
   g_AI.reason       = "HIST_REPLAY:" + g_AI.regime;
   return true;
}

void ResetAIDefaults(string statusNote)
{
   g_AI.connected    = false;
   g_AI.stale        = false;
   g_AI.updated_ts   = 0;
   g_AI.global_pause = false;
   g_AI.regime       = "STANDALONE";
   g_AI.lot_mult     = 1.0;
   g_AI.bias_dir     = 0;
   g_AI.block_symbol = false;
   g_AI.tp_mult      = 0.0;
   g_AI.exit_action  = "HOLD";
   g_AI.reason       = statusNote;
}

//+------------------------------------------------------------------+
//| Refresh Live Python AI Regime State                              |
//+------------------------------------------------------------------+
void RefreshAIBrainState()
{
   if(!InpUseAIBrain)
   {
      ResetAIDefaults("AI Brain Disabled - Standalone DSP");
      return;
   }

   if(MQLInfoInteger(MQL_TESTER))
   {
      if(InpReplayAIHistory && ApplyHistoricalAIDecision(TimeCurrent()))
         return;

      ResetAIDefaults("Standalone Backtest/DSP Mode");
      return;
   }

   if(TimeCurrent() - g_LastAIReadTime < 2)

      return;
   g_LastAIReadTime = TimeCurrent();

   string targetFile = InpAIFileName;
   if(!FileIsExist(targetFile))
   {
      if(FileIsExist("ai_regime_v2.json"))
         targetFile = "ai_regime_v2.json";
      else
      {
         ResetAIDefaults("JSON Bridge Offline - Standalone DSP");
         return;
      }
   }

   int handle = FileOpen(targetFile, FILE_READ | FILE_TXT | FILE_ANSI | FILE_SHARE_READ | FILE_SHARE_WRITE);
   if(handle == INVALID_HANDLE)
      return;

   string content = "";
   while(!FileIsEnding(handle))
      content += FileReadString(handle) + "\n";
   FileClose(handle);

   if(StringLen(content) < 20)
      return;

   long unixTs = (long)ExtractJsonDouble(content, "unix_timestamp", 0.0);
   if(unixTs > 0 && (TimeGMT() - (datetime)unixTs) > InpAIStaleSeconds)
   {
      ResetAIDefaults("AI JSON Stale (>300s) - Safe Mode");
      g_AI.stale = true;
      return;
   }

   g_AI.connected    = true;
   g_AI.stale        = false;
   g_AI.updated_ts   = (datetime)unixTs;
   g_AI.global_pause = ExtractJsonBool(content, "global_pause", false) || ExtractJsonBool(content, "global_halt", false);

   string cleanSym = GetCleanSymbol();
   string symBlock = ExtractJsonObject(content, cleanSym);
   if(StringLen(symBlock) < 10)
      symBlock = ExtractJsonObject(content, _Symbol);

   if(StringLen(symBlock) >= 10)
   {
      g_AI.regime = ExtractJsonString(symBlock, "regime", "NEUTRAL");

      double lm = ExtractJsonDouble(symBlock, "lot_multiplier", -1.0);
      if(lm < 0.0) lm = ExtractJsonDouble(symBlock, "risk_mult", 1.0);
      g_AI.lot_mult = MathMax(0.0, MathMin(1.35, lm));

      string bias = ExtractJsonString(symBlock, "bias", "BOTH");
      StringToUpper(bias);
      if(bias == "LONG" || bias == "BUY" || bias == "BUY_ONLY" || bias == "BULLISH")
         g_AI.bias_dir = 1;
      else if(bias == "SHORT" || bias == "SELL" || bias == "SELL_ONLY" || bias == "BEARISH")
         g_AI.bias_dir = -1;
      else
         g_AI.bias_dir = 0;

      bool blk = ExtractJsonBool(symBlock, "block", false) || (bias == "BLOCK") || (g_AI.lot_mult <= 0.01);
      g_AI.block_symbol = blk;
      g_AI.tp_mult      = ExtractJsonDouble(symBlock, "tp_mult", 0.0);
      g_AI.exit_action  = ExtractJsonString(symBlock, "exit_action", "HOLD");
      g_AI.reason       = ExtractJsonString(symBlock, "reason", "AI Active");
   }
   else
   {
      g_AI.regime       = "UNLISTED_PAIR";
      g_AI.lot_mult     = 0.70;
      g_AI.bias_dir     = 0;
      g_AI.block_symbol = false;
      g_AI.tp_mult      = 0.0;
      g_AI.exit_action  = "HOLD";
      g_AI.reason       = "Pair not in JSON (0.70x Safe Cap)";
   }
}

//+------------------------------------------------------------------+
//| DSP 1: Ehlers 2-Pole Butterworth SuperSmoother (Zero-Alias)      |
//+------------------------------------------------------------------+
double CalcSuperSmoother(const double &price[], int total, int period, int shift)
{
   int maxIdx = MathMin(total - 3, period * 4 + shift);
   if(maxIdx <= shift + 2) return price[shift];

   double a1 = MathExp(-1.414 * M_PI / period);
   double b1 = 2.0 * a1 * MathCos(1.414 * M_PI / period);
   double c2 = b1;
   double c3 = -a1 * a1;
   double c1 = 1.0 - c2 - c3;

   double f1 = price[maxIdx + 1];
   double f2 = price[maxIdx + 2];
   double filt = f1;

   for(int i = maxIdx; i >= shift; i--)
   {
      filt = c1 * 0.5 * (price[i] + price[i + 1]) + c2 * f1 + c3 * f2;
      f2 = f1;
      f1 = filt;
   }
   return filt;
}

//+------------------------------------------------------------------+
//| DSP 2: 1D Kalman Filter (Position + Velocity Estimator)          |
//+------------------------------------------------------------------+
void CalcKalman(const double &close[], int total, double gain, double &kPrice, double &kVel)
{
   if(total < 25)
   {
      kPrice = close[1];
      kVel   = 0.0;
      return;
   }
   int start = MathMin(total - 2, 60);
   double x = close[start];
   double v = 0.0;
   double beta = gain * gain * 0.5;

   for(int i = start - 1; i >= 1; i--)
   {
      double xPred = x + v;
      double err   = close[i] - xPred;
      x = xPred + gain * err;
      v = v + beta * err;
   }
   kPrice = x;
   kVel   = v;
}

//+------------------------------------------------------------------+
//| DSP 3: Ehlers Hilbert Transform Leading SineWave (Closed Bars)   |
//+------------------------------------------------------------------+
bool CalcHilbertLeadSine(const double &high[], const double &low[], int total,
                         double &sine1, double &lead1, double &sine2, double &lead2)
{
   int bars = MathMin(total, 50);
   if(bars < 20) return false;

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
   return true;
}

//+------------------------------------------------------------------+
//| DSP 4: Kaufman Fractal Efficiency Ratio (KER on Closed Bars)     |
//+------------------------------------------------------------------+
double CalcKER(const double &close[], int total, int period)
{
   if(total <= period + 2) return 0.0;
   double netMove = MathAbs(close[1] - close[period + 1]);
   double sumVol  = 0.0;
   for(int i = 1; i <= period; i++)
      sumVol += MathAbs(close[i] - close[i + 1]);

   return (sumVol > 1e-10) ? (netMove / sumVol) : 0.0;
}

//+------------------------------------------------------------------+
//| DSP 5: Intraday Session VWAP Z-Score & Tick Order-Flow Imbalance |
//+------------------------------------------------------------------+
bool CalcSessionVWAPandOFI(const MqlRates &rates[], int total, double &vwap, double &zScore, double &ofiNorm)
{
if(total < 15) return false;
MqlDateTime dtRef;
TimeToStruct(rates[1].time, dtRef);
double sumPV = 0.0, sumPV2 = 0.0, sumV = 0.0;
int count = 0;
for(int i = 1; i < total; i++)
{
MqlDateTime dti;
TimeToStruct(rates[i].time, dti);
if((dti.year != dtRef.year || dti.day_of_year != dtRef.day_of_year) && count >= 12)
break;
double tp = (rates[i].high + rates[i].low + rates[i].close) / 3.0;
double v  = (double)MathMax(rates[i].tick_volume, 1);
sumPV  += tp * v;
sumPV2 += tp * tp * v;
sumV   += v;
count++;
}
if(sumV <= 0.0 || count < 4) return false;
vwap = sumPV / sumV;
double variance = MathMax((sumPV2 / sumV) - (vwap * vwap), 1e-12);
double stdDev   = MathSqrt(variance);
zScore = (rates[1].close - vwap) / stdDev;
double ofiSum = 0.0, volSum = 0.0;
int ofiBars = MathMin(3, total - 1);
double pt = MathMax(symInfo.Point(), 1e-9);
for(int i = 1; i <= ofiBars; i++)
{
double rng = MathMax(rates[i].high - rates[i].low, pt);
double pressure = ((rates[i].close - rates[i].low) - (rates[i].high - rates[i].close)) / rng;
double v = (double)MathMax(rates[i].tick_volume, 1);
ofiSum += pressure * v;
volSum += v;
}
ofiNorm = (volSum > 0.0) ? (ofiSum / volSum) : 0.0;
return true;
}
//+------------------------------------------------------------------+
//| Native MQL5 Economic Calendar High-Impact News Shield            |
//+------------------------------------------------------------------+
bool IsHighImpactNewsActive()
{
   if(!InpUseNewsFilter || MQLInfoInteger(MQL_TESTER))
      return false;

   string clean    = GetCleanSymbol();
   string baseCcy  = StringSubstr(clean, 0, 3);
   string quoteCcy = StringSubstr(clean, 3, 3);
   if(StringFind(clean, "XAU") >= 0 || StringFind(clean, "XAG") >= 0 || StringFind(clean, "OIL") >= 0)
   {
      baseCcy  = "USD";
      quoteCcy = "USD";
   }

   datetime now = TimeTradeServer();
   MqlCalendarValue values[];
   if(CalendarValueHistory(values, now - InpNewsBufferMins * 60, now + InpNewsBufferMins * 60) <= 0)
      return false;

   for(int i = 0; i < ArraySize(values); i++)
   {
      MqlCalendarEvent ev;
      MqlCalendarCountry country;
      if(CalendarEventById(values[i].event_id, ev) && CalendarCountryById(ev.country_id, country))
      {
         if(ev.importance == CALENDAR_IMPORTANCE_HIGH &&
            (country.currency == baseCcy || country.currency == quoteCcy))
            return true;
      }
   }
   return false;
}

//+------------------------------------------------------------------+
//| Count Today's Consecutive Losses (Grouped by Position ID)        |
//+------------------------------------------------------------------+
int GetTodayConsecutiveLosses(datetime dayStart)
{
   if(!HistorySelect(dayStart, TimeTradeServer() + 60))
      return 0;

   ulong  posIds[];
   double posPnls[];
   int    posCount = 0;

   int totalDeals = HistoryDealsTotal();
   for(int i = 0; i < totalDeals; i++)
   {
      ulong ticket = HistoryDealGetTicket(i);
      if(ticket == 0) continue;
      if(HistoryDealGetString(ticket, DEAL_SYMBOL) != _Symbol) continue;
      if((ulong)HistoryDealGetInteger(ticket, DEAL_MAGIC) != g_MagicNumber) continue;

      ENUM_DEAL_ENTRY entryType = (ENUM_DEAL_ENTRY)HistoryDealGetInteger(ticket, DEAL_ENTRY);
      if(entryType != DEAL_ENTRY_OUT && entryType != DEAL_ENTRY_OUT_BY) continue;

      ulong  pid = (ulong)HistoryDealGetInteger(ticket, DEAL_POSITION_ID);
      double pnl = HistoryDealGetDouble(ticket, DEAL_PROFIT) +
                   HistoryDealGetDouble(ticket, DEAL_SWAP) +
                   HistoryDealGetDouble(ticket, DEAL_COMMISSION);

      int idx = -1;
      for(int j = 0; j < posCount; j++)
      {
         if(posIds[j] == pid)
         {
            idx = j;
            break;
         }
      }
      if(idx >= 0)
         posPnls[idx] += pnl;
      else
      {
         ArrayResize(posIds, posCount + 1);
         ArrayResize(posPnls, posCount + 1);
         posIds[posCount]  = pid;
         posPnls[posCount] = pnl;
         posCount++;
      }
   }

   int streak = 0;
   for(int k = posCount - 1; k >= 0; k--)
   {
      if(posPnls[k] < -0.05)
         streak++;
      else if(posPnls[k] > 0.05)
         break;
   }
   return streak;
}

//+------------------------------------------------------------------+
//| True Tick-Value Risk-Based Lot Sizing (Protects Gold & Crosses)  |
//+------------------------------------------------------------------+
double CalcRiskBasedLots(double slDistancePrice, double aiMult)
{
   double balance    = AccountInfoDouble(ACCOUNT_BALANCE);
   double riskPct    = MathMax(0.10, MathMin(2.00, InpRiskPerTradePct));
   double riskCash   = balance * (riskPct / 100.0) * MathMax(0.10, aiMult);

   double tickSize   = symInfo.TickSize();
   double tickVal    = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE_LOSS);
   if(tickVal <= 0.0) tickVal = symInfo.TickValue();

   double minLot     = symInfo.LotsMin();
   double maxLot     = MathMin(symInfo.LotsMax(), InpMaxLotHardCap);
   double stepLot    = symInfo.LotsStep();

   if(slDistancePrice <= 0.0 || tickSize <= 0.0 || tickVal <= 0.0 || stepLot <= 0.0)
      return minLot;

   double lossPerLot = (slDistancePrice / tickSize) * tickVal;
   if(lossPerLot <= 0.0)
      return minLot;

   double rawLot = riskCash / lossPerLot;
   double lots   = MathFloor(rawLot / stepLot) * stepLot;
   lots = MathMax(minLot, MathMin(maxLot, lots));

   int lotDigits = (stepLot >= 1.0) ? 0 : (stepLot >= 0.1) ? 1 : 2;
   return NormalizeDouble(lots, lotDigits);
}

//+------------------------------------------------------------------+
//| Toggleable Anti-Hedging Check (Account-Wide Symbol Lock)         |
//+------------------------------------------------------------------+
bool HasAnySymbolPosition()
{
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      if(posInfo.SelectByIndex(i))
      {
         if(posInfo.Symbol() == _Symbol)
            return true;
      }
   }
   return false;
}

//+------------------------------------------------------------------+
//| Toggleable Friday-Only / Daily Hard Close Window Check           |
//+------------------------------------------------------------------+
bool IsForcedFlattenTime(const MqlDateTime &dt)
{
   bool afterCutoff = (dt.hour > InpHardCloseHour || (dt.hour == InpHardCloseHour && dt.min >= InpHardCloseMinute));
   if(!afterCutoff)
      return false;

   if(InpUseDailyHardClose)
      return true;

   if(InpUseFridayClose && dt.day_of_week == FRIDAY)
      return true;

   return false;
}

//+------------------------------------------------------------------+
//| Position Count & Management (Partial Close + Asymmetric Trail)   |
//+------------------------------------------------------------------+
int CountOpenPositions(double &netPnL)
{
   int count = 0;
   netPnL = 0.0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      if(posInfo.SelectByIndex(i))
      {
         if(posInfo.Symbol() == _Symbol && posInfo.Magic() == g_MagicNumber)
         {
            count++;
            netPnL += posInfo.Profit() + posInfo.Swap() + posInfo.Commission();
         }
      }
   }
   return count;
}

void CloseAllPositions(string reason)
{
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      if(posInfo.SelectByIndex(i))
      {
         if(posInfo.Symbol() == _Symbol && posInfo.Magic() == g_MagicNumber)
         {
            trade.PositionClose(posInfo.Ticket());
            g_LastCloseTime = TimeTradeServer();
         }
      }
   }
   PrintFormat("[%s | v3.04] Position Closed: %s", _Symbol, reason);
}

void ManageOpenPosition(double atrM5, double netPnL)
{
   double balance = AccountInfoDouble(ACCOUNT_BALANCE);

   // 1. AI Brain Emergency & Scratch Exit Directives
   if(g_AI.connected && !g_AI.stale)
   {
      if(g_AI.global_pause || g_AI.exit_action == "EMERGENCY_FLAT")
      {
         CloseAllPositions("AI Emergency Flat: " + g_AI.reason);
         return;
      }
      if(g_AI.exit_action == "SCRATCH_EXIT" && netPnL >= -(balance * 0.004))
      {
         CloseAllPositions("AI Scratch Exit: " + g_AI.reason);
         return;
      }
   }

   // 2. Hard Max Single-Trade Loss Guardrail (1.5x planned risk ceiling)
   double maxSingleLoss = balance * ((InpRiskPerTradePct * 1.50) / 100.0);
   if(netPnL <= -maxSingleLoss)
   {
      CloseAllPositions(StringFormat("Hard Risk Ceiling Hit (%.2f)", netPnL));
      return;
   }

   // 3. Partial Profit Banking (50%) + Asymmetric Break-Even & Trail
   double tighten     = (g_AI.connected && g_AI.exit_action == "TIGHTEN_TRAIL") ? 0.65 : 1.0;
   double partTrig    = atrM5 * InpPartialTP_ATR;
   double beTrig      = atrM5 * InpBreakEven_ATR * tighten;
   double beLock      = atrM5 * InpBreakEvenLock_ATR;
   double trailDist   = atrM5 * InpTrailStep_ATR * tighten;

   double point       = symInfo.Point();
   int    digits      = symInfo.Digits();
   long   stopLevel   = SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL);
   long   freezeLevel = SymbolInfoInteger(_Symbol, SYMBOL_TRADE_FREEZE_LEVEL);
   double minStop     = MathMax(stopLevel * point, 10 * point);
   double freezeDist  = freezeLevel * point;
   double minLot      = symInfo.LotsMin();
   double stepLot     = symInfo.LotsStep();
   int    lotDigits   = (stepLot >= 1.0) ? 0 : (stepLot >= 0.1) ? 1 : 2;
   double bid         = symInfo.Bid();
   double ask         = symInfo.Ask();

   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      if(!posInfo.SelectByIndex(i)) continue;
      if(posInfo.Symbol() != _Symbol || posInfo.Magic() != g_MagicNumber) continue;

      ulong  ticket = posInfo.Ticket();
      ulong  posId  = posInfo.Identifier();
      double openP  = posInfo.PriceOpen();
      double curSL  = posInfo.StopLoss();
      double curTP  = posInfo.TakeProfit();
      double vol    = posInfo.Volume();

      double gain = (posInfo.PositionType() == POSITION_TYPE_BUY) ? (bid - openP) : (openP - ask);

      // Bank 50% partial profit once per position identifier at +InpPartialTP_ATR
      if(InpUsePartialClose && g_PartialDonePosId != posId && gain >= partTrig)
      {
         double halfLot = MathFloor((vol * 0.50) / stepLot) * stepLot;
         halfLot = NormalizeDouble(halfLot, lotDigits);
         if(halfLot >= minLot && (vol - halfLot) >= minLot)
         {
            if(trade.PositionClosePartial(ticket, halfLot))
            {
               g_PartialDonePosId = posId;
               continue;
            }
         }
         else
         {
            g_PartialDonePosId = posId;
         }
      }

      if(posInfo.PositionType() == POSITION_TYPE_BUY)
      {
         if(freezeDist > 0.0 && ((curSL > 0.0 && (bid - curSL) <= freezeDist) || (curTP > 0.0 && (curTP - bid) <= freezeDist)))
            continue;

         double newSL = curSL;
         if(gain >= beTrig)
         {
            double beSL = NormalizeDouble(openP + beLock, digits);
            if(beSL > newSL) newSL = beSL;
         }
         if(gain >= (beTrig + trailDist * 0.5))
         {
            double trailSL = NormalizeDouble(bid - trailDist, digits);
            if(trailSL > newSL) newSL = trailSL;
         }
            if(newSL > curSL + point && (bid - newSL) >= minStop)
            trade.PositionModify(ticket, newSL, curTP);
      }
         else if(posInfo.PositionType() == POSITION_TYPE_SELL)
         {
         if(freezeDist > 0.0 && ((curSL > 0.0 && (curSL - ask) <= freezeDist) || (curTP > 0.0 && (ask - curTP) <= freezeDist)))
         continue;
         double newSL = curSL;
         if(gain >= beTrig)
         {
         double beSL = NormalizeDouble(openP - beLock, digits);
         if(newSL == 0.0 || beSL < newSL) newSL = beSL;
         }
         if(gain >= (beTrig + trailDist * 0.5))
         {
         double trailSL = NormalizeDouble(ask + trailDist, digits);
         if(newSL == 0.0 || trailSL < newSL) newSL = trailSL;
         }
         if(newSL > 0.0 && (curSL == 0.0 || newSL < curSL - point) && (newSL - ask) >= minStop)
         trade.PositionModify(ticket, newSL, curTP);
         }
   }
}
//+------------------------------------------------------------------+
//| Live Left-Corner Institutional Telemetry HUD                     |
//+------------------------------------------------------------------+
void UpdateHUD(double spreadPts, double atrM5, int posCount, double netPnL)
{
   if(MQLInfoInteger(MQL_TESTER)) return;

   double nextLots = (atrM5 > 0.0) ? CalcRiskBasedLots(atrM5 * InpInitialSL_ATR, g_AI.lot_mult) : 0.0;
   string h1Str    = (g_HudH1Trend == 1)  ? "BULL" : (g_HudH1Trend == -1)  ? "BEAR" : "FLAT";
   string m15Str   = (g_HudM15Trend == 1) ? "BULL" : (g_HudM15Trend == -1) ? "BEAR" : "FLAT";
   string biasStr  = (g_AI.bias_dir == 1) ? "LONG ONLY" : (g_AI.bias_dir == -1) ? "SHORT ONLY" : "BOTH";
   string aiStatus = !g_AI.connected ? "STANDALONE" : (g_AI.stale ? "STALE (SAFE)" : "CONNECTED");
   string exitMode = InpUseDailyHardClose ? "DAILY-CLOSE" : (InpUseFridayClose ? "FRI-CLOSE" : "PURE-PRICE");

   string hud = StringFormat(
      "=== MyTrader97 AI Quantum v3.04 (%s | AntiHedge=%s) ===\n"
      "Symbol: %s | Magic: %I64u | Risk/Trade: %.2f%% (Next Lot: %.2f)\n"
      "AI Bridge: %s | Regime: %s | Bias: %s (x%.2f)\n"
      "MTF Trend: H1=%s / M15=%s | KER(M5): %.2f | VWAP Z: %+.2f | OFI: %+.2f\n"
      "Spread: %.1f pts | ATR(M5): %.5f | Gate: %s\n"
      "Active Pos: %d | Open PnL: $%.2f | Note: %s",
      exitMode, InpAntiHedgingLock ? "ON" : "OFF",
      _Symbol, g_MagicNumber, InpRiskPerTradePct, nextLots,
      aiStatus, g_AI.regime, biasStr, g_AI.lot_mult,
      h1Str, m15Str, g_HudKER, g_HudVwapZ, g_HudOFI,
      spreadPts, atrM5, g_LastRejectReason,
      posCount, netPnL, g_AI.reason
   );
   Comment(hud);
}

//+------------------------------------------------------------------+
//| Expert Initialization & Deinitialization                         |
//+------------------------------------------------------------------+
int OnInit()
{
   if(!symInfo.Name(_Symbol))
      return INIT_FAILED;

   g_MagicNumber = ResolveSymbolMagic();
   trade.SetExpertMagicNumber(g_MagicNumber);
   trade.SetDeviationInPoints(35);

   uint filling = (uint)SymbolInfoInteger(_Symbol, SYMBOL_FILLING_MODE);
   if((filling & SYMBOL_FILLING_IOC) == SYMBOL_FILLING_IOC)
      trade.SetTypeFilling(ORDER_FILLING_IOC);
   else if((filling & SYMBOL_FILLING_FOK) == SYMBOL_FILLING_FOK)
      trade.SetTypeFilling(ORDER_FILLING_FOK);
   else
      trade.SetTypeFilling(ORDER_FILLING_RETURN);

   hATR_M5 = iATR(_Symbol, PERIOD_M5, 14);
   if(hATR_M5 == INVALID_HANDLE)
      return INIT_FAILED;

   MqlDateTime initDt;
   TimeToStruct(TimeTradeServer(), initDt);
   datetime initDayStart = StructToTime(initDt) - (initDt.hour * 3600 + initDt.min * 60 + initDt.sec);
   double todayRealized = 0.0;
   if(HistorySelect(initDayStart, TimeTradeServer() + 60))
   {
      for(int d = 0; d < HistoryDealsTotal(); d++)
      {
         ulong t = HistoryDealGetTicket(d);
         if(t == 0) continue;
         ENUM_DEAL_ENTRY entry = (ENUM_DEAL_ENTRY)HistoryDealGetInteger(t, DEAL_ENTRY);
         if(entry == DEAL_ENTRY_OUT || entry == DEAL_ENTRY_OUT_BY)
         {
            todayRealized += HistoryDealGetDouble(t, DEAL_PROFIT) +
                             HistoryDealGetDouble(t, DEAL_SWAP) +
                             HistoryDealGetDouble(t, DEAL_COMMISSION);
         }
      }
   }
   g_LastDayKey      = initDt.year * 1000 + initDt.day_of_year;
   g_DayStartBalance = AccountInfoDouble(ACCOUNT_BALANCE) - todayRealized;

   if(MQLInfoInteger(MQL_TESTER) && InpUseAIBrain && InpReplayAIHistory)
      LoadHistoricalAICSV(GetCleanSymbol());

   ResetAIDefaults("Initializing...");
   RefreshAIBrainState();

   PrintFormat("[%s] MyTrader97_AITurbo v3.04 Ready | Magic=%I64u | FriClose=%s | AntiHedge=%s",
               _Symbol, g_MagicNumber,
               InpUseFridayClose ? "ON" : "OFF",
               InpAntiHedgingLock ? "ON" : "OFF");
   return INIT_SUCCEEDED;
}

void OnDeinit(const int reason)
{
   if(hATR_M5 != INVALID_HANDLE)
      IndicatorRelease(hATR_M5);
   Comment("");
}

//+------------------------------------------------------------------+
//| Main Tick Execution Loop                                         |
//+------------------------------------------------------------------+
void OnTick()
{
   if(!symInfo.RefreshRates()) return;

   datetime now = TimeTradeServer();
   MqlDateTime dt;
   TimeToStruct(now, dt);
   datetime dayStart = StructToTime(dt) - (dt.hour * 3600 + dt.min * 60 + dt.sec);
   int dayKey = dt.year * 1000 + dt.day_of_year;

   if(dayKey != g_LastDayKey)
   {
      g_LastDayKey      = dayKey;
      g_DayStartBalance = AccountInfoDouble(ACCOUNT_BALANCE);
      g_DailyHaltActive = false;
   }

   double atrBuf[];
   ArraySetAsSeries(atrBuf, true);
   if(CopyBuffer(hATR_M5, 0, 1, 2, atrBuf) < 2) return;
   double atrM5 = atrBuf[0];
   if(atrM5 <= 0.0) return;

   double bid          = symInfo.Bid();
   double ask          = symInfo.Ask();
   double point        = symInfo.Point();
   double spreadPoints = (ask - bid) / MathMax(point, 1e-9);

   double openPnL = 0.0;
   int posCount   = CountOpenPositions(openPnL);

   if(now != g_LastHudTime)
   {
      g_LastHudTime = now;
      UpdateHUD(spreadPoints, atrM5, posCount, openPnL);
   }

   // Toggleable Friday-Only (or Daily if enabled) Flatten Protection
   if(IsForcedFlattenTime(dt))
   {
      g_LastRejectReason = InpUseFridayClose ? "FRIDAY WEEKEND FLAT" : "DAILY SESSION FLAT";
      if(posCount > 0)
         CloseAllPositions(g_LastRejectReason);
      return;
   }

   // Account-Wide Daily Drawdown Kill-Switch
   double balance = AccountInfoDouble(ACCOUNT_BALANCE);
   double equity  = AccountInfoDouble(ACCOUNT_EQUITY);
   double dayLoss = g_DayStartBalance - MathMin(balance, equity);
   if(dayLoss >= g_DayStartBalance * (InpMaxDailyLossPct / 100.0))
   {
      g_DailyHaltActive  = true;
      g_LastRejectReason = "DAILY DD KILL-SWITCH";
      if(posCount > 0)
         CloseAllPositions("Daily Drawdown Limit Reached");
      return;
   }

   // Manage Existing Single Position
   if(posCount > 0)
   {
      g_LastRejectReason = "MANAGING POSITION";
      ManageOpenPosition(atrM5, openPnL);
      return;
   }

   // Toggleable Anti-Hedging Lock: Block new entries if ANY position exists on _Symbol
   if(InpAntiHedgingLock && HasAnySymbolPosition())
   {
      g_LastRejectReason = "ANTI-HEDGE LOCKED";
      return;
   }

   // Evaluate New Entry Only on New M5 Bar Close
   datetime curBarTime = iTime(_Symbol, PERIOD_M5, 0);
   if(curBarTime == g_LastBarTime) return;
   g_LastBarTime = curBarTime;

   RefreshAIBrainState();

   // 1. H1 Macro SuperSmoother
   double closeH1[];
   ArraySetAsSeries(closeH1, true);
   int h1Copied = CopyClose(_Symbol, PERIOD_H1, 0, MathMax(140, InpH1_SuperSmoothPeriod * 4 + 10), closeH1);
   if(h1Copied < 60) return;
   double ssH1_1 = CalcSuperSmoother(closeH1, h1Copied, InpH1_SuperSmoothPeriod, 1);
   double ssH1_2 = CalcSuperSmoother(closeH1, h1Copied, InpH1_SuperSmoothPeriod, 2);
   int h1Trend   = (closeH1[1] > ssH1_1 && ssH1_1 >= ssH1_2) ? 1 :
                   (closeH1[1] < ssH1_1 && ssH1_1 <= ssH1_2) ? -1 : 0;

   // 2. M15 Intermediate Structure SuperSmoother
   double closeM15[];
   ArraySetAsSeries(closeM15, true);
   int m15Copied = CopyClose(_Symbol, PERIOD_M15, 0, MathMax(100, InpM15_SuperSmoothPeriod * 4 + 10), closeM15);
   if(m15Copied < 50) return;
   double ssM15_1 = CalcSuperSmoother(closeM15, m15Copied, InpM15_SuperSmoothPeriod, 1);
   int m15Trend   = (closeM15[1] > ssM15_1) ? 1 : (closeM15[1] < ssM15_1) ? -1 : 0;

   // 3. M5 Execution Precision DSP
   MqlRates m5[];
   ArraySetAsSeries(m5, true);
   int m5Copied = CopyRates(_Symbol, PERIOD_M5, 0, 200, m5);
   if(m5Copied < 60) return;

   double closeM5[], highM5[], lowM5[];
   ArrayResize(closeM5, m5Copied);
   ArrayResize(highM5, m5Copied);
   ArrayResize(lowM5, m5Copied);
   for(int i = 0; i < m5Copied; i++)
   {
      closeM5[i] = m5[i].close;
      highM5[i]  = m5[i].high;
      lowM5[i]   = m5[i].low;
   }

   double ssM5_1 = CalcSuperSmoother(closeM5, m5Copied, InpM5_SuperSmoothPeriod, 1);
   double kPrice = 0.0, kVel = 0.0;
   CalcKalman(closeM5, m5Copied, InpKalmanGain, kPrice, kVel);
   double ker = CalcKER(closeM5, m5Copied, InpKER_Period);

   double sine1 = 0.0, lead1 = 0.0, sine2 = 0.0, lead2 = 0.0;
   if(!CalcHilbertLeadSine(highM5, lowM5, m5Copied, sine1, lead1, sine2, lead2)) return;

   double vwap = 0.0, vwapZ = 0.0, ofi = 0.0;
   if(!CalcSessionVWAPandOFI(m5, m5Copied, vwap, vwapZ, ofi)) return;

   g_HudH1Trend  = h1Trend;
   g_HudM15Trend = m15Trend;
   g_HudKER      = ker;
   g_HudVwapZ    = vwapZ;
   g_HudOFI      = ofi;

   // Entry Gate Checks
   if(g_DailyHaltActive)
   {
      g_LastRejectReason = "DAILY HALT";
      return;
   }
   int activeEndHour = (InpUseFridayClose && dt.day_of_week == FRIDAY) ? InpFridayCutoffHour : InpTradeEndHour;
   if(dt.day_of_week == SATURDAY || dt.day_of_week == SUNDAY ||
      dt.hour < InpTradeStartHour || dt.hour >= activeEndHour)
   {
      g_LastRejectReason = "OUTSIDE SESSION";
      return;
   }
   if(g_LastCloseTime > 0 && (now - g_LastCloseTime) < InpCooldownSeconds)
   {
      g_LastRejectReason = "COOLDOWN";
      return;
   }
   if(InpMaxConsecLosses > 0 && GetTodayConsecutiveLosses(dayStart) >= InpMaxConsecLosses)
   {
      g_LastRejectReason = "STREAK GUARD";
      return;
   }
   if(g_AI.connected && !g_AI.stale && (g_AI.global_pause || g_AI.block_symbol))
   {
      g_LastRejectReason = "AI BLOCKED";
      return;
   }
   if(spreadPoints > InpMaxSpreadPoints && (ask - bid) > (atrM5 * InpMaxSpread_ATR_Ratio))
   {
      g_LastRejectReason = "HIGH SPREAD";
      return;
   }
   if(IsHighImpactNewsActive())
   {
      g_LastRejectReason = "RED NEWS SHIELD";
      return;
   }

   g_LastRejectReason = "SCANNING";
   int    signalDir  = 0;
   string engineTag  = "";
   double tpScaleAdj = 1.0;

   //--- ENGINE B: Momentum Breakout + 3-Bar Fair Value Gap
   if(InpEnableEngineB && ker >= InpBreakout_MinKER && (!g_AI.connected || g_AI.regime != "WHIPSAW_CHOP"))
{
double swingHigh = m5[2].high;
double swingLow  = m5[2].low;
for(int b = 3; b < 2 + InpBreakout_Lookback && b < m5Copied; b++)
{
if(m5[b].high > swingHigh) swingHigh = m5[b].high;
if(m5[b].low  < swingLow)  swingLow  = m5[b].low;
}
double bullFVG = m5[1].low - m5[3].high;
double bearFVG = m5[3].low - m5[1].high;
if(h1Trend == 1 && m15Trend == 1 && kVel > 0.0 && m5[1].close > swingHigh &&
bullFVG >= (atrM5 * InpFVG_MinGap_ATR) && ofi >= InpOFI_MinImpulse)
{
signalDir  = 1;
engineTag  = "MT97v3_FVG_Buy";
tpScaleAdj = 1.15;
}
else if(h1Trend == -1 && m15Trend == -1 && kVel < 0.0 && m5[1].close < swingLow &&
bearFVG >= (atrM5 * InpFVG_MinGap_ATR) && ofi <= -InpOFI_MinImpulse)
{
signalDir  = -1;
engineTag  = "MT97v3_FVG_Sell";
tpScaleAdj = 1.15;
}
}
//--- ENGINE A: Quantum Hilbert LeadSine + Session VWAP Pullback
if(signalDir == 0 && InpEnableEngineA && ker >= InpKER_MinChop && ker <= InpKER_MaxPullback)
{
bool buyTrigger  = (lead2 <= sine2 && lead1 > sine1 && sine1 <= -InpHilbert_Trigger) ||
(m5[1].close > ssM5_1 && vwapZ <= -InpVWAP_EntryZScore && ofi >= InpOFI_MinImpulse);
bool sellTrigger = (lead2 >= sine2 && lead1 < sine1 && sine1 >= InpHilbert_Trigger) ||
(m5[1].close < ssM5_1 && vwapZ >= InpVWAP_EntryZScore && ofi <= -InpOFI_MinImpulse);
if(h1Trend == 1 && m15Trend == 1 && kVel > 0.0 && buyTrigger && ofi > 0.0)
{
signalDir = 1;
engineTag = "MT97v3_DSP_Buy";
}
else if(h1Trend == -1 && m15Trend == -1 && kVel < 0.0 && sellTrigger && ofi < 0.0)
{
signalDir = -1;
engineTag = "MT97v3_DSP_Sell";
}
}
//--- ENGINE C: Asian Range Liquidity Sweep
if(signalDir == 0 && InpEnableEngineC && ker < InpBreakout_MinKER &&
dt.hour >= InpAsianEndHour && dt.hour < InpSweepEndHour)
{
double asianHigh = -1.0, asianLow = 9999999.0;
int asianBars = 0;
for(int k = 2; k < m5Copied; k++)
{
MqlDateTime dtk;
TimeToStruct(m5[k].time, dtk);
if(dtk.year == dt.year && dtk.day_of_year == dt.day_of_year &&
dtk.hour >= InpAsianStartHour && dtk.hour < InpAsianEndHour)
{
if(m5[k].high > asianHigh) asianHigh = m5[k].high;
if(m5[k].low  < asianLow)  asianLow  = m5[k].low;
asianBars++;
}
}
if(asianBars >= 12 && (asianHigh - asianLow) >= atrM5 * 1.1)
{
double lowerWick = MathMin(m5[1].open, m5[1].close) - m5[1].low;
double upperWick = m5[1].high - MathMax(m5[1].open, m5[1].close);
double minWick   = atrM5 * InpSweepMinWick_ATR;
if(h1Trend != -1 && m5[1].low < asianLow && m5[1].close > asianLow &&
lowerWick >= minWick && ofi >= InpOFI_MinImpulse)
{
signalDir  = 1;
engineTag  = "MT97v3_Sweep_Buy";
tpScaleAdj = 0.85;
}
else if(h1Trend != 1 && m5[1].high > asianHigh && m5[1].close < asianHigh &&
upperWick >= minWick && ofi <= -InpOFI_MinImpulse)
{
signalDir  = -1;
engineTag  = "MT97v3_Sweep_Sell";
tpScaleAdj = 0.85;
}
}
}
if(signalDir == 0) return;
// Enforce AI Directional Bias Filter
if(g_AI.connected && !g_AI.stale && g_AI.bias_dir != 0 && signalDir != g_AI.bias_dir)
{
g_LastRejectReason = "AI BIAS FILTERED";
return;
}
// Calculate Hard Initial SL, TP & Tick-Value Risk-Based Lots
int    digits    = symInfo.Digits();
long   stopLevel = SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL);
double minStop   = MathMax(stopLevel * point, 10 * point);
double slDist    = MathMax(atrM5 * InpInitialSL_ATR, minStop);
double tpMult    = ((g_AI.connected && g_AI.tp_mult > 0.5) ? g_AI.tp_mult : InpScalpTP_ATR_Mult) * tpScaleAdj;
double tpDist    = MathMax(atrM5 * tpMult, minStop);
double lots      = CalcRiskBasedLots(slDist, g_AI.lot_mult);
if(signalDir == 1)
{
double sl = NormalizeDouble(ask - slDist, digits);
double tp = NormalizeDouble(ask + tpDist, digits);
if(trade.Buy(lots, _Symbol, ask, sl, tp, engineTag))
{
g_PartialDonePosId = 0;
g_LastRejectReason = "EXECUTED BUY";
}
}
else if(signalDir == -1)
{
double sl = NormalizeDouble(bid + slDist, digits);
double tp = NormalizeDouble(bid - tpDist, digits);
if(trade.Sell(lots, _Symbol, bid, sl, tp, engineTag))
{
g_PartialDonePosId = 0;
g_LastRejectReason = "EXECUTED SELL";
}
}
}
//+------------------------------------------------------------------+
//| Genetic Optimization Fitness Function (Strategy Tester)          |
//+------------------------------------------------------------------+
double OnTester()
{
double profit = TesterStatistics(STAT_PROFIT);
double pf     = TesterStatistics(STAT_PROFIT_FACTOR);
double ddPct  = TesterStatistics(STAT_EQUITY_DDREL_PERCENT);
double trades = TesterStatistics(STAT_TRADES);
if(profit <= 0.0 || trades < 25.0 || pf <= 1.15 || ddPct > 20.0)
return 0.0;
double tradeFactor = MathMin(trades / 60.0, 3.0);
double ddPenalty   = MathMax(ddPct, 1.5);
return (profit * pf * tradeFactor) / ddPenalty;
}
//+------------------------------------------------------------------+