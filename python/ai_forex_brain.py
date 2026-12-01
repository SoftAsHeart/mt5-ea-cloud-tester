import os
import json
import time
import math
import requests
import numpy as np
import MetaTrader5 as mt5
from datetime import datetime, timezone, timedelta

# ==============================================================================
# 1. CONFIGURATION (Exness MT5 Terminal Data Path Pre-Set)
# ==============================================================================
MT5_FILES_DIR = r"C:\Users\opc\AppData\Roaming\MetaQuotes\Terminal\53785E099C927DB68A545C249CDBCE06\MQL5\Files"
OUTPUT_JSON   = os.path.join(MT5_FILES_DIR, "ai_regime.json")

# Load rotated Gemini API key from Windows Environment Variable:
# Run in CMD: setx GEMINI_API_KEY "your_new_rotated_key"
GEMINI_API_KEY = os.environ.get("AQ.Ab8RN6LMypRVwKiH7P719gxnF4lh4yfn9UzQKEhTsXmFJ8cg4A", "").strip()
GEMINI_MODEL   = "gemini-2.5-flash"

FAST_LOOP_SECONDS    = 10      # 10s quant strength, regime & open-position audit interval
MACRO_LOOP_SECONDS   = 1800    # Gemini AI institutional macro & central-bank scan (30 mins)
MAX_PORTFOLIO_DD     = 5.5     # Global floating drawdown emergency flat threshold (%)
MAX_NET_CCY_EXPOSURE = 2       # Max net directional baskets in same currency (e.g., +2 Net USD)

CORE_SYMBOLS = ["USDJPY", "EURUSD", "USDCAD", "AUDJPY", "EURJPY", "GBPUSD", "XAUUSD"]
CURRENCIES   = ["USD", "JPY", "EUR", "GBP", "CAD", "AUD", "CHF", "NZD"]
STRENGTH_PAIRS = [
    "EURUSD", "GBPUSD", "AUDUSD", "NZDUSD", "USDCAD", "USDCHF", "USDJPY",
    "EURJPY", "GBPJPY", "AUDJPY", "CADJPY", "CHFJPY", "NZDJPY",
    "EURGBP", "EURAUD", "EURCAD", "EURCHF", "GBPAUD", "GBPCAD", "GBPCHF",
    "AUDCAD", "AUDCHF", "AUDNZD", "CADCHF", "NZDCAD", "NZDCHF"
]

MAGIC_MAP = {
    20260971: "USDJPY",
    20260972: "EURUSD",
    20260973: "USDCAD",
    20260974: "AUDJPY",
    20260975: "EURJPY",
    20260976: "GBPUSD",
    20260977: "XAUUSD",
}

g_symbol_suffix = ""
g_last_macro_ts = 0.0
g_macro_cache   = {}

# ==============================================================================
# 2. MT5 SYMBOL RESOLVER & LIVE MARKET TELEMETRY
# ==============================================================================
def detect_symbol_suffix():
    global g_symbol_suffix
    for s in ["", "m", "c", ".", "#"]:
        info = mt5.symbol_info("USDJPY" + s)
        if info is not None:
            g_symbol_suffix = s
            print(f"[INIT] Detected broker symbol suffix: '{g_symbol_suffix}'")
            return
    print("[WARN] Defaulting symbol suffix to empty string.")

def broker_sym(clean_sym: str) -> str:
    return clean_sym + g_symbol_suffix

def ensure_symbols_selected():
    for base in set(CORE_SYMBOLS + STRENGTH_PAIRS):
        sym = broker_sym(base)
        mt5.symbol_select(sym, True)

