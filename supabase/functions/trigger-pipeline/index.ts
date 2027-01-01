import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "npm:@supabase/supabase-js@2";

const CORS_HEADERS: Record<string, string> = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers":
    "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

const VALID_MODES = new Set(["run-daily", "scan", "analyze", "synthesize"]);
const VALID_SYNTHESIS_TARGETS = new Set(["all", "insights", "frontier"]);
const VALID_THINKING_LEVELS = new Set([
  "minimal",
  "low",
  "medium",
  "high",
  "xhigh",
]);
const MODEL_ID_REGEX = /^[a-zA-Z0-9._-]{3,80}$/;
const UUID_REGEX =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

function jsonResponse(
  body: Record<string, unknown>,
  status = 200,
): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      ...CORS_HEADERS,
      "Content-Type": "application/json",
    },
  });
}

function resolvePublicKey(): string {
  const legacyAnon = Deno.env.get("SUPABASE_ANON_KEY");
  if (legacyAnon && legacyAnon.trim().length > 0) {
    return legacyAnon.trim();
  }
  const publishableRaw = Deno.env.get("SUPABASE_PUBLISHABLE_KEYS");
  if (publishableRaw) {
    try {
      const parsed = JSON.parse(publishableRaw) as Record<string, string>;
      if (parsed.default) return parsed.default;
      const first = Object.values(parsed)[0];
      if (first) return first;
    } catch {
      // Fall through to empty string below.
    }
  }
  return "";
}

