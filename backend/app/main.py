"""FastAPI HTTP service for skim.sci background jobs and PDF uploads."""

from __future__ import annotations

import hmac
import logging
from typing import Any

from fastapi import (
    BackgroundTasks,
    Depends,
    FastAPI,
    File,
    Form,
    Header,
    HTTPException,
    UploadFile,
    status,
)
from pydantic import BaseModel, Field

from app.config import Settings, get_settings
from app.db import SkimRepository
from app.fulltext.base import MAX_UPLOAD_PDF_BYTES, is_valid_pdf
from app.fulltext.cascade import FullTextCascade, build_default_cascade
from app.gemini_client import GeminiClient
from app.pipelines.analysis import run_pending_analyses
from app.pipelines.discovery import run_all_areas_discovery

logger = logging.getLogger(__name__)

app = FastAPI(title="skim.sci backend", version="0.1.0")


class ScanRequest(BaseModel):
    area_id: str | None = None
    lookback_days: int | None = Field(default=None, ge=1, le=365)


class AnalyzeRequest(BaseModel):
    area_id: str | None = None
    work_id: str | None = None
    limit: int = Field(default=20, ge=1, le=200)


def _get_settings() -> Settings:
    return get_settings()


def _get_repo(settings: Settings = Depends(_get_settings)) -> SkimRepository:
    return SkimRepository(settings)


def _get_gemini(settings: Settings = Depends(_get_settings)) -> GeminiClient:
    return GeminiClient(settings)


def _get_cascade(settings: Settings = Depends(_get_settings)) -> FullTextCascade:
    return build_default_cascade(settings)


def _verify_api_key(
    settings: Settings = Depends(_get_settings),
    x_api_key: str | None = Header(default=None, alias="X-API-Key"),
    authorization: str | None = Header(default=None, alias="Authorization"),
) -> None:
    """Enforce X-API-Key or Bearer token when backend_api_secret is configured."""
    expected = (settings.backend_api_secret or "").strip()
    if not expected:
        return

    provided: str | None = None
    if x_api_key:
        provided = x_api_key.strip()
    elif authorization and authorization.lower().startswith("bearer "):
        provided = authorization[7:].strip()

    if not provided or not hmac.compare_digest(provided, expected):
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Invalid or missing API credentials",
        )


@app.get("/health")
async def health() -> dict[str, str]:
    return {"status": "ok", "service": "skim-sci-backend"}


@app.post("/api/scan", dependencies=[Depends(_verify_api_key)])
def trigger_scan(
    payload: ScanRequest | None = None,
    settings: Settings = Depends(_get_settings),
    repo: SkimRepository = Depends(_get_repo),
    gemini: GeminiClient = Depends(_get_gemini),
) -> dict[str, Any]:
    req = payload or ScanRequest()
    runs = run_all_areas_discovery(
        repo=repo,
        gemini=gemini,
        settings=settings,
        area_id=req.area_id,
        lookback_days=req.lookback_days,
    )
    return {
        "status": "ok",
        "runs_count": len(runs),
        "runs": runs,
    }


@app.post("/api/analyze", dependencies=[Depends(_verify_api_key)])
def trigger_analyze(
    payload: AnalyzeRequest | None = None,
    settings: Settings = Depends(_get_settings),
    repo: SkimRepository = Depends(_get_repo),
    gemini: GeminiClient = Depends(_get_gemini),
    cascade: FullTextCascade = Depends(_get_cascade),
) -> dict[str, Any]:
    req = payload or AnalyzeRequest()
    results = run_pending_analyses(
        repo=repo,
        gemini=gemini,
        cascade=cascade,
        settings=settings,
        area_id=req.area_id,
        work_id=req.work_id,
        limit=req.limit,
    )
    completed = sum(1 for r in results if r.get("status") == "completed")
    failed = sum(1 for r in results if r.get("status") == "failed")
    return {
        "status": "ok",
        "processed": len(results),
        "completed": completed,
        "failed": failed,
        "results": results,
    }


def _read_bounded_upload(upload: UploadFile, max_bytes: int) -> bytes:
    """Read an uploaded file while strictly enforcing a maximum byte limit."""
    chunks: list[bytes] = []
    total = 0
    chunk_size = 1024 * 1024  # 1 MiB
    while True:
        chunk = upload.file.read(chunk_size)
        if not chunk:
            break
        total += len(chunk)
        if total > max_bytes:
            raise HTTPException(
                status_code=status.HTTP_413_REQUEST_ENTITY_TOO_LARGE,
                detail=(
                    "Uploaded PDF exceeds maximum allowed size of "
                    f"{max_bytes // (1024 * 1024)} MB"
                ),
            )
        chunks.append(chunk)
    return b"".join(chunks)


@app.post("/api/works/{work_id}/fulltext", dependencies=[Depends(_verify_api_key)])
def upload_work_fulltext(
    work_id: str,
    background_tasks: BackgroundTasks,
    file: UploadFile = File(...),
    area_id: str | None = Form(default=None),
    settings: Settings = Depends(_get_settings),
    repo: SkimRepository = Depends(_get_repo),
    gemini: GeminiClient = Depends(_get_gemini),
    cascade: FullTextCascade = Depends(_get_cascade),
) -> dict[str, Any]:
    work = repo.get_work(work_id)
    if work is None:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail=f"Work {work_id} not found",
        )

    if area_id and repo.get_area(area_id) is None:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail=f"Area {area_id} not found",
        )

    pdf_bytes = _read_bounded_upload(file, MAX_UPLOAD_PDF_BYTES)
    if not is_valid_pdf(pdf_bytes):
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Uploaded file is not a valid PDF (missing %PDF header)",
        )

    storage_path = f"works/{work_id}/paper.pdf"
    uploaded_path = repo.upload_fulltext(storage_path, pdf_bytes, "application/pdf")
    final_path = uploaded_path or storage_path
    repo.update_work_fulltext(work_id, "manual_upload", final_path)

    analysis_queued = False
    if area_id:
        repo.upsert_paper_analysis(
            area_id,
            work_id,
            {"status": "queued", "error_message": None},
        )
        background_tasks.add_task(
            run_pending_analyses,
            repo=repo,
            gemini=gemini,
            cascade=cascade,
            settings=settings,
            area_id=area_id,
            work_id=work_id,
            limit=1,
        )
        analysis_queued = True
        logger.info(
            "Queued re-analysis for area=%s work=%s after manual PDF upload", area_id, work_id
        )

    return {
        "status": "ok",
        "work_id": work_id,
        "fulltext_source": "manual_upload",
        "storage_path": final_path,
        "bytes_uploaded": len(pdf_bytes),
        "analysis_queued": analysis_queued,
    }
