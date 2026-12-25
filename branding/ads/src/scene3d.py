"""Blender set: a generic tablet and pen on a pale desk by a window. blender -b -P scene3d.py -- SHOT OUTDIR W H SAMPLES START END
The screen plays the filmed app frames; the pen tip follows the recorded pen track, so ink appears under it."""
import bpy,sys,json,math,os
from mathutils import Vector,Matrix,Euler
a=sys.argv[sys.argv.index('--')+1:]; SHOT,OUT=a[0],a[1]; W,H,SPP,F0,F1=map(int,a[2:7]); STEP=int(a[7]) if len(a)>7 else 1
DARK='dark' in SHOT; cfg=json.load(open('/content/shots.json'))[SHOT]
bpy.ops.wm.read_factory_settings(use_empty=True); S=bpy.context.scene
def srgb(h): 
    c=[int(h[i:i+2],16)/255 for i in(0,2,4)]; return [x/12.92 if x<=.04045 else ((x+.055)/1.055)**2.4 for x in c]+[1]
def mat(name,color,rough=.5,metal=0,**k):
    m=bpy.data.materials.new(name); m.use_nodes=True; b=m.node_tree.nodes['Principled BSDF']; b.inputs['Base Color'].default_value=srgb(color); b.inputs['Roughness'].default_value=rough; b.inputs['Metallic'].default_value=metal
    for n,v in k.items(): b.inputs[n.replace('_',' ')].default_value=v
    return m
def add(obj,m,parent=None):
    obj.data.materials.append(m)
    if parent: obj.parent=parent
    return obj
def rbox(name,sx,sy,sz,r,m,z=0,edge=.0012,parent=None):
    """rounded slab: corner radius r, soft edge"""
    import bmesh
    me=bpy.data.meshes.new(name); bm=bmesh.new(); vs=[]
    for cx,cy,s in((sx/2-r,sy/2-r,0),(-sx/2+r,sy/2-r,1),(-sx/2+r,-sy/2+r,2),(sx/2-r,-sy/2+r,3)):
        for i in range(17):
            t=(s+i/16)*math.pi/2; vs.append(bm.verts.new((cx+r*math.cos(t),cy+r*math.sin(t),0)))
    f=bm.faces.new(vs); e=bmesh.ops.extrude_face_region(bm,geom=[f]); bmesh.ops.translate(bm,verts=[v for v in e['geom'] if isinstance(v,bmesh.types.BMVert)],vec=(0,0,sz)); bmesh.ops.recalc_face_normals(bm,faces=bm.faces); bm.to_mesh(me); bm.free()
    o=bpy.data.objects.new(name,me); S.collection.objects.link(o); o.location.z=z
    if edge:
        b=o.modifiers.new('b','BEVEL'); b.width=edge; b.segments=5; b.limit_method='ANGLE'; b.angle_limit=math.radians(50)
    for p in me.polygons: p.use_smooth=True
    n=o.modifiers.new('n','WEIGHTED_NORMAL'); n.keep_sharp=False
    return add(o,m,parent)
# units: metres. Tablet 4:3 screen 0.2286 x 0.1714
SW,SH=.2286,.17145; TH=.0062
root=bpy.data.objects.new('tablet',None); S.collection.objects.link(root)
body=rbox('body',SW+.017,SH+.017,TH,.0125,mat('alu','2b2c2f' if DARK else '8f9296',.34,.9),0,.0016,root)
rbox('glass',SW+.0145,SH+.0145,.0004,.0113,mat('bezel','08090a',.12,0,Specular_IOR_Level=.5),TH-.0001,.0002,root)
CLIP=cfg.get('clip','tablet_write1' if DARK else 'tablet_write0'); clip=json.load(open(f'/content/clips/{CLIP}.json')) if os.path.exists(f'/content/clips/{CLIP}.json') else None
me=bpy.data.meshes.new('scr'); me.from_pydata([(-SW/2,-SH/2,0),(SW/2,-SH/2,0),(SW/2,SH/2,0),(-SW/2,SH/2,0)],[],[(0,1,2,3)]); uv=me.uv_layers.new(); 
for i,c in enumerate([(0,0),(1,0),(1,1),(0,1)]): uv.data[i].uv=c
scr=bpy.data.objects.new('scr',me); S.collection.objects.link(scr); scr.parent=root; scr.location.z=TH+.00036
m=bpy.data.materials.new('screen'); m.use_nodes=True; nt=m.node_tree; nt.nodes.clear()
o=nt.nodes.new('ShaderNodeOutputMaterial'); mix=nt.nodes.new('ShaderNodeAddShader'); em=nt.nodes.new('ShaderNodeEmission'); gl=nt.nodes.new('ShaderNodeBsdfGlossy'); fr=nt.nodes.new('ShaderNodeFresnel'); mx=nt.nodes.new('ShaderNodeMixShader')
fr.inputs['IOR'].default_value=1.28; gl.inputs['Roughness'].default_value=.16; gl.inputs['Color'].default_value=(.55,.55,.55,1)
tex=nt.nodes.new('ShaderNodeTexImage'); frames=f'/content/scr/{CLIP}'; first=sorted(os.listdir(frames))[0] if os.path.isdir(frames) else None
if first:
    img=bpy.data.images.load(f'{frames}/{first}'); img.source='SEQUENCE' ; tex.image=img; n=len(os.listdir(frames)); tex.image_user.frame_duration=n; tex.image_user.frame_start=1; tex.image_user.use_auto_refresh=True; tex.interpolation='Cubic'
    nt.links.new(tex.outputs['Color'],em.inputs['Color'])
