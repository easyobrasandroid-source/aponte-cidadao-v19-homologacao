/**
 * Aponte Cidadão V19 — API de abertura pública (homologação).
 *
 * A ativação operacional é controlada por consórcio no banco:
 *  - portal_configuracoes.portal_ativo e abertura_portal_ativo
 *  - consulta_protocolo_ativo para consultas
 *  - PORTAL_INTAKE_DISABLED=true: chave de emergência para desativar toda a API
 *  - TURNSTILE_SECRET_KEY: chave secreta do Cloudflare Turnstile
 *  - PORTAL_RATE_LIMIT_PEPPER: segredo aleatório >= 32 caracteres
 *  - SUPABASE_SERVICE_ROLE_KEY: chave legada somente do servidor (injetada pelo Supabase)
 *
 * A configuração de portal no PostgreSQL TAMBÉM deve permitir a abertura.
 * NÃO colocar as chaves de serviço ou Turnstile secret no GitHub Pages.
 *
 * Segurança: CORS é uma restrição de navegador, não autenticação. A verificação
 * de Turnstile, o limitador e a RPC privada validam as solicitações.
 */

const ALLOWED_ORIGINS = new Set(["https://easyobrasandroid-source.github.io",
 "https://aponte-iluminacao.pages.dev","https://aponteiluminacao.com.br",
 "https://www.aponteiluminacao.com.br"]);
const expectedOrigin = (origin: string | null) => !!origin && ALLOWED_ORIGINS.has(origin);
const TURNSTILE_ACTION = "v19_abrir_chamado";
// JSON base64 de uma foto de 2 MB + campos do chamado (sem anexos: ~1 KB).
const MAX_BODY_BYTES = 2_850_000;
const MAX_FOTO_BYTES = 2 * 1024 * 1024;
const MAX_REQUESTS_PER_WINDOW = 5;
const WINDOW_MINUTES = 15;

type JsonRecord = Record<string, unknown>;

function reply(status: number, data: JsonRecord, origin: string | null): Response {
  const headers = new Headers({
    "content-type": "application/json; charset=utf-8",
    "cache-control": "no-store",
    "vary": "Origin",
    "x-content-type-options": "nosniff",
  });
  if (expectedOrigin(origin)) {
    headers.set("access-control-allow-origin", origin!);
  }
  return new Response(JSON.stringify(data), { status, headers });
}

function corsPreflight(origin: string | null): Response {
  if (!expectedOrigin(origin)) return reply(403, { ok: false, erro: "ORIGEM_INVALIDA" }, origin);
  return new Response(null, {
    status: 204,
    headers: {
      "access-control-allow-origin": origin!,
      "access-control-allow-methods": "POST, OPTIONS",
      "access-control-allow-headers": "content-type, apikey, authorization, x-client-info",
      "access-control-max-age": "600",
      "vary": "Origin",
    },
  });
}

function asText(value: unknown): string | null {
  return typeof value === "string" ? value : null;
}

function uuid(value: unknown): string | null {
  const s = asText(value);
  return s && /^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i.test(s) ? s : null;
}


/** Código público de 17 caracteres, compatível com a coluna gerada no Postgres.
 * O UUID legado e seu protocolo original nunca são alterados. */
function shortProtocol(id: unknown, consortiumId: unknown, createdAt: unknown): string | null {
  const callId=uuid(id);
  const consId=uuid(consortiumId);
  const raw=asText(createdAt);
  const date=raw?new Date(raw):null;
  if(!callId||!consId||!date||!Number.isFinite(date.getTime()))return null;
  const prefix=consId==="73cc692f-d184-488c-b289-b73f774a303d"?"CV":
    consId==="8fb9ffc2-9b36-43d2-8809-c6f26a943db3"?"CP":"AP";
  return prefix+String(date.getUTCFullYear()%100).padStart(2,"0")+"-"+
    callId.replace(/-/g,"").slice(0,12).toUpperCase();
}

function normalizePhone(value: unknown): string {
  return (asText(value) ?? "").replace(/[^0-9]/g, "");
}

function nullableText(value: unknown): string | null {
  return value == null ? null : asText(value);
}

function numericOrNull(value: unknown): number | null | undefined {
  if (value == null) return null;
  return typeof value === "number" && Number.isFinite(value) ? value : undefined;
}

