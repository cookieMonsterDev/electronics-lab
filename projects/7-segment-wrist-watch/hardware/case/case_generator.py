"""Build the titanium watch case around the 7-segment wrist watch PCB in Autodesk Fusion.

Run it as a Fusion script (Utilities > Scripts and Add-Ins, or through the Fusion MCP
server) in a design that holds the imported PCB model `hardware/3d/7-segment-wrist-watch.step`.
It removes the components from any earlier run and builds them again, assembled, from the
constants below, all inside one `Watch case` component.

The case stacks caseback, PCB, mid-case, crystal and bezel. The board is touched only on the
Ø3.2 mm copper rings around its mounting holes H1-H4: a caseback boss below each hole, a
standoff above it, and a set screw through the hole joining the two. The bezel claws screw
onto the standoffs and clamp the crystal and the mid-case down onto the caseback.

Coordinates are mm: origin at the board centre, +Y towards 12 o'clock and z = 0 on the PCB's
back face, the same frame as the STEP model.
"""

import math

import adsk.core
import adsk.fusion

CM_PER_MM = 0.1  # The Fusion API takes lengths in cm.

# --- PCB, measured in the STEP model -------------------------------------------------------
BOARD_RADIUS = 19.5  # Ø39 mm board.
PCB_TOP_Z = 1.7  # 1.6 mm board plus copper and solder mask.
PCB_SCREW_OFFSET = 12.16  # H1-H4 sit at (±12.16, ±12.16), on the diagonals.
SCREW_ANGLES_DEG = (45, 135, 225, 315)
SCREW_CIRCLE_RADIUS = PCB_SCREW_OFFSET * math.sqrt(2)
BUTTON_ANGLES_DEG = (28.25, 151.75, 208.25, 331.75)  # SW4, SW1, SW2, SW5 stem axes, from 3 o'clock.
BUTTON_AXIS_Z = 3.39  # Side-button stem axis, 1.79 mm above the PCB's front face.
BUTTON_TIP_RADIUS = BOARD_RADIUS - 0.17  # Ø2 mm stem tip, just inside the board edge.
BUTTON_TRAVEL = 0.25  # Alps SKRT stroke.
USB_ANGLE_DEG = 180
USB_AXIS_Z = -1.66
USB_SHELL_SIZE = (8.94, 3.16)  # Receptacle shell, width and height.
USB_MOUTH_RADIUS = BOARD_RADIUS + 0.85  # The receptacle's front face stands outside the board edge.
RESET_BUTTON_XY = (-4.6, -6.2)  # SW3 on the back.

# --- Stack-up along z ----------------------------------------------------------------------
FRONT_CLEARANCE = 4.4  # PCB front to crystal; room for the light bar over the digits.
BACK_CLEARANCE = 5.4  # PCB back face to caseback: 1.2 over the back parts, 3.8 battery, 0.4 foam.
CASEBACK_THICKNESS = 1.2
GASKET_THICKNESS = 0.2  # Silicone, 0.3 mm free; it takes up the tolerance between the two load paths.
CRYSTAL_THICKNESS = 1.5
BEZEL_LIP_THICKNESS = 1.0  # Bezel and claw material over the crystal.
BEZEL_FLOAT = 0.2  # Gap between bezel and mid-case, so the bezel always lands on the standoffs.
STANDOFF_LENGTH = 4.0

CASEBACK_TOP_Z = -BACK_CLEARANCE
CASE_BOTTOM_Z = CASEBACK_TOP_Z - CASEBACK_THICKNESS
CRYSTAL_BOTTOM_Z = PCB_TOP_Z + FRONT_CLEARANCE
MID_CASE_TOP_Z = CRYSTAL_BOTTOM_Z - GASKET_THICKNESS
CRYSTAL_TOP_Z = CRYSTAL_BOTTOM_Z + CRYSTAL_THICKNESS
BEZEL_BOTTOM_Z = MID_CASE_TOP_Z + BEZEL_FLOAT
BEZEL_TOP_Z = CRYSTAL_TOP_Z + BEZEL_LIP_THICKNESS
STANDOFF_TOP_Z = PCB_TOP_Z + STANDOFF_LENGTH

# --- Pushers -------------------------------------------------------------------------------
# Each pusher is an offset plunger: the stem and cap sit at mid-height of the case side, a block inside
# the case wall carries the press up to a nose on the switch axis. The block slides in a pocket that
# keeps it from turning, and it stops against the pocket's outer face, so no clip is needed.
PUSHER_AXIS_Z = (CASEBACK_TOP_Z + MID_CASE_TOP_Z) / 2  # Middle of the mid-case side.
PUSHER_REST_GAP = 0.25  # Nose tip to switch at rest, so the PCB edge clears it on assembly.
PUSHER_TRAVEL = PUSHER_REST_GAP + BUTTON_TRAVEL  # Then the cap lands on its spot face.
PUSHER_TIP_RADIUS = BUTTON_TIP_RADIUS + PUSHER_REST_GAP
PUSHER_STEM_RADIUS = 1.0  # Ø2 mm nose and stem; the stem end is threaded M2 for the cap.
PUSHER_HOLE_RADIUS = 1.05
PUSHER_BLOCK = (0.8, 3.4)  # Radial thickness and width of the block; 0.1 mm each side in the pocket.
PUSHER_BLOCK_BORE_CLEARANCE = 0.2  # Bore to block at full press, so the block never reaches the board edge.
PUSHER_CAP_RADIUS = 2.5  # Ø5 mm button.
PUSHER_CAP_THICKNESS = 1.8
PUSHER_CAP_THREAD_DEPTH = 1.2
PUSHER_POCKET_WIDTH = 3.6
PUSHER_POCKET_TOP_Z = BUTTON_AXIS_Z + PUSHER_STEM_RADIUS + 0.3  # Open from below; leaves 1.2 mm under the crystal.
POCKET_BACK_WALL = 1.0  # Metal behind each pusher pocket, under the cap's spot face: the case's thinnest wall.
SPOT_FACE_RADIUS = 2.8
SPOT_FACE_DEPTH = 0.3  # Flat seat the cap stops on, cut into the case side.

