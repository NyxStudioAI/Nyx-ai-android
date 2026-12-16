import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { ...corsHeaders, "Content-Type": "application/json" } });

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });
  if (req.method !== "POST") return json({ error: "Método no permitido." }, 405);
  try {
    const supabaseUrl = Deno.env.get("SUPABASE_URL");
    const anonKey = Deno.env.get("SUPABASE_ANON_KEY");
    const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
    const eroqKey = Deno.env.get("EROQ_API_KEY");
    if (!supabaseUrl || !anonKey || !serviceKey || !eroqKey) {
      return json({ error: "Falta EROQ_API_KEY o la configuración de Supabase." }, 500);
    }
    const authorization = req.headers.get("Authorization");
    if (!authorization?.startsWith("Bearer ")) return json({ error: "Inicia sesión para generar imágenes." }, 401);
    const userClient = createClient(supabaseUrl, anonKey, {
      global: { headers: { Authorization: authorization } },
      auth: { persistSession: false, autoRefreshToken: false },
    });
    const { data: { user }, error: authError } = await userClient.auth.getUser();
    if (authError || !user) return json({ error: "Sesión no válida. Vuelve a iniciar sesión." }, 401);

    const body = await req.json().catch(() => null);
    const prompt = typeof body?.prompt === "string" ? body.prompt.trim() : "";
    const style = typeof body?.style === "string" ? body.style.trim().slice(0, 80) : "";
    const mode = body?.mode === "adult" ? "adult" : "normal";
    const adultConfirmed = body?.adultConfirmed === true;
    if (prompt.length < 4 || prompt.length > 1200) return json({ error: "La descripción debe tener entre 4 y 1200 caracteres." }, 400);
    if (mode === "adult" && !adultConfirmed) return json({ error: "Confirma que tienes 18 años o más para usar el modo adulto." }, 403);

    const model = mode === "adult" ? "eroq-uncensored" : "eroq-anime";
    const finalPrompt = style ? `${prompt}. Estilo visual: ${style}.` : prompt;
    const start = await fetch("https://eroq.ai/v1/images/generations", {
      method: "POST",
      headers: { Authorization: `Bearer ${eroqKey}`, "Content-Type": "application/json" },
      body: JSON.stringify({ model, prompt: finalPrompt, private: true, batch: 1 }),
    });
    const startData = await start.json().catch(() => null);
    if (!start.ok) {
      console.error("eroq image request failed:", start.status, startData?.error || startData?.message);
      return json({ error: start.status === 402 ? "No tienes créditos suficientes en eroq." : startData?.message || startData?.error || "eroq rechazó la generación." }, start.status === 429 ? 429 : 502);
    }
    const jobId = startData?.jobs?.[0]?.id;
    if (!jobId) return json({ error: "eroq no devolvió un identificador de generación." }, 502);

    let result: any = null;
    for (let attempt = 0; attempt < 30; attempt++) {
      await new Promise((resolve) => setTimeout(resolve, 2000));
      const poll = await fetch(`https://eroq.ai/v1/images/generations/${encodeURIComponent(jobId)}`, {
        headers: { Authorization: `Bearer ${eroqKey}` },
      });
      const pollData = await poll.json().catch(() => null);
      if (!poll.ok) {
        console.error("eroq image polling failed:", poll.status, pollData?.error);
        return json({ error: "No se pudo consultar el estado de la imagen en eroq." }, 502);
      }
      if (pollData?.status === "failed") {
        console.error("eroq generation failed:", pollData?.error);
        return json({ error: pollData?.error?.message || "eroq no pudo generar esa imagen. No se cobraron créditos por el trabajo fallido." }, 502);
      }
      if (pollData?.status === "succeeded") { result = pollData; break; }
    }
    if (!result) return json({ error: "La generación sigue procesándose. Intenta nuevamente en un momento." }, 504);

    const item = result.data?.[0];
    let bytes: Uint8Array;
    let contentType = item?.content_type || "image/png";
    if (typeof item?.b64_json === "string") {
      const raw = atob(item.b64_json);
      bytes = Uint8Array.from(raw, (c) => c.charCodeAt(0));
    } else if (typeof item?.url === "string") {
      const imageResponse = await fetch(item.url);
      if (!imageResponse.ok) return json({ error: "eroq terminó, pero no se pudo descargar la imagen." }, 502);
      contentType = imageResponse.headers.get("content-type") || contentType;
      bytes = new Uint8Array(await imageResponse.arrayBuffer());
    } else {
      return json({ error: "eroq terminó sin devolver una imagen utilizable." }, 502);
    }
    if (!["image/png", "image/jpeg", "image/webp"].includes(contentType.split(";")[0])) contentType = "image/png";
    const extension = contentType.includes("jpeg") ? "jpg" : contentType.includes("webp") ? "webp" : "png";
    const admin = createClient(supabaseUrl, serviceKey, { auth: { persistSession: false, autoRefreshToken: false } });
    const storagePath = `${user.id}/${crypto.randomUUID()}.${extension}`;
    const { error: uploadError } = await admin.storage.from("nyx-images").upload(storagePath, bytes, { contentType, upsert: false });
    if (uploadError) {
      console.error("Image storage upload failed:", uploadError.message);
      return json({ error: "La imagen se generó, pero no se pudo guardar en la galería." }, 500);
    }
    const { data: row, error: insertError } = await admin.from("nyx_generated_images").insert({
      user_id: user.id, storage_path: storagePath, prompt, style: `${mode} · ${model}`,
    }).select("id").single();
    if (insertError) {
      await admin.storage.from("nyx-images").remove([storagePath]);
      console.error("Image metadata insert failed:", insertError.message);
      return json({ error: "No se pudo guardar el registro de la imagen." }, 500);
    }
    const { data: signed, error: signedError } = await admin.storage.from("nyx-images").createSignedUrl(storagePath, 3600);
    if (signedError || !signed?.signedUrl) return json({ error: "La imagen se guardó, pero no se pudo crear el enlace de vista previa." }, 500);
    return json({ image_url: signed.signedUrl, id: row.id, model, credits_spent: result.usage?.credits_spent ?? null });
  } catch (error) {
    console.error("image-handler error:", error);
    return json({ error: "Error interno al generar la imagen." }, 500);
  }
});
