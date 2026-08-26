# Cross-platform USB control for Lepton CCI commands.
#
# This module talks directly to the PureThermal board via libusb-1.0, bypassing
# the kernel uvcvideo driver. It is used for Lepton extension-unit commands
# (AGC, gain mode, FFC, radiometry state, part number) because the standard
# V4L2 UVCIOC_CTRL_QUERY path is not exposed by uvcvideo on many kernels.
#
# On Linux this still requires privileges (sudo) unless a udev rule grants
# access to the USB device node. On Windows, libusb-1.0 must be available.

module USB

using Printf

const LIBUSB = @static Sys.iswindows() ? "libusb-1.0.dll" : "libusb-1.0"

# libusb error codes
const SUCCESS            = 0
const ERROR_IO           = -1
const ERROR_INVALID_PARAM = -2
const ERROR_ACCESS       = -3
const ERROR_NO_DEVICE    = -4
const ERROR_NOT_FOUND    = -5
const ERROR_BUSY         = -6
const ERROR_TIMEOUT      = -7
const ERROR_OVERFLOW     = -8
const ERROR_PIPE         = -9
const ERROR_INTERRUPTED  = -10
const ERROR_NO_MEM       = -11
const ERROR_NOT_SUPPORTED = -12
const ERROR_OTHER        = -99

const _DEBUG = Ref(false)
"""Enable (`true`) or disable (`false`) verbose per-transfer stderr debug output."""
function set_debug(enabled::Bool)
    _DEBUG[] = enabled
end

# Request types
const REQUEST_TYPE_STANDARD = UInt8(0x00)
const REQUEST_TYPE_CLASS    = UInt8(0x01 << 5)
const REQUEST_TYPE_VENDOR   = UInt8(0x02 << 5)
const RECIPIENT_DEVICE      = UInt8(0x00)
const RECIPIENT_INTERFACE   = UInt8(0x01)
const ENDPOINT_OUT          = UInt8(0x00)
const ENDPOINT_IN           = UInt8(0x80)

const PT_VID = 0x1e4e
const PT_PID = 0x0100
const IFACE  = 0
const CUST_UNIT = 0xfe

const UVC_SET_CUR = UInt8(0x01)
const UVC_GET_CUR = UInt8(0x81)

const SEL_COMMAND = UInt8(1)
const SEL_GET     = UInt8(2)
const SEL_SET     = UInt8(3)
const SEL_RUN     = UInt8(4)

# Lepton command IDs
const CID_AGC_ENABLE_STATE   = 0x0100
const CID_SYS_GAIN_MODE      = 0x0248
const CID_SYS_FFC_STATUS     = 0x0244
const CID_SYS_FFC_STATE      = 0x024C
const CID_SYS_FFC_NORMALIZATION = 0x0242
const CID_SYS_FFC_SHUTTER_MODE_OBJ = 0x023C
const CID_SYS_FPA_TEMPERATURE = 0x0214
const CID_SYS_HOUSING_TEMP   = 0x0210
const CID_RAD_ENABLE_STATE   = 0x4E10
const CID_RAD_TLINEAR_ENABLE = 0x4EC0
const CID_RAD_TLINEAR_RESOLUTION = 0x4EC4
const CID_OEM_FLIR_PART_NUMBER = 0x481C

"Return a descriptive string for a libusb error code."
function error_name(code::Cint)
    ptr = ccall((:libusb_error_name, LIBUSB), Ptr{UInt8}, (Cint,), code)
    ptr == C_NULL ? "unknown" : unsafe_string(ptr)
end

"Initialize libusb. Returns a context pointer."
function init()
    ctx = Ref{Ptr{Cvoid}}(C_NULL)
    rc = ccall((:libusb_init, LIBUSB), Cint, (Ptr{Ptr{Cvoid}},), ctx)
    rc != SUCCESS && error("libusb_init failed: $(error_name(rc))")
    return ctx[]
end

"Clean up a libusb context."
function exit_ctx(ctx::Ptr{Cvoid})
    ccall((:libusb_exit, LIBUSB), Cvoid, (Ptr{Cvoid},), ctx)
end

