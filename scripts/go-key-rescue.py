#!/usr/bin/env python3
"""Copy the active OpenCode Go credential from the Desktop sidecar database
into auth.json (same place `/connect` writes), so the go-usage plugin and the
`/usage` command can read it. Stdlib only. Never prints the key.

Why this exists: OpenCode Desktop logs in via OAuth in the app and does NOT
create ~/.local/share/opencode/auth.json, so on a fresh PC the usage pill
shows `Usage: err` (MISSING_KEY) even though models work. The sidecar CLI
keeps the active `opencode-go` credential in its opencode.db `credential`
table; this script promotes it to auth.json.

Usage:  python3 scripts/go-key-rescue.py
Then in Desktop: click the Usage pill -> Refresh (no restart needed).
"""
import json
import os
import sqlite3
import sys
import urllib.request


def base():
    for b in (os.environ.get('USERPROFILE'), os.environ.get('HOME'),
              os.path.expanduser('~')):
        if b:
            return b
    raise SystemExit('cannot locate home directory')


def main():
    home = base()
    db_path = os.path.join(home, '.local', 'share', 'opencode', 'opencode.db')
    if not os.path.exists(db_path):
        print('NO_DB: %s not found. Is OpenCode Desktop installed/signed in?' % db_path)
        raise SystemExit(1)

    # WAL-safe snapshot so we never touch the live file.
    tmp = os.path.join(os.environ.get('TEMP', os.environ.get('TMP', '.')),
                       'opencode_db_snap.db')
    if os.path.exists(tmp):
        os.remove(tmp)
    src = sqlite3.connect(db_path)
    dst = sqlite3.connect(tmp)
    with dst:
        src.backup(dst)
    dst.close()
    src.close()
    try:
        con = sqlite3.connect(tmp)
        rows = con.execute(
            'select integration_id, label, value, method_id, active'
            ' from credential').fetchall()
        con.close()
    finally:
        if os.path.exists(tmp):
            os.remove(tmp)

    if not rows:
        print('NO_CREDENTIAL: credential table is empty. In OpenCode run '
              '`/connect` -> OpenCode Go, then re-run this script.')
        raise SystemExit(1)

    # Prefer the active opencode-go row, else any active row.
    rows.sort(key=lambda r: (r[0] != 'opencode-go', not r[4]))
    integration_id, label, value, method_id, active = rows[0]
    print('store: integration_id=%s label=%s method_id=%s active=%s rows=%d'
          % (integration_id, label, method_id, active, len(rows)))
    try:
        obj = json.loads(value)
    except Exception:
        print('UNEXPECTED: credential value is not JSON, aborting.')
        raise SystemExit(1)

    candidates = []
    if isinstance(obj.get('key'), str) and obj['key'].strip():
        candidates.append(('key', obj['key'].strip()))
    if isinstance(obj.get('access'), str) and obj['access'].strip():
        candidates.append(('access', obj['access'].strip()))
    if not candidates:
        print('UNEXPECTED: no key/access field in credential value, aborting.')
        raise SystemExit(1)

    key = None
    # NOTE: opencode.ai answers 403 to non-browser User-Agents
    # (e.g. Python-urllib), so send a browser UA on the test call.
    ua = ('Mozilla/5.0 (Windows NT 10.0; Win64; x64) '
          'AppleWebKit/537.36 (KHTML, like Gecko) '
          'Chrome/131.0 Safari/537.36')
    for name, cand in candidates:
        req = urllib.request.Request(
            'https://opencode.ai/zen/go/v1/usage',
            headers={'Authorization': 'Bearer ' + cand, 'User-Agent': ua})
        try:
            with urllib.request.urlopen(req, timeout=20) as res:
                body = res.read().decode('utf-8', 'replace')
            data = json.loads(body).get('usage', {})
            print('endpoint OK with %s credential:' % name)
            for w in ('rolling', 'weekly', 'monthly'):
                seg = data.get(w, {})
                print('  %s: percent=%s status=%s resetsAt=%s'
                      % (w, seg.get('percent'), seg.get('status'),
                         seg.get('resetsAt')))
            key = cand
            break
        except Exception as e:
            code = getattr(e, 'code', type(e).__name__)
            print('endpoint test with %s credential failed: HTTP_%s, trying next'
                  % (name, code))
    if key is None:
        print('DEAD_KEY: stored credential rejected. Reconnect Go in the app, then re-run.')
        raise SystemExit(1)

    auth_path = os.path.join(home, '.local', 'share', 'opencode', 'auth.json')
    existing = {}
    if os.path.exists(auth_path):
        try:
            with open(auth_path, 'r', encoding='utf-8') as fh:
                existing = json.load(fh)
        except Exception:
            existing = {}
    existing['opencode-go'] = {'key': key}
    os.makedirs(os.path.dirname(auth_path), exist_ok=True)
    with open(auth_path, 'w', encoding='utf-8') as fh:
        json.dump(existing, fh)
        fh.write('\n')
    print('OK: auth.json written, providers=%s' % list(existing.keys()))
    print('Next: in Desktop click the Usage pill -> Refresh (no restart needed).')


if __name__ == '__main__':
    sys.exit(main())
