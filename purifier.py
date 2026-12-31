"""Reads a Levoit purifier through VeSync's cloud. Never sends it a command."""

import asyncio
import json
import logging
import math
import os
import time

from aiohttp import ClientError, ClientSession, ClientTimeout
from pyvesync import VeSync
from pyvesync.utils.errors import (
    VeSyncError,
    VeSyncInvalidCredentialsError,
    VeSyncLoginError,
    VeSyncRateLimitError,
    VeSyncTokenError,
    VeSyncTwoFactorRequiredError,
)

from store import LEVELS, aqi, fan_step

log = logging.getLogger("core300s")
DEVICE_LIST_EVERY = 1800  # seconds; the list only changes when the user edits it
TIMER_EVERY = 300  # seconds
# VeSync blocks an account, its phone app included, past a daily number of requests. It
# doesn't publish the number; other clients use 3200 + 1500 per device. By default this
# app uses half of what one device gets, with the device list and timer checks counted in.
DAILY_LIMIT = 3200 + 1500
POLL_SECONDS = math.ceil(86400 / (DAILY_LIMIT / 2 - 86400 / DEVICE_LIST_EVERY - 86400 / TIMER_EVERY))
LIVE_SECONDS = 10  # between readings while someone is looking at the page
VIEWER_TIMEOUT = 15  # seconds since the page last asked for the status
# Live mode stops at this many readings in 24 hours. Even right after hours of watching,
# a day then comes to about 4500 requests, under the limit with some left for the phone app.
LIVE_BUDGET = 2800
RATE_LIMIT_PAUSE = 900  # seconds to leave VeSync alone after it says "too many"


class SignInError(Exception):
    """A sign-in problem worded for the user."""


