import os
import json
import time
import sqlite3
import requests
import MetaTrader5 as mt5
from datetime import datetime, timezone, timedelta

# ==============================================================================
# 1. CONFIGURATION (Always-Free Oracle VPS + Exness MT5 Paths)
# ==============================================================================
BASE_DIR      = r"C:\AI_Forex_Brain"
MT5_FILES_DIR = r"C:\Users\opc\AppData\Roaming\MetaQuotes\Terminal\53785E099C927DB68A545C249CDBCE06\MQL5\Files"
REGIME_JSON   = os.path.join(MT5_FILES_DIR, "ai_regime.json")
DB_PATH       = os.path.join(BASE_DIR, "mt97_trade_journal.db")
REPORT_DIR    = os.path.join(BASE_DIR, "weekly_audits")

# Load Gemini API key securely from OS environment variable (setx GEMINI_API_KEY "AQ.Ab8RN6LMypRVwKiH7P719gxnF4lh4yfn9UzQKEhTsXmFJ8cg4A")
GEMINI_API_KEY = os.environ.get("GEMINI_API_KEY", "").strip()
GEMINI_MODEL   = "gemini-2.5-flash"

POLL_SECONDS   = 20      # Lightweight 20s poll (near-zero CPU/RAM on Always-Free VPS)
AUDIT_DAY_UTC  = 4       # Friday (0=Mon .. 4=Fri)
AUDIT_HOUR_UTC = 21      # 21:30 UTC (after NY close / before weekend)

# Combined Magic Number Attribution for MT97 (7 pairs) + MT95 (4 pairs)
MAGIC_MAP = {
    20260971: ("MT97", "USDJPY"),
    20260972: ("MT97", "EURUSD"),
    20260973: ("MT97", "USDCAD"),
    20260974: ("MT97", "AUDJPY"),
    20260975: ("MT97", "EURJPY"),
    20260976: ("MT97", "GBPUSD"),
    20260977: ("MT97", "XAUUSD"),
    95001:    ("MT95", "AUTO_SYMBOL"),
    95002:    ("MT95", "AUTO_SYMBOL"),
    95003:    ("MT95", "AUTO_SYMBOL"),
    95004:    ("MT95", "AUTO_SYMBOL"),
    9501:     ("MT95", "AUTO_SYMBOL"),
    9502:     ("MT95", "AUTO_SYMBOL"),
    9503:     ("MT95", "AUTO_SYMBOL"),
    9504:     ("MT95", "AUTO_SYMBOL"),
}

g_last_audit_week = ""

# ==============================================================================
# 2. SQLITE DATABASE SCHEMA & WAL-MODE INITIALIZATION (CRASH-SAFE)
# ==============================================================================
def init_db() -> sqlite3.Connection:
    os.makedirs(BASE_DIR, exist_ok=True)
    os.makedirs(REPORT_DIR, exist_ok=True)
    conn = sqlite3.connect(DB_PATH, timeout=30)
    conn.execute("PRAGMA journal_mode=WAL;")
    conn.execute("PRAGMA synchronous=NORMAL;")

    conn.execute("""
        CREATE TABLE IF NOT EXISTS open_snapshots (
            position_id     INTEGER PRIMARY KEY,
            bot_id          TEXT,
            symbol          TEXT,
            magic           INTEGER,
            side            TEXT,
            volume          REAL,
            open_price      REAL,
            open_time_utc   TEXT,
            session_name    TEXT,
            ai_regime       TEXT,
            ai_bias         TEXT,
            ai_risk_mult    REAL,
            ai_reason       TEXT,
            spread_points   INTEGER
        )
    """)

    conn.execute("""
        CREATE TABLE IF NOT EXISTS closed_trades (
            deal_ticket     INTEGER PRIMARY KEY,
            position_id     INTEGER,
            bot_id          TEXT,
            symbol          TEXT,
            magic           INTEGER,
            side            TEXT,
            volume          REAL,
            open_price      REAL,
            close_price     REAL,
            open_time_utc   TEXT,
            close_time_utc  TEXT,
            duration_mins   REAL,
            session_name    TEXT,
            ai_regime       TEXT,
            ai_bias         TEXT,
            ai_risk_mult    REAL,
            ai_reason       TEXT,
            profit          REAL,
            commission      REAL,
            swap            REAL,
            net_pnl         REAL,
            close_reason    TEXT
        )
    """)

    # Seamless schema migration for existing SQLite databases missing bot_id
    for table in ("open_snapshots", "closed_trades"):
        cur = conn.execute(f"PRAGMA table_info({table})")
        cols = [row[1] for row in cur.fetchall()]
        if "bot_id" not in cols:
            conn.execute(f"ALTER TABLE {table} ADD COLUMN bot_id TEXT DEFAULT 'MT97';")

    conn.commit()
    return conn

