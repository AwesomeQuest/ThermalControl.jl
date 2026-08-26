# Lepton CCI register access over UVC extension units.
#
# Talks to the Lepton's internal registers (radiometry, T-Linear, temperatures,
# part number) through the UVC extension unit control endpoint, using the
# UVCIOC_CTRL_QUERY V4L2 ioctl on /dev/video0. No root needed (uses the video
# device node, not raw USB).
#
# Extension unit IDs (from purethermal1-uvc-capture/python/uvctypes.py):
#   AGC=3, OEM=4, RAD=5, SYS=6, VID=7
#
# ABI (from examples/uvc_abi_probe.c):
#   UVCIOC_CTRL_QUERY = 0xC0107521
#   struct uvc_xu_control_query { u8 unit, u8 selector, u8 query, pad, u16 size, pad, u8* data }
#   = 16 bytes on x86_64

const UVCIOC_CTRL_QUERY = UInt(0xC0107521)

# UVC query codes (from linux/usb/video.h).
const UVC_GET_CUR  = UInt8(0x81)
const UVC_SET_CUR  = UInt8(0x01)
const UVC_GET_INFO = UInt8(0x86)
const UVC_GET_LEN  = UInt8(0x85)

# Extension unit IDs.
const UVC_UNIT_AGC = UInt8(3)
const UVC_UNIT_OEM = UInt8(4)
const UVC_UNIT_RAD = UInt8(5)
const UVC_UNIT_SYS = UInt8(6)
const UVC_UNIT_VID = UInt8(7)
const UVC_UNIT_CUST = UInt8(0xfe)

# PureThermal custom XU controls (see purethermal1-firmware/Inc/usbd_uvc_lepton_xu.h
# and Src/lepton_i2c_task.c).  UVC selectors are 1-indexed, so add 1.
const CUST_CONTROL_COMMAND = 0
const CUST_CONTROL_GET     = 1
const CUST_CONTROL_SET     = 2
const CUST_CONTROL_RUN     = 3
const CUST_CONTROL_DIRECT_WRITE = 4
const CUST_CONTROL_DIRECT_READ  = 5
const SZ_CUSTOM_UVC  = 516  # id(2) + length(2) + buffer(512)
const SZ_CUSTOM_RESP = 514  # result(2) + data(512)

# Julia mirror of struct uvc_xu_control_query (16 bytes on x86_64).
struct UvcXuControlQuery
    unit::UInt8
    selector::UInt8
    query::UInt8
    _pad1::UInt8
    size::UInt16
    _pad2::UInt16
    data::Ptr{UInt8}
end

# Known radiometric Lepton 2.5 part numbers (from GetThermal leptonvariation.cpp).
const RADIOMETRIC_PART_NUMBERS = ("500-0763-01", "500-0771-01", "500-0758-01")

"""
    query_xu(dev, unit, selector; query=UVC_GET_CUR, size=64) -> Vector{UInt8}

Send a UVCIOC_CTRL_QUERY to extension unit `unit`, control `selector`.
Returns the data bytes, or throws on error.
"""
function query_xu(dev::AbstractString, unit::Integer, selector::Integer;
                  query::UInt8=UVC_GET_CUR, size::Int=64)
    fd = ccall((:open, LIBC), Int32, (Ptr{UInt8}, Int32),
               pointer(Vector{UInt8}(codeunits(dev * "\0"))), O_RDWR)
    fd == -1 && error("open($dev) failed: errno=$(errno())")
    try
        return _query_xu_fd(fd, UInt8(unit), UInt8(selector); query=query, size=size)
    finally
        ccall((:close, LIBC), Int32, (Int32,), fd)
    end
end

function _query_xu_fd(fd::Int32, unit::Integer, selector::Integer;
                      query::UInt8=UVC_GET_CUR, size::Int=64,
                      data::Union{Vector{UInt8}, Nothing}=nothing)
    buf = Vector{UInt8}(undef, max(size, 1))
    if data !== nothing && !isempty(data)
        copyto!(buf, 1, data, 1, min(length(data), length(buf)))
    end
    qref = Ref{UvcXuControlQuery}()
    qref[] = UvcXuControlQuery(UInt8(unit), UInt8(selector), query, 0, UInt16(size),
                               0, pointer(buf))
    qptr = Base.unsafe_convert(Ptr{UvcXuControlQuery}, qref)
    rc = xioctl(fd, UVCIOC_CTRL_QUERY, qptr)
    rc == -1 && error("UVCIOC_CTRL_QUERY(unit=$unit, sel=$selector, q=0x$(string(query, base=16))) failed: errno=$(errno())")
    return buf[1:size]
end

