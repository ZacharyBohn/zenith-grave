"""Build the stylized faceted low-poly Explorer player character in Blender.

Exports:
  - assets/models/player_explorer.glb (12-part joint-split articulated rig:
      body -> head, arm0 -> forearm0, arm1 -> forearm1
      leg0 -> shin0 -> foot0
      leg1 -> shin1 -> foot1
    pre-mirrored in local X for flutter_scene's MirroredCamera, with optional
    baked animation clips from extracted pose JSONs)
  - Optional 3-angle turntable preview PNG (--preview <path>)
  - Optional orthographic side-profile PNGs (--side-profile, --side-profile-75)
  - Optional animated walk preview frames directory (--anim-json + --anim-frames-dir)

Run headlessly:
  /Applications/Blender.app/Contents/MacOS/Blender --background --python \
      tool/blender/build_player.py -- \
      --out assets/models/player_explorer.glb \
      --anim-json assets/animations/player_walk.json \
      --anim-frames-dir /tmp/walk_frames
"""

import json
import math
import os
import sys

import bmesh
import bpy
from mathutils import Euler, Matrix, Vector


def parse_args():
    argv = sys.argv
    if "--" in argv:
        argv = argv[argv.index("--") + 1 :]
    else:
        argv = []
    args = {
        "out_glb": "assets/models/player_explorer.glb",
        "preview_png": None,
        "side_png": None,
        "side75_png": None,
        "anim_json": None,
        "anim_frames_dir": None,
        "roll_keyframes_dir": None,
    }
    i = 0
    while i < len(argv):
        if argv[i] == "--out" and i + 1 < len(argv):
            args["out_glb"] = argv[i + 1]
            i += 2
        elif argv[i] == "--preview" and i + 1 < len(argv):
            args["preview_png"] = argv[i + 1]
            i += 2
        elif argv[i] == "--side-profile" and i + 1 < len(argv):
            args["side_png"] = argv[i + 1]
            i += 2
        elif argv[i] == "--side-profile-75" and i + 1 < len(argv):
            args["side75_png"] = argv[i + 1]
            i += 2
        elif argv[i] == "--anim-json" and i + 1 < len(argv):
            args["anim_json"] = argv[i + 1]
            i += 2
        elif argv[i] == "--anim-frames-dir" and i + 1 < len(argv):
            args["anim_frames_dir"] = argv[i + 1]
            i += 2
        elif argv[i] == "--render-roll-keyframes" and i + 1 < len(argv):
            args["roll_keyframes_dir"] = argv[i + 1]
            i += 2
        else:
            i += 1
    return args


def clear_scene():
    bpy.ops.wm.read_factory_settings(use_empty=True)


def srgb_to_linear(c):
    return ((c + 0.055) / 1.055) ** 2.4 if c > 0.04045 else c / 12.92


def make_material(name, rgb, roughness=0.72, metallic=0.0, emission=None, emission_strength=0.0):
    mat = bpy.data.materials.new(name=name)
    mat.use_nodes = True
    nt = mat.node_tree
    bsdf = nt.nodes.get("Principled BSDF")
    if bsdf is None:
        bsdf = nt.nodes.new("ShaderNodeBsdfPrincipled")
    lin = (srgb_to_linear(rgb[0]), srgb_to_linear(rgb[1]), srgb_to_linear(rgb[2]), 1.0)
    bsdf.inputs["Base Color"].default_value = lin
    bsdf.inputs["Roughness"].default_value = roughness
    bsdf.inputs["Metallic"].default_value = metallic
    if emission is not None and emission_strength > 0.0:
        elin = (srgb_to_linear(emission[0]), srgb_to_linear(emission[1]), srgb_to_linear(emission[2]), 1.0)
        if "Emission Color" in bsdf.inputs:
            bsdf.inputs["Emission Color"].default_value = elin
        if "Emission Strength" in bsdf.inputs:
            bsdf.inputs["Emission Strength"].default_value = emission_strength
    return mat


def build_palette():
    return {
        "skin": make_material("Skin", (0.87, 0.68, 0.55), roughness=0.74),
        "skin_shade": make_material("SkinShade", (0.76, 0.57, 0.45), roughness=0.76),
        "hair": make_material("Hair", (0.28, 0.17, 0.10), roughness=0.78),
        "hair_dark": make_material("HairDark", (0.20, 0.12, 0.07), roughness=0.80),
        "tunic_blue": make_material("TunicBlue", (0.24, 0.39, 0.50), roughness=0.76),
        "tunic_blue_dark": make_material("TunicBlueDark", (0.18, 0.30, 0.40), roughness=0.78),
        "tunic_orange": make_material("TunicOrange", (0.72, 0.39, 0.25), roughness=0.75),
        "tunic_trim": make_material("TunicTrim", (0.78, 0.70, 0.56), roughness=0.75),
        "scarf": make_material("Scarf", (0.64, 0.54, 0.44), roughness=0.82),
        "leather": make_material("Leather", (0.38, 0.24, 0.15), roughness=0.62),
        "leather_dark": make_material("LeatherDark", (0.23, 0.15, 0.10), roughness=0.66),
        "pants": make_material("Pants", (0.29, 0.26, 0.21), roughness=0.80),
        "steel": make_material("Steel", (0.60, 0.64, 0.69), roughness=0.38, metallic=0.65),
        "gold": make_material("Gold", (0.82, 0.64, 0.28), roughness=0.34, metallic=0.78),
        "pack_tan": make_material("PackTan", (0.60, 0.47, 0.34), roughness=0.80),
        "pack_flap": make_material("PackFlap", (0.50, 0.38, 0.27), roughness=0.80),
        "core_cyan": make_material(
            "CoreCyan",
            (0.28, 0.94, 1.00),
            roughness=0.20,
            metallic=0.10,
            emission=(0.25, 0.92, 1.00),
            emission_strength=2.2,
        ),
        "eye_white": make_material("EyeWhite", (0.95, 0.94, 0.91), roughness=0.35),
        "eye_dark": make_material("EyeDark", (0.09, 0.07, 0.06), roughness=0.30),
    }


