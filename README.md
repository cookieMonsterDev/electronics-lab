# Electronics lab

Personal hardware projects: schematics, PCBs, parts lists and the notes needed to
build them again.

## Projects

| Project                                                  | Summary                                                                                                                           | Status        |
| -------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------- | ------------- |
| [7-segment wrist watch](projects/7-segment-wrist-watch/) | 42 mm round watch with 4 red 7-segment digits, a HIGHLIGHTING light bar, 4 side buttons, LiPo charging and programming over USB-C | PCB routed, not yet ordered |

## Layout

Each project lives in `projects/<project-name>/` (kebab-case) with the same structure:

```
projects/<project-name>/
├── README.md        what it is, specification, board layout, status, checks before ordering
├── docs/            how the circuit works, pin maps, assembly and bring-up notes
├── hardware/
│   ├── bom.csv      parts list: designators, values, manufacturer and LCSC numbers
│   ├── netlist.net  netlist exported from the schematic
│   ├── 3d/          STEP model of the assembled board
│   └── fabrication/ Gerber, pick-and-place and BOM files as sent to the manufacturer
└── scripts/         scripts that generate or check the design, with their own README
```

Leave out folders a project does not need. Firmware, when a project has it, goes in
`firmware/`.

## Conventions

- Parts are chosen from the LCSC/JLCPCB catalogue, so the BOM can be assembled by
  JLCPCB. `bom.csv` lists the LCSC part number for every line.
- EDA projects stay in their tool (EasyEDA Pro so far). The repository keeps what is
  needed to review, order and rebuild them: netlists, BOMs, fabrication outputs and
  scripts.
- Generated files go in `build/` and are not committed.

## Getting started

Each project's README says what it is and what state it is in; start there. To build or
test something, see the project's own READMEs, for example
[`firmware/`](projects/7-segment-wrist-watch/firmware/README.md) and
[`scripts/`](projects/7-segment-wrist-watch/scripts/README.md) for the watch.

## Contributing

Issues and pull requests are welcome. [`CONTRIBUTING.md`](CONTRIBUTING.md) lists the
tools each part needs, how to build and test, and the commit style.

## Licence

[MIT](LICENSE). Third-party material keeps its own terms and is not covered by it:

- **three.js r147** (`three.min.js`, `OrbitControls.js`, `RoomEnvironment.js`), inlined
  in the watch's `docs/watch-preview.html`: MIT, Copyright 2010-2022 Three.js Authors.
  The notice stays in the file.
- **CMSIS headers** (ST `cmsis_device_l0` v1.9.4, Arm `CMSIS_5` 5.9.0): downloaded into
  `firmware/build/` by `make` and not committed. Apache-2.0, under each repository's
  licence.
- **Fonts** Chakra Petch and Inter: loaded from Google Fonts by the preview page and not
  committed. SIL Open Font License 1.1.
- **Part footprints, symbols and 3D models** from the EasyEDA/LCSC libraries. They are
  inside the STEP models, fabrication files, netlists and PCB pictures, and stay under
  the EasyEDA/LCSC library terms.
- **Part data** (pinouts, ratings, part numbers) comes from manufacturer datasheets and
  LCSC listings. No datasheets are committed.
