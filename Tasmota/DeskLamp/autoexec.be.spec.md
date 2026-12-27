# Shelly DALI Dimmer Gen3 (`autoexec.be`) Specification

## 1. Purpose
This repository/script (`autoexec.be`) runs on a **Shelly DALI Dimmer Gen3 (ESP32-C3)** with **Tasmota**. It provides a **local-only** web UI for controlling track lighting powered by **BOKE DT8 DALI drivers**, replacing Tasmota's default sliders with two custom, throttled sliders injected directly into the main web page.

No external automation server (e.g., Home Assistant) is required.

---

## 2. Hardware & Physical Limits
- **Controller:** Shelly DALI Dimmer Gen3 (flashed with Tasmota for ESP32-C3, Berry enabled).
- **Drivers:** BOKE DT8 DALI track light drivers.
- **Color Temperature (CT) Range:** Linear mapping between:
  - Warm limit: **3000 K** = **370 Mirek**
  - Cool limit: **4000 K** = **146 Mirek**
  - Formula (Kelvin → Mirek):
    ```text
    mirek = int(370 - ((k - 3000) * 224) / 1000)
    ```
  - Clamping: Always clamp `k` to `[3000, 4000]` (and resulting Mirek to `[146, 370]`).
- **Scheduled CT states:** The automation uses three semantic states: `NIGHT_CT_K`,
    `TWILIGHT_CT_K`, and `DAY_CT_K`. Their numeric values are configured once at
    the top of `autoexec.be` and must remain within the physical CT range. The
    hardware limits and the schedule preset values are independent concepts.
- **Brightness Range:** `0` to `100` (integer percentage).
- **Internal Temp Sensor:** Hardware voltage divider is inverted (NTC to GND) relative to Tasmota's default `ADC Temp` assumption. Calibrated via `AdcGpio1 10000,10000,-4000` (negative Beta flips the sign).

---

## 3. Companion Tasmota Configuration
`autoexec.be` assumes the following Tasmota settings are already applied on the device. Do **not** duplicate or override their responsibilities in Berry unless explicitly asked.

