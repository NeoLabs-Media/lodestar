#!/usr/bin/env python3
"""Split the built web catalog into startup data and on-demand detail blobs.

Run after flutter build web. Native/bundled source databases remain intact.
"""
import gzip
import hashlib
from pathlib import Path
import shutil
import sqlite3
import sys


def prepare(asset_dir):
    asset_dir = Path(asset_dir)
    catalog = asset_dir / 'catalog.db'
    with catalog.open('rb') as source:
        version = hashlib.file_digest(source, 'sha256').hexdigest()
    relative = Path('catalog_details') / version
    details = asset_dir / relative
    details.mkdir(parents=True, exist_ok=True)
    with sqlite3.connect(catalog) as db:
        for title_id, blob in db.execute('SELECT id,detail FROM title'):
            if blob is not None:
                (details / f'{title_id}.z').write_bytes(blob)
        db.execute('UPDATE title SET detail=NULL')
        db.execute('INSERT OR REPLACE INTO meta(key,value) VALUES (?,?)',
                   ('detail_base', relative.as_posix() + '/'))
    with sqlite3.connect(catalog) as db:
        db.execute('VACUUM')
    with catalog.open('rb') as source, gzip.open(str(catalog) + '.gz', 'wb', compresslevel=9) as target:
        shutil.copyfileobj(source, target)
    (asset_dir / 'catalog.version').write_text(version + '\n')
    print(f'Web catalog: {catalog.stat().st_size:,} bytes, '
          f'{Path(str(catalog) + ".gz").stat().st_size:,} compressed; '
          f'details loaded on demand from {relative}')


if __name__ == '__main__':
    prepare(sys.argv[1] if len(sys.argv) > 1 else 'build/web/assets')
