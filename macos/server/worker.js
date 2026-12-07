// 语音输入 AI 润色代理（Cloudflare Worker）
// 部署：wrangler deploy
// 需配置环境变量：DEEPSEEK_API_KEY（wrangler secret put DEEPSEEK_API_KEY）

const SECRET = "VoiceInput-Seed-2026-7f3a9c"; // 与 App 内邀请码校验一致
const UPSTREAM = "https://api.deepseek.com/v1/chat/completions";

function json(obj, status = 200) {
  return new Response(JSON.stringify(obj), {
    status,
    headers: { "Content-Type": "application/json" }
  });
}

// 校验邀请码：HZ0001-XXXXXXXX
async function verifyToken(token) {
  const m = /^(HZ\d{4})-([0-9A-F]{8})$/.exec((token || "").trim().toUpperCase());
  if (!m) return false;
  const enc = new TextEncoder();
  const key = await crypto.subtle.importKey(
    "raw", enc.encode(SECRET),
    { name: "HMAC", hash: "SHA-256" }, false, ["sign"]
  );
  const sig = await crypto.subtle.sign("HMAC", key, enc.encode(m[1]));
  const hex = [...new Uint8Array(sig)]
    .map(b => b.toString(16).padStart(2, "0"))
    .join("").slice(0, 8).toUpperCase();
  return hex === m[2];
}

function promptFor(style) {
  if (style === "深度整理") {
    return "你是中文语音输入整理助手。把用户口述的内容整理成通顺、书面化的表达，保留原意，去掉口头禅和重复，补全标点，不添加用户没提到的信息。只输出整理后的文字，不要任何解释。";
  }
  return "你是中文语音输入整理助手。修正错别字、补全标点、去掉口头禅和重复，尽量保留用户原话，不改变原意，不添加内容。只输出整理后的文字，不要任何解释。";
}

export default {
  async fetch(request, env) {
    if (request.method !== "POST") {
      return json({ error: "method_not_allowed" }, 405);
    }

    const token = request.headers.get("X-Voice-Token") || "";
    if (!(await verifyToken(token))) {
      return json({ error: "invalid_token" }, 401);
    }

    let body;
    try {
      body = await request.json();
    } catch {
      return json({ error: "invalid_body" }, 400);
    }

    const text = (body.text || "").toString().trim();
    const style = (body.style || "轻度整理").toString();
    if (!text || text.length > 5000) {
      return json({ error: "invalid_text" }, 400);
    }

    const resp = await fetch(UPSTREAM, {
      method: "POST",
      headers: {
        "Content-Type": "application/json",
        "Authorization": `Bearer ${env.DEEPSEEK_API_KEY}`
      },
      body: JSON.stringify({
        model: env.MODEL || "deepseek-chat",
        temperature: 0.3,
        messages: [
          { role: "system", content: promptFor(style) },
          { role: "user", content: text }
        ]
      })
    });

    if (!resp.ok) {
      const detail = await resp.text();
      return json({ error: "upstream_error", status: resp.status, detail: detail.slice(0, 200) }, 502);
    }

    const data = await resp.json();
    const out = data?.choices?.[0]?.message?.content?.trim() || "";
    return json({ text: out });
  }
};