# --- Mid-case and caseback -----------------------------------------------------------------
BORE_RADIUS = BOARD_RADIUS + 0.2  # 0.2 mm around the board.
PUSHER_POCKET_OUTER_RADIUS = BORE_RADIUS + PUSHER_BLOCK_BORE_CLEARANCE + PUSHER_TRAVEL + PUSHER_BLOCK[0]
SPOT_FACE_DISTANCE = PUSHER_POCKET_OUTER_RADIUS + POCKET_BACK_WALL
# The smallest case that keeps POCKET_BACK_WALL behind the pusher pockets.
CASE_RADIUS = SPOT_FACE_DISTANCE + SPOT_FACE_DEPTH
CUTTER_OVERLAP = 1.0  # Radial cutters start this far inside the bore so their flat ends clear its curve.
EDGE_ROUND = 0.5
BAND_GROOVE = (4.3, 5.0, 0.4)  # Decorative groove under the bezel: bottom z, top z, depth.
GROOVE_ROUND = 0.15
BOSS_RADIUS = 1.5  # Ø3 mm, inside the PCB's Ø3.2 mm copper ring.
M16_TAP_DRILL_RADIUS = 0.625  # Ø1.25 mm for an M1.6 thread.
M16_CLEARANCE_RADIUS = 0.9
TAP_DEPTH = 4.5
SPIGOT_RADIUS = BORE_RADIUS - 0.1  # Caseback spigot that centres it in the mid-case.
SPIGOT_WALL = 1.2
SPIGOT_TOP_Z = -3.4  # Stays under the USB-C shell, which reaches down to z = -3.24.
O_RING_GROOVE = (0.6, 1.0)  # Depth and width; the Ø38 mm groove floor holds a 37 × 0.8 mm O-ring.
CASEBACK_BOTTOM_ROUND = 0.8
CASEBACK_TOP_ROUND = 0.3
RESET_HOLE_RADIUS = 0.6
# USB-C port, from the outside in: a blind pocket for the cable overmould, a wall with a hole for the plug
# shell only, and on the inside a channel the receptacle slides up along during assembly. The receptacle's
# front face is larger than the plug hole, so it closes the hole from behind and the case stays shut.
USB_OVERMOULD_POCKET = (12.8, 6.6)  # Width and height; fits common USB-C cable overmoulds.
USB_PLUG_HOLE = (8.6, 2.8)  # The plug shell is 8.25 × 2.4 mm; the receptacle face overlaps the hole by 0.17 mm.
USB_PORT_WALL = 0.4  # Between pocket and channel; the plug goes 0.5 mm short of the receptacle face.
USB_CHANNEL_CLEARANCE = 0.1  # Around the receptacle shell, sides, top and front.

# --- Lugs, 22 mm strap ---------------------------------------------------------------------
STRAP_WIDTH = 22.0
LUG_THICKNESS = 4.0
LUG_GAP_CLEARANCE = 0.1
LUG_EDGE_ROUND = 0.6
LUG_ROOT_ROUND = 1.0
SPRING_BAR_Y = CASE_RADIUS + 3.2  # Room for the strap to curl round the bar.
SPRING_BAR_Z = -3.4
SPRING_BAR_HOLE_RADIUS = 0.65  # Ø1.3 mm through: heavy-duty Ø1.8 mm spring bars or screw bars.
# Lug side profile as (y, z) for the 12 o'clock lugs: the full mid-case height, with the top kept
# low enough that the root rounds stay clear of the groove. The inner end lies inside the case wall
# at the lugs' outer face; the bore is cut again after the lugs are joined, which trims anything
# reaching into it.
LUG_INNER_Y = 15.0
LUG_PROFILE = ((LUG_INNER_Y, CASEBACK_TOP_Z), (CASE_RADIUS + 3.5, CASEBACK_TOP_Z), (CASE_RADIUS + 5.5, -4.0),
               (CASE_RADIUS + 5.5, -1.8), (CASE_RADIUS + 4.0, 0.8), (CASE_RADIUS - 1.4, 2.5), (LUG_INNER_Y, 2.9))

