# Circuit spec for the 42 mm round 7-segment wrist watch.
# Each part: designator -> (LCSC id, sch x, sch y, {pin number: net}).
# Schematic units are 0.01 inch.

R100, R200, R1K, R10K, R100K, R1M, R5K1 = "C25076", "C25087", "C11702", "C25744", "C25741", "C26083", "C25905"
C100N, C1U, C4U7, C18P = "C1525", "C52923", "C19666", "C1549"


def two(lcsc, x, y, n1, n2):
    return (lcsc, x, y, {"1": n1, "2": n2})


SEG_PINS = {"7": "A", "6": "B", "4": "C", "2": "D", "1": "E", "9": "F", "10": "G"}


def display(x, y, cathode):
    pins = {num: f"SEG_{seg}" for num, seg in SEG_PINS.items()}
    pins["3"] = cathode
    pins["8"] = cathode
    return ("C698188", x, y, pins)


PARTS = {
    # --- USB-C input, protection, charger, power path ---
    # USB-C with all-SMD shell tabs (13-16), so nothing comes through to the display side.
    "J1": ("C18077642", 100, 720, {
        "A1B12": "GND", "B1A12": "GND", "A4B9": "VBUS", "B4A9": "VBUS",
        "A5": "CC1", "B5": "CC2", "A6": "USB_DP", "B6": "USB_DP", "A7": "USB_DM", "B7": "USB_DM",
        "13": "GND", "14": "GND", "15": "GND", "16": "GND"}),
    "R1": two(R5K1, 240, 760, "CC1", "GND"),
    "R2": two(R5K1, 240, 700, "CC2", "GND"),
    "U4": ("C7519", 380, 720, {"1": "USB_DP", "6": "USB_DP", "3": "USB_DM", "4": "USB_DM", "2": "GND", "5": "VBUS"}),
    "C1": two(C4U7, 520, 780, "VBUS", "GND"),
    "U2": ("C424093", 640, 720, {"4": "VBUS", "2": "GND", "3": "VBAT", "5": "PROG", "1": "CHG_STAT"}),
    "R3": two(R10K, 780, 760, "PROG", "GND"),
    "R4": two(R10K, 780, 700, "CHG_STAT", "CHG_STAT_MCU"),
    "C2": two(C4U7, 900, 780, "VBAT", "GND"),
    "J2": ("C160402", 1020, 720, {"1": "VBAT", "2": "GND"}),
    "D1": ("C64885", 100, 560, {"2": "VBUS", "1": "VSYS"}),
    "Q3": ("C144153", 240, 560, {"1": "VBUS", "2": "VSYS", "3": "VBAT"}),
    "C3": two(C4U7, 380, 600, "VSYS", "GND"),
    "U3": ("C5446", 520, 560, {"3": "VSYS", "1": "GND", "2": "3V3"}),
    "C4": two(C4U7, 660, 600, "3V3", "GND"),
    "R5": two(R1M, 780, 620, "VBAT", "VBAT_SENSE"),
    "R6": two(R1M, 900, 620, "VBAT_SENSE", "GND"),
    "C12": two(C100N, 1020, 620, "VBAT_SENSE", "GND"),
    "R7": two(R100K, 780, 540, "VBUS", "USB_DET"),
    "R8": two(R100K, 900, 540, "USB_DET", "GND"),
    # --- MCU and support ---
    # STM32L072CZU6 (UFQFPN48): its ROM bootloader supports crystal-less USB DFU (ST AN2606).
    "U1": ("C529427", 150, 310, {
        "1": "3V3", "24": "3V3", "48": "3V3", "9": "3V3", "36": "3V3",  # VDD, VDDA, VDD_USB
        "8": "GND", "23": "GND", "35": "GND", "47": "GND", "49": "GND",  # VSSA, VSS, exposed pad
        "3": "LSE_IN", "4": "LSE_OUT", "7": "NRST", "44": "BTN1",  # PC14, PC15, NRST, BOOT0
        "10": "MCU_A", "11": "MCU_B", "12": "MCU_C", "13": "MCU_D",  # PA0-PA3
        "14": "MCU_E", "15": "MCU_F", "16": "MCU_G", "17": "VBAT_SENSE",  # PA4-PA7
        "18": "BTN1", "19": "BTN2", "20": "BTN3", "39": "BTN4",  # PB0, PB1, PB2, PB3
        "28": "HILITE2", "29": "COLON", "30": "HILITE", "31": "CHG_STAT_MCU",  # PB15, PA8, PA9, PA10
        "32": "USB_DM", "33": "USB_DP", "34": "SWDIO", "37": "SWCLK", "38": "USB_DET",  # PA11-PA15
        "40": "DIG1", "41": "DIG2", "42": "DIG3", "43": "DIG4"}),  # PB4-PB7
    "C5": two(C100N, 380, 430, "3V3", "GND"),
    "C6": two(C100N, 380, 380, "3V3", "GND"),
    "C7": two(C100N, 380, 330, "3V3", "GND"),
    "C8": two(C1U, 380, 280, "3V3", "GND"),
    "C13": two(C100N, 380, 230, "3V3", "GND"),
    "X1": two("C32346", 520, 230, "LSE_IN", "LSE_OUT"),
    # X1 needs CL = 12.5 pF: 2 x (12.5 pF - about 3.5 pF of pin and board stray) = 18 pF each.
    "C10": two(C18P, 520, 330, "LSE_IN", "GND"),
    "C11": two(C18P, 520, 280, "LSE_OUT", "GND"),
    "R10": two(R10K, 520, 430, "BTN1", "GND"),
    "C9": two(C100N, 520, 380, "NRST", "GND"),
    "SW1": ("C110293", 680, 420, {"1": "3V3", "3": "3V3", "2": "BTN1"}),
    "SW2": ("C110293", 820, 420, {"1": "GND", "3": "GND", "2": "BTN2"}),
    "SW3": two("C49234124", 650, 220, "NRST", "GND"),
    "SW4": ("C110293", 960, 420, {"1": "GND", "3": "GND", "2": "BTN3"}),
    "SW5": ("C110293", 1100, 420, {"1": "GND", "3": "GND", "2": "BTN4"}),
    # --- Display: 4 digits, segment resistors, digit switches, colon, highlight ---
    "DS1": display(120, 130, "CAT1"),
    "DS2": display(330, 130, "CAT2"),
    "DS3": display(120, 50, "CAT3"),
    "DS4": display(330, 50, "CAT4"),
    "Q1": ("C2961242", 650, 360, {"1": "GND", "2": "DIG1", "6": "CAT1", "3": "CAT2", "4": "GND", "5": "DIG2"}),
    "Q2": ("C2961242", 650, 280, {"1": "GND", "2": "DIG3", "6": "CAT3", "3": "CAT4", "4": "GND", "5": "DIG4"}),
    "R18": two(R1K, 780, 370, "COLON", "COLON_A1"),
    "D2": ("C2286", 900, 380, {"1": "COLON_A1", "2": "GND"}),
    "R19": two(R1K, 780, 330, "COLON", "COLON_A2"),
    "D3": ("C2286", 900, 320, {"1": "COLON_A2", "2": "GND"}),
    # Highlighting LEDs: J3 (right end) and J4 (left end) are 2-pin 2.54 mm pad pairs for
    # hand-fitted LEDs (not assembled). Each LED has its own resistor, MOSFET and MCU pin.
    "R20": two(R100, 780, 290, "3V3", "HL_A"),
    "J3": ("C492401", 900, 270, {"1": "HL_A", "2": "HL_K"}),
    "Q4": ("C8545", 1050, 350, {"1": "HILITE", "2": "GND", "3": "HL_K"}),
    "R21": two(R100K, 1050, 300, "HILITE", "GND"),
    "R22": two(R100, 780, 250, "3V3", "HL_A2"),
    "J4": ("C492401", 900, 220, {"1": "HL_A2", "2": "HL_K2"}),
    "Q5": ("C8545", 1050, 250, {"1": "HILITE2", "2": "GND", "3": "HL_K2"}),
    "R23": two(R100K, 1050, 210, "HILITE2", "GND"),
}
for i, seg in enumerate("ABCDEFG"):
    PARTS[f"R{11 + i}"] = two(R200, 260 + i * 130, 490, f"MCU_{seg}", f"SEG_{seg}")

# Parts kept off the assembly BOM (hand-soldered by the user).
NO_BOM = {"J3", "J4"}

# Parts placed from a project-library device instead of the LCSC lookup: designator ->
# (library uuid, device uuid). DS1 uses a copy of the KCSC02-105 device whose footprint has
# pin 1 notched around the peg hole of the USB-C connector J1 underneath it (both parts are
# fixed in the layout). The project library's uuid is the EasyEDA project's uuid.
PROJECT_LIBRARY = "5ddac75a731ae6025018dc3170c778636c92640fb322ce6bbc7051e1fd5467e4"
DEVICE_OVERRIDES = {"DS1": (PROJECT_LIBRARY, "99ae30915a9a898d")}