# ==============================================================================
# 3. HELPER FUNCTIONS (SAFE AI JSON READER & SYMBOL/BOT RESOLVER)
# ==============================================================================
def read_live_ai_state() -> dict:
    try:
        if not os.path.exists(REGIME_JSON):
            return {}
        with open(REGIME_JSON, "r", encoding="utf-8") as f:
            return json.load(f)
    except Exception:
        return {}

def get_trading_session(utc_dt: datetime) -> str:
    h = utc_dt.hour
    if 0 <= h < 7:
        return "TOKYO_ASIA"
    elif 7 <= h < 12:
        return "LONDON_OPEN"
    elif 12 <= h < 17:
        return "LONDON_NY_OVERLAP"
    elif 17 <= h < 21:
        return "NEW_YORK_PM"
    return "ROLLOVER_DEADZONE"

def clean_symbol(raw_sym: str) -> str:
    s = raw_sym.upper()
    if len(s) > 6 and s[-1] in ("M", "C", ".", "#"):
        s = s[:-1]
    return s

def resolve_bot_and_symbol(magic: int, raw_sym: str) -> tuple[str, str]:
    bot_id, mapped_sym = MAGIC_MAP.get(magic, ("UNKNOWN", "AUTO_SYMBOL"))
    sym = clean_symbol(raw_sym) if mapped_sym == "AUTO_SYMBOL" else mapped_sym
    return bot_id, sym

# ==============================================================================
# 4. LIVE POSITION SNAPSHOTTER (CAPTURES AI CONTEXT AT ENTRY)
# ==============================================================================
def capture_open_positions(conn: sqlite3.Connection):
    positions = mt5.positions_get()
    if not positions:
        return

    ai_data = read_live_ai_state()
    ai_symbols = ai_data.get("symbols", {})

    cur = conn.cursor()
    for p in positions:
        if p.magic not in MAGIC_MAP:
            continue

        cur.execute("SELECT 1 FROM open_snapshots WHERE position_id = ?", (p.identifier,))
        if cur.fetchone() is not None:
            continue

        bot_id, sym = resolve_bot_and_symbol(p.magic, p.symbol)
        sym_ai = ai_symbols.get(sym, {}) if bot_id == "MT97" else {}
        open_dt = datetime.fromtimestamp(p.time, tz=timezone.utc)
        sym_info = mt5.symbol_info(p.symbol)
        spread_pts = int(sym_info.spread) if sym_info else 0

        default_regime = "STANDALONE" if bot_id == "MT97" else "MT95_DSP"
        default_reason = "No AI JSON" if bot_id == "MT97" else "MyTrader95 Turbo DSP"

        cur.execute("""
            INSERT OR IGNORE INTO open_snapshots (
                position_id, bot_id, symbol, magic, side, volume, open_price,
                open_time_utc, session_name, ai_regime, ai_bias,
                ai_risk_mult, ai_reason, spread_points
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        """, (
            p.identifier,
            bot_id,
            sym,
            p.magic,
            "BUY" if p.type == mt5.POSITION_TYPE_BUY else "SELL",
            float(p.volume),
            float(p.price_open),
            open_dt.strftime("%Y-%m-%d %H:%M:%S"),
            get_trading_session(open_dt),
            sym_ai.get("regime", default_regime),
            sym_ai.get("bias", "BOTH"),
            float(sym_ai.get("risk_mult", 1.0)),
            str(sym_ai.get("reason", default_reason))[:64],
            spread_pts
        ))
        side_str = "BUY" if p.type == 0 else "SELL"
        print(f"[JOURNAL ENTRY] [{bot_id}] #{p.identifier} {sym} ({side_str} {p.volume}) | Regime: {sym_ai.get('regime', default_regime)}")
    conn.commit()