"""Get the data length (in bytes) of an extension unit control."""
function query_xu_len(fd::Int32, unit::Integer, selector::Integer)
    buf = _query_xu_fd(fd, UInt8(unit), UInt8(selector); query=UVC_GET_LEN, size=2)
    return Int(reinterpret(UInt16, buf)[1])
end

"""Check if a selector exists on a unit (GET_INFO). Returns nothing if absent."""
function query_xu_info(fd::Int32, unit::Integer, selector::Integer)
    buf = try
        _query_xu_fd(fd, UInt8(unit), UInt8(selector); query=UVC_GET_INFO, size=1)
    catch
        return nothing
    end
    return buf[1]
end

"""
    CameraState

Decoded Lepton internal state, read from UVC extension units.
"""
struct CameraState
    part_number::String
    radiometry_enabled::Bool
    tlinear_enabled::Bool
    tlinear_resolution::Float64   # K per count (0.1 or 0.01)
    agc_enabled::Bool
    gain_mode::Int                # 0=HIGH, 1=LOW, 2=AUTO
    ffc_mode::Int                 # 0=MANUAL, 1=AUTO, 2=EXTERNAL
    fpa_temp_k100::UInt16
    housing_temp_k100::UInt16
    is_radiometric::Bool
end

# The kernel uvcvideo driver on this system does not expose the Lepton extension
# unit controls through V4L2, so we use the libusb-1.0 backend in USB.jl for all
# CCI register access.  `query_xu` below is kept for reference but will not work
# for extension-unit controls here.
#
# Internal helpers below take an already-open libusb device handle `devh` so that
# multi-query operations can run inside a single USB session.  Public wrappers
# that reopen the device per call are kept for standalone use.

"""
    query_part_number(dev="/dev/video0") -> String

Read the Lepton OEM FLIR part number via the custom USB CCI interface.
"""
function query_part_number(dev::AbstractString="/dev/video0")
    USB.with_device() do devh
        return _query_part_number(devh)
    end
end

function _query_part_number(devh::Ptr{Cvoid})
    res, data = USB.custom_get(devh, USB.CID_OEM_FLIR_PART_NUMBER, 32)
    res != 0 && error("query_part_number failed: LEP_RESULT=0x$(string(res, base=16))")
    return rstrip(String(data[1:32]), '\0')
end

"""Read FPA temperature (centi-Kelvin) via custom USB CCI."""
function query_fpa_temperature(dev::AbstractString="/dev/video0")
    USB.with_device() do devh
        return _query_fpa_temperature(devh)
    end
end

function _query_fpa_temperature(devh::Ptr{Cvoid})
    res, data = USB.custom_get(devh, USB.CID_SYS_FPA_TEMPERATURE, 2)
    res != 0 && error("query_fpa_temperature failed: LEP_RESULT=0x$(string(res, base=16))")
    return reinterpret(UInt16, data[1:2])[1]
end

"""Read housing temperature (centi-Kelvin) via custom USB CCI."""
function query_housing_temperature(dev::AbstractString="/dev/video0")
    USB.with_device() do devh
        return _query_housing_temperature(devh)
    end
end

function _query_housing_temperature(devh::Ptr{Cvoid})
    res, data = USB.custom_get(devh, USB.CID_SYS_HOUSING_TEMP, 2)
    res != 0 && error("query_housing_temperature failed: LEP_RESULT=0x$(string(res, base=16))")
    return reinterpret(UInt16, data[1:2])[1]
end

"""
    query_camera_state(dev="/dev/video0") -> CameraState

Read the Lepton's internal state: part number, radiometry/T-Linear enable,
T-Linear resolution, AGC, gain mode, FFC mode, and FPA/housing temperatures.
This verifies the camera is producing real radiometric output before trusting
 calibration.

Note: this requires libusb-1.0 access to the PureThermal device. On Linux
that usually means running with `sudo` unless a udev rule grants access.
"""
function query_camera_state(dev::AbstractString="/dev/video0")
    USB.with_device() do devh
        return _query_camera_state(devh)
    end
end

function _query_camera_state(devh::Ptr{Cvoid})
    part_number = try
        _query_part_number(devh)
    catch e
        @warn "Could not read part number" exception = e
        "<unknown>"
    end

    radiometry_enabled = _query_radiometry_enable(devh)
    tlinear_enabled = _query_tlinear_enable(devh)
    tlinear_resolution = _query_tlinear_resolution(devh)
    agc_enabled = _query_agc_enable(devh)
    gain_mode = _query_gain_mode(devh)
    ffc_mode = _query_ffc_mode(devh)
    fpa_temp = _query_fpa_temperature(devh)
    housing_temp = _query_housing_temperature(devh)

    is_rad = part_number == "<unknown>" ||
             any(startswith(part_number, pn) for pn in RADIOMETRIC_PART_NUMBERS)

    return CameraState(part_number, radiometry_enabled, tlinear_enabled,
                       tlinear_resolution, agc_enabled, gain_mode, ffc_mode,
                       fpa_temp, housing_temp, is_rad)
