"""Command-line entry point for skim.sci discovery and analysis jobs.

Usage:
    python -m app.cli scan [--area-id ID] [--lookback-days N]
    python -m app.cli analyze [--area-id ID] [--work-id ID] [--limit N] [--model MODEL]
    python -m app.cli fetch-fulltext [--area-id ID] [--work-id ID] [--limit N] [--no-queue-reanalysis]
    python -m app.cli synthesize [--area-id ID] [--target all|insights|frontier] [--model MODEL]
    python -m app.cli suggest-refinements [--area-id ID] [--model MODEL] [--guidance TEXT]
    python -m app.cli run-daily [--area-id ID] [--lookback-days N] [--limit N] [--model MODEL]
"""

from __future__ import annotations

import argparse
import json
import logging
import sys
from collections.abc import Sequence
from typing import Any


def _build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="python -m app.cli",
        description="Run skim.sci discovery scans and deep paper analysis pipelines.",
    )
    parser.add_argument(
        "--log-level",
        default="INFO",
        choices=["DEBUG", "INFO", "WARNING", "ERROR"],
        help="Logging verbosity (written to stderr so stdout stays pure JSON).",
    )
    subparsers = parser.add_subparsers(dest="command", required=True)

    scan_parser = subparsers.add_parser("scan", help="Run per-area literature discovery.")
    scan_parser.add_argument("--area-id", default=None, help="Limit scan to a single area UUID.")
    scan_parser.add_argument(
        "--lookback-days",
        type=int,
        default=None,
        help="Override default lookback window in days.",
    )
    scan_parser.add_argument(
        "--max-candidates",
        type=int,
        default=None,
        help="Override max unseen candidates evaluated per area (clamped 1-100).",
    )
    scan_parser.add_argument(
        "--auto-decline-threshold",
        type=float,
        default=None,
        help="Auto-decline candidates below this relevance score (0.0-1.0; 0 disables).",
    )

    analyze_parser = subparsers.add_parser(
        "analyze",
        help="Acquire full text and run deep analysis for included papers.",
    )
    analyze_parser.add_argument(
        "--area-id",
        default=None,
        help="Limit analysis to a single area UUID.",
    )
    analyze_parser.add_argument(
        "--work-id",
        default=None,
        help="Force-analyze a specific work UUID.",
    )
    analyze_parser.add_argument(
        "--limit",
        type=int,
        default=20,
        help="Maximum number of included papers to analyze.",
    )
    analyze_parser.add_argument(
        "--model",
        default=None,
        help="Optional Gemini model override for deep analysis and extraction backfill.",
    )

    fetch_ft_parser = subparsers.add_parser(
        "fetch-fulltext",
        help="Fetch missing full texts for included papers via OA and Bibsam/VPN institutional access.",
    )
    fetch_ft_parser.add_argument(
        "--area-id",
        default=None,
        help="Limit full-text fetching to a single area UUID.",
    )
    fetch_ft_parser.add_argument(
        "--work-id",
        default=None,
        help="Force-fetch full text for a specific work UUID.",
    )
    fetch_ft_parser.add_argument(
        "--limit",
        type=int,
        default=50,
        help="Maximum number of included works to process.",
    )
    fetch_ft_parser.add_argument(
        "--no-queue-reanalysis",
        action="store_true",
        help="Do not queue newly fetched works for re-analysis.",
    )

    synthesize_parser = subparsers.add_parser(
        "synthesize",
        help="Generate area-wide synthesis insights and/or frontier question updates.",
    )
    synthesize_parser.add_argument(
        "--area-id",
        default=None,
        help="Limit synthesis to a single area UUID.",
    )
    synthesize_parser.add_argument(
        "--target",
        choices=["all", "insights", "frontier"],
        default="all",
        help="Which synthesis outputs to generate (default: all).",
    )
    synthesize_parser.add_argument(
        "--model",
        default=None,
        help="Optional Gemini model override for synthesis.",
    )
    synthesize_parser.add_argument(
        "--thinking-level",
        choices=["minimal", "low", "medium", "high", "xhigh"],
        default=None,
        help="Optional reasoning effort level for synthesis runs.",
    )

    refinements_parser = subparsers.add_parser(
        "suggest-refinements",
        help="Generate non-destructive scope/query refinement suggestions from triage feedback.",
    )
    refinements_parser.add_argument(
        "--area-id",
        default=None,
        help="Limit refinement suggestions to a single area UUID.",
    )
    refinements_parser.add_argument(
        "--model",
        default=None,
        help="Optional Gemini model override for refinement suggestions.",
    )
    refinements_parser.add_argument(
        "--guidance",
        default=None,
        help="Optional researcher guidance steering the proposed refinement.",
    )

    daily_parser = subparsers.add_parser(
        "run-daily",
        help="Run discovery scan, deep analyses, and extraction backfill.",
    )
    daily_parser.add_argument("--area-id", default=None, help="Limit run to a single area UUID.")
    daily_parser.add_argument(
        "--lookback-days",
        type=int,
        default=None,
        help="Override default lookback window in days.",
    )
    daily_parser.add_argument(
        "--max-candidates",
        type=int,
        default=None,
        help="Override max unseen candidates evaluated per area (clamped 1-100).",
    )
    daily_parser.add_argument(
        "--auto-decline-threshold",
        type=float,
        default=None,
        help="Auto-decline candidates below this relevance score (0.0-1.0; 0 disables).",
    )
    daily_parser.add_argument(
        "--limit",
        type=int,
        default=20,
        help="Maximum number of included papers to analyze.",
    )
    daily_parser.add_argument(
        "--model",
        default=None,
        help="Optional Gemini model override for deep analysis and extraction backfill.",
    )

    return parser


