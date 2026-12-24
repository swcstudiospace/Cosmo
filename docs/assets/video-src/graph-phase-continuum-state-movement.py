# Cosmo W5 — Graph Phase Continuum state-movement video (Blender EEVEE)
# Facts: docs/graph-phase-continuum.md — five states proposed/active/gated/held/landed,
# nine events. The continuum stays static; the STATE (one work-item token) moves:
# proposed -ACTIVATE-> active -GATE-> gated -GATE_APPROVE-> active -HOLD-> held
# -RESUME-> active (recorded origin) -LAND-> landed (evidence-guarded).
# Palette/layout reuse docs/assets/graph-phase-continuum-phase-graph.svg.
# Fonts (not committed — required to reproduce the committed MP4): Inter-Regular.otf,
# Inter-Bold.otf, Inter-ExtraBold.otf in fonts/ beside this script, or set
# INTER_FONT_DIR. Download from https://rsms.me/inter/ (or
# https://github.com/rsms/inter/releases). The script fails loudly if missing.
import bpy, math, os

FPS = 24
END = 648  # 27 s
SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__)) if "__file__" in globals() else os.getcwd()
FONT_DIR = os.environ.get("INTER_FONT_DIR", os.path.join(SCRIPT_DIR, "fonts"))
FONT = os.path.join(FONT_DIR, "Inter-Regular.otf")
FONTB = os.path.join(FONT_DIR, "Inter-Bold.otf")
FONTEB = os.path.join(FONT_DIR, "Inter-ExtraBold.otf")

def _require_fonts():
    missing = [p for p in (FONT, FONTB, FONTEB) if not os.path.isfile(p)]
    if missing:
        raise FileNotFoundError(
            "Inter fonts not found: " + ", ".join(missing) +
            ". Download Inter-Regular.otf, Inter-Bold.otf and Inter-ExtraBold.otf "
            "from https://rsms.me/inter/ (or https://github.com/rsms/inter/releases), "
            "place them in " + FONT_DIR + " or set INTER_FONT_DIR to their directory.")

_require_fonts()


def _lin(r, g, b):
    def f(c):
        c = c / 255.0
        return c / 12.92 if c <= 0.04045 else ((c + 0.055) / 1.055) ** 2.4
    return (f(r), f(g), f(b), 1.0)
BG = _lin(0x0b, 0x0e, 0x13)      # #0b0e13
PANEL = _lin(0x16, 0x1d, 0x27)   # #161d27
WHITE = _lin(0xf0, 0xf3, 0xf6)   # #f0f3f6
MUTED = _lin(0x9a, 0xa4, 0xb2)   # #9aa4b2
TEAL = _lin(0x2d, 0xd4, 0xbf)    # #2dd4bf
VIOLET = _lin(0x8b, 0x5c, 0xf6)  # #8b5cf6
AMBER = _lin(0xe0, 0xa4, 0x58)   # #e0a458

bpy.ops.wm.read_factory_settings(use_empty=True)
scene = bpy.context.scene
scene.render.engine = 'BLENDER_EEVEE'
scene.render.resolution_x = 1920
scene.render.resolution_y = 1080
scene.eevee.taa_render_samples = 4  # flat motion graphics; software-GL host
scene.render.fps = FPS
scene.frame_start = 1
scene.frame_end = END
scene.world = bpy.data.worlds.new("World")
scene.world.use_nodes = True
scene.world.node_tree.nodes["Background"].inputs[0].default_value = BG
scene.world.node_tree.nodes["Background"].inputs[1].default_value = 1.0
scene.view_settings.view_transform = 'Standard'
scene.view_settings.look = 'None'
# Some Blender 5 builds have no FFMPEG image format: render PNG frames to
# frames-graph-phase-continuum-state-movement/ next to this script, then
# encode to H.264 MP4 with ffmpeg, e.g. ffmpeg -framerate 24 -i frame_%04d.png ...mp4
scene.render.image_settings.file_format = 'PNG'
RENDER_DIR = os.path.join(SCRIPT_DIR, "frames-graph-phase-continuum-state-movement")
os.makedirs(RENDER_DIR, exist_ok=True)
scene.render.filepath = os.path.join(RENDER_DIR, "frame_")

