"""Local history: one row per successful poll, kept in SQLite."""

import sqlite3
import time
from collections import Counter

# range name -> (length in seconds, chart bucket in seconds)
RANGES = {
    "1h": (3600, 120),
    "24h": (86400, 600),
    "7d": (7 * 86400, 3600),
    "30d": (30 * 86400, 3 * 3600),
}
LEVELS = {1: "Excellent", 2: "Good", 3: "Moderate", 4: "Poor"}
COLUMNS = ("ts", "device", "is_on", "mode", "fan_step", "pm25", "aq_level", "filter_life")


def fan_step(is_on, mode, level):
    """Fan speed as one ordered scale: 0 off, 1 sleep, 2-4 speeds 1-3, None unknown."""
    if not is_on:
        return 0
    if mode == "sleep":
        return 1
    return level + 1 if level in (1, 2, 3) else None


# US EPA, 2024: (highest PM2.5, lowest AQI, highest AQI) of each category
AQI_BANDS = ((9.0, 0, 50), (35.4, 51, 100), (55.4, 101, 150), (125.4, 151, 200), (225.4, 201, 300), (325.4, 301, 500))


def aqi(pm25):
    """US AQI for one PM2.5 reading. Officially AQI uses a 24-hour average."""
    if pm25 is None:
        return None
    low = 0.0
    for high, aqi_low, aqi_high in AQI_BANDS:
        if pm25 <= high:
            return round(aqi_low + (pm25 - low) * (aqi_high - aqi_low) / (high - low))
        low = round(high + 0.1, 1)
    return 500


class Store:
    def __init__(self, path, poll_seconds):
        self.poll_seconds = poll_seconds
        self.db = sqlite3.connect(path)
        self.db.execute(
            "CREATE TABLE IF NOT EXISTS samples (ts INTEGER, device TEXT, is_on INTEGER, mode TEXT,"
            " fan_step INTEGER, pm25 INTEGER, aq_level INTEGER, filter_life INTEGER,"
            " PRIMARY KEY (device, ts))"
        )
        self.db.commit()

    def add_many(self, rows):
        marks = ",".join("?" * len(COLUMNS))
        self.db.executemany(
            f"INSERT OR REPLACE INTO samples ({','.join(COLUMNS)}) VALUES ({marks})",
            [tuple(r[c] for c in COLUMNS) for r in rows],
        )
        self.db.commit()

    def count_since(self, device, ts):
        query = "SELECT count(*) FROM samples WHERE device = ? AND ts > ?"
        return self.db.execute(query, (device, ts)).fetchone()[0]

    def close(self):
        self.db.close()

    def history(self, device, range_name, now=None):
        """Chart buckets plus time-weighted totals for one range.

        PM2.5 and air quality count only while the purifier is on, because a
        reading taken while it is off may be stale. Time with no samples (Mac
        asleep, server stopped, purifier offline) is left out, never filled in.
        """
        length, bucket = RANGES[range_name]
        now = int(now or time.time())
        first = (now - length) // bucket * bucket + bucket
        rows = self.db.execute(
            "SELECT ts, is_on, fan_step, pm25, aq_level FROM samples"
            " WHERE device = ? AND ts >= ? AND ts <= ? ORDER BY ts",
            (device, first, now),
        ).fetchall()

        buckets = {}
        level_seconds = dict.fromkeys(LEVELS, 0)
        recorded = on_time = pm_time = pm_sum = 0
        peak = None
        for i, (ts, is_on, step, pm25, level) in enumerate(rows):
            # A sample stands for the time until the next one, unless there is a gap.
            # Readings are unevenly spaced, so everything is weighted by time.
            following = rows[i + 1][0] if i + 1 < len(rows) else now
            seconds = max(1, following - ts)
            if seconds > 3 * self.poll_seconds:
                seconds = self.poll_seconds
            recorded += seconds
            b = buckets.setdefault(ts // bucket * bucket, {"pm": [], "sum": 0, "time": 0, "fan": Counter()})
            if step is not None:
                b["fan"][step] += seconds
            if not is_on:
                continue
            on_time += seconds
            if level in level_seconds:
                level_seconds[level] += seconds
            if pm25 is not None:
                b["pm"].append(pm25)
                b["sum"] += pm25 * seconds
                b["time"] += seconds
                pm_sum += pm25 * seconds
                pm_time += seconds
                if peak is None or pm25 > peak["value"]:
                    peak = {"value": pm25, "ts": ts}

        points = []
        for t in range(first, now + 1, bucket):
            b = buckets.get(t, {"pm": [], "fan": Counter()})
            points.append({
                "t": t,
                "pm25": round(b["sum"] / b["time"], 1) if b["pm"] else None,
                "pm25_max": max(b["pm"], default=None),
                "fan_step": b["fan"].most_common(1)[0][0] if b["fan"] else None,
            })
        return {
            "range": range_name,
            "start": first,
            "end": now,
            "bucket": bucket,
            "points": points,
            "summary": {
                "pm25_avg": round(pm_sum / pm_time, 1) if pm_time else None,
                "pm25_peak": peak,
                "on_seconds": on_time,
                "recorded_seconds": recorded,
                "levels": [
                    {"level": k, "name": name, "seconds": level_seconds[k]}
                    for k, name in LEVELS.items()
                ],
            },
        }
