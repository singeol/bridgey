"""Build the README and static chart from verified loopback transfers."""
from pathlib import Path
import csv
from statistics import median
import sys

repo = Path(__file__).resolve().parents[1]
folder = repo / 'website/benchmarks'
profiles = {'lanFiles': 'LAN', 'bluetoothFiles': 'Bluetooth', 'relayExtended': 'Relay'}
directions = {'android-mac': 'Android → Mac', 'mac-android': 'Mac → Android'}
samples = {}
with (folder / 'loopback.csv').open() as f:
    for row in csv.DictReader(f):
        build, profile, direction = int(row['build']), row['profile'], row['direction']
        assert build in [56, 57, 68] and profile in profiles and direction in directions
        payload, elapsed, sent = (int(row[k]) for k in ('payload_bytes', 'elapsed_ns', 'sender_bytes'))
        assert elapsed > 0 and sent > payload == 2**21
        bucket = samples.setdefault((profile, direction, build), {})
        i = int(row['run'])
        assert i in range(1, 6) and i not in bucket
        bucket[i] = (payload * 1e9 / 2**20 / elapsed, sent, elapsed / 1e6)
assert len(samples) == 18 and all(len(v) == 5 for v in samples.values())

md = ['<!-- loopback:start -->', '#### Encrypted transfers on one Mac · 2 MiB per sample', '',
      'Median useful MiB/s over five runs. These are localhost protocol profiles.',
      'The measurements exclude physical Wi-Fi, Bluetooth radio and internet latency.', '',
      '| Profile | Direction | Build 56 | Build 57 | 0.11.0 (68) | Sender bytes saved vs 56 |',
      '| --- | --- | ---: | ---: | ---: | ---: |']
# Keep each metric on a single scale across all routes and directions.
metrics = [('speed', 'MiB/s', 1, 1), ('traffic', 'MiB', 2**20, 2), ('time', 'ms', 1, 1)]
peaks = [max(median(x[i] for x in values.values()) for values in samples.values()) for i in range(len(metrics))]
cards = []
for profile, name in profiles.items():
    for direction, label in directions.items():
        speeds, sizes, bars = [], [], []
        for build in (56, 57, 68):
            columns = list(zip(*samples[profile, direction, build].values()))
            speeds.append(median(columns[0]))
            sizes.append(median(columns[1]))
            style = 'new' if build == 68 else 'old'
            for (metric, unit, scale, precision), values, peak in zip(metrics, columns, peaks):
                value = median(values)
                low, high = min(values) / scale, max(values) / scale
                details = f'Range {low:.{precision}f}–{high:.{precision}f} {unit}'
                if metric == 'traffic':
                    details = f'{median(values):,} bytes sent'
                bars.append(
                    f'<div class="metric-{metric}"><div class="row {style}"><span>{build}</span>'
                    f'<div class="rail"><i style="width:{100*value/peak:.2f}%"></i></div>'
                    f'<b>{value/scale:.{precision}f}</b></div>'
                    f'<div class="range">{details}</div></div>'
                )
        saving = 100 * (1 - sizes[-1] / sizes[0])
        md.append(f'| {name} | {label} | {speeds[0]:.1f} | {speeds[1]:.1f} | {speeds[2]:.1f} | {saving:.1f}% |')
        cards.append(f'<article><div class="cap">{name} profile</div><h2>{label}</h2>{"".join(bars)}'
                     f'<small>{saving:.1f}% fewer sender bytes in 68 vs 56</small></article>')
md += ['', '[Measurements](website/benchmarks/loopback.csv) · [Method and reproduction](docs/benchmarks.md)',
       '<!-- loopback:end -->']
start, end = md[0], md[-1]
readme = (repo / 'README.md').read_text()
outputs = {repo / 'README.md': readme[:readme.index(start)] + '\n'.join(md) + readme[readme.index(end)+len(end):],
           folder / 'index.html': (repo / 'ci/benchmarks.template').read_text().replace('<!-- charts -->', '\n'.join(cards))}
for path, output in outputs.items():
    if '--check' in sys.argv:
        if path.read_text() != output:
            sys.exit(f'Regenerate {path.name} with python3 ci/benchmarks.py')
    else:
        path.write_text(output)
