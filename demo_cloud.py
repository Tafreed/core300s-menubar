"""A stand-in for VeSync's cloud, for demo mode and the tests.

It answers the same requests as the real one, so pyvesync and this app's own
code run unchanged; only the numbers are made up.
"""

import hashlib
import math
import tempfile
import time
from pathlib import Path

from aiohttp import web
from pyvesync import const

from app import CLIENT, STORE, build_app
from store import fan_step

# Made-up accounts that exist only in this file.
ACCOUNTS = {"demo@example.com": False, "demo2fa@example.com": True}  # email -> needs a code
PASSWORD = "demo-password"
CODE = "123456"
CID = "demo-core300s"
RATE_LIMITED = -11003000


def simulate(ts):
    """The simulated purifier at one moment: same input, same answer."""
    local = time.localtime(ts)
    hour = local.tm_hour + local.tm_min / 60
    noise = int(hashlib.md5(str(ts // 60).encode()).hexdigest()[:4], 16) / 65535
    day = local.tm_yday
    cooking = 38 * math.exp(-(((hour - 19 - day % 3 * 0.4) / 0.55) ** 2)) * (0.5 + day % 4 / 4)
    breakfast = 12 * math.exp(-(((hour - 8) / 0.4) ** 2))
    pm25 = round(3 + 2 * math.sin(ts / 21000) + 2 * noise + cooking + breakfast)
    is_on = not 13 <= hour < 14.5
    mode = "sleep" if hour >= 23 or hour < 7 else "auto"
    level = 1 if pm25 <= 12 else 2 if pm25 <= 25 else 3
    quality = 1 if pm25 <= 9 else 2 if pm25 <= 20 else 3 if pm25 <= 45 else 4
    return {"is_on": is_on, "mode": mode, "level": level, "pm25": pm25, "aq_level": quality, "filter_life": 72}


class FakeCloud:
    def __init__(self):
        self.tokens = {"demo-token"}
        self.offline = False
        self.broken = False
        self.rate_limited = False
        self.has_device = True
        self.issued = 0
        self.methods_called = []
        self._email = None

    def new_token(self):
        self.issued += 1
        token = f"demo-token-{self.issued}"
        self.tokens.add(token)
        return token

    async def handle(self, request):
        body = await request.json()
        method = body.get("method")
        reply = self.answer(request.path, method, body)
        return web.json_response({"traceId": "0", "msg": "", "result": None, **reply})

    def answer(self, path, method, body):
        if self.broken:
            raise web.HTTPServiceUnavailable
        code = {"accountID": "1", "authorizeCode": "demo-code"}
        if method == "authByPWDOrOTM":
            self._email = body["email"]
            right = hashlib.md5(PASSWORD.encode()).hexdigest() == body["password"]
            if self._email not in ACCOUNTS or not right:
                return {"code": -11201000, "msg": "password incorrect"}
            if ACCOUNTS[self._email]:
                return {"code": -11257000, "result": {"accountID": "1", "bizToken": "b", "mfaMethodList": ["otp", "email"]}}
            return {"code": 0, "result": code}
        if method == "sendVerifyEmailCodeNoAuth":
            return {"code": 0, "result": {"verifiedEmail": self._email}}
        if method == "authBy2fa":
            given = body.get("otpCode") or body.get("emailCode")
            return {"code": 0, "result": code} if given == CODE else {"code": -11231000}
        if method == "loginByAuthorizeCode4Vesync":
            return {"code": 0, "result": {"accountID": "1", "acceptLanguage": "en", "countryCode": "US", "token": self.new_token()}}

        if body.get("token") not in self.tokens:
            return {"code": -11001000, "msg": "token expired"}
        if path.endswith("/devices"):
            device = {
                "deviceRegion": "US", "isOwner": True, "deviceName": "Demo purifier", "cid": CID, "uuid": "u",
                "connectionType": "WiFi+BTOnboarding+BTNotify", "deviceType": "Core300S", "type": "wifi-air",
                "configModule": "demo", "deviceStatus": "on", "currentFirmVersion": "1.0.0",
                "connectionStatus": "offline" if self.offline else "online",
            }
            devices = [device] if self.has_device else []
            return {"code": 0, "result": {"total": len(devices), "pageSize": 100, "pageNo": 1, "list": devices}}
        inner = body["payload"]["method"]
        self.methods_called.append(inner)
        if self.rate_limited:
            return {"code": RATE_LIMITED, "msg": "too many"}
        if self.offline:
            return {"code": -11300000, "msg": "device offline"}
        if inner == "getTimer":
            timers = [{"id": 1, "remain": 5400, "total": 7200, "action": "off"}]
            return {"code": 0, "result": {"code": 0, "result": {"timers": timers}}}
        now = simulate(int(time.time()))
        return {"code": 0, "result": {"code": 0, "result": {
            "enabled": now["is_on"], "filter_life": now["filter_life"], "mode": now["mode"], "level": now["level"],
            "levelNew": now["level"], "air_quality": now["aq_level"], "air_quality_value": now["pm25"],
            "display": True, "child_lock": False, "device_error_code": 0,
            "configuration": {"display": True, "display_forever": True,
                              "auto_preference": {"type": "default", "room_size": 0}},
            "extension": {"schedule_count": 0, "timer_remain": 0},
        }}}


def cloud_context(cloud):
    """Run the fake cloud beside the app and point pyvesync at it."""

    async def context(_):
        server = web.Application()
        server.router.add_post("/{path:.*}", cloud.handle)
        runner = web.AppRunner(server, access_log=None)
        await runner.setup()
        site = web.TCPSite(runner, "127.0.0.1", 0)
        await site.start()
        real = dict(const.REGION_API_MAP)
        port = site._server.sockets[0].getsockname()[1]
        const.REGION_API_MAP.update(dict.fromkeys(real, f"http://127.0.0.1:{port}"))
        yield
        const.REGION_API_MAP.update(real)
        await runner.cleanup()

    return context


def seed(store, days, now=None):
    now = int(now or time.time())
    rows = []
    for ts in range(now - days * 86400, now, store.poll_seconds):
        s = simulate(ts)
        rows.append({**s, "ts": ts, "device": CID, "fan_step": fan_step(s["is_on"], s["mode"], s["level"])})
    store.add_many(rows)


def demo_app():
    folder = tempfile.TemporaryDirectory(prefix="core300s-demo-")
    app = build_app(Path(folder.name), demo=True)

    async def signed_in(app):
        seed(app[STORE], days=30)
        client = app[CLIENT]
        client.token_path.write_text(
            '{"token": "demo-token", "account_id": "1", "country_code": "US", "current_region": "US"}'
        )
        yield
        folder.cleanup()

    # Both must be ready before the client starts, and outlive it.
    app.cleanup_ctx.insert(0, signed_in)
    app.cleanup_ctx.insert(0, cloud_context(FakeCloud()))
    return app
