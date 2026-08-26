# Pure-Julia driver for FLIR Lepton 2.x thermal cameras on PureThermal boards.
#
# Captures raw 16-bit radiometric frames over V4L2 (ccall to libc, no OpenCV),
# decodes Lepton 2.x telemetry (FPA / housing / FFC temperatures), and writes
# lossless 16-bit TIFF + colorized PNG outputs with no Julia package
# dependencies beyond the Printf stdlib.
module Lepton2

using Printf

if Sys.iswindows()
    include(joinpath(@__DIR__, "CaptureWindows.jl"))
    using .Capture: capture
elseif Sys.islinux()
    include(joinpath(@__DIR__, "V4L2.jl"))
else
    error("Lepton2 only supports Linux and Windows")
end

include(joinpath(@__DIR__, "Telemetry.jl"))
include(joinpath(@__DIR__, "ImageIO.jl"))
include(joinpath(@__DIR__, "Draw.jl"))
include(joinpath(@__DIR__, "Calibration.jl"))
if Sys.islinux()
    include(joinpath(@__DIR__, "CCI.jl"))
end
include(joinpath(@__DIR__, "USB.jl"))

# Public API
export capture, stream, Telemetry, decode_telemetry, k100_to_c, c_to_f,
       save_tiff16, save_png_rgb, colorize, inferno_lut,
       upscale_nn, draw_crosshair!, draw_text_outline!, annotate_temperatures,
       Calibration, apply_calibration, save_calibration, load_calibration,
       center_roi, measure_roi_temperature, measure_center_pixel_temperature,
       upgrade_to_two_point,
       query_camera_state, CameraState, query_xu,
       query_agc_enable, set_agc_enable, query_gain_mode, set_gain_mode,
       query_radiometry_enable, query_tlinear_enable, query_tlinear_resolution,
       query_ffc_mode, set_ffc_manual, set_ffc_mode, run_ffc

end # module Lepton2