class PartBuilder:
    """Helper accumulating multi-material faceted low-poly geometry for one rig part."""

    def __init__(self, name, pivot, palette, parent=None):
        self.name = name
        self.pivot = Vector(pivot)
        self.palette = palette
        self.parent = parent
        self.mat_order = []
        self.mat_index = {}
        self.bm = bmesh.new()

    def mat(self, key):
        idx = self.mat_index.get(key)
        if idx is None:
            idx = len(self.mat_order)
            self.mat_order.append(self.palette[key])
            self.mat_index[key] = idx
        return idx

    def _tag_faces(self, faces, mat_key):
        mi = self.mat(mat_key)
        for f in faces:
            if f.is_valid:
                f.material_index = mi
                f.smooth = False

    def loft(
        self,
        rings,
        sides=8,
        mat_key="skin",
        cap_bottom=True,
        cap_top=True,
        phase=0.0,
        squircle=0.0,
        ring_mats=None,
    ):
        created_rings = []
        for z, cx, cy, rx, ry in rings:
            ring_verts = []
            for k in range(sides):
                ang = phase + (2.0 * math.pi * k) / sides
                ca, sa = math.cos(ang), math.sin(ang)
                if squircle > 0.0:
                    p = 1.0 - 0.55 * squircle
                    sx = math.copysign(abs(ca) ** p, ca)
                    sy = math.copysign(abs(sa) ** p, sa)
                else:
                    sx, sy = ca, sa
                ring_verts.append(self.bm.verts.new((cx + rx * sx, cy + ry * sy, z)))
            created_rings.append(ring_verts)

        all_faces = []
        for r in range(len(created_rings) - 1):
            r0 = created_rings[r]
            r1 = created_rings[r + 1]
            span_key = ring_mats[r] if ring_mats is not None else mat_key
            span_faces = []
            for k in range(sides):
                kn = (k + 1) % sides
                try:
                    f = self.bm.faces.new((r0[k], r0[kn], r1[kn], r1[k]))
                    span_faces.append(f)
                except ValueError:
                    pass
            self._tag_faces(span_faces, span_key)
            all_faces.extend(span_faces)

        if cap_bottom and len(created_rings[0]) >= 3:
            try:
                f = self.bm.faces.new(list(reversed(created_rings[0])))
                self._tag_faces([f], ring_mats[0] if ring_mats else mat_key)
                all_faces.append(f)
            except ValueError:
                pass
        if cap_top and len(created_rings[-1]) >= 3:
            try:
                f = self.bm.faces.new(created_rings[-1])
                self._tag_faces([f], ring_mats[-1] if ring_mats else mat_key)
                all_faces.append(f)
            except ValueError:
                pass
        return all_faces

    def box(self, center, size, mat_key, rot=(0.0, 0.0, 0.0), bevel=0.0):
        before = set(self.bm.faces)
        mat_xform = (
            Matrix.Translation(Vector(center))
            @ Euler(rot, "XYZ").to_matrix().to_4x4()
            @ Matrix.Diagonal((size[0], size[1], size[2], 1.0))
        )
        res = bmesh.ops.create_cube(self.bm, size=1.0, matrix=mat_xform)
        verts = res["verts"]
        faces = list({f for v in verts for f in v.link_faces})
        self._tag_faces(faces, mat_key)
        if bevel > 0.0:
            edges = list({e for f in faces for e in f.edges})
            bmesh.ops.bevel(
                self.bm,
                geom=edges,
                offset=bevel,
                offset_type="OFFSET",
                segments=1,
                affect="EDGES",
                clamp_overlap=True,
            )
        new_faces = [f for f in self.bm.faces if f not in before]
        self._tag_faces(new_faces, mat_key)
        return new_faces

    def cone_spike(self, base_pos, tip_pos, rx, ry, mat_key, sides=4, twist=0.0):
        b = Vector(base_pos)
        t = Vector(tip_pos)
        axis = t - b
        length = axis.length
        if length < 1e-5:
            return []
        z_dir = axis.normalized()
        up_ref = Vector((0.0, 0.0, 1.0)) if abs(z_dir.z) < 0.92 else Vector((0.0, 1.0, 0.0))
        x_dir = up_ref.cross(z_dir).normalized()
        y_dir = z_dir.cross(x_dir).normalized()

        base_verts = []
        mid_verts = []
        for k in range(sides):
            ang = twist + (2.0 * math.pi * k) / sides
            ca, sa = math.cos(ang), math.sin(ang)
            off = x_dir * (rx * ca) + y_dir * (ry * sa)
            base_verts.append(self.bm.verts.new(b + off * 0.88))
            mid_verts.append(self.bm.verts.new(b + z_dir * (length * 0.38) + off * 0.72))
        tip_v = self.bm.verts.new(t)

        faces = []
        for k in range(sides):
            kn = (k + 1) % sides
            faces.append(self.bm.faces.new((base_verts[k], base_verts[kn], mid_verts[kn], mid_verts[k])))
            faces.append(self.bm.faces.new((mid_verts[k], mid_verts[kn], tip_v)))
        faces.append(self.bm.faces.new(list(reversed(base_verts))))
        self._tag_faces(faces, mat_key)
        return faces

    def icosphere(self, center, scale, mat_key, subdivisions=1, rot=(0.0, 0.0, 0.0)):
        mat_xform = (
            Matrix.Translation(Vector(center))
            @ Euler(rot, "XYZ").to_matrix().to_4x4()
            @ Matrix.Diagonal((scale[0], scale[1], scale[2], 1.0))
        )
        res = bmesh.ops.create_icosphere(self.bm, subdivisions=subdivisions, radius=1.0, matrix=mat_xform)
        verts = res["verts"]
        faces = list({f for v in verts for f in v.link_faces})
        self._tag_faces(faces, mat_key)
        return faces

    def finalize(self):
        bmesh.ops.recalc_face_normals(self.bm, faces=self.bm.faces)
        bmesh.ops.triangulate(self.bm, faces=self.bm.faces)
        for f in self.bm.faces:
            f.smooth = False
        mesh = bpy.data.meshes.new(f"{self.name}_mesh")
        self.bm.to_mesh(mesh)
        self.bm.free()
        for m in self.mat_order:
            mesh.materials.append(m)
        obj = bpy.data.objects.new(self.name, mesh)
        if self.parent is not None:
            obj.parent = self.parent
        obj.location = self.pivot
        bpy.context.scene.collection.objects.link(obj)
        return obj


