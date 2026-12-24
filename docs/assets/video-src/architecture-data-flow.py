# Cosmo W5 — Architecture data-flow video (Blender EEVEE, flat branded motion graphics)
# Facts: docs/architecture.md — Muse session -> Session Provider/bridge seam ->
# CosmoHost dispatch -> kept tool executes -> result returns; in parallel the
# write path: ledger record to Databend + flow event on JetStream.
# Palette/layout reuse docs/assets/architecture-system-context.svg + assets/banner.svg.
# Fonts (not committed — required to reproduce the committed MP4): Inter-Regular.otf,
# Inter-Bold.otf, Inter-ExtraBold.otf in fonts/ beside this script, or set
# INTER_FONT_DIR. Download from https://rsms.me/inter/ (or
# https://github.com/rsms/inter/releases). The script fails loudly if missing.
import bpy, math, os

FPS = 24
END = 600  # 25 s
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
# frames-architecture-data-flow/ next to this script, then encode to H.264
# MP4 with ffmpeg, e.g. ffmpeg -framerate 24 -i frame_%04d.png ...mp4
scene.render.image_settings.file_format = 'PNG'
RENDER_DIR = os.path.join(SCRIPT_DIR, "frames-architecture-data-flow")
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
    return

def text(name, body, x, y, size, color, fontpath=FONT, z=0.25, align='CENTER'):
    bpy.ops.object.text_add(location=(x, y, z))
    o = bpy.context.object; o.name = name
    o.data.body = body
    o.data.align_x = align; o.data.align_y = 'CENTER'
    o.data.size = size
    if not os.path.isfile(fontpath):
        raise FileNotFoundError("Inter font not found: " + fontpath +
            " (see header for download; or set INTER_FONT_DIR)")
    o.data.font = bpy.data.fonts.load(fontpath)
    o.data.materials.append(mat(name+"_m", color, 1.0))
    return o

def line(name, x1, y1, x2, y2, color, width=0.035, z=0.08):
    mx, my = (x1+x2)/2, (y1+y2)/2
    length = math.hypot(x2-x1, y2-y1)
    o = cube(name, mx, my, z, length/2, width/2, 0.02, mat(name+"_m", color, 0.7))
    o.rotation_euler[2] = math.atan2(y2-y1, x2-x1)
    return o

def packet(name, color, r=0.17):
    bpy.ops.mesh.primitive_uv_sphere_add(radius=r, location=(0, 0, 0.6))
    o = bpy.context.object; o.name = name; o.scale = (1, 1, 0.35)
    o.data.materials.append(mat(name+"_m", color, 2.2))
    return o

def move(obj, keys):
    for frame, loc in keys:
        obj.location = loc
        obj.keyframe_insert(data_path="location", frame=frame)

def pop(obj, frame, final_scale=1.0):
    obj.scale = (0.001, 0.001, 0.001); obj.keyframe_insert(data_path="scale", frame=frame-6)
    obj.scale = (final_scale, final_scale, final_scale); obj.keyframe_insert(data_path="scale", frame=frame)

# camera
bpy.ops.object.camera_add(location=(0, 0, 20))
cam = bpy.context.object; cam.data.type = 'ORTHO'; cam.data.ortho_scale = 19.2
scene.camera = cam
bpy.ops.object.light_add(type='SUN', location=(0, 0, 10))

# header
text("title", "COSMO — DATA FLOW", 0, 4.95, 0.46, WHITE, FONTEB)
text("subtitle", "A request's journey — the session is the model", 0, 4.45, 0.26, MUTED)
cube("rule", 0, 4.08, 0.05, 0.85, 0.035, 0.02, mat("rule_m", TEAL, 1.2))

ROW = 1.95
# nodes: Muse session -> Session Provider (bridge seam) -> CosmoHost dispatch -> kept tool
box("claude", -7.55, ROW, 2.7, 1.55, TEAL)
text("claude_t", "Muse session", -7.55, ROW+0.32, 0.34, WHITE, FONTB)
text("claude_s", "operator seat · Muse app", -7.55, ROW-0.28, 0.21, MUTED)
box("provider", -4.35, ROW, 2.7, 1.55, VIOLET)
text("prov_t", "Session Provider", -4.35, ROW+0.32, 0.34, WHITE, FONTB)
text("prov_s", "bridge seam · Provider-in-Reverse", -4.35, ROW-0.28, 0.20, MUTED)
box("host", -0.95, ROW, 3.1, 1.55, TEAL)
text("host_t", "CosmoHost dispatch", -0.95, ROW+0.32, 0.34, WHITE, FONTB)
text("host_s", "Phoenix / LiveView + Rust NIF core", -0.95, ROW-0.28, 0.20, MUTED)
box("tool", 2.95, ROW, 2.9, 1.55, VIOLET)
text("tool_t", "Kept tool executes", 2.95, ROW+0.32, 0.34, WHITE, FONTB)
text("tool_s", "qua_* gates · lead_* desk · ult_* reads", 2.95, ROW-0.28, 0.19, MUTED)
box("resultbox", 6.9, ROW, 2.9, 1.55, TEAL)
text("res_t", "Result returns", 6.9, ROW+0.32, 0.34, WHITE, FONTB)
text("res_s", "back along the seam to the session", 6.9, ROW-0.28, 0.20, MUTED)

# forward lines (y=ROW) and return line (y=0.55)
for i, (x1, x2) in enumerate([(-6.2, -5.7), (-3.0, -2.5), (0.6, 1.5), (4.4, 5.45)]):
    line(f"fwd{i}", x1, ROW, x2, ROW, TEAL, 0.05)
