#!/usr/bin/env bash
export PYTHONPATH=/opt/WeKnora/docreader/proto${PYTHONPATH:+:$PYTHONPATH}
cd /opt/WeKnora
exec /opt/WeKnora/docreader/.venv/bin/python -m docreader.main
