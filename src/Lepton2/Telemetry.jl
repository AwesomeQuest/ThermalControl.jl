# Lepton 2.x telemetry decoding and temperature conversion.
#
# Word offsets (0-indexed) from purethermal1-firmware/Inc/lepton.h
# (telemetry_data_l2), empirically verified against a live PureThermal Lepton:
# the decoded `frame_mean` matches the actual image pixel mean to <0.01 °C.
#
#   w20-21 frame_counter (32-bit LE)
#   w22     frame_mean
#   w24     fpa_temp_100k        (centi-Kelvin)
#   w26     housing_temp_100k    (centi-Kelvin)
#   w29     fpa_temp_ffc_100k    (FPA temp at last FFC)
#   w32     housing_temp_ffc_100k

"""
    Telemetry

Decoded Lepton 2.x telemetry fields. All temperatures are in centi-Kelvin
(counts × 0.01 K); convert with [`k100_to_c`](@ref).
"""
struct Telemetry
    frame_counter::UInt32
    frame_mean::UInt16
    fpa_temp_k100::UInt16
    housing_temp_k100::UInt16
    fpa_temp_ffc_k100::UInt16
    housing_temp_ffc_k100::UInt16
end

"""
    decode_telemetry(telemetry_row0) -> Telemetry

Decode the first telemetry row (80 `UInt16` words, as returned by [`capture`](@ref))
into a [`Telemetry`](@ref) struct.
"""
function decode_telemetry(t::AbstractVector{UInt16})
    # t is 1-indexed; word w (0-indexed) -> t[w+1].
    frame_counter = UInt32(t[21]) | (UInt32(t[22]) << 16)
    Telemetry(frame_counter, t[23], t[25], t[27], t[30], t[33])
end

"Convert centi-Kelvin counts to degrees Celsius."
@inline k100_to_c(v) = (Int(v) - 27315) / 100.0

"Convert degrees Celsius to degrees Fahrenheit."
@inline c_to_f(c) = c * 9.0 / 5.0 + 32.0