def build_body(palette):
    # Pivot at hips (0, 0, 0.66); torso rises to z = 0.66 (world 1.32).
    p = PartBuilder("body", (0.0, 0.0, 0.66), palette)

    # Main athletic slate-blue tunic torso
    p.loft(
        [
            (-0.16, 0.0, -0.004, 0.232, 0.146),
            (-0.04, 0.0, -0.002, 0.204, 0.130),
            (0.08, 0.0, 0.000, 0.164, 0.112),
            (0.28, 0.0, 0.004, 0.188, 0.126),
            (0.49, 0.0, 0.005, 0.224, 0.136),
            (0.61, 0.0, 0.002, 0.206, 0.122),
            (0.67, 0.0, 0.000, 0.118, 0.096),
        ],
        sides=8,
        mat_key="tunic_blue",
        phase=math.pi / 8.0,
        squircle=0.45,
        ring_mats=[
            "tunic_blue_dark",
            "tunic_blue",
            "tunic_blue",
            "tunic_blue",
            "tunic_blue",
            "tunic_blue_dark",
        ],
    )

    # Signature terracotta-orange front tabard panel + cream edge piping
    p.box((0.0, 0.114, 0.34), (0.145, 0.036, 0.54), "tunic_orange", rot=(-0.03, 0.0, 0.0), bevel=0.007)
    p.box((0.0, 0.126, -0.045), (0.150, 0.034, 0.22), "tunic_orange", rot=(0.08, 0.0, 0.0), bevel=0.007)
    for side in (-1.0, 1.0):
        p.box((side * 0.078, 0.118, 0.34), (0.018, 0.034, 0.54), "tunic_trim", rot=(-0.03, 0.0, 0.0), bevel=0.003)
        p.box((side * 0.082, 0.130, -0.045), (0.018, 0.032, 0.22), "tunic_trim", rot=(0.08, 0.0, 0.0), bevel=0.003)
    p.loft(
        [
            (-0.165, 0.0, -0.004, 0.236, 0.150),
            (-0.140, 0.0, -0.004, 0.230, 0.145),
        ],
        sides=8,
        mat_key="tunic_trim",
        phase=math.pi / 8.0,
        squircle=0.45,
    )

    # Leather waist belt + brass buckle + dual hip pouches
    p.loft(
        [
            (0.025, 0.0, 0.0, 0.178, 0.125),
            (0.065, 0.0, 0.0, 0.176, 0.124),
            (0.105, 0.0, 0.0, 0.174, 0.122),
        ],
        sides=8,
        mat_key="leather",
        phase=math.pi / 8.0,
        squircle=0.45,
    )
    p.box((0.0, 0.130, 0.065), (0.078, 0.024, 0.066), "gold", bevel=0.006)
    p.box((0.0, 0.136, 0.065), (0.040, 0.018, 0.034), "leather_dark", bevel=0.003)

    for side in (-1.0, 1.0):
        p.box(
            (side * 0.195, 0.028, 0.025),
            (0.058, 0.088, 0.095),
            "leather",
            rot=(0.0, side * 0.14, side * -0.12),
            bevel=0.009,
        )
        p.box(
            (side * 0.205, 0.030, 0.058),
            (0.056, 0.092, 0.036),
            "leather_dark",
            rot=(0.0, side * 0.14, side * -0.12),
            bevel=0.006,
        )
        p.box((side * 0.222, 0.030, 0.038), (0.014, 0.022, 0.020), "gold", bevel=0.002)

    # Diagonal leather bandolier cross-strap across chest + brass buckle
    p.box((0.0, 0.128, 0.365), (0.052, 0.022, 0.56), "leather", rot=(0.0, 0.54, 0.0), bevel=0.005)
    p.box((-0.042, 0.138, 0.435), (0.044, 0.020, 0.052), "gold", rot=(0.0, 0.54, 0.0), bevel=0.005)

    # Backpack shoulder straps
    for side in (-1.0, 1.0):
        p.box((side * 0.132, 0.00, 0.618), (0.044, 0.235, 0.032), "leather", bevel=0.005)
        p.box((side * 0.132, 0.120, 0.435), (0.044, 0.026, 0.36), "leather", rot=(-0.04, 0.0, 0.0), bevel=0.005)

    # Layered faceted steel shoulder pauldrons
    for side in (-1.0, 1.0):
        p.box((side * 0.238, 0.0, 0.585), (0.095, 0.165, 0.095), "steel", rot=(0.0, side * -0.35, 0.0), bevel=0.014)
        p.box((side * 0.258, 0.0, 0.528), (0.075, 0.148, 0.056), "steel", rot=(0.0, side * -0.42, 0.0), bevel=0.010)

    # Compact explorer backpack + glowing cyan crystalline energy core
    p.box((0.0, -0.205, 0.39), (0.29, 0.165, 0.34), "pack_tan", rot=(0.05, 0.0, 0.0), bevel=0.024)
    p.box((0.0, -0.222, 0.505), (0.30, 0.175, 0.135), "pack_flap", rot=(0.12, 0.0, 0.0), bevel=0.020)
    for side in (-1.0, 1.0):
        p.box((side * 0.078, -0.285, 0.315), (0.105, 0.068, 0.135), "pack_flap", bevel=0.012)
        p.box((side * 0.078, -0.295, 0.445), (0.036, 0.042, 0.21), "leather", bevel=0.005)
        p.box((side * 0.078, -0.312, 0.425), (0.032, 0.018, 0.032), "gold", bevel=0.004)
        p.box((side * 0.158, -0.215, 0.34), (0.038, 0.095, 0.125), "pack_flap", bevel=0.010)
    p.box((0.0, -0.296, 0.445), (0.074, 0.032, 0.074), "steel", rot=(0.0, math.pi / 4.0, 0.0), bevel=0.006)
    p.cone_spike((0.0, -0.304, 0.468), (0.0, -0.316, 0.415), 0.032, 0.018, "core_cyan", sides=3, twist=math.pi / 6.0)

    return p.finalize()


def build_head(body_obj, palette):
    # Child of `body`: local pivot (0, 0, 0.66) -> world (0, 0, 1.32)
    p = PartBuilder("head", (0.0, 0.0, 0.66), palette, parent=body_obj)

    p.loft(
        [
            (-0.02, 0.0, 0.0, 0.058, 0.056),
            (0.05, 0.0, 0.005, 0.054, 0.052),
            (0.10, 0.0, 0.008, 0.058, 0.055),
        ],
        sides=8,
        mat_key="skin_shade",
        phase=math.pi / 8.0,
    )

    # Wrapped explorer neck scarf collar
    p.loft(
        [
            (-0.015, 0.0, -0.005, 0.118, 0.105),
            (0.025, 0.0, 0.004, 0.108, 0.098),
            (0.068, 0.0, 0.006, 0.088, 0.082),
        ],
        sides=10,
        mat_key="scarf",
        phase=math.pi / 10.0,
        squircle=0.25,
    )
    p.box((0.0, 0.082, 0.012), (0.11, 0.042, 0.055), "scarf", rot=(0.24, 0.0, 0.0), bevel=0.008)

    # Sculpted faceted low-poly head
    p.loft(
        [
            (0.072, 0.0, 0.022, 0.056, 0.060),
            (0.110, 0.0, 0.016, 0.104, 0.106),
            (0.162, 0.0, 0.008, 0.128, 0.128),
            (0.226, 0.0, 0.002, 0.132, 0.132),
            (0.292, 0.0, -0.004, 0.124, 0.126),
            (0.342, 0.0, -0.010, 0.094, 0.098),
            (0.368, 0.0, -0.012, 0.048, 0.052),
        ],
        sides=10,
        mat_key="skin",
        phase=math.pi / 10.0,
        squircle=0.18,
    )

    p.box((0.0, 0.133, 0.168), (0.024, 0.026, 0.038), "skin", rot=(-0.22, 0.0, 0.0), bevel=0.005)
    for side in (-1.0, 1.0):
        p.box(
            (side * 0.132, -0.004, 0.182),
            (0.022, 0.036, 0.052),
            "skin_shade",
            rot=(0.0, side * 0.12, side * -0.18),
            bevel=0.006,
        )
        p.box((side * 0.050, 0.122, 0.198), (0.046, 0.016, 0.030), "eye_white", rot=(0.0, 0.0, side * -0.15), bevel=0.002)
        p.box((side * 0.048, 0.130, 0.197), (0.026, 0.012, 0.027), "eye_dark", rot=(0.0, 0.0, side * -0.15), bevel=0.002)
        p.box((side * 0.050, 0.129, 0.229), (0.054, 0.016, 0.016), "hair_dark", rot=(0.0, side * 0.14, side * -0.15), bevel=0.002)

    p.loft(
        [
            (0.118, 0.0, -0.052, 0.120, 0.094),
            (0.190, 0.0, -0.028, 0.142, 0.126),
            (0.262, 0.0, -0.012, 0.146, 0.142),
            (0.322, 0.0, -0.014, 0.132, 0.134),
            (0.370, 0.0, -0.016, 0.092, 0.098),
            (0.394, 0.0, -0.018, 0.045, 0.050),
        ],
        sides=10,
        mat_key="hair",
        phase=math.pi / 10.0,
        squircle=0.15,
    )

    spikes = [
        ((0.02, 0.095, 0.305), (-0.055, 0.148, 0.228), 0.042, 0.028, "hair"),
        ((-0.035, 0.095, 0.300), (-0.105, 0.135, 0.225), 0.038, 0.026, "hair_dark"),
        ((0.065, 0.085, 0.295), (0.118, 0.128, 0.220), 0.036, 0.025, "hair"),
        ((0.00, 0.108, 0.312), (0.042, 0.148, 0.242), 0.034, 0.022, "hair_dark"),
        ((-0.112, 0.042, 0.250), (-0.136, 0.062, 0.115), 0.036, 0.030, "hair"),
        ((0.112, 0.042, 0.250), (0.136, 0.062, 0.115), 0.036, 0.030, "hair"),
        ((-0.118, -0.022, 0.225), (-0.138, -0.035, 0.105), 0.038, 0.032, "hair_dark"),
        ((0.118, -0.022, 0.225), (0.138, -0.035, 0.105), 0.038, 0.032, "hair_dark"),
        ((-0.020, 0.025, 0.355), (-0.125, 0.055, 0.435), 0.048, 0.036, "hair"),
        ((0.035, 0.015, 0.360), (0.115, 0.030, 0.440), 0.046, 0.035, "hair"),
        ((0.000, -0.035, 0.358), (0.020, -0.105, 0.438), 0.050, 0.038, "hair_dark"),
        ((-0.075, -0.010, 0.325), (-0.175, 0.005, 0.365), 0.042, 0.032, "hair"),
        ((0.080, -0.010, 0.325), (0.175, 0.005, 0.358), 0.040, 0.030, "hair"),
        ((0.00, -0.105, 0.295), (0.00, -0.178, 0.220), 0.052, 0.036, "hair"),
        ((-0.068, -0.092, 0.275), (-0.125, -0.158, 0.185), 0.044, 0.032, "hair_dark"),
        ((0.068, -0.092, 0.275), (0.125, -0.158, 0.185), 0.044, 0.032, "hair_dark"),
        ((0.00, -0.095, 0.185), (0.00, -0.145, 0.095), 0.050, 0.034, "hair_dark"),
        ((-0.062, -0.088, 0.175), (-0.095, -0.132, 0.092), 0.040, 0.028, "hair"),
        ((0.062, -0.088, 0.175), (0.095, -0.132, 0.092), 0.040, 0.028, "hair"),
    ]
    for base_pos, tip_pos, rx, ry, mkey in spikes:
        p.cone_spike(base_pos, tip_pos, rx, ry, mkey, sides=4, twist=0.35)

    return p.finalize()


