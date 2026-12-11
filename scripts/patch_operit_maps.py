import pathlib,json
root=pathlib.Path(__file__).resolve().parents[1]
p=root/'AmoreChat/Core/OperitThemeDefaults.swift'
s=p.read_text()
keys=json.loads((root.parent/'THEME_KEYS.json').read_text())
block='\n    static let knownKeys: [String: Set<String>] = [\n'
for kind,name in [('String','strings'),('Boolean','booleans'),('Int','ints'),('Float','floats')]:
    block+='        "'+name+'": ['+', '.join(json.dumps(k['key']) for k in keys if k['type']==kind)+'],\n'
block+='    ]\n'
s=s.rstrip()[:-1]+block+'}\n'
p.write_text(s)
