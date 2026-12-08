# Nano20K native-panel video and reset update

The tangLoader build uses a fixed 1498x640 total raster at 57.6 MHz,
1024x600 active, or 60.080107 Hz. HS is active low from x=1184 to 1319.
VS is active high from (1184,602) to (1184,608), aligned with HS.
The former raster was 1536x624 (60.096154 Hz). The 0.0267% refresh reduction
also changes emulation speed by that amount; the clocks themselves stay
21.6 MHz (machine), 64.8 MHz (SDRAM/shell), 57.6 MHz (pixels), and 48 MHz
(USB/audio). The frame is fixed; no alternating line totals.

An output frame spans 359520 machine clocks. Rendered NTSC even/odd frames
need 357368/357364 clocks. Seven real frozen clocks per each of 262
scanlines consume 1834; the frame hold supplies the other 318/322.
Release is at output line 638, with four source rows already captured.

The independent 27 MHz reference qualifies both NES and video PLL locks
for at least 2 ms. Loss of either lock asynchronously reasserts resets.
The machine, fabric and pixel domains release synchronously after 256
local settling edges; USB reset follows fabric readiness. The pixel
CLKDIV uses qualified readiness. USB publication/handoff, hotkeys and the
shell menu latch use the shared resettable interfaces. The additional
fabric-to-machine pad synchronizers and video hold/release handshake are
reset too. The SDRAM reset now belongs to its own fabric clock domain.
This coverage is for the Nano20K tangLoader build, not the legacy Primer.
It does not claim all existing platform state is cleared by a lock loss.

Checks:

- `zsh jsj/sim/run_sim.sh`: pixel comparison in all 12 aspect/filter/overscan combinations.
- `zsh jsj/sim/run_pause.sh`: five pause/resume timing seeds, 640-line frames and genlock recovery.
- `zsh jsj/sim/run_genlock.sh`: exact 8:3 clock ratio, alternating odd-frame shortening, sync geometry, and framebuffer generation tags on every consumed pixel read. Three seeds each check 2457600 reads with no mixed generations, minimum writer lead 4930 machine clocks (about 228 us).
- `zsh jsj/sim/run_reset.sh`: uses the actual top-level reset wiring; both PLL inputs, the 2 ms delay, short lock-loss pulses, and clocks stopped during reset.

Hardware panel/input/audio/menu/save-state acceptance remains necessary.
