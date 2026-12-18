#!/usr/bin/env python3
"""Every key of a Localizable.strings must be a text the sources really have, with the same placeholders on both sides.
Also lists texts given to L() that have no translation. Run from the repository's top folder."""
import re, sys, glob

def literals(source):
    """String literals, each interpolation as one placeholder."""
    i, n = 0, len(source)
    while i < n:
        if source.startswith('//', i):
            i = source.find('\n', i)
            if i < 0: return
            continue
        if source[i] != '"': i += 1; continue
        if source.startswith('"""', i):
            end = source.index('"""', i + 3)
            body = source[i + 3:end]
            yield i, re.sub(r'\\\n\s*', '', '\n'.join(l[4:] if l.startswith('    ') else l for l in body.split('\n')[1:-1]))
            i = end + 3
            continue
        out, j = [], i + 1
        while j < n and source[j] != '"':
            if source.startswith('\\(', j):
                depth, j = 1, j + 2
                inner = False
                while depth:
                    c = source[j]
                    if c == '"': inner = not inner
                    elif not inner: depth += (c == '(') - (c == ')')
                    j += 1
                out.append('\0')
            elif source[j] == '\\': out.append(source[j:j + 2]); j += 2
            else: out.append(source[j]); j += 1
        yield i, ''.join(out)
        i = j + 1

HOLE = re.compile(r'%(?:\d+\$)?(?:@|lld|d|\.\d+f)')
bad = 0
for strings, sources in [('ios/Henge/es.lproj/Localizable.strings', glob.glob('ios/Henge/**/*.swift', recursive=True)),
                         ('ios/HengeActivity/es.lproj/Localizable.strings', glob.glob('ios/HengeActivity/*.swift'))]:
    pairs = re.findall(r'^"((?:[^"\\]|\\.)*)" = "((?:[^"\\]|\\.)*)";$', open(strings, encoding='utf-8').read(), re.M)
    have, given, raw = set(), set(), ''
    for path in sources:
        source = open(path, encoding='utf-8').read()
        raw += source
        for at, text in literals(source):
            have.add(text.replace('\n', '\\n')); have.add(HOLE.sub('\0', text).replace('\n', '\\n'))
            if source[max(at - 2, 0):at] == 'L(' : given.add(text)
    keys = [k for k, _ in pairs]
    for k in {k for k in keys if keys.count(k) > 1}: print('twice:', k); bad += 1
    for k, v in pairs:
        if k not in have and HOLE.sub('\0', k) not in have and '"' + k + '"' not in raw: print('not in the sources:', k); bad += 1
        if HOLE.findall(k) != HOLE.findall(v): print('placeholders differ:', k); bad += 1
    for t in sorted(given - set(keys)): print('not translated:', t); bad += 1
    print(strings, len(pairs), 'texts')
sys.exit(1 if bad else 0)
