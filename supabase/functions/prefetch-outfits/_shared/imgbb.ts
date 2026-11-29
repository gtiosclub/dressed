/** Upload PNG bytes to ImgBB; returns public HTTPS `data.url`. */
export async function uploadPNG(apiKey: string, png: Uint8Array): Promise<string> {
  const key = apiKey.trim();
  if (!key) throw new Error("IMGBB_API_KEY missing");

  let binary = "";
  for (let i = 0; i < png.length; i++) {
    binary += String.fromCharCode(png[i]);
  }
  const b64 = btoa(binary);

  const body = new URLSearchParams();
  body.set("key", key);
  body.set("image", b64);

  const res = await fetch("https://api.imgbb.com/1/upload", {
    method: "POST",
    headers: { "Content-Type": "application/x-www-form-urlencoded" },
    body,
  });
  const json = await res.json().catch(() => ({}));
  if (!res.ok || json?.success === false) {
    const msg = json?.error?.message ?? `ImgBB HTTP ${res.status}`;
    throw new Error(msg);
  }
  const url = typeof json?.data?.url === "string" ? json.data.url.trim() : "";
  if (!url.startsWith("https://")) throw new Error("ImgBB response missing data.url");
  return url;
}