def mat(name, color, strength=1.0):
    m = bpy.data.materials.new(name)
    m.use_nodes = True
    bsdf = m.node_tree.nodes["Principled BSDF"]
    bsdf.inputs["Base Color"].default_value = color
    bsdf.inputs["Emission Color"].default_value = color
    bsdf.inputs["Emission Strength"].default_value = strength
    bsdf.inputs["Roughness"].default_value = 1.0
    return m

def cube(name, x, y, z, sx, sy, sz, material):
    bpy.ops.mesh.primitive_cube_add(location=(x, y, z))
    o = bpy.context.object; o.name = name; o.scale = (sx, sy, sz)
    o.data.materials.append(material)
    return o

def box(name, x, y, w, h, accent, z=0.0):
    cube(name+"_border", x, y, z, w/2+0.045, h/2+0.045, 0.05, mat(name+"_a", accent, 0.9))
    cube(name+"_fill", x, y, z+0.02, w/2, h/2, 0.05, mat(name+"_f", PANEL, 0.55))

def text(name, body, x, y, size, color, fontpath=FONT, z=0.25):
    bpy.ops.object.text_add(location=(x, y, z))
    o = bpy.context.object; o.name = name
    o.data.body = body
    o.data.align_x = 'CENTER'; o.data.align_y = 'CENTER'
    o.data.size = size
    if not os.path.isfile(fontpath):
        raise FileNotFoundError("Inter font not found: " + fontpath +
            " (see header for download; or set INTER_FONT_DIR)")
    o.data.font = bpy.data.fonts.load(fontpath)
    o.data.materials.append(mat(name+"_m", color, 1.0))
    return o

def line(name, x1, y1, x2, y2, color, width=0.04, z=0.08):
    mx, my = (x1+x2)/2, (y1+y2)/2
    length = math.hypot(x2-x1, y2-y1)
    o = cube(name, mx, my, z, length/2, width/2, 0.02, mat(name+"_m", color, 0.65))
    o.rotation_euler[2] = math.atan2(y2-y1, x2-x1)
    return o

def move(obj, keys):
    for frame, loc in keys:
        obj.location = loc
        obj.keyframe_insert(data_path="location", frame=frame)

def pop(obj, frame):
    obj.scale = (0.001, 0.001, 0.001); obj.keyframe_insert(data_path="scale", frame=frame-6)
    obj.scale = (1, 1, 1); obj.keyframe_insert(data_path="scale", frame=frame)

bpy.ops.object.camera_add(location=(0, 0, 20))
cam = bpy.context.object; cam.data.type = 'ORTHO'; cam.data.ortho_scale = 19.2
scene.camera = cam
bpy.ops.object.light_add(type='SUN', location=(0, 0, 10))

text("title", "GRAPH PHASE CONTINUUM — STATE MOVEMENT", 0, 4.95, 0.44, WHITE, FONTEB)
text("subtitle", "The continuum does not move — the state moves · five states, nine events · landed is the only terminal state", 0, 4.45, 0.23, MUTED)
cube("rule", 0, 4.08, 0.05, 0.85, 0.035, 0.02, mat("rule_m", TEAL, 1.2))

PX, PY = -7.3, 0.35   # proposed
AX, AY = -3.7, 0.35   # active
GX, GY = 0.3, 2.75    # gated
HX, HY = 0.3, -2.15   # held
LX, LY = 5.6, 0.35    # landed

def state(name, x, y, label, sub, accent):
    box(name, x, y, 2.5, 1.35, accent)
    text(name+"_t", label, x, y+0.34, 0.37, WHITE, FONTB)
    text(name+"_s", sub, x, y-0.38, 0.20, MUTED)