def build_arm_chain(idx, side, body_obj, palette):
    """Builds split upper arm (`arm{idx}`) + child forearm/hand (`forearm{idx}`).

    `side` = -1.0 for left (idx=0), +1.0 for right (idx=1).
    `arm{idx}` pivots at shoulder relative to `body`: (side * 0.275, 0, 0.60) -> world z=1.26.
    `forearm{idx}` pivots at elbow relative to `arm{idx}`: (elbow_x, 0, -0.265).
    """
    def ax(z):
        return side * (0.012 + (-z) * 0.085)

    elbow_z = -0.265
    elbow_x = ax(elbow_z)

    # --- Upper arm (sleeve + bicep + seamless elbow ball cap) ---
    upper = PartBuilder(f"arm{idx}", (side * 0.275, 0.0, 0.60), palette, parent=body_obj)

    upper.loft(
        [
            (-0.155, ax(-0.155), 0.0, 0.074, 0.074),
            (-0.125, ax(-0.125), 0.0, 0.076, 0.076),
            (-0.025, ax(-0.025) - side * 0.008, 0.0, 0.078, 0.078),
            (0.048, -side * 0.028, 0.0, 0.056, 0.060),
        ],
        sides=8,
        mat_key="tunic_blue",
        phase=math.pi / 8.0,
        ring_mats=["tunic_trim", "tunic_blue", "tunic_blue_dark"],
    )
    upper.box(
        (ax(-0.065) + side * 0.056, 0.0, -0.065),
        (0.036, 0.068, 0.068),
        "tunic_orange",
        rot=(0.0, side * 0.08, 0.0),
        bevel=0.006,
    )
    # Bicep down to elbow
    upper.loft(
        [
            (elbow_z, elbow_x, 0.000, 0.058, 0.058),
            (-0.145, ax(-0.145), 0.000, 0.064, 0.064),
        ],
        sides=8,
        mat_key="skin",
        phase=math.pi / 8.0,
    )
    # Faceted rounded elbow joint cap so bending forward leaves zero gap
    upper.icosphere((elbow_x, 0.0, elbow_z), (0.056, 0.056, 0.056), "skin", subdivisions=1)
    upper_obj = upper.finalize()

    # --- Forearm + bracer + hand (pivots at elbow!) ---
    def fx(z_old):
        return ax(z_old) - elbow_x

    def fz(z_old):
        return z_old - elbow_z

    fore = PartBuilder(f"forearm{idx}", (elbow_x, 0.0, elbow_z), palette, parent=upper_obj)
    fore.loft(
        [
            (fz(-0.460), fx(-0.460), 0.015, 0.046, 0.048),  # wrist
            (fz(-0.340), fx(-0.340), 0.008, 0.056, 0.058),  # mid forearm
            (fz(-0.255), fx(-0.255), 0.000, 0.058, 0.058),  # overlaps elbow joint
        ],
        sides=8,
        mat_key="skin",
        phase=math.pi / 8.0,
    )
    # Leather & steel forearm bracer
    fore.loft(
        [
            (fz(-0.450), fx(-0.450), 0.015, 0.053, 0.055),
            (fz(-0.365), fx(-0.365), 0.010, 0.063, 0.065),
            (fz(-0.290), fx(-0.290), 0.004, 0.066, 0.068),
        ],
        sides=8,
        mat_key="leather",
        phase=math.pi / 8.0,
        squircle=0.30,
        ring_mats=["leather_dark", "leather"],
    )
    fore.box(
        (fx(-0.37) + side * 0.048, 0.008, fz(-0.37)),
        (0.028, 0.064, 0.135),
        "steel",
        rot=(0.04, side * 0.08, 0.0),
        bevel=0.006,
    )
    # Fingerless glove & sculpted low-poly hand + inner thumb
    hx = fx(-0.505)
    fore.loft(
        [
            (fz(-0.568), fx(-0.568), 0.022, 0.036, 0.044),
            (fz(-0.515), hx, 0.020, 0.046, 0.056),
            (fz(-0.455), fx(-0.455), 0.015, 0.048, 0.052),
        ],
        sides=8,
        mat_key="leather_dark",
        phase=math.pi / 8.0,
        squircle=0.45,
        ring_mats=["skin", "leather_dark"],
    )
    fore.box(
        (hx - side * 0.038, 0.055, fz(-0.512)),
        (0.028, 0.042, 0.044),
        "skin",
        rot=(0.35, 0.0, side * 0.25),
        bevel=0.005,
    )
    fore_obj = fore.finalize()
    return [upper_obj, fore_obj]


