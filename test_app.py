"""Run with: .venv/bin/python -m unittest -v"""

import asyncio
import json
import stat
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

from aiohttp.test_utils import TestClient, TestServer

from app import CLIENT, build_app
from demo_cloud import CID, CODE, PASSWORD, FakeCloud, cloud_context
from purifier import (
    DAILY_LIMIT, DEVICE_LIST_EVERY, LIVE_BUDGET, LIVE_SECONDS, POLL_SECONDS, TIMER_EVERY, VIEWER_TIMEOUT,
)
from store import Store, aqi, fan_step


class HistoryTest(unittest.TestCase):
    def setUp(self):
        self.store = Store(":memory:", poll_seconds=60)
        self.addCleanup(self.store.close)

    def add(self, ts, **kw):
        row = {"device": "d", "is_on": 1, "mode": "manual", "fan_step": 2, "pm25": 10, "aq_level": 1, "filter_life": 90}
        self.store.add_many([{**row, **kw, "ts": ts}])

    def test_totals_ignore_gaps_and_off_time(self):
        now = 1_800_000_000
        for i in range(10):  # 10 minutes on at 10
            self.add(now - 3000 + i * 60)
        for i in range(5):  # after a 20 min gap: 5 minutes off with a silly reading
            self.add(now - 1200 + i * 60, is_on=0, fan_step=0, pm25=500)
        for i in range(10):  # 10 minutes on at 30, right after
            self.add(now - 900 + i * 60, pm25=30, aq_level=3)
        s = self.store.history("d", "1h", now)["summary"]
        self.assertEqual(s["recorded_seconds"], 25 * 60)
        self.assertEqual(s["on_seconds"], 20 * 60)
        self.assertEqual(s["pm25_avg"], 20)
        self.assertEqual(s["pm25_peak"], {"value": 30, "ts": now - 900})
        self.assertEqual([x["seconds"] for x in s["levels"]], [600, 0, 600, 0])

    def test_buckets(self):
        now = 1_800_000_000
        self.add(now - 600, pm25=10)
        self.add(now - 540, pm25=20)
        points = {p["t"]: p for p in self.store.history("d", "1h", now)["points"]}
        self.assertEqual(points[now - 600]["pm25"], 15)
        self.assertEqual(points[now - 600]["pm25_max"], 20)
        self.assertIsNone(points[now - 360]["pm25"])
        self.assertIsNone(points[now - 360]["fan_step"])

    def test_dense_readings_do_not_skew_the_average(self):
        now = 1_800_000_000
        self.add(now - 600, pm25=10)  # stands for 60 s
        for i in range(6):  # 60 s of live readings
            self.add(now - 540 + 10 * i, pm25=40)
        self.add(now - 480, is_on=0)
        h = self.store.history("d", "1h", now)
        self.assertEqual(h["summary"]["pm25_avg"], 25)
        self.assertEqual({p["t"]: p for p in h["points"]}[now - 600]["pm25"], 25)

    def test_empty(self):
        h = self.store.history("d", "30d")
        self.assertIsNone(h["summary"]["pm25_avg"])
        self.assertIsNone(h["summary"]["pm25_peak"])

    def test_fan_step(self):
        self.assertEqual([fan_step(False, "manual", 3), fan_step(True, "sleep", 1), fan_step(True, "auto", 3)], [0, 1, 4])
        self.assertIsNone(fan_step(True, "auto", 255))


    def test_aqi(self):
        expected = {0: 0, 9: 50, 26: 82, 35: 99, 55: 149, 125: 200, 225: 300, 325: 499, 900: 500}
        self.assertEqual({pm: aqi(pm) for pm in expected}, expected)
        self.assertIsNone(aqi(None))


