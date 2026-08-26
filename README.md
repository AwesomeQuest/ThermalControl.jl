# ThermalControl.jl

A Julia/CImGui interface for closed-loop temperature control using a FLIR Lepton 2 thermal camera and an Arduino Nano H-bridge (TEC driver).

The camera provides the feedback, the Arduino drives the TEC, and the GUI lets you click on the live feed to choose the point being controlled.

## What it does

- **Live thermal feed** from a Lepton 2 camera (V4L2 `/dev/videoN`, 80×60 Y16 radiometric).
- **Click-to-select control point**: click anywhere on the feed to set the controlled pixel; the setpoint is reset to that pixel's current temperature.
- **PID temperature control** with adjustable gains, polarity, and deadband.
- **Auto-tune** using a step-response / IMC method.
- **One-click FFC** (flat-field correction) with automatic stream stop/restart.
- **Calibration UI**: single-point capture, two-point upgrade, or manual offset/gain entry.
- **Safety guards**:
  - Over-temperature shutdown if any scene pixel exceeds the configured limit (default 70 °C).
  - Feed-loss watchdog disables control if the camera stops producing frames.
  - "LOST CONTROL" warning if the Arduino stops responding.
- **Session persistence**: device selection, setpoint, PID gains, calibration, and UI settings are saved to `imgui.ini`.

## OS support

| OS      | Status | Notes |
|---------|--------|-------|
| Linux   | Primary / tested | V4L2 capture; USB CCI for FFC and camera state. |
| Windows | Possible, not tested | Requires building `deps/purethermal_mf.dll` (see Windows section). |
| macOS   | Not supported | No V4L2 or Media Foundation capture path. |

> The V4L2 ioctl ABI constants in the bundled Lepton2 driver are hard-coded for **Linux x86_64**. They are stable across kernels but will not work on ARM or 32-bit systems without regenerating them.

## Installation

The package is not registered. Install directly from GitHub:

```julia
using Pkg
Pkg.add(url="https://github.com/YOUR_USERNAME/ThermalControl.jl")
```

Then instantiate the environment:

```julia
using Pkg
Pkg.instantiate()
```

Lepton2 is bundled inside this package, so no separate Lepton2 installation is needed.

### Install as a Julia app

You can also install ThermalControl as a command-line app. This creates a `thermcont` launcher in `~/.julia/bin`:

```julia
using Pkg
Pkg.Apps.add(url="https://github.com/YOUR_USERNAME/ThermalControl.jl")
```

Make sure `~/.julia/bin` is in your PATH, then run:

```bash
thermcont           # Linux / macOS
thermcont.bat       # Windows
```

The app entry automatically passes `--threads=auto` (configured in `Project.toml`).

To update the app later:

```julia
using Pkg
Pkg.Apps.update("ThermalControl")
```

### System dependencies (Linux)

The following libraries must be present. They are standard on most Linux distributions:

- `libc.so.6`
- `libz.so.1`
- `libusb-1.0` — needed for FFC and camera-state commands.

On Ubuntu/Debian:

```bash
sudo apt-get install libusb-1.0-0
```

Your user must also have access to the video device:

```bash
sudo usermod -aG video $USER
```

USB CCI commands (FFC, camera state queries) usually require `sudo` unless a udev rule grants access to the PureThermal USB device.

## Usage

After installing as an app, make sure `~/.julia/bin` is in your PATH and run:

```bash
thermcont           # Linux / macOS
thermcont.bat       # Windows
```

This launches the GUI. The app is configured to use `--threads=auto`, so camera I/O will not block the GUI.

### Development

If you are running from a local clone instead of the app launcher, use at least 2 threads:

```bash
JULIA_NUM_THREADS=2 julia --project=. -e 'using ThermalControl; (@main)([])'
```

### Typical workflow

1. **Select the camera** in the Camera panel and click **Start camera**.
2. **Calibrate** (required before control):
   - Point the camera at a surface of known temperature.
   - Enter the reference temperature and click **Capture single-point**.
   - Optionally upgrade to two-point with a second reference.
   - Or enter an offset/gain manually and click **Set calibration**.
3. **Click the live feed** to choose the control point. The setpoint resets to the clicked pixel's temperature.
4. **Connect the Arduino** in the Arduino / H-bridge panel.
5. **Adjust PID gains** if desired. Use **Auto-tune** to estimate them from a step response.
6. Check **Enable control**.
7. Adjust the **Setpoint** field to the desired temperature.

### Keyboard / UI notes

- All session state is saved to `imgui.ini` in the project root.
- The over-temperature limit is configurable only by editing `safety_max_temp` in `imgui.ini`.
- The FFC button stops the stream, triggers normalization, sets FFC mode to manual, and restarts the stream.

## Calibration storage

Calibration is stored directly in `imgui.ini`, not in a separate file. If you move to a new machine, copy `imgui.ini` or re-enter the offset/gain.

## Safety behavior

- **Over-temperature**: if any pixel exceeds `safety_max_temp`, "Enable control" is unchecked and the output drops to 0.
- **Feed loss**: if no camera frame arrives for ~2 seconds while control is enabled, control is disabled.
- **Comm failure**: if the Arduino stops responding, a red **LOST CONTROL** banner appears and control is disabled.

## Windows

Windows support is not regularly tested. To use it:

1. Build `deps/purethermal_mf.dll` from `deps/purethermal_mf.c` (Visual Studio or MinGW).
2. Place the DLL in `ThermalControl.jl/deps/purethermal_mf.dll`.
3. Launch the GUI as above.

The bundled `CaptureWindows.jl` will look for the DLL relative to its own file; when bundled inside ThermalControl it checks `ThermalControl.jl/deps/purethermal_mf.dll`.

## Caveats

- The camera stream runs in a separate thread. Do not run with `JULIA_NUM_THREADS=1`.
- Calibration must be loaded before control can be enabled.
- The deadband is there to stop the controller from chasing camera noise (~0.1 °C). Start with 0.05–0.10 °C.
- PID auto-tune performs an open-loop step response and sets the polarity automatically. Make sure the hardware can tolerate the chosen step duty.
- FFC may fail if the camera is busy; the app retries and polls status, but USB access may still require elevated privileges.

## License

MIT — see `LICENSE` if present.
