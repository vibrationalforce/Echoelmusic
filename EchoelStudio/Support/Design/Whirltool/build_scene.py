"""Rebuild the editable local Manipool8 / Whirltool material and lighting proof. No assets, network or add-ons."""
import argparse
from math import cos, sin, tau
from pathlib import Path
import sys

import bpy
from mathutils import Vector


def material(name, color, metallic=0, roughness=.44):
    mat = bpy.data.materials.new(name)
    mat.diffuse_color = (*color, 1)
    mat.use_nodes = True
    shader = mat.node_tree.nodes.get("Principled BSDF")
    shader.inputs["Base Color"].default_value = (*color, 1)
    shader.inputs["Metallic"].default_value = metallic
    shader.inputs["Roughness"].default_value = roughness
    return mat


def finish(obj, name, mat, bevel=0):
    obj.name = name
    obj.data.materials.append(mat)
    if bevel:
        edge = obj.modifiers.new("Machined edge", "BEVEL")
        edge.width, edge.segments = bevel, 3
        obj.modifiers.new("Face normals", "WEIGHTED_NORMAL")
    return obj


def box(name, xyz, dimensions, mat, bevel=.05):
    bpy.ops.mesh.primitive_cube_add(size=1, location=xyz)
    obj = bpy.context.object
    obj.dimensions = dimensions
    bpy.ops.object.transform_apply(location=False, rotation=False, scale=True)
    return finish(obj, name, mat, bevel)


def cylinder(name, x, y, z, radius, depth, mat):
    bpy.ops.mesh.primitive_cylinder_add(vertices=96, radius=radius, depth=depth, location=(x, y, z))
    return finish(bpy.context.object, name, mat, min(.025, depth / 3))


def ring(name, x, y, z, inner, outer, depth, mat, start=0, span=tau):
    n = 96 if span >= tau else 22
    vertices, faces = [], []
    closed = span >= tau
    for i in range(n if closed else n + 1):
        angle = start + span * i / n
        for radius, plane in ((inner, z), (outer, z), (inner, z + depth), (outer, z + depth)):
            vertices.append((radius * cos(angle), radius * sin(angle), plane))
    for i in range(n):
        a = i * 4
        b = ((i + 1) % n if closed else i + 1) * 4
        faces.extend(((a,b,b+1,a+1), (a+2,a+3,b+3,b+2),
                      (a,a+2,b+2,b), (a+1,b+1,b+3,a+3)))
    if not closed:
        faces.extend(((0,1,3,2), (n*4,n*4+2,n*4+3,n*4+1)))
    mesh = bpy.data.meshes.new(name)
    mesh.from_pydata(vertices, [], faces)
    mesh.update()
    obj = bpy.data.objects.new(name, mesh)
    bpy.context.collection.objects.link(obj)
    obj.location = (x, y, 0)
    return finish(obj, name, mat, .012)


def label(name, x, y, z, size, mat):
    curve = bpy.data.curves.new(name, "FONT")
    curve.body, curve.align_x, curve.align_y, curve.size = name, "CENTER", "CENTER", size
    obj = bpy.data.objects.new(name, curve)
    bpy.context.collection.objects.link(obj)
    obj.location = (x, y, z)
    obj.data.materials.append(mat)
    return obj


def point_at(obj, target=(0, 0, 0)):
    obj.rotation_euler = (Vector(target) - obj.location).to_track_quat("-Z", "Y").to_euler()