# --- Bezel, crystal and fasteners ----------------------------------------------------------
BEZEL_RADIUS = CASE_RADIUS  # Flush with the mid-case side.
BEZEL_RING_WIDTH = 4.5  # Bezel on top, from the window to the outer edge.
WINDOW_RADIUS = BEZEL_RADIUS - BEZEL_RING_WIDTH
CRYSTAL_RADIUS = BORE_RADIUS + 1.1  # The crystal and its gasket rest on 1.1 mm of mid-case top around the bore.
CRYSTAL_SEAT_RADIUS = CRYSTAL_RADIUS + 0.1
CRYSTAL_HOLE_RADIUS = 1.7  # Clears the claw bosses.
CLAW_WIDTH = 5.6
CLAW_END_RADIUS = 2.8
CLAW_BOSS_RADIUS = 1.5  # Passes through the crystal and lands on the standoff.
CLAW_ROOT_ROUND = 2.0  # Blends from the claw lobes into the window edge.
BEZEL_TOP_ROUND = 0.6
WINDOW_ROUND = 0.4
STANDOFF_RADIUS = 1.5  # Ø3 mm round, M1.6 female both ends.
SET_SCREW_LENGTH = 6.0  # M1.6 × 6 set screw: 3 mm in the boss, through the board, 1.3 mm into the standoff.
SET_SCREW_BOTTOM_Z = -3.0
SCREW_LENGTH = 5.0  # M1.6 × 5 slotted cheese head, ISO 1207: 2.1 mm into the standoff.
SCREW_HEAD_RADIUS = 1.5
SCREW_HEAD_HEIGHT = 1.1

# --- Battery, for checking the fit ---------------------------------------------------------
BATTERY_SIZE = (21.0, 10.5, 3.8)
BATTERY_CENTRE_Y = 7.0  # Clears U4 on the back by 0.3 mm; the caseback bosses limit it at the corners.
BATTERY_FOAM = 0.4

CASE_ASSEMBLY = "Watch case"
# Built at the top level by earlier versions of this script; removed on rerun.
EARLIER_COMPONENTS = ("Case body", "Mid-case", "Caseback", "Bezel", "Crystal", "Pusher",
                      "Battery (reference)", "Screws (reference)")
PCB_COMPONENT = "PCB"
UNFITTED_PCB_PARTS = ("J3~", "J4~")  # Do-not-place headers; the light-bar leads are soldered to the pads.


def mm(value):
    return value * CM_PER_MM


def point(x, y, z):
    return adsk.core.Point3D.create(mm(x), mm(y), mm(z))


def radial_point(radius, angle_deg, z):
    angle = math.radians(angle_deg)
    return point(radius * math.cos(angle), radius * math.sin(angle), z)


def screw_point(angle_deg, z):
    return radial_point(SCREW_CIRCLE_RADIUS, angle_deg, z)


def cylinder(start, end, radius):
    return adsk.fusion.TemporaryBRepManager.get().createCylinderOrCone(start, mm(radius), end, mm(radius))


def screw_column(angle_deg, bottom_z, top_z, radius):
    return cylinder(screw_point(angle_deg, bottom_z), screw_point(angle_deg, top_z), radius)


def tube(start, end, outer_radius, inner_radius):
    result = cylinder(start, end, outer_radius)
    adsk.fusion.TemporaryBRepManager.get().booleanOperation(
        result, cylinder(start, end, inner_radius), adsk.fusion.BooleanTypes.DifferenceBooleanType)
    return result


def box(centre, length_direction_deg, length, width, height):
    """A box whose length runs along `length_direction_deg` in the XY plane and height along z."""
    angle = math.radians(length_direction_deg)
    length_direction = adsk.core.Vector3D.create(math.cos(angle), math.sin(angle), 0)
    width_direction = adsk.core.Vector3D.create(-math.sin(angle), math.cos(angle), 0)
    oriented_box = adsk.core.OrientedBoundingBox3D.create(
        centre, length_direction, width_direction, mm(length), mm(width), mm(height))
    return adsk.fusion.TemporaryBRepManager.get().createBox(oriented_box)


def radial_box(angle_deg, inner_radius, outer_radius, width, bottom_z, top_z):
    centre = radial_point((inner_radius + outer_radius) / 2, angle_deg, (bottom_z + top_z) / 2)
    return box(centre, angle_deg, outer_radius - inner_radius, width, top_z - bottom_z)


def union_all(bodies):
    manager = adsk.fusion.TemporaryBRepManager.get()
    result = manager.copy(bodies[0])
    for body in bodies[1:]:
        manager.booleanOperation(result, body, adsk.fusion.BooleanTypes.UnionBooleanType)
    return result


def object_collection(items):
    collection = adsk.core.ObjectCollection.create()
    for item in items:
        collection.add(item)
    return collection


def add_temporary_bodies(component, temporary_bodies, name):
    """Put temporary B-Rep bodies into the timeline as one base feature and return the new bodies."""
    base_feature = component.features.baseFeatures.add()
    base_feature.startEdit()
    for temporary_body in temporary_bodies:
        component.bRepBodies.add(temporary_body, base_feature)
    base_feature.finishEdit()
    base_feature.name = name
    return [base_feature.bodies.item(index) for index in range(base_feature.bodies.count)]


def combine(component, target, tools, operation, name):
    combine_input = component.features.combineFeatures.createInput(target, object_collection(tools))
    combine_input.operation = operation
    combine_input.isKeepToolBodies = False
    component.features.combineFeatures.add(combine_input).name = name


def cut_with_tools(component, target, temporary_tools, name):
    tools = add_temporary_bodies(component, [union_all(temporary_tools)], f"{name} tools")
    combine(component, target, tools, adsk.fusion.FeatureOperations.CutFeatureOperation, name)


def join_temporary(component, target, temporary_bodies, name):
    tools = add_temporary_bodies(component, [union_all(temporary_bodies)], f"{name} solids")
    combine(component, target, tools, adsk.fusion.FeatureOperations.JoinFeatureOperation, name)