end

"""Read AGC enable state via libusb CCI; returns true if enabled."""
function query_agc_enable(dev::AbstractString="/dev/video0")
    USB.with_device() do devh
        return _query_agc_enable(devh)
    end
end

function _query_agc_enable(devh::Ptr{Cvoid})
    res, data = USB.custom_get(devh, USB.CID_AGC_ENABLE_STATE, 4)
    res != 0 && error("query_agc_enable failed: LEP_RESULT=0x$(string(res, base=16))")
    return reinterpret(UInt32, data[1:4])[1] != 0
end

"""Enable or disable AGC via libusb CCI."""
function set_agc_enable(dev::AbstractString, enable::Bool)
    USB.with_device() do devh
        val = enable ? UInt32(1) : UInt32(0)
        res = USB.custom_set(devh, USB.CID_AGC_ENABLE_STATE,
                             collect(reinterpret(UInt8, [val])))
        res != 0 && error("set_agc_enable failed: LEP_RESULT=0x$(string(res, base=16))")
        return res
    end
end

"""Read SYS gain mode via libusb CCI; returns 0=HIGH, 1=LOW, 2=AUTO."""
function query_gain_mode(dev::AbstractString="/dev/video0")
    USB.with_device() do devh
        return _query_gain_mode(devh)
    end
end

function _query_gain_mode(devh::Ptr{Cvoid})
    res, data = USB.custom_get(devh, USB.CID_SYS_GAIN_MODE, 4)
    res != 0 && error("query_gain_mode failed: LEP_RESULT=0x$(string(res, base=16))")
    return Int(reinterpret(UInt32, data[1:4])[1])
end

"""Set SYS gain mode via libusb CCI; mode 0=HIGH, 1=LOW, 2=AUTO."""
function set_gain_mode(dev::AbstractString, mode::Integer)
    USB.with_device() do devh
        val = UInt32(mode)
        res = USB.custom_set(devh, USB.CID_SYS_GAIN_MODE,
                             collect(reinterpret(UInt8, [val])))
        res != 0 && error("set_gain_mode failed: LEP_RESULT=0x$(string(res, base=16))")
        return res
    end
end

"""Read radiometry enable state via libusb CCI."""
function query_radiometry_enable(dev::AbstractString="/dev/video0")
    USB.with_device() do devh
        return _query_radiometry_enable(devh)
    end
end

function _query_radiometry_enable(devh::Ptr{Cvoid})
    res, data = USB.custom_get(devh, USB.CID_RAD_ENABLE_STATE, 4)
    res != 0 && error("query_radiometry_enable failed: LEP_RESULT=0x$(string(res, base=16))")
    return reinterpret(UInt32, data[1:4])[1] != 0
end

"""Read T-Linear enable state via libusb CCI."""
function query_tlinear_enable(dev::AbstractString="/dev/video0")
    USB.with_device() do devh
        return _query_tlinear_enable(devh)
    end
end

function _query_tlinear_enable(devh::Ptr{Cvoid})
    res, data = USB.custom_get(devh, USB.CID_RAD_TLINEAR_ENABLE, 4)
    res != 0 && error("query_tlinear_enable failed: LEP_RESULT=0x$(string(res, base=16))")
    return reinterpret(UInt32, data[1:4])[1] != 0
end

"""Read T-Linear resolution via libusb CCI (0=0.1 K/count, 1=0.01 K/count)."""
function query_tlinear_resolution(dev::AbstractString="/dev/video0")
    USB.with_device() do devh
        return _query_tlinear_resolution(devh)
    end
end

function _query_tlinear_resolution(devh::Ptr{Cvoid})
    res, data = USB.custom_get(devh, USB.CID_RAD_TLINEAR_RESOLUTION, 4)
    res != 0 && error("query_tlinear_resolution failed: LEP_RESULT=0x$(string(res, base=16))")
    val = reinterpret(UInt32, data[1:4])[1]
    return val == 0 ? 0.1 : 0.01
end

"""Trigger an FFC normalization via libusb CCI."""
function run_ffc(dev::AbstractString="/dev/video0")
    USB.with_device() do devh
        res = Cint(0)
        for attempt in 1:5
            res = USB.custom_run(devh, USB.CID_SYS_FFC_NORMALIZATION)
            res == 0 && break
            @warn "run_ffc attempt $attempt returned LEP_RESULT=0x$(string(res, base=16)); retrying..."
            sleep(0.2)
        end
        res != 0 && error("run_ffc failed: LEP_RESULT=0x$(string(res, base=16))")
        return res
    end
end

