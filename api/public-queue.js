const SUPABASE_URL = process.env.SUPABASE_URL || "https://vibybosdqavejvqsuvph.supabase.co";
const SUPABASE_PUBLISHABLE_KEY = process.env.SUPABASE_PUBLISHABLE_KEY;
const CACHE_TTL_SECONDS = 5;
const CACHE_TTL_MS = CACHE_TTL_SECONDS * 1000;
const queueCache = new Map();

function manausDay() {
  const parts = new Intl.DateTimeFormat("en-CA", {
    timeZone: "America/Manaus", year: "numeric", month: "2-digit", day: "2-digit"
  }).formatToParts(new Date());
  const values = Object.fromEntries(parts.map(part => [part.type, part.value]));
  return values.year + "-" + values.month + "-" + values.day;
}
function validPayload(value, clinic) {
  return !!value && typeof value === "object" &&
    Array.isArray(value.queue) && Number.isFinite(Number(value.version)) &&
    typeof value.clinic_id === "string" && /^[0-9a-f-]{36}$/i.test(value.clinic_id) &&
    value.clinic_slug === clinic;
}
function send(res, status, body, cacheStatus = "BYPASS") {
  res.statusCode = status;
  res.setHeader("Content-Type", "application/json; charset=utf-8");
  res.setHeader("Cache-Control", status === 200 ? "public, s-maxage=5, max-age=0" : "no-store, max-age=0");
  res.setHeader("X-MARKYS-Queue-Cache", cacheStatus);
  res.end(JSON.stringify(body));
}
function redisConfig() {
  const url = process.env.UPSTASH_REDIS_REST_URL || process.env.KV_REST_API_URL || "";
  const token = process.env.UPSTASH_REDIS_REST_TOKEN || process.env.KV_REST_API_TOKEN || "";
  return url && token ? { url: url.replace(/\/$/, ""), token } : null;
}
async function redisCommand(config, command) {
  const response = await fetch(config.url, {
    method: "POST",
    headers: { Authorization: "Bearer " + config.token, "Content-Type": "application/json" },
    body: JSON.stringify(command),
    cache: "no-store"
  });
  if (!response.ok) throw new Error("Redis REST indisponível");
  const result = await response.json();
  if (result && result.error) throw new Error(String(result.error));
  return result ? result.result : null;
}
function parseCached(value, clinic) {
  try {
    const payload = typeof value === "string" ? JSON.parse(value) : value;
    return validPayload(payload, clinic) ? payload : null;
  } catch (_) { return null; }
}

export default async function handler(req, res) {
  if (req.method !== "GET") {
    res.setHeader("Allow", "GET");
    return send(res, 405, { ok: false, error: "method_not_allowed" });
  }
  if (!SUPABASE_PUBLISHABLE_KEY) {
    return send(res, 500, { ok: false, error: "sga_supabase_key_not_configured" });
  }
  const day = manausDay();
  const clinic = typeof req.query?.clinic === "string" ? req.query.clinic : "clinica-principal";
  if (!/^[a-z0-9-]{1,80}$/.test(clinic)) {
    return send(res, 400, { ok: false, error: "invalid_clinic_slug" });
  }

  const cacheKey = "markys-sga:public-queue:v2:" + clinic + ":" + day;
  const redis = redisConfig();
  if (redis) {
    try {
      const cached = parseCached(await redisCommand(redis, ["GET", cacheKey]), clinic);
      if (cached) return send(res, 200, cached, "HIT");
    } catch (_) {
      // Redis é apenas uma otimização; o Supabase continua sendo a fonte oficial.
    }
  } else {
    const cached = queueCache.get(clinic);
    if (cached && cached.day === day && Date.now() - cached.at < CACHE_TTL_MS && validPayload(cached.data, clinic)) {
      return send(res, 200, cached.data, "HIT");
    }
  }

  let lockAcquired = false;
  let lockContended = false;
  if (redis) {
    try {
      const lock = await redisCommand(redis, ["SET", cacheKey + ":refresh-lock", "1", "NX", "EX", 3]);
      lockAcquired = lock === "OK";
      lockContended = !lockAcquired;
    } catch (_) {
      // Falha no lock não deve impedir a leitura normal.
    }
  }
  if (redis && lockContended) {
    for (let attempt = 0; attempt < 5; attempt += 1) {
      await new Promise(resolve => setTimeout(resolve, 100));
      try {
        const cached = parseCached(await redisCommand(redis, ["GET", cacheKey]), clinic);
        if (cached) return send(res, 200, cached, "HIT");
      } catch (_) {}
    }
  }

  let upstream;
  try {
    upstream = await fetch(SUPABASE_URL + "/rest/v1/rpc/markys_sga_public_queue_tenant", {
      method: "POST",
      headers: { apikey: SUPABASE_PUBLISHABLE_KEY, "Content-Type": "application/json" },
      body: JSON.stringify({ p_day: day, p_clinic_slug: clinic }),
      cache: "no-store"
    });
  } catch (_) {
    return send(res, 502, { ok: false, error: "queue_source_unavailable" });
  }
  if (!upstream.ok) return send(res, 502, { ok: false, error: "queue_source_rejected_request" });
  let payload;
  try { payload = await upstream.json(); }
  catch (_) { return send(res, 502, { ok: false, error: "queue_source_invalid_response" }); }
  if (!validPayload(payload, clinic)) {
    return send(res, 502, { ok: false, error: "queue_source_invalid_payload" });
  }

  let cacheStatus = "BYPASS";
  if (redis) {
    try {
      await redisCommand(redis, ["SET", cacheKey, JSON.stringify(payload), "EX", CACHE_TTL_SECONDS]);
      cacheStatus = "MISS";
    } catch (_) {}
  } else {
    queueCache.set(clinic, { day, data: payload, at: Date.now() });
    if (queueCache.size > 20) queueCache.delete(queueCache.keys().next().value);
    cacheStatus = "MISS";
  }
  return send(res, 200, payload, cacheStatus);
}
