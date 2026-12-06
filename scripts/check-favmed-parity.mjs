// Regra de paridade funcional com a publicação oficial do FAVMED, adaptada ao MARKYS SGA.
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";

const read = path => readFile(new URL("../" + path, import.meta.url), "utf8");
const [reception, auth, cloud, finance, publicApi, vercel, queueMerge, queueProjection] = await Promise.all([
  read("index.html"),
  read("markys-auth.js"),
  read("markys-cloud.js"),
  read("financeiro.html"),
  read("api/public-queue.js"),
  read("vercel.json"),
  read("supabase/migrations/20261206131500_markys_sga_tenant_queue_field_merge.sql"),
  read("supabase/migrations/20261206130000_markys_sga_queue_version_and_public_projection.sql"),
]);

// Navigation and reception sidebar behavior must follow FAVMED without internal sidebar scrolling.
const sidebarRule = reception.match(/\.reception-sidebar\s*\{[^}]*\}/);
assert.ok(sidebarRule, "Regra principal da barra lateral não encontrada.");
assert.doesNotMatch(sidebarRule[0], /overflow-y\s*:/, "A barra lateral não deve ter rolagem interna.");
assert.doesNotMatch(sidebarRule[0], /max-height\s*:/, "A barra lateral não deve ter altura máxima fixa.");
assert.match(reception, /href="\/consultorio\.html"\s+target="_blank"/);
assert.match(reception, /id="markys-sga-finance"[^>]*href="\/financeiro\.html"[^>]*target="_blank"/);
assert.match(auth, /window\.open\(destination,\s*"_blank",\s*"noopener"\)/);
assert.match(auth, /renderClinicIdentity\(profile\)\.catch/);

// Queue reliability: retain tenant scope while adopting the production FAVMED write/realtime protections.
for (const required of [
  "function applyQueueIntent(",
  "rememberLocalQueueVersion(",
  "deferredQueueVersions",
  "queuedWriteWorkingSnapshot",
  "createSignedUrls(",
  "markys_sga_queue_get_tenant_version",
  "markys_sga_queue_write_tenant",
]) assert.ok(cloud.includes(required), "Proteção de fila ausente: " + required);

// The public cache is optional, shared when configured, and keyed by clinic + local day.
assert.match(publicApi, /UPSTASH_REDIS_REST_URL/);
assert.match(publicApi, /markys-sga:public-queue:v2:/);
assert.match(publicApi, /clinic\s*\+\s*":"\s*\+\s*day|clinic\s*\+\s*day/);
assert.match(publicApi, /s-maxage=5/);
assert.match(publicApi, /validPayload\(payload,\s*clinic\)/);

// Finance report exports must retain MARKYS identity and the FAVMED report capabilities.
assert.match(finance, /id="exportCsv"/);
assert.match(finance, /id="exportExcel"/);
assert.match(finance, /function downloadXLSX\(/);
assert.match(finance, /function printCustomReport\(/);
assert.match(finance, /\.markys-print-report/);

// Preserve MARKYS security headers and multi-clinic server-side protections.
for (const header of ["Content-Security-Policy", "X-Content-Type-Options", "X-Frame-Options", "Referrer-Policy", "Permissions-Policy", "Strict-Transport-Security"]) {
  assert.ok(vercel.includes(header), "Cabeçalho de segurança ausente: " + header);
}
assert.match(queueMerge, /app_private\.markys_sga_queue_clinic_for_user\(p_clinic_id\)/);
assert.match(queueMerge, /markys_sga_merge_queue_patient_patch/);
assert.match(queueMerge, /v_changed_states<>1/);
assert.match(queueMerge, /Transição inválida/);
assert.match(queueProjection, /markys_sga_public_queue_tenants/);
assert.match(queueProjection, /markys_sga_queue_get_tenant_version/);
assert.match(queueProjection, /clinic_id/);
assert.match(queueProjection, /'clinic_id', v_clinic/);

console.log("MARKYS SGA FAVMED parity guardrails passed. Supabase migrations still require explicit approval before application.");
