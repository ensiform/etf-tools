#!/usr/bin/env python3
"""Build the ETF updater release zip."""

from __future__ import annotations

import argparse
import hashlib
import io
import sys
import zipfile
from pathlib import Path

ZIP_DATE = (1980, 1, 1, 0, 0, 0)
FILES = ("Update-ETF.cmd", "etf-update.ps1", "README.md", "LICENSE", "VERSION")


def fail(message: str) -> None:
    print(f"error: {message}", file=sys.stderr)
    raise SystemExit(1)


def zip_bytes(entries: list[tuple[str, bytes]]) -> bytes:
    buffer = io.BytesIO()
    with zipfile.ZipFile(buffer, "w", zipfile.ZIP_DEFLATED) as archive:
        for arcname, data in sorted(entries, key=lambda item: item[0]):
            info = zipfile.ZipInfo(arcname, date_time=ZIP_DATE)
            info.compress_type = zipfile.ZIP_DEFLATED
            info.external_attr = 0o644 << 16
            archive.writestr(info, data)
    return buffer.getvalue()


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--output", required=True, type=Path)
    args = parser.parse_args()

    version = Path("VERSION").read_text().strip()
    if not version:
        fail("VERSION is empty")

    entries: list[tuple[str, bytes]] = []
    for name in FILES:
        path = Path(name)
        if not path.is_file():
            fail(f"missing release file: {name}")
        entries.append((f"ETF-Update/{name}", path.read_bytes()))

    data = zip_bytes(entries)
    args.output.mkdir(parents=True, exist_ok=True)
    for path in args.output.iterdir():
        if path.is_file() and path.name in ("ETF-Update.zip", "SHA256SUMS"):
            path.unlink()

    zip_path = args.output / "ETF-Update.zip"
    zip_path.write_bytes(data)
    (args.output / "SHA256SUMS").write_text(f"{sha256_bytes(data)}  ETF-Update.zip\n")
    print(f"packaged etf-tools {version} -> {zip_path}")


if __name__ == "__main__":
    main()