# ==============================================================================
# 5. CLOSED DEAL RECONCILER (MATCHES EXIT TO ENTRY SNAPSHOT)
# ==============================================================================
def sync_closed_deals(conn: sqlite3.Connection):
    from_dt = datetime.now(timezone.utc) - timedelta(days=7)
    to_dt   = datetime.now(timezone.utc) + timedelta(hours=2)
    deals = mt5.history_deals_get(from_dt, to_dt)
    if not deals:
        return

    cur = conn.cursor()
    for d in deals:
        if d.magic not in MAGIC_MAP or d.entry != mt5.DEAL_ENTRY_OUT:
            continue

        cur.execute("SELECT 1 FROM closed_trades WHERE deal_ticket = ?", (d.ticket,))
        if cur.fetchone() is not None:
            continue

        cur.execute("""
            SELECT bot_id, symbol, side, open_price, open_time_utc, session_name,
                   ai_regime, ai_bias, ai_risk_mult, ai_reason
            FROM open_snapshots WHERE position_id = ?
        """, (d.position_id,))
        snap = cur.fetchone()

        close_dt = datetime.fromtimestamp(d.time, tz=timezone.utc)
        bot_id, sym = resolve_bot_and_symbol(d.magic, d.symbol)

        if snap:
            snap_bot, sym, side, open_price, open_time_str, session_name, ai_regime, ai_bias, ai_risk_mult, ai_reason = snap
            bot_id = snap_bot or bot_id
            open_dt = datetime.strptime(open_time_str, "%Y-%m-%d %H:%M:%S").replace(tzinfo=timezone.utc)
            dur_mins = round(max((close_dt - open_dt).total_seconds() / 60.0, 0.1), 1)
        else:
            side = "SELL" if d.type == mt5.DEAL_TYPE_BUY else "BUY"
            open_price = 0.0
            open_time_str = close_dt.strftime("%Y-%m-%d %H:%M:%S")
            session_name = get_trading_session(close_dt)
            ai_regime = "UNKNOWN" if bot_id == "MT97" else "MT95_DSP"
            ai_bias = "BOTH"
            ai_risk_mult = 1.0
            ai_reason = "Opened before journal started"
            dur_mins = 0.0

        net_pnl = round(float(d.profit + d.commission + d.swap), 2)
        cur.execute("""
            INSERT OR IGNORE INTO closed_trades (
                deal_ticket, position_id, bot_id, symbol, magic, side, volume,
                open_price, close_price, open_time_utc, close_time_utc,
                duration_mins, session_name, ai_regime, ai_bias,
                ai_risk_mult, ai_reason, profit, commission, swap,
                net_pnl, close_reason
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        """, (
            d.ticket,
            d.position_id,
            bot_id,
            sym,
            d.magic,
            side,
            float(d.volume),
            float(open_price),
            float(d.price),
            open_time_str,
            close_dt.strftime("%Y-%m-%d %H:%M:%S"),
            dur_mins,
            session_name,
            ai_regime,
            ai_bias,
            ai_risk_mult,
            ai_reason,
            round(float(d.profit), 2),
            round(float(d.commission), 2),
            round(float(d.swap), 2),
            net_pnl,
            str(d.comment)[:48]
        ))
        cur.execute("DELETE FROM open_snapshots WHERE position_id = ?", (d.position_id,))
        print(f"[JOURNAL EXIT] [{bot_id}] #{d.ticket} {sym} {side} | Net PnL: {net_pnl:+.2f} | Regime: {ai_regime} | Session: {session_name}")
    conn.commit()