def build_leg_chain(idx, side, palette):
    """Builds split thigh (`leg{idx}`) -> lower leg/boot shaft (`shin{idx}`) -> boot foot (`foot{idx}`).

    `leg{idx}` pivots at hip (side * 0.115, 0, 0.66).
    `shin{idx}` pivots at knee relative to `leg{idx}`: (side * 0.004, 0.008, -0.31) -> world z=0.35.
    `foot{idx}` pivots at ankle relative to `shin{idx}`: (side * 0.004, -0.004, -0.27) -> world z=0.08.
    Boot sole rests flat at local foot z = -0.08 (world z = 0.000).
    """
    knee_x = side * 0.004
    knee_y = 0.008
    knee_z = -0.31

    # --- Thigh (`leg{idx}`) ---
    thigh = PartBuilder(f"leg{idx}", (side * 0.115, 0.0, 0.66), palette)
    thigh.loft(
        [
            (knee_z, knee_x, knee_y, 0.074, 0.078),  # knee
            (-0.15, side * 0.002, 0.004, 0.084, 0.088),  # upper thigh
            (0.03, 0.0, 0.000, 0.086, 0.088),  # hip cap
        ],
        sides=8,
        mat_key="pants",
        phase=math.pi / 8.0,
        squircle=0.25,
    )
    # Seamless knee joint ball tucked inside knee pivot
    thigh.icosphere((knee_x, knee_y, knee_z), (0.071, 0.075, 0.071), "pants", subdivisions=1)
    thigh_obj = thigh.finalize()

    # --- Shin + boot shaft (`shin{idx}`, pivots at knee!) ---
    ankle_dx = side * 0.004
    ankle_dy = -0.004
    ankle_dz = -0.27  # world z = 0.66 - 0.31 - 0.27 = 0.08

    shin = PartBuilder(f"shin{idx}", (knee_x, knee_y, knee_z), palette, parent=thigh_obj)
    # Trousers down into boot cuff (overlaps knee slightly at z=+0.015)
    shin.loft(
        [
            (-0.085, side * 0.002, -0.006, 0.066, 0.070),  # inside boot cuff (world z=0.265)
            (0.015, 0.0, 0.0, 0.074, 0.078),  # knee overlap
        ],
        sides=8,
        mat_key="pants",
        phase=math.pi / 8.0,
        squircle=0.25,
    )
    # Dark leather knee-pad facet riding cleanly on the front of the knee/shin
    shin.box((0.0, 0.066, 0.0), (0.085, 0.030, 0.082), "leather_dark", bevel=0.008)

    # Rolled leather boot cuff & tapered boot shaft down to ankle
    shin.loft(
        [
            (ankle_dz, ankle_dx, ankle_dy, 0.060, 0.070),  # ankle (world z=0.08)
            (-0.15, side * 0.003, -0.006, 0.076, 0.084),  # mid shin (world z=0.20)
            (-0.05, side * 0.001, -0.003, 0.088, 0.094),  # flared boot cuff (world z=0.30)
            (-0.03, side * 0.001, -0.003, 0.084, 0.088),  # top cuff bevel (world z=0.32)
        ],
        sides=8,
        mat_key="leather",
        phase=math.pi / 8.0,
        squircle=0.35,
        ring_mats=["leather", "leather", "leather_dark"],
    )
    # Seamless ankle joint ball
    shin.icosphere((ankle_dx, ankle_dy, ankle_dz), (0.058, 0.066, 0.058), "leather", subdivisions=1)
    shin_obj = shin.finalize()

    # --- Boot foot (`foot{idx}`, pivots at ankle world z=0.08!) ---
    # Local z = -0.08 is world z = 0.000 (ground plane)
    foot = PartBuilder(f"foot{idx}", (ankle_dx, ankle_dy, ankle_dz), palette, parent=shin_obj)
    foot.loft(
        [
            (-0.080, 0.0, 0.034, 0.074, 0.128),  # sole bottom (world z=0.000)
            (-0.052, 0.0, 0.036, 0.076, 0.130),  # sole rim (world z=0.028)
            (-0.005, 0.0, 0.028, 0.070, 0.114),  # upper boot (world z=0.075)
            (0.025, 0.0, 0.008, 0.062, 0.084),  # instep overlapping ankle (world z=0.105)
        ],
        sides=8,
        mat_key="leather",
        phase=math.pi / 8.0,
        squircle=0.45,
        ring_mats=["leather_dark", "leather", "leather"],
    )
    foot_obj = foot.finalize()

    return [thigh_obj, shin_obj, foot_obj]


def sample_periodic(arr, u):
    """Catmull-Rom / periodic cubic-like interpolation over uniform cyclic samples."""
    n = len(arr)
    f = (u % 1.0) * n
    i1 = int(math.floor(f)) % n
    t = f - math.floor(f)
    i0 = (i1 - 1) % n
    i2 = (i1 + 1) % n
    i3 = (i1 + 2) % n
    p0, p1, p2, p3 = arr[i0], arr[i1], arr[i2], arr[i3]
    t2 = t * t
    t3 = t2 * t
    return 0.5 * (
        (2.0 * p1)
        + (-p0 + p2) * t
        + (2.0 * p0 - 5.0 * p1 + 4.0 * p2 - p3) * t2
        + (-p0 + 3.0 * p1 - 3.0 * p2 + p3) * t3
    )


def apply_clip_pose(part_map, base_locs, clip, u):
    """Pose all 12 Blender objects at normalized phase `u` in [0, 1)."""
    tracks = clip["tracks"]
    off_y = sample_periodic(tracks["body"].get("offY", [0.0]), u)

    # Shift hips vertically (body + both leg roots move together so legs stay attached!)
    for root_name in ("body", "leg0", "leg1"):
        obj = part_map[root_name]
        bl = base_locs[root_name]
        obj.location = (bl.x, bl.y, bl.z + off_y)

    # Apply Euler angles (in Blender: +X pitch = +rx, +Z yaw = +ry)
    for name, obj in part_map.items():
        tr = tracks.get(name)
        if not tr:
            obj.rotation_euler = (0.0, 0.0, 0.0)
            continue
        rx = sample_periodic(tr["rx"], u) if "rx" in tr else 0.0
        ry = sample_periodic(tr["ry"], u) if "ry" in tr else 0.0
        rz = sample_periodic(tr["rz"], u) if "rz" in tr else 0.0
        obj.rotation_mode = "XYZ"
        # Game yaw (`ry` around +Y) corresponds to Blender Z rotation (`rot.z`)
        obj.rotation_euler = (rx, rz, ry)