function clientAddress(req: Request): string {
  // Cabeçalhos de encaminhamento podem ser falsificados se o proxy não os
  // normalizar. O rate-limit por IP é apenas uma camada auxiliar.
  const cf = req.headers.get("cf-connecting-ip");
  if (cf && cf.length <= 64) return cf;
  const real = req.headers.get("x-real-ip");
  if (real && real.length <= 64) return real;
  const xff = req.headers.get("x-forwarded-for");
  if (xff && xff.length <= 1024) {
    // Último endereço tende a ser o proxy mais próximo; não assumimos
    // que ele seja confiável sem validar a infraestrutura de borda.
    const parts = xff.split(",").map((part) => part.trim());
    if (parts.length) return parts[parts.length - 1].slice(0, 64);
  }
  return "origem-nao-identificada";
}

async function keyedHash(secret: string, subject: string): Promise<string> {
  const key = await crypto.subtle.importKey(
    "raw",
    new TextEncoder().encode(secret),
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"],
  );
  const raw = new Uint8Array(await crypto.subtle.sign(
    "HMAC",
    key,
    new TextEncoder().encode(subject),
  ));
  return Array.from(raw, (byte) => byte.toString(16).padStart(2, "0")).join("");
}

async function callRpc(
  supabaseUrl: string,
  serviceRoleKey: string,
  functionName: string,
  payload: JsonRecord,
): Promise<{ status: number; data: JsonRecord | null }> {
  const response = await fetch(
    supabaseUrl.replace(/\/+$/, "") + "/rest/v1/rpc/" + functionName,
    {
      method: "POST",
      headers: {
        apikey: serviceRoleKey,
        authorization: "Bearer " + serviceRoleKey,
        "content-type": "application/json",
        "cache-control": "no-store",
      },
      body: JSON.stringify(payload),
    },
  );
  const data: unknown = await response.json().catch(() => null);
  return {
    status: response.status,
    data: data && typeof data === "object" && !Array.isArray(data)
      ? data as JsonRecord
      : null,
  };
}

async function verifyTurnstile(token: string, secret: string, origin: string | null): Promise<boolean> {
  const form = new URLSearchParams({
    secret,
    response: token,
  });
  const controller = new AbortController();
  const timeout = setTimeout(() => controller.abort(), 8_000);
  try {
    const response = await fetch(
      "https://challenges.cloudflare.com/turnstile/v0/siteverify",
      {
        method: "POST",
        body: form,
        signal: controller.signal,
      },
    );
    if (!response.ok) return false;
    const result = await response.json() as JsonRecord;
    return result.success === true &&
      expectedOrigin(origin) && result.hostname === new URL(origin!).hostname &&
      result.action === TURNSTILE_ACTION;
  } finally {
    clearTimeout(timeout);
  }
}

type PublicPhoto = { data: Uint8Array; mime: string; ext: string };

// A foto só pode ser anexada à solicitação recém-criada por esta Edge Function.
// Não há permissão anônima direta para Storage nem para public.chamado_fotos.
function photoFrom(input: unknown): PublicPhoto | null {
  if (input == null) return null;
  if (typeof input !== "object" || Array.isArray(input)) throw new Error("FOTO_INVALIDA");
  const photo = input as JsonRecord;
  const mime = asText(photo.mime);
  const base64 = asText(photo.base64);
  const extensions: Record<string, string> = {
    "image/jpeg": "jpg", "image/png": "png", "image/webp": "webp",
  };
  if (!mime || !extensions[mime] || !base64 ||
      base64.length > Math.ceil(MAX_FOTO_BYTES / 3) * 4 ||
      base64.length % 4 !== 0 || !/^[A-Za-z0-9+/]+={0,2}$/.test(base64)) {
    throw new Error("FOTO_INVALIDA");
  }
  let raw: string;
  try { raw = atob(base64); } catch { throw new Error("FOTO_INVALIDA"); }
  if (!raw.length || raw.length > MAX_FOTO_BYTES) throw new Error("FOTO_INVALIDA");
  const data = Uint8Array.from(raw, (c) => c.charCodeAt(0));
  const jpeg = mime === "image/jpeg" &&
    data.length > 3 && data[0] === 0xff && data[1] === 0xd8 && data[2] === 0xff;
  const png = mime === "image/png" && data.length > 8 &&
    [137, 80, 78, 71, 13, 10, 26, 10].every((v, i) => data[i] === v);
  const webp = mime === "image/webp" && data.length > 12 &&
    String.fromCharCode(...data.subarray(0, 4)) === "RIFF" &&
    String.fromCharCode(...data.subarray(8, 12)) === "WEBP";
  if (!jpeg && !png && !webp) throw new Error("FOTO_INVALIDA");
  return { data, mime, ext: extensions[mime] };
}