state("proposed", PX, PY, "proposed", "node exists, not yet active", MUTED)
state("active", AX, AY, "active", "work is underway", TEAL)
state("gated", GX, GY, "gated", "waits on gateQuestion", VIOLET)
state("held", HX, HY, "held", "never terminal · origin recorded", AMBER)
# landed: double border (terminal) — extra outer box first
cube("landed_outer", LX, LY, -0.02, 1.38, 0.79, 0.04, mat("landed_o", TEAL, 0.5))
state("landed", LX, LY, "landed", "terminal — no event exits it", TEAL)

# transition paths (static, as in the still)
line("p_act", PX+1.25, PY, AX-1.25, AY, TEAL)                    # ACTIVATE
line("act_gate1", AX, AY+0.68, AX, GY, VIOLET)                   # GATE up
line("act_gate2", AX, GY, GX-1.25, GY, VIOLET)                   # GATE across
line("act_held1", AX, AY-0.68, AX, HY, AMBER)                    # HOLD down
line("act_held2", AX, HY, HX-1.25, HY, AMBER)                    # HOLD across
line("act_land", AX+1.25, AY, LX-1.25, LY, TEAL)                 # LAND

# event labels — pop in when the transition fires, then stay
labels = [
    ("ev_activate", "ACTIVATE", -5.5, 1.45, TEAL, 78),
    ("ev_gate", "GATE — records gate question", -2.5, 3.08, VIOLET, 162),
    ("ev_approve", "GATE_APPROVE — clears question", -2.55, 2.38, TEAL, 246),
    ("ev_hold", "HOLD — origin recorded", -2.55, -1.18, AMBER, 330),
    ("ev_resume", "RESUME — recorded origin only", -2.3, -3.08, TEAL, 414),
    ("ev_land", "LAND — evidence-guarded", 0.95, 1.45, TEAL, 498),
]
for name, body, x, y, color, f in labels:
    o = text(name, body, x, y, 0.26, color, FONTB)
    pop(o, f)

text("tokenlabel", "one work-item token — the state", PX, PY-1.25, 0.24, WHITE, FONTB)
text("footer", "COSMO · Spectrum Web Co · Kernel SPEC 1.0.0 · phase machine 1.1.0", 0, -4.95, 0.22, MUTED, FONTB)

# the token (the moving state)
bpy.ops.mesh.primitive_uv_sphere_add(radius=0.19, location=(PX, PY, 0.6))
tok = bpy.context.object; tok.name = "token"; tok.scale = (1, 1, 0.35)
tok.data.materials.append(mat("token_m", TEAL, 2.4))
move(tok, [
    (1,   (PX, PY, 0.6)), (71,  (PX, PY, 0.6)),
    (132, (AX, AY, 0.6)), (155, (AX, AY, 0.6)),          # ACTIVATE
    (186, (AX, GY, 0.6)), (216, (GX, GY, 0.6)),          # GATE (via corner)
    (239, (GX, GY, 0.6)),
    (270, (AX, GY, 0.6)), (300, (AX, AY, 0.6)),          # GATE_APPROVE (back)
    (323, (AX, AY, 0.6)),
    (354, (AX, HY, 0.6)), (384, (HX, HY, 0.6)),          # HOLD (via corner)
    (407, (HX, HY, 0.6)),
    (438, (AX, HY, 0.6)), (468, (AX, AY, 0.6)),          # RESUME to origin (active)
    (491, (AX, AY, 0.6)),
    (564, (LX, LY, 0.6)),                                 # LAND
    (648, (LX, LY, 0.6)),
])

# closing summary (pops in after landing)
s1 = text("summary", "proposed → active → gated → active → held → active → landed", 0, -3.85, 0.34, WHITE, FONTB)
pop(s1, 580)
s2 = text("summary2", "A refusal changes nothing and is never mirrored — history does not grow", 0, -4.35, 0.23, MUTED)
pop(s2, 592)

print("SCENE_OK frames", scene.frame_start, scene.frame_end)
