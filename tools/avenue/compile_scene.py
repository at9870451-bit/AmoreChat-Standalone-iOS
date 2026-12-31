from pathlib import Path
import json,math,collections
j=json.loads(Path('recipe.json').read_text()); f=j['FARM']; palette=f['palette']
palette.update(tvblack=['#223044',.3,0],honey=['#FFDF6B',.5,0,1,.27,.99],waterDrop=['#6fe3ff',.5,0,.86,.12,.25],peach=['#ffa9a0',.55,0])
mat=list(palette)
shapes=[];params=[];dicts={};recipes=[];nodes=[];poses=[];tags=[];roots={};I=[1,0,0,0,0,1,0,0,0,0,1,0,0,0,0,1]
def num(x):
 assert math.isfinite(x);s='0' if abs(x)<1e-7 else '%.8g'%x
 return s+'f' if '.' in s or 'e' in s else s
vec=lambda x:'{'+','.join(map(num,x))+'}'
def matrix(x):return '{'+','.join(num(x[i]) for i in range(16) if i%4!=3)+'}'
def shape(g):
 if tuple(g) not in dicts:
  dicts[tuple(g)]=len(shapes);shapes.append('{%s,%d,%d}'%(g[0],len(params),len(g)-1));params.extend(g[1:]);
 return dicts[tuple(g)]
def visit(o,parent=-1):
 name=o['name'];idx=len(nodes);nodes.append(None);start=len(recipes);ofs=len(poses);poses.extend(o.get('repeat',[]))
 if name in ('Wet','Trellis'): roots['R_'+name]=idx
 if name=='TVScreen':o['cmd']=[('tvblack',['Round',1.39,.76,.03,.005,1],I)]
 for m,g,t in o.get('cmd',[]):recipes.append('{%d,%d,%s}'%(mat.index(m),shape(g),matrix(t)))
 numrec=len(recipes)-start;np=len(poses)-ofs
 tag=name.split('.')[0] or 'Group'; val=(name.split('.')+['0'])[1]
 if tag=='Animal':val=['chicken','sheep','cow','dog','cat'].index(val)
 if tag=='Leg':val=sum(1 for n in nodes if n and n[0]==parent and n[1]=='Leg')
 try: val=int(val)
 except: val=0
 if tag not in tags:tags.append(tag)
 for c in o['child']:visit(c,idx)
 nodes[idx]=(parent,tag,'{%d,%d,J_%s,%d,%d,%d,%d,%d,%s}'%(parent,len(nodes),tag,val,start,numrec,ofs,np,matrix(o['tr'])))
 return idx
for key in ('world','people','animals','crops','extra'):
 if key=='world':roots['World']=visit(j[key]);continue
 for i,child in enumerate(j[key]['child']):
  k=child['name'].replace('.','_') or 'Hand'
  roots['R_'+k]=visit(child)
# Extra procedural props: animated maturity mark, legacy peach and weather.
for m,g,k in [('honey',['Ball',10],'Gem'),('cloud',['Ball',14],'Cloud'),('peach',['Ball',14],'PeachFruit'),('waterDrop',['Ball',7],'Drop')]:roots['R_'+k]=visit({'name':k,'tr':I,'cmd':[(m,g,I)],'child':[]})
angle=['#6cb9ff','#7becc4','#f9ec9c','#feb986','#fc91ad','#c795ea']
for i,c in enumerate(angle):
 name='arch%d'%i;palette[name]=[c,.5,0,.6,.25,.15];mat.append(name)
roots['R_Arch']=visit({'name':'Arch','tr':I,'cmd':[('arch%d'%i,['Ring',5.25+i*.17,.104,64,math.pi],I) for i in range(6)],'child':[]})
s=['// Generated from PeachFarm-Avenue-v7, not a triangle dump. Each Op = material, parametric solid, local 3×4 pose.','namespace peachfarm { namespace avenue {']
def table(t,name,rows):
 s.append('static constexpr '+t+' '+name+'[] = {\n'+',\n'.join(rows)+'\n};')
s.append('enum Shade { '+','.join('C_'+m for m in mat)+' };')
s.append('enum Joint { '+','.join('J_'+t for t in tags)+' };')
s.append('enum Root { '+','.join('%s=%d'%kv for kv in roots.items())+' };')
materials=[]
for k in mat:
 c,a,b,*p=palette[k];p=p or [1,0,0];materials.append('{0x'+c[1:]+','+','.join(map(num,[a,b]+p))+'}')
table('Pigment','paints',materials);table('float','values',[','.join(map(num,params[i:i+12])) for i in range(0,len(params),12)])
table('Primitive','primitives',shapes);table('Op','ops',recipes);table('M34','repeats',list(map(matrix,poses)));table('Node','graph',[n[-1] for n in nodes]);
table('Spot','contacts',[vec([a['x'],a['z'],a['w'],a['d'],a['opacity'],a['angle'],a['y'] if a['y'] is not None else -9]) for a in j['aoSpots']]);
table('Road','curves',[vec([*v,f['paths'][i][0]]) for i,c in enumerate(j['splines']) for v in c]);s.append('} }');Path('core/avenue_recipes.inc').write_text('\n'.join(s)+'\n');print(len(nodes),len(shapes),len(params),len(recipes),len(poses),len(j['aoSpots']));print(s[3:5]);
