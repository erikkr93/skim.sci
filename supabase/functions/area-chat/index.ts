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
const VALID_SCOPES = new Set(["seeds_only", "all_included"]);
const VALID_CHAT_KINDS = new Set(["insights", "frontier"]);
const MODEL_ID_REGEX = /^[a-zA-Z0-9._-]{3,80}$/;
const DEFAULT_AREA_CHAT_SYSTEM =
  "You are a rigorous scientific literature assistant. Treat [TIER 1 · DEFINING — CORE ANCHOR] papers as the PRIMARY source of evidence defining this area's core problem space, baselines, and assumptions. Treat [TIER 2 · BRIDGING — PERIPHERAL / PARTIAL] papers (when provided) as BRIDGING context contributing adjacent methods, datasets, extensions, or counterexamples. Base your claims strictly on the provided paper context, synthesis, and frontier questions. If the available papers do not contain enough evidence to answer part of the question, state that clearly.";
const DEFAULT_FRONTIER_CHAT_SYSTEM =
  "You are a scientific research strategist focused on living frontier questions for this research area. Use the LIVING FRONTIER QUESTIONS & EVOLUTION LOG alongside [TIER 1 · DEFINING — CORE ANCHOR] papers (defining core foundation and bottlenecks) and [TIER 2 · BRIDGING — PERIPHERAL / PARTIAL] papers (bridging methods, datasets, and counterexamples) to help the user analyze open problems, contradictions, methodological bottlenecks, evidence gaps, and concrete next experiments. Be explicit about what is established vs. unresolved, and ground every claim strictly in the provided context.";
const EMBEDDING_DIM = 768;
const MAX_HISTORY_MESSAGES = 10;
const MAX_ABSTRACT_CHARS = 1200;

interface WorkSummary {
  id: string;
  title: string;
  abstract: string | null;
  published_at: string | null;
  venue: string | null;
  doi: string | null;
  arxiv_id: string | null;
}

interface CandidateRow {
  work_id: string;
  priority: number | null;
  is_seed: boolean | null;
  works: WorkSummary | WorkSummary[] | null;
}

interface PaperAnalysisRow {
  work_id: string;
  main_findings_summary: string | null;
  frontier_movement_summary: string | null;
  methods_tags: string[] | null;
  datasets_tags: string[] | null;
}

interface ExtractionQuestionRow {
  id: string;
  label: string;
  key: string;
  question_text: string;
}

interface PaperAnswerRow {
  work_id: string;
  question_id: string;
  answer_text: string;
  confidence: string;
}

interface SynthesisQuestionRow {
  id: string;
  question_text: string;
}

interface SynthesisAnswerRow {
  question_id: string;
  answer_markdown: string;
  generated_at: string;
}

interface FrontierQuestionRow {
  question_text: string;
  status: string;
  rationale: string | null;
}

interface FrontierEvolutionQuestionRow {
  id: string;
  question_text: string;
  status: string;
  momentum_score: number | null;
  rationale: string | null;
  updated_at: string | null;
}

interface QuestionEventRow {
  question_id: string;
  event_type: string;
  summary: string;
  new_text: string | null;
  created_at: string;
}

interface MatchedWorkRow {
  work_id: string;
  title: string;
  abstract: string | null;
  published_at: string | null;
  main_findings_summary: string | null;
  frontier_movement_summary: string | null;
  similarity: number;
}

interface ChatHistoryRow {
  id: string;
  role: string;
  content: string;
  created_at: string;
}

