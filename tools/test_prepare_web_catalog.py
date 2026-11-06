import gzip
from pathlib import Path
import sqlite3
import tempfile
import unittest
import zlib

from prepare_web_catalog import prepare


class WebCatalogTest(unittest.TestCase):
    def test_split_preserves_details_and_startup_rows(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            source = Path(__file__).resolve().parent.parent / 'test/fixtures/mixed.db'
            original = source.read_bytes()
            (root / 'catalog.db').write_bytes(original)
            with sqlite3.connect(source) as db:
                titles = db.execute('SELECT id,key,title,detail FROM title ORDER BY id').fetchall()
            prepare(root)
            with sqlite3.connect(root / 'catalog.db') as db:
                self.assertEqual(db.execute('SELECT id,key,title FROM title ORDER BY id').fetchall(),
                                 [row[:3] for row in titles])
                self.assertEqual(db.execute('SELECT count(*) FROM title WHERE detail IS NOT NULL').fetchone()[0], 0)
                base = db.execute("SELECT value FROM meta WHERE key='detail_base'").fetchone()[0]
            for title_id, _, _, blob in titles:
                if blob is not None:
                    exported = (root / base / f'{title_id}.z').read_bytes()
                    self.assertEqual(exported, blob)
                    self.assertEqual(zlib.decompress(exported), zlib.decompress(blob))
            self.assertEqual(gzip.decompress((root / 'catalog.db.gz').read_bytes()),
                             (root / 'catalog.db').read_bytes())
            self.assertEqual(source.read_bytes(), original)
            self.assertEqual(len((root / 'catalog.version').read_text().strip()), 64)


if __name__ == '__main__':
    unittest.main()