def _init_runtime(command: str | None = None) -> tuple[Any, Any, Any, Any]:
    from app.config import get_settings
    from app.db import SkimRepository
    from app.fulltext.cascade import build_default_cascade
    from app.gemini_client import GeminiClient

    settings = get_settings()
    repo = SkimRepository(settings)
    if command == "fetch-fulltext":
        gemini = None
        cascade = build_default_cascade(settings, force_bibsam=True)
    else:
        gemini = GeminiClient(settings)
        cascade = build_default_cascade(settings)
    return settings, repo, gemini, cascade


def main(argv: Sequence[str] | None = None) -> int:
    parser = _build_parser()
    args = parser.parse_args(argv)

    logging.basicConfig(
        level=getattr(logging, args.log_level),
        format="%(asctime)s %(levelname)s %(name)s: %(message)s",
        stream=sys.stderr,
    )

    try:
        settings, repo, gemini, cascade = _init_runtime(args.command)
    except Exception as exc:
        logging.getLogger(__name__).exception("Fatal setup error while initializing skim.sci CLI")
        print(
            json.dumps({"status": "error", "stage": "setup", "error": str(exc)}, indent=2),
            file=sys.stdout,
        )
        return 1

    from app.pipelines.analysis import (
        backfill_missing_extraction_answers,
        run_pending_analyses,
        sync_missing_fulltexts,
    )
    from app.pipelines.discovery import (
        generate_area_refinement_suggestion,
        run_all_areas_discovery,
    )
    from app.pipelines.synthesis import run_area_synthesis

    output: dict[str, Any]
    try:
        if args.command == "scan":
            runs = run_all_areas_discovery(
                repo=repo,
                gemini=gemini,
                settings=settings,
                area_id=args.area_id,
                lookback_days=args.lookback_days,
                max_candidates=args.max_candidates,
                auto_decline_threshold=args.auto_decline_threshold,
            )
            output = {
                "command": "scan",
                "status": "ok",
                "runs_count": len(runs),
                "runs": runs,
            }
        elif args.command == "analyze":
            results = run_pending_analyses(
                repo=repo,
                gemini=gemini,
                cascade=cascade,
                settings=settings,
                area_id=args.area_id,
                work_id=args.work_id,
                limit=args.limit,
                model_override=args.model,
            )
            completed = sum(1 for r in results if r.get("status") == "completed")
            failed = sum(1 for r in results if r.get("status") == "failed")
            backfill_results = backfill_missing_extraction_answers(
                repo=repo,
                gemini=gemini,
                cascade=cascade,
                settings=settings,
                area_id=args.area_id,
                limit=args.limit,
                model_override=args.model,
            )
            backfill_completed = sum(
                1 for r in backfill_results if r.get("status") == "completed"
            )
            backfill_failed = sum(1 for r in backfill_results if r.get("status") == "failed")
            synth_results: list[dict[str, Any]] = []
            output = {
                "command": "analyze",
                "status": "ok",
                "processed": len(results),
                "completed": completed,
                "failed": failed,
                "results": results,
                "backfill": {
                    "processed": len(backfill_results),
                    "completed": backfill_completed,
                    "failed": backfill_failed,
                    "results": backfill_results,
                },
                "synthesize": {
                    "runs_count": len(synth_results),
                    "runs": synth_results,
                },
            }
        elif args.command == "fetch-fulltext":
            results = sync_missing_fulltexts(
                repo=repo,
                cascade=cascade,
                area_id=args.area_id,
                work_id=args.work_id,
                limit=args.limit,
                queue_reanalysis=not args.no_queue_reanalysis,
            )
            fetched = sum(1 for r in results if r.get("status") == "fetched")
            skipped = sum(1 for r in results if r.get("status") != "fetched")
            output = {
                "command": "fetch-fulltext",
                "status": "ok",
                "processed": len(results),
                "fetched": fetched,
                "skipped": skipped,
                "results": results,
            }
        elif args.command == "synthesize":
            synth_results = run_area_synthesis(
                repo=repo,
                gemini=gemini,
                settings=settings,
                area_id=args.area_id,
                target=args.target,
                model_override=args.model,
                thinking_level_override=args.thinking_level,
            )
            output = {
                "command": "synthesize",
                "status": "ok",
                "runs_count": len(synth_results),
                "runs": synth_results,
            }
        elif args.command == "suggest-refinements":
            areas = repo.list_active_areas(area_id=args.area_id)
            refinement_runs: list[dict[str, Any]] = []
            for area in areas:
                try:
                    refinement_runs.append(
                        generate_area_refinement_suggestion(
                            area=area,
                            repo=repo,
                            gemini=gemini,
                            settings=settings,
                            model_override=args.model,
                            user_guidance=args.guidance,
                        )
                    )
                except Exception as exc:
                    logging.getLogger(__name__).exception(
                        "Failed generating refinement suggestion for area %s", area.get("id")
                    )
                    refinement_runs.append(
                        {
                            "area_id": str(area.get("id") or ""),
                            "area_name": str(area.get("name") or ""),
                            "status": "failed",
                            "error": str(exc),
                        }
                    )
            output = {
                "command": "suggest-refinements",
                "status": "ok",
                "runs_count": len(refinement_runs),
                "runs": refinement_runs,
            }
        elif args.command == "run-daily":
            runs = run_all_areas_discovery(
                repo=repo,
                gemini=gemini,
                settings=settings,
                area_id=args.area_id,
                lookback_days=args.lookback_days,
                max_candidates=args.max_candidates,
                auto_decline_threshold=args.auto_decline_threshold,
            )
            results = run_pending_analyses(
                repo=repo,
                gemini=gemini,
                cascade=cascade,
                settings=settings,
                area_id=args.area_id,
                limit=args.limit,
                model_override=args.model,
            )
            completed = sum(1 for r in results if r.get("status") == "completed")
            failed = sum(1 for r in results if r.get("status") == "failed")
            backfill_results = backfill_missing_extraction_answers(
                repo=repo,
                gemini=gemini,
                cascade=cascade,
                settings=settings,
                area_id=args.area_id,
                limit=args.limit,
                model_override=args.model,
            )
            backfill_completed = sum(
                1 for r in backfill_results if r.get("status") == "completed"
            )
            backfill_failed = sum(1 for r in backfill_results if r.get("status") == "failed")
            synth_results = []
            output = {
                "command": "run-daily",
                "status": "ok",
                "scan": {
                    "runs_count": len(runs),
                    "runs": runs,
                },
                "analyze": {
                    "processed": len(results),
                    "completed": completed,
                    "failed": failed,
                    "results": results,
                },
                "backfill": {
                    "processed": len(backfill_results),
                    "completed": backfill_completed,
                    "failed": backfill_failed,
                    "results": backfill_results,
                },
                "synthesize": {
                    "runs_count": len(synth_results),
                    "runs": synth_results,
                },
            }
        else:  # pragma: no cover - argparse enforces valid subcommands
            parser.error(f"Unknown command: {args.command}")
            return 1
    except Exception as exc:
        logging.getLogger(__name__).exception("Fatal error executing command %s", args.command)
        print(
            json.dumps({"command": args.command, "status": "error", "error": str(exc)}, indent=2),
            file=sys.stdout,
        )
        return 1

    print(json.dumps(output, indent=2, default=str))

    if args.command == "scan":
        scan_runs = output.get("runs", [])
        if scan_runs and all(r.get("status") == "failed" for r in scan_runs):
            return 1
    elif args.command == "analyze":
        processed = int(output.get("processed", 0))
        failed_count = int(output.get("failed", 0))
        if processed > 0 and failed_count == processed:
            return 1
    elif args.command == "synthesize":
        synth_runs = output.get("runs", [])
        if synth_runs and all(r.get("status") == "failed" for r in synth_runs):
            return 1
    elif args.command == "suggest-refinements":
        ref_runs = output.get("runs", [])
        if ref_runs and all(r.get("status") == "failed" for r in ref_runs):
            return 1
    elif args.command == "run-daily":
        scan_runs = output["scan"]["runs"]
        synth_runs = output["synthesize"]["runs"]
        processed = int(output["analyze"]["processed"])
        failed_count = int(output["analyze"]["failed"])
        if scan_runs and all(r.get("status") == "failed" for r in scan_runs):
            return 1
        if not scan_runs and processed > 0 and failed_count == processed:
            return 1
        if (
            not scan_runs
            and processed == 0
            and synth_runs
            and all(r.get("status") == "failed" for r in synth_runs)
        ):
            return 1

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