em.inputs['Strength'].default_value=1.0 if not DARK else 1.15
nt.links.new(fr.outputs[0],mx.inputs[0]); nt.links.new(em.outputs[0],mx.inputs[1]); nt.links.new(gl.outputs[0],mx.inputs[2]); nt.links.new(mx.outputs[0],o.inputs[0]); me.materials.append(m)
# desk: pale oiled wood by noise, or dark
dm=bpy.data.materials.new('desk'); dm.use_nodes=True; nt=dm.node_tree; b=nt.nodes['Principled BSDF']; tc=nt.nodes.new('ShaderNodeTexCoord'); mp=nt.nodes.new('ShaderNodeMapping'); mp.inputs['Scale'].default_value=(1.4,26,1); mp.inputs['Rotation'].default_value=(0,0,math.radians(4))
no=nt.nodes.new('ShaderNodeTexNoise'); no.inputs['Scale'].default_value=5; no.inputs['Detail'].default_value=9; no.inputs['Distortion'].default_value=.7; cr=nt.nodes.new('ShaderNodeValToRGB')
lo,hi=('1c1815','2e2722') if DARK else ('cdb698','e6d6bf'); cr.color_ramp.elements[0].position=.32; cr.color_ramp.elements[1].position=.72; cr.color_ramp.elements[0].color=srgb(lo); cr.color_ramp.elements[1].color=srgb(hi)
nt.links.new(tc.outputs['Object'],mp.inputs[0]); nt.links.new(mp.outputs[0],no.inputs['Vector']); nt.links.new(no.outputs[0],cr.inputs[0]); nt.links.new(cr.outputs[0],b.inputs['Base Color']); b.inputs['Roughness'].default_value=.48
bp=nt.nodes.new('ShaderNodeBump'); bp.inputs['Strength'].default_value=.05; bp.inputs['Distance'].default_value=.001; nt.links.new(no.outputs[0],bp.inputs['Height']); nt.links.new(bp.outputs[0],b.inputs['Normal'])
bpy.ops.mesh.primitive_plane_add(size=4); add(bpy.context.object,dm)
# paper sheets and a cup, out of focus
pm=mat('paper','f6f4ee',.85); ink=mat('ink','222327',.6)
for i,(x,y,r) in enumerate([] if cfg.get('nosheets') else [(-.27,.13,.24),(-.255,.145,.17)]):
    p=rbox(f'sheet{i}',.21,.297,.0004,.002,pm,.0002+i*.0006,0); p.location.x,p.location.y,p.rotation_euler.z=x,y,r
cup=mat('cup','2f3a46' if DARK else 'f2efe9',.35,0,Coat_Weight=.4)
def lathe(name,prof,m,loc):
    import bmesh
    me=bpy.data.meshes.new(name); bm=bmesh.new(); N=72; rings=[[bm.verts.new((r*math.cos(2*math.pi*i/N),r*math.sin(2*math.pi*i/N),z)) for i in range(N)] for r,z in prof]
    for A,B in zip(rings,rings[1:]):
        for i in range(N): bm.faces.new((A[i],A[(i+1)%N],B[(i+1)%N],B[i]))
    bmesh.ops.recalc_face_normals(bm,faces=bm.faces); bm.to_mesh(me); bm.free()
    for p in me.polygons: p.use_smooth=True
    o=bpy.data.objects.new(name,me); S.collection.objects.link(o); o.location=loc; return add(o,m)
