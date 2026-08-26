# Windows Media Foundation capture for PureThermal Lepton boards.
#
# This module uses a small C wrapper DLL (deps/purethermal_mf.dll) that talks to
# the standard Windows UVC driver.  The DLL returns Y16 frames with telemetry
# rows attached; Julia then splits the image from the telemetry and decodes it
# exactly like the Linux V4L2 path.

module Capture

using Printf

# Candidate paths for the wrapper DLL.  When Lepton2 is bundled inside another
# package, the DLL may sit two directories above this file; in a standalone
# Lepton2 install it sits one directory above.
const DLL_CANDIDATES = [
    normpath(joinpath(@__DIR__, "..", "..", "deps", "purethermal_mf.dll")),  # bundled
    normpath(joinpath(@__DIR__, "..", "deps", "purethermal_mf.dll"))         # standalone
]

# Mirror of pt_frame_t from purethermal_mf.c.
struct PtFrame
    data::Ptr{UInt16}
    width::Cint
    height::Cint
    full_height::Cint
    fpa_temp::UInt16
    housing_temp::UInt16
    spotmeter_mean::UInt16
end

function _dll()
    for path in DLL_CANDIDATES
        isfile(path) && return path
    end
    error("Windows capture DLL not found.\n" *
          "Searched:\n" * join("  " .* DLL_CANDIDATES, "\n") *
          "\nBuild it with the instructions in deps/purethermal_mf.c")
end

const _MF_INITIALIZED = Ref(false)

"Initialize COM and Media Foundation. Call once per process."
function mf_init()
    rc = ccall((:pt_mf_init, _dll()), Cint, ())
    rc == 0 || error("pt_mf_init failed (code $rc)")
    return rc
end

"Ensure COM/Media Foundation are initialized exactly once."
function _ensure_mf_init!()
    if !_MF_INITIALIZED[]
        mf_init()
        _MF_INITIALIZED[] = true
        Base.atexit(mf_shutdown)
    end
    return nothing
end

"Shutdown Media Foundation and COM."
function mf_shutdown()
    ccall((:pt_mf_shutdown, _dll()), Cvoid, ())
end

"Open the PureThermal device by VID/PID. Returns an opaque handle."
function mf_open_device(vid::UInt16=0x1e4e, pid::UInt16=0x0100)
    h = ccall((:pt_mf_open_device, _dll()), Ptr{Cvoid}, (UInt16, UInt16), vid, pid)
    h == C_NULL && error("Could not open PureThermal device " *
                         string(vid, base=16, pad=4) * ":" *
                         string(pid, base=16, pad=4))
    return h
end

"Close a device handle returned by mf_open_device."
function mf_close_device(h::Ptr{Cvoid})
    ccall((:pt_mf_close_device, _dll()), Cvoid, (Ptr{Cvoid},), h)
end

"Capture one frame. Returns a PtFrame whose data buffer is owned by the caller."
function mf_capture_frame(h::Ptr{Cvoid}; n_warmup::Int=25, timeout_ms::Int=2000)
    frame = Ref{PtFrame}()
    rc = ccall((:pt_mf_capture_frame, _dll()), Cint,
               (Ptr{Cvoid}, Ref{PtFrame}, Cint, Cint),
               h, frame, n_warmup, timeout_ms)
    rc == 0 || error("pt_mf_capture_frame failed (code $rc)")
    return frame[]
end

"Free the data buffer inside a PtFrame."
function mf_free_frame(frame::PtFrame)
    ccall((:pt_mf_free_frame, _dll()), Cvoid, (Ref{PtFrame},), frame)
end

"""
    capture(dev=""; n_warmup=25, timeout_ms=2000, verbose=true)

Windows entry point compatible with the Linux V4L2 `capture`.
`dev` is ignored on Windows because Media Foundation enumerates UVC devices.
Returns `(image, telemetry_row0, width, height)` where `image` is a
`Matrix{UInt16}` of centi-Kelvin counts and `telemetry_row0` is the first
telemetry row to pass to [`decode_telemetry`](@ref).
"""
function capture(dev::AbstractString="";
                 n_warmup::Int=25, timeout_ms::Int=2000, verbose::Bool=true)
    _ensure_mf_init!()
    h = mf_open_device()
    try
        frame = mf_capture_frame(h; n_warmup=n_warmup, timeout_ms=timeout_ms)
        width = Int(frame.width)
        img_height = Int(frame.height)
        full_height = Int(frame.full_height)
        n_full = width * full_height
        n_img = width * img_height

        # Copy the native buffer into a Julia-owned vector, then free the C copy.
        full_vec = Vector{UInt16}(undef, n_full)
        unsafe_copyto!(pointer(full_vec), frame.data, n_full)
        mf_free_frame(frame)

        # Row-major layout from the DLL: height rows of width pixels.
        M = permutedims(reshape(full_vec, width, full_height))
        image = M[1:img_height, :]
        tele0 = vec(M[img_height + 1, :])

        if verbose
            @printf("Captured %dx%d Y16 frame (%d telemetry rows)\n",
                    width, img_height, full_height - img_height)
        end
        return image, tele0, width, full_height
    finally
        mf_close_device(h)
    end
end

end # module Capture