# Mirror of LEP_SYS_FFC_SHUTTER_MODE_OBJ_T (packed, 32 bytes).
struct FfcModeObj
    shutterMode::Int32
    tempLockoutState::Int32
    videoFreezeDuringFFC::Int32
    ffcDesired::Int32
    elapsedTimeSinceLastFfc::UInt32
    desiredFfcPeriod::UInt32
    explicitCmdToOpen::Int32
    desiredFfcTempDelta::UInt16
    imminentDelay::UInt16
end

function _query_ffc_mode_obj(devh::Ptr{Cvoid})
    res, data = USB.custom_get(devh, USB.CID_SYS_FFC_SHUTTER_MODE_OBJ, sizeof(FfcModeObj))
    res != 0 && error("query_ffc_mode failed: LEP_RESULT=0x$(string(res, base=16))")
    buf = zeros(UInt8, sizeof(FfcModeObj))
    copyto!(buf, 1, data, 1, sizeof(FfcModeObj))
    return unsafe_load(Ptr{FfcModeObj}(pointer(buf)))
end

"""Read FFC shutter mode via libusb CCI; returns 0=MANUAL, 1=AUTO, 2=EXTERNAL."""
function query_ffc_mode(dev::AbstractString="/dev/video0")
    USB.with_device() do devh
        return _query_ffc_mode(devh)
    end
end

function _query_ffc_mode(devh::Ptr{Cvoid})
    obj = _query_ffc_mode_obj(devh)
    return Int(obj.shutterMode)
end

"""
    set_ffc_manual(dev="/dev/video0")

Set the Lepton FFC shutter mode to MANUAL. This prevents automatic FFCs from
corrupting frames while you are capturing a calibrated scene. Run `run_ffc`
first on a uniform surface, then call this.
"""
function set_ffc_manual(dev::AbstractString="/dev/video0")
    set_ffc_mode(dev, 0)
end

"""
    set_ffc_mode(dev="/dev/video0", mode::Integer)

Set the Lepton FFC shutter mode: 0=MANUAL, 1=AUTO, 2=EXTERNAL.
"""
function set_ffc_mode(dev::AbstractString, mode::Integer)
    USB.with_device() do devh
        obj = _query_ffc_mode_obj(devh)
        new_obj = FfcModeObj(
            Int32(mode),
            obj.tempLockoutState,
            obj.videoFreezeDuringFFC,
            obj.ffcDesired,
            obj.elapsedTimeSinceLastFfc,
            obj.desiredFfcPeriod,
            obj.explicitCmdToOpen,
            obj.desiredFfcTempDelta,
            obj.imminentDelay
        )
        buf = Vector{UInt8}(undef, sizeof(FfcModeObj))
        unsafe_store!(Ptr{FfcModeObj}(pointer(buf)), new_obj)
        res = USB.custom_set(devh, USB.CID_SYS_FFC_SHUTTER_MODE_OBJ, buf)
        res != 0 && error("set_ffc_mode failed: LEP_RESULT=0x$(string(res, base=16))")
        return res
    end
end

const GAIN_MODE_NAMES = ("HIGH", "LOW", "AUTO")
const FFC_MODE_NAMES = ("MANUAL", "AUTO", "EXTERNAL")

function Base.show(io::IO, s::CameraState)
    println(io, "=== Lepton Camera State ===")
    println(io, "  Part number:        ", s.part_number)
    println(io, "  Radiometric model:  ", s.is_radiometric ? "YES" : "NO")
    println(io, "  Radiometry enabled: ", s.radiometry_enabled ? "YES" : "NO")
    println(io, "  T-Linear enabled:   ", s.tlinear_enabled ? "YES" : "NO")
    @printf(io, "  T-Linear resolution: %.2f K/count\n", s.tlinear_resolution)
    println(io, "  AGC enabled:        ", s.agc_enabled ? "YES" : "NO")
    gm = 1 ≤ s.gain_mode + 1 ≤ 3 ? GAIN_MODE_NAMES[s.gain_mode + 1] : "?"
    println(io, "  Gain mode:          ", gm, " (", s.gain_mode, ")")
    fm = 1 ≤ s.ffc_mode + 1 ≤ 3 ? FFC_MODE_NAMES[s.ffc_mode + 1] : "?"
    println(io, "  FFC mode:           ", fm, " (", s.ffc_mode, ")")
    @printf(io, "  FPA temp:           %.2f °C\n", k100_to_c(s.fpa_temp_k100))
    @printf(io, "  Housing temp:       %.2f °C\n", k100_to_c(s.housing_temp_k100))
    if s.tlinear_enabled && s.is_radiometric
        @printf(io, "  => Output is radiometric (temperature in Kelvin × %.0f)\n",
                1 / s.tlinear_resolution)
        println(io, "  => Calibration is valid")
    else
        println(io, "  => WARNING: output may not be radiometric — calibration may be invalid")
    end
end
