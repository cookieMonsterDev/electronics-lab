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
