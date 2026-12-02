"""Fashion-specific visual retrieval. No remote Python code is executed from model repos."""
from pathlib import Path
import numpy as np
import open_clip
import torch
from huggingface_hub import hf_hub_download
from PIL import Image, ImageOps

MODEL = 'hf-hub:Marqo/marqo-fashionSigLIP'
REVISION = 'c56244cc94f92419e8369fa71efdaf403b124ce8'


def load_encoder():
    torch.set_num_threads(2)
    weights = hf_hub_download('Marqo/marqo-fashionSigLIP', 'open_clip_model.safetensors', revision=REVISION)
    open_clip.add_model_config(Path(__file__).with_name('fashion_model.json'))
    model, _, transform = open_clip.create_model_and_transforms(
        'fashion_model', pretrained=weights, image_mean=(0.5, 0.5, 0.5), image_std=(0.5, 0.5, 0.5),
        image_interpolation='bicubic', image_resize_mode='squash')
    model.eval()
    return model, transform


def prepare(image):
    image = ImageOps.exif_transpose(image).convert('RGBA')
    scale = min(942 / image.width, 942 / image.height)
    image = image.resize((max(1, round(image.width * scale)), max(1, round(image.height * scale))), Image.Resampling.LANCZOS)
    square = Image.new('RGB', (1024, 1024), 'white')
    square.paste(image, ((1024-image.width)//2, (1024-image.height)//2), image)
    return square


def embed(model, transform, images):
    with torch.inference_mode():
        features = model.encode_image(torch.stack([transform(image) for image in images]), normalize=True)
    return features.cpu().numpy().astype(np.float32)
