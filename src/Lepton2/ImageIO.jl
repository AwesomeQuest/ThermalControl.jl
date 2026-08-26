# Dependency-free image writers: 16-bit TIFF, 8-bit RGB PNG, and an inferno
# colormap. PNG compression uses libz via ccall.

const LIBZ = @static if Sys.iswindows()
    "zlib1.dll"
elseif Sys.isapple()
    "libz.1.dylib"
else
    "libz.so.1"
end

# ─────────────────────────────── 16-bit TIFF ────────────────────────────────
"""
    save_tiff16(path, image::Matrix{UInt16})

Write `image` as a baseline little-endian 16-bit grayscale TIFF (single strip,
no compression). Pixels are written in row-major order.
"""
function save_tiff16(path::AbstractString, image::Matrix{UInt16})
    h, w = size(image)
    # Row-major pixel bytes (V4L2 order): image' traverses row-by-row.
    pix = reinterpret(UInt8, vec(collect(image')))   # length = h*w*2, LE
    ntags = 10
    ifd_off = 8
    data_off = ifd_off + 2 + ntags * 12 + 4          # = 134 for ntags=10
    strip_bytes = h * w * 2

    function entry(tag, typ, count, value)
        io = IOBuffer()
        write(io, UInt16(tag)); write(io, UInt16(typ))
        write(io, UInt32(count)); write(io, UInt32(value))
        take!(io)
    end
    SHORT, LONG = UInt16(3), UInt16(4)
    entries = [
        entry(256, SHORT, 1, w),                 # ImageWidth
        entry(257, SHORT, 1, h),                 # ImageLength
        entry(258, SHORT, 1, 16),                # BitsPerSample
        entry(259, SHORT, 1, 1),                 # Compression = none
        entry(262, SHORT, 1, 1),                 # PhotometricInterpretation = BlackIsZero
        entry(273, LONG,  1, data_off),          # StripOffsets
        entry(277, SHORT, 1, 1),                 # SamplesPerPixel
        entry(278, LONG,  1, h),                 # RowsPerStrip
        entry(279, LONG,  1, strip_bytes),       # StripByteCounts
        entry(339, SHORT, 1, 2),                 # SampleFormat = unsigned int
    ]
    open(path, "w") do io
        write(io, 0x49, 0x49)            # "II" little-endian
        write(io, UInt16(42))
        write(io, UInt32(ifd_off))
        write(io, UInt16(ntags))
        for e in entries
            write(io, e)
        end
        write(io, UInt32(0))             # next IFD = none
        @assert position(io) == data_off
        write(io, pix)
    end
    return path
end

# ───────────────────────────────── 8-bit PNG ────────────────────────────────
# zlib helpers for the PNG encoder.
function zlib_compress(src::Vector{UInt8}, level::Int=6)
    bound = ccall((:compressBound, LIBZ), UInt, (UInt,), UInt(length(src)))
    dest = Vector{UInt8}(undef, bound)
    destlen = Ref{UInt}(bound)
    rc = ccall((:compress2, LIBZ), Int32,
               (Ptr{UInt8}, Ptr{UInt}, Ptr{UInt8}, UInt, Int32),
               dest, destlen, src, UInt(length(src)), Int32(level))
    rc == 0 || error("zlib compress2 failed: rc=$rc")
    return dest[1:destlen[]]
end

function zlib_crc(data::Vector{UInt8})
    UInt32(ccall((:crc32, LIBZ), UInt, (UInt, Ptr{UInt8}, UInt),
                 UInt(0), data, UInt(length(data))) & 0xffffffff)
end

# All multi-byte PNG integers are big-endian.
@inline be32(x) = hton(UInt32(x))

"""
    save_png_rgb(path, rgb::Array{UInt8,3})

Write an `h×w×3` `UInt8` array as an 8-bit truecolor RGB PNG (one IDAT, zlib
stream of filter-0-prefixed scanlines).
"""
function save_png_rgb(path::AbstractString, rgb::Array{UInt8,3})
    h, w, _ = size(rgb)
    function chunk(tag::NTuple{4,UInt8}, data::Vector{UInt8})
        io = IOBuffer()
        write(io, be32(length(data)))
        tagbytes = UInt8[tag[1], tag[2], tag[3], tag[4]]
        write(io, tagbytes)
        write(io, data)
        crc_in = [tagbytes; data]
        write(io, be32(zlib_crc(crc_in)))
        take!(io)
    end
    # IHDR
    ihdr = IOBuffer()
    write(ihdr, be32(w)); write(ihdr, be32(h))
    write(ihdr, UInt8(8))   # bit depth
    write(ihdr, UInt8(2))   # color type = truecolor RGB
    write(ihdr, UInt8(0))   # compression = zlib/deflate
    write(ihdr, UInt8(0))   # filter method = adaptive
    write(ihdr, UInt8(0))   # interlace = none
    # Raw scanlines with filter byte 0.
    raw = IOBuffer()
    for r in 1:h
        write(raw, UInt8(0))                    # filter: None
        for c in 1:w
            write(raw, rgb[r, c, 1], rgb[r, c, 2], rgb[r, c, 3])
        end
    end
    idat = zlib_compress(take!(raw))
    open(path, "w") do io
        write(io, UInt8[137, 80, 78, 71, 13, 10, 26, 10])   # PNG signature
        write(io, chunk((0x49, 0x48, 0x44, 0x52), take!(ihdr)))  # IHDR
        write(io, chunk((0x49, 0x44, 0x41, 0x54), idat))         # IDAT
        write(io, chunk((0x49, 0x45, 0x4e, 0x44), UInt8[]))      # IEND
    end
    return path
end

# ──────────────────────────────── Colormap ──────────────────────────────────
# Inferno colormap via control-point interpolation (approximate).
const INFERNO_STOPS = [
    (0.00, (  0,   0,   4)),
    (0.10, ( 22,  11,  57)),
    (0.20, ( 54,  16,  89)),
    (0.30, ( 86,  20, 110)),
    (0.40, (121,  34, 117)),
    (0.50, (159,  42,  99)),
    (0.60, (196,  54,  75)),
    (0.70, (225,  89,  52)),
    (0.80, (241, 130,  30)),
    (0.90, (248, 187,  65)),
    (1.00, (252, 255, 164)),
]

"""
    inferno_lut(n=256) -> Vector{NTuple{3,UInt8}}

Build an `n`-entry inferno colormap lookup table.
"""
function inferno_lut(n::Int=256)
    lut = Vector{NTuple{3,UInt8}}(undef, n)
    stops = INFERNO_STOPS
    for i in 1:n
        t = (i - 1) / (n - 1)
        # find segment
        k = 1
        while k < length(stops) && stops[k + 1][1] < t
            k += 1
        end
        t0, c0 = stops[k]
        t1, c1 = stops[min(k + 1, length(stops))]
        f = t1 == t0 ? 0.0 : (t - t0) / (t1 - t0)
        r = round(UInt8, c0[1] + f * (c1[1] - c0[1]))
        g = round(UInt8, c0[2] + f * (c1[2] - c0[2]))
        b = round(UInt8, c0[3] + f * (c1[3] - c0[3]))
        lut[i] = (r, g, b)
    end
    return lut
end

"""
    colorize(image::Matrix{UInt16}; lut=inferno_lut()) -> Array{UInt8,3}

Min-max stretch `image` to 0-255 and map through `lut` to produce an
`h×w×3` `UInt8` RGB array.
"""
function colorize(image::Matrix{UInt16}; lut::Vector{NTuple{3,UInt8}}=inferno_lut())
    mn, mx = Float64.(extrema(image))
    span = max(mx - mn, 1.0)
    h, w = size(image)
    rgb = Array{UInt8}(undef, h, w, 3)
    for r in 1:h, c in 1:w
        idx = clamp(Int(floor((Float64(image[r, c]) - mn) / span * 255)) + 1, 1, 256)
        rgb[r, c, 1], rgb[r, c, 2], rgb[r, c, 3] = lut[idx]
    end
    return rgb
end
