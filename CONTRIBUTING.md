# Contributing

Thanks for helping. This is a small personal repository, so please be patient and
kind: assume good intent, keep feedback about the work, and say what you tried and
what you saw. Questions, bug reports, design reviews and pull requests are all welcome.

## Layout

Each project lives in `projects/<project-name>/` with the structure described in the
[README](README.md#layout). Each project's README is the place to start; the folders
inside it have their own READMEs where there is something to build or run.

## Prerequisites

Install only what the part you are changing needs.

| Area                                   | Needs                                                                                                                                                                               |
| -------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Firmware (`firmware/`)                 | `arm-none-eabi-gcc`, `make`, `curl`, `shasum`, and a host C compiler with the address and UB sanitizers for `make test`. `dfu-util` to flash a watch                                |
| Design scripts (`scripts/`)            | EasyEDA Pro desktop client with the Run API Gateway extension, Node.js for the bridge from [`easyeda-api-skill`](https://github.com/easyeda/easyeda-api-skill), Python 3.9+, `curl` |
| User guide PDF (`docs/user-guide/`)    | Google Chrome; set `CHROME` if it is not in the default macOS location                                                                                                              |
| 3D preview (`docs/watch-preview.html`) | A browser with WebGL                                                                                                                                                                |

## Firmware

For the watch, from `projects/7-segment-wrist-watch/firmware`:

```sh
make        # build/watch.bin; the first build downloads the CMSIS headers
make test   # unit tests with the address and UB sanitizers; must pass
make sim    # try the watch in a terminal
```

A change to the watch's behaviour needs a unit test in `tests/watch-tests.c` and an
updated user guide, with the PDF rebuilt by `docs/user-guide/build-pdf.sh`. See the
[firmware README](projects/7-segment-wrist-watch/firmware/README.md) for flashing and
bring-up.

## Design changes

The design scripts build the schematic and PCB in EasyEDA Pro and check the result. The
[scripts README](projects/7-segment-wrist-watch/scripts/README.md) lists what they need
and the steps to rerun them.

Keep the outputs in sync with the design. A change to the circuit or board updates, in
the same pull request:

- `scripts/circuit_spec.py`, the net-level source of truth;
- `hardware/netlist.net`, `hardware/bom.csv` and `hardware/fabrication/`;
- `hardware/3d/` and `docs/images/` when the board looks different;
- `docs/circuit.md` and the project README, including the DRC result and the
  "Before ordering" list.

Run the checks the scripts provide (`check_netlist.py`, `check_pcb_nets.py`, the
placement check in `place_pcb.py` and the DRC) and give their results in the pull
request. Generated files go in `build/` and are not committed.

A new project follows the same layout and gets a row in the README's project table.

## Commits and branches

Commit messages follow [Conventional Commits](https://www.conventionalcommits.org/):

```text
<type>(<optional scope>): <short imperative summary>
```

- Types: `feat`, `fix`, `docs`, `refactor`, `test`, `build`, `chore`.
- The scope is the project or area when it helps, such as `watch` or `firmware`.
- Keep the subject to 64 characters, in the imperative ("add", not "added"), with no
  final period. Put the why in the body.
- One logical change per commit.

Name branches `<type>/<short-description>` in lowercase with hyphens, for example
`fix/firmware-timer-rollover` or `feat/watch-low-battery-warning`.

## Issues and pull requests

Report a problem or propose a change through a GitHub issue; the templates ask for what
helps. For a hardware problem, give the board revision from the caseback marking, the
part designators involved and any measurements or photos.

Keep pull requests to one topic and fill in the checklist in the template.
