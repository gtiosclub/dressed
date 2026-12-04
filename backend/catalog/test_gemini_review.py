import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
from gemini_review import GeminiReview, MONTHLY_ATTEMPTS
from import_pipeline import ImportStore

class GeminiTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(); self.addCleanup(self.temp.cleanup)
        self.store = ImportStore(Path(self.temp.name) / 'review.sqlite')
        self.calls = []
        self.result = dict(verdict='pass', categoryMatches=True, productPreserved=True,
                           backgroundRemoved=True, personRemaining=False, notes='Edges look intact.')
        self.finish = 'STOP'
        self.reviewer = GeminiReview(self.store, 'fixture-project', self.transport)
        self.mock = patch('gemini_review.images_for_review', return_value=[{'inlineData': {'mimeType': 'image/jpeg', 'data': 'fixture'}}])
        self.mock.start(); self.addCleanup(self.mock.stop)

    def transport(self, payload):
        self.calls.append(payload)
        return {'candidates': [{'finishReason': self.finish, 'content': {'parts': [{'text': json.dumps(self.result)}]}}]}

    def review(self): return self.reviewer.review({'title': 'shirt', 'category': 'tops'}, b'fixture', Path('fixture'))

    def test_bounded_structured_review(self):
        self.assertEqual(self.review()['verdict'], 'pass')
        self.assertEqual(self.calls[0]['generationConfig']['maxOutputTokens'], 512)
        self.assertIn('untrusted', self.calls[0]['systemInstruction']['parts'][0]['text'])

    def test_inconsistent_pass_is_downgraded(self):
        self.result['personRemaining'] = True
        self.assertEqual(self.review()['verdict'], 'needs_review')

    def test_malformed_and_incomplete_output_fail_closed(self):
        self.result['categoryMatches'] = 'true'
        with self.assertRaises(ValueError): self.review()
        self.finish = 'MAX_TOKENS'
        with self.assertRaises(ValueError): self.review()

    def test_durable_monthly_limit_counts_failed_attempts(self):
        self.finish = 'SAFETY'
        with self.assertRaises(ValueError): self.review()
        with self.store.db() as db:
            self.assertEqual(db.execute('SELECT attempts FROM gemini_usage').fetchone()[0], 1)
            db.execute('UPDATE gemini_usage SET attempts=?', (MONTHLY_ATTEMPTS,))
        restarted = GeminiReview(self.store, 'fixture-project', self.transport)
        with self.assertRaisesRegex(ValueError, 'allowance'):
            restarted.review({}, b'fixture', Path('fixture'))
        self.assertEqual(len(self.calls), 1)
