# Single-point offset calibration for the Lepton 2.x radiometric output.
#
# The Lepton 2.5 has an absolute accuracy spec of roughly ±5 °C. A practical
# fix is a single-point offset calibration: point the camera at a matte-black
# surface (electrical tape, ε≈0.95) at a known temperature, record the bias,
# and subtract it from all future pixel readings. This corrects the bias but
# assumes the error is a constant offset (no gain/slope correction). Over a
# narrow scene-temperature range that is a good approximation.
#
# IMPORTANT: the offset applies only to the radiometric pixel output and the
# telemetry `frame_mean` (which is derived from the same pixels). It does NOT
# apply to the FPA / housing / FFC temperatures from telemetry — those come
# from physical temperature sensors on the module, not from the radiometric
# calculation.

import Base: string

"""
    Calibration

Offset (+ optional gain) calibration for a Lepton 2.x.

Corrected temperature (°C) = (raw temperature (°C) - `offset_c`) * `gain`.

A single-point calibration stores `gain = 1.0`.  A two-point calibration also
scales the slope using a cold and a hot reference.

Fields:
- `offset_c`           bias to subtract from raw radiometric pixel temps
- `gain`               slope correction (single-point: 1.0)
- `reference_temp_c`   temperature of the reference surface (contact sensor)
- `lepton_raw_mean_c`  uncorrected mean the Lepton reported during calibration
- `n_pixels`           number of pixels averaged (center ROI)
- `timestamp_unix`     Unix time when the calibration was recorded
"""
struct Calibration
    offset_c::Float64
    gain::Float64
    reference_temp_c::Float64
    lepton_raw_mean_c::Float64
    n_pixels::Int
    timestamp_unix::Int
end

"Extract the center fraction of an image (avoids edge vignetting)."
function center_roi(image::AbstractMatrix, frac::Float64=0.5)
    h, w = size(image)
    rh = max(1, round(Int, h * frac))
    rw = max(1, round(Int, w * frac))
    r0 = (h - rh) ÷ 2 + 1
    c0 = (w - rw) ÷ 2 + 1
    return image[r0:r0+rh-1, c0:c0+rw-1]
end

"""
    measure_roi_temperature(image; frac=0.5) -> (mean_c, n_pixels)

Mean temperature (°C) of the center `frac`×`frac` region of `image`.
"""
function measure_roi_temperature(image::Matrix{UInt16}; frac::Float64=0.5)
    roi = center_roi(image, frac)
    mean_counts = sum(Int.(roi)) / length(roi)
    return k100_to_c(round(UInt16, mean_counts)), length(roi)
end

"""
    measure_center_pixel_temperature(image) -> (temp_c, 1)

Temperature (°C) of the exact center pixel of `image`.
"""
function measure_center_pixel_temperature(image::Matrix{UInt16})
    h, w = size(image)
    row = (h + 1) ÷ 2
    col = (w + 1) ÷ 2
    return k100_to_c(image[row, col]), 1
end

"""
    Calibration(reference_temp_c, image; frac=0.5, center_pixel=false)

Create a single-point calibration from a captured `image` and a known
`reference_temp_c` (measured by a contact thermometer on a matte-black surface
the camera is pointed at).

Use `center_pixel=true` to calibrate against the single center pixel instead
of the center ROI mean.
"""
function Calibration(reference_temp_c::Real, image::Matrix{UInt16};
                     frac::Float64=0.5, center_pixel::Bool=false)
    raw_mean_c, npix = center_pixel ? measure_center_pixel_temperature(image) :
                                      measure_roi_temperature(image; frac=frac)
    offset = raw_mean_c - Float64(reference_temp_c)
    ts = round(Int, time())
    Calibration(offset, 1.0, Float64(reference_temp_c), raw_mean_c, npix, ts)
end