function serviceHeaders(key: string, extra: Record<string, string> = {}): Headers {
  return new Headers({
    "apikey": key,
    "authorization": "Bearer " + key,
    "cache-control": "no-store",
    ...extra,
  });
}

// Executado somente após Turnstile válido e após a RPC criar/confirmar o
// chamado do consórcio. O caminho é determinístico pela chave idempotente.
async function savePublicPhoto(
  url: string,
  key: string,
  protocol: unknown,
  consortiumId: unknown,
  requestId: unknown,
  photo: PublicPhoto,
): Promise<boolean> {
  if (typeof protocol !== "string" || !/^V19P-[A-Z0-9]{20,40}$/i.test(protocol) ||
      !uuid(consortiumId) || !uuid(requestId)) {
    console.warn("[V19 foto] protocolo ou identificadores invalidos");
    return false;
  }
  const root = url.replace(/\/+$/, "");
  const resp = await fetch(root + "/rest/v1/chamados?select=id,consorcio_id,origem&protocolo=eq." +
    encodeURIComponent(protocol) + "&limit=1", {
    headers: serviceHeaders(key, { "accept": "application/json" }),
  });
  if (!resp.ok) {
    console.warn("[V19 foto] busca_chamado_http", { status: resp.status });
    return false;
  }
  const calls: unknown = await resp.json().catch(() => null);
  if (!Array.isArray(calls) || calls.length !== 1) {
    console.warn("[V19 foto] busca_chamado_quantidade", {
      quantidade: Array.isArray(calls) ? calls.length : "resposta_invalida",
    });
    return false;
  }
  const call = calls[0] as JsonRecord;
  const callId = uuid(call.id);
  if (!callId || call.consorcio_id !== consortiumId || call.origem !== "Público") {
    console.warn("[V19 foto] chamado_identidade_invalida", {
      idValido: !!callId, consorcioCorreto: call.consorcio_id === consortiumId,
      origemPublica: call.origem === "Público",
    });
    return false;
  }

  const path = String(consortiumId) + "/" + callId + "/" + String(requestId) + "." + photo.ext;
  const objectsUrl = root + "/storage/v1/object/chamado-fotos/" +
    path.split("/").map(encodeURIComponent).join("/");
  const metaUrl = root + "/rest/v1/chamado_fotos";
  const findMeta = async (): Promise<boolean> => {
    const result = await fetch(metaUrl + "?select=id&storage_path=eq." +
      encodeURIComponent(path) + "&chamado_id=eq." + encodeURIComponent(callId) +
      "&limit=1", { headers: serviceHeaders(key, { "accept": "application/json" }) });
    if (!result.ok) {
      console.warn("[V19 foto] busca_metadado_http", { status: result.status });
    }
    const rows: unknown = result.ok ? await result.json().catch(() => null) : null;
    return Array.isArray(rows) && rows.length === 1;
  };
  // Protege contra reenvio idempotente e respostas perdidas na rede.
  if (await findMeta()) return true;

  const upload = await fetch(objectsUrl, {
    method: "POST",
    headers: serviceHeaders(key, {
      "content-type": photo.mime,
      "x-upsert": "false",
    }),
    body: photo.data,
  });
  // HTTP 409 indica que a mesma tentativa já enviou o objeto. Podemos
  // recuperar o metadado faltante, sem sobrescrever um objeto anterior.
  if (!upload.ok && upload.status !== 409) {
    console.warn("[V19 foto] envio_storage_http", { status: upload.status });
    return false;
  }
  if (upload.status === 409 && await findMeta()) return true;
  const register = await fetch(metaUrl, {
    method: "POST",
    headers: serviceHeaders(key, {
      "content-type": "application/json",
      "prefer": "return=minimal",
    }),
    body: JSON.stringify({
      chamado_id: callId,
      storage_path: path,
      tipo: "ocorrencia",
      usuario_nome: "Portal público",
    }),
  });
  if (register.ok) return true;
  console.warn("[V19 foto] registro_metadado_http", { status: register.status });
  // Se o PostgREST recebeu o INSERT mas a resposta falhou, não apagar a
  // imagem: uma nova tentativa poderá encontrar o metadado pelo mesmo path.
  return await findMeta();
}