def build():
    bpy.ops.wm.read_factory_settings(use_empty=True)
    scene = bpy.context.scene
    case = material("Ink blue, powder-coated", (.028, .064, .095), .52)
    alloy = material("Cool satin aluminium", (.56, .68, .73), .80, .30)
    edge = material("Carbon black", (.022, .027, .032), .22)
    ink = material("Ivory screen print", (.86, .88, .81))
    pointer = material("Copper enamel", (.86, .32, .12), .36)
    recess = material("Recessed dial face", (.048, .11, .13), .38)
    box("Chassis", (0,0,-.08), (12,7,.40), case, .14)
    box("Bezel", (0,0,-.29), (12.18,7.18,.18), edge, .06)
    label("M A N I P O O L 8", 0, 3.04, .13, .32, ink)
    label("W H I R L T O O L   /   M O T I O N   F I L T E R", 0, 2.64, .134, .17, ink)
    y = .37
    cylinder("Recessed reader well", 0,y,.19,1.9,.13,edge)
    cylinder("Radial reader plate", 0,y,.25,1.68,.105,recess)
    ring("Machined reader surround", 0,y,.245,1.70,1.91,.132,alloy)
    ring("Recessed concentric track", 0,y,.33,1.17,1.21,.028,alloy)
    for k in range(32):
        angle = k*tau/32
        mark = box(f"Engraved scale mark {k+1:02d}", (1.45*cos(angle),y+1.45*sin(angle),.309),
                   (.035,.14 if k%4 == 0 else .075,.016), ink, .002)
        mark.rotation_euler.z = angle - tau/4
    angle = 2.28
    for inner, outer, mat, name in ((.66,1.24,pointer,"Reader pointer"),(.31,.43,edge,"Hub inset")):
        ring(name,0,y,.346,inner,outer,.042,mat,angle-.055,.11)
    cylinder("Reader centre",0,y,.37,.31,.095,alloy)
    label("CUTOFF",0,y-.82,.322,.20,ink)
    label("DESIGN PROOF",0,y-1.11,.322,.105,ink)
    for name, x, yy in (
        ("CUTOFF", -4.13, 1.29), ("RESONANCE", -4.13,-.39),
        ("CURVE DEPTH",4.13,1.29), ("MIX",4.13,-.39),
    ):
        cylinder(f"{name} shadow collar", x,yy,.18,.59,.13,edge)
        cylinder(f"{name} machined cap", x,yy,.36,.48,.32,alloy)
        box(f"{name} pointer", (x,yy+.29,.53), (.045,.17,.025), pointer, .01)
        label(name,x,yy-.77,.13,.20,ink)
    for name, x in (("FILTER",-2.65),("CURVE",0),("CYCLE",2.65)):
        box(f"{name} selector", (x,-2.62,.21), (2.12,.51,.19), recess)
        label(name,x,-2.62,.31,.18,ink)
    for x in (-5.68,5.68):
        for y in (-3.15,3.15):
            cylinder("Fastener",x,y,.15,.11,.08,alloy)
            box("Fastener slot", (x,y,.193), (.15,.025,.008), edge, .003)
    bpy.ops.object.camera_add(location=(0,-4.5,23))
    camera = bpy.context.object
    camera.name = "Front panel orthographic"
    point_at(camera)
    camera.data.type = "ORTHO"
    camera.data.ortho_scale = 13.5
    scene.camera = camera
    for name, location, energy, size, color in (
        ("Key / warm", (-5,4,8), 1150, 5, (1,.86,.72)),
        ("Fill / cool", (6,-3,6), 680, 4, (.68,.83,1)),
        ("Rim / neutral", (0,5,4), 390, 3, (1,1,1)),
    ):
        bpy.ops.object.light_add(type="AREA", location=location)
        light = bpy.context.object
        light.name = name
        light.data.energy, light.data.shape, light.data.size, light.data.color = energy, "DISK", size, color
        point_at(light)
    scene.world = bpy.data.worlds.new("Neutral studio")
    scene.world.use_nodes = True
    scene.world.node_tree.nodes["Background"].inputs[0].default_value = (.085,.10,.12,1)
    scene.world.node_tree.nodes["Background"].inputs[1].default_value = .35
    scene.render.engine = "CYCLES"
    scene.cycles.device = "CPU"
    scene.cycles.samples = 16
    scene.cycles.use_denoising = False
    scene.render.resolution_x, scene.render.resolution_y, scene.render.resolution_percentage = 1440, 900, 100
    scene.render.image_settings.file_format = "PNG"
    scene["purpose"] = "Editable local industrial design proof. The cutoff marker is fixed geometry; the app reads the live cutoff separately."
    scene["sources"] = "Original geometry and materials from this file; no imported assets."
    return scene


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--blend", type=Path, required=True)
    parser.add_argument("--qa-preview", type=Path)
    options = parser.parse_args(sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else [])
    scene = build()
    output = options.blend.resolve()
    output.parent.mkdir(parents=True, exist_ok=True)
    bpy.ops.wm.save_as_mainfile(filepath=str(output))
    if options.qa_preview:
        scene.render.filepath = str(options.qa_preview.resolve())
        scene.render.resolution_percentage = 60
        bpy.ops.render.render(write_still=True)


if __name__ == "__main__":
    main()
