#!/usr/bin/env python3
"""Inventory SwiftUI font expressions. Counts include symbols, previews and legacy UI."""
import argparse
from collections import Counter
import json
from pathlib import Path
import re

ROOT = Path(__file__).resolve().parents[1]
DEFAULT_PATHS = ('apps/macos/Talkie/Views/Settings', 'apps/macos/Talkie/Views/Models')
ROLE = re.compile(r'Theme\.current\.type(?:PageTitle|SectionTitle|RowTitle|Body|Caption|TechnicalLabel|TechnicalValue|Code)$')


def font_expressions(source):
    for match in re.finditer(r'\.font\(', source):
        start = match.end()
        depth = 1
        for index in range(start, len(source)):
            if source[index] == '(':
                depth += 1
            elif source[index] == ')':
                depth -= 1
                if depth == 0:
                    yield source[start:index].strip()
                    break


def inventory(paths):
    counts = Counter()
    files = {}
    for relative in paths:
        path = ROOT / relative
        candidates = path.rglob('*.swift') if path.is_dir() else [path]
        for file in sorted(candidates):
            current = Counter(font_expressions(file.read_text()))
            if current:
                files[str(file.relative_to(ROOT))] = dict(sorted(current.items()))
                counts.update(current)
    return {
        'files': len(files),
        'fontCalls': sum(counts.values()),
        'distinctExpressions': len(counts),
        'semanticRoleCalls': sum(count for expr, count in counts.items() if ROLE.fullmatch(expr)),
        'expressions': dict(counts.most_common()),
        'byFile': files,
        'note': 'Source inventory, not a count of rendered type styles. Includes SF Symbols, previews, content and legacy surfaces.',
    }


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('paths', nargs='*', default=DEFAULT_PATHS)
    parser.add_argument('--json', action='store_true')
    args = parser.parse_args()
    result = inventory(args.paths)
    if args.json:
        print(json.dumps(result, indent=2))
    else:
        for key in ('files', 'fontCalls', 'distinctExpressions', 'semanticRoleCalls'):
            print(f'{key}: {result[key]}')
        for expression, count in result['expressions'].items():
            print(f'{count:4}  {expression}')
