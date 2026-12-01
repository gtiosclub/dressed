from copy import deepcopy
from pathlib import Path
import tempfile
import unittest

from import_enrichment import match_result, patch_product, quote, run
from import_pipeline import ImportStore
from retail_product import empty_product, empty_offer


class EnrichmentTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(); self.addCleanup(self.temp.cleanup)
        self.store = ImportStore(Path(self.temp.name) / 'imports.sqlite', 'live')
        self.url = 'https://www.pacsun.com/john-galt/blue-shirt-0790601600045.html'
        self.product = empty_product('test', 'a', self.url, '2026-11-24T00:00:00+00:00')
        self.product.update(title='Blue Shirt', productURL=self.url)
        self.product['offers'] = [dict(empty_offer(self.product['observedAt']), productURL=self.url)]
        self.row = {'link': self.url, 'title': 'John Galt Blue Shirt',
                    'snippet': 'A soft cotton shirt with short sleeves.',
                    'displayed_link': 'https://www.pacsun.com › Tops › Shirts',
                    'rich_snippet': {'top': {'extensions': ['$23.00', 'In stock']}}}

    def test_other_retailers_locale_and_selected_variant_cannot_supply_price(self):
        self.assertFalse(match_result(self.url, dict(self.row, link=self.url.replace('pacsun.com', 'other.example'))))
        us = 'https://www.hollisterco.com/shop/us/p/blue-shirt-123?seq=01'
        for link in [us.replace('/us/', '/wd/'), us.replace('seq=01', 'seq=02'), us.split('?')[0]]:
            self.assertFalse(match_result(us, {'link': link}))
        self.assertTrue(match_result(us, {'link': us + '&categoryId=8&faceout=model'}))

    def test_alias_requires_same_slug_and_explicit_sku(self):
        alias = self.url.replace('0790601600045', '1234567')
        self.assertFalse(match_result(self.url, dict(self.row, link=alias)))
        self.assertTrue(match_result(self.url, dict(self.row, link=alias, snippet='SKU: 0790601600045.')))
        self.assertFalse(match_result(self.url, dict(self.row, link=alias.replace('blue-shirt', 'red-shirt'), snippet='SKU: 0790601600045.')))

    def test_shipping_installments_and_old_prices_are_not_current_price(self):
        for text in ['$6 delivery', '$4/month', '$4/mo', '$5 per month', 'Old price $50', 'From $20']:
            self.assertNotIn('amount', quote({'rich_snippet': {'top': {'extensions': [text]}}}))
        self.assertEqual(quote({'rich_snippet': {'top': {'extensions': ['$34.97Old price $50$50']}}})['amount'], '34.97')

    def test_stock_extension_after_price_is_retained(self):
        self.assertEqual(quote(self.row)['availability'], 'inStock')

    def test_ranges_and_currency_are_explicit(self):
        result = quote({'rich_snippet': {'top': {'extensions': ['$20 to $30']}}})
        self.assertNotIn('amount', result)
        self.assertEqual((result['lowPrice'], result['highPrice']), ('20', '30'))
        self.assertNotIn('currency', result)
        self.assertEqual(quote({'rich_snippet': {'top': {'extensions': ['USD 20.00']}}})['currency'], 'USD')

    def test_fills_with_evidence_without_approval_or_overwriting_existing_quote(self):
        result = patch_product(self.product, self.url, self.row, '2026-11-24T01:00:00+00:00')
        self.assertEqual(result['brand'], 'John Galt')
        self.assertEqual(result['sourceCategory'], 'Shirts')
        self.assertEqual(result['offers'][0]['amount'], '23.00')
        self.assertIsNone(result['offers'][0]['currency'])
        self.assertTrue(result['requiresReview'])
        self.assertEqual(result['evidence']['offers.0.amount']['sourceURL'], self.url)
        existing = deepcopy(self.product); existing['offers'][0]['amount'] = '50'
        result = patch_product(existing, self.url, self.row, '2026-11-24T01:00:00+00:00')
        self.assertEqual(result['offers'][0]['amount'], '50')

    def test_successfully_queried_ids_are_not_regrouped_and_billed_again(self):
        class Client:
            def request(self, **params):
                raise AssertionError('cached product ID should not be queried again')
        self.store.stage(self.product, self.url, 'fixture')
        self.store.archive_response('enrichment-organic', 'site:pacsun.com ("0790601600045")', {'organic_results': []})
        result = run(self.store, Client(), 1)
        self.assertEqual(result['enrichmentRequests'], 0)

    def test_explicit_url_currency_is_used_without_inference_or_requests(self):
        url = self.url + '?glCountry=US&glCurrency=USD'
        product = deepcopy(self.product)
        product['offers'][0]['productURL'] = url
        self.store.stage(product, url, 'fixture')
        report = run(self.store)
        self.assertEqual(report['missingFields']['currency'], 0)
        self.assertEqual(report['enrichmentRequests'], 0)
        self.assertEqual(run(self.store)['updatedListingIDs'], [])

    def test_paid_failures_reserve_budget_and_never_create_products(self):
        from shopping_experiment import ProviderError
        class Client:
            calls = 0
            def request(self, **params):
                self.calls += 1
                raise ProviderError('provider_network_error')
        self.store.stage(self.product, self.url, 'fixture')
        client = Client()
        result = run(self.store, client, 1)
        self.assertEqual(client.calls, 1)
        self.assertEqual(result['providerUsage'][0]['attempts'], 1)
        self.assertEqual(result['totalListings'], 1)
        self.assertEqual(len(result['errors']), 1)

    def test_replay_keeps_candidate_count_and_spends_nothing(self):
        self.store.stage(self.product, self.url, 'fixture')
        self.store.archive_response('enrichment-organic', 'test', {'organic_results': [self.row]})
        result = run(self.store)
        self.assertEqual(result['totalListings'], 1)
        self.assertEqual(result['enrichmentRequests'], 0)
        self.assertEqual(len(result['updatedListingIDs']), 1)
        self.assertEqual(run(self.store)['updatedListingIDs'], [])
        self.assertEqual(self.store.search()['total'], 0)
        self.assertEqual(self.store.index_jobs(), [])


if __name__ == '__main__':
    unittest.main()