def closed_polyline(sketch, model_points):
    lines = sketch.sketchCurves.sketchLines
    sketch_points = [sketch.modelToSketchSpace(model_point) for model_point in model_points]
    first_line = lines.addByTwoPoints(sketch_points[0], sketch_points[1])
    previous_line = first_line
    for sketch_point in sketch_points[2:]:
        previous_line = lines.addByTwoPoints(previous_line.endSketchPoint, sketch_point)
    lines.addByTwoPoints(previous_line.endSketchPoint, first_line.startSketchPoint)


def revolve_about_z(component, profile_rz, name):
    """Revolve a closed (radius, z) outline drawn on the XZ plane a full turn about the z axis."""
    sketch = component.sketches.add(component.xZConstructionPlane)
    sketch.name = f"{name} profile"
    closed_polyline(sketch, [point(radius, 0, z) for radius, z in profile_rz])
    revolve_input = component.features.revolveFeatures.createInput(
        sketch.profiles.item(0), component.zConstructionAxis,
        adsk.fusion.FeatureOperations.NewBodyFeatureOperation)
    revolve_input.setAngleExtent(False, adsk.core.ValueInput.createByReal(2 * math.pi))
    feature = component.features.revolveFeatures.add(revolve_input)
    feature.name = name
    body = feature.bodies.item(0)
    body.name = name
    return body


def offset_plane(component, base_plane, offset_mm, name):
    plane_input = component.constructionPlanes.createInput()
    plane_input.setByOffset(base_plane, adsk.core.ValueInput.createByReal(mm(offset_mm)))
    plane = component.constructionPlanes.add(plane_input)
    plane.name = name
    return plane


def symmetric_extrude(component, profiles, total_thickness_mm, operation, target, name):
    """Extrude both ways from the sketch plane; `target` limits a cut or join to one body, None makes new bodies."""
    extrude_input = component.features.extrudeFeatures.createInput(object_collection(profiles), operation)
    extrude_input.setSymmetricExtent(adsk.core.ValueInput.createByReal(mm(total_thickness_mm)), True)
    if target is not None:
        extrude_input.participantBodies = [target]
    feature = component.features.extrudeFeatures.add(extrude_input)
    feature.name = name
    return [feature.bodies.item(index) for index in range(feature.bodies.count)]


# --- Edge selection for rounds -------------------------------------------------------------

def radius_xy(model_point):
    """Distance of a model point from the watch axis, in mm."""
    return math.hypot(model_point.x, model_point.y) / CM_PER_MM


def is_line(edge):
    return edge.geometry.curveType == adsk.core.Curve3DTypes.Line3DCurveType


def edge_vertices(edge):
    return edge.startVertex.geometry, edge.endVertex.geometry


def is_circle(edge):
    return edge.geometry.curveType in (adsk.core.Curve3DTypes.Circle3DCurveType, adsk.core.Curve3DTypes.Arc3DCurveType)


def circle_edges(body, radius, z):
    """Circular edges centred on the watch axis with this radius and height, in mm."""
    edges = []
    for edge in body.edges:
        curve = edge.geometry
        if not is_circle(edge):
            continue
        if (abs(curve.center.x) < 1e-4 and abs(curve.center.y) < 1e-4
                and abs(curve.radius / CM_PER_MM - radius) < 0.01 and abs(curve.center.z / CM_PER_MM - z) < 0.01):
            edges.append(edge)
    return edges


def vertical_edges(body, min_radius, max_radius):
    """Straight edges parallel to the watch axis at a distance from it within the range, in mm."""
    edges = []
    for edge in body.edges:
        if not is_line(edge):
            continue
        start, end = edge_vertices(edge)
        if abs(start.x - end.x) < 1e-5 and abs(start.y - end.y) < 1e-5 and min_radius <= radius_xy(start) <= max_radius:
            edges.append(edge)
    return edges


def round_edges(component, edge_sets, name):
    """One fillet feature over several (edges, radius in mm) sets; empty sets are skipped."""
    fillet_input = component.features.filletFeatures.createInput()
    for edges, radius in edge_sets:
        if edges:
            fillet_input.edgeSetInputs.addConstantRadiusEdgeSet(
                object_collection(edges), adsk.core.ValueInput.createByReal(mm(radius)), True)
    component.features.filletFeatures.add(fillet_input).name = name


def planar_face_at(body, z):
    return next(face for face in body.faces
                if face.geometry.surfaceType == adsk.core.SurfaceTypes.PlaneSurfaceType
                and abs(face.pointOnFace.z / CM_PER_MM - z) < 1e-3)


def loop_length(loop):
    return sum(edge.length for edge in loop.edges)


# --- Document structure --------------------------------------------------------------------

def new_component(parent, name):
    occurrence = parent.occurrences.addNewComponent(adsk.core.Matrix3D.create())
    occurrence.component.name = name
    return occurrence


def remove_generated_components(design):
    root = design.rootComponent
    for index in range(root.occurrences.count - 1, -1, -1):
        occurrence = root.occurrences.item(index)
        if occurrence.component.name in (CASE_ASSEMBLY,) + EARLIER_COMPONENTS:
            occurrence.deleteMe()


def group_pcb_occurrences(design):
    """Move the loose STEP occurrences into one PCB component so the browser stays readable."""
    root = design.rootComponent
    loose = [root.occurrences.item(index) for index in range(root.occurrences.count)
             if root.occurrences.item(index).component.name != PCB_COMPONENT]
    if not loose:
        return
    pcb_occurrence = new_component(root, PCB_COMPONENT)
    for occurrence in loose:
        occurrence.moveToComponent(pcb_occurrence)


def hide_unfitted_pcb_parts(design):
    for occurrence in design.rootComponent.allOccurrences:
        if occurrence.name.startswith(UNFITTED_PCB_PARTS):
            occurrence.isLightBulbOn = False