class PurifierClient:
    def __init__(self, store, token_path, poll_seconds=POLL_SECONDS):
        self.store = store
        self.token_path = token_path
        self.poll_seconds = poll_seconds
        self.session = None
        self.manager = None
        self.device = None
        self.auth = "signed_out"  # signed_out | two_factor | signed_in
        self.has_password = False
        self.methods = []
        self.reading = None
        self.online = None
        self.error = None
        self.last_viewed = float("-inf")
        self.live_used_up = False
        self._paused_until = self._list_due = self._timer_due = float("-inf")
        self._saved = None
        self._lock = asyncio.Lock()
        self._wake = asyncio.Event()
        self._task = None

    # --- lifecycle -----------------------------------------------------
    async def start(self):
        self.session = ClientSession(timeout=ClientTimeout(total=20))
        try:
            creds = json.loads(self.token_path.read_text())
            manager = VeSync("", "", session=self.session)
            manager.set_credentials(
                creds["token"], creds["account_id"], creds["country_code"], creds["current_region"]
            )
            self.manager, self.auth, self._saved = manager, "signed_in", creds
        except FileNotFoundError:
            pass
        except (ValueError, KeyError, TypeError, AttributeError):
            log.warning("Saved sign-in could not be read; please sign in again")
        self._task = asyncio.create_task(self._loop())

    async def stop(self):
        self._task.cancel()
        await asyncio.gather(self._task, return_exceptions=True)
        await self.session.close()

    async def _loop(self):
        while True:
            started = time.monotonic()
            try:
                await self.poll()
            except Exception:  # keep polling whatever one bad reply does
                log.exception("Poll failed")
                self.error = "Unexpected problem reading the purifier. See the server log."
            # Sleep right through to the next reading, unless someone opens the page.
            while True:
                due = max(started + self.interval(), self._paused_until)
                wait = due - time.monotonic()
                if wait <= 0:
                    break
                self._wake.clear()
                try:
                    await asyncio.wait_for(self._wake.wait(), wait)
                except TimeoutError:
                    pass

    def viewed(self):
        """Someone is looking at the numbers right now."""
        now = time.monotonic()
        if now - self.last_viewed >= VIEWER_TIMEOUT:
            self._wake.set()
        self.last_viewed = now

    @property
    def live(self):
        watched = time.monotonic() - self.last_viewed < VIEWER_TIMEOUT
        return bool(watched and self.online and not self.error and not self.live_used_up)

    def interval(self):
        if self.live:
            return min(LIVE_SECONDS, self.poll_seconds)
        # Each check on an offline purifier takes two requests, so make half as many.
        return self.poll_seconds * (2 if self.online is False else 1)

    # --- sign-in -------------------------------------------------------
    async def login(self, email, password):
        async with self._lock:
            self._reset()
            manager = VeSync(email, password, session=self.session)
            try:
                await manager.login()
            except VeSyncTwoFactorRequiredError as exc:
                self.manager, self.auth = manager, "two_factor"
                self.methods = [str(m) for m in exc.methods]
                return
            except VeSyncInvalidCredentialsError as exc:
                raise SignInError("VeSync rejected that email or password.") from exc
            except (VeSyncError, ClientError) as exc:
                raise SignInError(f"VeSync sign-in failed: {exc}") from exc
            self._signed_in(manager)
        await self.poll()
        self._wake.set()

    async def send_email_code(self):
        async with self._lock:
            self._require_challenge()
            try:
                await self.manager.send_2fa_email_code()
            except (VeSyncError, ClientError) as exc:
                raise SignInError(f"Could not send the code: {exc}") from exc

    async def complete_two_factor(self, code, method):
        async with self._lock:
            self._require_challenge()
            try:
                await self.manager.complete_2fa_login(code, method)
            except (VeSyncError, ClientError) as exc:
                if self.manager.auth.pending_2fa is None:  # expired: start again
                    self._reset()
                raise SignInError(f"Code not accepted: {exc}") from exc
            self._signed_in(self.manager)
        await self.poll()
        self._wake.set()

    async def logout(self):
        async with self._lock:
            self._reset()
            self.token_path.unlink(missing_ok=True)

    def _require_challenge(self):
        if self.auth != "two_factor":
            raise SignInError("Sign in with your email and password first.")

    def _reset(self):
        self.manager = self.device = self.reading = self.online = self.error = self._saved = None
        self.auth, self.methods, self.has_password = "signed_out", [], False
        self._list_due = self._timer_due = float("-inf")

    def _signed_in(self, manager):
        self.manager, self.auth, self.methods, self.has_password = manager, "signed_in", [], True
        self._save_token()

    def _save_token(self):
        """Keep the token (never the password), readable only by this user."""
        creds = self.manager.output_credentials_dict()
        if not creds or creds == self._saved:
            return
        tmp = self.token_path.with_suffix(".tmp")
        tmp.unlink(missing_ok=True)
        with os.fdopen(os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), "w") as f:
            json.dump(creds, f)
        tmp.replace(self.token_path)
        self._saved = creds

    def _expired(self, message):
        self._reset()
        self.error = message

    # --- polling -------------------------------------------------------
    async def poll(self):
        async with self._lock:
            if self.auth != "signed_in":
                return
            try:
                await self._read()
                if self.auth == "signed_in":
                    self._save_token()
            except VeSyncTwoFactorRequiredError as exc:
                self.auth, self.methods = "two_factor", [str(m) for m in exc.methods]
                self.error = "VeSync wants a new verification code."
            except VeSyncLoginError:
                self._expired("VeSync ended the session. Please sign in again.")
            except VeSyncTokenError:
                # Without the password (restored session) the token can't be renewed.
                if self.has_password:
                    self.error = "VeSync refused the session; retrying."
                else:
                    self._expired("Your VeSync session expired. Please sign in again.")
            except VeSyncRateLimitError:
                self._paused_until = time.monotonic() + RATE_LIMIT_PAUSE
                self.error = "VeSync says there were too many requests. Trying again in 15 minutes."
            except (VeSyncError, ClientError, TimeoutError) as exc:
                self.error = f"Can't reach VeSync: {exc}"

    async def _read(self):
        if self.device is None or self.online is False or time.monotonic() >= self._list_due:
            await self.manager.get_devices()
            found = self.manager.devices.air_purifiers
            found.sort(key=lambda d: (not d.device_type.startswith(("Core300S", "LAP-C30")), d.cid))
            self.device = found[0] if found else None
            self._list_due = time.monotonic() + DEVICE_LIST_EVERY
        if self.device is None:
            self.online = self.reading = None
            self.error = "No air purifier on this VeSync account. Add it in the VeSync app first."
            return

        state = self.device.state
        # get_details() leaves old values in place when it fails, so clear one to tell.
        state.mode = None
        await self.device.get_details()
        if state.mode is None:
            self.online = state.connection_status == "online"
            self.error = (
                "The purifier is online but sent no usable data."
                if self.online
                else "The purifier is offline. Check its power and Wi-Fi."
            )
            return

        ts = int(time.time())
        is_on = state.device_status == "on"  # read before get_timer(), which overwrites it
        level = state.air_quality_level
        reading = {
            "ts": ts,
            "is_on": is_on,
            "mode": str(state.mode),
            "fan_step": fan_step(is_on, state.mode, state.fan_level),
            "pm25": state.pm25,
            "aqi": aqi(state.pm25),
            "aq_level": level if level in LEVELS else None,
            "aq_name": LEVELS.get(level),
            "filter_life": state.filter_life,
            "child_lock": state.child_lock,
            "display_on": state.display_set_status == "on",
            "auto_preference": state.auto_preference_type,
            "auto_room_size": state.auto_room_size,
            "timer_end": (self.reading or {}).get("timer_end"),
        }
        self.store.add_many([{**reading, "device": self.device.cid}])
        self.live_used_up = self.store.count_since(self.device.cid, ts - 86400) >= LIVE_BUDGET
        self.online, self.error, self.reading = True, None, reading
        if time.monotonic() >= self._timer_due:
            self._timer_due = time.monotonic() + TIMER_EVERY
            try:
                timer = await self.device.get_timer()
                reading["timer_end"] = ts + timer.time_remaining if timer else None
            except (VeSyncLoginError, VeSyncRateLimitError):
                raise
            except (VeSyncError, ClientError, TimeoutError) as exc:
                log.info("Timer not read: %s", exc)

    # --- output --------------------------------------------------------
    def status(self):
        d = self.device
        return {
            "auth": self.auth,
            "methods": self.methods,
            "error": self.error,
            "online": self.online,
            "live": self.live,
            "refresh_seconds": self.interval(),
            "live_used_up": self.live_used_up,
            "reading": self.reading,
            "device": d and {
                "name": d.device_name,
                "model": d.device_type,
                "firmware": d.current_firm_version,
            },
        }