function payloadFrom(input: JsonRecord): JsonRecord | null {
  const requestKey = uuid(input.chave_requisicao);
  const consortium = uuid(input.consorcio_id);
  const city = uuid(input.cidade_id);
  const name = asText(input.solicitante_nome);
  const phone = normalizePhone(input.solicitante_tel);
  const type = asText(input.tipo);
  const area = asText(input.area);
  const amount = input.qtd;
  const lat = numericOrNull(input.latitude);
  const lng = numericOrNull(input.longitude);
  const loc = nullableText(input.loc_src) ?? "manual";
  const bairro = nullableText(input.bairro);
  const endereco = nullableText(input.endereco);
  const referencia = nullableText(input.referencia);
  const observacoes = nullableText(input.observacoes);
  if (!requestKey || !consortium || !city ||
      !name || name.trim().length < 2 || name.length > 120 ||
      phone.length < 10 || phone.length > 13 ||
      !type || type.trim().length < 2 || type.trim().length > 120 ||
      (area !== "Urbana" && area !== "Rural") ||
      typeof amount !== "number" || !Number.isInteger(amount) || amount < 1 || amount > 999 ||
      [bairro, endereco, referencia, observacoes].some((x) => x === null ? false : typeof x !== "string") ||
      (bairro?.length ?? 0) > 160 ||
      (endereco?.length ?? 0) > 300 ||
      (referencia?.length ?? 0) > 300 ||
      (observacoes?.length ?? 0) > 500 ||
      lat === undefined || lng === undefined ||
      (lat === null) !== (lng === null) ||
      (lat !== null && (lat < -90 || lat > 90)) ||
      (lng !== null && (lng < -180 || lng > 180)) ||
      !["manual", "gps_mobile", "address_geocoding", "minimap_confirmed"].includes(loc)
  ) return null;

  return {
    p_chave_requisicao: requestKey,
    p_consorcio_id: consortium,
    p_cidade_id: city,
    p_tipo: type,
    p_area: area,
    p_bairro: bairro,
    p_endereco: endereco,
    p_referencia: referencia,
    p_qtd: amount,
    p_observacoes: observacoes,
    p_solicitante_nome: name,
    p_solicitante_tel: phone,
    p_latitude: lat,
    p_longitude: lng,
    p_loc_src: loc,
  };
}

