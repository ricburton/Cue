#!/usr/bin/env python3
"""Compare the catalogs and exercise real audio and video without logging media URLs."""
import argparse
from concurrent.futures import ThreadPoolExecutor
import json
import subprocess

BASE = 'https://cue-personal-library.robotics-news.workers.dev'


def request(url, *options):
    if not url.startswith(BASE + '/') or any(c in url for c in '"\r\n\\'):
        raise ValueError('Unexpected media URL')
    result = subprocess.run(['curl', '-sS', '-K', '-', '--max-time', '30', '--retry', '2',
                             '--write-out', '\n%{http_code}', *options],
                            input=('url = "' + url + '"\n').encode(), capture_output=True)
    body, status = result.stdout.rsplit(b'\n', 1)
    return body, int(status)


def verify_range(item):
    for offset in (0, item['byteSize'] - 32):
        body, status = request(item['url'], '--range', f'{offset}-{offset+31}', '--max-filesize', '4096')
        if status != 206 or len(body) != 32:
            raise ValueError(f"Range failed on {item['id'][:12]} with status {status}")


def main():
    options = argparse.ArgumentParser()
    options.add_argument('--all', action='store_true')
    args = options.parse_args()
    catalogs = []
    for client in ['ios', 'macos']:
        data, status = request(BASE+'/cue/catalog.json', '-H', 'X-Cue-Client: '+client)
        if status != 200:
            raise ValueError(f'{client} returned status {status}')
        catalogs.append(json.loads(data))
    if catalogs[0] != catalogs[1]:
        raise ValueError('Native clients received different catalogs')
    items = catalogs[0]['items']
    if len({row['id'] for row in items}) != len(items):
        raise ValueError('Duplicate catalog identifiers')
    if request(BASE+'/catalog.json', '-H', 'X-Cue-Client: ios')[1] != 401:
        raise ValueError('The reader-only endpoint did not reject an app-only request')
    audio = [row for row in items if row['kind'] == 'audio']
    video = [row for row in items if row['kind'] == 'video']
    selected = items if args.all else [audio[0], video[0]]
    with ThreadPoolExecutor(max_workers=6) as pool:
        list(pool.map(verify_range, selected))
    print(f'Matching catalogs with {len(audio)} audio and {len(video)} video items. Checked {len(selected)} files at both ends.')


if __name__ == '__main__':
    main()