def bake_clip_to_scene(part_map, base_locs, clip, fps=24):
    """Bake keyframes into Blender's timeline so GLB exports a native glTF Animation."""
    scene = bpy.context.scene
    scene.render.fps = fps
    n_frames = max(12, int(round(clip["duration"] * fps)))
    scene.frame_start = 1
    scene.frame_end = n_frames + 1

    for f_idx in range(n_frames + 1):
        frame_num = f_idx + 1
        u = (f_idx / float(n_frames)) % 1.0
        apply_clip_pose(part_map, base_locs, clip, u)
        for name, obj in part_map.items():
            obj.keyframe_insert(data_path="rotation_euler", frame=frame_num)
            if name in ("body", "leg0", "leg1"):
                obj.keyframe_insert(data_path="location", frame=frame_num)

    # Reset to frame 1 rest pose before any static preview, or leave ready for export
    scene.frame_set(1)
    return n_frames


def _setup_studio(scene, width=1280, height=720):
    engines = {e.identifier for e in bpy.types.RenderSettings.bl_rna.properties["engine"].enum_items}
    if "BLENDER_EEVEE_NEXT" in engines:
        scene.render.engine = "BLENDER_EEVEE_NEXT"
    elif "BLENDER_EEVEE" in engines:
        scene.render.engine = "BLENDER_EEVEE"
    else:
        scene.render.engine = "CYCLES"
        scene.cycles.device = "CPU"
        scene.cycles.samples = 16

    scene.render.resolution_x = width
    scene.render.resolution_y = height
    scene.render.resolution_percentage = 100
    scene.render.image_settings.file_format = "PNG"

    world = bpy.data.worlds.new("StudioWorld")
    scene.world = world
    world.use_nodes = True
    bg = world.node_tree.nodes.get("Background")
    if bg:
        bg.inputs["Color"].default_value = (0.76, 0.79, 0.84, 1.0)
        bg.inputs["Strength"].default_value = 0.90


def _add_light(scene, temp_objs, name, kind, loc, rot, energy, size=2.4, color=(1.0, 1.0, 1.0)):
    ldata = bpy.data.lights.new(name=name, type=kind)
    ldata.energy = energy
    ldata.color = color
    if kind == "AREA":
        ldata.size = size
    lobj = bpy.data.objects.new(name=name, object_data=ldata)
    lobj.location = loc
    lobj.rotation_euler = rot
    scene.collection.objects.link(lobj)
    temp_objs.append(lobj)
    return lobj


def _duplicate_hierarchy(parts, root_parent, temp_objs):
    """Duplicate a parented hierarchy cleanly under `root_parent`."""
    mapping = {}
    for orig in parts:
        dup = orig.copy()
        dup.data = orig.data
        dup.animation_data_clear()
        bpy.context.scene.collection.objects.link(dup)
        mapping[orig.name] = dup
        temp_objs.append(dup)
    for orig in parts:
        dup = mapping[orig.name]
        if orig.parent is not None and orig.parent.name in mapping:
            dup.parent = mapping[orig.parent.name]
        else:
            dup.parent = root_parent
        dup.location = orig.location.copy()
        dup.rotation_euler = orig.rotation_euler.copy()
    return mapping


def render_anim_preview_frames(parts, base_locs, clip, out_dir, num_cycles=2, fps=24):
    """Renders dual-angle (90-deg side profile + 3/4 view) animated frames of the rigged walk!"""
    os.makedirs(out_dir, exist_ok=True)
    scene = bpy.context.scene
    _setup_studio(scene, width=1280, height=720)
    temp_objs = []

    _add_light(scene, temp_objs, "Key", "AREA", (2.8, 3.8, 3.2), (math.radians(55), 0.0, math.radians(145)), 260.0, 2.5, (1.0, 0.97, 0.92))
    _add_light(scene, temp_objs, "Fill", "AREA", (-3.2, 2.4, 2.0), (math.radians(65), 0.0, math.radians(-130)), 120.0, 3.0, (0.86, 0.92, 1.0))
    _add_light(scene, temp_objs, "Rim", "AREA", (0.0, -3.4, 2.6), (math.radians(60), 0.0, 0.0), 150.0, 2.2, (0.94, 0.97, 1.0))

    # Clean ground strip
    bpy.ops.mesh.primitive_cube_add(size=1.0, location=(0.0, 0.0, -0.02))
    floor = bpy.context.active_object
    floor.scale = (5.0, 2.2, 0.04)
    floor.data.materials.append(make_material("GroundStrip", (0.54, 0.58, 0.63), roughness=0.88))
    temp_objs.append(floor)

    # Left figure (-0.95): pure 90-deg side profile facing right (+X in camera view)
    root_side = bpy.data.objects.new("_anim_side_root", None)
    root_side.location = (-0.85, 0.0, 0.0)
    root_side.rotation_euler = (0.0, 0.0, math.radians(-90.0))
    scene.collection.objects.link(root_side)
    temp_objs.append(root_side)
    map_side = _duplicate_hierarchy(parts, root_side, temp_objs)

    # Right figure (+0.85): hero 3/4 view (walking slightly toward viewer-right)
    root_34 = bpy.data.objects.new("_anim_34_root", None)
    root_34.location = (0.85, 0.0, 0.0)
    root_34.rotation_euler = (0.0, 0.0, math.radians(-35.0))
    scene.collection.objects.link(root_34)
    temp_objs.append(root_34)
    map_34 = _duplicate_hierarchy(parts, root_34, temp_objs)

    for orig in parts:
        orig.hide_render = True

    cam_data = bpy.data.cameras.new("AnimCam")
    cam_data.lens = 50.0
    cam_obj = bpy.data.objects.new("AnimCam", cam_data)
    cam_obj.location = (0.0, 4.6, 1.02)
    direction = Vector((0.0, 0.0, 0.90)) - cam_obj.location
    cam_obj.rotation_euler = direction.to_track_quat("-Z", "Y").to_euler()
    scene.collection.objects.link(cam_obj)
    scene.camera = cam_obj
    temp_objs.append(cam_obj)

    frames_per_cycle = max(18, int(round(clip["duration"] * fps)))
    total_frames = frames_per_cycle * num_cycles
    print(f"[build_player] Rendering {total_frames} dual-angle walk frames ({num_cycles} cycles @ {fps}fps)...")
    for f in range(total_frames):
        u = (f % frames_per_cycle) / float(frames_per_cycle)
        apply_clip_pose(map_side, base_locs, clip, u)
        apply_clip_pose(map_34, base_locs, clip, u)
        scene.render.filepath = os.path.abspath(os.path.join(out_dir, f"frame_{f:04d}.png"))
        bpy.ops.render.render(write_still=True)

    for obj in temp_objs:
        bpy.data.objects.remove(obj, do_unlink=True)
    for orig in parts:
        orig.hide_render = False