Deno.serve(async (req: Request): Promise<Response> => {
  const origin = req.headers.get("origin");
  if (req.method === "OPTIONS") return corsPreflight(origin);
  if (req.method !== "POST") return reply(405, { ok: false, erro: "METODO_INVALIDO" }, origin);
  if (!expectedOrigin(origin)) return reply(403, { ok: false, erro: "ORIGEM_INVALIDA" }, origin);

  // Controle por consórcio fica no banco (RPCs); não bloquear tudo por homologação.
  // Continua disponível um corte emergencial independente por segredo do servidor.
  if (Deno.env.get("PORTAL_INTAKE_DISABLED") === "true") {
    return reply(503, { ok: false, erro: "PORTAL_TEMPORARIAMENTE_DESATIVADO" }, origin);
  }

  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  const turnstileSecret = Deno.env.get("TURNSTILE_SECRET_KEY");
  const pepper = Deno.env.get("PORTAL_RATE_LIMIT_PEPPER");
  if (!supabaseUrl || !serviceRoleKey || !turnstileSecret || !pepper || pepper.length < 32) {
    return reply(503, { ok: false, erro: "SERVICO_NAO_CONFIGURADO" }, origin);
  }

  const mediaType = req.headers.get("content-type")?.split(";")[0]?.trim().toLowerCase();
  if (mediaType !== "application/json") {
    return reply(415, { ok: false, erro: "FORMATO_INVALIDO" }, origin);
  }

  try {
    // Limite antes de alocar o corpo inteiro. Nunca confiar apenas no
    // Content-Length, que pode estar ausente ou ser informado incorretamente.
    const advertisedSize = Number(req.headers.get("content-length") ?? 0);
    if (advertisedSize > MAX_BODY_BYTES) {
      return reply(413, { ok: false, erro: "REQUISICAO_MUITO_GRANDE" }, origin);
    }
    if (!req.body) return reply(400, { ok: false, erro: "DADOS_INVALIDOS" }, origin);
    const reader = req.body.getReader();
    const chunks: Uint8Array[] = [];
    let size = 0;
    while (true) {
      const { done, value } = await reader.read();
      if (done) break;
      size += value.byteLength;
      if (size > MAX_BODY_BYTES) {
        await reader.cancel();
        return reply(413, { ok: false, erro: "REQUISICAO_MUITO_GRANDE" }, origin);
      }
      chunks.push(value);
    }
    const bytes = new Uint8Array(size);
    let offset = 0;
    for (const chunk of chunks) {
      bytes.set(chunk, offset);
      offset += chunk.byteLength;
    }

    const parsed: unknown = JSON.parse(new TextDecoder().decode(bytes));
    if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) {
      return reply(400, { ok: false, erro: "DADOS_INVALIDOS" }, origin);
    }
    const body = parsed as JsonRecord;

    // Catálogo público por consórcio: usa SOMENTE a RPC já autorizada para
    // visitantes, que respeita os flags de ativação do portal no banco.
    // Não exige Turnstile porque não cria chamados nem expõe dados pessoais.
    if (body.acao === "listar_municipios") {
      const consortiumId = uuid(body.consorcio_id);
      if (!consortiumId) return reply(400, { ok: false, erro: "CONSORCIO_INVALIDO" }, origin);
      // Esta RPC foi concedida a anon/authenticated (NÃO a service_role).
      // Consultamos com a chave ANÔNIMA do servidor, sem ampliar permissões.
      const anonKey = Deno.env.get("SUPABASE_ANON_KEY");
      if (!anonKey) return reply(503, { ok: false, erro: "CATALOGO_NAO_CONFIGURADO" }, origin);
      const response = await fetch(
        supabaseUrl.replace(/\/+$/, "") + "/rest/v1/rpc/v19_listar_municipios_portal",
        {
          method: "POST",
          headers: {
            apikey: anonKey,
            authorization: "Bearer " + anonKey,
            "content-type": "application/json",
            "cache-control": "no-store",
          },
          body: JSON.stringify({ p_consorcio_id: consortiumId }),
        },
      );
      if (!response.ok) {
        const info: unknown = await response.json().catch(() => null);
        const code = info && typeof info === "object" && !Array.isArray(info)
          ? (info as JsonRecord).code : null;
        // Diagnóstico técnico sem expor credenciais, SQL ou dados pessoais.
        console.error("[V19 portal] catálogo RPC indisponível", {
          httpStatus: response.status,
          pgCode: typeof code === "string" ? code : "desconhecido",
        });
        return reply(503, { ok: false, erro: "CATALOGO_INDISPONIVEL" }, origin);
      }
      const rows: unknown = await response.json().catch(() => null);
      if (!Array.isArray(rows)) {
        return reply(503, { ok: false, erro: "CATALOGO_INDISPONIVEL" }, origin);
      }
      const municipios = rows
        .filter((r): r is JsonRecord =>
          r !== null && typeof r === "object" && !Array.isArray(r) &&
          uuid((r as JsonRecord).cidade_id) !== null &&
          typeof (r as JsonRecord).municipio === "string")
        .slice(0, 500)
        .map((r) => ({
          cidade_id: r.cidade_id,
          municipio: r.municipio,
          uf: typeof r.uf === "string" ? r.uf : "",
        }));
      // A lista de problemas e compartilhada por todas as cidades do
      // mesmo consorcio e e gerenciada exclusivamente pelo Master.
      // Usar service_role somente na Edge; a RPC exige flags do portal.
      const tiposResponse = await fetch(
        supabaseUrl.replace(/\/+$/, "") + "/rest/v1/rpc/v19_listar_tipos_portal",
        {
          method: "POST",
          headers: serviceHeaders(serviceRoleKey, { "content-type": "application/json" }),
          body: JSON.stringify({ p_consorcio_id: consortiumId }),
        },
      );
      if (!tiposResponse.ok) {
        console.warn("[V19 portal] catalogo de problemas indisponivel", { httpStatus: tiposResponse.status });
        return reply(503, { ok: false, erro: "CATALOGO_TIPOS_INDISPONIVEL" }, origin);
      }
      const rowsTipos: unknown = await tiposResponse.json().catch(() => null);
      if (!Array.isArray(rowsTipos)) {
        return reply(503, { ok: false, erro: "CATALOGO_TIPOS_INDISPONIVEL" }, origin);
      }
      const tipos_problema = rowsTipos
        .filter((r): r is JsonRecord => r !== null && typeof r === "object" &&
          !Array.isArray(r) && typeof r.nome === "string" &&
          r.nome.trim().length >= 2 && r.nome.length <= 120)
        .slice(0, 100)
        .map((r) => String(r.nome));
      if (!tipos_problema.length) {
        return reply(503, { ok: false, erro: "CATALOGO_TIPOS_VAZIO" }, origin);
      }
      return reply(200, { ok: true, municipios, tipos_problema }, origin);
    }

    // Consulta de andamento pública: somente protocolo V19P integral, escopo
    // do consórcio no link, rate-limit separado e dados estritamente mínimos.
    // O banco permite consultar_protocolo SOMENTE com service_role depois
    // da etapa 603. Aplicar a migracao SQL apos publicar esta Edge Function.
    // A RPC consulta apenas quando portal_ativo e consulta_protocolo_ativo=true.
    // Nunca expor chamdo(s), telefone, nome, fotos ou credenciais ao visitante.
    if (body.acao === "consultar_protocolo") {
      const consortiumId = uuid(body.consorcio_id);
      const protocol = asText(body.protocolo)?.trim().toUpperCase();
      const isShort=!!protocol && /^(CV|CP)[0-9]{2}-[A-F0-9]{12}$/.test(protocol);
      const isNumeric=!!protocol && /^[0-9]{13}$/.test(protocol);
      if (!consortiumId || !protocol ||
        (!isShort && !isNumeric && !/^V19P-[A-F0-9]{32}$/.test(protocol))) {
        return reply(400, { ok: false, erro: "PROTOCOLO_INVALIDO" }, origin);
      }
      // Separar a cota de consultas da cota de abertura de chamados.
      const rate = await callRpc(
        supabaseUrl,
        serviceRoleKey,
        "v19_portal_consumir_limite_privado",
        {
          p_chave_hash: await keyedHash(pepper, "consulta:ip:" + clientAddress(req)),
          p_janela_minutos: WINDOW_MINUTES,
          p_max_tentativas: 20,
        },
      );
      if (rate.status !== 200 || rate.data?.permitido !== true) {
        if (rate.status === 200 && rate.data?.permitido === false) {
          return reply(429, { ok: false, erro: "MUITAS_TENTATIVAS" }, origin);
        }
        return reply(503, { ok: false, erro: "CONTROLE_DE_ACESSO_INDISPONIVEL" }, origin);
      }
      // A consulta deve passar pelo rate-limit ANTES desta chamada.
      // A RPC consultar_protocolo nao e mais acessivel a anon/authenticated.
      // Apenas esta Edge Function recebe service_role (nunca o navegador).
      const response = await fetch(
        supabaseUrl.replace(/\/+$/, "") + "/rest/v1/rpc/consultar_protocolo",
        {
          method: "POST",
          headers: {
            apikey: serviceRoleKey,
            authorization: "Bearer " + serviceRoleKey,
            "content-type": "application/json",
            "cache-control": "no-store",
          },
          body: JSON.stringify({
            p_protocolo: protocol,
            p_consorcio_id: consortiumId,
          }),
        },
      );
      if (!response.ok) {
        // Logar apenas status HTTP; nunca o protocolo consultado.
        console.warn("[V19 portal] consulta de protocolo indisponivel", {
          httpStatus: response.status,
        });
        return reply(503, { ok: false, erro: "CONSULTA_INDISPONIVEL" }, origin);
      }
      const records: unknown = await response.json().catch(() => null);
      if (!Array.isArray(records)) {
        return reply(503, { ok: false, erro: "CONSULTA_INDISPONIVEL" }, origin);
      }
      if (records.length === 0) {
        // Resposta igual para protocolo inexistente, outro consórcio ou
        // consulta desativada: não revelar quais contratos estão habilitados.
        return reply(200, { ok: true, encontrado: false }, origin);
      }
      if (records.length !== 1 || !records[0] || typeof records[0] !== "object") {
        return reply(503, { ok: false, erro: "CONSULTA_INDISPONIVEL" }, origin);
      }
      // Excluidos nunca retornam na consulta publica.
      const verifyArchive=await fetch(
        supabaseUrl.replace(/\/+$/, "")+"/rest/v1/chamados?select=arquivado_em&"+
        (isNumeric?"protocolo_numerico":isShort?"protocolo_curto":"protocolo")+"=eq."+
        encodeURIComponent(protocol)+"&consorcio_id=eq."+encodeURIComponent(consortiumId)+"&limit=1",{
          headers:{apikey:serviceRoleKey,authorization:"Bearer "+serviceRoleKey}
        });
      if(!verifyArchive.ok)return reply(503,{ok:false,erro:"CONSULTA_INDISPONIVEL"},origin);
      const archived=await verifyArchive.json().catch(()=>null);
      if(!Array.isArray(archived))return reply(503,{ok:false,erro:"CONSULTA_INDISPONIVEL"},origin);
      if(archived.length!==1||archived[0]?.arquivado_em!==null)
        return reply(200,{ok:true,encontrado:false},origin);
      const record = records[0] as JsonRecord;
      if (record.protocolo !== protocol ||
          typeof record.tipo !== "string" ||
          typeof record.status !== "string" ||
          typeof record.cidade !== "string" ||
          typeof record.created_at !== "string") {
        return reply(503, { ok: false, erro: "CONSULTA_INDISPONIVEL" }, origin);
      }
      return reply(200, {
        ok: true,
        encontrado: true,
        chamado: {
          protocolo: record.protocolo,
          tipo: record.tipo,
          status: record.status,
          cidade: record.cidade,
          created_at: record.created_at,
        },
      }, origin);
    }

    const turnstileToken = asText(body.turnstile_token);
    if (!turnstileToken || turnstileToken.length > 2048) {
      return reply(400, { ok: false, erro: "VERIFICACAO_HUMANA_OBRIGATORIA" }, origin);
    }
    const payload = payloadFrom(body);
    if (!payload) return reply(400, { ok: false, erro: "DADOS_INVALIDOS" }, origin);
    // Token Ronda e opcional; se presente, e autenticado no Auth e na RPC.
    // Nenhum valor de nome/telefone fornecido pelo navegador e confiavel.
    const rondaJwt=req.headers.get("authorization");
    if(rondaJwt){
      if(!/^Bearer\s+\S{30,}$/i.test(rondaJwt))
        return reply(401,{ok:false,erro:"RONDA_NAO_AUTENTICADA"},origin);
      const authResp=await fetch(supabaseUrl.replace(/\/+$/, "")+"/auth/v1/user",{
        headers:{apikey:serviceRoleKey,authorization:rondaJwt},cache:"no-store"
      }).catch(()=>null);
      if(!authResp?.ok)return reply(401,{ok:false,erro:"RONDA_NAO_AUTENTICADA"},origin);
      const verified=await authResp.json().catch(()=>null);
      if(!uuid(verified?.id))return reply(401,{ok:false,erro:"RONDA_NAO_AUTENTICADA"},origin);
      const rondaResponse=await fetch(supabaseUrl.replace(/\/+$/, "")+"/rest/v1/rpc/v19_ronda_me",{
        method:"POST",headers:{apikey:serviceRoleKey,authorization:rondaJwt,"content-type":"application/json"},
        body:"{}",cache:"no-store"
      }).catch(()=>null);
      if(!rondaResponse?.ok)return reply(403,{ok:false,erro:"RONDA_NAO_AUTORIZADA"},origin);
      const rondaData=await rondaResponse.json().catch(()=>null);
      if(!Array.isArray(rondaData)||rondaData.length!==1||
        rondaData[0]?.consorcio_id!==payload.p_consorcio_id)
        return reply(403,{ok:false,erro:"RONDA_FORA_DO_CONSORCIO"},origin);
      payload.p_solicitante_nome=rondaData[0].nome;
      payload.p_solicitante_tel=normalizePhone(rondaData[0].telefone);
      if(!payload.p_solicitante_nome||String(payload.p_solicitante_tel).length<10)
        return reply(403,{ok:false,erro:"RONDA_CADASTRO_INCOMPLETO"},origin);
    }
    // Validar a fotografia ANTES de criar o chamado. Uma imagem inválida
    // nunca produz um chamado parcialmente cadastrado.
    let foto: PublicPhoto | null;
    try { foto = photoFrom(body.foto); }
    catch { return reply(400, { ok: false, erro: "FOTO_INVALIDA" }, origin); }

    // Limites aplicados ANTES de gastar uma verificação do Turnstile.
    // Hash com HMAC evita armazenar IP e telefone em texto claro.
    const ipHash = await keyedHash(pepper, "ip:" + clientAddress(req));
    const phoneHash = await keyedHash(pepper, "tel:" + String(payload.p_solicitante_tel));

    // Ronda autenticada pode registrar varias ocorrencias numa fiscalizacao.
    // Limite mais alto so e aplicado apos verificar o JWT e o vinculo no banco.
    const limitePorJanela = rondaJwt ? 30 : MAX_REQUESTS_PER_WINDOW;
    for (const key of [ipHash, phoneHash]) {
      const limit = await callRpc(
        supabaseUrl,
        serviceRoleKey,
        "v19_portal_consumir_limite_privado",
        {
          p_chave_hash: key,
          p_janela_minutos: WINDOW_MINUTES,
          p_max_tentativas: limitePorJanela,
        },
      );
      if (limit.status !== 200 || limit.data?.permitido !== true) {
        if (limit.status === 200 && limit.data?.permitido === false) {
          return reply(429, { ok: false, erro: "MUITAS_TENTATIVAS" }, origin);
        }
        return reply(503, { ok: false, erro: "CONTROLE_DE_ACESSO_INDISPONIVEL" }, origin);
      }
    }

    const humanVerified = await verifyTurnstile(turnstileToken, turnstileSecret, origin);
    if (!humanVerified) {
      return reply(403, { ok: false, erro: "VERIFICACAO_HUMANA_RECUSADA" }, origin);
    }

    // Nunca passar credenciais ao navegador; PostgREST recebe service_role
    // exclusivamente desta Edge Function. A RPC confere flags do portal,
    // atribuição única, SLA, histórico e idempotência transacional.
    const created = await callRpc(
      supabaseUrl,
      serviceRoleKey,
      "v19_criar_chamado_publico_privado",
      payload,
    );
    if (created.status !== 200 || created.data?.ok !== true) {
      // Nenhuma mensagem de erro SQL ou detalhes pessoais são expostos.
      return reply(409, { ok: false, erro: "CHAMADO_NAO_REGISTRADO" }, origin);
    }

    // Falha posterior ao cadastro NÃO deve ocultar o protocolo criado.
    // O usuário recebe um aviso explícito de foto não salva.
    let fotoSalva: boolean | null = null;
    if (foto) {
      try {
        fotoSalva = await savePublicPhoto(
          supabaseUrl, serviceRoleKey, created.data.protocolo,
          payload.p_consorcio_id, payload.p_chave_requisicao, foto,
        );
      } catch (e) {
        console.error("[V19 portal] Anexo não persistiu:", e instanceof Error ? e.name : "desconhecida");
        fotoSalva = false;
      }
    }
    // Somente leitura apos a foto: o protocolo numerico tem sua origem no
    // trigger do banco. Nunca derivar sequencia no navegador ou na Edge.
    let numeroPublico: string | null =
      typeof created.data.protocolo_numerico === "string" &&
      /^[0-9]{13}$/.test(created.data.protocolo_numerico)
        ? created.data.protocolo_numerico : null;
    // Compatibilidade temporária para RPCs antigas: consulta adicional,
    // sem alterar o identificador legado utilizado por fotos/idempotência.
    if (!numeroPublico) try {
      const numeroResp = await fetch(
        supabaseUrl.replace(/\/+$/, "") + "/rest/v1/chamados?select=protocolo_numerico&id=eq." +
        encodeURIComponent(String(created.data.id)) +
        "&consorcio_id=eq." + encodeURIComponent(payload.p_consorcio_id) + "&limit=1", {
          headers: {apikey: serviceRoleKey, authorization: "Bearer " + serviceRoleKey},
          cache: "no-store",
        });
      if (numeroResp.ok) {
        const numeroRows = await numeroResp.json();
        const valor = numeroRows?.[0]?.protocolo_numerico;
        if (typeof valor === "string" && /^[0-9]{13}$/.test(valor)) numeroPublico = valor;
      }
    } catch (error) {
      console.warn("[V19 portal] Consulta de numero do protocolo falhou");
    }
    return reply(200, {
      ok: true,
      protocolo: numeroPublico || shortProtocol(created.data.id,payload.p_consorcio_id,created.data.created_at)||
        created.data.protocolo,
      status: created.data.status,
      sla_horas: created.data.sla_horas,
      reutilizado: created.data.reutilizado === true,
      foto_salva: fotoSalva,
    }, origin);
  } catch (error) {
    // Não registrar tokens, credenciais ou conteúdo pessoal em logs.
    console.error("[V19 portal] Falha interna:", error instanceof Error ? error.name : "desconhecida");
    return reply(503, { ok: false, erro: "SERVICO_TEMPORARIAMENTE_INDISPONIVEL" }, origin);
  }
});