lathe('cup',[(.0001,.002),(.028,.002),(.031,.006),(.038,.05),(.041,.086),(.0405,.0875),(.0385,.086),(.0355,.05),(.029,.01),(.0001,.009)],cup,(.215,.175,0))
lathe('tea',[(.0001,.07),(.0372,.07)],mat('tea','3a1d0c',.05),(.215,.175,0))
# the pen: matte white barrel, dark grip line, amber tip (the logo's tip)
pen=bpy.data.objects.new('pen',None); S.collection.objects.link(pen)
def penpart(n,prof,m): o=lathe(n,prof,m,(0,0,0)); o.parent=pen
penpart('nib',[(.0001,0),(.00045,.0002),(.0007,.0009),(.0022,.0075),(.0024,.0085)],mat('amber','ffc21f',.35,0,Coat_Weight=.3))
penpart('cone',[(.0024,.0085),(.0040,.0185),(.0044,.0225)],mat('pw','2a2c31' if not DARK else 'f1f0ec',.36,0,Coat_Weight=.25))
penpart('ring',[(.0044,.0225),(.00445,.0227),(.00445,.0233),(.0044,.0235)],mat('ring','4285f4',.3,.3))
penpart('barrel',[(.0044,.0235),(.0045,.03),(.0045,.150),(.0043,.1525),(.0036,.154),(.0001,.1546)],bpy.data.materials['pw'])
tilt=Euler((math.radians(-34),math.radians(33),0),'XYZ')   # leans away to the right and back
pen.rotation_mode='XYZ'; pen.rotation_euler=tilt; pen.parent=root
PX,PY=clip['w']/clip['dpr'],clip['h']/clip['dpr']
def world(px,py): return Vector(((px/PX-.5)*SW,(.5-py/PY)*SH,TH+.0004))
OFF=int(json.load(open('/content/shots.json'))[SHOT].get('first',0)); cfg=json.load(open('/content/shots.json'))[SHOT]
last=None; tr=clip['track']
P=[]
for r in tr:
    down=r[0] is not None and r[2]>0
    if r[0] is not None: last=(r[0],r[1])
    P.append((world(*last) if last else None,down,r[0] is not None))
firstp=next(p[0] for p in P if p[0]); 
path=[]
for i,(p,down,on) in enumerate(P):
    q=(p or firstp).copy(); lift=0 if down else (.0035 if on else .012)
    path.append((q,lift))
import statistics
for i in range(len(path)):
    q,l=path[i]; w=path[max(0,i-1):i+2]; lifts=[x[1] for x in path[max(0,i-2):i+3]]
    z=l if path[i][1]==0 else sum(lifts)/len(lifts)
    pen.location=q+Vector((z*.4,z*.2,z)); f=i-OFF+1; pen.keyframe_insert('location',frame=f)
    sway=math.sin(i*.09)*.012; pen.rotation_euler=Euler((tilt.x+sway,tilt.y+math.cos(i*.07)*.012+(q.x/SW)*-.10,0)); pen.keyframe_insert('rotation_euler',frame=f)
if cfg.get('pen')=='rest':
    pen.animation_data_clear(); pen.parent=None; pen.location=(.158,-.055,.0046); pen.rotation_euler=Euler((math.radians(-90),0,math.radians(8)))
if first: tex.image_user.frame_offset=OFF
# light: a big soft window from the left, gobo bars for shape, faint fill
def area(name,loc,size,power,color,target=(0,0,0)):
    L=bpy.data.lights.new(name,'AREA'); L.shape='RECTANGLE'; L.size,L.size_y=size; L.energy=power; L.color=srgb(color)[:3]; o=bpy.data.objects.new(name,L); S.collection.objects.link(o); o.location=loc; o.rotation_euler=(Vector(target)-Vector(loc)).to_track_quat('-Z','Y').to_euler(); return o
if DARK:
    area('lamp',(-.55,.5,.55),(.18,.18),3.2,'ffb066'); area('moon',(.9,.6,.9),(.8,.8),2.4,'6f8fd0')
