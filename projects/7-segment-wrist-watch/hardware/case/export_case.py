"""Export the watch case built by `case_generator.py`: part STEP files, assembled and exploded STEP files and renders.

Run it as a Fusion script in the design `case_generator.py` built. It writes next to this file:

- one STEP file per machined or turned part;
- `case-assembled.step` and `case-exploded.step`, the whole `Watch case` component without the PCB;
- `case-assembled-front.png`, `case-assembled-back.png` and `case-exploded.png` in `../../docs/images/`.

The exploded positions are temporary: every part goes back to its assembled place at the end.
"""

import os

import adsk.core
import adsk.fusion

CASE_DIR = os.path.dirname(os.path.abspath(__file__))
IMAGE_DIR = os.path.join(CASE_DIR, "..", "..", "docs", "images")
CM_PER_MM = 0.1

CASE_ASSEMBLY = "Watch case"
PCB_COMPONENT = "PCB"
PART_FILES = {"Mid-case": "mid-case.step", "Caseback": "caseback.step", "Bezel": "bezel.step",
              "Crystal": "crystal.step", "Pusher": "pusher.step"}

# Exploded view: z offset of each component in mm, in assembly order from the bottom up.
EXPLODE_Z = {"Caseback": -18, "Battery (reference)": -10, "Set screws (reference)": -6, PCB_COMPONENT: 0,
             "Standoffs": 6, "Mid-case": 20, "Pusher": 20, "Crystal": 30, "Bezel": 37, "Screws (reference)": 46}
PUSHER_EXPLODE_RADIAL = 6  # The pushers also move straight out of their holes.

IMAGE_SIZE = (1600, 1200)
# Camera eye and target in mm, z up.
VIEWS = {"case-assembled-front.png": ((90, -110, 100), (0, 0, 1)),
         "case-assembled-back.png": ((-90, 110, -80), (0, 0, 1)),
         "case-exploded.png": ((150, -170, 70), (0, 0, 12))}


def mm_point(xyz):
    return adsk.core.Point3D.create(*(value * CM_PER_MM for value in xyz))


def export_step(design, component, path):
    if not design.exportManager.execute(design.exportManager.createSTEPExportOptions(path, component)):
        raise RuntimeError(f"STEP export failed: {path}")
    print("wrote", os.path.relpath(path, CASE_DIR))


def save_view(app, file_name):
    eye, target = VIEWS[file_name]
    app.userInterface.activeSelections.clear()  # A selection is drawn highlighted, even through other parts.
    viewport = app.activeViewport
    camera = viewport.camera
    camera.isSmoothTransition = False
    camera.eye = mm_point(eye)
    camera.target = mm_point(target)
    camera.upVector = adsk.core.Vector3D.create(0, 0, 1)
    viewport.camera = camera
    adsk.doEvents()  # Let the viewport take the new direction, then zoom to the whole model along it.
    viewport.fit()
    viewport.refresh()
    adsk.doEvents()
    path = os.path.join(IMAGE_DIR, file_name)
    if not viewport.saveAsImageFile(path, *IMAGE_SIZE):
        raise RuntimeError(f"Image export failed: {path}")
    print("wrote", os.path.relpath(path, CASE_DIR))


def list_control_items(app, command_id):
    control = adsk.core.ListControlDefinition.cast(app.userInterface.commandDefinitions.itemById(command_id).controlDefinition)
    return list(control.listItems)


def layout_grid_item(app):
    """The "Layout Grid" entry of the Display Settings grid menu, which draws the floor grid over the renders."""
    return next(item for item in list_control_items(app, "ViewLayoutGridCommand") if item.name == "Layout Grid")


def camera_type_items(app):
    """The Display Settings camera menu: Orthographic, Perspective and Perspective with Ortho Faces.

    The renders need Perspective. The API cannot switch an orthographic viewport to perspective by setting
    `Camera.cameraType` ("Camera type must be orthographic for extents"), but this menu can.
    """
    return list_control_items(app, "ViewCameraCommand")


def exploded_transform(occurrence):
    """The occurrence's assembled transform moved up or down, and pushers also out along their own axis."""
    transform = occurrence.transform2.copy()
    offset = adsk.core.Vector3D.create(0, 0, EXPLODE_Z[occurrence.component.name] * CM_PER_MM)
    if occurrence.component.name == "Pusher":
        axis = transform.getAsCoordinateSystem()[1]  # The pusher is modelled along its local x axis.
        axis.scaleBy(PUSHER_EXPLODE_RADIAL * CM_PER_MM)
        offset.add(axis)
    translation = transform.translation
    translation.add(offset)
    transform.translation = translation
    return transform


def run(_context: str):
    app = adsk.core.Application.get()
    design = adsk.fusion.Design.cast(app.activeProduct)
    root = design.rootComponent
    assembly_occurrence = next(occurrence for occurrence in root.occurrences
                               if occurrence.component.name == CASE_ASSEMBLY)
    os.makedirs(IMAGE_DIR, exist_ok=True)
    grid = layout_grid_item(app)
    grid_was_visible = grid.isSelected
    grid.isSelected = False
    camera_items = camera_type_items(app)
    camera_type_before = next(item for item in camera_items if item.isSelected)
    next(item for item in camera_items if item.name == "Perspective").isSelected = True
    try:
        export_all(app, design, root, assembly_occurrence)
    finally:
        grid.isSelected = grid_was_visible
        camera_type_before.isSelected = True


def export_all(app, design, root, assembly_occurrence):
    assembly = assembly_occurrence.component
    for occurrence in assembly.occurrences:
        file_name = PART_FILES.get(occurrence.component.name)
        if file_name and occurrence.name.endswith(":1"):
            export_step(design, occurrence.component, os.path.join(CASE_DIR, file_name))
    export_step(design, assembly, os.path.join(CASE_DIR, "case-assembled.step"))
    save_view(app, "case-assembled-front.png")
    save_view(app, "case-assembled-back.png")

    # Proxies from the root, because Fusion only moves occurrences seen from there.
    moving = [occurrence.createForAssemblyContext(assembly_occurrence) for occurrence in assembly.occurrences]
    moving += [occurrence for occurrence in root.occurrences if occurrence.component.name == PCB_COMPONENT]
    assembled = [(occurrence, occurrence.transform2.copy()) for occurrence in moving]
    try:
        for occurrence, _ in assembled:
            occurrence.transform2 = exploded_transform(occurrence)
        export_step(design, assembly, os.path.join(CASE_DIR, "case-exploded.step"))
        save_view(app, "case-exploded.png")
    finally:
        for occurrence, transform in assembled:
            occurrence.transform2 = transform
        if design.snapshots.hasPendingSnapshot:
            design.snapshots.revertPendingSnapshot()
