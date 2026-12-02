import base64
import io
import unittest
from pathlib import Path
from PIL import Image
from server import app, metadata

class InferenceTests(unittest.TestCase):
    def test_invalid_and_oversized_images_are_rejected(self):
        client = app.test_client()
        self.assertEqual(client.post('/match', json={'imageBase64':'garbage'}).status_code, 400)
        self.assertEqual(client.post('/match', json={}).status_code, 400)
        image = io.BytesIO(); Image.new('RGB',(2050,20)).save(image,format='PNG')
        self.assertEqual(client.post('/match',json={'imageBase64':base64.b64encode(image.getvalue()).decode()}).status_code,400)
    def test_real_encoder_returns_indexed_product_for_its_reference(self):
        import json, os
        root = os.environ.get('MATCHING_TEST_EXPORT')
        if not root: self.skipTest('No local reference export configured')
        manifest = json.loads((Path(root)/'manifest.json').read_text())
        row = manifest['mapping'][0]
        image = (Path(root)/'images'/(row['imageId']+'.jpg')).read_bytes()
        reply = app.test_client().post('/match',json={'imageBase64':base64.b64encode(image).decode()})
        self.assertEqual(reply.status_code,200)
        self.assertEqual(reply.json['results'][0]['id'],row['id'])
        self.assertGreater(reply.json['results'][0]['score'],.99)
        self.assertEqual(reply.json['indexTime'],metadata['indexTime'])

if __name__=='__main__': unittest.main()