"Open the PureThermal device by VID/PID. Returns a device handle pointer."
function open_device(ctx::Ptr{Cvoid})
    devh = ccall((:libusb_open_device_with_vid_pid, LIBUSB), Ptr{Cvoid},
                 (Ptr{Cvoid}, UInt16, UInt16), ctx, PT_VID, PT_PID)
    devh == C_NULL && error("Could not open PureThermal device " *
                            string(PT_VID, base=16, pad=4) * ":" *
                            string(PT_PID, base=16, pad=4))
    return devh
end

"Close a libusb device handle."
function close_device(devh::Ptr{Cvoid})
    ccall((:libusb_close, LIBUSB), Cvoid, (Ptr{Cvoid},), devh)
end

"Check if a kernel driver is active on the interface."
function kernel_driver_active(devh::Ptr{Cvoid}, iface::Int)
    rc = ccall((:libusb_kernel_driver_active, LIBUSB), Cint,
               (Ptr{Cvoid}, Cint), devh, iface)
    return rc
end

"Detach the kernel driver from an interface (Linux only)."
function detach_kernel_driver(devh::Ptr{Cvoid}, iface::Int)
    rc = ccall((:libusb_detach_kernel_driver, LIBUSB), Cint,
               (Ptr{Cvoid}, Cint), devh, iface)
    rc != SUCCESS && error("detach_kernel_driver failed: $(error_name(rc))")
    return rc
end

"Re-attach the kernel driver to an interface (Linux only)."
function attach_kernel_driver(devh::Ptr{Cvoid}, iface::Int)
    rc = ccall((:libusb_attach_kernel_driver, LIBUSB), Cint,
               (Ptr{Cvoid}, Cint), devh, iface)
    return rc
end

"Claim a USB interface."
function claim_interface(devh::Ptr{Cvoid}, iface::Int)
    rc = ccall((:libusb_claim_interface, LIBUSB), Cint,
               (Ptr{Cvoid}, Cint), devh, iface)
    rc != SUCCESS && error("claim_interface failed: $(error_name(rc))")
    return rc
end

"Release a claimed USB interface."
function release_interface(devh::Ptr{Cvoid}, iface::Int)
    ccall((:libusb_release_interface, LIBUSB), Cint,
          (Ptr{Cvoid}, Cint), devh, iface)
end

"Perform a USB control transfer. Returns bytes transferred or a negative error code."
function control_transfer(devh::Ptr{Cvoid}, bmRequestType::UInt8, bRequest::UInt8,
                          wValue::UInt16, wIndex::UInt16, data::Vector{UInt8},
                          timeout_ms::Int=5000)
    return ccall((:libusb_control_transfer, LIBUSB), Cint,
                 (Ptr{Cvoid}, UInt8, UInt8, UInt16, UInt16, Ptr{UInt8}, UInt16, UInt32),
                 devh, bmRequestType, bRequest, wValue, wIndex, data,
                 length(data), timeout_ms)
end

# PureThermal custom UVC CCI structs
struct CustomUvc
    id::UInt16
    length::UInt16
    buffer::NTuple{512, UInt8}
end

struct CustomResponse
    result::Int32
    data::NTuple{512, UInt8}
end

function make_custom_uvc(cmd_id::UInt16, payload::Vector{UInt8})
    buf = zeros(UInt8, 512)
    copyto!(buf, 1, payload, 1, min(length(payload), 512))
    return CustomUvc(cmd_id, UInt16(length(payload)), NTuple{512, UInt8}(buf))
end

function response_data(resp::CustomResponse, n::Int)
    return [resp.data[i] for i in 1:min(n, 512)]
end

_dbg(args...) = _DEBUG[] && println(stderr, args...)

function do_control(devh::Ptr{Cvoid}, req_type::UInt8, bRequest::UInt8,
                    selector::Integer, data::Vector{UInt8})
    wValue = (UInt16(selector) << 8) | 0x0000
    wIndex = (UInt16(CUST_UNIT) << 8) | UInt16(IFACE)
    _dbg("do_control: req_type=0x$(string(req_type, base=16, pad=2)) " *
         "bRequest=0x$(string(bRequest, base=16, pad=2)) " *
         "wValue=0x$(string(wValue, base=16, pad=4)) " *
         "wIndex=0x$(string(wIndex, base=16, pad=4)) len=$(length(data))")
    transferred = control_transfer(devh, req_type, bRequest, wValue, wIndex, data, 5000)
    _dbg("do_control: transferred=$transferred")
    transferred < 0 && error("control_transfer failed: $(error_name(transferred))")
    return transferred
