#!/usr/bin/env bash
set -Eeuo pipefail

########################################
# Two-slice iperf3 congestion trial
#
# Purpose:
#   Generate only two UDP flows:
#     1) eMBB-like high-throughput flow
#     2) URLLC-like small-packet flow
#
# This script DOES NOT configure tc/HTB/iptables.
# Please configure your own baseline/QoS tc settings before running it.
#
# Expected DN server commands:
#   sudo ip netns exec dn iperf3 -s -B 10.200.0.2 -p 5201
#   sudo ip netns exec dn iperf3 -s -B 10.200.0.2 -p 5202
#
# Usage:
#   chmod +x run_iperf_two_slice_trial.sh
#   ./run_iperf_two_slice_trial.sh baseline
#   ./run_iperf_two_slice_trial.sh qos
########################################

SCENARIO="${1:-trial}"

DN_IP="${DN_IP:-10.200.0.2}"

# Source IPs from two PDU sessions / slices
EMBB_IP="${EMBB_IP:-10.60.0.1}"
URLLC_IP="${URLLC_IP:-10.61.0.1}"

# iperf3 ports
EMBB_PORT="${EMBB_PORT:-5201}"
URLLC_PORT="${URLLC_PORT:-5202}"

# eMBB iperf3 settings
EMBB_RATE="${EMBB_RATE:-8M}"
EMBB_PAYLOAD_LEN="${EMBB_PAYLOAD_LEN:-1200}"

# URLLC-like iperf3 settings
URLLC_RATE="${URLLC_RATE:-1M}"
URLLC_PAYLOAD_LEN="${URLLC_PAYLOAD_LEN:-300}"

# Experiment timing
DURATION="${DURATION:-300}"
START_DELAY="${START_DELAY:-0}"
INTERVAL="${INTERVAL:-1}"

# Output directory
TIMESTAMP="$(date +%Y%m%d_%H%M%S)"
OUTDIR="${SCENARIO}_${TIMESTAMP}"

EMBB_JSON="${OUTDIR}/${SCENARIO}_embb_iperf3.json"
URLLC_JSON="${OUTDIR}/${SCENARIO}_urllc_iperf3.json"

EMBB_STDERR="${OUTDIR}/${SCENARIO}_embb_stderr.log"
URLLC_STDERR="${OUTDIR}/${SCENARIO}_urllc_stderr.log"

SUMMARY_LOG="${OUTDIR}/${SCENARIO}_summary.txt"
EMBB_CSV="${OUTDIR}/${SCENARIO}_embb_per_second.csv"
URLLC_CSV="${OUTDIR}/${SCENARIO}_urllc_per_second.csv"
COMBINED_CSV="${OUTDIR}/${SCENARIO}_combined_per_second.csv"

EMBB_PID=""
URLLC_PID=""

cleanup() {
    if [[ -n "${URLLC_PID}" ]] && kill -0 "${URLLC_PID}" 2>/dev/null; then
        echo "[cleanup] Stopping URLLC iperf3 PID ${URLLC_PID}..."
        kill "${URLLC_PID}" 2>/dev/null || true
        wait "${URLLC_PID}" 2>/dev/null || true
    fi

    if [[ -n "${EMBB_PID}" ]] && kill -0 "${EMBB_PID}" 2>/dev/null; then
        echo "[cleanup] Stopping eMBB iperf3 PID ${EMBB_PID}..."
        kill "${EMBB_PID}" 2>/dev/null || true
        wait "${EMBB_PID}" 2>/dev/null || true
    fi
}
trap cleanup EXIT INT TERM

require_cmd() {
    if ! command -v "$1" >/dev/null 2>&1; then
        echo "[ERROR] Required command not found: $1"
        exit 1
    fi
}

echo "============================================================"
echo "Two-slice iperf3 congestion trial"
echo "============================================================"
echo "Scenario:              ${SCENARIO}"
echo "Output directory:      ${OUTDIR}"
echo "DN server IP:          ${DN_IP}"
echo
echo "eMBB source IP:        ${EMBB_IP}"
echo "eMBB port:             ${EMBB_PORT}"
echo "eMBB rate:             ${EMBB_RATE}"
echo "eMBB payload length:   ${EMBB_PAYLOAD_LEN} bytes"
echo
echo "URLLC source IP:       ${URLLC_IP}"
echo "URLLC port:            ${URLLC_PORT}"
echo "URLLC rate:            ${URLLC_RATE}"
echo "URLLC payload length:  ${URLLC_PAYLOAD_LEN} bytes"
echo
echo "Duration:              ${DURATION} seconds"
echo "Interval:              ${INTERVAL} second(s)"
echo "URLLC start delay:     ${START_DELAY} seconds after eMBB start"
echo "============================================================"
echo

