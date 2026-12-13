import json
import logging
import sys
import time
from datetime import datetime, timezone
from typing import Literal

from fastapi import Depends, FastAPI, HTTPException, Request
from pydantic import BaseModel, Field
from sqlalchemy import select, text
from sqlalchemy.orm import Session

from .db import Incident, get_session


class JsonFormatter(logging.Formatter):
    """One JSON object per line so Fluent Bit can parse fields without a custom parser."""

    def format(self, record: logging.LogRecord) -> str:
        payload = {
            "ts": datetime.now(timezone.utc).isoformat(),
            "level": record.levelname,
            "logger": record.name,
            "msg": record.getMessage(),
        }
        payload.update(getattr(record, "fields", {}))
        if record.exc_info:
            payload["exc"] = self.formatException(record.exc_info)
        return json.dumps(payload)


handler = logging.StreamHandler(sys.stdout)
handler.setFormatter(JsonFormatter())
logging.basicConfig(level=logging.INFO, handlers=[handler], force=True)
log = logging.getLogger("incident-desk")

app = FastAPI(title="Incident Desk")


@app.middleware("http")
async def access_log(request: Request, call_next):
    start = time.perf_counter()
    status = 500
    try:
        response = await call_next(request)
        status = response.status_code
        return response
    finally:
        # Health probes would drown out real traffic in the log index.
        if request.url.path not in ("/healthz", "/readyz"):
            log.info(
                "request",
                extra={
                    "fields": {
                        "method": request.method,
                        "path": request.url.path,
                        "status": status,
                        "duration_ms": round((time.perf_counter() - start) * 1000, 2),
                    }
                },
            )


class IncidentIn(BaseModel):
    title: str = Field(min_length=1, max_length=200)
    severity: Literal["sev1", "sev2", "sev3", "sev4"]
    description: str = ""


class IncidentPatch(BaseModel):
    status: Literal["open", "mitigated", "resolved"]


class IncidentOut(BaseModel):
    id: int
    title: str
    severity: str
    status: str
    description: str
    created_at: datetime

    model_config = {"from_attributes": True}


@app.get("/healthz")
def healthz():
    return {"status": "ok"}


@app.get("/readyz")
def readyz(session: Session = Depends(get_session)):
    session.execute(text("SELECT 1"))
    return {"status": "ready"}


@app.get("/api/incidents", response_model=list[IncidentOut])
def list_incidents(session: Session = Depends(get_session)):
    return session.scalars(select(Incident).order_by(Incident.id.desc())).all()


@app.post("/api/incidents", response_model=IncidentOut, status_code=201)
def create_incident(body: IncidentIn, session: Session = Depends(get_session)):
    incident = Incident(**body.model_dump())
    session.add(incident)
    session.commit()
    log.info("incident created", extra={"fields": {"incident_id": incident.id, "severity": incident.severity}})
    return incident


@app.patch("/api/incidents/{incident_id}", response_model=IncidentOut)
def update_incident(incident_id: int, body: IncidentPatch, session: Session = Depends(get_session)):
    incident = session.get(Incident, incident_id)
    if incident is None:
        raise HTTPException(status_code=404, detail="incident not found")
    incident.status = body.status
    session.commit()
    log.info("incident updated", extra={"fields": {"incident_id": incident.id, "incident_status": incident.status}})
    return incident