# ==============================================================================
# 3. ENGINE A: REAL-TIME 8-CURRENCY STRENGTH & VOLATILITY REGIME CLASSIFIER
# ==============================================================================
def compute_currency_strength() -> dict:
    scores = {c: [] for c in CURRENCIES}
    for base_pair in STRENGTH_PAIRS:
        sym = broker_sym(base_pair)
        rates = mt5.copy_rates_from_pos(sym, mt5.TIMEFRAME_H1, 0, 12)
        if rates is None or len(rates) < 12:
            continue
        closes = np.array([r["close"] for r in rates], dtype=float)
        highs  = np.array([r["high"] for r in rates], dtype=float)
        lows   = np.array([r["low"] for r in rates], dtype=float)

        tr = np.maximum(highs[1:] - lows[1:], np.abs(highs[1:] - closes[:-1]))
        atr = np.mean(tr) if np.mean(tr) > 0 else 1e-9

        mom_1h  = (closes[-1] - closes[-2]) / atr
        mom_4h  = (closes[-1] - closes[-5]) / (atr * 2.0)
        mom_12h = (closes[-1] - closes[0])  / (atr * 3.5)
        norm_move = 0.50 * mom_1h + 0.30 * mom_4h + 0.20 * mom_12h

        b_ccy = base_pair[:3]
        q_ccy = base_pair[3:6]
        if b_ccy in scores:
            scores[b_ccy].append(norm_move)
        if q_ccy in scores:
            scores[q_ccy].append(-norm_move)

    return {c: (float(np.mean(v)) if v else 0.0) for c, v in scores.items()}

def classify_symbol_regime(clean_sym: str) -> dict:
    sym = broker_sym(clean_sym)
    rates_m5 = mt5.copy_rates_from_pos(sym, mt5.TIMEFRAME_M5, 0, 60)
    rates_h1 = mt5.copy_rates_from_pos(sym, mt5.TIMEFRAME_H1, 0, 48)

    if rates_m5 is None or len(rates_m5) < 40 or rates_h1 is None or len(rates_h1) < 24:
        return {"regime": "NORMAL", "ker_m5": 0.35, "atr_ratio": 1.0, "h1_slope": 0.0}

    c_m5 = np.array([r["close"] for r in rates_m5], dtype=float)
    h_m5 = np.array([r["high"] for r in rates_m5], dtype=float)
    l_m5 = np.array([r["low"] for r in rates_m5], dtype=float)

    net_move = abs(c_m5[-1] - c_m5[-13])
    sum_vol  = np.sum(np.abs(np.diff(c_m5[-13:])))
    ker_m5   = float(net_move / sum_vol) if sum_vol > 1e-10 else 0.0

    tr_m5 = np.maximum(h_m5[1:] - l_m5[1:], np.abs(h_m5[1:] - c_m5[:-1]))
    atr_fast = np.mean(tr_m5[-6:])
    atr_slow = np.mean(tr_m5[-36:])
    atr_ratio = float(atr_fast / atr_slow) if atr_slow > 1e-10 else 1.0

    c_h1 = np.array([r["close"] for r in rates_h1], dtype=float)
    h1_slope = float((c_h1[-1] - c_h1[-8]) / max(np.std(c_h1[-24:]), 1e-9))

    if atr_ratio > 1.95 and ker_m5 < 0.22:
        regime = "WHIPSAW_CHOP"
    elif ker_m5 >= 0.45 and abs(h1_slope) >= 0.60:
        regime = "TREND_RUNNER"
    elif ker_m5 < 0.22:
        regime = "WHIPSAW_CHOP"
    else:
        regime = "MEAN_REVERT"

    return {
        "regime": regime,
        "ker_m5": round(ker_m5, 3),
        "atr_ratio": round(atr_ratio, 2),
        "h1_slope": round(h1_slope, 2)
    }

def compute_rolling_pf() -> dict:
    deals = mt5.history_deals_get(datetime.now() - timedelta(days=14), datetime.now())
    perf = {s: {"trades": 0, "pf": 1.25, "net": 0.0} for s in CORE_SYMBOLS}
    if not deals:
        return perf

    by_magic = {m: [] for m in MAGIC_MAP}
    for d in deals:
        if d.magic in by_magic and d.entry == mt5.DEAL_ENTRY_OUT:
            by_magic[d.magic].append(d.profit + d.commission + d.swap)

    for magic, sym in MAGIC_MAP.items():
        pnl = by_magic[magic][-25:]
        if len(pnl) >= 5:
            wins = sum(x for x in pnl if x > 0)
            loss = abs(sum(x for x in pnl if x < 0))
            pf = (wins / loss) if loss > 0 else 2.50
            perf[sym] = {"trades": len(pnl), "pf": round(pf, 2), "net": round(sum(pnl), 2)}
    return perf