mkdir -p "${OUTDIR}"

require_cmd ip
require_cmd ping
require_cmd iperf3
require_cmd python3

echo "[1/7] Preflight checks..."

if ! ip addr | grep -q "${EMBB_IP}"; then
    echo "[ERROR] eMBB source IP ${EMBB_IP} not found on this host."
    echo "Run: ip addr | grep -A3 ${EMBB_IP}"
    exit 1
fi

if ! ip addr | grep -q "${URLLC_IP}"; then
    echo "[ERROR] URLLC source IP ${URLLC_IP} not found on this host."
    echo "Run: ip addr | grep -A3 ${URLLC_IP}"
    exit 1
fi

echo "[OK] Source IPs exist."

echo "[2/7] Checking DN reachability from both source IPs..."

if ! ping -I "${EMBB_IP}" "${DN_IP}" -c 2 -W 2 >/dev/null 2>&1; then
    echo "[ERROR] DN ${DN_IP} is not reachable from eMBB IP ${EMBB_IP}."
    exit 1
fi

if ! ping -I "${URLLC_IP}" "${DN_IP}" -c 2 -W 2 >/dev/null 2>&1; then
    echo "[ERROR] DN ${DN_IP} is not reachable from URLLC IP ${URLLC_IP}."
    exit 1
fi

echo "[OK] DN is reachable from both source IPs."

{
    echo "Scenario: ${SCENARIO}"
    echo "Timestamp: ${TIMESTAMP}"
    echo "DN_IP: ${DN_IP}"
    echo "EMBB_IP: ${EMBB_IP}"
    echo "URLLC_IP: ${URLLC_IP}"
    echo "EMBB_PORT: ${EMBB_PORT}"
    echo "URLLC_PORT: ${URLLC_PORT}"
    echo "EMBB_RATE: ${EMBB_RATE}"
    echo "EMBB_PAYLOAD_LEN: ${EMBB_PAYLOAD_LEN}"
    echo "URLLC_RATE: ${URLLC_RATE}"
    echo "URLLC_PAYLOAD_LEN: ${URLLC_PAYLOAD_LEN}"
    echo "DURATION: ${DURATION}"
    echo "INTERVAL: ${INTERVAL}"
    echo "START_DELAY: ${START_DELAY}"
    echo
    echo "Interface summary:"
    ip addr | grep -E "uesimtun|${EMBB_IP}|${URLLC_IP}" || true
    echo
    echo "Route checks:"
    ip route get "${DN_IP}" from "${EMBB_IP}" || true
    ip route get "${DN_IP}" from "${URLLC_IP}" || true
} > "${SUMMARY_LOG}"

echo
echo "[3/7] Starting eMBB-like iperf3 UDP flow..."
echo "Command:"
echo "iperf3 -u -c ${DN_IP} -B ${EMBB_IP} -p ${EMBB_PORT} -b ${EMBB_RATE} -l ${EMBB_PAYLOAD_LEN} -t ${DURATION} -i ${INTERVAL} -J --get-server-output"
echo

iperf3 -u \
    -c "${DN_IP}" \
    -B "${EMBB_IP}" \
    -p "${EMBB_PORT}" \
    -b "${EMBB_RATE}" \
    -l "${EMBB_PAYLOAD_LEN}" \
    -t "${DURATION}" \
    -i "${INTERVAL}" \
    -J \
    --get-server-output \
    > "${EMBB_JSON}" 2> "${EMBB_STDERR}" &

EMBB_PID=$!

echo "[OK] eMBB iperf3 started. PID=${EMBB_PID}"
echo "[4/7] Waiting ${START_DELAY} seconds before starting URLLC-like flow..."
sleep "${START_DELAY}"

