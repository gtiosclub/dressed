import { createHash } from "crypto";

export const ALIGNED_OUTFIT_PV = 18;
const MODEL = "gpt-image-2.5-sunburst";

export function cacheKey(garmentIds, avatarVersion, processingVersion = ALIGNED_OUTFIT_PV) {
  const sorted = [...new Set(garmentIds)].sort();
  const payload = `${sorted.join(",")}|av:${avatarVersion}|pv:${processingVersion}`;
  return createHash("sha256").update(payload).digest("hex");
}

export function alignedOutfitPrompt(wornPieces, avatarVersion) {
  const garmentLine = wornPieces.length
    ? wornPieces.map((p) => `• ${p.slot}: ${p.label} (${p.category})`).join("\n")
    : "No separate garments.";
  return `TASK
Create one realistic front-facing full-body figure wearing every listed garment at once on the same person.

AVATAR (image 1)
Use the canonical avatar as the identity anchor: preserve face, hair, skin tone, body shape, proportions, and pose. Change clothing only — do not alter facial features, hairstyle, skin, or body. Avatar version ${avatarVersion}. Do not replace the person or change the pose.
The figure must face the camera squarely (front view); no turned hips, no over-the-shoulder, no profile.

WORN GARMENTS
Additional images are cutouts or photos of a person wearing each exact piece (backgrounds may be transparent), one reference image per listed slot in list order after image 1. Each garment must match its own reference image — same color, pattern, cut, logos, construction, fit, and natural drape on this avatar body. Do not redesign, recolor, restyle, or swap a garment. Changing one slot (e.g. shoes) must not alter any other piece; keep every unchanged garment identical to its reference. Wear all slots together — top, bottom, shoes, and headwear when listed.
${garmentLine}

CONTINUITY (when avatar already shows an outfit)
Do not change anything about garment pieces that stay the same as on the canonical avatar — same colors, folds, wrinkles, hem lines, and fit. Only update the slot(s) you are replacing from the reference images; leave every unchanged slot visually identical to its own reference image (and to image 1 where it already matches), including fine wrinkles and fabric detail.

OUTPUT
One 1024 wide by 1536 tall PNG: complete dressed figure with face clearly visible, both feet on canvas, transparent background, single neutral standing pose facing front. No text, no garment-only layers, no letterboxing or empty bands.

DO NOT
Return flat overlays, cropped regions, missing face, or cleared white rectangles above or below the torso.
Do not draw props from the source photos (phones, bags, cups, accessories not listed as worn garments, pets, etc.). Empty hands unless a listed garment requires otherwise.`;
}

function imageFilePart(buf, index) {
  const isPng = buf.length >= 8 && buf[0] === 0x89 && buf[1] === 0x50 && buf[2] === 0x4e && buf[3] === 0x47;
  const isJpeg = buf.length >= 2 && buf[0] === 0xff && buf[1] === 0xd8;
  const mime = isPng ? "image/png" : isJpeg ? "image/jpeg" : "application/octet-stream";
  const ext = isPng ? "png" : isJpeg ? "jpg" : "bin";
  return {
    blob: new Blob([buf], { type: mime }),
    filename: `image-${index}.${ext}`,
  };
}

function safetyIdentifier(uid) {
  return createHash("sha256").update(`dressed:${uid}`).digest("hex");
}

/**
 * @param {string} apiKey
 * @param {string} prompt
 * @param {Buffer[]} images avatar + garment reference buffers (PNG or JPEG)
 * @param {string} ownerId Firebase uid (safety_identifier)
 * @returns {Promise<Buffer>}
 */
export async function generateAlignedOutfit(apiKey, prompt, images, ownerId) {
  if (!images.length) throw new Error("OpenAI images/edits requires at least one image");
  const form = new FormData();
  form.append("model", MODEL);
  form.append("prompt", prompt);
  form.append("size", "1024x1536");
  form.append("background", "transparent");
  form.append("output_format", "png");
  form.append("quality", "high");
  form.append("n", "1");
  if (ownerId) {
    form.append("safety_identifier", safetyIdentifier(ownerId));
  }
  for (let index = 0; index < images.length; index += 1) {
    const { blob, filename } = imageFilePart(images[index], index);
    form.append("image[]", blob, filename);
  }

  const response = await fetch("https://api.openai.com/v1/images/edits", {
    method: "POST",
    headers: {
      Authorization: `Bearer ${apiKey}`,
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