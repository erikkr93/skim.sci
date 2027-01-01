import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "npm:@supabase/supabase-js@2";

const CORS_HEADERS: Record<string, string> = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers":
    "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

const UUID_REGEX =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const MODEL_ID_REGEX = /^[a-zA-Z0-9._-]{3,80}$/;

const DEFAULT_MODEL = "gemini-3.5-flash-lite";
const AUTO_DECLINE_EXCLUDE_REASON = "auto_declined_low_match";
const MAX_USER_GUIDANCE_CHARS = 1000;
const MAX_SEED_WORKS = 20;
const MAX_P2_WORKS = 20;
const MAX_EXCLUDED_WORKS = 15;
const MAX_ABSTRACT_CHARS = 700;
const MAX_TLDR_CHARS = 400;

const DEFAULT_REFINE_AREA_SCOPE_SYSTEM =
  "You are a senior scientific literature strategist refining a research area's scope description and retrieval configuration based on the researcher's Core Anchors (Tier 1 · Defining), Peripheral / Partial works (Tier 2 · Bridging), and manually Excluded Works (Negative Boundary). Treat [TIER 1 · DEFINING — CORE ANCHOR] papers as the canonical intellectual base defining the core problem space, baselines, and shared assumptions; [TIER 2 · BRIDGING — PERIPHERAL / PARTIAL] papers as partially overlapping works contributing adjacent methods, datasets, or counterexamples; and [NEGATIVE BOUNDARY — EXCLUDED WORK] papers (with their rejection rationales) as explicit negative boundaries preventing scope drift. Propose thoughtful, high-signal refinements while preserving the researcher's core intent. Never fabricate citations or paper details.";

const DEFAULT_REFINE_AREA_SCOPE_TASK =
  "Based on the current area configuration and triage feedback, propose an updated natural-language research scope description (2-5 clear sentences), 3-5 high-recall academic search_queries (suitable for OpenAlex, Europe PMC, and arXiv), 6-12 focused keywords, relevant arxiv_categories and biorxiv_categories (empty list if not applicable), optional exclude_terms to filter recurring noise, and a concise rationale (2-3 sentences) explaining what shifted and why.";

interface WorkSummary {
  id: string;
  title: string;
  abstract: string | null;
  published_at: string | null;
  venue: string | null;
}

interface CandidateRow {
  work_id: string;
  priority: number | null;
  is_seed: boolean | null;
  decision: string;
  exclude_reason: string | null;
  tldr: string | null;
  decided_at: string | null;
  discovered_at: string | null;
  works: WorkSummary | WorkSummary[] | null;
}

interface FeedbackWorkEntry {
  work: WorkSummary;
  excludeReason: string | null;
  tldr: string | null;
}

interface AreaRefinementResult {
  description: string;
  search_queries: string[];
  keywords: string[];
  arxiv_categories: string[];
  biorxiv_categories: string[];
  exclude_terms: string[];
  rationale: string;
}

interface AreaRefinementSuggestion extends AreaRefinementResult {
  generated_at: string;
  source: "on_demand";
  model_used: string;
  seed_count: number;
  included_count: number;
  excluded_count: number;
  fingerprint: string;
}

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

function truncateText(text: string | null | undefined, maxLen: number): string {
  if (!text) return "";
  const trimmed = text.trim();
  if (trimmed.length <= maxLen) return trimmed;
  return `${trimmed.slice(0, maxLen).trimEnd()}...`;
}

function formatYear(publishedAt: string | null | undefined): string {
  if (!publishedAt) return "n.d.";
  return publishedAt.slice(0, 4);
}

function unwrapWork(
  raw: WorkSummary | WorkSummary[] | null | undefined,
): WorkSummary | null {
  if (!raw) return null;
  if (Array.isArray(raw)) return raw[0] ?? null;
  return raw;
}

function coerceStringMap(raw: unknown): Record<string, string> {
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) {
    return {};
  }
  const out: Record<string, string> = {};
  for (const [key, value] of Object.entries(raw as Record<string, unknown>)) {
    if (typeof value === "string") {
      const trimmed = value.trim();
      if (trimmed.length > 0) {
        out[key] = trimmed;
      }
    }
  }
  return out;
}

function coerceJsonObject(raw: unknown): Record<string, unknown> {
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) {
    return {};
  }
  return { ...(raw as Record<string, unknown>) };
}

