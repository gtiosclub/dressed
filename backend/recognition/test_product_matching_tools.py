import csv
import tempfile
import unittest
from pathlib import Path
from evaluate_product_matching import evaluate
from export_product_search import export

class MatchingToolsTests(unittest.TestCase):
    def test_retrieval_metrics_separate_coverage_from_false_accepts(self):
        rows = [dict(id='a', relevantIds=['right'], matches=[dict(id='wrong', score=.9), dict(id='right', score=.8)]),
                dict(id='b', relevantIds=[], matches=[dict(id='wrong', score=.4)])]
        result = evaluate(rows, .6)
        self.assertEqual(result['top1HitRate'], 0)
        self.assertEqual(result['top5HitRate'], 1)
        self.assertEqual(result['falseAcceptRate'], 0)
        with self.assertRaises(ValueError): evaluate(rows + rows, .6)

    def test_export_uses_only_active_catalog_and_white_reference_images(self):
        from PIL import Image
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp); pack = root / 'pack'; (pack / 'cutouts').mkdir(parents=True)
            Image.new('RGBA', (10, 20), (255, 0, 0, 128)).save(pack / 'cutouts/a.png')
            products = [dict(id='a', status='active', category='tops', title='Red, shirt', cutoutImageURL='cutouts/a.png'),
                        dict(id='b', status='removed')]
            report = export(products, pack, root / 'out', 'test-bucket', 'catalog-v1')
            self.assertEqual(report['products'], 1)
            self.assertEqual(report['cloudWrites'], 0)
            with (root / 'out/import.csv').open() as stream:
                rows = list(csv.reader(stream))
            self.assertEqual(rows[0][3:7], ['a', 'apparel-v2', 'Red, shirt', 'category=tops'])
            image = Image.open(next((root / 'out/images').glob('*.jpg')))
            self.assertEqual(image.mode, 'RGB')
            self.assertEqual(image.getpixel((0, 0)), (255, 255, 255))
            with self.assertRaises(ValueError): export(products, pack, root / 'out', 'test-bucket', 'catalog-v1')

class FusionTests(unittest.TestCase):
    def test_shared_relevant_candidate_beats_provider_specific_distractions(self):
        from fuse_product_matches import fuse
        def row(matches): return [dict(id='q', relevantIds=['right'], matches=[dict(id=i, score=s) for i,s in matches])]
        merged = fuse([row([('wrong', .95), ('right', .8)]), row([('right', .75), ('weak', .2)])], [.6, .5])
        self.assertEqual(merged[0]['matches'][0]['id'], 'right')
        self.assertNotIn('weak', [m['id'] for m in merged[0]['matches']])
        with self.assertRaises(ValueError): fuse([row([]), [dict(id='different', relevantIds=[], matches=[])]], [.6, .5])