# ==============================================================================
# 6. WEEKLY GEMINI AI SELF-CALIBRATION & PORTFOLIO CORRELATION AUDITOR
# ==============================================================================
def run_weekly_ai_audit(conn: sqlite3.Connection, force: bool = False):
    global g_last_audit_week
    now_utc = datetime.now(timezone.utc)
    week_key = now_utc.strftime("%Y-W%W")

    if not force:
        if now_utc.weekday() != AUDIT_DAY_UTC or now_utc.hour < AUDIT_HOUR_UTC:
            return
        if g_last_audit_week == week_key:
            return

    cur = conn.cursor()
    since_str = (now_utc - timedelta(days=7)).strftime("%Y-%m-%d %H:%M:%S")
    cur.execute("""
        SELECT COALESCE(bot_id, 'MT97') as bot, symbol, ai_regime, session_name,
               COUNT(*) as trades,
               SUM(CASE WHEN net_pnl > 0 THEN 1 ELSE 0 END) as wins,
               ROUND(SUM(net_pnl), 2) as net_pnl,
               ROUND(AVG(duration_mins), 1) as avg_mins
        FROM closed_trades
        WHERE close_time_utc >= ?
        GROUP BY bot, symbol, ai_regime, session_name
        ORDER BY bot ASC, net_pnl ASC
    """, (since_str,))
    rows = cur.fetchall()

    if not rows:
        g_last_audit_week = week_key
        print(f"[AUDIT {week_key}] No closed trades in past 7 days to audit.")
        return

    summary_lines = [
        f"Bot={r[0]} | Symbol={r[1]} | Regime={r[2]} | Session={r[3]} | Trades={r[4]} | Wins={r[5]} | NetPnL={r[6]} | AvgMins={r[7]}"
        for r in rows
    ]
    table_text = "\n".join(summary_lines)
    report_path = os.path.join(REPORT_DIR, f"Weekly_AI_Audit_{week_key}.md")

    ai_analysis = "GEMINI_API_KEY environment variable not set - raw SQLite breakdown saved below."
    if GEMINI_API_KEY and "PASTE_" not in GEMINI_API_KEY:
        prompt = (
            "You are a senior quantitative FX & Gold portfolio auditor reviewing weekly results across two automated EAs "
            "(MT97_AITurbo across 7 pairs and MT95_TurboDSP across 4 pairs) on an Exness $5,000 account.\n"
            f"Weekly Breakdown:\n{table_text}\n\n"
            "Provide a concise, actionable Markdown report with:\n"
            "1. Bot-by-bot (MT97 vs MT95) and symbol/regime/session performance comparison, flagging any overlapping symbol correlation.\n"
            "2. Exact MQL5 .set parameter adjustments (only among InpKER_MinChop, InpVWAP_EntryZScore, InpScalpTP_ATR_Mult, "
            "InpBreakEven_ATR, InpHedgeTrigger_ATR, or InpBaseLotPer5k) for any underperforming MT97 symbol.\n"
            "3. Specific session, regime, or cross-bot exposure rules to refine in ai_forex_brain.py for next week."
        )
        headers = {"Content-Type": "application/json"}
        if GEMINI_API_KEY.startswith("AQ."):
            url = f"https://aiplatform.googleapis.com/v1/publishers/google/models/{GEMINI_MODEL}:generateContent"
            headers["x-goog-api-key"] = GEMINI_API_KEY
        else:
            url = f"https://generativelanguage.googleapis.com/v1beta/models/{GEMINI_MODEL}:generateContent?key={GEMINI_API_KEY}"

        payload = {
            "contents": [{"role": "user", "parts": [{"text": prompt}]}],
            "generationConfig": {"temperature": 0.2}
        }
        try:
            resp = requests.post(url, headers=headers, json=payload, timeout=25)
            if resp.status_code == 200:
                data = resp.json()
                ai_analysis = data["candidates"][0]["content"]["parts"][0]["text"].strip()
            else:
                ai_analysis = f"Gemini HTTP {resp.status_code}: {resp.text[:160]}"
        except Exception as e:
            ai_analysis = f"Gemini audit request error: {e}"

    with open(report_path, "w", encoding="utf-8") as f:
        f.write(f"# MT97 + MT95 AI Institutional Weekly Audit ({week_key})\n\n")
        f.write("## 1. SQLite Bot, Regime & Session Performance Breakdown\n\n```text\n")
        f.write(table_text + "\n```\n\n")
        f.write("## 2. Gemini AI Self-Calibration & Parameter Recommendations\n\n")
        f.write(ai_analysis + "\n")

    g_last_audit_week = week_key
    print(f"[AUDIT COMPLETE] Saved weekly report to: {report_path}")

# ==============================================================================
# 7. SELF-HEALING MAIN LOOP (AUTO-RECONNECTS IF MT5 RESTARTS)
# ==============================================================================
def main():
    conn = init_db()
    if not GEMINI_API_KEY:
        print("[WARN] GEMINI_API_KEY env var not set - weekly report will save SQLite metrics only.")
    print(f"[READY] Tier 3 SQLite Trade Journal (MT97 + MT95) active: {DB_PATH}")

    while True:
        try:
            if not mt5.initialize():
                print(f"[WARN] Waiting for MT5 terminal connection... ({mt5.last_error()})")
                time.sleep(15)
                continue

            capture_open_positions(conn)
            sync_closed_deals(conn)
            run_weekly_ai_audit(conn, force=False)
            time.sleep(POLL_SECONDS)

        except KeyboardInterrupt:
            print("\n[STOP] Tier 3 Trade Journal stopped by user.")
            break
        except Exception as e:
            print(f"[RECOVER] Non-fatal loop error ({e}) - retrying in 15s...")
            time.sleep(15)

    mt5.shutdown()
    conn.close()

if __name__ == "__main__":
    main()