line("retline", 6.9, 1.05, -7.55, 1.05, MUTED, 0.04)
line("retdown", 6.9, ROW-0.8, 6.9, 1.05, MUTED, 0.04)
line("retup", -7.55, 1.05, -7.55, ROW-0.8, MUTED, 0.04)
text("retlabel", "result returns", 0, 0.62, 0.24, MUTED, FONTB)

# data plane (write path, in parallel)
box("ledger", -0.95, -2.15, 3.4, 1.5, TEAL)
text("led_t", "Databend — the ledger", -0.95, -1.83, 0.32, WHITE, FONTB)
text("led_s", "ledger record · continuum_* tables", -0.95, -2.43, 0.20, MUTED)
box("flow", 2.95, -2.15, 3.2, 1.5, VIOLET)
text("flow_t", "NATS JetStream — the flow", 2.95, -1.83, 0.30, WHITE, FONTB)
text("flow_s", "flow event · CONTINUUM_MACHINES", 2.95, -2.43, 0.20, MUTED)
line("w1", -0.95, ROW-0.8, -0.95, -1.35, TEAL, 0.05)
line("w2", 0.6, ROW-0.8, 2.2, -1.35, VIOLET, 0.05)
text("wlabel", "write path — ledger insert, then flow publish", 1.0, -3.35, 0.26, WHITE, FONTB)
text("caption", "Databend is the ledger; JetStream is the flow — the plane is never a synchronous row-store", 0, -4.15, 0.24, MUTED)
text("footer", "COSMO · Spectrum Web Co", 8.1, -4.95, 0.22, MUTED, FONTB)

# step labels (pop in as each hop fires)
steps = [
    ("step1", "1 · request", -5.95, 3.15, 96),
    ("step2", "2 · dispatch seam", -2.75, 3.15, 156),
    ("step3", "3 · host dispatch", 1.05, 3.15, 216),
    ("step4", "4 · tool executes", 4.95, 3.15, 276),
    ("step5", "5 · ledger + flow", 0.05, -0.55, 336),
    ("step6", "6 · result returns", 6.9, 3.15, 420),
]
for name, body, x, y, f in steps:
    o = text(name, body, x, y, 0.26, TEAL if 'ledger' not in body else VIOLET, FONTB)
    pop(o, f)

# packets
p1 = packet("req_packet", TEAL)
move(p1, [(1, (-7.55, ROW, 0.6)), (95, (-7.55, ROW, 0.6)), (144, (-4.35, ROW, 0.6)),
          (155, (-4.35, ROW, 0.6)), (204, (-0.95, ROW, 0.6)),
          (215, (-0.95, ROW, 0.6)), (264, (2.95, ROW, 0.6)),
          (300, (2.95, ROW, 0.6)), (330, (6.9, ROW, 0.6)),
          (395, (6.9, ROW, 0.6)), (420, (6.9, 1.05, 0.6)), (480, (-7.55, 1.05, 0.6)),
          (505, (-7.55, ROW, 0.6)), (600, (-7.55, ROW, 0.6))])
# Sequential per SPEC §6: ledger lands (360) before flow departs (360-385).
p2 = packet("ledger_packet", TEAL, 0.15)
move(p2, [(1, (-0.95, ROW, 0.6)), (335, (-0.95, ROW, 0.6)), (360, (-0.95, -2.15, 0.6)), (600, (-0.95, -2.15, 0.6))])
p3 = packet("flow_packet", VIOLET, 0.15)
move(p3, [(1, (-0.95, ROW, 0.6)), (360, (-0.95, ROW, 0.6)), (385, (2.95, -2.15, 0.6)), (600, (2.95, -2.15, 0.6))])

# intro title card (slides up, frames 60-84)
intro = []
intro.append(cube("intro_bg", 0, 0, 5.0, 9.62, 5.42, 0.05, mat("intro_bg_m", BG, 0.35)))
intro.append(text("intro_t", "COSMO", 0, 1.1, 1.15, WHITE, FONTEB, z=5.3))
intro.append(text("intro_s", "Architecture — Data Flow", 0, 0.05, 0.42, TEAL, FONTB, z=5.3))
intro.append(text("intro_c", "Spectrum Web Co", 0, -0.75, 0.30, MUTED, FONT, z=5.3))
for o in intro:
    y0 = o.location.y
    move(o, [(1, (o.location.x, y0, o.location.z)), (59, (o.location.x, y0, o.location.z)),
             (84, (o.location.x, y0 + 13.5, o.location.z)), (600, (o.location.x, y0 + 13.5, o.location.z))])

# closing card (slides in, frames 516-540)
close = []
close.append(cube("close_bg", 0, -13.5, 5.0, 9.62, 5.42, 0.05, mat("close_bg_m", BG, 0.35)))
close.append(text("close_t", "COSMO", 0, -12.4, 1.15, WHITE, FONTEB, z=5.3))
close.append(text("close_s", "Session → bridge → host → tool → ledger / flow", 0, -13.45, 0.36, TEAL, FONTB, z=5.3))
close.append(text("close_c", "Spectrum Web Co", 0, -14.25, 0.30, MUTED, FONT, z=5.3))
for o in close:
    y0 = o.location.y
    move(o, [(1, (o.location.x, y0, o.location.z)), (515, (o.location.x, y0, o.location.z)),
             (540, (o.location.x, y0 + 13.5, o.location.z)), (600, (o.location.x, y0 + 13.5, o.location.z))])

print("SCENE_OK frames", scene.frame_start, scene.frame_end)