# --- Parts ---------------------------------------------------------------------------------

def build_mid_case(assembly):
    component = new_component(assembly, "Mid-case").component
    groove_bottom, groove_top, groove_depth = BAND_GROOVE
    groove_radius = CASE_RADIUS - groove_depth
    body = revolve_about_z(component, (
        (BORE_RADIUS, CASEBACK_TOP_Z), (CASE_RADIUS, CASEBACK_TOP_Z), (CASE_RADIUS, groove_bottom),
        (groove_radius, groove_bottom), (groove_radius, groove_top), (CASE_RADIUS, groove_top),
        (CASE_RADIUS, MID_CASE_TOP_Z), (BORE_RADIUS, MID_CASE_TOP_Z)), "Mid-case")
    groove_edges = [edge for radius in (CASE_RADIUS, groove_radius) for z in (groove_bottom, groove_top)
                    for edge in circle_edges(body, radius, z)]
    round_edges(component, [(groove_edges, GROOVE_ROUND), (circle_edges(body, CASE_RADIUS, MID_CASE_TOP_Z), EDGE_ROUND)],
                "Groove and top edge rounds")

    lug_gap_half = STRAP_WIDTH / 2 + LUG_GAP_CLEARANCE
    lugs = []
    for x_sign in (1, -1):
        side = "right" if x_sign > 0 else "left"
        lug_x = x_sign * (lug_gap_half + LUG_THICKNESS / 2)
        lug_sketch = component.sketches.add(offset_plane(component, component.yZConstructionPlane, lug_x, f"Lug plane {side}"))
        lug_sketch.name = f"Lugs {side}"
        for y_sign in (1, -1):
            closed_polyline(lug_sketch, [point(lug_x, y_sign * y, z) for y, z in LUG_PROFILE])
        lugs += symmetric_extrude(component, lug_sketch.profiles, LUG_THICKNESS,
                                  adsk.fusion.FeatureOperations.NewBodyFeatureOperation, None, f"Lugs {side}")
    join_rounded_lugs(component, body, lugs, lug_gap_half)

    bar_sketch = component.sketches.add(component.yZConstructionPlane)
    bar_sketch.name = "Spring-bar holes"
    for y_sign in (1, -1):
        centre = bar_sketch.modelToSketchSpace(point(0, y_sign * SPRING_BAR_Y, SPRING_BAR_Z))
        bar_sketch.sketchCurves.sketchCircles.addByCenterRadius(centre, mm(SPRING_BAR_HOLE_RADIUS))
    symmetric_extrude(component, bar_sketch.profiles, 2 * (lug_gap_half + LUG_THICKNESS + 1),
                      adsk.fusion.FeatureOperations.CutFeatureOperation, body, "Spring-bar holes")

    machining = [cylinder(point(0, 0, CASEBACK_TOP_Z - 1), point(0, 0, MID_CASE_TOP_Z + 1), BORE_RADIUS)]
    for angle in BUTTON_ANGLES_DEG:
        machining.append(radial_box(angle, BORE_RADIUS - CUTTER_OVERLAP, PUSHER_POCKET_OUTER_RADIUS, PUSHER_POCKET_WIDTH,
                                    CASEBACK_TOP_Z - 1, PUSHER_POCKET_TOP_Z))
        machining.append(cylinder(radial_point(PUSHER_POCKET_OUTER_RADIUS - 0.1, angle, PUSHER_AXIS_Z),
                                  radial_point(CASE_RADIUS + 1, angle, PUSHER_AXIS_Z), PUSHER_HOLE_RADIUS))
        machining.append(cylinder(radial_point(SPOT_FACE_DISTANCE, angle, PUSHER_AXIS_Z),
                                  radial_point(CASE_RADIUS + 2, angle, PUSHER_AXIS_Z), SPOT_FACE_RADIUS))
    machining += usb_port_cutters()
    cut_with_tools(component, body, machining, "Bore, pusher pockets and USB-C port")
    return component


def radial_stadium(angle_deg, inner_radius, outer_radius, width, height, z):
    """A radial hole with a stadium cross-section, rounded at its two ends across the width."""
    straight = width - height
    centre_offset = straight / 2
    side = math.radians(angle_deg + 90)
    shapes = [radial_box(angle_deg, inner_radius, outer_radius, straight, z - height / 2, z + height / 2)]
    for sign in (1, -1):
        dx, dy = sign * centre_offset * math.cos(side), sign * centre_offset * math.sin(side)
        start, end = radial_point(inner_radius, angle_deg, z), radial_point(outer_radius, angle_deg, z)
        shapes.append(adsk.fusion.TemporaryBRepManager.get().createCylinderOrCone(
            adsk.core.Point3D.create(start.x + mm(dx), start.y + mm(dy), start.z), mm(height / 2),
            adsk.core.Point3D.create(end.x + mm(dx), end.y + mm(dy), end.z), mm(height / 2)))
    return shapes


