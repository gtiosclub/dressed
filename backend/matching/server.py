"""Private Cloud Run inference worker; caller identity is enforced by Cloud Run IAM."""
import base64
import io
import json
import os
from pathlib import Path
import numpy as np
from flask import Flask, jsonify, request
from PIL import Image, UnidentifiedImageError
from encoder import MODEL, REVISION, embed, load_encoder

app = Flask(__name__)
app.config['MAX_CONTENT_LENGTH'] = 2800000
Image.MAX_IMAGE_PIXELS = 16000000
metadata = json.loads(Path('index/index.json').read_text())
vectors = np.load('index/vectors.npy', allow_pickle=False)
if metadata['model'] != MODEL or metadata.get('revision') != REVISION or vectors.shape[0] != len(metadata['products']):
    raise RuntimeError('Catalog/model mismatch')
model, transform = load_encoder()

@app.get('/health')
def health():
    return jsonify(model=MODEL, products=len(metadata['products']))

@app.post('/match')
def match():
    try:
        data = request.get_json()
        encoded = data['imageBase64']
        if not isinstance(encoded, str) or len(encoded) > 2700000:
            return jsonify(error='Invalid crop'), 400
        image_bytes = base64.b64decode(encoded, validate=True)
        if not 0 < len(image_bytes) <= 2000000:
            return jsonify(error='Invalid crop'), 400
        with Image.open(io.BytesIO(image_bytes)) as source:
            if source.width > 2048 or source.height > 2048:
                return jsonify(error='Crop too large'), 400
            # The callable's native client already produced a proportional white square.
            image = source.convert('RGB')
        query = embed(model, transform, [image])[0]
        scores = vectors @ query
        category = data.get('category', 'other')
        allowed = {'tops','pants','skirts','dresses','shoes','outerwear','accessories','other'}
        if category not in allowed: return jsonify(error='Invalid category'), 400
        order = [int(i) for i in np.argsort(-scores, kind='stable')
                 if category == 'other' or metadata['products'][int(i)]['category'] == category]
        results = [{'id':metadata['products'][int(i)]['id'], 'score':float(np.clip(scores[i],0,1))}
                   for i in order[:50]]
        return jsonify(indexTime=metadata['indexTime'], results=results)
    except (KeyError, ValueError, TypeError, UnidentifiedImageError, Image.DecompressionBombError):
        return jsonify(error='Invalid crop'), 400