end

"Send the custom command buffer (selector 1)."
function send_command(devh::Ptr{Cvoid}, cmd_id::UInt16, payload::Vector{UInt8}=UInt8[])
    _dbg("send_command: cmd_id=0x$(string(cmd_id, base=16, pad=4)) len=$(length(payload))")
    cmd = make_custom_uvc(cmd_id, payload)
    buf = Vector{UInt8}(undef, sizeof(cmd))
    unsafe_store!(Ptr{CustomUvc}(pointer(buf)), cmd)
    _DEBUG[] && (buf_view = buf[1:8]; _dbg("send_command: first bytes=", string.(buf_view, base=16, pad=2)))
    do_control(devh, REQUEST_TYPE_CLASS | RECIPIENT_INTERFACE | ENDPOINT_OUT,
               UVC_SET_CUR, SEL_COMMAND, buf)
    return nothing
end

"""Execute a custom CCI GET (selector 2)."""
function custom_get(devh::Ptr{Cvoid}, cmd_id::UInt16, n_bytes::Int)
    _dbg("custom_get: cmd_id=0x$(string(cmd_id, base=16, pad=4)) n_bytes=$n_bytes")
    # The firmware uses custom_uvc.command.length (in bytes) to know how many
    # words to read from the Lepton, so pass a dummy payload of that length.
    send_command(devh, cmd_id, zeros(UInt8, n_bytes))
    resp_buf = zeros(UInt8, sizeof(CustomResponse))
    do_control(devh, REQUEST_TYPE_CLASS | RECIPIENT_INTERFACE | ENDPOINT_IN,
               UVC_GET_CUR, SEL_GET, resp_buf)
    resp = unsafe_load(Ptr{CustomResponse}(pointer(resp_buf)))
    data_preview = response_data(resp, min(n_bytes, 8))
    _dbg("custom_get: result=$(resp.result) data=", string.(data_preview, base=16, pad=2))
    return resp.result, response_data(resp, n_bytes)
end

"Execute a custom CCI SET (selector 3)."
function custom_set(devh::Ptr{Cvoid}, cmd_id::UInt16, payload::Vector{UInt8})
    _dbg("custom_set: cmd_id=0x$(string(cmd_id, base=16, pad=4)) len=$(length(payload))")
    send_command(devh, cmd_id, payload)
    resp_buf = zeros(UInt8, 4)
    do_control(devh, REQUEST_TYPE_CLASS | RECIPIENT_INTERFACE | ENDPOINT_IN,
               UVC_GET_CUR, SEL_SET, resp_buf)
    resp = unsafe_load(Ptr{Int32}(pointer(resp_buf)))
    _dbg("custom_set: result=$resp")
    return resp
end

"Execute a custom CCI RUN (selector 4)."
function custom_run(devh::Ptr{Cvoid}, cmd_id::UInt16)
    send_command(devh, cmd_id, UInt8[])
    resp_buf = zeros(UInt8, 4)
    do_control(devh, REQUEST_TYPE_CLASS | RECIPIENT_INTERFACE | ENDPOINT_IN,
               UVC_GET_CUR, SEL_RUN, resp_buf)
    resp = unsafe_load(Ptr{Int32}(pointer(resp_buf)))
    return resp
end

"Open the device, run a function, and cleanly release/close. Returns the function result."
function with_device(f::Function)
    ctx = init()
    devh = C_NULL
    attached = false
    try
        devh = open_device(ctx)
        rc = kernel_driver_active(devh, IFACE)
        if rc == 1
            attached = true
            detach_kernel_driver(devh, IFACE)
        end
        claim_interface(devh, IFACE)
        try
            return f(devh)
        finally
            release_interface(devh, IFACE)
        end
    finally
        if devh != C_NULL
            if attached
                attach_kernel_driver(devh, IFACE)
            end
            close_device(devh)
        end
        exit_ctx(ctx)
    end
end

"""Helper: throw if a Lepton CCI result code is non-zero."""
function check_result(res::Int32, what::String)
    res != 0 && error("$what failed: LEP_RESULT=0x$(string(res, base=16))")
end

end # module USB
