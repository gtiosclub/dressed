import { createHash } from "crypto";
import FormData from "form-data";

const ALIGNED_OUTFIT_PV = 16;
const MODEL = "gpt-image-2.5-sunburst";

export function cacheKey(garmentIds, avatarVersion) {
  const sorted = [...new Set(garmentIds)].sort();
  const payload = `${sorted.join(",")}|av:${avatarVersion}|pv:${ALIGNED_OUTFIT_PV}`;
  return createHash("sha256").update(payload).digest("hex");
}

export function alignedOutfitPrompt(wornPieces, avatarVersion) {
  const garmentLine = wornPieces.length
    ? wornPieces.map((p) => `• ${p.slot}: ${p.label} (${p.category})`).join("\n")
    : "No separate garments.";
  return `TASK
Create one front-facing full-body stylized figure wearing every listed garment at once on the same person.

AVATAR (image 1)
Use the canonical avatar as the identity anchor: preserve face, hair, skin tone, body proportions, standing pose, illustration style, and line weight. Avatar version ${avatarVersion}. Do not replace the person or change the pose.
The figure must face the camera squarely (front view); no turned hips, no over-the-shoulder, no profile.

WORN GARMENTS
Additional images are photos of a person wearing each exact piece. Match colors, patterns, logos, construction, fit, and natural drape on this avatar body. Wear all slots together — top, bottom, shoes, and headwear when listed.
${garmentLine}

OUTPUT
One 1024 wide by 1536 tall PNG: complete dressed figure with face clearly visible, both feet on canvas, transparent background, single neutral standing pose facing front. No text, no garment-only layers, no letterboxing or empty bands.

DO NOT
Return flat overlays, cropped regions, missing face, or cleared white rectangles above or below the torso.
Do not draw props from the source photos (phones, bags, cups, accessories not listed as worn garments, pets, etc.). Empty hands unless a listed garment requires otherwise.`;
}

/**
 * @param {string} apiKey
 * @param {string} prompt
 * @param {Buffer[]} images PNG buffers
 * @returns {Promise<Buffer>}
 */
export async function generateAlignedOutfit(apiKey, prompt, images) {
  const form = new FormData();
  form.append("model", MODEL);
  form.append("prompt", prompt);
  form.append("size", "1024x1536");
  form.append("background", "transparent");
  form.append("output_format", "png");
  form.append("quality", "high");
  form.append("n", "1");
  images.forEach((buf, index) => {
    form.append("image[]", buf, {
      filename: `image-${index}.png`,
      contentType: "image/png",
    });
  });

  const response = await fetch("https://api.openai.com/v1/images/edits", {
    method: "POST",
    headers: {
      Authorization: `Bearer ${apiKey}`,
      ...form.getHeaders(),
    },
    body: form,
  });
  if (!response.ok) {
    const text = await response.text();
    throw new Error(`OpenAI ${response.status}: ${text.slice(0, 400)}`);
  }
  const json = await response.json();
  const b64 = json?.data?.[0]?.b64_json;
  if (!b64) throw new Error("OpenAI returned no image");
  return Buffer.from(b64, "base64");
}