def usb_port_cutters():
    channel_outer = USB_MOUTH_RADIUS + USB_CHANNEL_CLEARANCE
    wall_outer = channel_outer + USB_PORT_WALL
    shell_width, shell_height = USB_SHELL_SIZE
    channel = radial_box(USB_ANGLE_DEG, BORE_RADIUS - CUTTER_OVERLAP, channel_outer,
                         shell_width + 2 * USB_CHANNEL_CLEARANCE,
                         CASEBACK_TOP_Z - 1, USB_AXIS_Z + shell_height / 2 + USB_CHANNEL_CLEARANCE)
    plug_hole = radial_stadium(USB_ANGLE_DEG, channel_outer - 0.1, wall_outer + 0.1, *USB_PLUG_HOLE, USB_AXIS_Z)
    overmould_pocket = radial_stadium(USB_ANGLE_DEG, wall_outer, CASE_RADIUS + 1, *USB_OVERMOULD_POCKET, USB_AXIS_Z)
    return [channel] + plug_hole + overmould_pocket


def join_rounded_lugs(component, body, lugs, lug_gap_half):
    """Round the lug blocks on their own, join them, then blend them into the case side and round its bottom edge.

    Rounding the lugs after joining them fails in Fusion where the edge rounds run into the root rounds.
    """
    inner_end_y = LUG_PROFILE[0][0]

    def is_on_inner_end(edge):  # The inner end face is buried in the case wall.
        return all(abs(abs(vertex.y) / CM_PER_MM - inner_end_y) < 0.01 for vertex in edge_vertices(edge))

    round_edges(component, [([edge for lug in lugs for edge in lug.edges if not is_on_inner_end(edge)], LUG_EDGE_ROUND)],
                "Lug edge rounds")
    combine(component, body, lugs, adsk.fusion.FeatureOperations.JoinFeatureOperation, "Lugs")

    def is_lug_root(edge):
        return (not is_circle(edge)) and all(
            abs(radius_xy(vertex) - CASE_RADIUS) < 0.05
            and lug_gap_half - 0.05 <= abs(vertex.x) / CM_PER_MM <= lug_gap_half + LUG_THICKNESS + 0.05
            and vertex.z / CM_PER_MM > CASEBACK_TOP_Z - 0.05
            for vertex in edge_vertices(edge))

    round_edges(component, [([edge for edge in body.edges if is_lug_root(edge)], LUG_ROOT_ROUND)], "Lug root rounds")
    round_edges(component, [(circle_edges(body, CASE_RADIUS, CASEBACK_TOP_Z), EDGE_ROUND)], "Bottom edge round")


def build_caseback(assembly):
    component = new_component(assembly, "Caseback").component
    spigot_inner = SPIGOT_RADIUS - SPIGOT_WALL
    groove_depth, groove_width = O_RING_GROOVE
    groove_centre_z = (CASEBACK_TOP_Z + SPIGOT_TOP_Z) / 2
    body = revolve_about_z(component, (
        (0, CASE_BOTTOM_Z), (CASE_RADIUS, CASE_BOTTOM_Z), (CASE_RADIUS, CASEBACK_TOP_Z), (SPIGOT_RADIUS, CASEBACK_TOP_Z),
        (SPIGOT_RADIUS, groove_centre_z - groove_width / 2), (SPIGOT_RADIUS - groove_depth, groove_centre_z - groove_width / 2),
        (SPIGOT_RADIUS - groove_depth, groove_centre_z + groove_width / 2), (SPIGOT_RADIUS, groove_centre_z + groove_width / 2),
        (SPIGOT_RADIUS, SPIGOT_TOP_Z), (spigot_inner, SPIGOT_TOP_Z), (spigot_inner, CASEBACK_TOP_Z),
        (0, CASEBACK_TOP_Z)), "Caseback")
    round_edges(component, [(circle_edges(body, CASE_RADIUS, CASE_BOTTOM_Z), CASEBACK_BOTTOM_ROUND),
                            (circle_edges(body, CASE_RADIUS, CASEBACK_TOP_Z), CASEBACK_TOP_ROUND)], "Edge rounds")

    # The bosses end at the PCB's back face and touch it only inside the copper ring.
    bosses = [screw_column(angle, CASEBACK_TOP_Z - 0.1, 0, BOSS_RADIUS) for angle in SCREW_ANGLES_DEG]
    join_temporary(component, body, bosses, "PCB bosses")

    holes = [screw_column(angle, -TAP_DEPTH, 0.5, M16_TAP_DRILL_RADIUS) for angle in SCREW_ANGLES_DEG]
    reset_x, reset_y = RESET_BUTTON_XY
    holes.append(cylinder(point(reset_x, reset_y, CASE_BOTTOM_Z - 0.5), point(reset_x, reset_y, CASEBACK_TOP_Z + 0.5),
                          RESET_HOLE_RADIUS))
    cut_with_tools(component, body, holes, "Tapped holes and reset hole")
    return component