else:
    area('window',(-1.1,.75,.95),(.9,1.1),9,'fff1de'); area('fill',(1.2,-.5,1.3),(1.6,1.6),3,'dfe9ff')
    L=bpy.data.lights.new('sun','SUN'); L.energy=2.1; L.angle=math.radians(1.6); L.color=srgb('ffeacf')[:3]; o=bpy.data.objects.new('sun',L); S.collection.objects.link(o); d=Vector((.78,-.42,-.62)); o.rotation_euler=d.to_track_quat('-Z','Y').to_euler()
    # a window frame between the sun and the desk (never seen, only its shadow): panes of light over the table
    bm_=mat('bar','ffffff',.9); n=d.normalized(); u=n.cross(Vector((0,0,1))).normalized(); v=u.cross(n).normalized(); base=Vector((.03,.05,0))-n*.9
    def bar(cu,cv,su,sv):
        bpy.ops.mesh.primitive_cube_add(size=1); q=bpy.context.object; q.matrix_world=Matrix.Translation(base+u*cu+v*cv)@Matrix((u,v,n)).transposed().to_4x4()@Matrix.Diagonal((su,sv,.01,1)); add(q,bm_); q.visible_camera=q.visible_glossy=False
    for x in(-.30,.02,.34): bar(x,0,.028,1.2)
    for y in(-.21,.12): bar(0,y,1.2,.022)
    bar(-1.0,0,1.0,3); bar(1.05,0,1.0,3); bar(0,.98,3,1.1); bar(0,-1.05,3,1.1)
wd=bpy.data.worlds.new('w'); S.world=wd; wd.use_nodes=True; wd.node_tree.nodes['Background'].inputs[0].default_value=srgb('0d1220' if DARK else 'eef2f7'); wd.node_tree.nodes['Background'].inputs[1].default_value=.25 if DARK else .38
# camera: keys in cfg: [frame, x,y,z, tx,ty,tz, lens], focus on the pen tip or the target
cam=bpy.data.cameras.new('c'); co=bpy.data.objects.new('c',cam); S.collection.objects.link(co); S.camera=co; cam.sensor_width=36; cam.dof.use_dof=True; cam.dof.aperture_fstop=cfg.get('f',2.8); cam.clip_start=.005
K=cfg['cam']
def ease(t): return t*t*(3-2*t)
def at(f):
    if f<=K[0][0]: return K[0][1:]
    for A,B in zip(K,K[1:]):
        if f<=B[0]:
            t=ease((f-A[0])/(B[0]-A[0])); return [u+(v-u)*t for u,v in zip(A[1:],B[1:])]
    return K[-1][1:]
for f in range(1,F1+2):
    k=at(f); loc,t=Vector(k[:3]),Vector(k[3:6])
    if cfg.get('follow'):
        i=min(len(path)-1,max(0,f-1+OFF)); w=path[max(0,i-20):i+21]; c=sum((x[0] for x in w),Vector())/len(w); d=Vector((c.x,c.y,0))*cfg['follow']; loc=loc+d; t=t+d
    co.location=loc; co.rotation_euler=(t-loc).to_track_quat('-Z','Y').to_euler(); cam.lens=k[6]
    i=min(len(path)-1,max(0,f-1+OFF)); foc=path[i][0] if cfg.get('focus','pen')=='pen' else t; cam.dof.focus_distance=max(.03,(foc-loc).dot((t-loc).normalized()))
    for o_,pth in((co,'location'),(co,'rotation_euler'),(cam,'lens')): o_.keyframe_insert(pth,frame=f)
    cam.dof.keyframe_insert('focus_distance',frame=f)
R=S.render; R.engine='CYCLES'; C=S.cycles; C.samples=SPP; C.use_adaptive_sampling=True; C.adaptive_threshold=.02; C.use_denoising=True; C.max_bounces=6; C.caustics_reflective=C.caustics_refractive=False
pr=bpy.context.preferences.addons['cycles'].preferences
for ty in('OPTIX','CUDA'):
    try:
        pr.compute_device_type=ty; pr.get_devices(); 
        for d in pr.devices: d.use=d.type==ty
        if any(d.type==ty for d in pr.devices): C.device='GPU'; C.denoiser='OPENIMAGEDENOISE'; C.denoising_use_gpu=True; print('DEVICE',ty); break
    except Exception as e: print(ty,e)
R.use_persistent_data=bool(os.environ.get("PERSIST")); R.use_motion_blur=not cfg.get('still'); R.motion_blur_shutter=.35
R.resolution_x,R.resolution_y,R.resolution_percentage=W,H,100; R.fps=30; S.view_settings.view_transform='AgX' if cfg.get('agx') else 'Standard'; R.image_settings.file_format='PNG'; S.frame_start,S.frame_end,S.frame_step=F0,F1,STEP; os.makedirs(OUT,exist_ok=True); R.filepath=OUT+'/'
bpy.ops.render.render(animation=True)