# ==============================================================================
# 4. ENGINE B: GEMINI AI INSTITUTIONAL MACRO & BANK-FLOW ANALYST
# ==============================================================================
def query_gemini_macro(strength: dict, regimes: dict, perf: dict, open_baskets: dict) -> dict:
    if not GEMINI_API_KEY or "PASTE_" in GEMINI_API_KEY:
        return {}

    now_utc = datetime.now(timezone.utc).strftime("%Y-%m-%d %H:%M UTC (%A)")
    prompt = f"""
You are an institutional FX & Gold quantitative macro risk desk supervising a multi-engine M5 algorithmic trader on Exness.
Current Time: {now_utc}
Live 8-Currency Relative Strength (positive = strong, negative = weak): {json.dumps(strength)}
Live Symbol Regimes (KER & Volatility): {json.dumps(regimes)}
14-Day Rolling Performance: {json.dumps(perf)}
Currently Open Positions by Symbol: {json.dumps(open_baskets)}

Analyze central-bank divergence (Fed, BoJ, ECB, BoE, BoC, RBA), institutional liquidity windows (Tokyo/London/NY fixes), and live currency strength alignment.
Return ONLY valid JSON (no markdown fences) with keys for each symbol in {CORE_SYMBOLS}:
{{
  "USDJPY": {{"macro_bias": "BOTH|BUY_ONLY|SELL_ONLY|BLOCK", "risk_scale": 0.0-1.3, "exit_directive": "HOLD|TIGHTEN_TRAIL|SCRATCH_EXIT", "note": "short reason"}}
}}
Rules:
- Prefer "BOTH", "BUY_ONLY", or "SELL_ONLY" with scaled risk (0.45 - 1.25) instead of "BLOCK" unless extreme event risk is imminent.
- If an open basket opposes strong institutional currency divergence, set exit_directive to "TIGHTEN_TRAIL" or "SCRATCH_EXIT".
"""

    headers = {"Content-Type": "application/json"}
    if GEMINI_API_KEY.startswith("AQ."):
        url = f"https://aiplatform.googleapis.com/v1/publishers/google/models/{GEMINI_MODEL}:generateContent"
        headers["x-goog-api-key"] = GEMINI_API_KEY
    else:
        url = f"https://generativelanguage.googleapis.com/v1beta/models/{GEMINI_MODEL}:generateContent?key={GEMINI_API_KEY}"

    payload = {
        "contents": [{"role": "user", "parts": [{"text": prompt}]}],
        "generationConfig": {"temperature": 0.15, "responseMimeType": "application/json"}
    }

    try:
        resp = requests.post(url, headers=headers, json=payload, timeout=15)
        if resp.status_code != 200:
            print(f"[AI WARN] Gemini HTTP {resp.status_code}: {resp.text[:140]}")
            return {}
        data = resp.json()
        raw_text = data["candidates"][0]["content"]["parts"][0]["text"].strip()
        return json.loads(raw_text)
    except Exception as e:
        print(f"[AI WARN] Gemini call skipped ({e}) - continuing with Quant Engine.")
        return {}

# ==============================================================================
# 5. DECISION FUSION, NET CORRELATION & ATOMIC JSON WRITER FOR MQL5
# ==============================================================================
def get_open_baskets() -> dict:
    positions = mt5.positions_get()
    baskets = {s: {"count": 0, "side": "NONE", "pnl": 0.0} for s in CORE_SYMBOLS}
    if not positions:
        return baskets

    for p in positions:
        clean = p.symbol.replace(g_symbol_suffix, "") if g_symbol_suffix else p.symbol
        if clean in baskets:
            baskets[clean]["count"] += 1
            baskets[clean]["side"] = "BUY" if p.type == mt5.POSITION_TYPE_BUY else "SELL"
            baskets[clean]["pnl"] = round(baskets[clean]["pnl"] + p.profit + p.swap, 2)
    return baskets

def compute_net_currency_exposure(open_baskets: dict) -> dict:
    """Calculates signed directional exposure (+1 long ccy, -1 short ccy) across open baskets."""
    net = {c: 0 for c in CURRENCIES}
    for sym, info in open_baskets.items():
        if info["count"] == 0:
            continue
        sign = 1 if info["side"] == "BUY" else -1
        if sym == "XAUUSD":
            net["USD"] -= sign
        else:
            base_c, quote_c = sym[:3], sym[3:6]
            if base_c in net:
                net[base_c] += sign
            if quote_c in net:
                net[quote_c] -= sign
    return net