def build_bezel(assembly):
    component = new_component(assembly, "Bezel").component
    body = revolve_about_z(component, (
        (WINDOW_RADIUS, CRYSTAL_TOP_Z), (CRYSTAL_SEAT_RADIUS, CRYSTAL_TOP_Z), (CRYSTAL_SEAT_RADIUS, BEZEL_BOTTOM_Z),
        (BEZEL_RADIUS, BEZEL_BOTTOM_Z), (BEZEL_RADIUS, BEZEL_TOP_Z), (WINDOW_RADIUS, BEZEL_TOP_Z)), "Bezel")

    claws = []
    for angle in SCREW_ANGLES_DEG:
        claws.append(radial_box(angle, SCREW_CIRCLE_RADIUS, WINDOW_RADIUS + 0.5, CLAW_WIDTH, CRYSTAL_TOP_Z, BEZEL_TOP_Z))
        claws.append(screw_column(angle, CRYSTAL_TOP_Z, BEZEL_TOP_Z, CLAW_END_RADIUS))
        claws.append(screw_column(angle, STANDOFF_TOP_Z, CRYSTAL_TOP_Z + 0.1, CLAW_BOSS_RADIUS))
    join_temporary(component, body, claws, "Screw claws")

    holes = [screw_column(angle, STANDOFF_TOP_Z - 0.5, BEZEL_TOP_Z + 0.5, M16_CLEARANCE_RADIUS) for angle in SCREW_ANGLES_DEG]
    cut_with_tools(component, body, holes, "Screw holes")

    round_edges(component, [(vertical_edges(body, WINDOW_RADIUS - 0.3, WINDOW_RADIUS + 0.3), CLAW_ROOT_ROUND)],
                "Claw root rounds")
    top_face = planar_face_at(body, BEZEL_TOP_Z)
    window_loop = max((loop for loop in top_face.loops if not loop.isOuter), key=loop_length)
    outer_loop = next(loop for loop in top_face.loops if loop.isOuter)
    bottom_face = planar_face_at(body, BEZEL_BOTTOM_Z)
    round_edges(component, [
        (list(window_loop.edges), WINDOW_ROUND),
        (list(outer_loop.edges), BEZEL_TOP_ROUND),
        (list(next(loop for loop in bottom_face.loops if loop.isOuter).edges), EDGE_ROUND)],
        "Top and bottom edge rounds")
    return component


def build_crystal(assembly):
    component = new_component(assembly, "Crystal").component
    body = revolve_about_z(component, ((0, CRYSTAL_BOTTOM_Z), (CRYSTAL_RADIUS, CRYSTAL_BOTTOM_Z),
                                       (CRYSTAL_RADIUS, CRYSTAL_TOP_Z), (0, CRYSTAL_TOP_Z)), "Crystal")
    holes = [screw_column(angle, CRYSTAL_BOTTOM_Z - 0.5, CRYSTAL_TOP_Z + 0.5, CRYSTAL_HOLE_RADIUS)
             for angle in SCREW_ANGLES_DEG]
    cut_with_tools(component, body, holes, "Claw boss holes")
    return component


def build_pusher(assembly):
    """One pusher, plunger and cap, modelled at 3 o'clock in place and turned to each button by `place_parts`."""
    component = new_component(assembly, "Pusher").component
    block_thickness, block_width = PUSHER_BLOCK
    block_outer = PUSHER_POCKET_OUTER_RADIUS
    block_inner = block_outer - block_thickness
    block_bottom = PUSHER_AXIS_Z - PUSHER_STEM_RADIUS
    block_top = BUTTON_AXIS_Z + PUSHER_STEM_RADIUS
    cap_inner = SPOT_FACE_DISTANCE + PUSHER_TRAVEL
    cap_outer = cap_inner + PUSHER_CAP_THICKNESS
    manager = adsk.fusion.TemporaryBRepManager.get()

    plunger = union_all([
        manager.createCylinderOrCone(point(PUSHER_TIP_RADIUS, 0, BUTTON_AXIS_Z), mm(PUSHER_STEM_RADIUS - 0.2),
                                     point(PUSHER_TIP_RADIUS + 0.2, 0, BUTTON_AXIS_Z), mm(PUSHER_STEM_RADIUS)),
        cylinder(point(PUSHER_TIP_RADIUS + 0.2, 0, BUTTON_AXIS_Z), point(block_inner + 0.1, 0, BUTTON_AXIS_Z),
                 PUSHER_STEM_RADIUS),
        box(point((block_inner + block_outer) / 2, 0, (block_bottom + block_top) / 2), 0,
            block_thickness, block_width, block_top - block_bottom),
        cylinder(point(block_outer - 0.1, 0, PUSHER_AXIS_Z), point(cap_inner + PUSHER_CAP_THREAD_DEPTH, 0, PUSHER_AXIS_Z),
                 PUSHER_STEM_RADIUS)])
    cap = union_all([
        cylinder(point(cap_inner, 0, PUSHER_AXIS_Z), point(cap_outer - 0.5, 0, PUSHER_AXIS_Z), PUSHER_CAP_RADIUS),
        manager.createCylinderOrCone(point(cap_outer - 0.5, 0, PUSHER_AXIS_Z), mm(PUSHER_CAP_RADIUS),
                                     point(cap_outer, 0, PUSHER_AXIS_Z), mm(PUSHER_CAP_RADIUS - 0.5))])
    manager.booleanOperation(cap, cylinder(point(cap_inner - 0.1, 0, PUSHER_AXIS_Z),
                                           point(cap_inner + PUSHER_CAP_THREAD_DEPTH, 0, PUSHER_AXIS_Z), PUSHER_STEM_RADIUS),
                             adsk.fusion.BooleanTypes.DifferenceBooleanType)
    plunger_body, cap_body = add_temporary_bodies(component, [plunger, cap], "Plunger and cap")
    plunger_body.name = "Plunger"
    cap_body.name = "Cap"
    return component


def build_standoffs(assembly):
    component = new_component(assembly, "Standoffs").component
    standoffs = [tube(screw_point(angle, PCB_TOP_Z), screw_point(angle, STANDOFF_TOP_Z), STANDOFF_RADIUS,
                      M16_TAP_DRILL_RADIUS) for angle in SCREW_ANGLES_DEG]
    for body in add_temporary_bodies(component, standoffs, "Standoffs"):
        body.name = "Standoff M1.6 F-F Ø3 × 4"
    return component


