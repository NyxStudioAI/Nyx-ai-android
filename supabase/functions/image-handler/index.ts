import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, "Content-Type": "application/json" },
  });

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });
  if (req.method !== "POST") return json({ error: "Método no permitido." }, 405);

  try {
    const supabaseUrl = Deno.env.get("SUPABASE_URL");
    const anonKey = Deno.env.get("SUPABASE_ANON_KEY");
    const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
    const accountId = Deno.env.get("CLOUDFLARE_ACCOUNT_ID");
    const cloudflareToken = Deno.env.get("CLOUDFLARE_API_TOKEN");
    if (!supabaseUrl || !anonKey || !serviceKey || !accountId || !cloudflareToken) {
      return json({ error: "Faltan secretos de configuración en Supabase." }, 500);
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
    if (prompt.length < 4 || prompt.length > 1200) {
      return json({ error: "La descripción debe tener entre 4 y 1200 caracteres." }, 400);
    }

    const finalPrompt = style ? `${prompt}. Estilo visual: ${style}.` : prompt;
    const cfResponse = await fetch(
      `https://api.cloudflare.com/client/v4/accounts/${accountId}/ai/run/@cf/black-forest-labs/flux-1-schnell`,
      {
        method: "POST",
        headers: { Authorization: `Bearer ${cloudflareToken}`, "Content-Type": "application/json" },
        body: JSON.stringify({ prompt: finalPrompt }),
      },
    );
    const cfData = await cfResponse.json().catch(() => null);
    const imageBase64 = typeof cfData?.result === "string" ? cfData.result : cfData?.result?.image;
    if (!cfResponse.ok || !cfData?.success || typeof imageBase64 !== "string") {
      console.error("Cloudflare image generation failed:", cfResponse.status, cfData?.errors);
      return json({ error: "Cloudflare no pudo generar la imagen. Revisa el token, los permisos y la cuota de Workers AI." }, 502);
    }

    const binary = atob(imageBase64);
    const bytes = new Uint8Array(binary.length);
    for (let i = 0; i < binary.length; i++) bytes[i] = binary.charCodeAt(i);

    const admin = createClient(supabaseUrl, serviceKey, {
      auth: { persistSession: false, autoRefreshToken: false },
    });
    const isPng = bytes.length >= 8 && bytes[0] === 0x89 && bytes[1] === 0x50 && bytes[2] === 0x4e && bytes[3] === 0x47;
    const contentType = isPng ? "image/png" : "image/jpeg";
    const extension = isPng ? "png" : "jpg";
    const storagePath = `${user.id}/${crypto.randomUUID()}.${extension}`;
    const { error: uploadError } = await admin.storage.from("nyx-images").upload(storagePath, bytes, {
      contentType,
      upsert: false,
    });
    if (uploadError) {
      console.error("Image storage upload failed:", uploadError.message);
      return json({ error: "La imagen se generó, pero no se pudo guardar en la galería." }, 500);
    }

    const { data: row, error: insertError } = await admin.from("nyx_generated_images").insert({
      user_id: user.id,
      storage_path: storagePath,
      prompt,
      style,
    }).select("id").single();
    if (insertError) {
      await admin.storage.from("nyx-images").remove([storagePath]);
      console.error("Image metadata insert failed:", insertError.message);
      return json({ error: "No se pudo guardar el registro de la imagen." }, 500);
    }

    const { data: signed, error: signedError } = await admin.storage.from("nyx-images").createSignedUrl(storagePath, 3600);
    if (signedError || !signed?.signedUrl) {
      return json({ error: "La imagen se guardó, pero no se pudo crear el enlace de vista previa." }, 500);
    }
    return json({ image_url: signed.signedUrl, id: row.id });
  } catch (error) {
    console.error("image-handler error:", error);
    return json({ error: "Error interno al generar la imagen." }, 500);
  }
});