echo
echo "[5/7] Starting URLLC-like iperf3 UDP flow..."
echo "Command:"
echo "iperf3 -u -c ${DN_IP} -B ${URLLC_IP} -p ${URLLC_PORT} -b ${URLLC_RATE} -l ${URLLC_PAYLOAD_LEN} -t ${DURATION} -i ${INTERVAL} -J --get-server-output"
echo

iperf3 -u \
    -c "${DN_IP}" \
    -B "${URLLC_IP}" \
    -p "${URLLC_PORT}" \
    -b "${URLLC_RATE}" \
    -l "${URLLC_PAYLOAD_LEN}" \
    -t "${DURATION}" \
    -i "${INTERVAL}" \
    -J \
    --get-server-output \
    > "${URLLC_JSON}" 2> "${URLLC_STDERR}" &

URLLC_PID=$!

echo "[OK] URLLC iperf3 started. PID=${URLLC_PID}"

echo
echo "[6/7] Waiting for both iperf3 flows to finish..."
wait "${URLLC_PID}"
URLLC_PID=""
wait "${EMBB_PID}"
EMBB_PID=""

echo "[OK] Both iperf3 flows finished."

echo
echo "[7/7] Generating final statistics..."

python3 - << PY
import csv
import json
import math
import statistics
from pathlib import Path

scenario = "${SCENARIO}"

embb_json_path = Path("${EMBB_JSON}")
urllc_json_path = Path("${URLLC_JSON}")

embb_csv_path = Path("${EMBB_CSV}")
urllc_csv_path = Path("${URLLC_CSV}")
combined_csv_path = Path("${COMBINED_CSV}")
summary_path = Path("${SUMMARY_LOG}")

def safe_get(dct, key, default=0):
    value = dct.get(key, default)
    if value is None:
        return default
    return value

def load_iperf_json(path):
    try:
        text = path.read_text()
        return json.loads(text)
    except Exception as exc:
        raise RuntimeError(f"Failed to load {path}: {exc}")

def prefer_receiver_json(data):
    # With --get-server-output, iperf3 often embeds receiver-side JSON here.
    # Receiver-side JSON is better for UDP loss/jitter statistics.
    return data.get("server_output_json") or data

def interval_sum(interval):
    # iperf3 versions vary:
    #   interval["sum"]
    #   interval["streams"][0]["udp"]
    #   interval["streams"][0]
    if "sum" in interval:
        return interval["sum"]
    streams = interval.get("streams", [])
    if streams:
        st = streams[0]
        if "udp" in st:
            return st["udp"]
        return st
    return {}

def parse_intervals(data):
    d = prefer_receiver_json(data)
    rows = []

    for idx, interval in enumerate(d.get("intervals", []), start=1):
        s = interval_sum(interval)
        start = float(safe_get(s, "start", idx - 1))
        end = float(safe_get(s, "end", idx))
        duration = max(end - start, 0.0)

        bytes_ = int(safe_get(s, "bytes", 0))
        bps = float(safe_get(s, "bits_per_second", 0.0))
        jitter_ms = float(safe_get(s, "jitter_ms", 0.0))

        # UDP receiver interval may report packets and lost_packets.
        # Some iperf3 builds only provide packets at sender side.
        packets = int(safe_get(s, "packets", 0))
        lost_packets = int(safe_get(s, "lost_packets", 0))
        lost_percent = float(safe_get(s, "lost_percent", 0.0))

        # On receiver-side UDP JSON:
        #   packets usually means total packets expected in the interval.
        # If lost_packets is available, received is packets - lost.
        # If not, estimate received from bytes / payload later outside.
        received_packets = max(packets - lost_packets, 0)

        rows.append({
            "second_index": idx,
            "start_s": start,
            "end_s": end,
            "duration_s": duration,
            "bytes": bytes_,
            "bitrate_mbps": bps / 1e6,
            "packets": packets,
            "received_packets": received_packets,
            "lost_packets": lost_packets,
            "loss_rate_pct": lost_percent if packets > 0 else 0.0,
            "jitter_ms": jitter_ms,
        })

    return rows

