"""maqs pipeline: builds, validates and reports the map data packs."""

from importlib.metadata import version

# One source, pyproject.toml's version: `maqs --version` reads the same installed metadata.
__version__ = version("maqs")