def build_battery(assembly):
    component = new_component(assembly, "Battery (reference)").component
    length, width, thickness = BATTERY_SIZE
    battery_bottom_z = CASEBACK_TOP_Z + BATTERY_FOAM
    battery = box(point(0, BATTERY_CENTRE_Y, battery_bottom_z + thickness / 2), 0, length, width, thickness)
    add_temporary_bodies(component, [battery], "Battery")[0].name = "LiPo 40 mAh"
    return component


def build_fasteners(assembly):
    """Set screws through the board and screws through the claws, as plain cylinders for the fit check."""
    set_screws = new_component(assembly, "Set screws (reference)").component
    bodies = add_temporary_bodies(set_screws, [
        screw_column(angle, SET_SCREW_BOTTOM_Z, SET_SCREW_BOTTOM_Z + SET_SCREW_LENGTH, 0.8) for angle in SCREW_ANGLES_DEG],
        "M1.6 set screws")
    for body in bodies:
        body.name = "Set screw M1.6 × 6"
    screws = new_component(assembly, "Screws (reference)").component
    bodies = add_temporary_bodies(screws, [
        union_all([screw_column(angle, BEZEL_TOP_Z - SCREW_LENGTH, BEZEL_TOP_Z, 0.8),
                   screw_column(angle, BEZEL_TOP_Z, BEZEL_TOP_Z + SCREW_HEAD_HEIGHT, SCREW_HEAD_RADIUS)])
        for angle in SCREW_ANGLES_DEG], "M1.6 screws")
    for body in bodies:
        body.name = "Screw M1.6 × 5"


def occurrences_of(assembly, component_name):
    return [assembly.occurrences.item(index) for index in range(assembly.occurrences.count)
            if assembly.occurrences.item(index).component.name == component_name]


def place_parts(design, assembly_occurrence):
    """Fix every part in place and the pushers at their buttons, then capture the positions.

    The occurrences are added with identity transforms and set afterwards: a transform passed to
    `addExistingComponent` while another occurrence has an uncaptured move is composed with that move.
    Fusion only takes transforms on occurrences seen from the root, hence the assembly-context proxies.
    """
    assembly = assembly_occurrence.component
    pusher_component = occurrences_of(assembly, "Pusher")[0].component
    for _ in BUTTON_ANGLES_DEG[1:]:
        assembly.occurrences.addExistingComponent(pusher_component, adsk.core.Matrix3D.create())
    for index in range(assembly.occurrences.count):
        assembly.occurrences.item(index).createForAssemblyContext(assembly_occurrence).transform2 = adsk.core.Matrix3D.create()
    for occurrence, angle in zip(occurrences_of(assembly, "Pusher"), BUTTON_ANGLES_DEG):
        transform = adsk.core.Matrix3D.create()
        transform.setToRotation(math.radians(angle), adsk.core.Vector3D.create(0, 0, 1), adsk.core.Point3D.create(0, 0, 0))
        occurrence.createForAssemblyContext(assembly_occurrence).transform2 = transform
    if design.snapshots.hasPendingSnapshot:
        design.snapshots.add()


def library_item(collection, name):
    """Look an item up by name; `itemByName` raises instead of returning None when it is missing."""
    return next((item for item in collection if item.name == name), None)


def apply_finishes(app, assembly):
    """Set physical materials for mass properties and a satin titanium look; skips any the library lacks."""
    materials = app.materialLibraries.itemByName("Fusion Material Library").materials
    appearances = app.materialLibraries.itemByName("Fusion Appearance Library").appearances
    titanium = library_item(materials, "Titanium 6Al-4V")  # Grade 5: the thin walls need its strength.
    satin = library_item(appearances, "Titanium - Satin")
    steel = library_item(materials, "Stainless Steel 316L")
    glass = library_item(materials, "Glass")
    finishes = {"Mid-case": (titanium, satin), "Caseback": (titanium, satin), "Bezel": (titanium, satin),
                "Standoffs": (steel, None), "Pusher": (steel, None),
                "Crystal": (glass, library_item(appearances, "Glass (Clear)")),
                "Set screws (reference)": (steel, None), "Screws (reference)": (steel, None)}
    for index in range(assembly.occurrences.count):
        component = assembly.occurrences.item(index).component
        material, appearance = finishes.get(component.name, (None, None))
        if material:
            component.material = material
        if appearance:
            for body in component.bRepBodies:
                body.appearance = appearance


def run(_context: str):
    app = adsk.core.Application.get()
    design = adsk.fusion.Design.cast(app.activeProduct)
    if design is None:
        raise RuntimeError("Open a Fusion design that holds the imported PCB first.")
    design.designType = adsk.fusion.DesignTypes.ParametricDesignType

    remove_generated_components(design)
    group_pcb_occurrences(design)
    hide_unfitted_pcb_parts(design)
    assembly_occurrence = new_component(design.rootComponent, CASE_ASSEMBLY)
    assembly = assembly_occurrence.component
    build_caseback(assembly)
    build_mid_case(assembly)
    build_bezel(assembly)
    build_crystal(assembly)
    build_pusher(assembly)
    build_standoffs(assembly)
    build_battery(assembly)
    build_fasteners(assembly)
    place_parts(design, assembly_occurrence)
    apply_finishes(app, assembly)
    print("Watch height:", round(BEZEL_TOP_Z - CASE_BOTTOM_Z, 2), "mm at the bezel,",
          round(BEZEL_TOP_Z + SCREW_HEAD_HEIGHT - CASE_BOTTOM_Z, 2), "mm over the screw heads; diameter",
          2 * BEZEL_RADIUS, "mm")