def render_side_profile(parts, out_png, yaw_deg=0.0):
    scene = bpy.context.scene
    _setup_studio(scene, width=1280, height=720)
    temp_objs = []
    _add_light(scene, temp_objs, "SideKey", "AREA", (3.6, 2.2, 3.0), (math.radians(55), 0.0, math.radians(125)), 260.0, 2.5, (1.0, 0.97, 0.92))
    _add_light(scene, temp_objs, "SideFill", "AREA", (3.2, -2.4, 1.8), (math.radians(70), 0.0, math.radians(55)), 110.0, 3.0, (0.86, 0.92, 1.0))
    _add_light(scene, temp_objs, "SideRim", "AREA", (-3.0, -1.6, 2.6), (math.radians(60), 0.0, math.radians(-60)), 140.0, 2.2, (0.94, 0.97, 1.0))

    bpy.ops.mesh.primitive_cube_add(size=1.0, location=(0.0, 0.0, -0.02))
    floor = bpy.context.active_object
    floor.scale = (1.6, 6.0, 0.04)
    floor.data.materials.append(make_material("GroundStrip", (0.58, 0.61, 0.66), roughness=0.90))
    temp_objs.append(floor)

    root = bpy.data.objects.new("_side_root", None)
    root.rotation_euler = (0.0, 0.0, math.radians(yaw_deg))
    scene.collection.objects.link(root)
    temp_objs.append(root)
    _duplicate_hierarchy(parts, root, temp_objs)
    for orig in parts:
        orig.hide_render = True

    cam_data = bpy.data.cameras.new("SideCam")
    cam_data.type = "ORTHO"
    cam_data.ortho_scale = 4.6
    cam_obj = bpy.data.objects.new("SideCam", cam_data)
    cam_obj.location = (5.0, 0.0, 1.00)
    direction = Vector((0.0, 0.0, 1.00)) - cam_obj.location
    cam_obj.rotation_euler = direction.to_track_quat("-Z", "Y").to_euler()
    scene.collection.objects.link(cam_obj)
    scene.camera = cam_obj
    temp_objs.append(cam_obj)

    os.makedirs(os.path.dirname(os.path.abspath(out_png)), exist_ok=True)
    scene.render.filepath = os.path.abspath(out_png)
    bpy.ops.render.render(write_still=True)

    for obj in temp_objs:
        bpy.data.objects.remove(obj, do_unlink=True)
    for orig in parts:
        orig.hide_render = False


def render_roll_keyframes(parts, out_dir):
    """Renders 7 matching 16:9 orthographic side-profile keyframes (start +
    5 intermediate poses + end) for a Guild Wars 2 style grounded forward
    combat shoulder roll moving left -> right along the grey floor:
      - roll_0_start.png  : standing ready on left (-1.25 m)
      - roll_1_crouch.png : deep anticipation crouch & forward lean (-0.90 m)
      - roll_2_entry.png  : hands-down / shoulder entry dive (-0.48 m)
      - roll_3_mid.png    : tucked mid-roll apex on upper back/shoulder (0.00 m)
      - roll_4_uncurl.png : rolling off back onto feet / tucked squat (+0.48 m)
      - roll_5_lunge.png  : low athletic recovery lunge rising up (+0.92 m)
      - roll_6_end.png    : standing recovered on right (+1.25 m)
    """
    os.makedirs(out_dir, exist_ok=True)
    scene = bpy.context.scene
    _setup_studio(scene, width=1280, height=720)
    temp_objs = []
    _add_light(scene, temp_objs, "SideKey", "AREA", (3.6, 2.2, 3.0), (math.radians(55), 0.0, math.radians(125)), 260.0, 2.5, (1.0, 0.97, 0.92))
    _add_light(scene, temp_objs, "SideFill", "AREA", (3.2, -2.4, 1.8), (math.radians(70), 0.0, math.radians(55)), 110.0, 3.0, (0.86, 0.92, 1.0))
    _add_light(scene, temp_objs, "SideRim", "AREA", (-3.0, -1.6, 2.6), (math.radians(60), 0.0, math.radians(-60)), 140.0, 2.2, (0.94, 0.97, 1.0))

    bpy.ops.mesh.primitive_cube_add(size=1.0, location=(0.0, 0.0, -0.02))
    floor = bpy.context.active_object
    floor.scale = (1.6, 7.0, 0.04)
    floor.data.materials.append(make_material("GroundStrip", (0.58, 0.61, 0.66), roughness=0.90))
    temp_objs.append(floor)

    root = bpy.data.objects.new("_roll_root", None)
    scene.collection.objects.link(root)
    temp_objs.append(root)
    pmap = _duplicate_hierarchy(parts, root, temp_objs)
    for orig in parts:
        orig.hide_render = True

    cam_data = bpy.data.cameras.new("RollSideCam")
    cam_data.type = "ORTHO"
    cam_data.ortho_scale = 4.6
    cam_obj = bpy.data.objects.new("RollSideCam", cam_data)
    cam_obj.location = (5.0, 0.0, 1.00)
    direction = Vector((0.0, 0.0, 1.00)) - cam_obj.location
    cam_obj.rotation_euler = direction.to_track_quat("-Z", "Y").to_euler()
    scene.collection.objects.link(cam_obj)
    scene.camera = cam_obj
    temp_objs.append(cam_obj)

    def apply_pose(target_y, root_deg, joint_degs):
        root.location = (0.0, 0.0, 0.0)
        root.rotation_mode = "XYZ"
        root.rotation_euler = tuple(math.radians(a) for a in root_deg)
        for o in pmap.values():
            o.rotation_mode = "XYZ"
            o.rotation_euler = (0.0, 0.0, 0.0)
        for name, degs in joint_degs.items():
            pmap[name].rotation_euler = tuple(math.radians(a) for a in degs)

        bpy.context.view_layer.update()
        pts = [o.matrix_world @ v.co for o in pmap.values() for v in o.data.vertices]
        mid_y = 0.5 * (min(p.y for p in pts) + max(p.y for p in pts))
        min_z = min(p.z for p in pts)
        root.location.y = target_y - mid_y
        root.location.z = -min_z
        bpy.context.view_layer.update()

    # In Blender: +Y is forward (RIGHT on screen), +Z is up.
    # For upward parts (root/body/head): -rx pitches forward; +rx pitches back.
    # For downward limbs (leg/arm/shin/forearm): +rx swings forward; -rx swings back.
    keyframes = [
        # 0: Start — standing upright on left
        ("roll_0_start.png", -1.25, (0.0, 0.0, 0.0), {}),
        # 1: Anticipation crouch — deep athletic dip, leaning forward, hands reaching down
        (
            "roll_1_crouch.png",
            -0.90,
            (0.0, 0.0, 0.0),
            {
                "body": (-42.0, 0.0, -8.0),
                "head": (22.0, 0.0, 0.0),
                "leg1": (62.0, 0.0, 0.0),
                "shin1": (-82.0, 0.0, 0.0),
                "foot1": (20.0, 0.0, 0.0),
                "leg0": (28.0, 0.0, 0.0),
                "shin0": (-72.0, 0.0, 0.0),
                "foot0": (40.0, 0.0, 0.0),
                "arm1": (56.0, -8.0, 0.0),
                "forearm1": (24.0, 0.0, 0.0),
                "arm0": (38.0, 8.0, 0.0),
                "forearm0": (32.0, 0.0, 0.0),
            },
        ),
        # 2: Entry dive — torso pitching forward into shoulder roll, hands touching floor, chin tucked
        (
            "roll_2_entry.png",
            -0.46,
            (-115.0, 10.0, -10.0),
            {
                "head": (-35.0, 0.0, 0.0),
                "leg1": (68.0, 0.0, 0.0),
                "shin1": (-92.0, 0.0, 0.0),
                "foot1": (-18.0, 0.0, 0.0),
                "leg0": (44.0, 0.0, 0.0),
                "shin0": (-76.0, 0.0, 0.0),
                "foot0": (-24.0, 0.0, 0.0),
                "arm1": (108.0, -14.0, 8.0),
                "forearm1": (36.0, 0.0, 0.0),
                "arm0": (86.0, 14.0, -8.0),
                "forearm0": (54.0, 0.0, 0.0),
            },
        ),
        # 3: Mid-roll apex — rolling cleanly over upper back & shoulder flush on floor
        (
            "roll_3_mid.png",
            0.00,
            (-222.0, 14.0, -12.0),
            {
                "head": (-38.0, 0.0, 0.0),
                "leg1": (112.0, 5.0, 0.0),
                "shin1": (-128.0, 0.0, 0.0),
                "foot1": (-24.0, 0.0, 0.0),
                "leg0": (98.0, -5.0, 0.0),
                "shin0": (-116.0, 0.0, 0.0),
                "foot0": (-20.0, 0.0, 0.0),
                "arm1": (82.0, -18.0, 12.0),
                "forearm1": (88.0, 0.0, 0.0),
                "arm0": (68.0, 18.0, -12.0),
                "forearm0": (78.0, 0.0, 0.0),
            },
        ),
        # 4: Exit uncurl — boots whipping down onto floor into compact low squat, arms sweeping forward
        (
            "roll_4_uncurl.png",
            0.48,
            (-336.0, 4.0, -4.0),
            {
                "body": (-28.0, 0.0, 0.0),
                "head": (20.0, 0.0, 0.0),
                "leg1": (104.0, 0.0, 0.0),
                "shin1": (-118.0, 0.0, 0.0),
                "foot1": (18.0, 0.0, 0.0),
                "leg0": (86.0, 0.0, 0.0),
                "shin0": (-110.0, 0.0, 0.0),
                "foot0": (32.0, 0.0, 0.0),
                "arm1": (74.0, -6.0, 0.0),
                "forearm1": (32.0, 0.0, 0.0),
                "arm0": (54.0, 6.0, 0.0),
                "forearm0": (42.0, 0.0, 0.0),
            },
        ),
        # 5: Recovery lunge — front boot planted solidly, back foot driving up, torso rising
        (
            "roll_5_lunge.png",
            0.90,
            (0.0, 0.0, 0.0),
            {
                "body": (-26.0, 0.0, 6.0),
                "head": (18.0, 0.0, 0.0),
                "leg1": (54.0, 0.0, 0.0),
                "shin1": (-58.0, 0.0, 0.0),
                "foot1": (4.0, 0.0, 0.0),
                "leg0": (-24.0, 0.0, 0.0),
                "shin0": (-28.0, 0.0, 0.0),
                "foot0": (38.0, 0.0, 0.0),
                "arm1": (-18.0, 0.0, 0.0),
                "forearm1": (48.0, 0.0, 0.0),
                "arm0": (38.0, 0.0, 0.0),
                "forearm0": (36.0, 0.0, 0.0),
            },
        ),
        # 6: End — recovered standing upright on right
        ("roll_6_end.png", 1.25, (0.0, 0.0, 0.0), {}),
    ]

    for fname, ty, rdeg, jdegs in keyframes:
        apply_pose(ty, rdeg, jdegs)
        scene.render.filepath = os.path.abspath(os.path.join(out_dir, fname))
        bpy.ops.render.render(write_still=True)

    for obj in temp_objs:
        bpy.data.objects.remove(obj, do_unlink=True)
    for orig in parts:
        orig.hide_render = False