Deno.serve(async (req: Request): Promise<Response> => {
  if (req.method === "OPTIONS") {
    return new Response(null, { status: 204, headers: CORS_HEADERS });
  }
  if (req.method !== "POST") {
    return jsonResponse({ ok: false, error: "Method not allowed" }, 405);
  }

  const authHeader = req.headers.get("Authorization") ?? "";
  if (!authHeader.startsWith("Bearer ") || authHeader.length <= 7) {
    return jsonResponse(
      { ok: false, error: "Missing or invalid Authorization header" },
      401,
    );
  }

  const supabaseUrl = Deno.env.get("SUPABASE_URL") ?? "";
  const publicKey = resolvePublicKey();
  if (!supabaseUrl || !publicKey) {
    return jsonResponse(
      { ok: false, error: "Supabase runtime environment is incomplete" },
      500,
    );
  }

  // Authenticate caller JWT explicitly (verify_jwt is false so sb_publishable_ keys work).
  const userClient = createClient(supabaseUrl, publicKey, {
    global: { headers: { Authorization: authHeader } },
    auth: { persistSession: false, autoRefreshToken: false },
  });

  const { data: userData, error: userError } = await userClient.auth.getUser();
  if (userError || !userData?.user) {
    return jsonResponse(
      { ok: false, error: "Unauthorized: invalid or expired session" },
      401,
    );
  }

  let payload: Record<string, unknown> = {};
  try {
    const raw = await req.text();
    if (raw.trim().length > 0) {
      payload = JSON.parse(raw) as Record<string, unknown>;
    }
  } catch {
    return jsonResponse({ ok: false, error: "Invalid JSON request body" }, 400);
  }

  const modeRaw =
    typeof payload.mode === "string" && payload.mode.trim().length > 0
      ? payload.mode.trim()
      : "run-daily";
  if (!VALID_MODES.has(modeRaw)) {
    return jsonResponse(
      { ok: false, error: `Invalid mode: ${modeRaw}` },
      400,
    );
  }

  let areaId: string | null = null;
  if (payload.area_id !== undefined && payload.area_id !== null && payload.area_id !== "") {
    if (typeof payload.area_id !== "string" || !UUID_REGEX.test(payload.area_id)) {
      return jsonResponse({ ok: false, error: "Invalid area_id UUID" }, 400);
    }
    areaId = payload.area_id;

    // Verify caller owns this area via RLS.
    const { data: areaRow, error: areaError } = await userClient
      .from("scientific_areas")
      .select("id")
      .eq("id", areaId)
      .maybeSingle();

    if (areaError || !areaRow) {
      return jsonResponse(
        { ok: false, error: "Scientific area not found or not accessible" },
        403,
      );
    }
  }

  let workId: string | null = null;
  if (
    payload.work_id !== undefined &&
    payload.work_id !== null &&
    payload.work_id !== ""
  ) {
    if (
      typeof payload.work_id !== "string" ||
      !UUID_REGEX.test(payload.work_id.trim())
    ) {
      return jsonResponse({ ok: false, error: "Invalid work_id UUID" }, 400);
    }
    workId = payload.work_id.trim();
  }

  let lookbackDays: number | null = null;
  if (
    payload.lookback_days !== undefined &&
    payload.lookback_days !== null &&
    payload.lookback_days !== ""
  ) {
    const parsedDays = Number(payload.lookback_days);
    if (!Number.isFinite(parsedDays) || !Number.isInteger(parsedDays)) {
      return jsonResponse(
        { ok: false, error: "lookback_days must be an integer" },
        400,
      );
    }
    lookbackDays = Math.min(36500, Math.max(1, parsedDays));
  }

  let maxCandidates: number | null = null;
  if (
    payload.max_candidates !== undefined &&
    payload.max_candidates !== null &&
    payload.max_candidates !== ""
  ) {
    const raw = payload.max_candidates;
    if (
      typeof raw !== "number" &&
      !(typeof raw === "string" && raw.trim().length > 0)
    ) {
      return jsonResponse(
        { ok: false, error: "max_candidates must be an integer" },
        400,
      );
    }
    const parsedMax = Number(raw);
    if (!Number.isFinite(parsedMax) || !Number.isInteger(parsedMax)) {
      return jsonResponse(
        { ok: false, error: "max_candidates must be an integer" },
        400,
      );
    }
    maxCandidates = Math.min(100, Math.max(1, parsedMax));
  }

  let autoDeclineThreshold: number | null = null;
  if (
    payload.auto_decline_threshold !== undefined &&
    payload.auto_decline_threshold !== null &&
    payload.auto_decline_threshold !== ""
  ) {
    const raw = payload.auto_decline_threshold;
    if (
      typeof raw !== "number" &&
      !(typeof raw === "string" && raw.trim().length > 0)
    ) {
      return jsonResponse(
        { ok: false, error: "auto_decline_threshold must be a finite number" },
        400,
      );
    }
    const parsedThreshold = Number(raw);
    if (!Number.isFinite(parsedThreshold)) {
      return jsonResponse(
        { ok: false, error: "auto_decline_threshold must be a finite number" },
        400,
      );
    }
    autoDeclineThreshold = Math.min(1.0, Math.max(0.0, parsedThreshold));
  }

  let synthesisTarget: string | null = null;
  if (
    payload.synthesis_target !== undefined &&
    payload.synthesis_target !== null &&
    payload.synthesis_target !== ""
  ) {
    if (typeof payload.synthesis_target !== "string") {
      return jsonResponse(
        { ok: false, error: "synthesis_target must be a string" },
        400,
      );
    }
    const trimmedTarget = payload.synthesis_target.trim();
    if (trimmedTarget.length > 0) {
      if (!VALID_SYNTHESIS_TARGETS.has(trimmedTarget)) {
        return jsonResponse(
          { ok: false, error: `Invalid synthesis_target: ${trimmedTarget}` },
          400,
        );
      }
      synthesisTarget = trimmedTarget;
    }
  }

  let thinkingLevel: string | null = null;
  if (
    payload.thinking_level !== undefined &&
    payload.thinking_level !== null &&
    payload.thinking_level !== ""
  ) {
    if (typeof payload.thinking_level !== "string") {
      return jsonResponse(
        { ok: false, error: "thinking_level must be a string" },
        400,
      );
    }
    const trimmedThinking = payload.thinking_level.trim().toLowerCase();
    if (trimmedThinking.length > 0) {
      if (!VALID_THINKING_LEVELS.has(trimmedThinking)) {
        return jsonResponse(
          { ok: false, error: `Invalid thinking_level: ${trimmedThinking}` },
          400,
        );
      }
      thinkingLevel = trimmedThinking;
    }
  }

  let modelOverride: string | null = null;
  if (
    payload.model_override !== undefined &&
    payload.model_override !== null &&
    payload.model_override !== ""
  ) {
    if (typeof payload.model_override !== "string") {
      return jsonResponse(
        { ok: false, error: "model_override must be a string" },
        400,
      );
    }
    const trimmedModel = payload.model_override.trim();
    if (trimmedModel.length > 0) {
      if (!MODEL_ID_REGEX.test(trimmedModel)) {
        return jsonResponse(
          { ok: false, error: `Invalid model_override: ${trimmedModel}` },
          400,
        );
      }
      modelOverride = trimmedModel;
    }
  }

  const githubToken = Deno.env.get("GITHUB_ACTIONS_TOKEN")?.trim() ?? "";
  if (!githubToken) {
    return jsonResponse(
      {
        ok: false,
        error:
          "GITHUB_ACTIONS_TOKEN secret is not configured in Supabase Edge Functions",
      },
      500,
    );
  }

  const repo = Deno.env.get("GITHUB_REPO")?.trim() || "erikkr93/skim.sci";
  const workflowFile =
    Deno.env.get("GITHUB_WORKFLOW_FILE")?.trim() || "daily-scan.yml";
  const ref = Deno.env.get("GITHUB_REF")?.trim() || "main";

  const dispatchUrl =
    `https://api.github.com/repos/${repo}/actions/workflows/${workflowFile}/dispatches`;
  const supportsLookback = modeRaw !== "analyze" && modeRaw !== "synthesize";
  const supportsSynthesisTarget = modeRaw === "synthesize";
  const supportsWorkId = modeRaw === "analyze";
  const supportsModelOverride =
    modeRaw === "synthesize" ||
    modeRaw === "analyze" ||
    modeRaw === "run-daily";
  const inputs: Record<string, string> = {
    mode: modeRaw,
    area_id: areaId ?? "",
    lookback_days:
      supportsLookback && lookbackDays !== null
        ? String(lookbackDays)
        : "",
    max_candidates:
      supportsLookback && maxCandidates !== null
        ? String(maxCandidates)
        : "",
    auto_decline_threshold:
      supportsLookback && autoDeclineThreshold !== null
        ? String(autoDeclineThreshold)
        : "",
  };
  if (supportsWorkId && workId !== null) {
    inputs.work_id = workId;
  }
  if (supportsSynthesisTarget && synthesisTarget !== null) {
    inputs.synthesis_target = synthesisTarget;
  }
  if (supportsSynthesisTarget && thinkingLevel !== null) {
    inputs.thinking_level = thinkingLevel;
  }
  if (supportsModelOverride && modelOverride !== null) {
    inputs.model_override = modelOverride;
  }

  let ghResponse: Response;
  try {
    ghResponse = await fetch(dispatchUrl, {
      method: "POST",
      headers: {
        Authorization: `Bearer ${githubToken}`,
        Accept: "application/vnd.github+json",
        "X-GitHub-Api-Version": "2022-11-28",
        "Content-Type": "application/json",
        "User-Agent": "skim-sci-trigger-pipeline",
      },
      body: JSON.stringify({ ref, inputs }),
    });
  } catch (err) {
    const message = err instanceof Error ? err.message : String(err);
    return jsonResponse(
      { ok: false, error: `Failed to reach GitHub API: ${message}` },
      502,
    );
  }

  if (!ghResponse.ok) {
    const detail = (await ghResponse.text()).slice(0, 400);
    return jsonResponse(
      {
        ok: false,
        error: `GitHub dispatch failed (HTTP ${ghResponse.status}): ${detail}`,
      },
      502,
    );
  }

  return jsonResponse({
    ok: true,
    mode: modeRaw,
    area_id: areaId,
    work_id: supportsWorkId ? workId : null,
    lookback_days: supportsLookback ? lookbackDays : null,
    max_candidates: supportsLookback ? maxCandidates : null,
    auto_decline_threshold: supportsLookback ? autoDeclineThreshold : null,
    synthesis_target: supportsSynthesisTarget ? synthesisTarget : null,
    thinking_level: supportsSynthesisTarget ? thinkingLevel : null,
    model_override: supportsModelOverride ? modelOverride : null,
    workflow_url: `https://github.com/${repo}/actions/workflows/${workflowFile}`,
  });
});
