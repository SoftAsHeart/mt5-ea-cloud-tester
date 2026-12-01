import os
import re
import sys
import glob
import xml.etree.ElementTree as ET
from bs4 import BeautifulSoup


def parse_htm_backtest(htm_path: str) -> dict:
    """Parses MT5 Strategy Tester HTML (.htm) report including Engine A/B/C breakdown."""
    raw = ""
    for enc in ("utf-16", "utf-8", "cp1252", "latin-1"):
        try:
            with open(htm_path, "r", encoding=enc) as f:
                raw = f.read()
            if "<html" in raw.lower() or "<table" in raw.lower():
                break
        except Exception:
            continue

    soup = BeautifulSoup(raw, "html.parser")
    text_rows = []
    for tr in soup.find_all("tr"):
        cells = [td.get_text(" ", strip=True) for td in tr.find_all(["td", "th"])]
        if cells:
            text_rows.append(cells)

    metrics = {
        "net_profit": "0.00",
        "profit_factor": "0.00",
        "sharpe": "0.00",
        "max_dd": "0.00%",
        "total_trades": "0",
        "win_rate": "0.0%",
        "engines": {"DSP": [0, 0.0], "FVG": [0, 0.0], "Sweep": [0, 0.0], "Hedge": [0, 0.0]},
    }

    # Extract summary KPIs from MT5 report header table
    for row in text_rows:
        joined = " | ".join(row)
        for i, cell in enumerate(row):
            c_low = cell.lower()
            val = row[i + 1] if (i + 1) < len(row) else ""
            if "total net profit" in c_low and val:
                metrics["net_profit"] = val
            elif "profit factor" in c_low and val:
                metrics["profit_factor"] = val
            elif "sharpe ratio" in c_low and val:
                metrics["sharpe"] = val
            elif ("equity drawdown relative" in c_low or "maximal drawdown" in c_low) and val:
                if "%" in val or metrics["max_dd"] == "0.00%":
                    metrics["max_dd"] = val
            elif c_low.startswith("total trades") and val:
                metrics["total_trades"] = val
            elif "profit trades" in c_low and val:
                m = re.search(r"\(([^)]+)\)", val)
                if m:
                    metrics["win_rate"] = m.group(1)

    # Parse individual Deals table for Engine A (DSP), Engine B (FVG), Engine C (Sweep), and Hedge attribution
    active_engine = "DSP"
    for row in text_rows:
        if len(row) < 10:
            continue
        row_str = " ".join(row)
        if "MT97_FVG" in row_str:
            active_engine = "FVG"
        elif "MT97_Sweep" in row_str:
            active_engine = "Sweep"
        elif "MT97_DSP" in row_str or "MT97_AI" in row_str:
            active_engine = "DSP"

        if " out" in row_str.lower():
            # Extract realized profit column (typically 3rd from end in MT5 Deals table)
            nums = []
            for cell in row[-5:]:
                cleaned = cell.replace(" ", "")
                if re.match(r"^[+-]?\d+\.\d{2}$", cleaned):
                    nums.append(float(cleaned))
            if nums:
                pnl = nums[0]
                tag = "Hedge" if "Hedge" in row_str else active_engine
                metrics["engines"][tag][0] += 1
                metrics["engines"][tag][1] = round(metrics["engines"][tag][1] + pnl, 2)

    return metrics


def parse_xml_optimization(xml_path: str) -> list:
    """Parses MT5 Strategy Tester XML optimization / forward report (SpreadsheetML 2003)."""
    try:
        tree = ET.parse(xml_path)
        root = tree.getroot()
    except Exception:
        return []

    ns = {"ss": "urn:schemas-microsoft-com:office:spreadsheet"}
    rows_out = []
    headers = []

    for ws in root.findall(".//ss:Worksheet", ns):
        table = ws.find("ss:Table", ns)
        if table is None:
            continue
        for idx, row in enumerate(table.findall("ss:Row", ns)):
            vals = []
            for cell in row.findall("ss:Cell", ns):
                data = cell.find("ss:Data", ns)
                vals.append(data.text.strip() if (data is not None and data.text) else "")
            if idx == 0:
                headers = vals
            elif len(vals) >= 6:
                rows_out.append(dict(zip(headers, vals)))

    def sort_key(r):
        for k in ("Result", "Forward Result", "Profit"):
            if k in r:
                try:
                    return float(r[k])
                except ValueError:
                    pass
        return 0.0

    rows_out.sort(key=sort_key, reverse=True)
    return rows_out[:5]


def main():
    if len(sys.argv) < 4:
        print("Usage: python parse_mt97_results.py <SYMBOL> <REPORTS_DIR> <RUN_MODE>")
        sys.exit(1)

    symbol = sys.argv[1]
    reports_dir = sys.argv[2]
    run_mode = sys.argv[3].lower()
    summary_file = os.environ.get("GITHUB_STEP_SUMMARY", "")

    lines = [f"### {symbol} ({run_mode.upper()})"]

    if run_mode == "backtest":
        htm_files = glob.glob(os.path.join(reports_dir, f"*{symbol}*.htm*"))
        if not htm_files:
            lines.append("- No HTML backtest report found.")
        else:
            m = parse_htm_backtest(htm_files[0])
            eng = m["engines"]
            lines.append(
                "| Net Profit | Profit Factor | Sharpe | Max DD | Trades | Win Rate | "
                "Engine A (DSP) | Engine B (FVG) | Engine C (Sweep) | Hedge Exits |"
            )
            lines.append("| :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- |")
            lines.append(
                f"| {m['net_profit']} | {m['profit_factor']} | {m['sharpe']} | {m['max_dd']} | "
                f"{m['total_trades']} | {m['win_rate']} | "
                f"{eng['DSP'][0]} ({eng['DSP'][1]:+.2f}) | "
                f"{eng['FVG'][0]} ({eng['FVG'][1]:+.2f}) | "
                f"{eng['Sweep'][0]} ({eng['Sweep'][1]:+.2f}) | "
                f"{eng['Hedge'][0]} ({eng['Hedge'][1]:+.2f}) |"
            )
    else:
        xml_files = glob.glob(os.path.join(reports_dir, f"*{symbol}*.xml"))
        if not xml_files:
            lines.append("- No XML optimization report found.")
        else:
            top_passes = parse_xml_optimization(xml_files[0])
            if not top_passes:
                lines.append("- Optimization XML generated but contained 0 valid passes.")
            else:
                cols = [k for k in ("Pass", "Forward Result", "Result", "Profit", "Profit Factor", "Equity DD %", "Trades") if k in top_passes[0]]
                lines.append("| " + " | ".join(cols) + " |")
                lines.append("| " + " | ".join([":---"] * len(cols)) + " |")
                for p in top_passes:
                    lines.append("| " + " | ".join(str(p.get(c, "")) for c in cols) + " |")

    output_md = "\n".join(lines) + "\n\n"
    print(output_md)
    if summary_file:
        with open(summary_file, "a", encoding="utf-8") as f:
            f.write(output_md)


if __name__ == "__main__":
    main()
