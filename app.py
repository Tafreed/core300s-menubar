"""Core 300S dashboard: a local web server around PurifierClient and Store."""

import argparse
import asyncio
import logging
import signal
import sys
from pathlib import Path

from aiohttp import web

from purifier import POLL_SECONDS, PurifierClient, SignInError
from store import RANGES, Store

HERE = Path(__file__).parent
DATA_DIR = Path.home() / "Library" / "Application Support" / "Core 300S"
CLIENT, STORE, DEMO = (web.AppKey(n) for n in ("client", "store", "demo"))


@web.middleware
async def guard(request, handler):
    """Only this machine's own page may use the API (blocks DNS rebinding and CSRF)."""
    port = request.transport.get_extra_info("sockname")[1]
    hosts = {f"127.0.0.1:{port}", f"localhost:{port}"}
    if request.host not in hosts:
        raise web.HTTPForbidden(text="Unknown host")
    if request.method == "POST":
        origin = request.headers.get("Origin")
        if request.content_type != "application/json" or (
            origin is not None and origin not in {f"http://{h}" for h in hosts}
        ):
            raise web.HTTPForbidden(text="Cross-site request refused")
    response = await handler(request)
    response.headers["Content-Security-Policy"] = (
        "default-src 'self'; img-src 'self' data:; frame-ancestors 'none'; base-uri 'none'; form-action 'none'"
    )
    response.headers["X-Content-Type-Options"] = "nosniff"
    response.headers["Cache-Control"] = "no-store"
    return response


def status_json(app):
    return web.json_response({**app[CLIENT].status(), "demo": app[DEMO]})


async def body_text(request, *names):
    try:
        body = await request.json()
        values = [body[n] for n in names]
    except (ValueError, KeyError, TypeError):
        values = [None]
    if not all(isinstance(v, str) and v.strip() for v in values):
        raise SignInError("Fill in every field.")
    return values


def sign_in_step(action):
    async def handler(request):
        try:
            await action(request)
        except SignInError as exc:
            return web.json_response({"error": str(exc)}, status=400)
        return status_json(request.app)

    return handler


async def login(request):
    email, password = await body_text(request, "email", "password")
    await request.app[CLIENT].login(email.strip(), password)


async def two_factor(request):
    code, method = await body_text(request, "code", "method")
    await request.app[CLIENT].complete_two_factor(code, method)


async def email_code(request):
    await request.app[CLIENT].send_email_code()


async def logout(request):
    await request.app[CLIENT].logout()


async def status(request):
    # The menu bar app is always running, so it only counts as watching while its menu is open.
    if "background" not in request.query:
        request.app[CLIENT].viewed()
    return status_json(request.app)


async def history(request):
    name = request.query.get("range", "24h")
    if name not in RANGES:
        raise web.HTTPBadRequest(text="Unknown range")
    device = request.app[CLIENT].device
    if device is None:
        return web.json_response(None)
    return web.json_response(request.app[STORE].history(device.cid, name))


async def index(_):
    return web.FileResponse(HERE / "static" / "index.html")


def build_app(data_dir, demo=False, poll_seconds=POLL_SECONDS):
    data_dir.mkdir(parents=True, exist_ok=True, mode=0o700)
    app = web.Application(middlewares=[guard])
    app[DEMO] = demo
    app[STORE] = Store(data_dir / "history.db", poll_seconds)
    app[CLIENT] = PurifierClient(app[STORE], data_dir / "vesync_token.json", poll_seconds)

    async def running(app):
        await app[CLIENT].start()
        yield
        await app[CLIENT].stop()
        app[STORE].close()

    app.cleanup_ctx.append(running)
    app.add_routes([
        web.get("/", index),
        web.static("/static", HERE / "static"),
        web.get("/api/status", status),
        web.get("/api/history", history),
        web.post("/api/login", sign_in_step(login)),
        web.post("/api/two-factor", sign_in_step(two_factor)),
        web.post("/api/two-factor/email", sign_in_step(email_code)),
        web.post("/api/logout", sign_in_step(logout)),
    ])
    return app


async def exit_with_parent(_):
    """The menu bar app holds our stdin open, so this fires however it ends."""
    asyncio.get_running_loop().add_reader(sys.stdin, signal.raise_signal, signal.SIGTERM)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=8300)
    parser.add_argument("--data-dir", type=Path, default=DATA_DIR)
    parser.add_argument("--demo", action="store_true", help="simulated purifier, no VeSync account")
    parser.add_argument("--exit-with-parent", action="store_true", help="stop when standard input closes")
    args = parser.parse_args()
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(name)s: %(message)s")
    if args.demo:
        from demo_cloud import demo_app

        app = demo_app()
    else:
        app = build_app(args.data_dir)
    if args.exit_with_parent:
        app.on_startup.append(exit_with_parent)
    print(f"Core 300S dashboard: http://127.0.0.1:{args.port}", flush=True)
    web.run_app(app, host="127.0.0.1", port=args.port, access_log=None, print=None)


if __name__ == "__main__":
    main()
