import unittest
from cutouts.publish_firestore import catalog_writes


class CatalogPublicationTests(unittest.TestCase):
    def test_catalog_publication_never_writes_posts_or_deletes_other_products(self):
        writes = catalog_writes('projects/test/databases/(default)/documents', [
            {'id': 'new-shirt', 'cutoutImageURL': 'cutouts/new-shirt.webp'}])
        self.assertEqual(len(writes), 1)
        self.assertEqual(writes[0]['update']['name'], 'projects/test/databases/(default)/documents/catalogProducts/new-shirt')
        self.assertNotIn('delete', writes[0])

    def test_duplicate_or_unsafe_ids_and_missing_cutout_are_rejected(self):
        for records in ([{'id': 'x'}], [{'id': 'posts/fake', 'cutoutImageURL': 'x'}],
                        [{'id': 'x', 'cutoutImageURL': 'a'}, {'id': 'x', 'cutoutImageURL': 'b'}], []):
            with self.assertRaises(ValueError):
                catalog_writes('projects/test/databases/(default)/documents', records)
