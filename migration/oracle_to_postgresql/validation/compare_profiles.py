import re
import sys
from decimal import Decimal, InvalidOperation

FUNCTIONAL = False


def load(path):
    data = {}
    with open(path, encoding='utf-8') as f:
        for line in f:
            line = line.rstrip('\n').rstrip('\r')
            line = re.sub(r'^.*?(WARNING|NOTICE):\s+', '', line)
            if FUNCTIONAL:
                if '|' not in line:
                    continue
                key, value = line.split('|', 1)
                metric = 'value'
            elif line.count('|') < 2:
                continue
            else:
                key, metric, value = line.split('|', 2)
            data[(key.strip().lower(), metric.strip())] = value.strip()
    return data


def as_number(value):
    try:
        return Decimal(value)
    except (InvalidOperation, ValueError):
        return None


def normalize_text(value):
    if len(value) >= 26 and value.endswith('.000000') and value[4] == '-':
        return value[:-7]
    return value


def same_tokens(a, b, rel_tol):
    ta, tb = re.split(r'[|,:]', a), re.split(r'[|,:]', b)
    if len(ta) != len(tb):
        return False
    for x, y in zip(ta, tb):
        nx, ny = as_number(x), as_number(y)
        if nx is not None and ny is not None:
            if nx != ny and not (max(abs(nx), abs(ny)) > 0 and abs(nx - ny) / max(abs(nx), abs(ny)) <= rel_tol):
                return False
        elif x.strip() != y.strip():
            return False
    return True


def compare(oracle, postgres, rel_tol):
    ok, close, bad = [], [], []
    for k in sorted(set(oracle) & set(postgres)):
        a, b = oracle[k], postgres[k]
        if FUNCTIONAL:
            (ok if same_tokens(a, b, rel_tol) else bad).append(k if same_tokens(a, b, rel_tol) else (k, a, b))
            continue
        na, nb = as_number(a), as_number(b)
        if na is not None and nb is not None:
            if na == nb:
                ok.append(k)
            elif max(abs(na), abs(nb)) > 0 and abs(na - nb) / max(abs(na), abs(nb)) <= rel_tol:
                close.append((k, a, b))
            else:
                bad.append((k, a, b))
        elif normalize_text(a) == normalize_text(b):
            ok.append(k)
        else:
            bad.append((k, a, b))
    return ok, close, bad


def main():
    global FUNCTIONAL
    if '--functional' in sys.argv:
        FUNCTIONAL = True
        sys.argv.remove('--functional')
    if len(sys.argv) < 3:
        print('usage: compare_profiles.py [--functional] oracle_output.txt postgres_output.txt [relative_tolerance]')
        sys.exit(2)
    oracle, postgres = load(sys.argv[1]), load(sys.argv[2])
    rel_tol = Decimal(sys.argv[3]) if len(sys.argv) > 3 else Decimal('1e-6')
    ok, close, bad = compare(oracle, postgres, rel_tol)
    only_o = sorted(set(oracle) - set(postgres))
    only_p = sorted(set(postgres) - set(oracle))

    for k, a, b in bad:
        print(f'MISMATCH {k[0]} {k[1]}: oracle={a} postgres={b}')
    for k, a, b in close:
        print(f'CLOSE    {k[0]} {k[1]}: oracle={a} postgres={b}')
    for k in only_o:
        print(f'ONLY_ORACLE   {k[0]} {k[1]}={oracle[k]}')
    for k in only_p:
        print(f'ONLY_POSTGRES {k[0]} {k[1]}={postgres[k]}')
    print(f'equal={len(ok)} close={len(close)} mismatch={len(bad)} only_oracle={len(only_o)} only_postgres={len(only_p)}')
    sys.exit(1 if bad else 0)


if __name__ == '__main__':
    main()
