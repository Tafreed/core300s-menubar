#!/bin/sh
# Starts the dashboard on http://127.0.0.1:8300. Pass --demo for simulated data.
cd "$(dirname "$0")" || exit 1
if [ ! -x .venv/bin/python ]; then
  if command -v uv >/dev/null; then
    uv venv -q --python '>=3.12' .venv && uv pip install -q --python .venv/bin/python -r requirements.txt
  else
    python3 -m venv .venv && .venv/bin/pip install -q -r requirements.txt
  fi || exit 1
fi
exec .venv/bin/python app.py "$@"