def mirror_local_x_for_mirrored_camera(parts):
    """Pre-mirrors each part's mesh vertices in local X and recalculates CCW
    outward normals so mounting each leaf mesh under `scale = (-k, k, k)` in
    flutter_scene's MirroredCamera yields exact positions, normals, and
    back-face culling while parent-child pivot chains keep positive scale."""
    for obj in parts:
        bm = bmesh.new()
        bm.from_mesh(obj.data)
        for v in bm.verts:
            v.co.x = -v.co.x
        bmesh.ops.recalc_face_normals(bm, faces=bm.faces)
        for f in bm.faces:
            f.smooth = False
        bm.to_mesh(obj.data)
        bm.free()
        obj.data.update()


def export_glb(parts, out_glb, export_animations=False):
    os.makedirs(os.path.dirname(os.path.abspath(out_glb)), exist_ok=True)
    bpy.ops.object.select_all(action="DESELECT")
    for obj in parts:
        obj.select_set(True)
    bpy.context.view_layer.objects.active = parts[0]
    bpy.ops.export_scene.gltf(
        filepath=os.path.abspath(out_glb),
        export_format="GLB",
        use_selection=True,
        export_yup=True,
        export_normals=True,
        export_materials="EXPORT",
        export_apply=False,
        export_animations=export_animations,
    )


def main():
    args = parse_args()
    clear_scene()
    palette = build_palette()

    body = build_body(palette)
    head = build_head(body, palette)
    arm0_parts = build_arm_chain(0, -1.0, body, palette)
    arm1_parts = build_arm_chain(1, 1.0, body, palette)
    leg0_parts = build_leg_chain(0, -1.0, palette)
    leg1_parts = build_leg_chain(1, 1.0, palette)

    parts = [body, head, *arm0_parts, *arm1_parts, *leg0_parts, *leg1_parts]
    part_map = {obj.name: obj for obj in parts}
    base_locs = {obj.name: obj.location.copy() for obj in parts}

    total_tris = sum(len(o.data.polygons) for o in parts)
    print(f"[build_player] Built {len(parts)} joint-split parts ({', '.join(part_map.keys())}), {total_tris} triangles total.")

    if args["side_png"]:
        render_side_profile(parts, args["side_png"], yaw_deg=0.0)
        print(f"[build_player] Rendered 90-deg side profile -> {args['side_png']}")

    if args["side75_png"]:
        render_side_profile(parts, args["side75_png"], yaw_deg=-15.0)
        print(f"[build_player] Rendered 75-deg side profile -> {args['side75_png']}")

    if args["roll_keyframes_dir"]:
        render_roll_keyframes(parts, args["roll_keyframes_dir"])
        print(f"[build_player] Rendered GW2 roll keyframes -> {args['roll_keyframes_dir']}")

    clip = None
    if args["anim_json"] and os.path.exists(args["anim_json"]):
        with open(args["anim_json"], "r", encoding="utf-8") as f:
            clip = json.load(f)
        if args["anim_frames_dir"]:
            render_anim_preview_frames(parts, base_locs, clip, args["anim_frames_dir"], num_cycles=2, fps=24)

    # Reset all parts to exact rest pose before mirroring & exporting GLB
    for name, obj in part_map.items():
        obj.animation_data_clear()
        obj.location = base_locs[name].copy()
        obj.rotation_euler = (0.0, 0.0, 0.0)

    mirror_local_x_for_mirrored_camera(parts)
    export_glb(parts, args["out_glb"], export_animations=False)
    print(f"[build_player] Exported 12-part joint-split GLB -> {args['out_glb']}")


if __name__ == "__main__":
    main()
