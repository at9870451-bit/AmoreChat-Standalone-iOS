#!/usr/bin/env python3
"""Entirely invented v3 ZIP; never reads a user export or any other input file.
Usage: python3 scripts/make_deepseek_fixture.py /tmp/synthetic-deepseek.zip
Counts: 9 sessions, 28 messages, 60 fragments, 1 tiny synthetic WebP, 1 absent file.
"""
import base64
import json
import sys
import zipfile
from collections import Counter
from pathlib import Path

STAMP = '2026-01-05T09:00:00.123456Z'
# Publicly reproducible synthetic 1x1 image, not a real user's image.
IMAGE = base64.b64decode('UklGRiIAAABXRUJQVlA4IBYAAAAwAQCdASoBAAEADsD+JaQAA3AAAAAA')

def make(destination):
    sessions = []
    counters = Counter()
    assistant = 0
    user = 0
    for s in range(9):
        sid = f'synthetic-session-{s + 1}'
        messages = []
        for n in range(4 if s < 5 else 2):
            is_user = n % 2 == 0
            if is_user:
                user += 1
                if user <= 2:
                    present = user == 1
                    fragments = [{'type': 'FILE', 'files': [{
                        'id': f'synthetic-file-{user}', 'file_name': 'synthetic.webp' if present else 'synthetic.txt',
                        'file_size': len(IMAGE) if present else 1234, 'token_usage': 0,
                        'inserted_at': STAMP, 'export_path': f'chat_sessions/{sid}_files/synthetic.webp' if present else None,
                        'is_image': present, 'width': 1 if present else None, 'height': 1 if present else None}]}]
                else:
                    fragments = [{'type': 'REQUEST', 'content': f'Invented question {user}.'}]
            else:
                assistant += 1
                fragments = [{'type': 'THINK', 'content': 'Invented reasoning.', 'elapsed_secs': 1.25}]
                if assistant <= 4:
                    fragments.append({'type': 'THINK', 'content': 'More invented reasoning.', 'elapsed_secs': 0.5})
                if assistant <= 3:
                    fragments.append({'type': 'TOOL_SEARCH', 'queries': ['synthetic query'],
                        'results': [{'url': f'https://example.invalid/result/{assistant}/{j}', 'title': 'Invented result',
                            'snippet': 'Invented excerpt.', 'published_at': None, 'site_name': None, 'site_icon': None}
                            for j in range(36)], 'status': 'FINISHED', 'stage_id': 1})
                if assistant <= 9:
                    fragments.append({'type': 'TOOL_OPEN', 'status': 'FINISHED',
                        'url': 'https://example.invalid/page', 'title': 'Invented page', 'published_at': None,
                        'stage_id': 1})
                fragments.append({'type': 'RESPONSE', 'content': f'Invented response {assistant}.'})
                if assistant <= 2:
                    fragments.append({'type': 'CONTENT_RISK', 'content': 'Invented risk notice.', 'style': 'WARNING'})
            counters.update(f['type'] for f in fragments)
            messages.append({'id': n + 1, 'parent_id': n if n else None,
                'role': 'USER' if is_user else 'ASSISTANT', 'status': 'FINISHED',
                'thinking_enabled': not is_user, 'search_enabled': not is_user,
                'accumulated_token_usage': 0, 'inserted_at': STAMP, 'fragments': fragments})
        sessions.append({'id': sid, 'title': f'Invented conversation {s + 1}', 'pinned': False,
            'current_message_id': len(messages), 'inserted_at': STAMP, 'updated_at': STAMP, 'messages': messages})
    assert counters == {'REQUEST': 12, 'RESPONSE': 14, 'THINK': 18, 'FILE': 2,
                        'CONTENT_RISK': 2, 'TOOL_SEARCH': 3, 'TOOL_OPEN': 9}
    index = [{k: v for k, v in s.items() if k not in ('messages', 'current_message_id')} for s in sessions]
    Path(destination).parent.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(destination, 'w', compression=zipfile.ZIP_DEFLATED) as z:
        def put(name, value):
            z.writestr(name, json.dumps(value, ensure_ascii=True))
        put('manifest.json', {'export_format_version': 3})
        put('user.json', {})
        for session in sessions:
            put('chat_sessions/' + session['id'] + '.json', session)
        put('chat_session_index.json', index)
        z.writestr('chat_sessions/synthetic-session-1_files/synthetic.webp', IMAGE)
    return {'entries': 13, 'sessions': 9, 'messages': 28, 'fragments': dict(counters),
            'attachments': 1, 'missing_attachments': 1, 'preserved_fragments': 16}

if __name__ == '__main__':
    print(json.dumps(make(sys.argv[1] if len(sys.argv) > 1 else '/tmp/synthetic-deepseek.zip'), sort_keys=True))