- **Physical Wall Switch (rocker/toggle mode):**
  - Input GPIO configured as `Switch1` (not `Button1`).
  - `SetOption114 1` (detaches switch from Tasmota's native `Power` handler).
  - `SwitchMode1 1` (Follow mode: closed = `1`, open = `0`; use `2` if physically inverted).
  - `Rule1` maps switch state directly to broadcast DALI power (preserves last brightness and CT):
    ```text
    Rule1 ON Switch1#State=1 DO DaliPower0 1 ENDON ON Switch1#State=0 DO DaliPower0 0 ENDON
    Rule1 1
    ```
- **Hidden Built-in Sliders:**
  - `DaliBS 0` (hides built-in broadcast `B` slider)
  - `DaliGroupSliders 0` (hides `G1`/`G2` group sliders)
  - `DaliLight 0` (hides native single-channel light slider, if desired)
- **Networking / Port Forwarding (Double-NAT):**
  - `SetOption128 1` (required when accessed through a port-forwarded router so Tasmota does not drop subpages and API calls with `Referer ... denied` / `ERR_EMPTY_RESPONSE`).
  - *Security note:* Disabling the `Referer` check exposes HTTP `GET` endpoints to CSRF from local browsers unless `WebPassword` is set.
- **Time / Timezone (Estonia, optional for future scheduling):**
  - `Timezone 99; TimeStd 0,0,10,1,4,120; TimeDst 0,0,3,1,3,180`
  - Tasmota syncs via NTP on boot and hourly while Wi-Fi is up.
  - `Latitude` and `Longitude` must be configured with the light's physical location.
    Automatic CT scheduling relies on Tasmota's built-in sunrise/sunset
    calculation, and Tasmota requires both coordinates for that calculation.

---

## 4. `autoexec.be` Architecture

### Class & Lifecycle
- Defines class `DaliSliders` and registers a single instance via `tasmota.add_driver(dali_sliders)`.
- File **must** be placed in the root filesystem as `/autoexec.be` (lowercase, no `.txt` extension).
- In-memory state:
  - `self.dim`: integer `0..100` (default `50`, replaced at startup by the actual level read from lamp short address 1 when available)
  - `self.ct_k`: integer within the physical CT range (initially the twilight state)
  - `self.min_ct_k` / `self.max_ct_k`: physical lamp limits
  - `self.warm_mirek` / `self.cool_mirek`: Mirek values corresponding to the physical limits
  - `self.night_ct_k` / `self.twilight_ct_k` / `self.day_ct_k`: validated copies of the three configured schedule presets

### Methods & Responsibilities
- `init()` — initializes the physical CT limits, validates the three state presets, and initializes `dim` and `ct_k`.
- `configured_ct_k(name, k)` — validates a scheduled state once during startup and clamps it to the physical range with a warning if necessary.
- `clamp_ct_k(k)` — constrains arbitrary CT input and scheduled state values to the physical lamp limits.
- `k_to_mirek(k)` — clamps Kelvin to `3000..4000` and linearly maps to Mirek `370..146`.
- `set_dim(percent)` — clamps `percent` to `0..100`, stores `self.dim`, sends:
  ```text
  DaliDimmer0 <p>
  ```
- `read_dim_from_lamp()` — queries lamp Tasmota short address 1 with DALI
  `QUERY ACTUAL LEVEL`:
  ```text
  DaliQuery 0x01,0xA0
  ```
  Valid DALI levels (`0..254`) are rounded to the UI's `0..100%` range. `255`
  (`MASK`) and a `-1` timeout are treated as unavailable rather than as real
  brightness values.
- `set_ct_k(k)` — clamps `k` to `3000..4000`, stores `self.ct_k`, converts to Mirek `m`, sends:
  ```text
  Backlog DaliSend8 0xFF,0xE7,<m>; DaliSend8 0xFF,0xE2
  ```
- `refresh_sun_times(day)` — reads the current local sunrise and sunset from `Status 7`
  once per day. It depends on configured Tasmota `Latitude` and `Longitude`.
- `scheduled_ct_at(minute)` — returns the configured night, twilight, or day CT for the current sun/clock state.
- `transition_ct(minute, center)` — linearly interpolates a changed boundary across 30 minutes centered on `center`.
- `automatic_ct(minute)` — combines sunrise, sunset, 08:00, and 22:00 transitions, selecting the lower CT when transition windows overlap.
- `every_second()` — retries the startup brightness query up to five times, then
  checks the current local minute, updates CT once per minute, and avoids sending
  an unchanged CT command.
- `web_add_main_button()` — injects HTML/CSS/JS into Tasmota's main page:
  1. **Brightness slider (top):** dark-to-white gradient, `0`–`100`, live `%` readout.
  2. **CT slider (bottom):** warm-to-cool gradient (`#ffb347` → `#cfe2ff`), runs left-to-right across the physical CT range, with live Kelvin **and** Mirek readouts.
- `web_add_handler()` — registers HTTP endpoints:
  - `GET /dimset?p=<0..100>` → `handle_dimset()` → returns updated `dim` string (or `"err"`).
  - `GET /ctset?k=<physical CT range>` → `handle_ctset()` → returns updated `ct_k` string (or `"err"`).
- Both HTTP handlers guard execution with `if !webserver.check_privileged_access() return nil end`.

---

## 5. Critical Quirks & Rules for Code Changes

1. **Berry String Concatenation (Strict):**
   - **DO NOT** concatenate adjacent `f"..."` strings across lines in Berry. It fails at boot with:
     ```text
     BRY: failed to load '/autoexec.be' (syntax_error - expected ')' before 'format')
     ```
   - **ALWAYS** build multi-line HTML/JS strings using plain quoted strings joined with `+` and explicit `str(...)` conversions.

2. **DALI Bus & HTTP Throttling:**
   - **Brightness (`DaliDimmer0`)** is a single short frame (~15 ms). Throttle `oninput` calls to **≥ 100 ms** (`150 ms` if stutter occurs).
   - **CT (`DaliSend8 0xFF,0xE7,<m>; DaliSend8 0xFF,0xE2`)** is a multi-step sequence (~250–350 ms total). Throttle `oninput` calls to **≥ 400 ms** (`500 ms` if delayed catch-up occurs).
   - **Always keep both `oninput` (throttled live updates) and `onchange` (unthrottled final value on release)** so the lights track smoothly while dragging and land accurately when released.
   - Do **not** fire unthrottled `fetch()` on every `oninput` event; it will queue up Tasmota's `Backlog` and lag or destabilize the bus.

3. **Do Not Use Default Tasmota Light State Machine for CT:**
   - Always use the verified broadcast sequence `Backlog DaliSend8 0xFF,0xE7,<m>; DaliSend8 0xFF,0xE2`.
   - Do not rewrite CT control to depend on Tasmota's native CT/Light engine unless explicitly requested and re-verified against the BOKE drivers.

4. **Preserve UI Slider Direction:**
   - Brightness: `0%` (left) → `100%` (right).
   - CT: `3000 K` / `370 Mirek` (left, warm) → `4000 K` / `146 Mirek` (right, cool).
   - JS Mirek preview formula must match Berry's `k_to_mirek`:
     ```js
     Math.round(370 - ((v - 3000) / 1000) * 224)
     ```

5. **Keep Wall Switch Independent:**
   - The physical switch uses `DaliPower0 1` / `0`. Changes to `autoexec.be` must not break or interfere with `Rule1`.

6. **Tasmota Web UI Safety:**
   - Do not remove `webserver.check_privileged_access()` from custom route handlers.
   - Keep embedded JS minimal and dependency-free (no external CDNs/fonts; device runs local-only).

---

## 6. Automatic Scheduling & Known Limitations
- **Brightness recovery after restart:** `dim` starts at `50` only as a fallback. The script queries lamp short address 1 up to five times and synchronizes the displayed brightness when a valid DALI response is available.
- **No CT persistence across reboots:** `ct_k` initializes to the configured twilight state before the automatic scheduler sends the current scheduled value.
- **Automatic CT scheduling target:** Use local sunrise/sunset and clock time to select the target CT:
  - While the sun is above the horizon: **day CT**.
  - After sunset, between 08:00 and 22:00 local time: **twilight CT**.
  - Otherwise: **night CT**.
- **Transition behavior:** Each target change is linearly interpolated across a 30-minute window centered on the boundary:
  - Start 15 minutes before the boundary.
  - Reach the new target 15 minutes after the boundary.
  - Update no more frequently than once per minute, because the DALI light controllers provide their own approximately 1-second fade and smaller CT changes are not perceptible.
- **Overlapping transition precedence:** When transitions overlap, the lower CT target takes precedence. For example, with sunset at 21:50, the day → twilight transition begins at 21:35, but the transition toward night CT begins at 21:45 and takes over. If sunset is after 22:00, the transition goes directly from day CT to night CT.
- **Manual control interaction:** The scheduler is authoritative and may move the web CT slider value while automatic control runs. Manual override/suspension behavior is intentionally deferred.
- **Startup behavior:** Trust Tasmota's reported local time. Once NTP synchronization completes, the scheduler can quickly correct the CT to the value appropriate for the current time.
- **No external polling/sync:** The UI does not poll the device for changes triggered by other clients or rules.

---

## 7. Verification Checklist (After Any Edit)
1. Save as `/autoexec.be` via **Consoles → Manage File system**.
2. Reboot (`Restart 1`) or run `load("autoexec.be")` in **Consoles → Berry Scripting Console**.
3. Confirm **no `BRY: failed to load` or `BRY: Exception>`** appears in the console.
4. Hard-refresh the main page (`Ctrl+F5`) and verify:
   - Brightness slider (`0–100%`) sits above CT slider (`3000–4000 K`).
   - After startup, the brightness slider reports the actual level of lamp short address 1 rather than remaining at its 50% fallback.
   - The CT slider remains visible for debugging; automatic updates do not require adding or removing UI controls.
   - Dragging updates values smoothly without laggy backlog buildup.
   - Releasing CT sends `Backlog DaliSend8 0xFF,0xE7,<m>; DaliSend8 0xFF,0xE2` and returns `{"DaliSend":"Done"}`.
   - Flipping the physical wall switch toggles power without resetting CT.
5. Verify automatic CT behavior with the console-reported sunrise/sunset:
   - A transition is centered on each applicable boundary and lasts 30 minutes.
   - CT changes are sent at most once per minute, and unchanged values do not trigger DALI commands.
   - For a 21:50 sunset, the day-to-twilight ramp begins at 21:35, the lower twilight-to-night ramp takes precedence from 21:45, and CT reaches night CT at 22:15.
   - When sunset is after 22:00, CT transitions directly from day CT to night CT around sunset.