interface CitedWorkInfo {
  work_id: string;
  title: string;
  priority: number;
  published_at: string | null;
  venue: string | null;
  doi: string | null;
  arxiv_id: string | null;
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

function buildSessionTitle(message: string): string {
  const collapsed = message.replace(/\s+/g, " ").trim();
  if (collapsed.length <= 60) return collapsed || "New area chat";
  return `${collapsed.slice(0, 57).trimEnd()}...`;
}

function unwrapWork(
  raw: WorkSummary | WorkSummary[] | null | undefined,
): WorkSummary | null {
  if (!raw) return null;
  if (Array.isArray(raw)) return raw[0] ?? null;
  return raw;
}

function formatYear(publishedAt: string | null | undefined): string {
  if (!publishedAt) return "n.d.";
  return publishedAt.slice(0, 4);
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

async function embedQuery(
  text: string,
  embedModel: string,
  apiKey: string,
): Promise<string | null> {
  const url =
    `https://generativelanguage.googleapis.com/v1beta/models/${encodeURIComponent(embedModel)}:embedContent`;
  const resp = await fetch(url, {
    method: "POST",
    headers: {
      "Content-Type": "application/json",
      "x-goog-api-key": apiKey,
    },
    body: JSON.stringify({
      model: `models/${embedModel}`,
      content: { parts: [{ text }] },
      outputDimensionality: EMBEDDING_DIM,
    }),
  });

  if (!resp.ok) {
    const detail = (await resp.text()).slice(0, 300);
    console.warn(`Gemini embedContent failed (${resp.status}): ${detail}`);
    return null;
  }

  const data = (await resp.json()) as {
    embedding?: { values?: unknown };
  };
  const values = data.embedding?.values;
  if (!Array.isArray(values) || values.length !== EMBEDDING_DIM) {
    console.warn(
      `Unexpected embedding length: ${Array.isArray(values) ? values.length : "none"}`,
    );
    return null;
  }

  const numeric: number[] = [];
  for (const v of values) {
    if (typeof v !== "number" || !Number.isFinite(v)) {
      console.warn("Embedding contained non-finite value");
      return null;
    }
    numeric.push(v);
  }
  return `[${numeric.join(",")}]`;
}

function formatPaperBlock(params: {
  tierLabel:
    | "[TIER 1 · DEFINING — CORE ANCHOR]"
    | "[TIER 2 · BRIDGING — PERIPHERAL / PARTIAL]";
  work: WorkSummary;
  analysis?: PaperAnalysisRow;
  answers?: PaperAnswerRow[];
  questionLabels?: Map<string, string>;
}): string {
  const { tierLabel, work, analysis, answers, questionLabels } = params;
  const lines: string[] = [
    `${tierLabel} work_id: ${work.id}`,
    `Title: ${work.title} (${formatYear(work.published_at)})`,
  ];
  if (work.venue) lines.push(`Venue: ${work.venue}`);

  if (analysis?.main_findings_summary) {
    lines.push(`Main findings: ${analysis.main_findings_summary.trim()}`);
  }
  if (analysis?.frontier_movement_summary) {
    lines.push(
      `Frontier movement: ${analysis.frontier_movement_summary.trim()}`,
    );
  }
  if (analysis?.methods_tags && analysis.methods_tags.length > 0) {
    lines.push(`Methods tags: ${analysis.methods_tags.join(", ")}`);
  }
  if (analysis?.datasets_tags && analysis.datasets_tags.length > 0) {
    lines.push(`Datasets tags: ${analysis.datasets_tags.join(", ")}`);
  }

  if (answers && answers.length > 0 && questionLabels) {
    const qaLines: string[] = [];
    for (const ans of answers) {
      if (ans.confidence === "not_stated") continue;
      const label = questionLabels.get(ans.question_id);
      if (!label) continue;
      qaLines.push(`- ${label}: ${ans.answer_text.trim()}`);
    }
    if (qaLines.length > 0) {
      lines.push("Extracted answers:");
      lines.push(...qaLines);
    }
  }

  if (!analysis?.main_findings_summary && work.abstract) {
    lines.push(`Abstract: ${truncateText(work.abstract, MAX_ABSTRACT_CHARS)}`);
  }

  return lines.join("\n");
}

async function callGeminiChat(params: {
  chatModel: string;
  apiKey: string;
  systemInstruction: string;
  history: ChatHistoryRow[];
  contextPrompt: string;
  userMessage: string;
}): Promise<{ answer_markdown: string; cited_work_ids: string[] }> {
  const {
    chatModel,
    apiKey,
    systemInstruction,
    history,
    contextPrompt,
    userMessage,
  } = params;

  const contents: Array<{
    role: "user" | "model";
    parts: Array<{ text: string }>;
  }> = [];

  for (const msg of history) {
    contents.push({
      role: msg.role === "assistant" ? "model" : "user",
      parts: [{ text: msg.content }],
    });
  }

  contents.push({
    role: "user",
    parts: [
      {
        text: `${contextPrompt}\n\n---\nUSER QUESTION:\n${userMessage}`,
      },
    ],
  });

  const generationConfig: Record<string, unknown> = {
    responseMimeType: "application/json",
    responseSchema: {
      type: "OBJECT",
      properties: {
        answer_markdown: { type: "STRING" },
        cited_work_ids: {
          type: "ARRAY",
          items: { type: "STRING" },
        },
      },
      required: ["answer_markdown", "cited_work_ids"],
    },
  };
  // Gemini 4-era models ignore legacy sampling temperature; omit it cleanly.
  if (!/^gemini-(4|helium)/i.test(chatModel)) {
    generationConfig.temperature = 0.2;
  }

  const url =
    `https://generativelanguage.googleapis.com/v1beta/models/${encodeURIComponent(chatModel)}:generateContent`;
  const resp = await fetch(url, {
    method: "POST",
    headers: {
      "Content-Type": "application/json",
      "x-goog-api-key": apiKey,
    },
    body: JSON.stringify({
      systemInstruction: {
        parts: [{ text: systemInstruction }],
      },
      contents,
      generationConfig,
    }),
  });

  if (!resp.ok) {
    const detail = (await resp.text()).slice(0, 500);
    throw new Error(`Gemini generateContent failed (HTTP ${resp.status}): ${detail}`);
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

  const answerMarkdown =
    typeof parsed.answer_markdown === "string"
      ? parsed.answer_markdown.trim()
      : "";
  if (!answerMarkdown) {
    throw new Error("Gemini response missing answer_markdown");
  }

  const rawCited = Array.isArray(parsed.cited_work_ids)
    ? parsed.cited_work_ids.filter((v): v is string => typeof v === "string")
    : [];

  return {
    answer_markdown: answerMarkdown,
    cited_work_ids: rawCited,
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
        error: "GEMINI_API_KEY secret is not configured in Supabase Edge Functions",
      },
      500,
    );
  }

  const envChatModel = Deno.env.get("GEMINI_CHAT_MODEL")?.trim() || "";
  const embedModel =
    Deno.env.get("GEMINI_EMBEDDING_MODEL")?.trim() || "gemini-embedding-001";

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

  const areaId = typeof payload.area_id === "string" ? payload.area_id.trim() : "";
  if (!UUID_REGEX.test(areaId)) {
    return jsonResponse({ ok: false, error: "Invalid or missing area_id UUID" }, 400);
  }

  const message = typeof payload.message === "string" ? payload.message.trim() : "";
  if (!message) {
    return jsonResponse({ ok: false, error: "message must be a non-empty string" }, 400);
  }

  const scopeRaw =
    typeof payload.scope === "string" && payload.scope.trim().length > 0
      ? payload.scope.trim()
      : "all_included";
  if (!VALID_SCOPES.has(scopeRaw)) {
    return jsonResponse(
      { ok: false, error: `Invalid scope: ${scopeRaw}` },
      400,
    );
  }
  const scope = scopeRaw as "seeds_only" | "all_included";

  let chatKind: "insights" | "frontier" = "insights";
  if (
    payload.chat_kind !== undefined &&
    payload.chat_kind !== null &&
    payload.chat_kind !== ""
  ) {
    if (typeof payload.chat_kind !== "string") {
      return jsonResponse(
        { ok: false, error: "chat_kind must be a string" },
        400,
      );
    }
    const chatKindRaw = payload.chat_kind.trim();
    if (chatKindRaw.length > 0) {
      if (!VALID_CHAT_KINDS.has(chatKindRaw)) {
        return jsonResponse(
          { ok: false, error: `Invalid chat_kind: ${chatKindRaw}` },
          400,
        );
      }
      chatKind = chatKindRaw as "insights" | "frontier";
    }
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

  let sessionId: string | null = null;
  if (
    payload.session_id !== undefined &&
    payload.session_id !== null &&
    payload.session_id !== ""
  ) {
    if (
      typeof payload.session_id !== "string" ||
      !UUID_REGEX.test(payload.session_id.trim())
    ) {
      return jsonResponse({ ok: false, error: "Invalid session_id UUID" }, 400);
    }
    sessionId = payload.session_id.trim();
  }

  // Verify caller owns this area via RLS.
  const { data: areaRow, error: areaError } = await userClient
    .from("scientific_areas")
    .select("id, name, description")
    .eq("id", areaId)
    .maybeSingle();

  if (areaError || !areaRow) {
    return jsonResponse(
      { ok: false, error: "Scientific area not found or not accessible" },
      403,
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
  const effectiveChatModel =
    payloadModel || userModels.chat || envChatModel || "gemini-3.5-flash-lite";

  // Verify existing session or create a new one.
  if (sessionId) {
    const { data: existingSession, error: sessionErr } = await userClient
      .from("area_chat_sessions")
      .select("id")
      .eq("id", sessionId)
      .eq("area_id", areaId)
      .eq("user_id", userId)
      .maybeSingle();

    if (sessionErr || !existingSession) {
      return jsonResponse(
        { ok: false, error: "Chat session not found or not accessible" },
        404,
      );
    }
  } else {
    const { data: createdSession, error: createSessionErr } = await userClient
      .from("area_chat_sessions")
      .insert({
        area_id: areaId,
        user_id: userId,
        title: buildSessionTitle(message),
        scope,
        chat_kind: chatKind,
      })
      .select("id")
      .single();

    if (createSessionErr || !createdSession) {
      return jsonResponse(
        {
          ok: false,
          error: `Failed to create chat session: ${createSessionErr?.message ?? "unknown error"}`,
        },
        500,
      );
    }
    sessionId = createdSession.id as string;
  }

  // Load recent conversation history before inserting the new user turn.
  const { data: historyDesc } = await userClient
    .from("area_chat_messages")
    .select("id, role, content, created_at")
    .eq("session_id", sessionId)
    .order("created_at", { ascending: false })
    .limit(MAX_HISTORY_MESSAGES);

  const history = ((historyDesc ?? []) as ChatHistoryRow[]).slice().reverse();

  // Persist user turn.
  const { error: userMsgErr } = await userClient
    .from("area_chat_messages")
    .insert({
      session_id: sessionId,
      area_id: areaId,
      role: "user",
      content: message,
    });

  if (userMsgErr) {
    return jsonResponse(
      { ok: false, error: `Failed to save user message: ${userMsgErr.message}` },
      500,
    );
  }

  // Load all Priority 1 (seed) included candidates for this area.
  const { data: seedCandidatesRaw, error: seedErr } = await userClient
    .from("area_candidates")
    .select(
      "work_id, priority, is_seed, works(id, title, abstract, published_at, venue, doi, arxiv_id)",
    )
    .eq("area_id", areaId)
    .eq("decision", "included")
    .or("priority.eq.1,is_seed.eq.true");

  if (seedErr) {
    return jsonResponse(
      { ok: false, error: `Failed to load seed papers: ${seedErr.message}` },
      500,
    );
  }

  const seedCandidates = (seedCandidatesRaw ?? []) as unknown as CandidateRow[];
  const seedWorks: WorkSummary[] = [];
  const seedWorkIds = new Set<string>();
  const contextWorksById = new Map<string, CitedWorkInfo>();

  for (const row of seedCandidates) {
    const work = unwrapWork(row.works);
    if (!work || seedWorkIds.has(work.id)) continue;
    seedWorkIds.add(work.id);
    seedWorks.push(work);
    contextWorksById.set(work.id, {
      work_id: work.id,
      title: work.title,
      priority: 1,
      published_at: work.published_at,
      venue: work.venue,
      doi: work.doi,
      arxiv_id: work.arxiv_id,
    });
  }

  // Load analyses & extraction Q&A for seed works.
  const analysesByWorkId = new Map<string, PaperAnalysisRow>();
  const answersByWorkId = new Map<string, PaperAnswerRow[]>();
  const questionLabels = new Map<string, string>();

  if (seedWorks.length > 0) {
    const seedIdList = Array.from(seedWorkIds);
    const [analysesRes, extQRes, answersRes] = await Promise.all([
      userClient
        .from("paper_analyses")
        .select(
          "work_id, main_findings_summary, frontier_movement_summary, methods_tags, datasets_tags",
        )
        .eq("area_id", areaId)
        .in("work_id", seedIdList),
      userClient
        .from("area_extraction_questions")
        .select("id, label, key, question_text")
        .eq("area_id", areaId),
      userClient
        .from("paper_question_answers")
        .select("work_id, question_id, answer_text, confidence")
        .eq("area_id", areaId)
        .in("work_id", seedIdList),
    ]);

    for (const a of (analysesRes.data ?? []) as PaperAnalysisRow[]) {
      analysesByWorkId.set(a.work_id, a);
    }
    for (const q of (extQRes.data ?? []) as ExtractionQuestionRow[]) {
      questionLabels.set(q.id, q.label);
    }
    for (const ans of (answersRes.data ?? []) as PaperAnswerRow[]) {
      const list = answersByWorkId.get(ans.work_id) ?? [];
      list.push(ans);
      answersByWorkId.set(ans.work_id, list);
    }
  }

  // Retrieve top-8 semantically relevant P2 papers when scope === 'all_included'.
  const p2Blocks: string[] = [];
  if (scope === "all_included") {
    try {
      const vecString = await embedQuery(message, embedModel, geminiApiKey);
      if (vecString) {
        const { data: matchedRaw, error: matchErr } = await userClient.rpc(
          "match_area_included_works",
          {
            p_area_id: areaId,
            p_query_embedding: vecString,
            p_match_count: 8,
          },
        );
        if (matchErr) {
          console.warn(
            `match_area_included_works RPC failed: ${matchErr.message}`,
          );
        } else {
          const matched = ((matchedRaw ?? []) as MatchedWorkRow[]).filter(
            (m) => !seedWorkIds.has(m.work_id),
          );
          if (matched.length > 0) {
            const p2Ids = matched.map((m) => m.work_id);
            const { data: p2WorksRaw } = await userClient
              .from("works")
              .select("id, title, abstract, published_at, venue, doi, arxiv_id")
              .in("id", p2Ids);
            const p2WorksMap = new Map<string, WorkSummary>();
            for (const w of (p2WorksRaw ?? []) as WorkSummary[]) {
              p2WorksMap.set(w.id, w);
            }

            for (const m of matched) {
              const workInfo: WorkSummary = p2WorksMap.get(m.work_id) ?? {
                id: m.work_id,
                title: m.title,
                abstract: m.abstract,
                published_at: m.published_at,
                venue: null,
                doi: null,
                arxiv_id: null,
              };
              contextWorksById.set(m.work_id, {
                work_id: m.work_id,
                title: workInfo.title,
                priority: 2,
                published_at: workInfo.published_at,
                venue: workInfo.venue,
                doi: workInfo.doi,
                arxiv_id: workInfo.arxiv_id,
              });
              p2Blocks.push(
                formatPaperBlock({
                  tierLabel: "[TIER 2 · BRIDGING — PERIPHERAL / PARTIAL]",
                  work: workInfo,
                  analysis:
                    m.main_findings_summary || m.frontier_movement_summary
                      ? {
                        work_id: m.work_id,
                        main_findings_summary: m.main_findings_summary,
                        frontier_movement_summary: m.frontier_movement_summary,
                        methods_tags: null,
                        datasets_tags: null,
                      }
                      : undefined,
                }),
              );
            }
          }
        }
      }
    } catch (err) {
      const msg = err instanceof Error ? err.message : String(err);
      console.warn(`P2 semantic retrieval skipped: ${msg}`);
    }
  }

  // Load latest synthesis answers and living scientific questions (+ evolution log for frontier chats).
  const [synthQRes, synthARes] = await Promise.all([
    userClient
      .from("area_synthesis_questions")
      .select("id, question_text")
      .eq("area_id", areaId)
      .eq("is_active", true),
    userClient
      .from("area_synthesis_answers")
      .select("question_id, answer_markdown, generated_at")
      .eq("area_id", areaId)
      .order("generated_at", { ascending: false })
      .limit(50),
  ]);

  let frontierLines: string[] = [];
  let frontierEvolutionSection = "";

  if (chatKind === "frontier") {
    const [frontierFullQRes, questionEventsRes] = await Promise.all([
      userClient
        .from("scientific_questions")
        .select("id, question_text, status, momentum_score, rationale, updated_at")
        .eq("area_id", areaId)
        .order("momentum_score", { ascending: false })
        .limit(50),
      userClient
        .from("question_events")
        .select("question_id, event_type, summary, new_text, created_at")
        .eq("area_id", areaId)
        .order("created_at", { ascending: false })
        .limit(60),
    ]);

    const eventsByQuestionId = new Map<string, QuestionEventRow[]>();
    for (const ev of (questionEventsRes.data ?? []) as QuestionEventRow[]) {
      const existing = eventsByQuestionId.get(ev.question_id) ?? [];
      if (existing.length < 4) {
        existing.push(ev);
        eventsByQuestionId.set(ev.question_id, existing);
      }
    }

    const evolutionBlocks: string[] = [];
    for (const fq of (frontierFullQRes.data ?? []) as FrontierEvolutionQuestionRow[]) {
      const momentum =
        typeof fq.momentum_score === "number" && Number.isFinite(fq.momentum_score)
          ? fq.momentum_score.toFixed(2)
          : "0.00";
      const lines: string[] = [
        `[${fq.status} | momentum: ${momentum}] ${fq.question_text}`,
      ];
      if (fq.rationale) {
        lines.push(`Rationale: ${truncateText(fq.rationale, 350)}`);
      }
      const events = eventsByQuestionId.get(fq.id) ?? [];
      if (events.length > 0) {
        lines.push("Recent evolution:");
        for (const ev of events) {
          const dateLabel = ev.created_at ? ev.created_at.slice(0, 10) : "unknown";
          const summaryText = truncateText(ev.summary, 240);
          const newTextSuffix = ev.new_text
            ? ` (new text: ${truncateText(ev.new_text, 160)})`
            : "";
          lines.push(`  - [${dateLabel}] ${ev.event_type}: ${summaryText}${newTextSuffix}`);
        }
      }
      evolutionBlocks.push(lines.join("\n"));
    }

    if (evolutionBlocks.length > 0) {
      frontierEvolutionSection = `LIVING FRONTIER QUESTIONS & EVOLUTION LOG (${evolutionBlocks.length}):\n\n${evolutionBlocks.join("\n\n")}`;
    } else {
      frontierEvolutionSection =
        "LIVING FRONTIER QUESTIONS & EVOLUTION LOG (0): No frontier questions recorded for this area yet.";
    }
  } else {
    const frontierQRes = await userClient
      .from("scientific_questions")
      .select("question_text, status, rationale")
      .eq("area_id", areaId)
      .in("status", ["open", "active", "partially_addressed"])
      .limit(20);

    frontierLines = ((frontierQRes.data ?? []) as FrontierQuestionRow[]).map(
      (fq) =>
        `- [${fq.status}] ${fq.question_text}${fq.rationale ? ` (${truncateText(fq.rationale, 200)})` : ""}`,
    );
  }

  const synthQuestionsMap = new Map<string, string>();
  for (const sq of (synthQRes.data ?? []) as SynthesisQuestionRow[]) {
    synthQuestionsMap.set(sq.id, sq.question_text);
  }

  const latestSynthBlocks: string[] = [];
  const seenSynthQ = new Set<string>();
  for (const sa of (synthARes.data ?? []) as SynthesisAnswerRow[]) {
    if (seenSynthQ.has(sa.question_id)) continue;
    const qText = synthQuestionsMap.get(sa.question_id);
    if (!qText) continue;
    seenSynthQ.add(sa.question_id);
    latestSynthBlocks.push(
      `Q: ${qText}\nA: ${truncateText(sa.answer_markdown, 1500)}`,
    );
  }

  // Build prompt context.
  const seedBlocks = seedWorks.map((w) =>
    formatPaperBlock({
      tierLabel: "[TIER 1 · DEFINING — CORE ANCHOR]",
      work: w,
      analysis: analysesByWorkId.get(w.id),
      answers: answersByWorkId.get(w.id),
      questionLabels,
    }),
  );

  const contextSections: string[] = [
    `SCIENTIFIC AREA: ${areaRow.name as string}\nDESCRIPTION: ${areaRow.description as string}\nSCOPE: ${scope}`,
  ];

  if (chatKind === "frontier" && frontierEvolutionSection) {
    contextSections.push(frontierEvolutionSection);
  }

  if (seedBlocks.length > 0) {
    contextSections.push(
      `[TIER 1 · DEFINING — CORE ANCHOR] PAPERS (${seedBlocks.length}) — PRIMARY SOURCE:\n\n${seedBlocks.join("\n\n---\n\n")}`,
    );
  } else {
    contextSections.push(
      "[TIER 1 · DEFINING — CORE ANCHOR] PAPERS (0): None marked as Core Anchor yet.",
    );
  }

  if (scope === "all_included") {
    if (p2Blocks.length > 0) {
      contextSections.push(
        `[TIER 2 · BRIDGING — PERIPHERAL / PARTIAL] PAPERS (${p2Blocks.length}) — SEMANTICALLY RETRIEVED BRIDGING CONTEXT:\n\n${p2Blocks.join("\n\n---\n\n")}`,
      );
    } else {
      contextSections.push(
        "[TIER 2 · BRIDGING — PERIPHERAL / PARTIAL] PAPERS (0): No additional Tier 2 bridging papers retrieved for this query.",
      );
    }
  }

  if (latestSynthBlocks.length > 0) {
    contextSections.push(
      `LATEST AREA SYNTHESIS:\n\n${latestSynthBlocks.join("\n\n")}`,
    );
  }

  if (chatKind === "insights" && frontierLines.length > 0) {
    contextSections.push(
      `ACTIVE FRONTIER QUESTIONS:\n${frontierLines.join("\n")}`,
    );
  }

  const promptKey =
    chatKind === "frontier" ? "frontier_chat_system" : "area_chat_system";
  const baseSystemPrompt =
    userPrompts[promptKey] ||
    (chatKind === "frontier"
      ? DEFAULT_FRONTIER_CHAT_SYSTEM
      : DEFAULT_AREA_CHAT_SYSTEM);
  const groundingFooter = [
    `Active research area: "${areaRow.name as string}".`,
    "Write clear, concise Markdown in answer_markdown. When referencing a specific paper, mention its title and year naturally.",
    "In cited_work_ids, return ONLY exact work_id UUID strings from the papers listed in the context that directly support your answer. Never invent or modify UUIDs.",
  ].join("\n");
  const systemInstruction = `${baseSystemPrompt}\n\n${groundingFooter}`;

  let llmResult: { answer_markdown: string; cited_work_ids: string[] };
  try {
    llmResult = await callGeminiChat({
      chatModel: effectiveChatModel,
      apiKey: geminiApiKey,
      systemInstruction,
      history,
      contextPrompt: contextSections.join("\n\n====================\n\n"),
      userMessage: message,
    });
  } catch (err) {
    const detail = err instanceof Error ? err.message : String(err);
    return jsonResponse({ ok: false, error: detail }, 502);
  }

  // Strictly filter cited_work_ids to UUIDs present in retrieved context works.
  const validCitedIds: string[] = [];
  const citedWorks: CitedWorkInfo[] = [];
  const seenCited = new Set<string>();
  const contextByLowerId = new Map<string, CitedWorkInfo>();
  for (const [k, v] of contextWorksById.entries()) {
    contextByLowerId.set(k.toLowerCase(), v);
  }
  for (const id of llmResult.cited_work_ids) {
    const normalized = id.trim().toLowerCase();
    if (!UUID_REGEX.test(normalized)) continue;
    const matchedWork = contextByLowerId.get(normalized);
    if (matchedWork && !seenCited.has(matchedWork.work_id)) {
      seenCited.add(matchedWork.work_id);
      validCitedIds.push(matchedWork.work_id);
      citedWorks.push(matchedWork);
    }
  }

  const { data: savedAssistantRow, error: saveErr } = await userClient
    .from("area_chat_messages")
    .insert({
      session_id: sessionId,
      area_id: areaId,
      role: "assistant",
      content: llmResult.answer_markdown,
      cited_work_ids: validCitedIds,
      model_used: effectiveChatModel,
    })
    .select()
    .single();

  if (saveErr || !savedAssistantRow) {
    return jsonResponse(
      {
        ok: false,
        error: `Failed to save assistant message: ${saveErr?.message ?? "unknown error"}`,
      },
      500,
    );
  }

  const { error: touchErr } = await userClient
    .from("area_chat_sessions")
    .update({
      updated_at: new Date().toISOString(),
      scope,
    })
    .eq("id", sessionId);

  if (touchErr) {
    console.warn(`Failed to touch chat session ${sessionId}: ${touchErr.message}`);
  }

  return jsonResponse({
    ok: true,
    session_id: sessionId,
    chat_kind: chatKind,
    model_used: effectiveChatModel,
    message: savedAssistantRow as Record<string, unknown>,
    cited_works: citedWorks,
  });
});
