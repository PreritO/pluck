"""Photographs the pieces for the shop page: shop.py <made folder> <out folder> name=colour[:how wide for its height] ..."""
import math, sys
from pathlib import Path
sys.path.insert(0, str(Path(__file__).parent))
import bpy
from mathutils import Vector
import room

made, out = Path(sys.argv[1]), Path(sys.argv[2])
for pair in sys.argv[3:]:
    name, colour = pair.split("=")
    colour, _, wide = colour.partition(":")
    for o in list(bpy.data.objects): bpy.data.objects.remove(o)
    cam = room.set_up(round(1000 * float(wide)) if wide else 1360, 1000 if wide else 1360, 160, film="AgX")
    s = bpy.context.scene
    s.view_settings.use_white_balance, s.view_settings.exposure, s.view_settings.look = False, 0.0, "AgX - Medium High Contrast"
    t = room.made(made / f"{name}.bin", name)
    room.strong(t)
    size, mid, reach = t["size"], t["middle"], t["reach"]
    # The same side the workshop was shown, so the picture and the solid thing line up when one becomes the other.
    yaw, pitch = t["yaw"], t["pitch"]
    way = Vector((math.sin(yaw) * math.cos(pitch), -math.cos(yaw) * math.cos(pitch), math.sin(pitch)))
    f = 60.0
    cam.data.sensor_fit, cam.data.sensor_height, cam.data.lens, cam.data.dof.use_dof = "VERTICAL", 36, f, False
    room.aim(cam, mid + way * (2.1 * reach * f / 36), mid)
    r = 60 * reach
    back = room.Mat("backdrop", Base_Color=colour, Roughness=0.9).m
    side = Vector((way.x, way.y, 0)).normalized()
    turn = math.atan2(-side.y, -side.x) - math.pi / 2
    n, pts, faces = 40, [], []
    for i in range(n + 1): # floor, a sweep, and the wall
        a = i / n
        y, z = (-6 + 9 * a / 0.4, 0) if a < 0.4 else ((3 + 2 * math.sin((a - 0.4) / 0.3 * math.pi / 2), 2 - 2 * math.cos((a - 0.4) / 0.3 * math.pi / 2)) if a < 0.7 else (5, 2 + 14 * (a - 0.7) / 0.3))
        pts += [(-14 * reach, y * reach, z * reach), (14 * reach, y * reach, z * reach)]
    faces = [(2 * i, 2 * i + 1, 2 * i + 3, 2 * i + 2) for i in range(n)]
    drop = room.form("backdrop", pts, faces, back, turn=(0, 0, turn), smooth=180)
    def lamp(spot, wide, power, tint="#ffffff"):
        d = bpy.data.lights.new("softbox", "AREA"); d.size, d.energy, d.color = wide * reach, power * reach * reach, room.rgb(tint)[:3]
        o = room.link(bpy.data.objects.new("softbox", d)); right = side.cross(Vector((0, 0, 1)))
        o.location = mid + (side * spot[1] - right * spot[0] + Vector((0, 0, spot[2]))) * reach
        o.rotation_euler = (mid - o.location).to_track_quat("-Z", "Y").to_euler()
    lamp((-3.2, 2.2, 3.4), 2.2, 420, "#fff3e4"); lamp((4, 2, 1.5), 4, 90, "#e6f0ff"); lamp((0, -1, 5), 3, 150)
    s.world = bpy.data.worlds.new("studio"); s.world.use_nodes = True
    s.world.node_tree.nodes["Background"].inputs[0].default_value, s.world.node_tree.nodes["Background"].inputs[1].default_value = (1, 1, 1, 1), 0.35
    s.render.filepath = str(out / f"{name}.png"); bpy.ops.render.render(write_still=True)
    for o, _ in t["parts"]: o.hide_render = True
    s.cycles.samples = 48
    s.render.filepath = str(out / f"{name}-gone.png"); bpy.ops.render.render(write_still=True)
    print("photographed", name)
