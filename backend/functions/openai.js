import { createHash } from "crypto";

export const ALIGNED_OUTFIT_PV = 18;
// Keep in sync with `TryOnVersions.imageModel` in the app. GPT-Image-2.6 edits must omit `input_fidelity`.
const MODEL = "gpt-image-2.6-sunburst";

export function cacheKey(garmentIds, avatarVersion, processingVersion = ALIGNED_OUTFIT_PV) {
  const sorted = [...new Set(garmentIds)].sort();
  const payload = `${sorted.join(",")}|av:${avatarVersion}|pv:${processingVersion}`;
  return createHash("sha256").update(payload).digest("hex");
}

/** Same wording as `TryOnPrompts.alignedOutfit` in the app; `wornPieces[i]` is image i + 2. */
export function alignedOutfitPrompt(wornPieces, avatarVersion) {
  const imageLines = wornPieces
    .map((p, index) => `Image ${index + 2}: ${p.slot} — ${p.label} (${p.category}).`)
    .join("\n");
  return `Dress the person in image 1 in the garments shown in the other images. Replace only the clothing.

IMAGES
Image 1: the person. Identity, body and pose reference (avatar version ${avatarVersion}). The clothes worn in image 1 are placeholders: replace every one of them, and keep no color or piece from them.
${imageLines}
Use each garment image only for the piece named for it. Ignore any person, background, props or other clothing visible in that image.

GARMENTS
Copy each garment exactly from its own image: same color and shade, wash, pattern, print, logos, texture, cut, length and fit. Color matters most: blue denim stays the same blue denim, never gray, black or faded; a white shirt stays white. Do not recolor, redesign, restyle, merge or swap garments between images. Wear every listed piece together, fitted naturally to this body with realistic drape.

PRESERVE
Do not change the face, facial features, expression, skin tone, hair, body shape, proportions or pose of the person in image 1. Front view facing the camera, neutral standing pose, arms relaxed, empty hands.

OUTPUT
One 1024 wide by 1536 tall PNG of the complete figure: face visible, both feet on the canvas, transparent background. No text, watermarks, props, bags or accessories that are not listed. No cropped or empty bands.`;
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

/** "OpenAI 400 (moderation_blocked): message" from OpenAI's `{ error: { message, code, type } }` body. */
async function openAIErrorMessage(response) {
  const text = await response.text();
  let detail = text.slice(0, 400);
  try {
    const error = JSON.parse(text)?.error;
    if (error?.message) {
      const code = error.code || error.type;
      detail = code ? `(${code}): ${error.message}` : error.message;
    }
  } catch {
    // Not JSON: keep the raw body.
  }
  return `OpenAI ${response.status} ${detail}`;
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
    throw new Error(await openAIErrorMessage(response));
  }
  const json = await response.json();
  const b64 = json?.data?.[0]?.b64_json;
  if (!b64) throw new Error("OpenAI returned no image");
  return Buffer.from(b64, "base64");
}