function cleanStringList(raw: unknown): string[] {
  if (!Array.isArray(raw)) return [];
  const out: string[] = [];
  const seen = new Set<string>();
  for (const item of raw) {
    if (typeof item !== "string") continue;
    const trimmed = item.trim();
    if (!trimmed) continue;
    const lower = trimmed.toLowerCase();
    if (seen.has(lower)) continue;
    seen.add(lower);
    out.push(trimmed);
  }
  return out;
}

function formatPaperEntry(
  label:
    | "[TIER 1 · DEFINING — CORE ANCHOR]"
    | "[TIER 2 · BRIDGING — PERIPHERAL / PARTIAL]"
    | "[NEGATIVE BOUNDARY — EXCLUDED WORK]",
  entry: FeedbackWorkEntry,
): string {
  const { work, excludeReason, tldr } = entry;
  const lines: string[] = [
    `${label} ${work.title} (${formatYear(work.published_at)})`,
  ];
  if (work.venue && work.venue.trim().length > 0) {
    lines.push(`Venue: ${work.venue.trim()}`);
  }
  if (
    label === "[NEGATIVE BOUNDARY — EXCLUDED WORK]" &&
    excludeReason &&
    excludeReason.trim().length > 0
  ) {
    lines.push(`Exclude reason: ${excludeReason.trim()}`);
  }
  if (work.abstract && work.abstract.trim().length > 0) {
    lines.push(`Abstract: ${truncateText(work.abstract, MAX_ABSTRACT_CHARS)}`);
  } else if (tldr && tldr.trim().length > 0) {
    lines.push(`TL;DR: ${truncateText(tldr, MAX_TLDR_CHARS)}`);
  }
  return lines.join("\n");
}

async function computeFeedbackFingerprint(
  sortedSeedIds: string[],
  p2Count: number,
  excludedCount: number,
): Promise<string> {
  const payload = `s:${sortedSeedIds.join(",")}|i:${Math.floor(p2Count / 3)}|x:${Math.floor(excludedCount / 3)}`;
  const digest = await crypto.subtle.digest(
    "SHA-256",
    new TextEncoder().encode(payload),
  );
  const bytes = new Uint8Array(digest);
  let hex = "";
  for (const b of bytes) {
    hex += b.toString(16).padStart(2, "0");
  }
  return hex.slice(0, 16);
}

