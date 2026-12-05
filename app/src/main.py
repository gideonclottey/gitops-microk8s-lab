"""Vessel Tracker: a small situational-awareness API used as the workload for the lab.

It keeps the latest reported position of each vessel in memory and exposes
health and readiness endpoints for Kubernetes probes. The API key comes from
HashiCorp Vault: the Vault Agent sidecar renders it to a file, and the app
reads that file (see API_KEY_FILE). Nothing secret lives in Git or in the image.
"""

from __future__ import annotations

import hmac
import os
from datetime import UTC, datetime
from pathlib import Path

from fastapi import Depends, FastAPI, Header, HTTPException, status
from pydantic import BaseModel, Field

APP_VERSION = os.getenv("APP_VERSION", "dev")
API_KEY_FILE = Path(os.getenv("API_KEY_FILE", "/vault/secrets/api-key"))

app = FastAPI(title="Vessel Tracker", version=APP_VERSION)

_positions: dict[str, dict] = {}


class PositionReport(BaseModel):
    vessel_id: str = Field(min_length=1, max_length=32)
    lat: float = Field(ge=-90, le=90)
    lon: float = Field(ge=-180, le=180)
    speed_knots: float = Field(ge=0, le=60)
    heading_deg: float = Field(ge=0, lt=360)


def _load_api_key() -> str | None:
    """Read the key Vault Agent rendered. Re-read each time so a rotated
    secret is picked up without a restart."""
    if API_KEY_FILE.is_file():
        key = API_KEY_FILE.read_text(encoding="utf-8").strip()
        return key or None
    return os.getenv("API_KEY") or None  # local development only


def require_api_key(x_api_key: str | None = Header(default=None)) -> None:
    expected = _load_api_key()
    if expected is None:
        raise HTTPException(status.HTTP_503_SERVICE_UNAVAILABLE, "API key not configured")
    # Constant-time comparison, so response timing does not leak how much of
    # a guessed key was right. Compare bytes: compare_digest rejects non-ASCII str.
    if x_api_key is None or not hmac.compare_digest(x_api_key.encode(), expected.encode()):
        raise HTTPException(status.HTTP_401_UNAUTHORIZED, "Invalid API key")


@app.get("/healthz")
def healthz() -> dict:
    """Liveness: the process is up."""
    return {"status": "ok"}


@app.get("/readyz")
def readyz() -> dict:
    """Readiness: only take traffic once the Vault secret is in place."""
    if _load_api_key() is None:
        raise HTTPException(status.HTTP_503_SERVICE_UNAVAILABLE, "secret not loaded")
    return {"status": "ready", "version": APP_VERSION}


@app.post("/positions", status_code=status.HTTP_201_CREATED, dependencies=[Depends(require_api_key)])
def report_position(report: PositionReport) -> dict:
    record = report.model_dump() | {"received_at": datetime.now(UTC).isoformat()}
    _positions[report.vessel_id] = record
    return record


@app.get("/positions", dependencies=[Depends(require_api_key)])
def list_positions() -> list[dict]:
    return sorted(_positions.values(), key=lambda r: r["vessel_id"])


@app.get("/positions/{vessel_id}", dependencies=[Depends(require_api_key)])
def get_position(vessel_id: str) -> dict:
    if vessel_id not in _positions:
        raise HTTPException(status.HTTP_404_NOT_FOUND, "vessel not found")
    return _positions[vessel_id]
