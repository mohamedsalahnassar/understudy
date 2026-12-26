#!/usr/bin/env python3
"""Draws the pictures of the README and the documentation into docs/assets. Needs: pip install uharfbuzz"""
import pathlib, sys
sys.path.insert(0, str(pathlib.Path(__file__).parent))
from diagrams import files as diagrams
from figures import files as figures
from hero import hero

OUT = pathlib.Path(__file__).resolve().parents[2] / "docs/assets"
OUT.mkdir(parents=True, exist_ok=True)
files = {"hero.svg": hero(), **figures(), **diagrams()}
for name, svg in files.items():
    (OUT / name).write_text(svg)
    print(f"{name}: {len(svg) // 1024} KB")