async function callGeminiRefinement(params: {
  model: string;
  apiKey: string;
  systemInstruction: string;
  prompt: string;
  fallbackDescription: string;
}): Promise<AreaRefinementResult> {
  const { model, apiKey, systemInstruction, prompt, fallbackDescription } =
    params;

  const generationConfig: Record<string, unknown> = {
    responseMimeType: "application/json",
    responseSchema: {
      type: "OBJECT",
      properties: {
        description: { type: "STRING" },
        search_queries: {
          type: "ARRAY",
          items: { type: "STRING" },
        },
        keywords: {
          type: "ARRAY",
          items: { type: "STRING" },
        },
        arxiv_categories: {
          type: "ARRAY",
          items: { type: "STRING" },
        },
        biorxiv_categories: {
          type: "ARRAY",
          items: { type: "STRING" },
        },
        exclude_terms: {
          type: "ARRAY",
          items: { type: "STRING" },
        },
        rationale: { type: "STRING" },
      },
      required: [
        "description",
        "search_queries",
        "keywords",
        "arxiv_categories",
        "biorxiv_categories",
        "exclude_terms",
        "rationale",
      ],
    },
  };

  // Gemini 4-era models ignore legacy sampling temperature; omit it cleanly.
  const lowerModel = model.toLowerCase();
  if (
    !lowerModel.startsWith("gemini-4") &&
    !lowerModel.startsWith("gemini-helium")
  ) {
    generationConfig.temperature = 0.25;
  }

  const url =
    `https://generativelanguage.googleapis.com/v1beta/models/${encodeURIComponent(model)}:generateContent?key=${encodeURIComponent(apiKey)}`;
  const resp = await fetch(url, {
    method: "POST",
    headers: {
      "Content-Type": "application/json",
    },
    body: JSON.stringify({
      systemInstruction: {
        parts: [{ text: systemInstruction }],
      },
      contents: [
        {
          role: "user",
          parts: [{ text: prompt }],
        },
      ],
      generationConfig,
    }),
  });

  if (!resp.ok) {
    const detail = (await resp.text()).slice(0, 500);
    throw new Error(
      `Gemini generateContent failed (HTTP ${resp.status}): ${detail}`,
    );
  }

  const data = (await resp.json()) as {
    candidates?: Array<{
      content?: {
        parts?: Array<{ text?: string }>;
      };
    }>;
  };

  const parts = data.candidates?.[0]?.content?.parts ?? [];
  const rawText = parts.map((p) => p.text ?? "").join("").trim();
  if (!rawText) {
    throw new Error("Gemini returned an empty response");
  }

  let parsed: Record<string, unknown>;
  try {
    parsed = JSON.parse(rawText) as Record<string, unknown>;
  } catch {
    throw new Error(`Gemini returned invalid JSON: ${rawText.slice(0, 200)}`);
  }

  const description =
    typeof parsed.description === "string" && parsed.description.trim().length > 0
      ? parsed.description.trim()
      : fallbackDescription;
  const rationale =
    typeof parsed.rationale === "string" ? parsed.rationale.trim() : "";

  return {
    description,
    search_queries: cleanStringList(parsed.search_queries),
    keywords: cleanStringList(parsed.keywords),
    arxiv_categories: cleanStringList(parsed.arxiv_categories),
    biorxiv_categories: cleanStringList(parsed.biorxiv_categories),
    exclude_terms: cleanStringList(parsed.exclude_terms),
    rationale,
  };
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

  const geminiApiKey = Deno.env.get("GEMINI_API_KEY")?.trim() ?? "";
  if (!geminiApiKey) {
    return jsonResponse(
      {
        ok: false,
        error:
          "GEMINI_API_KEY secret is not configured in Supabase Edge Functions",
      },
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
  const userId = userData.user.id;

  let payload: Record<string, unknown> = {};
  try {
    const raw = await req.text();
    if (raw.trim().length > 0) {
      payload = JSON.parse(raw) as Record<string, unknown>;
    }
  } catch {
    return jsonResponse({ ok: false, error: "Invalid JSON request body" }, 400);
  }

  const areaId =
    typeof payload.area_id === "string" ? payload.area_id.trim() : "";
  if (!UUID_REGEX.test(areaId)) {
    return jsonResponse(
      { ok: false, error: "Invalid or missing area_id UUID" },
      400,
    );
  }

  let payloadModel = "";
  if (payload.model !== undefined && payload.model !== null) {
    if (typeof payload.model !== "string") {
      return jsonResponse({ ok: false, error: "model must be a string" }, 400);
    }
    const trimmedModel = payload.model.trim();
    if (trimmedModel.length > 0) {
      if (!MODEL_ID_REGEX.test(trimmedModel)) {
        return jsonResponse(
          { ok: false, error: `Invalid model identifier: ${trimmedModel}` },
          400,
        );
      }
      payloadModel = trimmedModel;
    }
  }

  let userGuidance = "";
  if (payload.user_guidance !== undefined && payload.user_guidance !== null) {
    if (typeof payload.user_guidance !== "string") {
      return jsonResponse(
        { ok: false, error: "user_guidance must be a string" },
        400,
      );
    }
    const trimmedGuidance = payload.user_guidance.trim();
    if (trimmedGuidance.length > MAX_USER_GUIDANCE_CHARS) {
      return jsonResponse(
        {
          ok: false,
          error: `user_guidance must be at most ${MAX_USER_GUIDANCE_CHARS} characters`,
        },
        400,
      );
    }
    userGuidance = trimmedGuidance;
  }

  // Load scientific area via userClient so RLS enforces ownership.
  const { data: areaRow, error: areaError } = await userClient
    .from("scientific_areas")
    .select("id, name, description, query_config")
    .eq("id", areaId)
    .maybeSingle();

  if (areaError) {
    return jsonResponse(
      { ok: false, error: "Scientific area is not accessible" },
      403,
    );
  }
  if (!areaRow) {
    return jsonResponse(
      { ok: false, error: "Scientific area not found or not accessible" },
      404,
    );
  }

  // Load per-user LLM model and prompt overrides (if any).
  const { data: llmSettingsRow } = await userClient
    .from("user_llm_settings")
    .select("models, prompts")
    .eq("user_id", userId)
    .maybeSingle();

  const userModels = coerceStringMap(llmSettingsRow?.models);
  const userPrompts = coerceStringMap(llmSettingsRow?.prompts);

  const synthesisModel =
    userModels.synthesis && MODEL_ID_REGEX.test(userModels.synthesis)
      ? userModels.synthesis
      : "";
  const triageModel =
    userModels.triage && MODEL_ID_REGEX.test(userModels.triage)
      ? userModels.triage
      : "";
  const effectiveModel =
    payloadModel || synthesisModel || triageModel || DEFAULT_MODEL;

  const systemInstruction =
    userPrompts.refine_area_scope_system || DEFAULT_REFINE_AREA_SCOPE_SYSTEM;
  const taskInstruction =
    userPrompts.refine_area_scope_task || DEFAULT_REFINE_AREA_SCOPE_TASK;

  // Load area candidates for seed/included/excluded triage feedback (newest first).
  const { data: candidatesRaw, error: candidatesErr } = await userClient
    .from("area_candidates")
    .select(
      "work_id, priority, is_seed, decision, exclude_reason, tldr, decided_at, discovered_at, works(id, title, abstract, published_at, venue)",
    )
    .eq("area_id", areaId)
    .in("decision", ["included", "excluded"])
    .order("decided_at", { ascending: false, nullsFirst: false })
    .order("discovered_at", { ascending: false })
    .limit(1000);

  if (candidatesErr) {
    return jsonResponse(
      {
        ok: false,
        error: `Failed to load area candidates: ${candidatesErr.message}`,
      },
      500,
    );
  }

  const candidates = (candidatesRaw ?? []) as unknown as CandidateRow[];
  const seedEntries: FeedbackWorkEntry[] = [];
  const p2Entries: FeedbackWorkEntry[] = [];
  const excludedEntries: FeedbackWorkEntry[] = [];
  const seenSeedIds = new Set<string>();
  const seenP2Ids = new Set<string>();
  const seenExcludedIds = new Set<string>();

  for (const row of candidates) {
    const work = unwrapWork(row.works);
    if (!work) continue;
    const isSeed = row.priority === 1 || row.is_seed === true;

    if (isSeed && row.decision !== "excluded") {
      if (!seenSeedIds.has(work.id)) {
        seenSeedIds.add(work.id);
        seedEntries.push({
          work,
          excludeReason: row.exclude_reason,
          tldr: row.tldr,
        });
      }
      continue;
    }

    if (!isSeed && row.decision === "included") {
      if (!seenP2Ids.has(work.id)) {
        seenP2Ids.add(work.id);
        p2Entries.push({
          work,
          excludeReason: row.exclude_reason,
          tldr: row.tldr,
        });
      }
      continue;
    }

    if (
      row.decision === "excluded" &&
      row.exclude_reason !== AUTO_DECLINE_EXCLUDE_REASON
    ) {
      if (!seenExcludedIds.has(work.id)) {
        seenExcludedIds.add(work.id);
        excludedEntries.push({
          work,
          excludeReason: row.exclude_reason,
          tldr: row.tldr,
        });
      }
    }
  }

  const seedCount = seedEntries.length;
  const p2Count = p2Entries.length;
  const excludedCount = excludedEntries.length;
  const sortedSeedIds = Array.from(seenSeedIds).sort();

  const existingQueryConfig = coerceJsonObject(areaRow.query_config);
  const activeConfigSnapshot = coerceJsonObject(existingQueryConfig);
  delete activeConfigSnapshot.pending_suggestions;
  delete activeConfigSnapshot.last_suggestion_fingerprint;

  const areaName = typeof areaRow.name === "string" ? areaRow.name : "";
  const areaDescription =
    typeof areaRow.description === "string" ? areaRow.description : "";

  const promptSections: string[] = [
    `SCIENTIFIC AREA: ${areaName}`,
    `CURRENT DESCRIPTION:\n${areaDescription}`,
    `CURRENT ACTIVE QUERY_CONFIG:\n${JSON.stringify(activeConfigSnapshot, null, 2)}`,
  ];

  const promptSeedEntries = seedEntries.slice(0, MAX_SEED_WORKS);
  if (promptSeedEntries.length > 0) {
    promptSections.push(
      `[TIER 1 · DEFINING — CORE ANCHOR] PAPERS (${seedCount} total, showing ${promptSeedEntries.length} newest):\n\n${promptSeedEntries
        .map((entry) =>
          formatPaperEntry("[TIER 1 · DEFINING — CORE ANCHOR]", entry),
        )
        .join("\n\n---\n\n")}`,
    );
  } else {
    promptSections.push(
      "[TIER 1 · DEFINING — CORE ANCHOR] PAPERS (0): None marked as Core Anchor yet.",
    );
  }

  const promptP2Entries = p2Entries.slice(0, MAX_P2_WORKS);
  if (promptP2Entries.length > 0) {
    promptSections.push(
      `[TIER 2 · BRIDGING — PERIPHERAL / PARTIAL] PAPERS (${p2Count} total, showing ${promptP2Entries.length} newest):\n\n${promptP2Entries
        .map((entry) =>
          formatPaperEntry("[TIER 2 · BRIDGING — PERIPHERAL / PARTIAL]", entry),
        )
        .join("\n\n---\n\n")}`,
    );
  } else {
    promptSections.push(
      "[TIER 2 · BRIDGING — PERIPHERAL / PARTIAL] PAPERS (0): None included outside Core Anchors yet.",
    );
  }

  const promptExcludedEntries = excludedEntries.slice(0, MAX_EXCLUDED_WORKS);
  if (promptExcludedEntries.length > 0) {
    promptSections.push(
      `[NEGATIVE BOUNDARY — EXCLUDED WORK] PAPERS (${excludedCount} manual total, showing ${promptExcludedEntries.length} newest):\n\n${promptExcludedEntries
        .map((entry) =>
          formatPaperEntry("[NEGATIVE BOUNDARY — EXCLUDED WORK]", entry),
        )
        .join("\n\n---\n\n")}`,
    );
  } else {
    promptSections.push(
      "[NEGATIVE BOUNDARY — EXCLUDED WORK] PAPERS (0): No manual exclusions recorded yet.",
    );
  }

  if (userGuidance.length > 0) {
    promptSections.push(`USER GUIDANCE:\n${userGuidance}`);
  }

  promptSections.push(`TASK:\n${taskInstruction}`);

  let refinement: AreaRefinementResult;
  try {
    refinement = await callGeminiRefinement({
      model: effectiveModel,
      apiKey: geminiApiKey,
      systemInstruction,
      prompt: promptSections.join("\n\n====================\n\n"),
      fallbackDescription: areaDescription,
    });
  } catch (err) {
    const rawDetail = err instanceof Error ? err.message : String(err);
    const detail = rawDetail
      .replaceAll(geminiApiKey, "[REDACTED]")
      .replaceAll(encodeURIComponent(geminiApiKey), "[REDACTED]");
    return jsonResponse({ ok: false, error: detail }, 502);
  }

  const fingerprint = await computeFeedbackFingerprint(
    sortedSeedIds,
    p2Count,
    excludedCount,
  );

  const suggestion: AreaRefinementSuggestion = {
    generated_at: new Date().toISOString(),
    source: "on_demand",
    model_used: effectiveModel,
    rationale: refinement.rationale,
    description: refinement.description,
    keywords: refinement.keywords,
    search_queries: refinement.search_queries,
    exclude_terms: refinement.exclude_terms,
    arxiv_categories: refinement.arxiv_categories,
    biorxiv_categories: refinement.biorxiv_categories,
    seed_count: seedCount,
    included_count: p2Count,
    excluded_count: excludedCount,
    fingerprint,
  };

  // CRITICAL: Only update query_config.pending_suggestions.
  // Never modify scientific_areas.description or any active query_config keys.
  const nextQueryConfig: Record<string, unknown> = {
    ...existingQueryConfig,
    pending_suggestions: suggestion,
  };

  const { error: updateErr } = await userClient
    .from("scientific_areas")
    .update({ query_config: nextQueryConfig })
    .eq("id", areaId);

  if (updateErr) {
    return jsonResponse(
      {
        ok: false,
        error: `Failed to save pending suggestions: ${updateErr.message}`,
      },
      500,
    );
  }

  return jsonResponse({
    ok: true,
    area_id: areaId,
    suggestion,
  });
});
