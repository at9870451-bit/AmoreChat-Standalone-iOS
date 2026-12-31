// Authoring tool. Reads only user's reference. No geometry buffers exported.
const fs=require('fs'),vm=require('vm');
const html=fs.readFileSync(process.argv[2]||'PeachFarm-Avenue-v7.html','utf8');
const chunks=html.split('<script>');const three=chunks[1].split('</script>')[0];
const s=html.split('</script><script>').join('').split('\n');const sub=(a,b)=>s.slice(a-1,b).join('\n')+'\n';
const prog='const geomCache=new Map();\n'+sub(74,109)+sub(187,199)+`
 rec(g,m,x=0,y=0,z=0,r=null,sc=null){this.cmd??=[];this.cmd.push([m,g,this.local.clone().multiply(pose(x,y,z,r,sc)).elements]);}
 put(g,m,x,y,z,r,sc){this.rec(g,m,x,y,z,r,sc)}
 ball(m,x,y,z,a,b=a,c=a,r=null,n=14){this.rec(['Ball',n],m,x,y,z,r,[a,b,c]);}
 box(m,x,y,z,w,h,d,rad=.04,r=null,n=1){this.rec(['Round',w,h,d,rad,n],m,x,y,z,r);}
 cyl(m,x,y,z,b,t,h,r=null,n=20){this.rec(['Cylinder',t/b,n],m,x,y,z,r,[b,h,b]);}
 ring(m,x,y,z,rad,tube,r=null,n=24,arc=TAU){this.rec(['Ring',rad,tube,n,arc],m,x,y,z,r);}
 leaf(m,x,y,z,yaw,lean,h,w,bend=.3,around=6,along=5){this.rec(['Leaf',bend,around,along],m,x,y,z,[lean,yaw,0],[w,h,h*.52]);}
 tube(m,pts,rad,n=18,sides=7){this.rec(['Tube',rad,n,sides,...pts.flat()],m)}
`+sub(218,219)+sub(221,221)+`
 bake(){return this.cmd||[];}
 mount(parent,label,shadow=true){return mountParts(parent,label,this.bake(),shadow);}
 repeat(parent,label,poses,shadow=true){const o=this.mount(parent,label,shadow);o.scatter=poses.map(m=>m.elements);return o;}
}
let npath=0;
function grid(nx,ny){if(nx===7)return ['Path',npath++];if(nx===I.slices)return [ny===I.rings?'Island':'Bank'];if(nx===32)return ['Glass'];if(nx===P.slices)return ['Pond'];throw Error('grid'+nx+','+ny);}
function revolve(profile,n=32,arc=TAU,start=0){return ['Lathe',n,arc,start,...profile.flat()]}
function extrusion(k,m,points,d,z,bevel=.028){k.put(['Extrude',d,bevel,...points.flat()],m,0,0,z-d/2)}
function mountParts(parent,label,parts,shadow=true){const g=node(parent,label);g.cmd=parts;g.shadow=shadow;return g;}
function finishContact(){}
`+sub(278,284)+sub(305,450)+sub(452,452)+sub(457,1357)+sub(1359,1365)+`
PS.grass.clumps=620;
const farm=makeFarm();const people=new T.Group();makeFarmer(people,false);makeFarmer(people,true);
const creatures=new T.Group();for(const id of ['chicken','sheep','cow','dog','cat'])creatures.add(animalBody(id).root);
const crops=new T.Group();for(const [id] of PS.crops)for(let i=0;i<4;i++)crop(id,i).mount(crops,id+i);
const scene=new T.Group();const window={};const fpCam=scene;
`+sub(1646,1658)+sub(1688,1699)+sub(1722,1727)+`
mountParts(beds,'Wet',wetParts);mountParts(beds,'Trellis',trellisParts);
const pack=o=>{o.updateMatrix();return {name:o.name,cmd:o.cmd,sh:o.shadow,tr:o.matrix.elements,repeat:o.scatter,child:o.children.map(pack),visible:o.visible}};
const trees=forest.map(t=>[t.x,t.z,t.r]);for(const [key,list] of Object.entries(FARM.layout))if(!S[key]?.width)for(const [cx,cz,a,s] of list)trees.push([cx,cz,(S[key]?.radius||.169)*s+.265]);
const fences=FARM.fences.flatMap(run=>run.slice(1).map((p,i)=>[...run[i],...p]));
const roomBoxes=rooms.flatMap((r,id)=>r.solid.map(b=>[id,...b]));
JSON.stringify({trees,fences,roomBoxes,aoSpots,houseSpots,FARM,world:pack(farm),people:pack(people),animals:pack(creatures),crops:pack(crops),extra:pack(scene),splines:paths.map(({spline})=>Array.from({length:106},(_,i)=>{let p=spline.getPointAt(i/105),q=spline.getTangentAt(i/105);return [p.x,p.z,q.x,q.z]}))});`;
const ctx=vm.createContext(Object.create(null));new vm.Script(three,{filename:'local-three.js'}).runInContext(ctx,{timeout:45000});
let text=new vm.Script(prog,{filename:'v7-procedures.js'}).runInContext(ctx,{timeout:90000});if(text.includes('null,')) console.log('检查参数');fs.writeFileSync('recipe.json',text);console.log('录入完毕',text.length);
