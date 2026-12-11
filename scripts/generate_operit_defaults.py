#!/usr/bin/env python3
"""Regenerate pinned upstream defaults; no network or original checkout access."""
import json,pathlib
root=pathlib.Path(__file__).resolve().parents[1]
keys=json.loads((root.parent/'THEME_KEYS.json').read_text())
out=['// Adapted from AAswordman/Operit, LGPL-3.0-only.\n// Pinned a3613c86176c555dce34e0274c997e3ffdc4ad3e; modified for AmoreChat 2026-12-12.\nimport Foundation\n\nextension OperitThemeValues {']
for kind,swift,group in [('String','String','strings'),('Boolean','Bool','booleans'),('Int','Int64','ints'),('Float','Double','floats')]:
    entries=[]
    for k in keys:
        if k['type']!=kind or k['default']=='null':continue
        v=k['default']
        if kind=='String':v=json.dumps(v)
        if kind=='Float':v=v.removesuffix('f');v=v+'.0' if '.' not in v else v
        entries.append('        '+json.dumps(k['key'])+': '+v)
    out.append('    static let default'+group.capitalize()+': [String: '+swift+'] = [\n'+',\n'.join(entries)+'\n    ]' if entries else '    static let default'+group.capitalize()+': [String: '+swift+'] = [:]')
out.append('}\n')
(root/'AmoreChat/Core/OperitThemeDefaults.swift').write_text('\n'.join(out))