def end_udp_summary(data):
    d = prefer_receiver_json(data)
    end = d.get("end", {})

    udp = None

    # Receiver-side JSON often has end["streams"][0]["udp"].
    streams = end.get("streams", [])
    if streams:
        udp = streams[0].get("udp") or streams[0].get("receiver")

    if udp is None:
        udp = end.get("sum_received") or end.get("sum") or end.get("sum_sent") or {}

    packets = int(safe_get(udp, "packets", 0))
    lost = int(safe_get(udp, "lost_packets", 0))
    received = max(packets - lost, 0)

    return {
        "seconds": float(safe_get(udp, "seconds", 0.0)),
        "bytes": int(safe_get(udp, "bytes", 0)),
        "bitrate_mbps": float(safe_get(udp, "bits_per_second", 0.0)) / 1e6,
        "jitter_ms": float(safe_get(udp, "jitter_ms", 0.0)),
        "packets": packets,
        "received_packets": received,
        "lost_packets": lost,
        "loss_rate_pct": float(safe_get(udp, "lost_percent", (lost / packets * 100.0 if packets else 0.0))),
    }

def write_csv(path, rows):
    fieldnames = [
        "second_index", "start_s", "end_s", "duration_s",
        "bytes", "bitrate_mbps", "packets", "received_packets",
        "lost_packets", "loss_rate_pct", "jitter_ms",
    ]
    with path.open("w", newline="") as f:
        writer = csv.DictWriter(f, fieldnames=fieldnames)
        writer.writeheader()
        for row in rows:
            writer.writerow(row)

def percentile(values, p):
    vals = sorted(v for v in values if v is not None and not math.isnan(v))
    if not vals:
        return 0.0
    if len(vals) == 1:
        return vals[0]
    k = (len(vals) - 1) * (p / 100.0)
    f = math.floor(k)
    c = math.ceil(k)
    if f == c:
        return vals[int(k)]
    return vals[f] * (c - k) + vals[c] * (k - f)

def mean(values):
    vals = [v for v in values if v is not None and not math.isnan(v)]
    return statistics.mean(vals) if vals else 0.0

def std(values):
    vals = [v for v in values if v is not None and not math.isnan(v)]
    return statistics.pstdev(vals) if len(vals) > 1 else 0.0

def interval_stats(rows):
    bitrate = [r["bitrate_mbps"] for r in rows]
    jitter = [r["jitter_ms"] for r in rows]
    loss = [r["loss_rate_pct"] for r in rows]
    received = [r["received_packets"] for r in rows]
    lost = [r["lost_packets"] for r in rows]

    return {
        "per_sec_bitrate_avg_mbps": mean(bitrate),
        "per_sec_bitrate_p50_mbps": percentile(bitrate, 50),
        "per_sec_bitrate_p95_mbps": percentile(bitrate, 95),
        "per_sec_bitrate_p99_mbps": percentile(bitrate, 99),
        "per_sec_bitrate_min_mbps": min(bitrate) if bitrate else 0.0,
        "per_sec_bitrate_max_mbps": max(bitrate) if bitrate else 0.0,

        "per_sec_jitter_avg_ms": mean(jitter),
        "per_sec_jitter_p50_ms": percentile(jitter, 50),
        "per_sec_jitter_p95_ms": percentile(jitter, 95),
        "per_sec_jitter_p99_ms": percentile(jitter, 99),
        "per_sec_jitter_max_ms": max(jitter) if jitter else 0.0,

        "per_sec_loss_avg_pct": mean(loss),
        "per_sec_loss_p50_pct": percentile(loss, 50),
        "per_sec_loss_p95_pct": percentile(loss, 95),
        "per_sec_loss_p99_pct": percentile(loss, 99),
        "per_sec_loss_max_pct": max(loss) if loss else 0.0,

        "per_sec_received_avg_pkt": mean(received),
        "per_sec_received_min_pkt": min(received) if received else 0,
        "per_sec_received_max_pkt": max(received) if received else 0,
        "per_sec_lost_total_pkt": sum(lost),
    }

def fmt_value(v):
    if isinstance(v, float):
        return f"{v:.6f}"
    return str(v)

embb_data = load_iperf_json(embb_json_path)
urllc_data = load_iperf_json(urllc_json_path)

embb_rows = parse_intervals(embb_data)
urllc_rows = parse_intervals(urllc_data)

write_csv(embb_csv_path, embb_rows)
write_csv(urllc_csv_path, urllc_rows)

# Combined per-second CSV for plotting baseline vs qos later.
combined_fields = [
    "second_index",
    "embb_bitrate_mbps", "embb_jitter_ms", "embb_loss_rate_pct",
    "embb_packets", "embb_received_packets", "embb_lost_packets",
    "urllc_bitrate_mbps", "urllc_jitter_ms", "urllc_loss_rate_pct",
    "urllc_packets", "urllc_received_packets", "urllc_lost_packets",
]

