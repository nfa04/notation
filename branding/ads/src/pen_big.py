"""Renders the pen alone, transparent, seen from above: work/pen.png + its tip position. blender -b -P pen_sprite.py"""
import bpy,math,sys
sys.argv=['x','--','x','x','1','1','1','1','1']
src=open('/content/scene3d.py').read(); import re
bpy.ops.wm.read_factory_settings(use_empty=True); S=bpy.context.scene
from mathutils import Vector,Euler
def srgb(h): 
    c=[int(h[i:i+2],16)/255 for i in(0,2,4)]; return [x/12.92 if x<=.04045 else ((x+.055)/1.055)**2.4 for x in c]+[1]
def mat(name,color,rough=.5,metal=0,**k):
    m=bpy.data.materials.new(name); m.use_nodes=True; b=m.node_tree.nodes['Principled BSDF']; b.inputs['Base Color'].default_value=srgb(color); b.inputs['Roughness'].default_value=rough; b.inputs['Metallic'].default_value=metal
    for n,v in k.items(): b.inputs[n.replace('_',' ')].default_value=v
    return m
def add(obj,m): obj.data.materials.append(m); return obj
exec(src[src.index('def lathe('):src.index("lathe('cup'")])
pen=bpy.data.objects.new('pen',None); S.collection.objects.link(pen); DARK=False
exec(src[src.index('def penpart('):src.index("tilt=Euler")])
pen.rotation_euler=Euler((math.radians(-34),math.radians(33),0)); pen.location=(0,0,.0006)
bpy.ops.mesh.primitive_plane_add(size=1); pl=bpy.context.object; pl.is_shadow_catcher=True
def area(loc,size,p,c):
    L=bpy.data.lights.new('a','AREA'); L.size=size; L.energy=p; L.color=srgb(c)[:3]; o=bpy.data.objects.new('a',L); S.collection.objects.link(o); o.location=loc; o.rotation_euler=(-Vector(loc)).to_track_quat('-Z','Y').to_euler()
area((-.5,.45,.8),.35,9,'fff3e2'); area((.6,-.3,.7),.8,3,'dfe9ff')
w=bpy.data.worlds.new('w'); S.world=w; w.use_nodes=True; w.node_tree.nodes['Background'].inputs[1].default_value=.45; w.node_tree.nodes['Background'].inputs[0].default_value=(1,1,1,1)
c=bpy.data.cameras.new('c'); c.type='ORTHO'; c.ortho_scale=.14; o=bpy.data.objects.new('c',c); S.collection.objects.link(o); S.camera=o; o.location=(.05,.05,.6); c.clip_end=2
R=S.render; R.engine='CYCLES'; S.cycles.samples=160; S.cycles.use_denoising=True; R.film_transparent=True; R.resolution_x=R.resolution_y=4200; S.view_settings.view_transform='Standard'; R.image_settings.color_mode='RGBA'; R.filepath='/content/pen_big.png'
pr=bpy.context.preferences.addons['cycles'].preferences
for ty in('OPTIX','CUDA'):
    try:
        pr.compute_device_type=ty; pr.get_devices(); on=[d for d in pr.devices if d.type==ty]
        for d in pr.devices: d.use=d.type==ty
        if on: S.cycles.device='GPU'; print('DEVICE',ty); break
    except Exception as e: print(e)
bpy.ops.render.render(write_still=True)
# tip in pixels: the origin; (x,y)=(0,0) with the camera's centre at .05,.05
print('TIP',(0-.05)/.14*1400+700, 700-(0-.05)/.14*1400)
