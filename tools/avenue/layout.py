import json
from pathlib import Path
j=json.loads(Path('recipe.json').read_text())
def f(n):
 if n==0:return '0'
 s=('%.8g'%n)
 return s+'f' if any(i in s for i in 'e.') else s
s='#pragma once\n// V7 planting & walking layout, units in metres. Generated from the supplied Avenue script.\nnamespace avlayout {\n'
for k in ['trees','fences','roomBoxes']:
 a=j[k];print(k,len(a));s+=f'inline constexpr float {k}[][{len(a[0])}] = {{\n'+''.join('    {'+', '.join(map(f,x))+'},\n' for x in a)+'};\n'
s+='} // namespace avlayout\n'
Path('core/avenue_layout.h').write_text(s)
print(j['houseSpots']);print(j['roomBoxes'])
from collections import Counter
shapes=Counter(); ns=0
for key in ['world','people','animals','crops','extra']:
 def walk(o,d=0):
  global ns
  ns+=1
  for c in o.get('cmd',[]):shapes[c[1][0]]+=1
  if d<2 or (d<6 and key=='world' and 0<len(o.get('child',[]))<10 and o['name']!='Canopy'):print('   '*d+o['name'],len(o.get('cmd',[])),len(o.get('repeat',[])))
  for x in o['child']:walk(x,d+1)
 walk(j[key]);print('nodes',ns,shapes)
