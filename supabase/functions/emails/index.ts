// prep-pro.app · e-mails automáticos
// POST com header x-cron = segredo do Vault: envia os e-mails pendentes (boas-vindas, lembrete 2 dias, aviso ao preparador).
// GET ?sair=<user_id>.<assinatura>: descadastra o usuário (profiles.email_off = true).
import { createClient } from "npm:@supabase/supabase-js@2.45.4";

const SB = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);
const RESEND = Deno.env.get("RESEND_API_KEY") || "";
const FROM = "prep-pro.app <contato@prep-pro.app>";
const APP = "https://prep-pro.app";
const FN = "https://ovmxkdekeotvtqpcetsj.supabase.co/functions/v1/emails";

const esc = (s: string) => String(s ?? "").replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]!));

async function assinar(segredo: string, uid: string) {
  const k = await crypto.subtle.importKey("raw", new TextEncoder().encode(segredo), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  const sig = new Uint8Array(await crypto.subtle.sign("HMAC", k, new TextEncoder().encode(uid)));
  return Array.from(sig.slice(0, 12)).map((b) => b.toString(16).padStart(2, "0")).join("");
}

function layout(o: { titulo: string; sub: string; corpo: string; passos?: string[]; cta: string; link: string; sair: string }) {
  const passos = (o.passos || []).map((p, i) => `<tr><td style="padding:6px 12px 6px 0;vertical-align:top"><span style="display:inline-block;width:26px;height:26px;line-height:26px;border-radius:13px;background:#FF6A1F;color:#111;text-align:center;font-weight:bold">${i + 1}</span></td><td style="padding:6px 0">${p}</td></tr>`).join("");
  return `<!doctype html><html lang="pt-BR"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"></head>
<body style="margin:0;padding:0;background:#0B0C0E">
<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="background:#0B0C0E;padding:32px 12px"><tr><td align="center">
<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="max-width:520px;background:#17191C;border:1px solid #2A2D33;border-radius:16px;font-family:Arial,Helvetica,sans-serif;color:#F2EFEA">
<tr><td style="padding:32px 32px 8px"><div style="font-size:30px;font-weight:900;font-style:italic;letter-spacing:1px;line-height:1">PREP-PRO<span style="color:#FF6A1F">.APP</span></div></td></tr>
<tr><td style="padding:16px 32px 0"><h1 style="margin:0;font-size:26px;line-height:1.2;color:#FFFFFF">${o.titulo}</h1><p style="margin:6px 0 0;font-size:15px;color:#A9A6A0">${o.sub}</p></td></tr>
<tr><td style="padding:20px 32px 0;font-size:15px;line-height:1.6;color:#E6E2DC">${o.corpo}</td></tr>
${passos ? `<tr><td style="padding:4px 32px 0"><table role="presentation" cellpadding="0" cellspacing="0" style="font-size:14px;color:#E6E2DC">${passos}</table></td></tr>` : ""}
<tr><td style="padding:24px 32px 32px"><a href="${o.link}" style="display:inline-block;background:#FF6A1F;color:#111111;font-weight:bold;font-size:15px;text-decoration:none;padding:14px 26px;border-radius:10px">${o.cta}</a></td></tr>
<tr><td style="padding:16px 32px;background:#0F1012;border-top:1px solid #2A2D33;border-radius:0 0 16px 16px;font-size:12px;line-height:1.5;color:#8A867F">
prep-pro.app: planejamento de preparação automotiva. Uma ferramenta da 16X Consultoria Ltda.<br>Dúvidas? Responda este e-mail ou escreva para contato@prep-pro.app.<br>
<a href="${o.sair}" style="color:#8A867F">Não quero mais receber e-mails</a></td></tr>
</table></td></tr></table></body></html>`;
}

function montar(e: any, sair: string) {
  const nome = esc(e.nome || "");
  const x = e.extra || {};
  if (e.tipo === "boas_vindas") return {
    assunto: `Bem-vindo ao prep-pro.app${nome ? ", " + nome : ""}!`,
    html: layout({
      titulo: `Bem-vindo ao prep-pro.app${nome ? ", " + nome : ""}!`, sub: "O plano e o custo da preparação do seu carro em um só lugar.",
      corpo: `<p style="margin:0 0 14px">Sua conta está pronta. Agora você pode montar o plano em 5 marchas, controlar peças e gastos e mostrar a evolução do carro na Comunidade.</p><p style="margin:0 0 14px">Para se inspirar, veja como o <a href="${APP}/?p=6d91b9ae6f&utm_source=email_boas_vindas" style="color:#FF8A3D;font-weight:bold;text-decoration:none">Caminhãozinho</a>, uma S10 4.3 V6, está sendo preparado.</p>`,
      passos: ["Marque as peças que você já tem", "Lance o primeiro gasto", "Mostre o projeto na Comunidade"], cta: "Abrir meu projeto", link: `${APP}/?utm_source=email_boas_vindas`, sair,
    }),
  };
  if (e.tipo === "lembrete_2d") {
    const proj = x.projeto ? esc(x.projeto) : "seu projeto";
    return {
      assunto: `${nome ? nome + ", seu" : "Seu"} projeto ${x.projeto ? "\"" + x.projeto + "\" " : ""}no prep-pro.app`,
      html: layout({
        titulo: `${proj} está te esperando`, sub: "Leva 2 minutos para deixar o projeto vivo.",
        corpo: `<p style="margin:0 0 14px">${nome ? nome + ", você" : "Você"} criou o plano no prep-pro.app, mas ainda não lançou nenhum gasto. É aí que o app começa a trabalhar por você: mostra quanto já foi, quanto falta e o que vem em seguida.</p>`,
        passos: ["Marque as peças que você já tem no carro", "Lance a primeira peça, frete ou mão de obra", "Coloque uma foto e mostre na Comunidade"], cta: "Continuar meu projeto", link: `${APP}/?utm_source=email_lembrete`, sair,
      }),
    };
  }
  if (e.tipo === "projeto_publico") {
    const proj = esc(x.projeto || "seu projeto"), carro = x.carro ? " (" + esc(x.carro) + ")" : "";
    const ver = x.slug ? `${APP}/?p=${encodeURIComponent(x.slug)}&utm_source=email_publico` : `${APP}/?utm_source=email_publico`;
    return {
      assunto: `${x.projeto || "Seu projeto"} já está na Comunidade do prep-pro.app 🏁`,
      html: layout({
        titulo: `${proj} já está na Comunidade 🏁`, sub: `Valeu por mostrar o seu projeto${carro} pra galera.`,
        corpo: `<p style="margin:0 0 14px">${nome ? nome + ", o" : "O"} seu projeto agora aparece para quem visita o prep-pro.app. ${x.sem_foto ? "Projetos <b>com foto</b> chamam muito mais atenção: coloque uma foto do carro e ele ganha destaque na vitrine." : "Ficou top! Continue lançando as peças para a galera acompanhar a evolução."}</p>
<p style="margin:0 0 14px"><b>Quer ver o ${proj} no Instagram do @preppro.app como Projeto da Semana?</b> É só responder este e-mail com <b>SIM</b>. Se quiser, mande junto umas fotos ou vídeos do carro e o seu @ do Instagram pra gente marcar você.</p>
<p style="margin:0 0 14px"><a href="${ver}" style="color:#FF8A3D;font-weight:bold;text-decoration:none">Ver como o projeto aparece na Comunidade ›</a></p>`,
        passos: x.sem_foto ? ["Abra o projeto no app", "Toque em Foto do carro, no topo do projeto", "Lance as peças que você já tem"] : undefined,
        cta: x.sem_foto ? "Colocar foto no projeto" : "Abrir meu projeto", link: `${APP}/?utm_source=email_publico`, sair,
      }),
    };
  }
  const cliente = esc(x.cliente || "Um cliente"), proj = esc(x.projeto || "o projeto");
  return {
    assunto: `${cliente} marcou você como preparador do ${x.projeto || "projeto"}`,
    html: layout({
      titulo: `${cliente} marcou você como preparador`, sub: `Projeto: ${proj}`,
      corpo: `<p style="margin:0 0 14px">${cliente} informou no prep-pro.app que foi ${esc(x.oficina || "a sua oficina")} quem preparou o ${proj}. Confirme com um toque: o carro entra na sua vitrine de projetos e o seu nome aparece no projeto e na Comunidade.</p><p style="margin:0 0 14px">Cliente novo vê o seu trabalho real, com as peças e os cv no dinamômetro.</p>`,
      cta: "Confirmar o projeto", link: `${APP}/?painel&utm_source=email_preparador`, sair,
    }),
  };
}

Deno.serve(async (req) => {
  const url = new URL(req.url);
  const segredo = ((await SB.rpc("emails_segredo")).data as string) || "";

  // descadastro
  if (req.method === "GET" && url.searchParams.get("sair")) {
    const [uid, sig] = (url.searchParams.get("sair") || "").split(".");
    let ok = false;
    if (/^[0-9a-f-]{36}$/.test(uid || "") && segredo && sig === (await assinar(segredo, uid))) {
      const { error } = await SB.from("profiles").update({ email_off: true }).eq("id", uid);
      ok = !error;
    }
    const msg = ok ? "Pronto. Você não vai mais receber e-mails do prep-pro.app." : "Link inválido. Escreva para contato@prep-pro.app que a gente resolve.";
    return new Response(`<!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><body style="margin:0;background:#0B0C0E;color:#F2EFEA;font-family:Arial,sans-serif;display:grid;place-items:center;min-height:100vh;padding:24px;text-align:center"><div><div style="font-size:28px;font-weight:900;font-style:italic">PREP-PRO<span style="color:#FF6A1F">.APP</span></div><p style="font-size:17px;margin-top:18px">${msg}</p></div>`, { headers: { "content-type": "text/html; charset=utf-8" } });
  }

  if (req.method !== "POST" || !segredo || req.headers.get("x-cron") !== segredo) return new Response("forbidden", { status: 403 });
  if (!RESEND) return Response.json({ erro: "RESEND_API_KEY não configurada" }, { status: 500 });

  const teste = url.searchParams.get("teste"); // ?teste=email: manda 1 de cada tipo só para esse endereço, sem registrar
  const { data, error } = await SB.rpc("emails_pendentes");
  if (error) return Response.json({ erro: error.message }, { status: 500 });
  let lista: any[] = (data as any[]) || [];
  if (teste) {
    const tipos = ["boas_vindas", "lembrete_2d", "preparador_pedido", "projeto_publico"];
    lista = tipos.map((t) => ({ ...(lista.find((e) => e.tipo === t) || { tipo: t, nome: "Toni", extra: { projeto: "Caminhãozinho", cliente: "Toni", oficina: "Garage 16X", slug: "6d91b9ae6f", sem_foto: true, carro: "Chevrolet S10 4.3 V6" } }), email: teste }));
  }
  const max = Number(url.searchParams.get("max") || 40); // limite por rodada (plano grátis do Resend: 100/dia)
  const res: any[] = [];
  for (const e of lista.slice(0, max)) {
    const sair = `${FN}?sair=${e.user_id}.${await assinar(segredo, e.user_id || "x")}`;
    const m = montar(e, sair);
    const r = await fetch("https://api.resend.com/emails", {
      method: "POST", headers: { Authorization: `Bearer ${RESEND}`, "Content-Type": "application/json" },
      body: JSON.stringify({ from: FROM, to: [e.email], reply_to: "contato@prep-pro.app", subject: m.assunto, html: m.html, text: m.html.replace(/<style[\s\S]*?<\/style>/g, "").replace(/<a [^>]*href="([^"]+)"[^>]*>([^<]*)<\/a>/g, "$2: $1").replace(/<br>|<\/p>|<\/tr>/g, "\n").replace(/<[^>]+>/g, " ").replace(/[ \t]+/g, " ").replace(/\n\s+/g, "\n").trim(), headers: { "List-Unsubscribe": `<${sair}>` } }),
    });
    const j = await r.json().catch(() => ({}));
    res.push({ tipo: e.tipo, ok: r.ok, erro: r.ok ? undefined : j?.message });
    if (r.ok && !teste) await SB.from("email_log").insert({ user_id: e.user_id, tipo: e.tipo, ref: e.ref || "", resend_id: j?.id || null });
    await new Promise((s) => setTimeout(s, 600));
  }
  return Response.json({ enviados: res.filter((x) => x.ok).length, pendentes: lista.length, res });
});