class AppTest(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.dir = Path(folder.name)
        self.cloud = FakeCloud()
        self.http = await self.serve()

    async def serve(self):
        app = build_app(self.dir)
        app.cleanup_ctx.insert(0, cloud_context(self.cloud))
        http = TestClient(TestServer(app))
        await http.start_server()
        self.addAsyncCleanup(http.close)
        return http

    async def post(self, path, **body):
        r = await self.http.post(path, json=body)
        return r.status, await r.json()

    async def sign_in(self):
        return await self.post("/api/login", email="demo@example.com", password=PASSWORD)

    async def status(self):
        return await (await self.http.get("/api/status")).json()

    async def test_sign_in_reads_and_records(self):
        self.assertEqual((await self.status())["auth"], "signed_out")
        code, s = await self.sign_in()
        self.assertEqual((code, s["auth"], s["online"], s["error"]), (200, "signed_in", True, None))
        self.assertEqual(s["device"]["model"], "Core300S")
        self.assertEqual(s["reading"]["filter_life"], 72)
        self.assertIsInstance(s["reading"]["pm25"], int)
        self.assertAlmostEqual(s["reading"]["timer_end"] - s["reading"]["ts"], 5400, delta=2)
        h = await (await self.http.get("/api/history?range=1h")).json()
        self.assertEqual(sum(p["fan_step"] is not None for p in h["points"]), 1)
        self.assertEqual((await self.http.get("/api/history?range=9y")).status, 400)

    async def test_only_reads_the_purifier(self):
        await self.sign_in()
        for _ in range(12):
            await self.http.app[CLIENT].poll()
        self.assertEqual(set(self.cloud.methods_called), {"getPurifierStatus", "getTimer"})

    async def test_password_is_not_saved_and_token_is_private(self):
        await self.sign_in()
        path = self.dir / "vesync_token.json"
        self.assertEqual(stat.S_IMODE(path.stat().st_mode), 0o600)
        for f in self.dir.iterdir():
            self.assertNotIn(PASSWORD.encode(), f.read_bytes())
        await self.post("/api/logout")
        self.assertFalse(path.exists())
        self.assertEqual((await self.status())["auth"], "signed_out")

    async def test_wrong_password_and_empty_fields(self):
        code, s = await self.post("/api/login", email="demo@example.com", password="nope")
        self.assertEqual(code, 400)
        self.assertIn("password", s["error"].lower())
        self.assertEqual((await self.post("/api/login", email="", password=""))[0], 400)
        self.assertEqual((await self.status())["auth"], "signed_out")

    async def test_two_factor(self):
        _, s = await self.post("/api/login", email="demo2fa@example.com", password=PASSWORD)
        self.assertEqual((s["auth"], s["methods"]), ("two_factor", ["otp", "email"]))
        self.assertEqual((await self.post("/api/two-factor/email"))[0], 200)
        self.assertEqual((await self.post("/api/two-factor", code="000000", method="otp"))[0], 400)
        code, s = await self.post("/api/two-factor", code=CODE, method="otp")
        self.assertEqual((code, s["auth"], s["online"]), (200, "signed_in", True))

    async def test_restart_keeps_session_then_expiry_asks_to_sign_in(self):
        await self.sign_in()
        await self.http.close()
        self.http = await self.serve()
        await self.http.app[CLIENT].poll()
        self.assertTrue((await self.status())["online"])
        self.cloud.tokens.clear()
        await self.http.app[CLIENT].poll()
        s = await self.status()
        self.assertEqual(s["auth"], "signed_out")
        self.assertIn("expired", s["error"])

    async def test_expired_token_renews_while_running(self):
        await self.sign_in()
        self.cloud.tokens.clear()
        await self.http.app[CLIENT].poll()
        s = await self.status()
        self.assertEqual((s["auth"], s["error"]), ("signed_in", None))
        saved = json.loads((self.dir / "vesync_token.json").read_text())["token"]
        self.assertIn(saved, self.cloud.tokens)

    async def test_offline_records_nothing_then_recovers(self):
        await self.sign_in()
        client = self.http.app[CLIENT]
        count = lambda: client.store.db.execute("SELECT count(*) FROM samples").fetchone()[0]
        before, reading = count(), client.reading
        self.cloud.offline = True
        await client.poll()
        s = await self.status()
        self.assertFalse(s["online"])
        self.assertEqual(client.interval(), 2 * POLL_SECONDS)
        self.assertIn("offline", s["error"])
        self.assertEqual((count(), s["reading"]), (before, reading))
        self.cloud.offline = False
        await client.poll()
        self.assertTrue((await self.status())["online"])

    async def test_cloud_outage_and_no_device(self):
        await self.sign_in()
        client = self.http.app[CLIENT]
        self.cloud.broken = True
        await client.poll()
        s = await self.status()
        self.assertEqual(s["auth"], "signed_in")
        self.assertIn("Can't reach VeSync", s["error"])
        self.cloud.broken, self.cloud.has_device, client.device = False, False, None
        await client.poll()
        self.assertIn("No air purifier", (await self.status())["error"])

    async def test_live_pace_only_while_watched_and_within_budget(self):
        await self.sign_in()
        client = self.http.app[CLIENT]
        await self.http.get("/api/status?background=1")
        self.assertEqual(client.interval(), POLL_SECONDS)
        self.assertTrue((await self.status())["live"])  # asking is what counts as watching
        self.assertEqual(client.interval(), 10)
        client.last_viewed -= VIEWER_TIMEOUT
        self.assertEqual(client.interval(), POLL_SECONDS)
        now = int(time.time())
        client.store.add_many([
            {"ts": now - 20 * i, "device": CID, "is_on": 1, "mode": "auto", "fan_step": 2,
             "pm25": 5, "aq_level": 1, "filter_life": 72} for i in range(1, LIVE_BUDGET + 1)
        ])
        await client.poll()
        s = await self.status()
        self.assertEqual((s["live"], s["live_used_up"], client.interval()), (False, True, POLL_SECONDS))

    async def test_daily_requests(self):
        checks = 86400 / DEVICE_LIST_EVERY + 86400 / TIMER_EVERY
        normal = 86400 / POLL_SECONDS + checks
        self.assertLessEqual(normal, DAILY_LIMIT / 2)
        self.assertGreater(normal, DAILY_LIMIT / 2 * 0.97)
        # Worst day: live until the budget is gone, then the normal pace for the rest.
        worst = LIVE_BUDGET + (86400 - LIVE_BUDGET * LIVE_SECONDS) / POLL_SECONDS + checks
        self.assertLess(worst, DAILY_LIMIT)

    async def test_opening_the_page_speeds_up_the_loop(self):
        await self.sign_in()
        client = self.http.app[CLIENT]
        reads = lambda: self.cloud.methods_called.count("getPurifierStatus")
        with mock.patch("purifier.LIVE_SECONDS", 1):
            await asyncio.sleep(1.6)
            unwatched = reads()
            for _ in range(5):
                await self.status()
                await asyncio.sleep(0.5)
        self.assertLessEqual(unwatched, 2)
        self.assertGreaterEqual(reads(), unwatched + 2)

    async def test_rate_limit_backs_off(self):
        await self.sign_in()
        self.cloud.rate_limited = True
        client = self.http.app[CLIENT]
        await client.poll()
        s = await self.status()
        self.assertIn("too many requests", s["error"])
        self.assertEqual((s["auth"], s["live"]), ("signed_in", False))
        self.assertGreater(client._paused_until - time.monotonic(), 800)

    async def test_other_sites_are_refused(self):
        evil = {"Origin": "http://evil.example"}
        self.assertEqual((await self.http.post("/api/logout", json={}, headers=evil)).status, 403)
        self.assertEqual((await self.http.post("/api/logout", data="{}")).status, 403)
        self.assertEqual((await self.http.get("/api/status", headers={"Host": "evil.example"})).status, 403)


if __name__ == "__main__":
    unittest.main()