"""
    Calibration(cold_ref_c, cold_image, hot_ref_c, hot_image;
                frac=0.5, center_pixel=false)

Create a two-point calibration from a cold reference and a hot reference.
Both images must be captured with the camera pointed at surfaces whose true
temperatures are known from a contact sensor.
"""
function Calibration(cold_ref_c::Real, cold_image::Matrix{UInt16},
                     hot_ref_c::Real, hot_image::Matrix{UInt16};
                     frac::Float64=0.5, center_pixel::Bool=false)
    measure = center_pixel ? measure_center_pixel_temperature :
                             x -> measure_roi_temperature(x; frac=frac)
    cold_raw, npix = measure(cold_image)
    hot_raw, _     = measure(hot_image)

    raw_span  = hot_raw - cold_raw
    ref_span  = Float64(hot_ref_c) - Float64(cold_ref_c)

    if abs(raw_span) < 1.0
        error("Hot and cold raw readings are too close (%.2f °C); " *
              "use a larger temperature difference for two-point calibration", raw_span)
    end

    gain   = ref_span / raw_span
    offset = cold_raw - Float64(cold_ref_c) / gain
    ts = round(Int, time())
    Calibration(offset, gain, Float64(cold_ref_c), cold_raw, npix, ts)
end

"""
    upgrade_to_two_point(cold_cal::Calibration, hot_ref_c, hot_image;
                         frac=0.5, center_pixel=false)

Upgrade an existing single-point cold calibration to a two-point calibration
using a new hot reference capture.
"""
function upgrade_to_two_point(cold_cal::Calibration, hot_ref_c::Real,
                              hot_image::Matrix{UInt16};
                              frac::Float64=0.5, center_pixel::Bool=false)
    hot_raw, _ = center_pixel ? measure_center_pixel_temperature(hot_image) :
                                measure_roi_temperature(hot_image; frac=frac)
    raw_span   = hot_raw - cold_cal.lepton_raw_mean_c
    ref_span   = Float64(hot_ref_c) - cold_cal.reference_temp_c

    if abs(raw_span) < 1.0
        error("Hot and cold raw readings are too close (%.2f °C); " *
              "use a larger temperature difference", raw_span)
    end

    gain = ref_span / raw_span
    # Preserve the cold point: (cold_raw - offset) * gain = cold_ref
    offset = cold_cal.lepton_raw_mean_c - cold_cal.reference_temp_c / gain
    ts = round(Int, time())
    Calibration(offset, gain, cold_cal.reference_temp_c,
                cold_cal.lepton_raw_mean_c, cold_cal.n_pixels, ts)
end

"Apply calibration to a temperature value (°C)."
@inline apply_calibration(temp_c::Real, cal::Calibration) =
    (temp_c - cal.offset_c) * cal.gain

"Apply calibration to a temperature matrix (°C)."
@inline apply_calibration(temp_c::AbstractMatrix{<:Real}, cal::Calibration) =
    (temp_c .- cal.offset_c) .* cal.gain

"""
    save_calibration(path, cal) -> path

Write calibration to a simple `key = value` text file.
"""
function save_calibration(path::AbstractString, cal::Calibration)
    open(path, "w") do io
        println(io, "# Lepton2 offset/gain calibration")
        println(io, "# Corrected_temp_c = (raw_temp_c - offset_c) * gain")
        println(io, "offset_c = ", cal.offset_c)
        println(io, "gain = ", cal.gain)
        println(io, "reference_temp_c = ", cal.reference_temp_c)
        println(io, "lepton_raw_mean_c = ", cal.lepton_raw_mean_c)
        println(io, "n_pixels = ", cal.n_pixels)
        println(io, "timestamp_unix = ", cal.timestamp_unix)
    end
    return path
end

"""
    load_calibration(path) -> Union{Calibration, Nothing}

Load calibration from `path`. Returns `nothing` if the file does not exist or
is malformed.
"""
function load_calibration(path::AbstractString)
    isfile(path) || return nothing
    vals = Dict{String,String}()
    for line in eachline(path)
        line = strip(line)
        (isempty(line) || startswith(line, "#")) && continue
        k, v = split(line, "="; limit=2)
        vals[strip(k)] = strip(v)
    end
    try
        Calibration(
            parse(Float64, vals["offset_c"]),
            get(vals, "gain", "1.0") |> x -> parse(Float64, x),
            parse(Float64, vals["reference_temp_c"]),
            parse(Float64, vals["lepton_raw_mean_c"]),
            parse(Int, vals["n_pixels"]),
            parse(Int, vals["timestamp_unix"]),
        )
    catch
        return nothing
    end
end