max_len = max(len(embb_rows), len(urllc_rows))
with combined_csv_path.open("w", newline="") as f:
    writer = csv.DictWriter(f, fieldnames=combined_fields)
    writer.writeheader()
    for i in range(max_len):
        e = embb_rows[i] if i < len(embb_rows) else {}
        u = urllc_rows[i] if i < len(urllc_rows) else {}
        writer.writerow({
            "second_index": i + 1,
            "embb_bitrate_mbps": e.get("bitrate_mbps", ""),
            "embb_jitter_ms": e.get("jitter_ms", ""),
            "embb_loss_rate_pct": e.get("loss_rate_pct", ""),
            "embb_packets": e.get("packets", ""),
            "embb_received_packets": e.get("received_packets", ""),
            "embb_lost_packets": e.get("lost_packets", ""),
            "urllc_bitrate_mbps": u.get("bitrate_mbps", ""),
            "urllc_jitter_ms": u.get("jitter_ms", ""),
            "urllc_loss_rate_pct": u.get("loss_rate_pct", ""),
            "urllc_packets": u.get("packets", ""),
            "urllc_received_packets": u.get("received_packets", ""),
            "urllc_lost_packets": u.get("lost_packets", ""),
        })

embb_end = end_udp_summary(embb_data)
urllc_end = end_udp_summary(urllc_data)

embb_interval = interval_stats(embb_rows)
urllc_interval = interval_stats(urllc_rows)

lines = []
lines.append("")
lines.append("============================================================")
lines.append("Final iperf3 statistics")
lines.append("============================================================")
lines.append("")
lines.append("Interpretation note:")
lines.append("  iperf3 UDP reports throughput, jitter, packets, and loss.")
lines.append("  It does not provide true per-packet response time/RTT.")
lines.append("  For URLLC performance under eMBB congestion, focus on:")
lines.append("    - URLLC loss rate")
lines.append("    - URLLC jitter")
lines.append("    - URLLC per-second received packet stability")
lines.append("    - eMBB throughput trade-off")
lines.append("")

for name, end, interval in [
    ("URLLC-like slice", urllc_end, urllc_interval),
    ("eMBB slice", embb_end, embb_interval),
]:
    lines.append(f"{name} final receiver summary")
    lines.append("-" * 60)
    for k, v in end.items():
        lines.append(f"{k}: {fmt_value(v)}")
    lines.append("")
    lines.append(f"{name} per-second statistics")
    lines.append("-" * 60)
    for k, v in interval.items():
        lines.append(f"{k}: {fmt_value(v)}")
    lines.append("")

# Simple congestion interpretation hints
lines.append("Key comparison hints")
lines.append("-" * 60)
lines.append("For baseline vs QoS comparison, compare these values across runs:")
lines.append("1. URLLC loss_rate_pct: lower is better.")
lines.append("2. URLLC per_sec_jitter_p95_ms and p99_ms: lower is better.")
lines.append("3. URLLC per_sec_received_min_pkt: higher means fewer bad seconds.")
lines.append("4. eMBB bitrate_mbps: should remain high, but may decrease under QoS.")
lines.append("5. eMBB loss_rate_pct: may increase under QoS because congestion cost is shifted away from URLLC.")
lines.append("")
lines.append("Generated files")
lines.append("-" * 60)
lines.append(str(embb_csv_path))
lines.append(str(urllc_csv_path))
lines.append(str(combined_csv_path))
lines.append(str(embb_json_path))
lines.append(str(urllc_json_path))

with summary_path.open("a") as f:
    f.write("\n".join(lines) + "\n")

print("\n".join(lines))
PY

echo
echo "============================================================"
echo "Trial completed."
echo "Logs:"
echo "  eMBB JSON:        ${EMBB_JSON}"
echo "  URLLC JSON:       ${URLLC_JSON}"
echo "  eMBB CSV:         ${EMBB_CSV}"
echo "  URLLC CSV:        ${URLLC_CSV}"
echo "  Combined CSV:     ${COMBINED_CSV}"
echo "  Summary:          ${SUMMARY_LOG}"
echo "============================================================"