def build_and_write_regime_json():
    global g_last_macro_ts, g_macro_cache

    acc = mt5.account_info()
    if acc is None:
        print("[ERR] Cannot read MT5 account info. Ensure terminal is logged in.")
        return

    floating_dd_pct = ((acc.balance - acc.equity) / max(acc.balance, 1.0)) * 100.0
    global_halt = floating_dd_pct >= MAX_PORTFOLIO_DD

    strength     = compute_currency_strength()
    regimes      = {s: classify_symbol_regime(s) for s in CORE_SYMBOLS}
    perf         = compute_rolling_pf()
    open_baskets = get_open_baskets()
    net_ccy_exp  = compute_net_currency_exposure(open_baskets)

    now_ts = time.time()
    if (now_ts - g_last_macro_ts) >= MACRO_LOOP_SECONDS:
        ai_res = query_gemini_macro(strength, regimes, perf, open_baskets)
        if ai_res:
            g_macro_cache = ai_res
            g_last_macro_ts = now_ts
            print("[AI] Gemini institutional macro matrix refreshed.")

    ranked = sorted(strength.items(), key=lambda x: x[1], reverse=True)
    top_strong = {c for c, _ in ranked[:3]}

    decisions = {}
    for sym in CORE_SYMBOLS:
        reg_info = regimes[sym]
        regime   = reg_info["regime"]
        ker_val  = reg_info["ker_m5"]
        ai_sym   = g_macro_cache.get(sym, {})

        bias          = ai_sym.get("macro_bias", "BOTH")
        risk_mult     = float(ai_sym.get("risk_scale", 1.0))
        exit_action   = ai_sym.get("exit_directive", "HOLD")
        disable_hedge = False
        note          = ai_sym.get("note", f"{regime} | KER {ker_val}")

        # 1. XAUUSD Safe-Haven & USD Inverse Macro Bias
        if sym == "XAUUSD":
            gold_score = -(0.70 * strength.get("USD", 0.0) + 0.30 * strength.get("JPY", 0.0))
            if gold_score >= 0.38 and bias == "BOTH":
                bias = "BUY_ONLY"
                note = f"Gold Safe-Haven Bull ({gold_score:+.2f})"
            elif gold_score <= -0.38 and bias == "BOTH":
                bias = "SELL_ONLY"
                note = f"USD/JPY Strength Gold Bear ({gold_score:+.2f})"

            if open_baskets[sym]["count"] == 0:
                if bias == "BUY_ONLY" and net_ccy_exp.get("USD", 0) <= -MAX_NET_CCY_EXPOSURE:
                    bias = "BLOCK"
                    note = "Max Net Short-USD Exposure Reached"
                elif bias == "SELL_ONLY" and net_ccy_exp.get("USD", 0) >= MAX_NET_CCY_EXPOSURE:
                    bias = "BLOCK"
                    note = "Max Net Long-USD Exposure Reached"

        # 2. Forex Currency Strength Alignment & Net Directional Correlation Filter
        else:
            base_c, quote_c = sym[:3], sym[3:6]
            diff = strength.get(base_c, 0.0) - strength.get(quote_c, 0.0)

            if diff >= 0.42 and base_c in top_strong:
                if bias == "BOTH":
                    bias = "BUY_ONLY"
            elif diff <= -0.42 and quote_c in top_strong:
                if bias == "BOTH":
                    bias = "SELL_ONLY"

            if open_baskets[sym]["count"] == 0:
                can_buy  = (net_ccy_exp.get(base_c, 0) < MAX_NET_CCY_EXPOSURE) and (net_ccy_exp.get(quote_c, 0) > -MAX_NET_CCY_EXPOSURE)
                can_sell = (net_ccy_exp.get(base_c, 0) > -MAX_NET_CCY_EXPOSURE) and (net_ccy_exp.get(quote_c, 0) < MAX_NET_CCY_EXPOSURE)

                if not can_buy and not can_sell:
                    bias = "BLOCK"
                    note = f"Net {base_c}/{quote_c} Exposure Cap"
                elif not can_buy and bias in ("BOTH", "BUY_ONLY"):
                    bias = "SELL_ONLY" if bias == "BOTH" else "BLOCK"
                    note = f"Net Long {base_c} Capped"
                elif not can_sell and bias in ("BOTH", "SELL_ONLY"):
                    bias = "BUY_ONLY" if bias == "BOTH" else "BLOCK"
                    note = f"Net Short {base_c} Capped"

        # 3. Regime-Adaptive Scaling (Trade Chop Safely Instead of Hard Blocking)
        if regime == "WHIPSAW_CHOP":
            tp_mult       = 2.15
            hedge_mult    = 4.20
            disable_hedge = True
            if ker_val < 0.14:
                bias = "BLOCK"
                note = f"Dead Chop (KER {ker_val})"
            else:
                risk_mult = min(risk_mult, 0.45)
                note = f"Chop Scalp Mode (No Hedge | KER {ker_val})"
        elif regime == "TREND_RUNNER":
            tp_mult    = 3.90
            hedge_mult = 3.10
            risk_mult  = min(1.30, risk_mult * 1.15)
        else:
            tp_mult    = 3.15
            hedge_mult = 3.45

        # 4. Rolling Profit Factor Throttle
        if perf[sym]["trades"] >= 8 and perf[sym]["pf"] < 0.90:
            risk_mult *= 0.50
            note = f"PF Throttle ({perf[sym]['pf']})"

        # 5. Mid-Trade AI Exit Protection
        if open_baskets[sym]["count"] > 0 and sym != "XAUUSD":
            base_c, quote_c = sym[:3], sym[3:6]
            diff = strength.get(base_c, 0.0) - strength.get(quote_c, 0.0)
            side = open_baskets[sym]["side"]
            if (side == "BUY" and diff < -0.80) or (side == "SELL" and diff > 0.80):
                exit_action = "TIGHTEN_TRAIL"
                note = "Counter-strength shift: tightening trail"

        decisions[sym] = {
            "bias": bias,
            "regime": regime,
            "risk_mult": round(max(0.0, min(1.5, risk_mult)), 2),
            "tp_mult": round(tp_mult, 2),
            "hedge_mult": round(hedge_mult, 2),
            "disable_hedge": disable_hedge,
            "exit_action": exit_action,
            "reason": str(note)[:48]
        }

    payload = {
        "unix_timestamp": int(time.time()),
        "utc_time": datetime.now(timezone.utc).strftime("%Y-%m-%d %H:%M:%S UTC"),
        "balance": round(acc.balance, 2),
        "equity": round(acc.equity, 2),
        "floating_dd_pct": round(floating_dd_pct, 2),
        "global_halt": global_halt,
        "net_ccy_exposure": net_ccy_exp,
        "currency_strength": {k: round(v, 3) for k, v in ranked},
        "symbols": decisions
    }

    os.makedirs(MT5_FILES_DIR, exist_ok=True)
    tmp_path = OUTPUT_JSON + ".tmp"
    with open(tmp_path, "w", encoding="utf-8") as f:
        json.dump(payload, f, indent=2)
    os.replace(tmp_path, OUTPUT_JSON)

    top_str = ", ".join([f"{k}:{v:+.2f}" for k, v in ranked[:3]])
    bot_str = ", ".join([f"{k}:{v:+.2f}" for k, v in ranked[-3:]])
    print(f"[{payload['utc_time']}] Eq: {acc.equity:.2f} | DD: {floating_dd_pct:.2f}% | Strong: [{top_str}] | Weak: [{bot_str}]")

# ==============================================================================
# 6. MAIN REAL-TIME DAEMON LOOP
# ==============================================================================
def main():
    if not mt5.initialize():
        raise RuntimeError(f"MT5 initialize() failed: {mt5.last_error()}")

    detect_symbol_suffix()
    ensure_symbols_selected()
    if not GEMINI_API_KEY:
        print("[WARN] GEMINI_API_KEY env var not set - running Quant + Regime Engine only.")
    print(f"[READY] Writing live AI regime bridge (10s loop) to: {OUTPUT_JSON}")

    try:
        while True:
            build_and_write_regime_json()
            time.sleep(FAST_LOOP_SECONDS)
    except KeyboardInterrupt:
        print("\n[STOP] AI Forex Brain stopped by user.")
    finally:
        mt5.shutdown()

if __name__ == "__main__":
    main()
